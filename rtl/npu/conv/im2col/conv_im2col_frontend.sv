// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// ============================================================================
// 模块名称: conv_im2col_frontend
// 功能概述: 卷积隐式 Im2Col 前端顶层（赛道 B 完全重构版：高吞吐双级流水步进器 +
//           紧凑低延迟缓存引擎）。
//           - Stage 0（坐标生成与 1-tile 连续性预判）：维护 (oy, ox, ky, kx, ch) 与
//             可分离的 p/q 1-tile 连续性缓存，顺序 tile 与 q 步进 0 气泡，随机跳跃
//             复用 1 个共享 2-bit/cycle 串行除模单元。
//           - Stage 1（地址/边界/跨字切分寄存级）：寄存 (in_y, in_x, oob, byte_addr)
//             并解耦推送至 4 项元数据 FIFO 与流水缓存，彻底切断坐标到查表组合路径。
//           - Stage 2（流式对齐打包器）：单份紧凑 conv_stream_formatter，缓存命中时
//             维持 1 beat/cycle 满吞吐。
// 时钟复位: 单时钟域 clk，异步低有效复位 rst_n。
// 综合说明: 100% ASIC-First 可综合 SystemVerilog，全部端口显式声明 wire，与原版
//           conv_im2col_frontend 参数及端口协议 100% 兼容。
// ============================================================================
module conv_im2col_frontend #(
  parameter int SIZE                   = 16,
  parameter int SLOT_W                 = 3,
  parameter int LANES                  = 2,
  parameter int CACHE_SETS             = 128,
  parameter int CACHE_WAYS             = 2,
  parameter int LINE_BYTES             = 16,
  parameter int BUS_WIDTH              = 32,
  parameter int NARROW_LANES           = BUS_WIDTH / 8,
  parameter int DMA_MAX_BYTES          = 256 * (BUS_WIDTH / 8),
  parameter bit REGISTER_CACHE_REQUEST = 1'b1,
  parameter bit REGISTER_DESCRIPTOR    = 1'b0,
  parameter bit REGISTER_ROW_ADDRESS   = REGISTER_DESCRIPTOR,
  parameter int CACHE_RESPONSE_DEPTH   = 1,
  parameter int CW                     = $clog2(SIZE),
  parameter int RW                     = $clog2(SIZE + 1)
) (
  input  wire                             clk,
  input  wire                             rst_n,
  input  wire                             cfg_valid,
  output wire                             cfg_ready,
  input  wire conv_im2col_pkg::conv_cfg_t cfg,
  input  wire [31:0]                      cfg_sched_r,
  input  wire [31:0]                      cfg_sched_groups,
  input  wire                             coord_hint_valid,
  output wire                             coord_hint_ready,
  output wire                             coord_hint_ready_early,
  input  wire [15:0]                      coord_hint_id,
  input  wire [15:0]                      coord_hint_config,
  input  wire [31:0]                      coord_hint_p0,
  input  wire [31:0]                      coord_hint_q0,
  input  wire                             coord_final_valid,
  output wire                             coord_final_ready,
  input  wire [15:0]                      coord_final_id,
  input  wire [15:0]                      coord_final_config,
  input  wire [191:0]                     coord_final_fields,
  input  wire                             coord_cancel_valid,
  input  wire [15:0]                      coord_cancel_id,
  input  wire [15:0]                      coord_cancel_config,
  input  wire                             coord_cancel_all,
  input  wire                             tile_valid,
  output wire                             tile_ready,
  input  wire [31:0]                      tile_p0,
  input  wire [31:0]                      tile_q0,
  input  wire [RW-1:0]                    tile_rows,
  input  wire [RW-1:0]                    tile_cols,
  input  wire [SLOT_W-1:0]                tile_slot,
  input  wire                             tile_narrow,
  input  wire [31:0]                      tile_group,
  output wire                             wr_valid,
  input  wire                             wr_ready,
  output wire [SLOT_W-1:0]                wr_slot,
  output wire [CW-1:0]                    wr_row,
  output wire [CW-1:0]                    wr_col,
  output wire signed [15:0]               wr_data [LANES],
  output wire [LANES-1:0]                 wr_mask,
  output wire                             wr_last,
  output wire                             tile_done,
  output wire                             tile_error,
  output wire                             error,
  output wire                             busy,
  output wire                             arvalid,
  input  wire                             arready,
  output wire [31:0]                      araddr,
  output wire [7:0]                       arlen,
  output wire [2:0]                       arsize,
  output wire [1:0]                       arburst,
  input  wire                             rvalid,
  output wire                             rready,
  input  wire [BUS_WIDTH-1:0]             rdata,
  input  wire [1:0]                       rresp,
  input  wire                             rlast
);
  import conv_im2col_pkg::*;

  localparam int BUS_BYTES  = BUS_WIDTH / 8;
  localparam int OFF_W      = (BUS_BYTES <= 1) ? 1 : $clog2(BUS_BYTES);
  localparam int EFF_LANES  = (LANES > BUS_BYTES) ? BUS_BYTES : LANES;
  localparam int META_DEPTH = 4;
  localparam int META_AW    = 2;

  // 兼容外部调度提示端口（始终就绪，零额外预测面积）
  wire _unused_hints = (&{1'b0, cfg_sched_r, cfg_sched_groups, coord_hint_valid, coord_hint_id,
                          coord_hint_config, coord_hint_p0, coord_hint_q0, coord_final_valid,
                          coord_final_id, coord_final_config, coord_final_fields,
                          coord_cancel_valid, coord_cancel_id, coord_cancel_config,
                          coord_cancel_all, tile_group}) &
                       (NARROW_LANES[0] | REGISTER_CACHE_REQUEST | REGISTER_DESCRIPTOR |
                        REGISTER_ROW_ADDRESS | CACHE_RESPONSE_DEPTH[0]);

  assign coord_hint_ready       = 1'b1;
  assign coord_hint_ready_early = 1'b1;
  assign coord_final_ready      = 1'b1;

  // --------------------------------------------------------------------------
  // 1. 状态机与配置预计算寄存器
  // --------------------------------------------------------------------------
  typedef enum logic [3:0] {
    ST_IDLE    = 4'd0,
    ST_CFG1    = 4'd1,
    ST_CFG2    = 4'd2,
    ST_CFG3    = 4'd3,
    ST_CFG4    = 4'd4,
    ST_DIV_P   = 4'd5,
    ST_DIV_Q1  = 4'd6,
    ST_DIV_Q2  = 4'd7,
    ST_INIT_A  = 4'd8,
    ST_STREAM  = 4'd9,
    ST_DRAIN   = 4'd10
  } st_t;

  st_t st_q;

  conv_cfg_t   c_q;
  logic        cfg_valid_q;
  logic        error_q;
  logic        tile_done_q;
  logic        tile_error_q;
  logic        stream_err_q;

  // 预计算步长与张量边界（流式运行零乘法；纯 1-bit 移位量用组合 wire，不占 FF）
  logic [31:0] pos_count_q;       // output_h * output_w
  logic [31:0] red_len_q;         // kernel_h * kernel_w * group_c（step 1..3 兼存 kernel_w*group_c）
  logic [31:0] row_bytes_q;       // input_w * pix_bytes
  logic [31:0] stride_x_bytes_q;  // stride_w * pix_bytes
  logic [31:0] stride_y_bytes_q;  // stride_h * row_bytes
  logic [31:0] dil_x_bytes_q;     // dilation_w * pix_bytes
  logic [31:0] dil_y_bytes_q;     // dilation_h * row_bytes
  logic [31:0] ox_wrap_bytes_q;   // stride_y_bytes - (output_w - 1) * stride_x_bytes
  logic [31:0] kx_wrap_bytes_q;   // dil_y_bytes - (kernel_w - 1) * dil_x_bytes
  logic [31:0] base_pad_addr_q;   // input_base + group_off_bytes - pad_top*row_bytes - pad_left*pix_bytes
  logic [31:0] ch_wrap_bytes_q;   // dil_x_bytes - group_c_bytes

  wire [16:0] pix_bytes_w       = c_q.input_s16 ? {c_q.input_c, 1'b0}      : {1'b0, c_q.input_c};
  wire [16:0] group_off_bytes_w = c_q.input_s16 ? {c_q.group_offset, 1'b0} : {1'b0, c_q.group_offset};
  wire [16:0] group_c_bytes_w   = c_q.input_s16 ? {c_q.group_c, 1'b0}      : {1'b0, c_q.group_c};

  logic        cfg_basic_ok_q;
  logic [3:0]  mul_step_q;
  logic        mul_issuing_q;
  logic        mul_v1_q;
  logic [3:0]  mul_s1_q;
  logic        mul_v2_q;
  logic [3:0]  mul_s2_q;

  // 缓存配置脉冲（step 1..7 期间兼存 input_h*input_w，避免额外临时寄存器）
  logic        cache_cfg_valid_q;
  logic [31:0] cache_cfg_bytes_q;

  // --------------------------------------------------------------------------
  // 2. 当前 Tile 描述符与 1-Tile 可分离 p/q 连续性缓存（saved_p0/q0 兼作当前 Tile 起点）
  // --------------------------------------------------------------------------
  logic [RW-1:0]     t_rows_q;
  logic [RW-1:0]     t_cols_q;
  logic [RW-1:0]     t_active_cols_q;
  logic [SLOT_W-1:0] t_slot_q;
  logic              t_narrow_q;
  logic              need_div_p_q;
  logic              need_div_q_q;

  // 1-tile 连续性快照（支持 p0 复用、p_next 顺序推进、q0 复用、q_next 顺序推进）
  logic        saved_p0_v_q, saved_pn_v_q;
  logic [31:0] saved_p0_idx_q, saved_pn_idx_q;
  logic [15:0] saved_p0_oy_q, saved_p0_ox_q, saved_pn_oy_q, saved_pn_ox_q;
  logic signed [17:0] saved_p0_iy_q, saved_p0_ix_q, saved_pn_iy_q, saved_pn_ix_q;
  logic [31:0] saved_p0_addr_q, saved_pn_addr_q;

  logic        saved_q0_v_q, saved_qn_v_q;
  logic [31:0] saved_q0_idx_q, saved_qn_idx_q;
  logic [15:0] saved_q0_ky_q, saved_q0_kx_q, saved_q0_ch_q;
  logic [15:0] saved_qn_ky_q, saved_qn_kx_q, saved_qn_ch_q;
  logic signed [17:0] saved_q0_dy_q, saved_q0_dx_q, saved_qn_dy_q, saved_qn_dx_q;
  logic [31:0] saved_q0_off_q, saved_qn_off_q;

  // 单共享 3 级流水 32x17 -> 49-bit 乘法器（M0 输入 MUX -> M1 乘法寄存 -> M2 结果写回，
  // 彻底切断 MUX + 级联乘法 + 溢出比较/加减 15 级关键路径；仅供 ST_CFG1 与 ST_INIT_A 复用）
  logic [31:0] sh_mul_a_c, sh_mul_a_q;
  logic [16:0] sh_mul_b_c, sh_mul_b_q;
  logic [48:0] sh_mul_p_q;

  always_comb begin
    sh_mul_a_c = 32'd0;
    sh_mul_b_c = 17'd0;
    if (st_q == ST_CFG1) begin
      // 步骤 0..5 全为独立操作数，步骤 6..13 均与前驱间隔 >= 3 拍（0 气泡流水）
      unique case (mul_step_q)
        4'd0:  begin sh_mul_a_c = {16'd0, c_q.kernel_w};   sh_mul_b_c = {1'b0, c_q.group_c}; end
        4'd1:  begin sh_mul_a_c = {16'd0, c_q.input_h};    sh_mul_b_c = {1'b0, c_q.input_w}; end
        4'd2:  begin sh_mul_a_c = {16'd0, c_q.input_w};    sh_mul_b_c = pix_bytes_w; end
        4'd3:  begin sh_mul_a_c = {16'd0, c_q.stride_w};   sh_mul_b_c = pix_bytes_w; end
        4'd4:  begin sh_mul_a_c = {16'd0, c_q.dilation_w}; sh_mul_b_c = pix_bytes_w; end
        4'd5:  begin sh_mul_a_c = {16'd0, c_q.output_h};   sh_mul_b_c = {1'b0, c_q.output_w}; end
        4'd6:  begin sh_mul_a_c = red_len_q;               sh_mul_b_c = {1'b0, c_q.kernel_h}; end
        4'd7:  begin sh_mul_a_c = cache_cfg_bytes_q;       sh_mul_b_c = pix_bytes_w; end
        4'd8:  begin sh_mul_a_c = row_bytes_q;             sh_mul_b_c = {1'b0, c_q.stride_h}; end
        4'd9:  begin sh_mul_a_c = row_bytes_q;             sh_mul_b_c = {1'b0, c_q.dilation_h}; end
        4'd10: begin sh_mul_a_c = stride_x_bytes_q;        sh_mul_b_c = {1'b0, c_q.output_w - 16'd1}; end
        4'd11: begin sh_mul_a_c = dil_x_bytes_q;           sh_mul_b_c = {1'b0, c_q.kernel_w - 16'd1}; end
        4'd12: begin sh_mul_a_c = row_bytes_q;             sh_mul_b_c = {1'b0, c_q.pad_top}; end
        default: begin sh_mul_a_c = {15'd0, pix_bytes_w};  sh_mul_b_c = {1'b0, c_q.pad_left}; end
      endcase
    end else if (st_q == ST_INIT_A) begin
      unique case (mul_step_q)
        4'd0:  begin sh_mul_a_c = {16'd0, saved_p0_oy_q};  sh_mul_b_c = {1'b0, c_q.stride_h}; end
        4'd1:  begin sh_mul_a_c = {16'd0, saved_p0_ox_q};  sh_mul_b_c = {1'b0, c_q.stride_w}; end
        4'd2:  begin sh_mul_a_c = stride_y_bytes_q;        sh_mul_b_c = {1'b0, saved_p0_oy_q}; end
        4'd3:  begin sh_mul_a_c = stride_x_bytes_q;        sh_mul_b_c = {1'b0, saved_p0_ox_q}; end
        4'd4:  begin sh_mul_a_c = {16'd0, saved_q0_ky_q};  sh_mul_b_c = {1'b0, c_q.dilation_h}; end
        4'd5:  begin sh_mul_a_c = {16'd0, saved_q0_kx_q};  sh_mul_b_c = {1'b0, c_q.dilation_w}; end
        4'd6:  begin sh_mul_a_c = dil_y_bytes_q;           sh_mul_b_c = {1'b0, saved_q0_ky_q}; end
        default: begin sh_mul_a_c = dil_x_bytes_q;         sh_mul_b_c = {1'b0, saved_q0_kx_q}; end
      endcase
    end
  end

  // --------------------------------------------------------------------------
  // 3. Stage 0 步进器状态（当前行 p 与当前列 q）
  // --------------------------------------------------------------------------
  logic [RW-1:0]      cur_row_q;
  logic [RW-1:0]      cur_col_q;
  logic [15:0]        cur_oy_q, cur_ox_q;
  logic signed [17:0] cur_iy_q, cur_ix_q;
  logic [31:0]        cur_p_addr_q;

  logic [15:0]        cur_ky_q, cur_kx_q, cur_ch_q;
  logic signed [17:0] cur_dy_q, cur_dx_q;
  logic [31:0]        cur_q_off_q;

  // --------------------------------------------------------------------------
  // 4. Stage 1 寄存级（彻底切断坐标步进到缓存查表的组合路径）
  // --------------------------------------------------------------------------
  logic               s1_valid_q;
  logic [CW-1:0]      s1_row_q;
  logic [CW-1:0]      s1_col_q;
  logic [LANES-1:0]   s1_mask_q;
  logic               s1_is_pad_q;
  logic               s1_last_q;
  logic [31:0]        s1_byte_addr_q;
  logic [OFF_W-1:0]   s1_byte_off_q;

  // --------------------------------------------------------------------------
  // 5. 共享 2-bit/cycle 串行除模单元
  // --------------------------------------------------------------------------
  logic        div_start;
  logic [31:0] div_dividend;
  logic [15:0] div_divisor;
  logic        div_busy;
  logic        div_done;
  logic [31:0] div_quot;
  logic [15:0] div_rem;

  conv_serial_divmod u_divmod (
    .clk         (clk),
    .rst_n       (rst_n),
    .i_start     (div_start),
    .i_dividend  (div_dividend),
    .i_divisor   (div_divisor),
    .o_busy      (div_busy),
    .o_done      (div_done),
    .o_quotient  (div_quot),
    .o_remainder (div_rem)
  );

  // --------------------------------------------------------------------------
  // 6. 紧凑低延迟缓存引擎
  // --------------------------------------------------------------------------
  logic                 cache_cfg_ready;
  logic                 cache_req_valid;
  logic                 cache_req_ready;
  logic [31:0]          cache_req_addr;
  logic                 cache_rsp_valid;
  logic                 cache_rsp_ready;
  logic [BUS_WIDTH-1:0] cache_rsp_data;
  logic                 cache_rsp_error;
  logic                 cache_idle;

  conv_windowed_cache #(
    .SETS                (CACHE_SETS),
    .WAYS                (CACHE_WAYS),
    .LINE_BYTES          (LINE_BYTES),
    .BUS_WIDTH           (BUS_WIDTH),
    .READ_WIDTH          (BUS_WIDTH),
    .DMA_MAX_BYTES       (DMA_MAX_BYTES),
    .RESPONSE_DEPTH      (CACHE_RESPONSE_DEPTH),
    .ENABLE_NEXT_USE_OPT (1'b0),
    .ENABLE_REFILL_MERGE (1'b1)
  ) u_cache (
    .clk              (clk),
    .rst_n            (rst_n),
    .cfg_valid        (cache_cfg_valid_q),
    .cfg_ready        (cache_cfg_ready),
    .cfg_base         (c_q.input_base),
    .cfg_bytes        (cache_cfg_bytes_q),
    .cfg_bypass       (c_q.bypass_cache),
    .cfg_prefetch     (c_q.prefetch_enable),
    .req_valid        (cache_req_valid),
    .req_ready        (cache_req_ready),
    .req_addr         (cache_req_addr),
    .req_window_index (32'd0),
    .req_hint_valid   (1'b0),
    .req_hint_key     (16'd0),
    .rsp_valid        (cache_rsp_valid),
    .rsp_ready        (cache_rsp_ready),
    .rsp_data         (cache_rsp_data),
    .rsp_error        (cache_rsp_error),
    .idle             (cache_idle),
    .arvalid          (arvalid),
    .arready          (arready),
    .araddr           (araddr),
    .arlen            (arlen),
    .arsize           (arsize),
    .arburst          (arburst),
    .rvalid           (rvalid),
    .rready           (rready),
    .rdata            (rdata),
    .rresp            (rresp),
    .rlast            (rlast)
  );

  // --------------------------------------------------------------------------
  // 7. 4 项解耦元数据 FIFO（Stage 1 -> Stage 2）
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic [CW-1:0]    row;
    logic [CW-1:0]    col;
    logic [LANES-1:0] mask;
    logic [OFF_W-1:0] byte_off;
    logic             is_pad;
    logic             last;
  } beat_meta_t;

  beat_meta_t          meta_fifo_q [META_DEPTH];
  logic [META_AW-1:0]  meta_wptr_q;
  logic [META_AW-1:0]  meta_rptr_q;
  logic [META_AW:0]    meta_cnt_q;

  wire meta_full  = (meta_cnt_q == (META_AW+1)'(META_DEPTH));
  wire meta_empty = (meta_cnt_q == '0);
  beat_meta_t meta_head;
  assign meta_head = meta_fifo_q[meta_rptr_q];

  // Stage 1 推送至元数据 FIFO（非 pad 拍同时发射缓存读请求）
  wire s1_can_issue    = s1_valid_q && !meta_full && (s1_is_pad_q || cache_req_ready);
  assign cache_req_valid = s1_valid_q && !s1_is_pad_q && !meta_full;
  assign cache_req_addr  = {s1_byte_addr_q[31:OFF_W], {OFF_W{1'b0}}};

  // Stage 2 消费条件：pad 拍无需等待缓存响应，有效拍与缓存响应对齐消费
  wire out_can_pop       = !meta_empty && !stream_err_q && (meta_head.is_pad || cache_rsp_valid);
  wire out_err_pop       = !meta_empty && !stream_err_q && !meta_head.is_pad && cache_rsp_valid && cache_rsp_error;
  wire out_wr_valid_int  = out_can_pop && !out_err_pop;
  wire out_wr_fire       = out_wr_valid_int && wr_ready;
  wire meta_pop          = out_wr_fire || out_err_pop || (stream_err_q && !meta_empty && (meta_head.is_pad || cache_rsp_valid));
  assign cache_rsp_ready = !meta_empty && !meta_head.is_pad &&
                           (stream_err_q || out_err_pop || wr_ready);

  // Stage 2 流式对齐打包器
  conv_stream_formatter #(
    .LANES     (EFF_LANES),
    .BUS_WIDTH (BUS_WIDTH)
  ) u_fmt (
    .i_word_data    (cache_rsp_data),
    .i_byte_off     (meta_head.byte_off),
    .i_lane_mask    (meta_head.mask[EFF_LANES-1:0]),
    .i_is_pad       (meta_head.is_pad),
    .i_input_s16    (c_q.input_s16),
    .i_input_offset (c_q.input_offset),
    .o_data         (wr_data[0:EFF_LANES-1])
  );

  for (genvar g = EFF_LANES; g < LANES; g++) begin : g_pad_extra_lanes
    assign wr_data[g] = 16'sd0;
  end

  assign wr_valid = out_wr_valid_int;
  assign wr_slot  = t_slot_q;
  assign wr_row   = meta_head.row;
  assign wr_col   = meta_head.col;
  assign wr_mask  = meta_head.mask;
  assign wr_last  = meta_head.last;

  // --------------------------------------------------------------------------
  // 8. 配置与描述符校验组合逻辑
  // --------------------------------------------------------------------------
  logic cfg_dims_nz;
  logic cfg_grp_ok;
  logic cfg_fmt_ok;
  logic cfg_basic_valid;
  logic [32:0] cfg_end_addr_33;

  always_comb begin
    cfg_dims_nz = (cfg.input_h != 16'd0) && (cfg.input_w != 16'd0) && (cfg.input_c != 16'd0) &&
                  (cfg.group_c != 16'd0) && (cfg.kernel_h != 16'd0) && (cfg.kernel_w != 16'd0) &&
                  (cfg.output_h != 16'd0) && (cfg.output_w != 16'd0) &&
                  (cfg.stride_h != 16'd0) && (cfg.stride_w != 16'd0) &&
                  (cfg.dilation_h != 16'd0) && (cfg.dilation_w != 16'd0);
    cfg_grp_ok = ({1'b0, cfg.group_offset} + {1'b0, cfg.group_c}) <= {1'b0, cfg.input_c};
    if (cfg.input_s16) begin
      cfg_fmt_ok = (cfg.input_offset == 16'sd0) && !cfg.input_base[0];
    end else begin
      cfg_fmt_ok = ($signed(cfg.input_offset) >= -16'sd127) && ($signed(cfg.input_offset) <= 16'sd128);
    end
    cfg_basic_valid = cfg_dims_nz && cfg_grp_ok && cfg_fmt_ok;
    cfg_end_addr_33 = {1'b0, c_q.input_base} + {1'b0, cache_cfg_bytes_q};
  end

  logic [RW-1:0] tile_cols_eff;
  logic [31:0]   tile_rem_q;
  logic [RW-1:0] tile_active_cols_c;
  logic          tile_desc_ok;

  always_comb begin
    tile_cols_eff = (tile_cols == '0) ? RW'(SIZE) : tile_cols;
    tile_rem_q    = (tile_q0 < red_len_q) ? (red_len_q - tile_q0) : 32'd0;
    tile_active_cols_c = (tile_rem_q < {{(32-RW){1'b0}}, tile_cols_eff}) ?
                         tile_rem_q[RW-1:0] : tile_cols_eff;
    tile_desc_ok = cfg_valid_q && !error_q &&
                   (tile_rows != '0) && (tile_rows <= RW'(SIZE)) &&
                   (tile_cols <= RW'(SIZE)) &&
                   (tile_q0 < red_len_q) &&
                   ({1'b0, tile_p0} + {{(33-RW){1'b0}}, tile_rows} <= {1'b0, pos_count_q});
  end

  // --------------------------------------------------------------------------
  // 9. Stage 0 步进组合计算（单拍输出宽度、掩码、越界与下拍坐标）
  // --------------------------------------------------------------------------
  logic               s0_can_advance;
  logic signed [17:0] s0_in_y;
  logic signed [17:0] s0_in_x;
  logic               s0_past_active;
  logic               s0_oob_coord;
  logic               s0_is_pad;
  logic [31:0]        s0_byte_addr;
  logic [OFF_W-1:0]   s0_byte_off;
  logic [RW-1:0]      s0_cols_rem_tile;
  logic [RW-1:0]      s0_cols_rem_act;
  logic [15:0]        s0_ch_rem;
  logic [3:0]         s0_word_cap;
  logic [3:0]         s0_max_lanes;
  logic [3:0]         s0_step_cols;
  logic [LANES-1:0]   s0_beat_mask;
  logic               s0_row_done;
  logic               s0_tile_last;

  // 下拍 q 坐标增量（完全无乘法）
  logic [15:0]        nxt_ch, nxt_kx, nxt_ky;
  logic signed [17:0] nxt_dx, nxt_dy;
  logic [31:0]        nxt_q_off;

  // 下一行 p 坐标增量（完全无乘法）
  logic [15:0]        nxt_ox, nxt_oy;
  logic signed [17:0] nxt_ix, nxt_iy;
  logic [31:0]        nxt_p_addr;

  assign s0_can_advance = (st_q == ST_STREAM) && (!s1_valid_q || s1_can_issue);

  always_comb begin
    logic [3:0]  lim_a;
    logic [3:0]  lim_b;
    logic [3:0]  step_bytes;
    logic [31:0] q_off_plus_step;

    s0_in_y        = cur_iy_q + cur_dy_q;
    s0_in_x        = cur_ix_q + cur_dx_q;
    s0_past_active = (cur_col_q >= t_active_cols_q);
    s0_oob_coord   = (s0_in_y < 18'sd0) || (s0_in_y >= $signed({2'b00, c_q.input_h})) ||
                     (s0_in_x < 18'sd0) || (s0_in_x >= $signed({2'b00, c_q.input_w}));
    s0_is_pad      = s0_past_active || s0_oob_coord;

    s0_byte_addr = cur_p_addr_q + cur_q_off_q;
    s0_byte_off  = s0_byte_addr[OFF_W-1:0];

    s0_cols_rem_tile = t_cols_q - cur_col_q;
    s0_cols_rem_act  = s0_past_active ? '0 : (t_active_cols_q - cur_col_q);
    s0_ch_rem        = c_q.group_c - cur_ch_q;

    // 单拍最大宽度：窄模式受限于 NARROW_LANES，正常模式受限于 LANES（S16 有效数据拍由 s0_word_cap 限制为 <= BUS_BYTES/2，pad 拍满宽输出）
    if (t_narrow_q) begin
      s0_max_lanes = (LANES < NARROW_LANES) ? 4'(LANES) : 4'(NARROW_LANES);
    end else begin
      s0_max_lanes = 4'(LANES);
    end

    if (c_q.input_s16) begin
      s0_word_cap = (4'(BUS_BYTES) - 4'(s0_byte_off)) >> 1;
      if (s0_word_cap == 4'd0) s0_word_cap = 4'd1;
    end else begin
      s0_word_cap = 4'(BUS_BYTES) - 4'(s0_byte_off);
    end

    // 计算本拍推进列数 s0_step_cols
    lim_a = 4'd1;
    lim_b = 4'd1;
    if (s0_past_active) begin
      // 超过有效归约长度的填充列，直接按最大宽度快速填充至 tile_cols
      lim_a = (s0_cols_rem_tile < RW'(s0_max_lanes)) ? 4'(s0_cols_rem_tile) : s0_max_lanes;
      s0_step_cols = (lim_a == 4'd0) ? 4'd1 : lim_a;
    end else if (s0_oob_coord) begin
      // 空间越界（padding）无需读缓存，受限于 active_cols 与当前 (ky, kx) 剩余通道数
      lim_a = (s0_cols_rem_act < RW'(s0_max_lanes)) ? 4'(s0_cols_rem_act) : s0_max_lanes;
      lim_b = (s0_ch_rem < 16'(lim_a)) ? s0_ch_rem[3:0] : lim_a;
      s0_step_cols = (lim_b == 4'd0) ? 4'd1 : lim_b;
    end else begin
      // 有效数据拍：受限于 active_cols、当前像素剩余通道、字内剩余字节数与 max_lanes
      lim_a = (s0_cols_rem_act < RW'(s0_max_lanes)) ? 4'(s0_cols_rem_act) : s0_max_lanes;
      lim_b = (s0_ch_rem < 16'(lim_a)) ? s0_ch_rem[3:0] : lim_a;
      s0_step_cols = (s0_word_cap < lim_b) ? s0_word_cap : lim_b;
      if (s0_step_cols == 4'd0) s0_step_cols = 4'd1;
    end

    s0_beat_mask = '0;
    for (int l = 0; l < LANES; l++) begin
      s0_beat_mask[l] = (4'(l) < s0_step_cols);
    end

    s0_row_done  = (cur_col_q + RW'(s0_step_cols) >= t_cols_q);
    s0_tile_last = s0_row_done && ((cur_row_q + RW'(1)) >= t_rows_q);

    // 计算下拍 q 坐标（仅在 !s0_past_active 时推进；共享单次 step_bytes 加法）
    step_bytes = c_q.input_s16 ? (s0_step_cols << 1) : s0_step_cols;
    nxt_ch    = cur_ch_q;
    nxt_kx    = cur_kx_q;
    nxt_ky    = cur_ky_q;
    nxt_dx    = cur_dx_q;
    nxt_dy    = cur_dy_q;
    nxt_q_off = cur_q_off_q;

    q_off_plus_step = cur_q_off_q + {28'd0, step_bytes};
    if (!s0_past_active) begin
      if ((cur_ch_q + {12'd0, s0_step_cols}) < c_q.group_c) begin
        nxt_ch    = cur_ch_q + {12'd0, s0_step_cols};
        nxt_q_off = q_off_plus_step;
      end else begin
        nxt_ch = 16'd0;
        if ((cur_kx_q + 16'd1) < c_q.kernel_w) begin
          nxt_kx    = cur_kx_q + 16'd1;
          nxt_dx    = cur_dx_q + $signed({2'b00, c_q.dilation_w});
          nxt_q_off = q_off_plus_step + ch_wrap_bytes_q;
        end else begin
          nxt_kx    = 16'd0;
          nxt_dx    = 18'sd0;
          nxt_ky    = cur_ky_q + 16'd1;
          nxt_dy    = cur_dy_q + $signed({2'b00, c_q.dilation_h});
          nxt_q_off = q_off_plus_step + kx_wrap_bytes_q;
        end
      end
    end

    // 计算下一行 p 坐标（ox+1 或换行 oy+1）
    if ((cur_ox_q + 16'd1) < c_q.output_w) begin
      nxt_ox     = cur_ox_q + 16'd1;
      nxt_oy     = cur_oy_q;
      nxt_ix     = cur_ix_q + $signed({2'b00, c_q.stride_w});
      nxt_iy     = cur_iy_q;
      nxt_p_addr = cur_p_addr_q + stride_x_bytes_q;
    end else begin
      nxt_ox     = 16'd0;
      nxt_oy     = cur_oy_q + 16'd1;
      nxt_ix     = -$signed({2'b00, c_q.pad_left});
      nxt_iy     = cur_iy_q + $signed({2'b00, c_q.stride_h});
      nxt_p_addr = cur_p_addr_q + ox_wrap_bytes_q;
    end
  end

  // --------------------------------------------------------------------------
  // 10. 1-Tile 连续性快速匹配信号
  // --------------------------------------------------------------------------
  wire hit_p0 = saved_p0_v_q && (tile_p0 == saved_p0_idx_q);
  wire hit_pn = saved_pn_v_q && (tile_p0 == saved_pn_idx_q);
  wire hit_q0 = saved_q0_v_q && (tile_q0 == saved_q0_idx_q);
  wire hit_qn = saved_qn_v_q && (tile_q0 == saved_qn_idx_q);
  wire hit_p_zero = (tile_p0 == 32'd0);
  wire hit_q_zero = (tile_q0 == 32'd0);

  // --------------------------------------------------------------------------
  // 11. 顶层握手与状态机时序逻辑
  // --------------------------------------------------------------------------
  assign cfg_ready  = (st_q == ST_IDLE) && !cache_cfg_valid_q && cache_idle && meta_empty && !s1_valid_q;
  assign tile_ready = (st_q == ST_IDLE) && !cache_cfg_valid_q && cache_idle && meta_empty && !s1_valid_q &&
                      cfg_valid_q && !error_q;
  assign tile_done  = tile_done_q;
  assign tile_error = tile_error_q;
  assign error      = error_q;
  assign busy       = !cfg_ready;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q              <= ST_IDLE;
      c_q               <= '0;
      cfg_valid_q       <= 1'b0;
      error_q           <= 1'b0;
      tile_done_q       <= 1'b0;
      tile_error_q      <= 1'b0;
      stream_err_q      <= 1'b0;
      pos_count_q       <= 32'd0;
      red_len_q         <= 32'd0;
      row_bytes_q       <= 32'd0;
      stride_x_bytes_q  <= 32'd0;
      stride_y_bytes_q  <= 32'd0;
      dil_x_bytes_q     <= 32'd0;
      dil_y_bytes_q     <= 32'd0;
      ox_wrap_bytes_q   <= 32'd0;
      kx_wrap_bytes_q   <= 32'd0;
      base_pad_addr_q   <= 32'd0;
      ch_wrap_bytes_q   <= 32'd0;
      cfg_basic_ok_q    <= 1'b0;
      mul_step_q        <= 4'd0;
      mul_issuing_q     <= 1'b0;
      mul_v1_q          <= 1'b0;
      mul_s1_q          <= 4'd0;
      mul_v2_q          <= 1'b0;
      mul_s2_q          <= 4'd0;
      sh_mul_a_q        <= 32'd0;
      sh_mul_b_q        <= 17'd0;
      sh_mul_p_q        <= 49'd0;
      cache_cfg_valid_q <= 1'b0;
      cache_cfg_bytes_q <= 32'd0;
      t_rows_q          <= '0;
      t_cols_q          <= '0;
      t_active_cols_q   <= '0;
      t_slot_q          <= '0;
      t_narrow_q        <= 1'b0;
      need_div_p_q      <= 1'b0;
      need_div_q_q      <= 1'b0;
      saved_p0_v_q      <= 1'b0; saved_pn_v_q <= 1'b0;
      saved_p0_idx_q    <= 32'd0; saved_pn_idx_q <= 32'd0;
      saved_p0_oy_q     <= 16'd0; saved_p0_ox_q <= 16'd0;
      saved_pn_oy_q     <= 16'd0; saved_pn_ox_q <= 16'd0;
      saved_p0_iy_q     <= 18'sd0; saved_p0_ix_q <= 18'sd0;
      saved_pn_iy_q     <= 18'sd0; saved_pn_ix_q <= 18'sd0;
      saved_p0_addr_q   <= 32'd0; saved_pn_addr_q <= 32'd0;
      saved_q0_v_q      <= 1'b0; saved_qn_v_q <= 1'b0;
      saved_q0_idx_q    <= 32'd0; saved_qn_idx_q <= 32'd0;
      saved_q0_ky_q     <= 16'd0; saved_q0_kx_q <= 16'd0; saved_q0_ch_q <= 16'd0;
      saved_qn_ky_q     <= 16'd0; saved_qn_kx_q <= 16'd0; saved_qn_ch_q <= 16'd0;
      saved_q0_dy_q     <= 18'sd0; saved_q0_dx_q <= 18'sd0;
      saved_qn_dy_q     <= 18'sd0; saved_qn_dx_q <= 18'sd0;
      saved_q0_off_q    <= 32'd0; saved_qn_off_q <= 32'd0;
      cur_row_q         <= '0; cur_col_q <= '0;
      cur_oy_q          <= 16'd0; cur_ox_q <= 16'd0;
      cur_iy_q          <= 18'sd0; cur_ix_q <= 18'sd0;
      cur_p_addr_q      <= 32'd0;
      cur_ky_q          <= 16'd0; cur_kx_q <= 16'd0; cur_ch_q <= 16'd0;
      cur_dy_q          <= 18'sd0; cur_dx_q <= 18'sd0;
      cur_q_off_q       <= 32'd0;
      s1_valid_q        <= 1'b0;
      s1_row_q          <= '0; s1_col_q <= '0;
      s1_mask_q         <= '0; s1_is_pad_q <= 1'b0; s1_last_q <= 1'b0;
      s1_byte_addr_q    <= 32'd0; s1_byte_off_q <= '0;
      for (int i = 0; i < META_DEPTH; i++) begin
        meta_fifo_q[i] <= '0;
      end
      meta_wptr_q       <= '0; meta_rptr_q <= '0; meta_cnt_q <= '0;
      div_start         <= 1'b0;
      div_dividend      <= 32'd0;
      div_divisor       <= 16'd1;
    end else begin
      tile_done_q       <= 1'b0;
      tile_error_q      <= 1'b0;
      div_start         <= 1'b0;
      cache_cfg_valid_q <= 1'b0;

      // 元数据 FIFO 推送与弹出
      if (s1_can_issue) begin
        meta_fifo_q[meta_wptr_q] <= beat_meta_t'{
          row:      s1_row_q,
          col:      s1_col_q,
          mask:     s1_mask_q,
          byte_off: s1_byte_off_q,
          is_pad:   s1_is_pad_q,
          last:     s1_last_q
        };
        meta_wptr_q <= meta_wptr_q + META_AW'(1);
      end
      if (meta_pop) begin
        meta_rptr_q <= meta_rptr_q + META_AW'(1);
      end
      meta_cnt_q <= meta_cnt_q + {{META_AW{1'b0}}, s1_can_issue} - {{META_AW{1'b0}}, meta_pop};

      // Stage 1 消费更新
      if (s1_can_issue && !s0_can_advance) begin
        s1_valid_q <= 1'b0;
      end

      // 捕获 AXI 读错误
      if (out_err_pop) begin
        stream_err_q <= 1'b1;
      end

      // 主状态机
      case (st_q)
        ST_IDLE: begin
          if (cfg_valid && cfg_ready) begin
            c_q            <= cfg;
            cfg_basic_ok_q <= cfg_basic_valid;
            cfg_valid_q    <= 1'b0;
            error_q        <= 1'b0;
            saved_p0_v_q   <= 1'b0;
            saved_pn_v_q   <= 1'b0;
            saved_q0_v_q   <= 1'b0;
            saved_qn_v_q   <= 1'b0;
            mul_step_q    <= 4'd0;
            mul_issuing_q <= 1'b1;
            mul_v1_q      <= 1'b0;
            mul_v2_q      <= 1'b0;
            st_q          <= ST_CFG1;
          end else if (tile_valid && tile_ready) begin
            if (!tile_desc_ok) begin
              tile_error_q <= 1'b1;
              error_q      <= 1'b1;
            end else begin
              saved_p0_v_q    <= 1'b1;
              saved_p0_idx_q  <= tile_p0;
              saved_q0_v_q    <= 1'b1;
              saved_q0_idx_q  <= tile_q0;
              t_rows_q        <= tile_rows;
              t_cols_q        <= tile_cols_eff;
              t_active_cols_q <= tile_active_cols_c;
              t_slot_q        <= tile_slot;
              t_narrow_q      <= tile_narrow;
              stream_err_q    <= 1'b0;

              // 检查 p0 1-tile 连续性（直接复用 saved_p0_*，0 气泡直达）
              if (hit_p0) begin
                need_div_p_q <= 1'b0;
              end else if (hit_pn) begin
                saved_p0_oy_q   <= saved_pn_oy_q;
                saved_p0_ox_q   <= saved_pn_ox_q;
                saved_p0_iy_q   <= saved_pn_iy_q;
                saved_p0_ix_q   <= saved_pn_ix_q;
                saved_p0_addr_q <= saved_pn_addr_q;
                need_div_p_q    <= 1'b0;
              end else if (hit_p_zero) begin
                saved_p0_oy_q   <= 16'd0;
                saved_p0_ox_q   <= 16'd0;
                saved_p0_iy_q   <= -$signed({2'b00, c_q.pad_top});
                saved_p0_ix_q   <= -$signed({2'b00, c_q.pad_left});
                saved_p0_addr_q <= base_pad_addr_q;
                need_div_p_q    <= 1'b0;
              end else begin
                need_div_p_q    <= 1'b1;
              end

              // 检查 q0 1-tile 连续性（直接复用 saved_q0_*，0 气泡直达）
              if (hit_q0) begin
                need_div_q_q <= 1'b0;
              end else if (hit_qn) begin
                saved_q0_ky_q  <= saved_qn_ky_q;
                saved_q0_kx_q  <= saved_qn_kx_q;
                saved_q0_ch_q  <= saved_qn_ch_q;
                saved_q0_dy_q  <= saved_qn_dy_q;
                saved_q0_dx_q  <= saved_qn_dx_q;
                saved_q0_off_q <= saved_qn_off_q;
                need_div_q_q   <= 1'b0;
              end else if (hit_q_zero) begin
                saved_q0_ky_q  <= 16'd0;
                saved_q0_kx_q  <= 16'd0;
                saved_q0_ch_q  <= 16'd0;
                saved_q0_dy_q  <= 18'sd0;
                saved_q0_dx_q  <= 18'sd0;
                saved_q0_off_q <= 32'd0;
                need_div_q_q   <= 1'b0;
              end else begin
                need_div_q_q   <= 1'b1;
              end

              // 路由：全命中直接进入 ST_STREAM（0 周期坐标恢复气泡！）
              if ((hit_p0 || hit_pn || hit_p_zero) && (hit_q0 || hit_qn || hit_q_zero)) begin
                cur_row_q <= '0;
                cur_col_q <= '0;

                if (hit_p0) begin
                  cur_oy_q     <= saved_p0_oy_q; cur_ox_q <= saved_p0_ox_q;
                  cur_iy_q     <= saved_p0_iy_q; cur_ix_q <= saved_p0_ix_q;
                  cur_p_addr_q <= saved_p0_addr_q;
                end else if (hit_pn) begin
                  cur_oy_q     <= saved_pn_oy_q; cur_ox_q <= saved_pn_ox_q;
                  cur_iy_q     <= saved_pn_iy_q; cur_ix_q <= saved_pn_ix_q;
                  cur_p_addr_q <= saved_pn_addr_q;
                end else begin
                  cur_oy_q     <= 16'd0; cur_ox_q <= 16'd0;
                  cur_iy_q     <= -$signed({2'b00, c_q.pad_top});
                  cur_ix_q     <= -$signed({2'b00, c_q.pad_left});
                  cur_p_addr_q <= base_pad_addr_q;
                end

                if (hit_q0) begin
                  cur_ky_q    <= saved_q0_ky_q; cur_kx_q <= saved_q0_kx_q; cur_ch_q <= saved_q0_ch_q;
                  cur_dy_q    <= saved_q0_dy_q; cur_dx_q <= saved_q0_dx_q;
                  cur_q_off_q <= saved_q0_off_q;
                end else if (hit_qn) begin
                  cur_ky_q    <= saved_qn_ky_q; cur_kx_q <= saved_qn_kx_q; cur_ch_q <= saved_qn_ch_q;
                  cur_dy_q    <= saved_qn_dy_q; cur_dx_q <= saved_qn_dx_q;
                  cur_q_off_q <= saved_qn_off_q;
                end else begin
                  cur_ky_q    <= 16'd0; cur_kx_q <= 16'd0; cur_ch_q <= 16'd0;
                  cur_dy_q    <= 18'sd0; cur_dx_q <= 18'sd0;
                  cur_q_off_q <= 32'd0;
                end

                st_q <= ST_STREAM;
              end else if (!(hit_p0 || hit_pn || hit_p_zero)) begin
                div_start    <= 1'b1;
                div_dividend <= tile_p0;
                div_divisor  <= c_q.output_w;
                st_q         <= ST_DIV_P;
              end else begin
                div_start    <= 1'b1;
                div_dividend <= tile_q0;
                div_divisor  <= c_q.group_c;
                st_q         <= ST_DIV_Q1;
              end
            end
          end
        end

        ST_CFG1: begin
          // Stage M0 -> M1: 寄存乘法输入
          if (mul_issuing_q) begin
            sh_mul_a_q <= sh_mul_a_c;
            sh_mul_b_q <= sh_mul_b_c;
            mul_v1_q   <= 1'b1;
            mul_s1_q   <= mul_step_q;
            if (mul_step_q == 4'd13) begin
              mul_issuing_q <= 1'b0;
              mul_step_q    <= 4'd0;
            end else begin
              mul_step_q <= mul_step_q + 4'd1;
            end
          end else begin
            mul_v1_q <= 1'b0;
          end

          // Stage M1 -> M2: 寄存 32x17 乘积
          if (mul_v1_q) begin
            sh_mul_p_q <= 49'(sh_mul_a_q) * 49'(sh_mul_b_q);
          end
          mul_v2_q <= mul_v1_q;
          mul_s2_q <= mul_s1_q;

          // Stage M2: 从已寄存乘积提交配置与溢出判定
          if (mul_v2_q) begin
            unique case (mul_s2_q)
              4'd0: begin
                red_len_q       <= sh_mul_p_q[31:0];
                base_pad_addr_q <= c_q.input_base + {15'd0, group_off_bytes_w};
              end
              4'd1:  cache_cfg_bytes_q <= sh_mul_p_q[31:0];
              4'd2:  row_bytes_q       <= sh_mul_p_q[31:0];
              4'd3:  stride_x_bytes_q  <= sh_mul_p_q[31:0];
              4'd4:  dil_x_bytes_q     <= sh_mul_p_q[31:0];
              4'd5: begin
                pos_count_q     <= sh_mul_p_q[31:0];
                ch_wrap_bytes_q <= dil_x_bytes_q - {15'd0, group_c_bytes_w};
              end
              4'd6: begin
                red_len_q      <= sh_mul_p_q[31:0];
                cfg_basic_ok_q <= cfg_basic_ok_q && (sh_mul_p_q[47:32] == 16'd0);
              end
              4'd7: begin
                cache_cfg_bytes_q <= sh_mul_p_q[31:0];
                cfg_basic_ok_q    <= cfg_basic_ok_q && (sh_mul_p_q[48:32] == 17'd0);
              end
              4'd8:  stride_y_bytes_q <= sh_mul_p_q[31:0];
              4'd9:  dil_y_bytes_q    <= sh_mul_p_q[31:0];
              4'd10: ox_wrap_bytes_q  <= sh_mul_p_q[31:0];
              4'd11: kx_wrap_bytes_q  <= sh_mul_p_q[31:0];
              4'd12: base_pad_addr_q  <= base_pad_addr_q - sh_mul_p_q[31:0];
              default: begin
                base_pad_addr_q <= base_pad_addr_q - sh_mul_p_q[31:0];
                st_q            <= ST_CFG4;
              end
            endcase
          end
        end

        ST_CFG4: begin
          ox_wrap_bytes_q <= stride_y_bytes_q - ox_wrap_bytes_q;
          kx_wrap_bytes_q <= dil_y_bytes_q - kx_wrap_bytes_q - {15'd0, group_c_bytes_w};
          if (cfg_basic_ok_q && !cfg_end_addr_33[32]) begin
            cfg_valid_q       <= 1'b1;
            error_q           <= 1'b0;
            cache_cfg_valid_q <= 1'b1;
          end else begin
            cfg_valid_q <= 1'b0;
            error_q     <= 1'b1;
          end
          st_q <= ST_IDLE;
        end

        ST_DIV_P: begin
          if (div_done) begin
            saved_p0_oy_q <= div_quot[15:0];
            saved_p0_ox_q <= div_rem;
            if (need_div_q_q) begin
              div_start    <= 1'b1;
              div_dividend <= saved_q0_idx_q;
              div_divisor  <= c_q.group_c;
              st_q         <= ST_DIV_Q1;
            end else begin
              mul_step_q    <= 4'd0;
              mul_issuing_q <= 1'b1;
              mul_v1_q      <= 1'b0;
              mul_v2_q      <= 1'b0;
              st_q          <= ST_INIT_A;
            end
          end
        end

        ST_DIV_Q1: begin
          if (div_done) begin
            saved_q0_ch_q <= div_rem;
            div_start     <= 1'b1;
            div_dividend  <= div_quot;
            div_divisor   <= c_q.kernel_w;
            st_q          <= ST_DIV_Q2;
          end
        end

        ST_DIV_Q2: begin
          if (div_done) begin
            saved_q0_ky_q <= div_quot[15:0];
            saved_q0_kx_q <= div_rem;
            mul_step_q    <= need_div_p_q ? 4'd0 : 4'd4;
            mul_issuing_q <= 1'b1;
            mul_v1_q      <= 1'b0;
            mul_v2_q      <= 1'b0;
            st_q          <= ST_INIT_A;
          end
        end

        ST_INIT_A: begin
          // Stage M0 -> M1
          if (mul_issuing_q) begin
            sh_mul_a_q <= sh_mul_a_c;
            sh_mul_b_q <= sh_mul_b_c;
            mul_v1_q   <= 1'b1;
            mul_s1_q   <= mul_step_q;
            if (mul_step_q == 4'd3) begin
              if (need_div_q_q) begin
                mul_step_q <= 4'd4;
              end else begin
                mul_issuing_q <= 1'b0;
                mul_step_q    <= 4'd0;
              end
            end else if (mul_step_q == 4'd7) begin
              mul_issuing_q <= 1'b0;
              mul_step_q    <= 4'd0;
            end else begin
              mul_step_q <= mul_step_q + 4'd1;
            end
          end else begin
            mul_v1_q <= 1'b0;
          end

          // Stage M1 -> M2
          if (mul_v1_q) begin
            sh_mul_p_q <= 49'(sh_mul_a_q) * 49'(sh_mul_b_q);
          end
          mul_v2_q <= mul_v1_q;
          mul_s2_q <= mul_s1_q;

          // Stage M2
          if (mul_v2_q) begin
            unique case (mul_s2_q)
              4'd0: begin
                saved_p0_iy_q   <= $signed({2'b00, sh_mul_p_q[15:0]}) - $signed({2'b00, c_q.pad_top});
                saved_p0_addr_q <= base_pad_addr_q;
              end
              4'd1: saved_p0_ix_q   <= $signed({2'b00, sh_mul_p_q[15:0]}) - $signed({2'b00, c_q.pad_left});
              4'd2: saved_p0_addr_q <= saved_p0_addr_q + sh_mul_p_q[31:0];
              4'd3: saved_p0_addr_q <= saved_p0_addr_q + sh_mul_p_q[31:0];
              4'd4: begin
                saved_q0_dy_q  <= $signed({2'b00, sh_mul_p_q[15:0]});
                saved_q0_off_q <= c_q.input_s16 ? {15'd0, saved_q0_ch_q, 1'b0} : {16'd0, saved_q0_ch_q};
              end
              4'd5: saved_q0_dx_q  <= $signed({2'b00, sh_mul_p_q[15:0]});
              4'd6: saved_q0_off_q <= saved_q0_off_q + sh_mul_p_q[31:0];
              default: saved_q0_off_q <= saved_q0_off_q + sh_mul_p_q[31:0];
            endcase
          end

          if (!mul_issuing_q && !mul_v1_q && !mul_v2_q) begin
            cur_oy_q     <= saved_p0_oy_q;
            cur_ox_q     <= saved_p0_ox_q;
            cur_iy_q     <= saved_p0_iy_q;
            cur_ix_q     <= saved_p0_ix_q;
            cur_p_addr_q <= saved_p0_addr_q;

            cur_ky_q     <= saved_q0_ky_q;
            cur_kx_q     <= saved_q0_kx_q;
            cur_ch_q     <= saved_q0_ch_q;
            cur_dy_q     <= saved_q0_dy_q;
            cur_dx_q     <= saved_q0_dx_q;
            cur_q_off_q  <= saved_q0_off_q;

            cur_row_q    <= '0;
            cur_col_q    <= '0;
            mul_step_q   <= 4'd0;
            st_q         <= ST_STREAM;
          end
        end

        ST_STREAM: begin
          if (s0_can_advance) begin
            // 寄存到 Stage 1
            s1_valid_q     <= 1'b1;
            s1_row_q       <= cur_row_q[CW-1:0];
            s1_col_q       <= cur_col_q[CW-1:0];
            s1_mask_q      <= s0_beat_mask;
            s1_is_pad_q    <= s0_is_pad;
            s1_last_q      <= s0_tile_last;
            s1_byte_addr_q <= s0_byte_addr;
            s1_byte_off_q  <= s0_byte_off;

            if (s0_row_done) begin
              // 在第 0 行末尾缓存 q_next（下一顺序 q tile 0 气泡直达）
              if ((cur_row_q == '0) && ((saved_q0_idx_q + {{(32-RW){1'b0}}, t_cols_q}) < red_len_q)) begin
                saved_qn_v_q   <= 1'b1;
                saved_qn_idx_q <= saved_q0_idx_q + {{(32-RW){1'b0}}, t_cols_q};
                saved_qn_ky_q  <= nxt_ky;
                saved_qn_kx_q  <= nxt_kx;
                saved_qn_ch_q  <= nxt_ch;
                saved_qn_dy_q  <= nxt_dy;
                saved_qn_dx_q  <= nxt_dx;
                saved_qn_off_q <= nxt_q_off;
              end

              if (s0_tile_last) begin
                // 在最后一行末尾缓存 p_next（下一顺序 p tile 0 气泡直达）
                if ((saved_p0_idx_q + {{(32-RW){1'b0}}, t_rows_q}) < pos_count_q) begin
                  saved_pn_v_q    <= 1'b1;
                  saved_pn_idx_q  <= saved_p0_idx_q + {{(32-RW){1'b0}}, t_rows_q};
                  saved_pn_oy_q   <= nxt_oy;
                  saved_pn_ox_q   <= nxt_ox;
                  saved_pn_iy_q   <= nxt_iy;
                  saved_pn_ix_q   <= nxt_ix;
                  saved_pn_addr_q <= nxt_p_addr;
                end
                st_q <= ST_DRAIN;
              end else begin
                // 换到下一行：复位 q 到 q0，p 步进到下一输出位置
                cur_row_q    <= cur_row_q + RW'(1);
                cur_col_q    <= '0;
                cur_oy_q     <= nxt_oy;
                cur_ox_q     <= nxt_ox;
                cur_iy_q     <= nxt_iy;
                cur_ix_q     <= nxt_ix;
                cur_p_addr_q <= nxt_p_addr;
                cur_ky_q     <= saved_q0_ky_q;
                cur_kx_q     <= saved_q0_kx_q;
                cur_ch_q     <= saved_q0_ch_q;
                cur_dy_q     <= saved_q0_dy_q;
                cur_dx_q     <= saved_q0_dx_q;
                cur_q_off_q  <= saved_q0_off_q;
              end
            end else begin
              // 同行内推进 q
              cur_col_q   <= cur_col_q + RW'(s0_step_cols);
              cur_ky_q    <= nxt_ky;
              cur_kx_q    <= nxt_kx;
              cur_ch_q    <= nxt_ch;
              cur_dy_q    <= nxt_dy;
              cur_dx_q    <= nxt_dx;
              cur_q_off_q <= nxt_q_off;
            end
          end
        end

        ST_DRAIN: begin
          if (!s1_valid_q && (meta_empty || (meta_cnt_q == (META_AW+1)'(1) && meta_pop))) begin
            if (stream_err_q || out_err_pop) begin
              tile_error_q <= 1'b1;
              error_q      <= 1'b1;
            end else begin
              tile_done_q <= 1'b1;
            end
            st_q <= ST_IDLE;
          end
        end

        default: st_q <= ST_IDLE;
      endcase
    end
  end
endmodule

`default_nettype wire
