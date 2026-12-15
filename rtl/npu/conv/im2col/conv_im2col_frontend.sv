// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// ============================================================================
// 模块名称: conv_im2col_frontend
// 功能概述: 卷积隐式 Im2Col 前端顶层（高吞吐双级流水步进器 + 紧凑低延迟缓存引擎）。
//           - Stage 0（坐标生成与 1-tile 连续性预判）：维护 (oy, ox, ky, kx, ch_rem) 与
//             可分离的 p/q 1-tile 连续性缓存，顺序 tile 与 q 步进 0 气泡，随机跳跃
//             复用 1 个共享 Radix-4（2-bit/cycle）串行除模单元。
//             采用递减剩余计数（cur_cols_rem_tile_q / cur_cols_rem_act_q / cur_ch_rem_q）、
//             行内剩余边界（cur_iy_rem_q / cur_ix_rem_q）、像素基址（cur_q_pix_off_q）及
//             5-bit/27-bit 进位选择拆分加法，彻底消除 23 级 t_active_cols_q -> cur_q_off_q
//             关键路径，在 125 MHz 下保持 1 beat/cycle 满吞吐。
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
  localparam int META_DEPTH = 8;
  localparam int META_AW    = 3;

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
    ST_QT2_CHECK = 4'd10
  } st_t;

  (* max_fanout = 64 *) st_t st_q;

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
  logic [31:0] kx_wrap_bytes_q;   // dil_y_bytes - (kernel_w - 1) * dil_x_bytes（相对于 ch=0 的像素基址）
  logic [31:0] base_pad_addr_q;   // input_base + group_off_bytes - pad_top*row_bytes - pad_left*pix_bytes

  // 预寄存边界常量（消除流式阶段 16-bit 加法比较与越界双级加减）
  logic [15:0]        kernel_w_m1_q;       // kernel_w - 1
  logic [15:0]        output_w_m1_q;       // output_w - 1
  logic               group_c_hi_nz_q;     // |group_c[15:4]
  (* max_fanout = 64 *) logic signed [18:0] in_h_plus_pad_top_q; // input_h + pad_top
  logic signed [18:0] in_w_plus_pad_left_q;// input_w + pad_left

  wire [16:0] pix_bytes_w       = c_q.input_s16 ? {c_q.input_c, 1'b0}      : {1'b0, c_q.input_c};
  wire [16:0] group_off_bytes_w = c_q.input_s16 ? {c_q.group_offset, 1'b0} : {1'b0, c_q.group_offset};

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
  logic [RW-1:0]     t_rows_m1_q;       // tile_rows - 1（预寄存，避免流式行末加法）
  logic [RW-1:0]     t_cols_q;
  logic [RW-1:0]     t_active_cols_q;
  logic [SLOT_W-1:0] t_slot_q;
  logic              t_narrow_q;
  logic              need_div_p_q;
  logic              need_div_q_q;
  logic [31:0]       t_qn_idx_q;        // 预计算下一顺序 q tile 起点
  logic              t_qn_valid_q;      // 预计算下一顺序 q tile 是否合法
  logic [31:0]       t_pn_idx_q;        // 预计算下一顺序 p tile 起点
  logic              t_pn_valid_q;      // 预计算下一顺序 p tile 是否合法

  // 1-tile 连续性快照（支持 p0 复用、p_next 顺序推进、q0 复用、q_next 顺序推进）
  logic               saved_p0_v_q, saved_pn_v_q;
  logic [31:0]        saved_p0_idx_q, saved_pn_idx_q;
  logic [15:0]        saved_p0_oy_q, saved_p0_ox_q, saved_pn_oy_q, saved_pn_ox_q;
  logic               saved_p0_ox_last_q, saved_pn_ox_last_q;
  logic signed [17:0] saved_p0_iy_q, saved_p0_ix_q, saved_pn_iy_q, saved_pn_ix_q;
  logic signed [18:0] saved_p0_iy_rem_q, saved_p0_ix_rem_q; // input_h - iy, input_w - ix
  logic signed [18:0] saved_pn_iy_rem_q, saved_pn_ix_rem_q;
  logic [31:0]        saved_p0_addr_q, saved_pn_addr_q;

  logic               saved_q0_v_q, saved_qn_v_q;
  logic [31:0]        saved_q0_idx_q, saved_qn_idx_q;
  logic [15:0]        saved_q0_ky_q, saved_q0_kx_q, saved_q0_ch_q;
  logic [15:0]        saved_qn_ky_q, saved_qn_kx_q;
  logic               saved_q0_kx_last_q, saved_qn_kx_last_q;
  logic [15:0]        saved_q0_ch_rem_q, saved_qn_ch_rem_q; // group_c - ch（剩余通道数）
  logic               saved_q0_ch_rem_hi_nz_q, saved_qn_ch_rem_hi_nz_q;
  logic signed [17:0] saved_q0_dy_q, saved_q0_dx_q, saved_qn_dy_q, saved_qn_dx_q;
  logic [31:0]        saved_q0_off_q, saved_qn_off_q;
  logic [31:0]        saved_q0_pix_off_q, saved_qn_pix_off_q; // 当前 (ky, kx, ch=0) 字节偏移

  // DWConv/Pool 跨 tap 连续性预计算缓存（+1*group_c, +2*group_c, 当前像素首 tap）
  logic               saved_qt1_v_q, saved_qt2_v_q, saved_qf_v_q;
  logic [31:0]        saved_qt1_idx_q, saved_qt2_idx_q, saved_qf_idx_q;
  logic [15:0]        saved_qt1_ky_q, saved_qt1_kx_q, saved_qt2_ky_q, saved_qt2_kx_q, saved_qf_ky_q, saved_qf_kx_q;
  logic               saved_qt1_kx_last_q, saved_qt2_kx_last_q, saved_qf_kx_last_q;
  logic [15:0]        saved_qt1_ch_rem_q, saved_qt2_ch_rem_q, saved_qf_ch_rem_q;
  logic               saved_qt1_ch_rem_hi_nz_q, saved_qt2_ch_rem_hi_nz_q, saved_qf_ch_rem_hi_nz_q;
  logic signed [17:0] saved_qt1_dy_q, saved_qt1_dx_q, saved_qt2_dy_q, saved_qt2_dx_q, saved_qf_dy_q, saved_qf_dx_q;
  logic [31:0]        saved_qt1_off_q, saved_qt2_off_q, saved_qf_off_q;
  logic [31:0]        saved_qt1_pix_off_q, saved_qt2_pix_off_q, saved_qf_pix_off_q;
  logic [1:0]         qt_step_q;
  logic               t_new_p_q;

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
  // 3. Stage 0 步进器状态（当前行 p 与当前列 q，含递减剩余计数与像素基址）
  // --------------------------------------------------------------------------
  logic [RW-1:0]      cur_row_q;
  logic [RW-1:0]      cur_col_q;
  logic [RW-1:0]      cur_cols_rem_tile_q; // t_cols_q - cur_col_q
  logic [RW-1:0]      cur_cols_rem_act_q;  // max(0, t_active_cols_q - cur_col_q)
  logic [15:0]        cur_oy_q, cur_ox_q;
  logic               cur_ox_last_q;
  logic signed [17:0] cur_iy_q, cur_ix_q;
  logic signed [18:0] cur_iy_rem_q, cur_ix_rem_q; // input_h - cur_iy_q, input_w - cur_ix_q
  logic signed [17:0] cur_in_y_q, cur_in_x_q;     // 寄存 cur_iy_q + cur_dy_q, cur_ix_q + cur_dx_q
  logic signed [18:0] cur_y_rem_m1_q, cur_x_rem_m1_q; // 寄存 cur_iy_rem_q - 1 - cur_dy_q, cur_ix_rem_q - 1 - cur_dx_q
  logic [31:0]        cur_p_addr_q;

  logic [15:0]        cur_ky_q, cur_kx_q;
  logic               cur_kx_last_q;
  logic [15:0]        cur_ch_rem_q;        // c_q.group_c - cur_ch_q（恒 >= 1）
  logic               cur_ch_rem_hi_nz_q;  // |cur_ch_rem_q[15:4]
  logic signed [17:0] cur_dy_q, cur_dx_q;
  logic [31:0]        cur_q_off_q;
  logic [31:0]        cur_q_pix_off_q;     // 当前 (cur_ky_q, cur_kx_q, ch=0) 的字节偏移

  // --------------------------------------------------------------------------
  // 4. Stage 1 寄存级（彻底切断坐标步进到缓存查表的组合路径）
  // --------------------------------------------------------------------------
  logic               s1_valid_q;
  logic [SLOT_W-1:0]  s1_slot_q;
  logic [CW-1:0]      s1_row_q;
  logic [CW-1:0]      s1_col_q;
  logic [LANES-1:0]   s1_mask_q;
  logic               s1_is_pad_q;
  logic               s1_last_q;
  logic [31:0]        s1_byte_addr_q;
  logic [OFF_W-1:0]   s1_byte_off_q;

  // --------------------------------------------------------------------------
  // 5. 共享 Radix-4（2-bit/cycle）串行除模单元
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

  conv_im2col_cache #(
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
    logic [SLOT_W-1:0] slot;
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
  beat_meta_t meta_head_q;
  beat_meta_t meta_head;
  assign meta_head = meta_head_q;

  // Stage 1 推送至元数据 FIFO（非 pad 拍同时发射缓存读请求）
  wire s1_can_issue    = s1_valid_q && !meta_full && (s1_is_pad_q || cache_req_ready);
  assign cache_req_valid = s1_valid_q && !s1_is_pad_q && !meta_full;
  assign cache_req_addr  = {s1_byte_addr_q[31:OFF_W], {OFF_W{1'b0}}};

  // Stage 2 消费条件：pad 拍无需等待缓存响应，有效拍与缓存响应对齐消费（0 周期输出延迟）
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
  assign wr_slot  = meta_head.slot;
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
    begin
      logic [16:0] ce_lo, ce_hi0, ce_hi1;
      logic [17:0] ce_hi1_c;
      ce_lo           = {1'b0, c_q.input_base[15:0]}  + {1'b0, cache_cfg_bytes_q[15:0]};
      ce_hi0          = {1'b0, c_q.input_base[31:16]} + {1'b0, cache_cfg_bytes_q[31:16]};
      ce_hi1_c        = {1'b0, c_q.input_base[31:16], 1'b1} + {1'b0, cache_cfg_bytes_q[31:16], 1'b1};
      ce_hi1          = ce_hi1_c[17:1];
      cfg_end_addr_33 = {(ce_lo[16] ? ce_hi1 : ce_hi0), ce_lo[15:0]};
    end
  end

  // 2 项寄存 Tile 输入队列（解耦 tile_ready 组合路径并支持 ST_STREAM 0 气泡背靠背衔接）
  typedef struct packed {
    logic [31:0]       p0;
    logic [31:0]       q0;
    logic [RW-1:0]     rows;
    logic [RW-1:0]     cols;
    logic [SLOT_W-1:0] slot;
    logic              narrow;
    logic [RW-1:0]     cols_eff;
    logic [RW-1:0]     active_cols;
    logic [31:0]       p_end_32;
    logic              p_has_more;
    logic              q_has_more;
    logic              desc_ok_geom;
  } tile_desc_t;

  tile_desc_t   tq_head_q, tq_next_q;
  logic [1:0]   tq_cnt_q;
  wire          tq_empty = (tq_cnt_q == 2'd0);
  wire          tq_full  = (tq_cnt_q == 2'd2);
  tile_desc_t   tq_head;
  // 2 项移位寄存队列：tq_head 直出 tq_head_q（零读指针 MUX，彻底切断外部端口与内部路径）
  assign        tq_head  = tq_head_q;
  wire          tq_in_valid = tile_valid && tile_ready;

  logic [RW-1:0] tile_cols_eff;
  logic [RW-1:0] tile_active_cols_c;
  logic [31:0]   tile_p_end_32;
  logic          tile_p_has_more;
  logic          tile_desc_ok;
  tile_desc_t    tq_in_desc;

  // 在进入 2 项输入队列时以 16-bit 进位选择预计算边界与校验标志（0 周期开销，彻底切断 tq_head -> *.CE 16 级路径）
  always_comb begin
    logic [RW-1:0] in_cols_eff;
    logic [16:0]   p_lo_sub, p_hi_sub0, p_hi_sub1;
    logic          p_lo_borrow, p_lo_hi_nz, p_lo_ge, p_lo_gt;
    logic          p_hi0_neg, p_hi1_neg, p_hi0_nz, p_hi1_nz;
    logic          p_ge_rows, p_gt_rows;
    logic [16:0]   q_lo_sub, q_hi_sub0, q_hi_sub1;
    logic          q_lo_borrow, q_hi0_neg, q_hi1_neg, q_hi0_nz, q_hi1_nz;
    logic          q_in_range, q_rem_ge_cols, q_rem_gt_cols;
    logic [RW-1:0] in_active_cols;

    in_cols_eff = (tile_cols == '0) ? RW'(SIZE) : tile_cols;

    q_lo_sub      = {1'b0, red_len_q[15:0]}  - {1'b0, tile_q0[15:0]};
    q_lo_borrow   = q_lo_sub[16];
    q_hi_sub0     = {1'b0, red_len_q[31:16]} - {1'b0, tile_q0[31:16]};
    q_hi_sub1     = {1'b0, red_len_q[31:16]} + {1'b1, ~tile_q0[31:16]};
    q_hi0_neg     = q_hi_sub0[16];
    q_hi1_neg     = q_hi_sub1[16];
    q_hi0_nz      = (|q_hi_sub0[15:0]);
    q_hi1_nz      = (|q_hi_sub1[15:0]);
    q_in_range    = q_lo_borrow ? (!q_hi1_neg && (q_hi1_nz || (|q_lo_sub[15:0])))
                                : (!q_hi0_neg && (q_hi0_nz || (|q_lo_sub[15:0])));
    q_rem_ge_cols = q_in_range &&
                    ((q_lo_borrow ? q_hi1_nz : q_hi0_nz) || (|q_lo_sub[15:RW]) || (q_lo_sub[RW-1:0] >= in_cols_eff));
    q_rem_gt_cols = q_in_range &&
                    ((q_lo_borrow ? q_hi1_nz : q_hi0_nz) || (|q_lo_sub[15:RW]) || (q_lo_sub[RW-1:0] >  in_cols_eff));
    in_active_cols = q_rem_ge_cols ? in_cols_eff : (q_in_range ? q_lo_sub[RW-1:0] : '0);

    p_lo_sub    = {1'b0, pos_count_q[15:0]}  - {1'b0, tile_p0[15:0]};
    p_lo_borrow = p_lo_sub[16];
    p_hi_sub0   = {1'b0, pos_count_q[31:16]} - {1'b0, tile_p0[31:16]};
    p_hi_sub1   = {1'b0, pos_count_q[31:16]} + {1'b1, ~tile_p0[31:16]};
    p_hi0_neg   = p_hi_sub0[16];
    p_hi1_neg   = p_hi_sub1[16];
    p_hi0_nz    = (|p_hi_sub0[15:0]);
    p_hi1_nz    = (|p_hi_sub1[15:0]);
    p_lo_hi_nz  = (|p_lo_sub[15:RW]);
    p_lo_ge     = (p_lo_sub[RW-1:0] >= tile_rows);
    p_lo_gt     = (p_lo_sub[RW-1:0] >  tile_rows);
    p_ge_rows   = p_lo_borrow ? (!p_hi1_neg && (p_hi1_nz || p_lo_hi_nz || p_lo_ge))
                              : (!p_hi0_neg && (p_hi0_nz || p_lo_hi_nz || p_lo_ge));
    p_gt_rows   = p_lo_borrow ? (!p_hi1_neg && (p_hi1_nz || p_lo_hi_nz || p_lo_gt))
                              : (!p_hi0_neg && (p_hi0_nz || p_lo_hi_nz || p_lo_gt));

    tq_in_desc = tile_desc_t'{
      p0:           tile_p0,
      q0:           tile_q0,
      rows:         tile_rows,
      cols:         tile_cols,
      slot:         tile_slot,
      narrow:       tile_narrow,
      cols_eff:     in_cols_eff,
      active_cols:  in_active_cols,
      p_end_32:     tile_p0 + {{(32-RW){1'b0}}, tile_rows},
      p_has_more:   p_gt_rows,
      q_has_more:   q_rem_gt_cols,
      desc_ok_geom: (tile_rows != '0) && (tile_rows <= RW'(SIZE)) &&
                    (tile_cols <= RW'(SIZE)) && q_in_range && p_ge_rows
    };

    tile_cols_eff      = tq_head.cols_eff;
    tile_active_cols_c = tq_head.active_cols;
    tile_p_end_32      = tq_head.p_end_32;
    tile_p_has_more    = tq_head.p_has_more;
    tile_desc_ok       = cfg_valid_q && !error_q && tq_head.desc_ok_geom;
  end

  // --------------------------------------------------------------------------
  // 9. Stage 0 步进组合计算（并行低深度路径：单拍输出宽度、掩码、越界与下拍坐标）
  // --------------------------------------------------------------------------
  logic               s0_can_advance;
  logic               s0_past_active;
  logic               s0_oob_coord;
  logic               s0_is_pad;
  logic [31:0]        s0_byte_addr;
  logic [OFF_W-1:0]   s0_byte_off;
  logic [3:0]         s0_word_cap;
  logic [3:0]         s0_max_lanes;
  logic [3:0]         s0_step_cols;
  logic [LANES-1:0]   s0_beat_mask;
  logic               s0_row_done;
  logic               s0_tile_last;

  // 下拍 q 坐标增量（完全无乘法；高位进位/借位与 step_bytes 并行预计算）
  logic [15:0]        nxt_ch_rem, nxt_kx, nxt_ky;
  logic               nxt_kx_last;
  logic               nxt_ch_rem_hi_nz;
  logic signed [17:0] nxt_dx, nxt_dy;
  logic [31:0]        nxt_q_off;
  logic [31:0]        nxt_q_pix_off;
  logic [RW-1:0]      nxt_col;
  logic [RW-1:0]      nxt_cols_rem_tile;
  logic [RW-1:0]      rem_t_tail, rem_t_oob, rem_t_val;
  logic [RW-1:0]      nxt_cols_rem_act;

  // 下一行 p 坐标增量（完全无乘法）
  logic [15:0]        nxt_ox, nxt_oy;
  logic               nxt_ox_last;
  logic signed [17:0] nxt_ix, nxt_iy;
  logic signed [18:0] nxt_ix_rem, nxt_iy_rem;
  logic [31:0]        nxt_p_addr;
  logic signed [17:0] nxt_in_y, nxt_in_x;
  logic signed [18:0] nxt_y_rem_m1, nxt_x_rem_m1;
  logic signed [17:0] nxt_row_in_y, nxt_row_in_x;
  logic signed [18:0] nxt_row_y_rem_m1, nxt_row_x_rem_m1;

  assign s0_can_advance = (st_q == ST_STREAM) && (!s1_valid_q || s1_can_issue);

  // 显式展开 3-bit 字内字节偏移（OFF_W==3 时单级 LUT6 完成，兼容 BUS_WIDTH=32/64 参数化）
  generate
    if (OFF_W == 3) begin : g_byte_off_3b
      assign s0_byte_off[0] = cur_p_addr_q[0] ^ cur_q_off_q[0];
      assign s0_byte_off[1] = cur_p_addr_q[1] ^ cur_q_off_q[1] ^ (cur_p_addr_q[0] & cur_q_off_q[0]);
      assign s0_byte_off[2] = cur_p_addr_q[2] ^ cur_q_off_q[2] ^
                              ((cur_p_addr_q[1] & cur_q_off_q[1]) |
                               ((cur_p_addr_q[1] ^ cur_q_off_q[1]) & cur_p_addr_q[0] & cur_q_off_q[0]));
    end else begin : g_byte_off_gen
      assign s0_byte_off = cur_p_addr_q[OFF_W-1:0] + cur_q_off_q[OFF_W-1:0];
    end
  endgenerate

  logic [26:0] q_off_hi_p1;
  logic [4:0]  q_lo_sum;
  logic        q_lo_carry;
  logic [31:0] q_pix_off_wrap;
  logic        s0_ch_wrap;

  always_comb begin
    logic [LANES-1:0] mask_tile;
    logic [LANES-1:0] mask_act;
    logic [LANES-1:0] mask_ch;
    logic [LANES-1:0] mask_max;
    logic [LANES-1:0] mask_cap;
    logic [LANES-1:0] mask_tail;
    logic [LANES-1:0] mask_oob;
    logic [LANES-1:0] mask_val;
    logic [7:0]       m8_tail, m8_oob, m8_val;
    logic [3:0]       step_tail, step_oob, step_val;
    logic [4:0]       step_bytes_oob, step_bytes_val;
    logic             row_done_tail, row_done_oob, row_done_val;
    logic             ch_wrap_oob, ch_wrap_val;
    logic [4:0]       q_lo_sum_oob, q_lo_sum_val;
    logic             q_lo_carry_oob, q_lo_carry_val;
    logic [31:0]      q_off_plus_step;
    logic [11:0]      ch_rem_hi_m1;
    logic             ch_rem_hi_m1_nz;
    logic [3:0]       ch_lo_diff_oob, ch_lo_diff_val, ch_lo_diff;
    logic             ch_lo_borrow_oob, ch_lo_borrow_val, ch_lo_borrow;
    logic             tile_le_lanes;
    logic             ch_le_lanes;
    logic             s0_kx_last;
    logic             s0_ox_last;

    // 1) 空间越界判定：直接读取寄存后的符号位（单级 LUT4！）
    s0_past_active = (cur_cols_rem_act_q == '0);
    s0_oob_coord   = cur_in_y_q[17] || cur_in_x_q[17] || cur_y_rem_m1_q[18] || cur_x_rem_m1_q[18];
    s0_is_pad      = s0_past_active || s0_oob_coord;

    // 2) 地址（字内字节偏移 s0_byte_off 由下方 generate 显式展开，避免 CARRY4 串入步长路径）
    s0_byte_addr = cur_p_addr_q + cur_q_off_q;

    // 3) 温度计掩码并行求最小值（tail / oob / val 三路完全不依赖 s0_oob_coord）
    s0_max_lanes = t_narrow_q ? ((LANES < NARROW_LANES) ? 4'(LANES) : 4'(NARROW_LANES)) : 4'(LANES);
    s0_word_cap  = 4'd1;
    mask_tile[0] = 1'b1;
    mask_act[0]  = 1'b1;
    mask_ch[0]   = 1'b1;
    mask_max[0]  = 1'b1;
    mask_cap[0]  = 1'b1;
    for (int l = 1; l < LANES; l++) begin
      mask_tile[l] = (RW'(l) < cur_cols_rem_tile_q);
      mask_act[l]  = (RW'(l) < cur_cols_rem_act_q);
      mask_ch[l]   = cur_ch_rem_hi_nz_q || (4'(l) < cur_ch_rem_q[3:0]);
      mask_max[l]  = t_narrow_q ? (l < NARROW_LANES) : 1'b1;
      if (c_q.input_s16) begin
        mask_cap[l] = ((2 * l + 1) < BUS_BYTES) && (s0_byte_off < OFF_W'(BUS_BYTES - 2 * l - 1));
      end else begin
        mask_cap[l] = (l < BUS_BYTES) && (s0_byte_off < OFF_W'(BUS_BYTES - l));
      end
    end

    mask_tail = mask_tile & mask_max;
    mask_oob  = mask_act  & mask_ch & mask_max;
    mask_val  = mask_oob  & mask_cap;

    // 4) 并行由三路单调温度计码译出 4-bit 步长（支持 LANES <= 8）
    m8_tail = 8'(mask_tail);
    step_tail[3] = m8_tail[7];
    step_tail[2] = m8_tail[3] & ~m8_tail[7];
    step_tail[1] = (m8_tail[1] & ~m8_tail[3]) | (m8_tail[5] & ~m8_tail[7]);
    step_tail[0] = (~m8_tail[1]) | (m8_tail[2] & ~m8_tail[3]) | (m8_tail[4] & ~m8_tail[5]) | (m8_tail[6] & ~m8_tail[7]);

    m8_oob = 8'(mask_oob);
    step_oob[3] = m8_oob[7];
    step_oob[2] = m8_oob[3] & ~m8_oob[7];
    step_oob[1] = (m8_oob[1] & ~m8_oob[3]) | (m8_oob[5] & ~m8_oob[7]);
    step_oob[0] = (~m8_oob[1]) | (m8_oob[2] & ~m8_oob[3]) | (m8_oob[4] & ~m8_oob[5]) | (m8_oob[6] & ~m8_oob[7]);

    m8_val = 8'(mask_val);
    step_val[3] = m8_val[7];
    step_val[2] = m8_val[3] & ~m8_val[7];
    step_val[1] = (m8_val[1] & ~m8_val[3]) | (m8_val[5] & ~m8_val[7]);
    step_val[0] = (~m8_val[1]) | (m8_val[2] & ~m8_val[3]) | (m8_val[4] & ~m8_val[5]) | (m8_val[6] & ~m8_val[7]);

    // 5) 并行计算两路低位 q 加法、低位 ch 减法及行/通道结束判定，最后由 s0_oob_coord 2:1 选择
    tile_le_lanes = (cur_cols_rem_tile_q <= RW'(LANES));
    ch_le_lanes   = !cur_ch_rem_hi_nz_q && (cur_ch_rem_q[3:0] <= 4'(LANES));
    row_done_tail = tile_le_lanes && ((mask_tile & ~mask_tail) == '0);
    row_done_oob  = tile_le_lanes && ((mask_tile & ~mask_oob)  == '0);
    row_done_val  = tile_le_lanes && ((mask_tile & ~mask_val)  == '0);
    ch_wrap_oob   = ch_le_lanes   && ((mask_ch   & ~mask_oob)  == '0);
    ch_wrap_val   = ch_le_lanes   && ((mask_ch   & ~mask_val)  == '0);

    // 4-bit 低位加法消除 step_bytes 移位 MUX 串入进位链（s16 加在 [4:1]，s8 加在 [3:0]）
    begin
      logic [4:0] q4_oob, q4_val;
      logic [3:0] q_base4;
      q_base4 = c_q.input_s16 ? cur_q_off_q[4:1] : cur_q_off_q[3:0];
      q4_oob  = {1'b0, q_base4} + {1'b0, step_oob};
      q4_val  = {1'b0, q_base4} + {1'b0, step_val};
      if (c_q.input_s16) begin
        q_lo_sum_oob   = {q4_oob[3:0], cur_q_off_q[0]};
        q_lo_carry_oob = q4_oob[4];
        q_lo_sum_val   = {q4_val[3:0], cur_q_off_q[0]};
        q_lo_carry_val = q4_val[4];
      end else begin
        q_lo_sum_oob   = {cur_q_off_q[4] ^ q4_oob[4], q4_oob[3:0]};
        q_lo_carry_oob = cur_q_off_q[4] & q4_oob[4];
        q_lo_sum_val   = {cur_q_off_q[4] ^ q4_val[4], q4_val[3:0]};
        q_lo_carry_val = cur_q_off_q[4] & q4_val[4];
      end
      step_bytes_oob = 5'd0;
      step_bytes_val = 5'd0;
    end

    {ch_lo_borrow_oob, ch_lo_diff_oob} = {1'b0, cur_ch_rem_q[3:0]} - {1'b0, step_oob};
    {ch_lo_borrow_val, ch_lo_diff_val} = {1'b0, cur_ch_rem_q[3:0]} - {1'b0, step_val};

    // 并行预计算三路列步进，避免 s0_oob_coord 后串接 RW-bit 加减器
    begin
      logic [RW-1:0] col_p_tail, col_p_oob, col_p_val;
      logic [RW-1:0] rem_a_oob, rem_a_val;
      logic          row_is_last;
      col_p_tail = cur_col_q           + RW'(step_tail);
      col_p_oob  = cur_col_q           + RW'(step_oob);
      col_p_val  = cur_col_q           + RW'(step_val);
      rem_t_tail = cur_cols_rem_tile_q - RW'(step_tail);
      rem_t_oob  = cur_cols_rem_tile_q - RW'(step_oob);
      rem_t_val  = cur_cols_rem_tile_q - RW'(step_val);
      rem_a_oob  = cur_cols_rem_act_q  - RW'(step_oob);
      rem_a_val  = cur_cols_rem_act_q  - RW'(step_val);
      nxt_col           = s0_past_active ? col_p_tail : (s0_oob_coord ? col_p_oob : col_p_val);
      nxt_cols_rem_tile = s0_past_active ? rem_t_tail : (s0_oob_coord ? rem_t_oob : rem_t_val);
      nxt_cols_rem_act  = s0_oob_coord   ? rem_a_oob  : rem_a_val;
      row_is_last       = (cur_row_q == t_rows_m1_q);
      s0_tile_last      = s0_past_active ? (row_done_tail && row_is_last) :
                          (s0_oob_coord  ? (row_done_oob  && row_is_last) :
                                           (row_done_val  && row_is_last));
    end

    // s0_oob_coord 仅在末端做单级 2:1 选择
    s0_beat_mask = s0_past_active ? mask_tail     : (s0_oob_coord ? mask_oob         : mask_val);
    s0_step_cols = s0_past_active ? step_tail     : (s0_oob_coord ? step_oob         : step_val);
    s0_row_done  = s0_past_active ? row_done_tail : (s0_oob_coord ? row_done_oob     : row_done_val);
    s0_ch_wrap   = s0_oob_coord ? ch_wrap_oob      : ch_wrap_val;
    q_lo_sum     = s0_oob_coord ? q_lo_sum_oob     : q_lo_sum_val;
    q_lo_carry   = s0_oob_coord ? q_lo_carry_oob   : q_lo_carry_val;
    ch_lo_diff   = s0_oob_coord ? ch_lo_diff_oob   : ch_lo_diff_val;
    ch_lo_borrow = s0_oob_coord ? ch_lo_borrow_oob : ch_lo_borrow_val;

    s0_kx_last = cur_kx_last_q;
    s0_ox_last = cur_ox_last_q;

    // 6) 进位选择拆分 32-bit q 偏移加法 + 独立像素换行加法
    begin
      logic [13:0] q_hi_lo_p1;
      logic [12:0] q_hi_hi_p1;
      logic        q_hi_lo_all1;
      q_hi_lo_p1   = cur_q_off_q[18:5]  + 14'd1;
      q_hi_hi_p1   = cur_q_off_q[31:19] + 13'd1;
      q_hi_lo_all1 = &cur_q_off_q[18:5];
      q_off_hi_p1  = {(q_hi_lo_all1 ? q_hi_hi_p1 : cur_q_off_q[31:19]), q_hi_lo_p1};
    end
    q_off_plus_step = {(q_lo_carry ? q_off_hi_p1 : cur_q_off_q[31:5]), q_lo_sum};
    begin
      logic [31:0] q_wrap_inc;
      logic [16:0] qw_lo;
      logic [15:0] qw_hi0, qw_hi1;
      q_wrap_inc     = s0_kx_last ? kx_wrap_bytes_q : dil_x_bytes_q;
      qw_lo          = {1'b0, cur_q_pix_off_q[15:0]} + {1'b0, q_wrap_inc[15:0]};
      qw_hi0         = cur_q_pix_off_q[31:16]        + q_wrap_inc[31:16];
      begin
        logic [16:0] qw_hi1_c;
        qw_hi1_c = {cur_q_pix_off_q[31:16], 1'b1} + {q_wrap_inc[31:16], 1'b1};
        qw_hi1   = qw_hi1_c[16:1];
      end
      q_pix_off_wrap = {(qw_lo[16] ? qw_hi1 : qw_hi0), qw_lo[15:0]};
    end

    // 7) 借位选择拆分 16-bit 剩余通道数递减（高位减 1 与 s0_step_cols 并行）
    ch_rem_hi_m1    = cur_ch_rem_q[15:4] - 12'd1;
    ch_rem_hi_m1_nz = (|ch_rem_hi_m1);

    nxt_ch_rem       = cur_ch_rem_q;
    nxt_ch_rem_hi_nz = cur_ch_rem_hi_nz_q;
    nxt_kx           = cur_kx_q;
    nxt_kx_last      = cur_kx_last_q;
    nxt_ky           = cur_ky_q;
    nxt_dx           = cur_dx_q;
    nxt_dy           = cur_dy_q;
    nxt_q_off        = cur_q_off_q;
    nxt_q_pix_off    = cur_q_pix_off_q;

    if (!s0_past_active) begin
      if (!s0_ch_wrap) begin
        nxt_ch_rem       = {(ch_lo_borrow ? ch_rem_hi_m1 : cur_ch_rem_q[15:4]), ch_lo_diff};
        nxt_ch_rem_hi_nz = ch_lo_borrow ? ch_rem_hi_m1_nz : cur_ch_rem_hi_nz_q;
        nxt_q_off        = q_off_plus_step;
      end else begin
        nxt_ch_rem       = c_q.group_c;
        nxt_ch_rem_hi_nz = group_c_hi_nz_q;
        nxt_q_off        = q_pix_off_wrap;
        nxt_q_pix_off    = q_pix_off_wrap;
        if (!s0_kx_last) begin
          nxt_kx      = cur_kx_q + 16'd1;
          nxt_kx_last = ((cur_kx_q + 16'd1) == kernel_w_m1_q);
          nxt_dx      = cur_dx_q + $signed({2'b00, c_q.dilation_w});
        end else begin
          nxt_kx      = 16'd0;
          nxt_kx_last = (kernel_w_m1_q == 16'd0);
          nxt_dx      = 18'sd0;
          nxt_ky      = cur_ky_q + 16'd1;
          nxt_dy      = cur_dy_q + $signed({2'b00, c_q.dilation_h});
        end
      end
    end

    // 8) 下一行 p 坐标（ox+1 或换行 oy+1，同步更新剩余边界 cur_ix_rem / cur_iy_rem）
    if (!s0_ox_last) begin
      nxt_ox      = cur_ox_q + 16'd1;
      nxt_ox_last = ((cur_ox_q + 16'd1) == output_w_m1_q);
      nxt_oy     = cur_oy_q;
      nxt_ix     = cur_ix_q + $signed({2'b00, c_q.stride_w});
      nxt_ix_rem = cur_ix_rem_q - $signed({3'b000, c_q.stride_w});
      nxt_iy     = cur_iy_q;
      nxt_iy_rem = cur_iy_rem_q;
      nxt_p_addr = cur_p_addr_q + stride_x_bytes_q;
    end else begin
      nxt_ox      = 16'd0;
      nxt_ox_last = (output_w_m1_q == 16'd0);
      nxt_oy     = cur_oy_q + 16'd1;
      nxt_ix     = -$signed({2'b00, c_q.pad_left});
      nxt_ix_rem = in_w_plus_pad_left_q;
      nxt_iy     = cur_iy_q + $signed({2'b00, c_q.stride_h});
      nxt_iy_rem = cur_iy_rem_q - $signed({3'b000, c_q.stride_h});
      nxt_p_addr = cur_p_addr_q + ox_wrap_bytes_q;
    end

    // 9) 同行内下拍及换行后 (in_y, in_x, y_rem_m1, x_rem_m1) 预计算（3:2 CSA 压平 3 操作数加法）
    nxt_in_y     = cur_in_y_q;
    nxt_in_x     = cur_in_x_q;
    nxt_y_rem_m1 = cur_y_rem_m1_q;
    nxt_x_rem_m1 = cur_x_rem_m1_q;
    if (!s0_past_active && s0_ch_wrap) begin
      if (!s0_kx_last) begin
        nxt_in_x     = cur_in_x_q + $signed({2'b00, c_q.dilation_w});
        nxt_x_rem_m1 = cur_x_rem_m1_q - $signed({3'b000, c_q.dilation_w});
      end else begin
        nxt_in_x     = cur_ix_q;
        nxt_x_rem_m1 = cur_ix_rem_q - 19'sd1;
        nxt_in_y     = cur_in_y_q + $signed({2'b00, c_q.dilation_h});
        nxt_y_rem_m1 = cur_y_rem_m1_q - $signed({3'b000, c_q.dilation_h});
      end
    end

    begin
      logic [17:0] sw18, sh18, q0dx18, q0dy18;
      logic [17:0] csa_ix_s, csa_ix_k, csa_iy_s, csa_iy_k;
      logic [18:0] nsw19, nsh19, nq0dx19, nq0dy19;
      logic [18:0] csa_xr_s, csa_xr_k, csa_yr_s, csa_yr_k;

      sw18    = {2'b00, c_q.stride_w};
      sh18    = {2'b00, c_q.stride_h};
      q0dx18  = saved_q0_dx_q;
      q0dy18  = saved_q0_dy_q;
      nsw19   = ~{3'b000, c_q.stride_w};
      nsh19   = ~{3'b000, c_q.stride_h};
      nq0dx19 = ~{saved_q0_dx_q[17], saved_q0_dx_q};
      nq0dy19 = ~{saved_q0_dy_q[17], saved_q0_dy_q};

      csa_ix_s = cur_ix_q ^ sw18 ^ q0dx18;
      csa_ix_k = {((cur_ix_q[16:0] & sw18[16:0]) | (sw18[16:0] & q0dx18[16:0]) | (cur_ix_q[16:0] & q0dx18[16:0])), 1'b0};
      csa_iy_s = cur_iy_q ^ sh18 ^ q0dy18;
      csa_iy_k = {((cur_iy_q[16:0] & sh18[16:0]) | (sh18[16:0] & q0dy18[16:0]) | (cur_iy_q[16:0] & q0dy18[16:0])), 1'b0};

      csa_xr_s = cur_ix_rem_q ^ nsw19 ^ nq0dx19;
      csa_xr_k = {((cur_ix_rem_q[17:0] & nsw19[17:0]) | (nsw19[17:0] & nq0dx19[17:0]) | (cur_ix_rem_q[17:0] & nq0dx19[17:0])), 1'b1};
      csa_yr_s = cur_iy_rem_q ^ nsh19 ^ nq0dy19;
      csa_yr_k = {((cur_iy_rem_q[17:0] & nsh19[17:0]) | (nsh19[17:0] & nq0dy19[17:0]) | (cur_iy_rem_q[17:0] & nq0dy19[17:0])), 1'b1};

      if (!s0_ox_last) begin
        nxt_row_in_x     = $signed(csa_ix_s + csa_ix_k);
        nxt_row_x_rem_m1 = $signed(csa_xr_s + csa_xr_k);
        nxt_row_in_y     = cur_iy_q + saved_q0_dy_q;
        nxt_row_y_rem_m1 = cur_iy_rem_q + $signed(nq0dy19);
      end else begin
        nxt_row_in_x     = saved_q0_dx_q - $signed({2'b00, c_q.pad_left});
        nxt_row_x_rem_m1 = in_w_plus_pad_left_q + $signed(nq0dx19);
        nxt_row_in_y     = $signed(csa_iy_s + csa_iy_k);
        nxt_row_y_rem_m1 = $signed(csa_yr_s + csa_yr_k);
      end
    end
  end

  // --------------------------------------------------------------------------
  // 10. 1-Tile 与 DWConv 跨 Tap 连续性快速匹配信号 + 时分复用单步 Tap 推进
  // --------------------------------------------------------------------------
  // 显式 3 级 LUT6 平衡相等比较（防止 ABC 映射为 7 级 LUT6+MUXF7+MUXF8 链）
  wire [6:0]  eq_en_vec = {saved_qf_v_q, saved_qt2_v_q, saved_qt1_v_q, saved_qn_v_q, saved_q0_v_q, saved_pn_v_q, saved_p0_v_q};
  wire [31:0] eq_a_vec [0:6];
  wire [31:0] eq_b_vec [0:6];
  assign eq_a_vec[0] = tq_head.p0; assign eq_b_vec[0] = saved_p0_idx_q;
  assign eq_a_vec[1] = tq_head.p0; assign eq_b_vec[1] = saved_pn_idx_q;
  assign eq_a_vec[2] = tq_head.q0; assign eq_b_vec[2] = saved_q0_idx_q;
  assign eq_a_vec[3] = tq_head.q0; assign eq_b_vec[3] = saved_qn_idx_q;
  assign eq_a_vec[4] = tq_head.q0; assign eq_b_vec[4] = saved_qt1_idx_q;
  assign eq_a_vec[5] = tq_head.q0; assign eq_b_vec[5] = saved_qt2_idx_q;
  assign eq_a_vec[6] = tq_head.q0; assign eq_b_vec[6] = saved_qf_idx_q;

  wire [6:0] eq_hit_vec;
  for (genvar k = 0; k < 7; k++) begin : g_hit_eq32
    (* keep = "true" *) wire [10:0] g_c;
    for (genvar i = 0; i < 10; i++) begin : g_grp
      assign g_c[i] = (eq_a_vec[k][i*3 +: 3] == eq_b_vec[k][i*3 +: 3]);
    end
    assign g_c[10] = (eq_a_vec[k][31:30] == eq_b_vec[k][31:30]) && eq_en_vec[k];
    (* keep = "true" *) wire r0 = &g_c[5:0];
    (* keep = "true" *) wire r1 = &g_c[10:6];
    assign eq_hit_vec[k] = r0 && r1;
  end

  (* keep = "true" *) wire hit_p0     = eq_hit_vec[0];
  (* keep = "true" *) wire hit_pn     = eq_hit_vec[1];
  (* keep = "true" *) wire hit_p_zero = (tq_head.p0 == 32'd0);
  wire hit_p_any  = hit_p0 || hit_pn || hit_p_zero;

  (* keep = "true" *) wire hit_q0     = eq_hit_vec[2];
  (* keep = "true" *) wire hit_qn     = eq_hit_vec[3];
  (* keep = "true" *) wire hit_qt1    = eq_hit_vec[4];
  (* keep = "true" *) wire hit_qt2    = eq_hit_vec[5];
  (* keep = "true" *) wire hit_qf     = eq_hit_vec[6];
  wire hit_q_tap0 = (tq_head.q0[31:16] == 16'd0) && (tq_head.q0[15:0] < c_q.group_c);
  wire hit_q_any  = hit_q0 || hit_qn || hit_qt1 || hit_qt2 || hit_qf || hit_q_tap0;

  wire [15:0] tap0_ch_rem       = c_q.group_c - tq_head.q0[15:0];
  wire        tap0_ch_rem_hi_nz = |tap0_ch_rem[15:4];
  wire [31:0] tap0_off          = c_q.input_s16 ? {15'd0, tq_head.q0[15:0], 1'b0} : {16'd0, tq_head.q0[15:0]};

  // 时分复用 +1*group_c 预计算（qt_step_q==0 算 qt1，qt_step_q==1 算 qt2，仅 1 组加法器）
  logic [31:0]        qt_src_idx;
  logic [15:0]        qt_src_ky, qt_src_kx, qt_src_ch_rem;
  logic               qt_src_kx_last, qt_src_ch_rem_hi_nz;
  logic signed [17:0] qt_src_dy, qt_src_dx;
  logic [31:0]        qt_src_off, qt_src_pix_off;
  logic               qt_nxt_ovf;
  logic [31:0]        qt_nxt_idx;
  logic [15:0]        qt_nxt_ky, qt_nxt_kx, qt_nxt_kx_p1;
  logic               qt_nxt_kx_last;
  logic signed [17:0] qt_nxt_dy, qt_nxt_dx;
  logic [31:0]        qt_nxt_delta, qt_nxt_off, qt_nxt_pix_off;

  always_comb begin
    if (qt_step_q == 2'd0) begin
      qt_src_idx          = saved_q0_idx_q;
      qt_src_ky           = saved_q0_ky_q;
      qt_src_kx           = saved_q0_kx_q;
      qt_src_kx_last      = saved_q0_kx_last_q;
      qt_src_ch_rem       = saved_q0_ch_rem_q;
      qt_src_ch_rem_hi_nz = saved_q0_ch_rem_hi_nz_q;
      qt_src_dy           = saved_q0_dy_q;
      qt_src_dx           = saved_q0_dx_q;
      qt_src_off          = saved_q0_off_q;
      qt_src_pix_off      = saved_q0_pix_off_q;
    end else begin
      qt_src_idx          = saved_qt1_idx_q;
      qt_src_ky           = saved_qt1_ky_q;
      qt_src_kx           = saved_qt1_kx_q;
      qt_src_kx_last      = saved_qt1_kx_last_q;
      qt_src_ch_rem       = saved_qt1_ch_rem_q;
      qt_src_ch_rem_hi_nz = saved_qt1_ch_rem_hi_nz_q;
      qt_src_dy           = saved_qt1_dy_q;
      qt_src_dx           = saved_qt1_dx_q;
      qt_src_off          = saved_qt1_off_q;
      qt_src_pix_off      = saved_qt1_pix_off_q;
    end
    {qt_nxt_ovf, qt_nxt_idx} = {1'b0, qt_src_idx} + {17'd0, c_q.group_c};
    qt_nxt_kx_p1             = qt_src_kx + 16'd1;
    qt_nxt_kx                = qt_src_kx_last ? 16'd0 : qt_nxt_kx_p1;
    qt_nxt_kx_last           = qt_src_kx_last ? (kernel_w_m1_q == 16'd0) : (qt_nxt_kx_p1 == kernel_w_m1_q);
    qt_nxt_ky                = qt_src_kx_last ? (qt_src_ky + 16'd1) : qt_src_ky;
    qt_nxt_dx                = qt_src_kx_last ? 18'sd0 : (qt_src_dx + $signed({2'b00, c_q.dilation_w}));
    qt_nxt_dy                = qt_src_kx_last ? (qt_src_dy + $signed({2'b00, c_q.dilation_h})) : qt_src_dy;
    qt_nxt_delta             = qt_src_kx_last ? kx_wrap_bytes_q : dil_x_bytes_q;
    qt_nxt_off               = qt_src_off + qt_nxt_delta;
    qt_nxt_pix_off           = qt_src_pix_off + qt_nxt_delta;
  end

  // 纯寄存出队握手（无 ST_STREAM 组合级联，确保组合逻辑深度与面积严格受控）
  wire tq_pop_idle      = (st_q == ST_IDLE) && !(cfg_valid && cfg_ready) && !tq_empty;
  wire tq_pop           = tq_pop_idle;
  wire tq_push          = tq_in_valid;
  wire tq_idle_fire     = tq_pop_idle;

  // --------------------------------------------------------------------------
  // 11. 顶层握手与状态机时序逻辑
  // --------------------------------------------------------------------------
  assign cfg_ready  = (st_q == ST_IDLE) && tq_empty && !cache_cfg_valid_q && cache_idle && meta_empty && !s1_valid_q;
  // tile_ready 纯寄存器输出（2 项输入队列），彻底解耦 ST_STREAM/u_cache 组合反压并支持 1 beat/cycle 连续吞吐
  assign tile_ready = !tq_full && !cache_cfg_valid_q && cfg_valid_q && !error_q;
  assign tile_done  = tile_done_q;
  assign tile_error = tile_error_q;
  assign error      = error_q;
  assign busy       = !cfg_ready;

  // ST_IDLE 全命中快速启动的初始坐标和（7+11 进位选择，压缩至 <= 11 级）
  logic signed [17:0] idle_init_in_y, idle_init_in_x;
  logic signed [18:0] idle_init_y_rem_m1, idle_init_x_rem_m1;
  wire [31:0] q_off_plus_step_k = {(q_lo_carry ? q_off_hi_p1 : cur_q_off_q[31:5]), q_lo_sum};
  (* keep = "true" *) wire [31:0] nxt_q_off_k = s0_past_active ? cur_q_off_q : (s0_ch_wrap ? q_pix_off_wrap : q_off_plus_step_k);
  (* keep = "true" *) wire [31:0] idle_q_off_k      = hit_q0  ? saved_q0_off_q  :
                                                      hit_qn  ? saved_qn_off_q  :
                                                      hit_qt1 ? saved_qt1_off_q :
                                                      hit_qt2 ? saved_qt2_off_q :
                                                      hit_qf  ? saved_qf_off_q  : tap0_off;
  (* keep = "true" *) wire [31:0] cur_q_off_other_k = (st_q == ST_IDLE) ? idle_q_off_k :
                                                      ((st_q == ST_QT2_CHECK) ? saved_qt2_off_q : saved_q0_off_q);

  always_comb begin
    logic signed [17:0] iy_s, ix_s, dy_s, dx_s;
    logic signed [18:0] iyr_s, ixr_s, ndy19, ndx19;
    logic [7:0]  iny_lo, inx_lo, yrm_lo, xrm_lo;
    logic [10:0] iny_h0, inx_h0;
    logic [11:0] iny_h1c, inx_h1c, yrm_h0, xrm_h0;
    logic [12:0] yrm_h1c, xrm_h1c;

    if (hit_p0) begin
      iy_s = saved_p0_iy_q; ix_s = saved_p0_ix_q;
      iyr_s = saved_p0_iy_rem_q; ixr_s = saved_p0_ix_rem_q;
    end else if (hit_pn) begin
      iy_s = saved_pn_iy_q; ix_s = saved_pn_ix_q;
      iyr_s = saved_pn_iy_rem_q; ixr_s = saved_pn_ix_rem_q;
    end else begin
      iy_s = -$signed({2'b00, c_q.pad_top});
      ix_s = -$signed({2'b00, c_q.pad_left});
      iyr_s = in_h_plus_pad_top_q;
      ixr_s = in_w_plus_pad_left_q;
    end

    if (hit_q0) begin
      dy_s = saved_q0_dy_q; dx_s = saved_q0_dx_q;
    end else if (hit_qn) begin
      dy_s = saved_qn_dy_q; dx_s = saved_qn_dx_q;
    end else if (hit_qt1) begin
      dy_s = saved_qt1_dy_q; dx_s = saved_qt1_dx_q;
    end else if (hit_qt2) begin
      dy_s = saved_qt2_dy_q; dx_s = saved_qt2_dx_q;
    end else if (hit_qf) begin
      dy_s = saved_qf_dy_q; dx_s = saved_qf_dx_q;
    end else begin
      dy_s = 18'sd0; dx_s = 18'sd0;
    end

    ndy19 = $signed(~{dy_s[17], dy_s});
    ndx19 = $signed(~{dx_s[17], dx_s});

    iny_lo  = {1'b0, iy_s[6:0]}        + {1'b0, dy_s[6:0]};
    iny_h0  = iy_s[17:7]               + dy_s[17:7];
    iny_h1c = {iy_s[17:7], 1'b1}       + {dy_s[17:7], 1'b1};
    idle_init_in_y = $signed({(iny_lo[7] ? iny_h1c[11:1] : iny_h0), iny_lo[6:0]});

    inx_lo  = {1'b0, ix_s[6:0]}        + {1'b0, dx_s[6:0]};
    inx_h0  = ix_s[17:7]               + dx_s[17:7];
    inx_h1c = {ix_s[17:7], 1'b1}       + {dx_s[17:7], 1'b1};
    idle_init_in_x = $signed({(inx_lo[7] ? inx_h1c[11:1] : inx_h0), inx_lo[6:0]});

    yrm_lo  = {1'b0, iyr_s[6:0]}       + {1'b0, ndy19[6:0]};
    yrm_h0  = iyr_s[18:7]              + ndy19[18:7];
    yrm_h1c = {iyr_s[18:7], 1'b1}      + {ndy19[18:7], 1'b1};
    idle_init_y_rem_m1 = $signed({(yrm_lo[7] ? yrm_h1c[12:1] : yrm_h0), yrm_lo[6:0]});

    xrm_lo  = {1'b0, ixr_s[6:0]}       + {1'b0, ndx19[6:0]};
    xrm_h0  = ixr_s[18:7]              + ndx19[18:7];
    xrm_h1c = {ixr_s[18:7], 1'b1}      + {ndx19[18:7], 1'b1};
    idle_init_x_rem_m1 = $signed({(xrm_lo[7] ? xrm_h1c[12:1] : xrm_h0), xrm_lo[6:0]});
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q                   <= ST_IDLE;
      c_q                    <= '0;
      cfg_valid_q            <= 1'b0;
      error_q                <= 1'b0;
      tile_done_q            <= 1'b0;
      tile_error_q           <= 1'b0;
      stream_err_q           <= 1'b0;
      pos_count_q            <= 32'd0;
      red_len_q              <= 32'd0;
      row_bytes_q            <= 32'd0;
      stride_x_bytes_q       <= 32'd0;
      stride_y_bytes_q       <= 32'd0;
      dil_x_bytes_q          <= 32'd0;
      dil_y_bytes_q          <= 32'd0;
      ox_wrap_bytes_q        <= 32'd0;
      kx_wrap_bytes_q        <= 32'd0;
      base_pad_addr_q        <= 32'd0;
      kernel_w_m1_q          <= 16'd0;
      output_w_m1_q          <= 16'd0;
      group_c_hi_nz_q        <= 1'b0;
      in_h_plus_pad_top_q    <= 19'sd0;
      in_w_plus_pad_left_q   <= 19'sd0;
      cfg_basic_ok_q         <= 1'b0;
      mul_step_q             <= 4'd0;
      mul_issuing_q          <= 1'b0;
      mul_v1_q               <= 1'b0;
      mul_s1_q               <= 4'd0;
      mul_v2_q               <= 1'b0;
      mul_s2_q               <= 4'd0;
      sh_mul_a_q             <= 32'd0;
      sh_mul_b_q             <= 17'd0;
      sh_mul_p_q             <= 49'd0;
      cache_cfg_valid_q      <= 1'b0;
      cache_cfg_bytes_q      <= 32'd0;
      t_rows_q               <= '0;
      t_rows_m1_q            <= '0;
      t_cols_q               <= '0;
      t_active_cols_q        <= '0;
      t_slot_q               <= '0;
      t_narrow_q             <= 1'b0;
      need_div_p_q           <= 1'b0;
      need_div_q_q           <= 1'b0;
      t_qn_idx_q             <= 32'd0;
      t_qn_valid_q           <= 1'b0;
      t_pn_idx_q             <= 32'd0;
      t_pn_valid_q           <= 1'b0;
      saved_p0_v_q           <= 1'b0; saved_pn_v_q <= 1'b0;
      saved_p0_idx_q         <= 32'd0; saved_pn_idx_q <= 32'd0;
      saved_p0_oy_q          <= 16'd0; saved_p0_ox_q <= 16'd0; saved_p0_ox_last_q <= 1'b0;
      saved_pn_oy_q          <= 16'd0; saved_pn_ox_q <= 16'd0; saved_pn_ox_last_q <= 1'b0;
      saved_p0_iy_q          <= 18'sd0; saved_p0_ix_q <= 18'sd0;
      saved_pn_iy_q          <= 18'sd0; saved_pn_ix_q <= 18'sd0;
      saved_p0_iy_rem_q      <= 19'sd0; saved_p0_ix_rem_q <= 19'sd0;
      saved_pn_iy_rem_q      <= 19'sd0; saved_pn_ix_rem_q <= 19'sd0;
      saved_p0_addr_q        <= 32'd0; saved_pn_addr_q <= 32'd0;
      saved_q0_v_q           <= 1'b0; saved_qn_v_q <= 1'b0;
      saved_q0_idx_q         <= 32'd0; saved_qn_idx_q <= 32'd0;
      saved_q0_ky_q          <= 16'd0; saved_q0_kx_q <= 16'd0; saved_q0_ch_q <= 16'd0;
      saved_qn_ky_q          <= 16'd0; saved_qn_kx_q <= 16'd0;
      saved_q0_kx_last_q     <= 1'b0;  saved_qn_kx_last_q <= 1'b0;
      saved_q0_ch_rem_q      <= 16'd1; saved_qn_ch_rem_q <= 16'd1;
      saved_q0_ch_rem_hi_nz_q <= 1'b0; saved_qn_ch_rem_hi_nz_q <= 1'b0;
      saved_q0_dy_q          <= 18'sd0; saved_q0_dx_q <= 18'sd0;
      saved_qn_dy_q          <= 18'sd0; saved_qn_dx_q <= 18'sd0;
      saved_q0_off_q         <= 32'd0; saved_qn_off_q <= 32'd0;
      saved_q0_pix_off_q     <= 32'd0; saved_qn_pix_off_q <= 32'd0;
      saved_qt1_v_q          <= 1'b0;  saved_qt2_v_q <= 1'b0;  saved_qf_v_q <= 1'b0;
      saved_qt1_idx_q        <= 32'd0; saved_qt2_idx_q <= 32'd0; saved_qf_idx_q <= 32'd0;
      saved_qt1_ky_q         <= 16'd0; saved_qt1_kx_q <= 16'd0;
      saved_qt2_ky_q         <= 16'd0; saved_qt2_kx_q <= 16'd0;
      saved_qf_ky_q          <= 16'd0; saved_qf_kx_q  <= 16'd0;
      saved_qt1_kx_last_q    <= 1'b0;  saved_qt2_kx_last_q <= 1'b0; saved_qf_kx_last_q <= 1'b0;
      saved_qt1_ch_rem_q     <= 16'd1; saved_qt2_ch_rem_q <= 16'd1; saved_qf_ch_rem_q <= 16'd1;
      saved_qt1_ch_rem_hi_nz_q <= 1'b0; saved_qt2_ch_rem_hi_nz_q <= 1'b0; saved_qf_ch_rem_hi_nz_q <= 1'b0;
      saved_qt1_dy_q         <= 18'sd0; saved_qt1_dx_q <= 18'sd0;
      saved_qt2_dy_q         <= 18'sd0; saved_qt2_dx_q <= 18'sd0;
      saved_qf_dy_q          <= 18'sd0; saved_qf_dx_q  <= 18'sd0;
      saved_qt1_off_q        <= 32'd0; saved_qt2_off_q <= 32'd0; saved_qf_off_q <= 32'd0;
      saved_qt1_pix_off_q    <= 32'd0; saved_qt2_pix_off_q <= 32'd0; saved_qf_pix_off_q <= 32'd0;
      qt_step_q              <= 2'd2;
      t_new_p_q              <= 1'b0;
      cur_row_q              <= '0; cur_col_q <= '0;
      cur_cols_rem_tile_q    <= '0; cur_cols_rem_act_q <= '0;
      cur_oy_q               <= 16'd0; cur_ox_q <= 16'd0; cur_ox_last_q <= 1'b0;
      cur_iy_q               <= 18'sd0; cur_ix_q <= 18'sd0;
      cur_in_y_q             <= 18'sd0; cur_in_x_q <= 18'sd0;
      cur_y_rem_m1_q         <= 19'sd0; cur_x_rem_m1_q <= 19'sd0;
      cur_iy_rem_q           <= 19'sd0; cur_ix_rem_q <= 19'sd0;
      cur_p_addr_q           <= 32'd0;
      cur_ky_q               <= 16'd0; cur_kx_q <= 16'd0; cur_kx_last_q <= 1'b0;
      cur_ch_rem_q           <= 16'd1; cur_ch_rem_hi_nz_q <= 1'b0;
      cur_dy_q               <= 18'sd0; cur_dx_q <= 18'sd0;
      cur_q_off_q            <= 32'd0; cur_q_pix_off_q <= 32'd0;
      s1_valid_q             <= 1'b0;
      s1_slot_q              <= '0;
      s1_row_q               <= '0; s1_col_q <= '0;
      s1_mask_q              <= '0; s1_is_pad_q <= 1'b0; s1_last_q <= 1'b0;
      s1_byte_addr_q         <= 32'd0; s1_byte_off_q <= '0;
      for (int i = 0; i < META_DEPTH; i++) begin
        meta_fifo_q[i] <= '0;
      end
      meta_wptr_q            <= '0; meta_rptr_q <= '0; meta_cnt_q <= '0;
      meta_head_q            <= '0;
      tq_head_q              <= '0; tq_next_q <= '0;
      tq_cnt_q               <= 2'd0;
      div_start              <= 1'b0;
      div_dividend           <= 32'd0;
      div_divisor            <= 16'd1;
    end else begin
      tile_done_q       <= 1'b0;
      tile_error_q      <= 1'b0;
      div_start         <= 1'b0;
      cache_cfg_valid_q <= 1'b0;

      // 元数据 FIFO 推送与弹出
      if (s1_can_issue) begin
        meta_fifo_q[meta_wptr_q] <= beat_meta_t'{
          slot:     s1_slot_q,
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
        if ((meta_cnt_q == (META_AW+1)'(1)) && s1_can_issue) begin
          meta_head_q <= beat_meta_t'{
            slot:     s1_slot_q,
            row:      s1_row_q,
            col:      s1_col_q,
            mask:     s1_mask_q,
            byte_off: s1_byte_off_q,
            is_pad:   s1_is_pad_q,
            last:     s1_last_q
          };
        end else begin
          meta_head_q <= meta_fifo_q[meta_rptr_q + META_AW'(1)];
        end
      end else if (meta_empty && s1_can_issue) begin
        meta_head_q <= beat_meta_t'{
          slot:     s1_slot_q,
          row:      s1_row_q,
          col:      s1_col_q,
          mask:     s1_mask_q,
          byte_off: s1_byte_off_q,
          is_pad:   s1_is_pad_q,
          last:     s1_last_q
        };
      end
      meta_cnt_q <= meta_cnt_q + {{META_AW{1'b0}}, s1_can_issue} - {{META_AW{1'b0}}, meta_pop};

      // 2 项移位寄存 Tile 输入队列推送与弹出（零读指针 MUX）
      case ({tq_push, tq_pop})
        2'b10: begin
          if (tq_cnt_q == 2'd0) begin
            tq_head_q <= tq_in_desc;
          end else begin
            tq_next_q <= tq_in_desc;
          end
          tq_cnt_q <= tq_cnt_q + 2'd1;
        end
        2'b01: begin
          tq_head_q <= tq_next_q;
          tq_cnt_q  <= tq_cnt_q - 2'd1;
        end
        2'b11: begin
          if (tq_cnt_q == 2'd1) begin
            tq_head_q <= tq_in_desc;
          end else begin
            tq_head_q <= tq_next_q;
            tq_next_q <= tq_in_desc;
          end
        end
        default: ;
      endcase

      // Stage 1 消费更新
      if (s1_can_issue && !s0_can_advance) begin
        s1_valid_q <= 1'b0;
      end

      // 捕获 AXI 读错误并在末拍出队时回报 tile_done / tile_error（流水完成，无 ST_DRAIN 气泡）
      if (out_err_pop) begin
        stream_err_q <= 1'b1;
        tile_error_q <= 1'b1;
        error_q      <= 1'b1;
      end
      if (out_wr_fire && meta_head.last) begin
        tile_done_q  <= 1'b1;
      end

      // 并行预计算下一/下二 tap (+1/+2*group_c) 并记录新像素首 tap（含 1-beat tile 退出至 ST_IDLE 后的 qt2 计算）
      if ((st_q == ST_STREAM) || ((st_q == ST_IDLE) && (qt_step_q == 2'd1))) begin
        if (qt_step_q == 2'd0) begin
          saved_qt1_v_q            <= !qt_nxt_ovf;
          saved_qt1_idx_q          <= qt_nxt_idx;
          saved_qt1_ky_q           <= qt_nxt_ky;
          saved_qt1_kx_q           <= qt_nxt_kx;
          saved_qt1_kx_last_q      <= qt_nxt_kx_last;
          saved_qt1_ch_rem_q       <= qt_src_ch_rem;
          saved_qt1_ch_rem_hi_nz_q <= qt_src_ch_rem_hi_nz;
          saved_qt1_dy_q           <= qt_nxt_dy;
          saved_qt1_dx_q           <= qt_nxt_dx;
          saved_qt1_off_q          <= qt_nxt_off;
          saved_qt1_pix_off_q      <= qt_nxt_pix_off;
          if (t_new_p_q) begin
            saved_qf_v_q            <= 1'b1;
            saved_qf_idx_q          <= saved_q0_idx_q;
            saved_qf_ky_q           <= saved_q0_ky_q;
            saved_qf_kx_q           <= saved_q0_kx_q;
            saved_qf_kx_last_q      <= saved_q0_kx_last_q;
            saved_qf_ch_rem_q       <= saved_q0_ch_rem_q;
            saved_qf_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
            saved_qf_dy_q           <= saved_q0_dy_q;
            saved_qf_dx_q           <= saved_q0_dx_q;
            saved_qf_off_q          <= saved_q0_off_q;
            saved_qf_pix_off_q      <= saved_q0_pix_off_q;
            t_new_p_q               <= 1'b0;
          end
          qt_step_q <= 2'd1;
        end else if (qt_step_q == 2'd1) begin
          saved_qt2_v_q            <= saved_qt1_v_q && !qt_nxt_ovf;
          saved_qt2_idx_q          <= qt_nxt_idx;
          saved_qt2_ky_q           <= qt_nxt_ky;
          saved_qt2_kx_q           <= qt_nxt_kx;
          saved_qt2_kx_last_q      <= qt_nxt_kx_last;
          saved_qt2_ch_rem_q       <= qt_src_ch_rem;
          saved_qt2_ch_rem_hi_nz_q <= qt_src_ch_rem_hi_nz;
          saved_qt2_dy_q           <= qt_nxt_dy;
          saved_qt2_dx_q           <= qt_nxt_dx;
          saved_qt2_off_q          <= qt_nxt_off;
          saved_qt2_pix_off_q      <= qt_nxt_pix_off;
          qt_step_q                <= 2'd2;
        end
      end

      // 主状态机
      case (st_q)
        ST_IDLE: begin
          if (cfg_valid && cfg_ready) begin
            c_q            <= cfg;
            cfg_basic_ok_q <= cfg_basic_valid;
            cfg_valid_q    <= 1'b0;
            error_q        <= 1'b0;
            stream_err_q   <= 1'b0;
            saved_p0_v_q   <= 1'b0;
            saved_pn_v_q   <= 1'b0;
            saved_q0_v_q   <= 1'b0;
            saved_qn_v_q   <= 1'b0;
            saved_qt1_v_q  <= 1'b0;
            saved_qt2_v_q  <= 1'b0;
            saved_qf_v_q   <= 1'b0;
            qt_step_q      <= 2'd2;
            t_new_p_q      <= 1'b0;
            mul_step_q    <= 4'd0;
            mul_issuing_q <= 1'b1;
            mul_v1_q      <= 1'b0;
            mul_v2_q      <= 1'b0;
            st_q          <= ST_CFG1;
          end else if (tq_idle_fire) begin
            if (!tile_desc_ok) begin
              tile_error_q <= 1'b1;
              error_q      <= 1'b1;
            end else begin
              saved_p0_v_q    <= 1'b1;
              saved_p0_idx_q  <= tq_head.p0;
              saved_q0_v_q    <= 1'b1;
              saved_q0_idx_q  <= tq_head.q0;
              if (!(hit_p_any && !hit_q_any && (qt_step_q == 2'd1))) begin
                saved_qt1_v_q <= 1'b0;
                saved_qt2_v_q <= 1'b0;
                qt_step_q     <= 2'd0;
              end
              t_new_p_q       <= !hit_p0;
              t_rows_q        <= tq_head.rows;
              t_rows_m1_q     <= tq_head.rows - RW'(1);
              t_cols_q        <= tile_cols_eff;
              t_active_cols_q <= tile_active_cols_c;
              t_slot_q        <= tq_head.slot;
              t_narrow_q      <= tq_head.narrow;
              t_qn_idx_q      <= tq_head.q0 + {{(32-RW){1'b0}}, tile_cols_eff};
              t_qn_valid_q    <= tq_head.q_has_more;
              t_pn_idx_q      <= tile_p_end_32;
              t_pn_valid_q    <= tile_p_has_more;

              // 检查 p0 1-tile 连续性（直接复用 saved_p0_*，0 气泡直达）
              if (hit_p0) begin
                need_div_p_q <= 1'b0;
              end else if (hit_pn) begin
                saved_p0_oy_q      <= saved_pn_oy_q;
                saved_p0_ox_q      <= saved_pn_ox_q;
                saved_p0_ox_last_q <= saved_pn_ox_last_q;
                saved_p0_iy_q     <= saved_pn_iy_q;
                saved_p0_ix_q     <= saved_pn_ix_q;
                saved_p0_iy_rem_q <= saved_pn_iy_rem_q;
                saved_p0_ix_rem_q <= saved_pn_ix_rem_q;
                saved_p0_addr_q   <= saved_pn_addr_q;
                need_div_p_q      <= 1'b0;
              end else if (hit_p_zero) begin
                saved_p0_oy_q      <= 16'd0;
                saved_p0_ox_q      <= 16'd0;
                saved_p0_ox_last_q <= (output_w_m1_q == 16'd0);
                saved_p0_iy_q     <= -$signed({2'b00, c_q.pad_top});
                saved_p0_ix_q     <= -$signed({2'b00, c_q.pad_left});
                saved_p0_iy_rem_q <= in_h_plus_pad_top_q;
                saved_p0_ix_rem_q <= in_w_plus_pad_left_q;
                saved_p0_addr_q   <= base_pad_addr_q;
                need_div_p_q      <= 1'b0;
              end else begin
                need_div_p_q      <= 1'b1;
              end

              // 检查 q0 连续性（含 +1/+2*group_c 跨 tap、首 tap 快照与 tap0 直接命中，0 气泡直达）
              if (hit_q0) begin
                need_div_q_q <= 1'b0;
              end else if (hit_qn) begin
                saved_q0_ky_q           <= saved_qn_ky_q;
                saved_q0_kx_q           <= saved_qn_kx_q;
                saved_q0_kx_last_q      <= saved_qn_kx_last_q;
                saved_q0_ch_rem_q       <= saved_qn_ch_rem_q;
                saved_q0_ch_rem_hi_nz_q <= saved_qn_ch_rem_hi_nz_q;
                saved_q0_dy_q           <= saved_qn_dy_q;
                saved_q0_dx_q           <= saved_qn_dx_q;
                saved_q0_off_q          <= saved_qn_off_q;
                saved_q0_pix_off_q      <= saved_qn_pix_off_q;
                need_div_q_q            <= 1'b0;
              end else if (hit_qt1) begin
                saved_q0_ky_q           <= saved_qt1_ky_q;
                saved_q0_kx_q           <= saved_qt1_kx_q;
                saved_q0_kx_last_q      <= saved_qt1_kx_last_q;
                saved_q0_ch_rem_q       <= saved_qt1_ch_rem_q;
                saved_q0_ch_rem_hi_nz_q <= saved_qt1_ch_rem_hi_nz_q;
                saved_q0_dy_q           <= saved_qt1_dy_q;
                saved_q0_dx_q           <= saved_qt1_dx_q;
                saved_q0_off_q          <= saved_qt1_off_q;
                saved_q0_pix_off_q      <= saved_qt1_pix_off_q;
                need_div_q_q            <= 1'b0;
              end else if (hit_qt2) begin
                saved_q0_ky_q           <= saved_qt2_ky_q;
                saved_q0_kx_q           <= saved_qt2_kx_q;
                saved_q0_kx_last_q      <= saved_qt2_kx_last_q;
                saved_q0_ch_rem_q       <= saved_qt2_ch_rem_q;
                saved_q0_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q;
                saved_q0_dy_q           <= saved_qt2_dy_q;
                saved_q0_dx_q           <= saved_qt2_dx_q;
                saved_q0_off_q          <= saved_qt2_off_q;
                saved_q0_pix_off_q      <= saved_qt2_pix_off_q;
                need_div_q_q            <= 1'b0;
              end else if (hit_qf) begin
                saved_q0_ky_q           <= saved_qf_ky_q;
                saved_q0_kx_q           <= saved_qf_kx_q;
                saved_q0_kx_last_q      <= saved_qf_kx_last_q;
                saved_q0_ch_rem_q       <= saved_qf_ch_rem_q;
                saved_q0_ch_rem_hi_nz_q <= saved_qf_ch_rem_hi_nz_q;
                saved_q0_dy_q           <= saved_qf_dy_q;
                saved_q0_dx_q           <= saved_qf_dx_q;
                saved_q0_off_q          <= saved_qf_off_q;
                saved_q0_pix_off_q      <= saved_qf_pix_off_q;
                need_div_q_q            <= 1'b0;
              end else if (hit_q_tap0) begin
                saved_q0_ky_q           <= 16'd0;
                saved_q0_kx_q           <= 16'd0;
                saved_q0_kx_last_q      <= (kernel_w_m1_q == 16'd0);
                saved_q0_ch_rem_q       <= tap0_ch_rem;
                saved_q0_ch_rem_hi_nz_q <= tap0_ch_rem_hi_nz;
                saved_q0_dy_q           <= 18'sd0;
                saved_q0_dx_q           <= 18'sd0;
                saved_q0_off_q          <= tap0_off;
                saved_q0_pix_off_q      <= 32'd0;
                need_div_q_q            <= 1'b0;
              end else begin
                need_div_q_q            <= 1'b1;
              end

              // 路由：全命中直接进入 ST_STREAM（0 周期坐标恢复气泡！）
              if (hit_p_any && hit_q_any) begin
                cur_row_q           <= '0;
                cur_col_q           <= '0;
                cur_cols_rem_tile_q <= tile_cols_eff;
                cur_cols_rem_act_q  <= tile_active_cols_c;

                if (hit_p0) begin
                  cur_oy_q     <= saved_p0_oy_q; cur_ox_q <= saved_p0_ox_q; cur_ox_last_q <= saved_p0_ox_last_q;
                  cur_iy_q     <= saved_p0_iy_q; cur_ix_q <= saved_p0_ix_q;
                  cur_iy_rem_q <= saved_p0_iy_rem_q; cur_ix_rem_q <= saved_p0_ix_rem_q;
                  cur_p_addr_q <= saved_p0_addr_q;
                end else if (hit_pn) begin
                  cur_oy_q     <= saved_pn_oy_q; cur_ox_q <= saved_pn_ox_q; cur_ox_last_q <= saved_pn_ox_last_q;
                  cur_iy_q     <= saved_pn_iy_q; cur_ix_q <= saved_pn_ix_q;
                  cur_iy_rem_q <= saved_pn_iy_rem_q; cur_ix_rem_q <= saved_pn_ix_rem_q;
                  cur_p_addr_q <= saved_pn_addr_q;
                end else begin
                  cur_oy_q     <= 16'd0; cur_ox_q <= 16'd0; cur_ox_last_q <= (output_w_m1_q == 16'd0);
                  cur_iy_q     <= -$signed({2'b00, c_q.pad_top});
                  cur_ix_q     <= -$signed({2'b00, c_q.pad_left});
                  cur_iy_rem_q <= in_h_plus_pad_top_q;
                  cur_ix_rem_q <= in_w_plus_pad_left_q;
                  cur_p_addr_q <= base_pad_addr_q;
                end

                if (hit_q0) begin
                  cur_ky_q           <= saved_q0_ky_q; cur_kx_q <= saved_q0_kx_q; cur_kx_last_q <= saved_q0_kx_last_q;
                  cur_ch_rem_q       <= saved_q0_ch_rem_q;
                  cur_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
                  cur_dy_q           <= saved_q0_dy_q; cur_dx_q <= saved_q0_dx_q;
                  cur_q_pix_off_q    <= saved_q0_pix_off_q;
                end else if (hit_qn) begin
                  cur_ky_q           <= saved_qn_ky_q; cur_kx_q <= saved_qn_kx_q; cur_kx_last_q <= saved_qn_kx_last_q;
                  cur_ch_rem_q       <= saved_qn_ch_rem_q;
                  cur_ch_rem_hi_nz_q <= saved_qn_ch_rem_hi_nz_q;
                  cur_dy_q           <= saved_qn_dy_q; cur_dx_q <= saved_qn_dx_q;
                  cur_q_pix_off_q    <= saved_qn_pix_off_q;
                end else if (hit_qt1) begin
                  cur_ky_q           <= saved_qt1_ky_q; cur_kx_q <= saved_qt1_kx_q; cur_kx_last_q <= saved_qt1_kx_last_q;
                  cur_ch_rem_q       <= saved_qt1_ch_rem_q;
                  cur_ch_rem_hi_nz_q <= saved_qt1_ch_rem_hi_nz_q;
                  cur_dy_q           <= saved_qt1_dy_q; cur_dx_q <= saved_qt1_dx_q;
                  cur_q_pix_off_q    <= saved_qt1_pix_off_q;
                end else if (hit_qt2) begin
                  cur_ky_q           <= saved_qt2_ky_q; cur_kx_q <= saved_qt2_kx_q; cur_kx_last_q <= saved_qt2_kx_last_q;
                  cur_ch_rem_q       <= saved_qt2_ch_rem_q;
                  cur_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q;
                  cur_dy_q           <= saved_qt2_dy_q; cur_dx_q <= saved_qt2_dx_q;
                  cur_q_pix_off_q    <= saved_qt2_pix_off_q;
                end else if (hit_qf) begin
                  cur_ky_q           <= saved_qf_ky_q; cur_kx_q <= saved_qf_kx_q; cur_kx_last_q <= saved_qf_kx_last_q;
                  cur_ch_rem_q       <= saved_qf_ch_rem_q;
                  cur_ch_rem_hi_nz_q <= saved_qf_ch_rem_hi_nz_q;
                  cur_dy_q           <= saved_qf_dy_q; cur_dx_q <= saved_qf_dx_q;
                  cur_q_pix_off_q    <= saved_qf_pix_off_q;
                end else begin
                  cur_ky_q           <= 16'd0; cur_kx_q <= 16'd0; cur_kx_last_q <= (kernel_w_m1_q == 16'd0);
                  cur_ch_rem_q       <= tap0_ch_rem;
                  cur_ch_rem_hi_nz_q <= tap0_ch_rem_hi_nz;
                  cur_dy_q           <= 18'sd0; cur_dx_q <= 18'sd0;
                  cur_q_pix_off_q    <= 32'd0;
                end
                cur_q_off_q        <= cur_q_off_other_k;

                cur_in_y_q     <= idle_init_in_y;
                cur_in_x_q     <= idle_init_in_x;
                cur_y_rem_m1_q <= idle_init_y_rem_m1;
                cur_x_rem_m1_q <= idle_init_x_rem_m1;
                st_q <= ST_STREAM;
              end else if (!hit_p_any) begin
                div_start    <= 1'b1;
                div_dividend <= tq_head.p0;
                div_divisor  <= c_q.output_w;
                st_q         <= ST_DIV_P;
              end else if (qt_step_q == 2'd1) begin
                // 1-beat tile 刚离开 ST_STREAM，本拍背景正在生成 saved_qt2_*，下拍先核对 qt2（1 拍直达，免 42 拍除法！）
                st_q         <= ST_QT2_CHECK;
              end else begin
                div_start    <= 1'b1;
                div_dividend <= tq_head.q0;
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
              4'd5:  pos_count_q       <= sh_mul_p_q[31:0];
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
          ox_wrap_bytes_q      <= stride_y_bytes_q - ox_wrap_bytes_q;
          kx_wrap_bytes_q      <= dil_y_bytes_q - kx_wrap_bytes_q;
          kernel_w_m1_q        <= c_q.kernel_w - 16'd1;
          output_w_m1_q        <= c_q.output_w - 16'd1;
          group_c_hi_nz_q      <= (|c_q.group_c[15:4]);
          in_h_plus_pad_top_q  <= $signed({3'b000, c_q.input_h}) + $signed({3'b000, c_q.pad_top});
          in_w_plus_pad_left_q <= $signed({3'b000, c_q.input_w}) + $signed({3'b000, c_q.pad_left});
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
                saved_p0_iy_q     <= $signed({2'b00, sh_mul_p_q[15:0]}) - $signed({2'b00, c_q.pad_top});
                saved_p0_iy_rem_q <= in_h_plus_pad_top_q - $signed({3'b000, sh_mul_p_q[15:0]});
                saved_p0_addr_q   <= base_pad_addr_q;
              end
              4'd1: begin
                saved_p0_ix_q     <= $signed({2'b00, sh_mul_p_q[15:0]}) - $signed({2'b00, c_q.pad_left});
                saved_p0_ix_rem_q <= in_w_plus_pad_left_q - $signed({3'b000, sh_mul_p_q[15:0]});
              end
              4'd2: saved_p0_addr_q <= saved_p0_addr_q + sh_mul_p_q[31:0];
              4'd3: saved_p0_addr_q <= saved_p0_addr_q + sh_mul_p_q[31:0];
              4'd4: begin
                saved_q0_dy_q      <= $signed({2'b00, sh_mul_p_q[15:0]});
                saved_q0_off_q     <= c_q.input_s16 ? {15'd0, saved_q0_ch_q, 1'b0} : {16'd0, saved_q0_ch_q};
                saved_q0_pix_off_q <= 32'd0;
                saved_q0_ch_rem_q  <= c_q.group_c - saved_q0_ch_q;
              end
              4'd5: begin
                saved_q0_dx_q           <= $signed({2'b00, sh_mul_p_q[15:0]});
                saved_q0_ch_rem_hi_nz_q <= (|saved_q0_ch_rem_q[15:4]);
              end
              4'd6: begin
                saved_q0_off_q     <= saved_q0_off_q + sh_mul_p_q[31:0];
                saved_q0_pix_off_q <= saved_q0_pix_off_q + sh_mul_p_q[31:0];
              end
              default: begin
                saved_q0_off_q     <= saved_q0_off_q + sh_mul_p_q[31:0];
                saved_q0_pix_off_q <= saved_q0_pix_off_q + sh_mul_p_q[31:0];
              end
            endcase
          end

          if (!mul_issuing_q && !mul_v1_q && !mul_v2_q) begin
            saved_p0_ox_last_q <= (saved_p0_ox_q == output_w_m1_q);
            saved_q0_kx_last_q <= (saved_q0_kx_q == kernel_w_m1_q);
            cur_oy_q           <= saved_p0_oy_q;
            cur_ox_q           <= saved_p0_ox_q;
            cur_ox_last_q      <= (saved_p0_ox_q == output_w_m1_q);
            cur_iy_q           <= saved_p0_iy_q;
            cur_ix_q           <= saved_p0_ix_q;
            cur_iy_rem_q       <= saved_p0_iy_rem_q;
            cur_ix_rem_q       <= saved_p0_ix_rem_q;
            cur_p_addr_q       <= saved_p0_addr_q;

            cur_ky_q           <= saved_q0_ky_q;
            cur_kx_q           <= saved_q0_kx_q;
            cur_kx_last_q      <= (saved_q0_kx_q == kernel_w_m1_q);
            cur_ch_rem_q       <= saved_q0_ch_rem_q;
            cur_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
            cur_dy_q           <= saved_q0_dy_q;
            cur_dx_q           <= saved_q0_dx_q;
            cur_in_y_q         <= saved_p0_iy_q + saved_q0_dy_q;
            cur_in_x_q         <= saved_p0_ix_q + saved_q0_dx_q;
            cur_y_rem_m1_q     <= saved_p0_iy_rem_q + $signed(~{saved_q0_dy_q[17], saved_q0_dy_q});
            cur_x_rem_m1_q     <= saved_p0_ix_rem_q + $signed(~{saved_q0_dx_q[17], saved_q0_dx_q});
            cur_q_off_q        <= cur_q_off_other_k;
            cur_q_pix_off_q    <= saved_q0_pix_off_q;

            cur_row_q           <= '0;
            cur_col_q           <= '0;
            cur_cols_rem_tile_q <= t_cols_q;
            cur_cols_rem_act_q  <= t_active_cols_q;
            mul_step_q          <= 4'd0;
            st_q                <= ST_STREAM;
          end
        end

        ST_STREAM: begin
          if (s0_can_advance) begin
            // 寄存到 Stage 1
            s1_valid_q     <= 1'b1;
            s1_slot_q      <= t_slot_q;
            s1_row_q       <= cur_row_q[CW-1:0];
            s1_col_q       <= cur_col_q[CW-1:0];
            s1_mask_q      <= s0_beat_mask;
            s1_is_pad_q    <= s0_is_pad;
            s1_last_q      <= s0_tile_last;
            s1_byte_addr_q <= s0_byte_addr;
            s1_byte_off_q  <= s0_byte_off;

            if (s0_row_done) begin
              // 在第 0 行末尾缓存 q_next（下一顺序 q tile 0 气泡直达）
              if ((cur_row_q == '0) && t_qn_valid_q) begin
                saved_qn_v_q            <= 1'b1;
                saved_qn_idx_q          <= t_qn_idx_q;
                saved_qn_ky_q           <= nxt_ky;
                saved_qn_kx_q           <= nxt_kx;
                saved_qn_kx_last_q      <= nxt_kx_last;
                saved_qn_ch_rem_q       <= nxt_ch_rem;
                saved_qn_ch_rem_hi_nz_q <= nxt_ch_rem_hi_nz;
                saved_qn_dy_q           <= nxt_dy;
                saved_qn_dx_q           <= nxt_dx;
                saved_qn_off_q          <= nxt_q_off;
                saved_qn_pix_off_q      <= nxt_q_pix_off;
              end

              if (s0_tile_last) begin
                // 在最后一行末尾缓存 p_next（下一顺序 p tile 0 气泡直达）
                if (t_pn_valid_q) begin
                  saved_pn_v_q      <= 1'b1;
                  saved_pn_idx_q    <= t_pn_idx_q;
                  saved_pn_oy_q      <= nxt_oy;
                  saved_pn_ox_q      <= nxt_ox;
                  saved_pn_ox_last_q <= nxt_ox_last;
                  saved_pn_iy_q     <= nxt_iy;
                  saved_pn_ix_q     <= nxt_ix;
                  saved_pn_iy_rem_q <= nxt_iy_rem;
                  saved_pn_ix_rem_q <= nxt_ix_rem;
                  saved_pn_addr_q   <= nxt_p_addr;
                end
                st_q <= ST_IDLE;
              end else begin
                // 换到下一行：复位 q 到 q0，p 步进到下一输出位置
                cur_row_q           <= cur_row_q + RW'(1);
                cur_col_q           <= '0;
                cur_cols_rem_tile_q <= t_cols_q;
                cur_cols_rem_act_q  <= t_active_cols_q;
                cur_oy_q            <= nxt_oy;
                cur_ox_q            <= nxt_ox;
                cur_ox_last_q       <= nxt_ox_last;
                cur_iy_q            <= nxt_iy;
                cur_ix_q            <= nxt_ix;
                cur_iy_rem_q        <= nxt_iy_rem;
                cur_ix_rem_q        <= nxt_ix_rem;
                cur_p_addr_q        <= nxt_p_addr;
                cur_ky_q            <= saved_q0_ky_q;
                cur_kx_q            <= saved_q0_kx_q;
                cur_kx_last_q       <= saved_q0_kx_last_q;
                cur_ch_rem_q        <= saved_q0_ch_rem_q;
                cur_ch_rem_hi_nz_q  <= saved_q0_ch_rem_hi_nz_q;
                cur_dy_q            <= saved_q0_dy_q;
                cur_dx_q            <= saved_q0_dx_q;
                cur_in_y_q          <= nxt_row_in_y;
                cur_in_x_q          <= nxt_row_in_x;
                cur_y_rem_m1_q      <= nxt_row_y_rem_m1;
                cur_x_rem_m1_q      <= nxt_row_x_rem_m1;
                cur_q_off_q         <= cur_q_off_other_k;
                cur_q_pix_off_q     <= saved_q0_pix_off_q;
              end
            end else begin
              // 同行内推进 q
              cur_col_q           <= nxt_col;
              cur_cols_rem_tile_q <= nxt_cols_rem_tile;
              if (!s0_past_active) begin
                cur_cols_rem_act_q <= nxt_cols_rem_act;
              end
              cur_ky_q           <= nxt_ky;
              cur_kx_q           <= nxt_kx;
              cur_kx_last_q      <= nxt_kx_last;
              cur_ch_rem_q       <= nxt_ch_rem;
              cur_ch_rem_hi_nz_q <= nxt_ch_rem_hi_nz;
              cur_dy_q           <= nxt_dy;
              cur_dx_q           <= nxt_dx;
              cur_in_y_q         <= nxt_in_y;
              cur_in_x_q         <= nxt_in_x;
              cur_y_rem_m1_q     <= nxt_y_rem_m1;
              cur_x_rem_m1_q     <= nxt_x_rem_m1;
              cur_q_off_q        <= nxt_q_off_k;
              cur_q_pix_off_q    <= nxt_q_pix_off;
            end
          end
        end

        ST_QT2_CHECK: begin
          if (saved_qt2_v_q && (saved_q0_idx_q == saved_qt2_idx_q)) begin
            saved_q0_ky_q           <= saved_qt2_ky_q;
            saved_q0_kx_q           <= saved_qt2_kx_q;
            saved_q0_kx_last_q      <= saved_qt2_kx_last_q;
            saved_q0_ch_rem_q       <= saved_qt2_ch_rem_q;
            saved_q0_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q;
            saved_q0_dy_q           <= saved_qt2_dy_q;
            saved_q0_dx_q           <= saved_qt2_dx_q;
            saved_q0_off_q          <= saved_qt2_off_q;
            saved_q0_pix_off_q      <= saved_qt2_pix_off_q;
            need_div_q_q            <= 1'b0;
            saved_qt1_v_q           <= 1'b0;
            saved_qt2_v_q           <= 1'b0;
            qt_step_q               <= 2'd0;

            cur_row_q               <= '0;
            cur_col_q               <= '0;
            cur_cols_rem_tile_q     <= t_cols_q;
            cur_cols_rem_act_q      <= t_active_cols_q;
            cur_oy_q                <= saved_p0_oy_q;
            cur_ox_q                <= saved_p0_ox_q;
            cur_ox_last_q           <= saved_p0_ox_last_q;
            cur_iy_q                <= saved_p0_iy_q;
            cur_ix_q                <= saved_p0_ix_q;
            cur_iy_rem_q            <= saved_p0_iy_rem_q;
            cur_ix_rem_q            <= saved_p0_ix_rem_q;
            cur_p_addr_q            <= saved_p0_addr_q;
            cur_ky_q                <= saved_qt2_ky_q;
            cur_kx_q                <= saved_qt2_kx_q;
            cur_kx_last_q           <= saved_qt2_kx_last_q;
            cur_ch_rem_q            <= saved_qt2_ch_rem_q;
            cur_ch_rem_hi_nz_q      <= saved_qt2_ch_rem_hi_nz_q;
            cur_dy_q                <= saved_qt2_dy_q;
            cur_dx_q                <= saved_qt2_dx_q;
            cur_in_y_q              <= saved_p0_iy_q + saved_qt2_dy_q;
            cur_in_x_q              <= saved_p0_ix_q + saved_qt2_dx_q;
            cur_y_rem_m1_q          <= saved_p0_iy_rem_q + $signed(~{saved_qt2_dy_q[17], saved_qt2_dy_q});
            cur_x_rem_m1_q          <= saved_p0_ix_rem_q + $signed(~{saved_qt2_dx_q[17], saved_qt2_dx_q});
            cur_q_off_q             <= cur_q_off_other_k;
            cur_q_pix_off_q         <= saved_qt2_pix_off_q;
            st_q                    <= ST_STREAM;
          end else begin
            saved_qt1_v_q <= 1'b0;
            saved_qt2_v_q <= 1'b0;
            qt_step_q     <= 2'd0;
            div_start     <= 1'b1;
            div_dividend  <= saved_q0_idx_q;
            div_divisor   <= c_q.group_c;
            st_q          <= ST_DIV_Q1;
          end
        end

        default: st_q <= ST_IDLE;
      endcase
    end
  end
endmodule

`default_nettype wire
