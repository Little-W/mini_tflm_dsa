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
  input  wire                             rlast,
  // 128-bit Local-SRAM (0xF000_0000) 直通读端口（绕过 blocking cache refill）
  input  wire [31:0]                      i_sp_fast_bytes = 32'd0,
  output wire                             o_sp_fast_rd_en,
  output wire [15:0]                      o_sp_fast_rd_addr,
  input  wire                             i_sp_fast_rd_gnt = 1'b0,
  input  wire [127:0]                     i_sp_fast_rd_data = 128'd0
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
    ST_STREAM  = 4'd9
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
  logic [15:0]        kernel_w_m2_q;       // kernel_w - 2
  logic               kernel_w_eq1_q;      // kernel_w == 1
  logic        pack_c1_en_q;
  logic        pack_c3_en_q;
  logic [16:0]        group_c_2x_q;        // 2 * group_c
  logic [31:0]        dil_x_2x_bytes_q;    // 2 * dil_x_bytes
  logic [31:0]        dil_y_2x_bytes_q;    // 2 * dil_y_bytes
  logic [31:0]        kx_wrap_plus_dx_q;   // kx_wrap_bytes + dil_x_bytes
  logic [15:0]        tap1_ky_q, tap1_kx_q;
  logic               tap1_kx_last_q;
  logic signed [17:0] tap1_dy_q, tap1_dx_q;
  logic [31:0]        tap1_pix_off_q;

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
  logic        sp_fast_en_q;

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

  // DWConv/Pool 跨 tap 连续性预计算缓存（+1*group_c, +2*group_c, 当前像素首 tap, 行首 ox=0 首 tap）
  logic               saved_qt1_v_q, saved_qt2_v_q, saved_qf_v_q, saved_qrow_v_q;
  logic [31:0]        saved_qt1_idx_q, saved_qt2_idx_q, saved_qf_idx_q, saved_qrow_idx_q;
  logic [15:0]        saved_qt1_ky_q, saved_qt1_kx_q, saved_qt2_ky_q, saved_qt2_kx_q;
  logic [15:0]        saved_qf_ky_q, saved_qf_kx_q, saved_qrow_ky_q, saved_qrow_kx_q;
  logic               saved_qt1_kx_last_q, saved_qt2_kx_last_q, saved_qf_kx_last_q, saved_qrow_kx_last_q;
  logic [15:0]        saved_qt1_ch_rem_q, saved_qt2_ch_rem_q, saved_qf_ch_rem_q, saved_qrow_ch_rem_q;
  logic               saved_qt1_ch_rem_hi_nz_q, saved_qt2_ch_rem_hi_nz_q, saved_qf_ch_rem_hi_nz_q, saved_qrow_ch_rem_hi_nz_q;
  logic signed [17:0] saved_qt1_dy_q, saved_qt1_dx_q, saved_qt2_dy_q, saved_qt2_dx_q;
  logic signed [17:0] saved_qf_dy_q, saved_qf_dx_q, saved_qrow_dy_q, saved_qrow_dx_q;
  logic [31:0]        saved_qt1_off_q, saved_qt2_off_q, saved_qf_off_q, saved_qrow_off_q;
  logic [31:0]        saved_qt1_pix_off_q, saved_qt2_pix_off_q, saved_qf_pix_off_q, saved_qrow_pix_off_q;
  logic               qt_pend_q;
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
  logic [3:0]         cur_kx_rem_m1_q;
  logic               cur_x_rem_hi_nz_q;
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

  logic meta_full_q;
  logic meta_empty_q;
  logic cache_idle_q;
  wire meta_full  = meta_full_q;
  wire meta_empty = meta_empty_q;
  beat_meta_t meta_head_q;
  beat_meta_t meta_head;
  assign meta_head = meta_head_q;

  // Local-SRAM 2 级寄存直通流水（R1: 同步 BRAM 读 + 64b/32b lane 选择；R2: 8 项响应 FIFO + 寄存队头）
  localparam int SP_LANE_W = (BUS_WIDTH >= 128) ? 1 : $clog2(128 / BUS_WIDTH);
  logic                      sp_r1_valid_q;
  logic [SP_LANE_W-1:0]      sp_r1_lane_q;
  logic [BUS_WIDTH-1:0]      sp_rsp_fifo_q [META_DEPTH];
  logic [BUS_WIDTH-1:0]      sp_rsp_head_q;
  logic [META_AW-1:0]        sp_rsp_wptr_q;
  logic [META_AW-1:0]        sp_rsp_rptr_q;
  logic [META_AW:0]          sp_rsp_cnt_q;

  // Local-SRAM 直通路径从 S0 直接发射（16-bit 加法 4 级 CARRY4，省去 s1 周期延迟）
  wire [15:0] sp_s0_addr16 = cur_p_addr_q[15:0] + cur_q_off_q[15:0];
  wire sp_req_en       = (st_q == ST_STREAM) && !s0_is_pad && sp_fast_en_q && !meta_full;
  wire sp_req_fire     = sp_req_en && i_sp_fast_rd_gnt;
  assign o_sp_fast_rd_en   = sp_req_en;
  assign o_sp_fast_rd_addr = {4'd0, sp_s0_addr16[15:4]};

  wire [SP_LANE_W-1:0] s0_sp_lane = (BUS_WIDTH == 64) ? SP_LANE_W'(sp_s0_addr16[3]) :
                                    (BUS_WIDTH == 32) ? SP_LANE_W'(sp_s0_addr16[3:2]) :
                                                        '0;
  logic [BUS_WIDTH-1:0] sp_r1_word;
  always_comb begin
    if (BUS_WIDTH == 64) begin
      sp_r1_word = sp_r1_lane_q[0] ? i_sp_fast_rd_data[127:64] : i_sp_fast_rd_data[63:0];
    end else if (BUS_WIDTH == 32) begin
      unique case (sp_r1_lane_q)
        2'd0:    sp_r1_word = i_sp_fast_rd_data[31:0];
        2'd1:    sp_r1_word = i_sp_fast_rd_data[63:32];
        2'd2:    sp_r1_word = i_sp_fast_rd_data[95:64];
        default: sp_r1_word = i_sp_fast_rd_data[127:96];
      endcase
    end else begin
      sp_r1_word = i_sp_fast_rd_data[BUS_WIDTH-1:0];
    end
  end

  wire sp_rsp_empty      = (sp_rsp_cnt_q == '0);
  wire sp_rsp_valid      = !sp_rsp_empty || sp_r1_valid_q;
  wire data_rsp_valid    = sp_fast_en_q ? sp_rsp_valid : cache_rsp_valid;
  wire data_rsp_error    = sp_fast_en_q ? 1'b0         : cache_rsp_error;
  wire [BUS_WIDTH-1:0] sp_rsp_word_eff = sp_rsp_empty ? sp_r1_word : sp_rsp_head_q;
  wire [BUS_WIDTH-1:0] data_rsp_word = sp_fast_en_q ? sp_rsp_word_eff : cache_rsp_data;

  // Stage 1 推送至元数据 FIFO（非 pad 拍按地址空间发射直通 SRAM 或缓存读请求）
  wire s1_can_issue      = s1_valid_q && !sp_fast_en_q && !meta_full &&
                           (s1_is_pad_q || cache_req_ready);
  assign cache_req_valid = s1_valid_q && !s1_is_pad_q && !sp_fast_en_q && !meta_full;
  assign cache_req_addr  = {s1_byte_addr_q[31:OFF_W], {OFF_W{1'b0}}};

  // Stage 2 消费条件：pad 拍无需等待响应，有效拍与直通/缓存响应对齐消费（彻底切断 rsp_error -> cache_rsp_ready 组合回路）
  wire out_can_pop       = !meta_empty && !stream_err_q && (meta_head.is_pad || data_rsp_valid);
  wire out_err_seen      = !meta_empty && !stream_err_q && !meta_head.is_pad && data_rsp_valid && data_rsp_error;
  wire out_err_pop       = out_err_seen && wr_ready;
  wire out_wr_valid_int  = out_can_pop && !out_err_seen;
  wire out_wr_fire       = out_wr_valid_int && wr_ready;
  wire meta_pop          = out_wr_fire || out_err_pop || (stream_err_q && !meta_empty && (meta_head.is_pad || data_rsp_valid));
  wire data_rsp_pop      = !meta_empty && !meta_head.is_pad &&
                           (stream_err_q || wr_ready);
  assign cache_rsp_ready = !sp_fast_en_q && data_rsp_pop;
  wire sp_rsp_pop        = sp_fast_en_q && sp_rsp_valid && data_rsp_pop;

  // Stage 2 流式对齐打包器
  conv_stream_formatter #(
    .LANES     (EFF_LANES),
    .BUS_WIDTH (BUS_WIDTH)
  ) u_fmt (
    .i_word_data    (data_rsp_word),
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
    logic              p_is_zero;
    logic              q_is_tap0;
    logic              q_is_tap1;
    logic [15:0]       tap01_ch_rem;
    logic              tap01_ch_rem_hi_nz;
    logic [31:0]       tap01_off;
  } tile_desc_t;

  tile_desc_t   tq_head_q, tq_next_q;
  logic [1:0]   tq_cnt_q;
  wire          tq_empty = (tq_cnt_q == 2'd0);
  wire          tq_full  = (tq_cnt_q == 2'd2);
  tile_desc_t   tq_head;
  // 2 项移位寄存队列（纯寄存队头，彻底消除 tile_p0/q0 旁路 MUX 串入 32-bit 相等比较）
  wire          tq_in_valid = tile_valid && tile_ready;
  wire          tq_has_item = !tq_empty;
  assign        tq_head     = tq_head_q;

  logic [RW-1:0] tile_cols_eff;
  logic [RW-1:0] tile_active_cols_c;
  logic [31:0]   tile_p_end_32;
  logic          tile_p_has_more;
  (* keep = "true" *) logic tile_desc_ok;
  (* keep = "true" *) logic in_desc_ok_k;
  tile_desc_t    tq_in_desc;

  // 在进入 2 项输入队列时以 8-bit 进位选择预计算边界与校验标志（0 周期开销，压缩 CARRY4 级数）
  always_comb begin
    logic [RW-1:0] in_cols_eff;
    logic [8:0]    p_lo0, p_lo1_0, p_lo1_1, p_hi0_0, p_hi1_0, p_hi_b1_0, p_hi_b1_1;
    logic [7:0]    p_lo_hi8;
    logic          p_lo_borrow, p_lo_hi_nz, p_lo_ge, p_lo_gt;
    logic          p_hi0_neg, p_hi1_neg, p_hi0_nz, p_hi1_nz;
    logic          p_ge_rows, p_gt_rows;
    logic [8:0]    q_lo0, q_lo1_0, q_lo1_1, q_hi0_0, q_hi1_0, q_hi_b1_0, q_hi_b1_1;
    logic [7:0]    q_lo_hi8;
    logic          q_lo_borrow, q_hi0_neg, q_hi1_neg, q_hi0_nz, q_hi1_nz, q_lo_nz, q_lo_hi_nz;
    logic          q_in_range, q_rem_ge_cols, q_rem_gt_cols;
    logic [RW-1:0] in_active_cols;

    in_cols_eff = (tile_cols == '0) ? RW'(SIZE) : tile_cols;

    q_lo0       = {1'b0, red_len_q[7:0]}   - {1'b0, tile_q0[7:0]};
    q_lo1_0     = {1'b0, red_len_q[15:8]}  - {1'b0, tile_q0[15:8]};
    q_lo1_1     = {1'b0, red_len_q[15:8]}  + {1'b1, ~tile_q0[15:8]};
    q_lo_borrow = q_lo0[8] ? q_lo1_1[8] : q_lo1_0[8];
    q_lo_hi8    = q_lo0[8] ? q_lo1_1[7:0] : q_lo1_0[7:0];
    q_lo_nz     = (|q_lo0[7:0]) || (|q_lo_hi8);
    q_lo_hi_nz  = (|q_lo_hi8) || (|q_lo0[7:RW]);
    q_hi0_0     = {1'b0, red_len_q[23:16]} - {1'b0, tile_q0[23:16]};
    q_hi1_0     = {1'b0, red_len_q[23:16]} + {1'b1, ~tile_q0[23:16]};
    q_hi_b1_0   = {1'b0, red_len_q[31:24]} - {1'b0, tile_q0[31:24]};
    q_hi_b1_1   = {1'b0, red_len_q[31:24]} + {1'b1, ~tile_q0[31:24]};
    q_hi0_neg   = q_hi0_0[8] ? q_hi_b1_1[8] : q_hi_b1_0[8];
    q_hi1_neg   = q_hi1_0[8] ? q_hi_b1_1[8] : q_hi_b1_0[8];
    q_hi0_nz    = (|q_hi0_0[7:0]) || (q_hi0_0[8] ? (|q_hi_b1_1[7:0]) : (|q_hi_b1_0[7:0]));
    q_hi1_nz    = (|q_hi1_0[7:0]) || (q_hi1_0[8] ? (|q_hi_b1_1[7:0]) : (|q_hi_b1_0[7:0]));
    q_in_range  = q_lo_borrow ? (!q_hi1_neg && (q_hi1_nz || q_lo_nz))
                              : (!q_hi0_neg && (q_hi0_nz || q_lo_nz));
    q_rem_ge_cols = q_in_range &&
                    ((q_lo_borrow ? q_hi1_nz : q_hi0_nz) || q_lo_hi_nz || (q_lo0[RW-1:0] >= in_cols_eff));
    q_rem_gt_cols = q_in_range &&
                    ((q_lo_borrow ? q_hi1_nz : q_hi0_nz) || q_lo_hi_nz || (q_lo0[RW-1:0] >  in_cols_eff));
    in_active_cols = q_rem_ge_cols ? in_cols_eff : (q_in_range ? q_lo0[RW-1:0] : '0);

    p_lo0       = {1'b0, pos_count_q[7:0]}   - {1'b0, tile_p0[7:0]};
    p_lo1_0     = {1'b0, pos_count_q[15:8]}  - {1'b0, tile_p0[15:8]};
    p_lo1_1     = {1'b0, pos_count_q[15:8]}  + {1'b1, ~tile_p0[15:8]};
    p_lo_borrow = p_lo0[8] ? p_lo1_1[8] : p_lo1_0[8];
    p_lo_hi8    = p_lo0[8] ? p_lo1_1[7:0] : p_lo1_0[7:0];
    p_hi0_0     = {1'b0, pos_count_q[23:16]} - {1'b0, tile_p0[23:16]};
    p_hi1_0     = {1'b0, pos_count_q[23:16]} + {1'b1, ~tile_p0[23:16]};
    p_hi_b1_0   = {1'b0, pos_count_q[31:24]} - {1'b0, tile_p0[31:24]};
    p_hi_b1_1   = {1'b0, pos_count_q[31:24]} + {1'b1, ~tile_p0[31:24]};
    p_hi0_neg   = p_hi0_0[8] ? p_hi_b1_1[8] : p_hi_b1_0[8];
    p_hi1_neg   = p_hi1_0[8] ? p_hi_b1_1[8] : p_hi_b1_0[8];
    p_hi0_nz    = (|p_hi0_0[7:0]) || (p_hi0_0[8] ? (|p_hi_b1_1[7:0]) : (|p_hi_b1_0[7:0]));
    p_hi1_nz    = (|p_hi1_0[7:0]) || (p_hi1_0[8] ? (|p_hi_b1_1[7:0]) : (|p_hi_b1_0[7:0]));
    p_lo_hi_nz  = (|p_lo_hi8) || (|p_lo0[7:RW]);
    p_lo_ge     = (p_lo0[RW-1:0] >= tile_rows);
    p_lo_gt     = (p_lo0[RW-1:0] >  tile_rows);
    p_ge_rows   = p_lo_borrow ? (!p_hi1_neg && (p_hi1_nz || p_lo_hi_nz || p_lo_ge))
                              : (!p_hi0_neg && (p_hi0_nz || p_lo_hi_nz || p_lo_ge));
    p_gt_rows   = p_lo_borrow ? (!p_hi1_neg && (p_hi1_nz || p_lo_hi_nz || p_lo_gt))
                              : (!p_hi0_neg && (p_hi0_nz || p_lo_hi_nz || p_lo_gt));

    begin
      logic        in_p_is_zero;
      logic        in_q_is_tap0;
      logic        in_q_is_tap1;
      logic [16:0] in_q_sub_gc;
      logic [15:0] in_tap0_ch_rem;
      logic [15:0] in_tap1_ch;
      logic [15:0] in_tap1_ch_rem;
      logic [15:0] in_tap01_ch_rem;
      logic [31:0] in_tap0_off;
      logic [31:0] in_tap1_ch_bytes;
      logic [31:0] in_tap1_off;

      in_p_is_zero     = (tile_p0 == 32'd0);
      in_q_is_tap0     = (tile_q0[31:16] == 16'd0) && (tile_q0[15:0] < c_q.group_c);
      begin
        logic [8:0] gc_b0;
        logic [8:0] gc_b1_0, gc_b1_1;
        gc_b0       = {1'b0, tile_q0[7:0]}   - {1'b0, c_q.group_c[7:0]};
        gc_b1_0     = {1'b0, tile_q0[15:8]}  - {1'b0, c_q.group_c[15:8]};
        gc_b1_1     = {1'b0, tile_q0[15:8]}  + {1'b1, ~c_q.group_c[15:8]};
        in_q_sub_gc = {tile_q0[16] ^ (gc_b0[8] ? gc_b1_1[8] : gc_b1_0[8]),
                       (gc_b0[8] ? gc_b1_1[7:0] : gc_b1_0[7:0]),
                       gc_b0[7:0]};
      end
      in_q_is_tap1     = (tile_q0[31:17] == 15'd0) && !in_q_is_tap0 &&
                         (tile_q0[16:0] < group_c_2x_q);
      in_tap0_ch_rem   = c_q.group_c - tile_q0[15:0];
      in_tap1_ch       = in_q_sub_gc[15:0];
      in_tap1_ch_rem   = c_q.group_c - in_tap1_ch;
      in_tap01_ch_rem  = in_q_is_tap0 ? in_tap0_ch_rem : in_tap1_ch_rem;
      in_tap0_off      = c_q.input_s16 ? {15'd0, tile_q0[15:0], 1'b0} : {16'd0, tile_q0[15:0]};
      in_tap1_ch_bytes = c_q.input_s16 ? {15'd0, in_tap1_ch, 1'b0}    : {16'd0, in_tap1_ch};
      begin
        logic [8:0]  t1_b0;
        logic [9:0]  t1_b1_0, t1_b1_1;
        logic [10:0] t1_b1_1c;
        logic [14:0] t1_hi_p1;
        logic        t1_c17;
        t1_b0    = {1'b0, tap1_pix_off_q[7:0]}         + {1'b0, in_tap1_ch_bytes[7:0]};
        t1_b1_0  = {1'b0, tap1_pix_off_q[16:8]}        + {1'b0, in_tap1_ch_bytes[16:8]};
        t1_b1_1c = {1'b0, tap1_pix_off_q[16:8], 1'b1}  + {1'b0, in_tap1_ch_bytes[16:8], 1'b1};
        t1_b1_1  = t1_b1_1c[10:1];
        t1_c17   = t1_b0[8] ? t1_b1_1[9] : t1_b1_0[9];
        t1_hi_p1 = tap1_pix_off_q[31:17] + 15'd1;
        in_tap1_off = {(t1_c17 ? t1_hi_p1 : tap1_pix_off_q[31:17]),
                       (t1_b0[8] ? t1_b1_1[8:0] : t1_b1_0[8:0]),
                       t1_b0[7:0]};
      end

      in_desc_ok_k = (tile_rows != '0) && (tile_rows <= RW'(SIZE)) &&
                     (tile_cols <= RW'(SIZE)) && q_in_range && p_ge_rows;
      tq_in_desc = tile_desc_t'{
        p0:                 tile_p0,
        q0:                 tile_q0,
        rows:               tile_rows,
        cols:               tile_cols,
        slot:               tile_slot,
        narrow:             tile_narrow,
        cols_eff:           in_cols_eff,
        active_cols:        in_active_cols,
        p_end_32:           tile_p0 + {{(32-RW){1'b0}}, tile_rows},
        p_has_more:         p_gt_rows,
        q_has_more:         q_rem_gt_cols,
        desc_ok_geom:       in_desc_ok_k,
        p_is_zero:          in_p_is_zero,
        q_is_tap0:          in_q_is_tap0,
        q_is_tap1:          in_q_is_tap1,
        tap01_ch_rem:       in_tap01_ch_rem,
        tap01_ch_rem_hi_nz: (|in_tap01_ch_rem[15:4]),
        tap01_off:          in_q_is_tap0 ? in_tap0_off : in_tap1_off
      };
    end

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
  logic [3:0]         nxt_kx_rem_m1;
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

  assign s0_can_advance = (st_q == ST_STREAM) &&
                          (sp_fast_en_q ? (!meta_full && (s0_is_pad || i_sp_fast_rd_gnt))
                                        : (!s1_valid_q || s1_can_issue));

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
  logic [31:0] q_pix_off_wrap_eff;
  logic        s0_ch_wrap;
  // <=6 输入 LUT6 显式边界：彻底隔离 pack_c1_en_q -> mask_val_k -> step_val_k / pack_dkx_k
  (* keep = "true" *) wire [LANES-1:0] m_act_max_k;
  (* keep = "true" *) wire [LANES-1:0] m_cap_k;
  (* keep = "true" *) wire [LANES-1:0] m_ch_k;
  (* keep = "true" *) wire [LANES-1:0] m_c1_kx_k;
  (* keep = "true" *) wire [LANES-1:0] m_c1_x_k;
  (* keep = "true" *) wire [LANES-1:0] m_c3_kx_k;
  (* keep = "true" *) wire [LANES-1:0] m_c3_x_k;
  (* keep = "true" *) wire [LANES-1:0] m_pack_k;
  (* keep = "true" *) wire [LANES-1:0] mask_val_k;

  assign m_act_max_k[0] = 1'b1;
  assign m_cap_k[0]     = 1'b1;
  assign m_ch_k[0]      = 1'b1;
  assign m_c1_kx_k[0]   = 1'b1;
  assign m_c1_x_k[0]    = 1'b1;
  assign m_c3_kx_k[0]   = 1'b1;
  assign m_c3_x_k[0]    = 1'b1;
  assign m_pack_k[0]    = 1'b1;
  assign mask_val_k[0]  = 1'b1;

  for (genvar l = 1; l < LANES; l++) begin : g_mask_val_lut6
    assign m_act_max_k[l] = (RW'(l) < cur_cols_rem_act_q) && (t_narrow_q ? (l < NARROW_LANES) : 1'b1);
    assign m_cap_k[l]     = c_q.input_s16
                            ? (((2 * l + 1) < BUS_BYTES) && (s0_byte_off < OFF_W'(BUS_BYTES - 2 * l - 1)))
                            : ((l < BUS_BYTES) && (s0_byte_off < OFF_W'(BUS_BYTES - l)));
    assign m_ch_k[l]      = cur_ch_rem_hi_nz_q || (4'(l) < cur_ch_rem_q[3:0]);
    assign m_c1_kx_k[l]   = cur_kx_rem_m1_q[3] || (3'(l) <= cur_kx_rem_m1_q[2:0]);
    assign m_c1_x_k[l]    = cur_x_rem_hi_nz_q  || (3'(l) <= cur_x_rem_m1_q[2:0]);
    if (l == 1) begin : g_c3_1
      assign m_c3_kx_k[l] = (cur_ch_rem_q[1:0] >= 2'd2) || !cur_kx_last_q;
      assign m_c3_x_k[l]  = (cur_ch_rem_q[1:0] >= 2'd2) || cur_x_rem_hi_nz_q || (|cur_x_rem_m1_q[2:0]);
    end else if (l == 2) begin : g_c3_2
      assign m_c3_kx_k[l] = (cur_ch_rem_q[1:0] == 2'd3) || !cur_kx_last_q;
      assign m_c3_x_k[l]  = (cur_ch_rem_q[1:0] == 2'd3) || cur_x_rem_hi_nz_q || (|cur_x_rem_m1_q[2:0]);
    end else if (l == 3) begin : g_c3_3
      assign m_c3_kx_k[l] = !cur_kx_last_q;
      assign m_c3_x_k[l]  = cur_x_rem_hi_nz_q || (|cur_x_rem_m1_q[2:0]);
    end else if (l == 4) begin : g_c3_4
      assign m_c3_kx_k[l] = (!cur_kx_last_q && (cur_ch_rem_q[1:0] >= 2'd2)) || cur_kx_rem_m1_q[3] || (|cur_kx_rem_m1_q[2:1]);
      assign m_c3_x_k[l]  = ((cur_x_rem_hi_nz_q || (|cur_x_rem_m1_q[2:0])) && (cur_ch_rem_q[1:0] >= 2'd2)) ||
                            cur_x_rem_hi_nz_q || (|cur_x_rem_m1_q[2:1]);
    end else if (l == 5) begin : g_c3_5
      assign m_c3_kx_k[l] = (!cur_kx_last_q && (cur_ch_rem_q[1:0] == 2'd3)) || cur_kx_rem_m1_q[3] || (|cur_kx_rem_m1_q[2:1]);
      assign m_c3_x_k[l]  = ((cur_x_rem_hi_nz_q || (|cur_x_rem_m1_q[2:0])) && (cur_ch_rem_q[1:0] == 2'd3)) ||
                            cur_x_rem_hi_nz_q || (|cur_x_rem_m1_q[2:1]);
    end else if (l == 6) begin : g_c3_6
      assign m_c3_kx_k[l] = cur_kx_rem_m1_q[3] || (|cur_kx_rem_m1_q[2:1]);
      assign m_c3_x_k[l]  = cur_x_rem_hi_nz_q  || (|cur_x_rem_m1_q[2:1]);
    end else begin : g_c3_7
      assign m_c3_kx_k[l] = ((cur_kx_rem_m1_q[3] || (|cur_kx_rem_m1_q[2:1])) && (cur_ch_rem_q[1:0] >= 2'd2)) ||
                            cur_kx_rem_m1_q[3] || (cur_kx_rem_m1_q[2:0] >= 3'd3);
      assign m_c3_x_k[l]  = ((cur_x_rem_hi_nz_q || (|cur_x_rem_m1_q[2:1])) && (cur_ch_rem_q[1:0] >= 2'd2)) ||
                            cur_x_rem_hi_nz_q || (cur_x_rem_m1_q[2:0] >= 3'd3);
    end
    assign m_pack_k[l]   = pack_c1_en_q ? (m_c1_kx_k[l] & m_c1_x_k[l]) : (m_c3_kx_k[l] & m_c3_x_k[l]);
    assign mask_val_k[l] = m_act_max_k[l] & m_cap_k[l] & ((pack_c1_en_q | pack_c3_en_q) ? m_pack_k[l] : m_ch_k[l]);
  end

  wire [7:0] m8_v_w = 8'(mask_val_k);
  (* keep = "true" *) wire sv0_lo_k     = (~m8_v_w[1]) | (m8_v_w[2] & ~m8_v_w[3]);
  (* keep = "true" *) wire sv0_hi_k     = (m8_v_w[4] & ~m8_v_w[5]) | (m8_v_w[6] & ~m8_v_w[7]);
  (* keep = "true" *) wire [3:0] step_val_k = {
    m8_v_w[7],
    m8_v_w[3] & ~m8_v_w[7],
    (m8_v_w[1] & ~m8_v_w[3]) | (m8_v_w[5] & ~m8_v_w[7]),
    sv0_lo_k | sv0_hi_k
  };
  (* keep = "true" *) wire dkx_ge1_k = (cur_ch_rem_q[1:0] == 2'd3) ? m8_v_w[2] :
                                       ((cur_ch_rem_q[1:0] == 2'd2) ? m8_v_w[1] : 1'b1);
  (* keep = "true" *) wire dkx_ge2_k = (cur_ch_rem_q[1:0] == 2'd3) ? m8_v_w[5] :
                                       ((cur_ch_rem_q[1:0] == 2'd2) ? m8_v_w[4] : m8_v_w[3]);
  (* keep = "true" *) wire dkx_ge3_k = (cur_ch_rem_q[1:0] == 2'd3) ? 1'b0 :
                                       ((cur_ch_rem_q[1:0] == 2'd2) ? m8_v_w[7] : m8_v_w[6]);
  (* keep = "true" *) wire [3:0] pack_dkx_k = {
    pack_c1_en_q & m8_v_w[7],
    pack_c1_en_q & m8_v_w[3] & ~m8_v_w[7],
    pack_c1_en_q ? step_val_k[1] : dkx_ge2_k,
    pack_c1_en_q ? (sv0_lo_k | sv0_hi_k) : (dkx_ge3_k | (dkx_ge1_k & ~dkx_ge2_k))
  };
  wire [1:0] pack_c3_dkx_pre = {dkx_ge2_k, dkx_ge3_k | (dkx_ge1_k & ~dkx_ge2_k)};

  // 温度计码直接查表求高位进位/借位（彻底消除 step_val/pack_dkx + CARRY4 串入高位 MUX！）
  wire [7:0] pack_dkx_therm_w = pack_c1_en_q ? m8_v_w : {5'b00000, dkx_ge3_k, dkx_ge2_k, dkx_ge1_k};
  wire [3:0] dx_lo3_w   = {1'b0, cur_dx_q[2:0]}       + {1'b0, pack_dkx_k[2:0]};
  wire [3:0] inx_lo3_w  = {1'b0, cur_in_x_q[2:0]}     + {1'b0, pack_dkx_k[2:0]};
  wire [3:0] xrem_lo3_w = {1'b0, cur_x_rem_m1_q[2:0]} - {1'b0, pack_dkx_k[2:0]};
  (* keep = "true" *) wire dx_c4_eff_k   = cur_dx_q[3]        && pack_dkx_therm_w[3'd7 - cur_dx_q[2:0]];
  (* keep = "true" *) wire dx_b3_eff_k   = cur_dx_q[3]        ^  pack_dkx_therm_w[3'd7 - cur_dx_q[2:0]];
  (* keep = "true" *) wire inx_c4_eff_k  = cur_in_x_q[3]      && pack_dkx_therm_w[3'd7 - cur_in_x_q[2:0]];
  (* keep = "true" *) wire inx_b3_eff_k  = cur_in_x_q[3]      ^  pack_dkx_therm_w[3'd7 - cur_in_x_q[2:0]];
  (* keep = "true" *) wire xrem_b4_eff_k = !cur_x_rem_m1_q[3] && pack_dkx_therm_w[cur_x_rem_m1_q[2:0]];
  (* keep = "true" *) wire xrem_b3_eff_k = cur_x_rem_m1_q[3]  ^  pack_dkx_therm_w[cur_x_rem_m1_q[2:0]];

  wire [3:0] q_base4_w = c_q.input_s16 ? cur_q_off_q[4:1] : cur_q_off_q[3:0];
  wire [3:0] qv3_w     = {1'b0, q_base4_w[2:0]} + {1'b0, step_val_k[2:0]};
  wire       q_c3_val_w = m8_v_w[3'd7 - q_base4_w[2:0]];
  (* keep = "true" *) wire q4_val_b3_k = q_base4_w[3] ^ q_c3_val_w;
  (* keep = "true" *) wire q4_val_c4_k = q_base4_w[3] & q_c3_val_w;
  (* keep = "true" *) wire [4:0] q_lo_sum_val_k = c_q.input_s16
                                                  ? {q4_val_b3_k, (step_val_k[3] ? q_base4_w[2:0] : qv3_w[2:0]), cur_q_off_q[0]}
                                                  : {cur_q_off_q[4] ^ q4_val_c4_k, q4_val_b3_k, (step_val_k[3] ? q_base4_w[2:0] : qv3_w[2:0])};
  (* keep = "true" *) wire q_lo_carry_val_k = c_q.input_s16 ? q4_val_c4_k : (cur_q_off_q[4] & q4_val_c4_k);

  logic [4:0] q_lo_sum_oob_r;
  logic       q_lo_carry_oob_r;
  (* keep = "true" *) wire [4:0]  q_lo_sum_k   = s0_oob_coord ? q_lo_sum_oob_r   : q_lo_sum_val_k;
  (* keep = "true" *) wire        q_lo_carry_k = s0_oob_coord ? q_lo_carry_oob_r : q_lo_carry_val_k;
  (* keep = "true" *) wire [31:0] nxt_q_pix_off_k;
  logic       nxt_x_rem_hi_nz_c;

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
    logic             pack_en;
    logic             pack_val_active;
    logic             kx_rem_ge7, x_rem_ge7;
    logic             kx_ge1, kx_ge2, kx_ge3;
    logic             x_ge1, x_ge2, x_ge3;
    logic [LANES-1:0] mask_kx_only, mask_x_only, mask_ch_pack, mask_ch_val;
    logic [1:0]       pack_c3_dkx;
    logic [1:0]       pack_c3_nxt_ch_rem;
    logic [3:0]       pack_dkx;
    logic [3:0]       pack_kx_next4;
    logic             pack_ky_elig;
    logic             pack_ky_wrap;
    logic [2:0]       kx_rem_bytes3;
    logic [31:0]      pack_ky_off;
    logic [31:0]      pix_p3, pix_p6, pix_p9;
    logic [31:0]      pack_c3_pix_off;
    logic [13:0]      dx_hi_p1, inx_hi_p1;
    logic [14:0]      xrem_hi_m1;
    logic [3:0]       dx_lo4, inx_lo4, xrem_lo4;
    logic             dx_c4, inx_c4, xrem_b4;
    logic [3:0]       dx_lo4_eff, inx_lo4_eff, xrem_lo4_eff;
    logic             dx_c4_eff, inx_c4_eff, xrem_b4_eff;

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

    // 窄通道 C=1 / C=3 同 ky 行相邻 kx 连续打包掩码：直接由寄存 cur_kx_rem_m1_q / cur_x_rem_hi_nz_q 单级 LUT6 生成
    pack_en         = pack_c1_en_q || pack_c3_en_q;
    pack_val_active = pack_en && !s0_past_active && !s0_oob_coord;
    kx_rem_ge7      = cur_kx_rem_m1_q[3];
    x_rem_ge7       = cur_x_rem_hi_nz_q;
    kx_ge1          = !cur_kx_last_q;
    kx_ge2          = kx_rem_ge7 || (|cur_kx_rem_m1_q[2:1]);
    kx_ge3          = kx_rem_ge7 || (cur_kx_rem_m1_q[2:0] >= 3'd3);
    x_ge1           = x_rem_ge7  || (|cur_x_rem_m1_q[2:0]);
    x_ge2           = x_rem_ge7  || (|cur_x_rem_m1_q[2:1]);
    x_ge3           = x_rem_ge7  || (cur_x_rem_m1_q[2:0] >= 3'd3);

    mask_kx_only = pack_c1_en_q ? m_c1_kx_k : m_c3_kx_k;
    mask_x_only  = pack_c1_en_q ? m_c1_x_k  : m_c3_x_k;
    mask_ch_pack = m_pack_k;
    mask_ch_val  = pack_en ? m_pack_k : m_ch_k;
    pack_ky_elig = pack_c1_en_q ? !kx_rem_ge7 :
                                  (!kx_ge3 && !(kx_ge2 && (cur_ch_rem_q[1:0] == 2'd3)));

    mask_tail      = mask_tile & mask_max;
    mask_oob       = mask_act  & mask_ch & mask_max;
    mask_val       = mask_val_k;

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

    m8_val   = 8'(mask_val_k);
    step_val = step_val_k;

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
      begin
        logic [3:0] qo3;
        logic       q_c3_oob;
        qo3      = {1'b0, q_base4[2:0]} + {1'b0, step_oob[2:0]};
        q_c3_oob = m8_oob[3'd7 - q_base4[2:0]];
        q4_oob   = {q_base4[3] & q_c3_oob, q_base4[3] ^ q_c3_oob, (step_oob[3] ? q_base4[2:0] : qo3[2:0])};
        q4_val   = 5'd0;
      end
      if (c_q.input_s16) begin
        q_lo_sum_oob   = {q4_oob[3:0], cur_q_off_q[0]};
        q_lo_carry_oob = q4_oob[4];
      end else begin
        q_lo_sum_oob   = {cur_q_off_q[4] ^ q4_oob[4], q4_oob[3:0]};
        q_lo_carry_oob = cur_q_off_q[4] & q4_oob[4];
      end
      q_lo_sum_val     = q_lo_sum_val_k;
      q_lo_carry_val   = q_lo_carry_val_k;
      q_lo_sum_oob_r   = q_lo_sum_oob;
      q_lo_carry_oob_r = q_lo_carry_oob;
      step_bytes_oob = 5'd0;
      step_bytes_val = 5'd0;
    end

    ch_lo_borrow_oob = !cur_ch_rem_q[3] && m8_oob[cur_ch_rem_q[2:0]];
    ch_lo_borrow_val = !cur_ch_rem_q[3] && m8_v_w[cur_ch_rem_q[2:0]];
    ch_lo_diff_oob   = cur_ch_rem_q[3:0] - step_oob;
    ch_lo_diff_val   = cur_ch_rem_q[3:0] - step_val;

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

    // 窄通道打包步进译码：复用带 keep 隔离的 pack_c3_dkx_pre / pack_dkx_k
    begin
      logic [1:0] rem_m3;
      pack_c3_dkx = pack_c3_dkx_pre;
      unique case ({cur_ch_rem_q[1:0], step_val})
        6'b11_0001, 6'b11_0100, 6'b11_0111,
        6'b10_0011, 6'b10_0110,
        6'b01_0010, 6'b01_0101, 6'b01_1000: rem_m3 = 2'd2;
        6'b11_0010, 6'b11_0101, 6'b11_1000,
        6'b10_0001, 6'b10_0100, 6'b10_0111,
        6'b01_0011, 6'b01_0110:             rem_m3 = 2'd1;
        default:                            rem_m3 = 2'd3;
      endcase
      pack_c3_nxt_ch_rem = rem_m3;
    end
    pack_dkx      = pack_dkx_k;
    pack_kx_next4 = cur_kx_q[3:0] + pack_dkx;
    pack_ky_wrap  = pack_ky_elig && ((mask_kx_only & ~mask_val) == '0);

    // s0_oob_coord 仅在末端做单级 2:1 选择
    s0_beat_mask = s0_past_active ? mask_tail     : (s0_oob_coord ? mask_oob         : mask_val);
    s0_step_cols = s0_past_active ? step_tail     : (s0_oob_coord ? step_oob         : step_val);
    s0_row_done  = s0_past_active ? row_done_tail : (s0_oob_coord ? row_done_oob     : row_done_val);
    s0_ch_wrap   = pack_val_active ? pack_ky_wrap : (s0_oob_coord ? ch_wrap_oob      : ch_wrap_val);

    q_lo_sum     = q_lo_sum_k;
    q_lo_carry   = q_lo_carry_k;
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
      logic [31:0] q_pix_base;
      logic [31:0] q_wrap_inc;
      logic [16:0] qw_lo;
      logic [15:0] qw_hi0, qw_hi1;
      q_pix_base     = pack_c1_en_q ? cur_q_off_q : cur_q_pix_off_q;
      q_wrap_inc     = s0_kx_last ? kx_wrap_bytes_q : dil_x_bytes_q;
      qw_lo          = {1'b0, q_pix_base[15:0]} + {1'b0, q_wrap_inc[15:0]};
      qw_hi0         = q_pix_base[31:16]        + q_wrap_inc[31:16];
      begin
        logic [16:0] qw_hi1_c;
        qw_hi1_c = {q_pix_base[31:16], 1'b1} + {q_wrap_inc[31:16], 1'b1};
        qw_hi1   = qw_hi1_c[16:1];
      end
      q_pix_off_wrap = {(qw_lo[16] ? qw_hi1 : qw_hi0), qw_lo[15:0]};
    end
    // 窄通道打包换行地址：q_pix_base + kx_wrap_bytes_q + kx_rem_bytes3（3:2 CSA，与 step_val 全并行）
    kx_rem_bytes3 = pack_c3_en_q ? ({cur_kx_rem_m1_q[1:0], 1'b0} + {1'b0, cur_kx_rem_m1_q[1:0]}) : cur_kx_rem_m1_q[2:0];
    begin
      logic [31:0] pk_base;
      logic [31:0] pk_s, pk_k;
      logic [16:0] pk_lo;
      logic [15:0] pk_hi0, pk_hi1;
      logic [16:0] pk_hi1_c;
      pk_base     = pack_c1_en_q ? cur_q_off_q : cur_q_pix_off_q;
      pk_s        = pk_base ^ kx_wrap_bytes_q ^ {29'd0, kx_rem_bytes3};
      pk_k        = {((pk_base[30:0] & kx_wrap_bytes_q[30:0]) |
                      (kx_wrap_bytes_q[30:0] & {28'd0, kx_rem_bytes3}) |
                      (pk_base[30:0] & {28'd0, kx_rem_bytes3})), 1'b0};
      pk_lo       = {1'b0, pk_s[15:0]} + {1'b0, pk_k[15:0]};
      pk_hi0      = pk_s[31:16] + pk_k[31:16];
      pk_hi1_c    = {pk_s[31:16], 1'b1} + {pk_k[31:16], 1'b1};
      pk_hi1      = pk_hi1_c[16:1];
      pack_ky_off = {(pk_lo[16] ? pk_hi1 : pk_hi0), pk_lo[15:0]};
    end
    q_pix_off_wrap_eff = pack_val_active ? pack_ky_off : q_pix_off_wrap;

    // C=3 打包同 ky 行像素基址：与 mask_val 全并行预计算 +3/+6/+9，末端仅 1 级 4:1 LUT6 选择
    begin
      logic [27:0] ph_p1;
      logic [4:0]  pl3, pl6, pl9;
      ph_p1  = cur_q_pix_off_q[31:4] + 28'd1;
      pl3    = {1'b0, cur_q_pix_off_q[3:0]} + 5'd3;
      pl6    = {1'b0, cur_q_pix_off_q[3:0]} + 5'd6;
      pl9    = {1'b0, cur_q_pix_off_q[3:0]} + 5'd9;
      pix_p3 = {(pl3[4] ? ph_p1 : cur_q_pix_off_q[31:4]), pl3[3:0]};
      pix_p6 = {(pl6[4] ? ph_p1 : cur_q_pix_off_q[31:4]), pl6[3:0]};
      pix_p9 = {(pl9[4] ? ph_p1 : cur_q_pix_off_q[31:4]), pl9[3:0]};
      unique case (pack_c3_dkx)
        2'd0:    pack_c3_pix_off = cur_q_pix_off_q;
        2'd1:    pack_c3_pix_off = pix_p3;
        2'd2:    pack_c3_pix_off = pix_p6;
        default: pack_c3_pix_off = pix_p9;
      endcase
    end
    // (dx, in_x, x_rem_m1) 3-bit 单级 CARRY4 + bit3 LUT（复用带 keep 隔离的 *_eff_k）
    dx_hi_p1      = cur_dx_q[17:4] + 14'd1;
    dx_lo4        = {dx_b3_eff_k, pack_dkx[3] ? cur_dx_q[2:0] : dx_lo3_w[2:0]};
    dx_c4         = dx_c4_eff_k;
    dx_lo4_eff    = dx_lo4;
    dx_c4_eff     = dx_c4_eff_k;

    inx_hi_p1     = cur_in_x_q[17:4] + 14'd1;
    inx_lo4       = {inx_b3_eff_k, pack_dkx[3] ? cur_in_x_q[2:0] : inx_lo3_w[2:0]};
    inx_c4        = inx_c4_eff_k;
    inx_lo4_eff   = inx_lo4;
    inx_c4_eff    = inx_c4_eff_k;

    xrem_hi_m1    = cur_x_rem_m1_q[18:4] - 15'd1;
    xrem_lo4      = {xrem_b3_eff_k, pack_dkx[3] ? cur_x_rem_m1_q[2:0] : xrem_lo3_w[2:0]};
    xrem_b4       = xrem_b4_eff_k;
    xrem_lo4_eff  = xrem_lo4;
    xrem_b4_eff   = xrem_b4_eff_k;

    // 7) 借位选择拆分 16-bit 剩余通道数递减（高位减 1 与 s0_step_cols 并行）
    ch_rem_hi_m1    = cur_ch_rem_q[15:4] - 12'd1;
    ch_rem_hi_m1_nz = (|ch_rem_hi_m1);

    nxt_ch_rem       = cur_ch_rem_q;
    nxt_ch_rem_hi_nz = cur_ch_rem_hi_nz_q;
    nxt_kx           = cur_kx_q;
    nxt_kx_last      = cur_kx_last_q;
    nxt_kx_rem_m1    = cur_kx_rem_m1_q;
    nxt_ky           = cur_ky_q;
    nxt_dx           = cur_dx_q;
    nxt_dy           = cur_dy_q;
    nxt_q_off        = cur_q_off_q;
    nxt_q_pix_off    = cur_q_pix_off_q;

    if (!s0_past_active) begin
      if (pack_val_active) begin
        nxt_ch_rem_hi_nz = 1'b0;
        if (!pack_ky_wrap) begin
          nxt_ch_rem    = pack_c1_en_q ? 16'd1 : {14'd0, pack_c3_nxt_ch_rem};
          nxt_kx        = {12'd0, pack_kx_next4};
          nxt_kx_last   = (cur_kx_rem_m1_q == pack_dkx);
          nxt_kx_rem_m1 = cur_kx_rem_m1_q - pack_dkx;
          nxt_dx        = $signed({(dx_c4_eff ? dx_hi_p1 : cur_dx_q[17:4]), dx_lo4_eff});
          nxt_q_off     = q_off_plus_step;
          nxt_q_pix_off = pack_c3_pix_off;
        end else begin
          nxt_ch_rem    = c_q.group_c;
          nxt_kx        = 16'd0;
          nxt_kx_last   = 1'b0;
          nxt_kx_rem_m1 = kernel_w_m1_q[3:0];
          nxt_dx        = 18'sd0;
          nxt_ky        = cur_ky_q + 16'd1;
          nxt_dy        = cur_dy_q + $signed({2'b00, c_q.dilation_h});
          nxt_q_off     = pack_ky_off;
          nxt_q_pix_off = pack_ky_off;
        end
      end else if (!s0_ch_wrap) begin
        nxt_ch_rem       = {(ch_lo_borrow ? ch_rem_hi_m1 : cur_ch_rem_q[15:4]), ch_lo_diff};
        nxt_ch_rem_hi_nz = ch_lo_borrow ? ch_rem_hi_m1_nz : cur_ch_rem_hi_nz_q;
        nxt_q_off        = q_off_plus_step;
      end else begin
        nxt_ch_rem       = c_q.group_c;
        nxt_ch_rem_hi_nz = group_c_hi_nz_q;
        nxt_q_off        = q_pix_off_wrap;
        nxt_q_pix_off    = q_pix_off_wrap;
        if (!s0_kx_last) begin
          nxt_kx        = cur_kx_q + 16'd1;
          nxt_kx_last   = ((cur_kx_q + 16'd1) == kernel_w_m1_q);
          nxt_kx_rem_m1 = cur_kx_rem_m1_q - 4'd1;
          nxt_dx        = cur_dx_q + $signed({2'b00, c_q.dilation_w});
        end else begin
          nxt_kx        = 16'd0;
          nxt_kx_last   = (kernel_w_m1_q == 16'd0);
          nxt_kx_rem_m1 = kernel_w_m1_q[3:0];
          nxt_dx        = 18'sd0;
          nxt_ky        = cur_ky_q + 16'd1;
          nxt_dy        = cur_dy_q + $signed({2'b00, c_q.dilation_h});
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
    end else begin
      nxt_ox      = 16'd0;
      nxt_ox_last = (output_w_m1_q == 16'd0);
      nxt_oy     = cur_oy_q + 16'd1;
      nxt_ix     = -$signed({2'b00, c_q.pad_left});
      nxt_ix_rem = in_w_plus_pad_left_q;
      nxt_iy     = cur_iy_q + $signed({2'b00, c_q.stride_h});
      nxt_iy_rem = cur_iy_rem_q - $signed({3'b000, c_q.stride_h});
    end
    begin
      logic [31:0] p_inc;
      logic [16:0] pa_lo;
      logic [15:0] pa_hi0, pa_hi1;
      logic [16:0] pa_hi1_c;
      p_inc      = s0_ox_last ? ox_wrap_bytes_q : stride_x_bytes_q;
      pa_lo      = {1'b0, cur_p_addr_q[15:0]} + {1'b0, p_inc[15:0]};
      pa_hi0     = cur_p_addr_q[31:16] + p_inc[31:16];
      pa_hi1_c   = {cur_p_addr_q[31:16], 1'b1} + {p_inc[31:16], 1'b1};
      pa_hi1     = pa_hi1_c[16:1];
      nxt_p_addr = {(pa_lo[16] ? pa_hi1 : pa_hi0), pa_lo[15:0]};
    end

    // 9) 同行内下拍及换行后 (in_y, in_x, y_rem_m1, x_rem_m1) 预计算（并行 hi_nz 避免串接 15-bit OR）
    nxt_in_y          = cur_in_y_q;
    nxt_in_x          = cur_in_x_q;
    nxt_y_rem_m1      = cur_y_rem_m1_q;
    nxt_x_rem_m1      = cur_x_rem_m1_q;
    nxt_x_rem_hi_nz_c = cur_x_rem_hi_nz_q;
    if (!s0_past_active) begin
      if (pack_val_active) begin
        if (!pack_ky_wrap) begin
          nxt_in_x          = $signed({(inx_c4_eff  ? inx_hi_p1  : cur_in_x_q[17:4]),     inx_lo4_eff});
          nxt_x_rem_m1      = $signed({(xrem_b4_eff ? xrem_hi_m1 : cur_x_rem_m1_q[18:4]), xrem_lo4_eff});
          nxt_x_rem_hi_nz_c = xrem_b3_eff_k || (xrem_b4_eff_k ? (|xrem_hi_m1[13:0]) : (|cur_x_rem_m1_q[17:4]));
        end else begin
          logic signed [18:0] xr_wrap_ky;
          xr_wrap_ky        = cur_ix_rem_q - 19'sd1;
          nxt_in_x          = cur_ix_q;
          nxt_x_rem_m1      = xr_wrap_ky;
          nxt_x_rem_hi_nz_c = (|xr_wrap_ky[17:3]);
          nxt_in_y          = cur_in_y_q + $signed({2'b00, c_q.dilation_h});
          nxt_y_rem_m1      = cur_y_rem_m1_q - $signed({3'b000, c_q.dilation_h});
        end
      end else if (s0_ch_wrap) begin
        if (!s0_kx_last) begin
          logic signed [18:0] xr_step_dw;
          xr_step_dw        = cur_x_rem_m1_q - $signed({3'b000, c_q.dilation_w});
          nxt_in_x          = cur_in_x_q + $signed({2'b00, c_q.dilation_w});
          nxt_x_rem_m1      = xr_step_dw;
          nxt_x_rem_hi_nz_c = (|xr_step_dw[17:3]);
        end else begin
          logic signed [18:0] xr_wrap_kx;
          xr_wrap_kx        = cur_ix_rem_q - 19'sd1;
          nxt_in_x          = cur_ix_q;
          nxt_x_rem_m1      = xr_wrap_kx;
          nxt_x_rem_hi_nz_c = (|xr_wrap_kx[17:3]);
          nxt_in_y          = cur_in_y_q + $signed({2'b00, c_q.dilation_h});
          nxt_y_rem_m1      = cur_y_rem_m1_q - $signed({3'b000, c_q.dilation_h});
        end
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
  // 10. 1-Tile 与 DWConv 跨 Tap 连续性快速匹配信号 + 并行 +1/+2 Tap 预计算
  // --------------------------------------------------------------------------
  // 显式 3 级 LUT6 平衡相等比较（纯寄存 tq_head_q，每 3-bit 组仅 6 输入单级 LUT6，零 MUXF7/MUXF8）
  wire [7:0]  eq_en_vec = {saved_qrow_v_q, saved_qf_v_q, saved_qt2_v_q, saved_qt1_v_q,
                           saved_qn_v_q, saved_q0_v_q, saved_pn_v_q, saved_p0_v_q};
  wire [31:0] eq_a_vec [0:7];
  wire [31:0] eq_b_vec [0:7];
  assign eq_a_vec[0] = tq_head_q.p0; assign eq_b_vec[0] = saved_p0_idx_q;
  assign eq_a_vec[1] = tq_head_q.p0; assign eq_b_vec[1] = saved_pn_idx_q;
  assign eq_a_vec[2] = tq_head_q.q0; assign eq_b_vec[2] = saved_q0_idx_q;
  assign eq_a_vec[3] = tq_head_q.q0; assign eq_b_vec[3] = saved_qn_idx_q;
  assign eq_a_vec[4] = tq_head_q.q0; assign eq_b_vec[4] = saved_qt1_idx_q;
  assign eq_a_vec[5] = tq_head_q.q0; assign eq_b_vec[5] = saved_qt2_idx_q;
  assign eq_a_vec[6] = tq_head_q.q0; assign eq_b_vec[6] = saved_qf_idx_q;
  assign eq_a_vec[7] = tq_head_q.q0; assign eq_b_vec[7] = saved_qrow_idx_q;

  (* keep = "true" *) wire [7:0] eq_r0_k;
  (* keep = "true" *) wire [7:0] eq_r1_k;
  wire [7:0] eq_hit_vec;
  for (genvar k = 0; k < 8; k++) begin : g_hit_eq32
    (* keep = "true" *) wire [10:0] g_c;
    for (genvar i = 0; i < 10; i++) begin : g_grp
      assign g_c[i] = (eq_a_vec[k][i*3 +: 3] == eq_b_vec[k][i*3 +: 3]);
    end
    assign g_c[10] = (eq_a_vec[k][31:30] == eq_b_vec[k][31:30]) && eq_en_vec[k];
    assign eq_r0_k[k]    = &g_c[5:0];
    assign eq_r1_k[k]    = &g_c[10:6];
    assign eq_hit_vec[k] = eq_r0_k[k] && eq_r1_k[k];
  end

  (* keep = "true" *) wire hit_p0     = eq_hit_vec[0];
  (* keep = "true" *) wire hit_pn     = eq_hit_vec[1];
  (* keep = "true" *) wire hit_p_zero = !tq_empty && tq_head_q.p_is_zero;
  (* keep = "true" *) wire hit_p_any  = hit_p0 || hit_pn || hit_p_zero;

  (* keep = "true" *) wire hit_q0     = eq_hit_vec[2];
  (* keep = "true" *) wire hit_qn     = eq_hit_vec[3];
  (* keep = "true" *) wire hit_qt1    = eq_hit_vec[4];
  (* keep = "true" *) wire hit_qt2    = eq_hit_vec[5];
  (* keep = "true" *) wire hit_qf     = eq_hit_vec[6];
  (* keep = "true" *) wire hit_qrow   = eq_hit_vec[7];
  (* keep = "true" *) wire hit_q_tap0 = !tq_empty && tq_head_q.q_is_tap0;
  (* keep = "true" *) wire hit_q_tap1 = !tq_empty && tq_head_q.q_is_tap1;
  (* keep = "true" *) wire hit_q_lo_k = hit_q0 || hit_qn || hit_qt1 || hit_qt2;
  (* keep = "true" *) wire hit_q_hi_k = hit_qf || hit_qrow || hit_q_tap0 || hit_q_tap1;
  (* keep = "true" *) wire hit_q_any  = hit_q_lo_k || hit_q_hi_k;


  // 并行 1 周期预计算 +1*group_c (qt1) 与 +2*group_c (qt2)（彻底消除 ST_QT2_CHECK 气泡）
  logic               qt1_ovf, qt2_ovf;
  logic [31:0]        qt1_idx, qt2_idx;
  logic [15:0]        qt1_ky, qt1_kx, qt1_kx_p1;
  logic               qt1_kx_last;
  logic signed [17:0] qt1_dy, qt1_dx;
  logic [31:0]        qt1_delta, qt1_off, qt1_pix_off;

  logic [15:0]        qt2_ky, qt2_kx, qt2_kx_p2;
  logic               qt2_kx_last;
  logic signed [17:0] qt2_dy, qt2_dx;
  logic [31:0]        qt2_delta, qt2_off, qt2_pix_off;

  always_comb begin
    // +1*group_c
    begin
      logic [16:0] q1i_lo, q1i_hi0, q1i_hi1;
      logic [17:0] q1i_hi1_c;
      q1i_lo    = {1'b0, saved_q0_idx_q[15:0]} + {1'b0, c_q.group_c};
      q1i_hi0   = {1'b0, saved_q0_idx_q[31:16]};
      q1i_hi1_c = {1'b0, saved_q0_idx_q[31:16], 1'b1} + 18'd1;
      q1i_hi1   = q1i_hi1_c[17:1];
      {qt1_ovf, qt1_idx} = {(q1i_lo[16] ? q1i_hi1 : q1i_hi0), q1i_lo[15:0]};
    end
    qt1_kx_p1          = saved_q0_kx_q + 16'd1;
    qt1_kx             = saved_q0_kx_last_q ? 16'd0 : qt1_kx_p1;
    qt1_kx_last        = saved_q0_kx_last_q ? kernel_w_eq1_q : (qt1_kx_p1 == kernel_w_m1_q);
    qt1_ky             = saved_q0_kx_last_q ? (saved_q0_ky_q + 16'd1) : saved_q0_ky_q;
    qt1_dx             = saved_q0_kx_last_q ? 18'sd0 : (saved_q0_dx_q + $signed({2'b00, c_q.dilation_w}));
    qt1_dy             = saved_q0_kx_last_q ? (saved_q0_dy_q + $signed({2'b00, c_q.dilation_h})) : saved_q0_dy_q;
    qt1_delta          = saved_q0_kx_last_q ? kx_wrap_bytes_q : dil_x_bytes_q;
    begin
      logic [16:0] q1o_lo, q1p_lo;
      logic [15:0] q1o_hi0, q1o_hi1, q1p_hi0, q1p_hi1;
      logic [16:0] q1o_hi1_c, q1p_hi1_c;
      q1o_lo    = {1'b0, saved_q0_off_q[15:0]}     + {1'b0, qt1_delta[15:0]};
      q1o_hi0   = saved_q0_off_q[31:16]            + qt1_delta[31:16];
      q1o_hi1_c = {saved_q0_off_q[31:16], 1'b1}    + {qt1_delta[31:16], 1'b1};
      q1o_hi1   = q1o_hi1_c[16:1];
      qt1_off   = {(q1o_lo[16] ? q1o_hi1 : q1o_hi0), q1o_lo[15:0]};
      q1p_lo    = {1'b0, saved_q0_pix_off_q[15:0]} + {1'b0, qt1_delta[15:0]};
      q1p_hi0   = saved_q0_pix_off_q[31:16]        + qt1_delta[31:16];
      q1p_hi1_c = {saved_q0_pix_off_q[31:16], 1'b1}+ {qt1_delta[31:16], 1'b1};
      q1p_hi1   = q1p_hi1_c[16:1];
      qt1_pix_off = {(q1p_lo[16] ? q1p_hi1 : q1p_hi0), q1p_lo[15:0]};
    end

    // +2*group_c（与 qt1 完全并行，单级 32-bit 加法）
    begin
      logic [16:0] q2i_lo, q2i_hi0, q2i_hi1;
      logic [17:0] q2i_hi1_c;
      q2i_lo    = {1'b0, saved_q0_idx_q[15:0]} + {1'b0, group_c_2x_q[15:0]};
      q2i_hi0   = {1'b0, saved_q0_idx_q[31:16]} + {16'd0, group_c_2x_q[16]};
      q2i_hi1_c = {1'b0, saved_q0_idx_q[31:16], 1'b1} + {16'd0, group_c_2x_q[16], 1'b1};
      q2i_hi1   = q2i_hi1_c[17:1];
      {qt2_ovf, qt2_idx} = {(q2i_lo[16] ? q2i_hi1 : q2i_hi0), q2i_lo[15:0]};
    end
    qt2_kx_p2          = saved_q0_kx_q + 16'd2;
    if (kernel_w_eq1_q) begin
      qt2_kx      = 16'd0;
      qt2_kx_last = 1'b1;
      qt2_ky      = saved_q0_ky_q + 16'd2;
      qt2_dx      = 18'sd0;
      qt2_dy      = saved_q0_dy_q + $signed({1'b0, c_q.dilation_h, 1'b0});
      qt2_delta   = dil_y_2x_bytes_q;
    end else if (saved_q0_kx_last_q) begin
      qt2_kx      = 16'd1;
      qt2_kx_last = (kernel_w_m1_q == 16'd1);
      qt2_ky      = saved_q0_ky_q + 16'd1;
      qt2_dx      = $signed({2'b00, c_q.dilation_w});
      qt2_dy      = saved_q0_dy_q + $signed({2'b00, c_q.dilation_h});
      qt2_delta   = kx_wrap_plus_dx_q;
    end else if (((saved_q0_kx_q[2:0] == kernel_w_m2_q[2:0]) && (saved_q0_kx_q[5:3] == kernel_w_m2_q[5:3])) &&
                 ((saved_q0_kx_q[8:6] == kernel_w_m2_q[8:6]) && (saved_q0_kx_q[11:9] == kernel_w_m2_q[11:9])) &&
                 ((saved_q0_kx_q[14:12] == kernel_w_m2_q[14:12]) && (saved_q0_kx_q[15] == kernel_w_m2_q[15]))) begin
      qt2_kx      = 16'd0;
      qt2_kx_last = 1'b0;
      qt2_ky      = saved_q0_ky_q + 16'd1;
      qt2_dx      = 18'sd0;
      qt2_dy      = saved_q0_dy_q + $signed({2'b00, c_q.dilation_h});
      qt2_delta   = kx_wrap_plus_dx_q;
    end else begin
      qt2_kx      = qt2_kx_p2;
      qt2_kx_last = (qt2_kx_p2 == kernel_w_m1_q);
      qt2_ky      = saved_q0_ky_q;
      qt2_dx      = saved_q0_dx_q + $signed({1'b0, c_q.dilation_w, 1'b0});
      qt2_dy      = saved_q0_dy_q;
      qt2_delta   = dil_x_2x_bytes_q;
    end
    begin
      logic [8:0]  q2o_b0, q2o_b1_0, q2o_b1_1, q2p_b0, q2p_b1_0, q2p_b1_1;
      logic [9:0]  q2o_b1_1c, q2p_b1_1c;
      logic [8:0]  q2o_b2_0, q2o_b2_1, q2p_b2_0, q2p_b2_1;
      logic [9:0]  q2o_b2_1c, q2p_b2_1c;
      logic [7:0]  q2o_b3_0, q2o_b3_1, q2p_b3_0, q2p_b3_1;
      logic [8:0]  q2o_b3_1c, q2p_b3_1c;
      logic        q2o_c16, q2o_c24, q2p_c16, q2p_c24;
      q2o_b0    = {1'b0, saved_q0_off_q[7:0]}         + {1'b0, qt2_delta[7:0]};
      q2o_b1_0  = {1'b0, saved_q0_off_q[15:8]}        + {1'b0, qt2_delta[15:8]};
      q2o_b1_1c = {1'b0, saved_q0_off_q[15:8], 1'b1}  + {1'b0, qt2_delta[15:8], 1'b1};
      q2o_b1_1  = q2o_b1_1c[9:1];
      q2o_c16   = q2o_b0[8] ? q2o_b1_1[8] : q2o_b1_0[8];
      q2o_b2_0  = {1'b0, saved_q0_off_q[23:16]}       + {1'b0, qt2_delta[23:16]};
      q2o_b2_1c = {1'b0, saved_q0_off_q[23:16], 1'b1} + {1'b0, qt2_delta[23:16], 1'b1};
      q2o_b2_1  = q2o_b2_1c[9:1];
      q2o_c24   = q2o_b0[8] ? (q2o_b1_1[8] ? q2o_b2_1[8] : q2o_b2_0[8])
                            : (q2o_b1_0[8] ? q2o_b2_1[8] : q2o_b2_0[8]);
      q2o_b3_0  = saved_q0_off_q[31:24]               + qt2_delta[31:24];
      q2o_b3_1c = {saved_q0_off_q[31:24], 1'b1}       + {qt2_delta[31:24], 1'b1};
      q2o_b3_1  = q2o_b3_1c[8:1];
      qt2_off   = {(q2o_c24 ? q2o_b3_1 : q2o_b3_0),
                   (q2o_c16 ? q2o_b2_1[7:0] : q2o_b2_0[7:0]),
                   (q2o_b0[8] ? q2o_b1_1[7:0] : q2o_b1_0[7:0]),
                   q2o_b0[7:0]};

      q2p_b0    = {1'b0, saved_q0_pix_off_q[7:0]}         + {1'b0, qt2_delta[7:0]};
      q2p_b1_0  = {1'b0, saved_q0_pix_off_q[15:8]}        + {1'b0, qt2_delta[15:8]};
      q2p_b1_1c = {1'b0, saved_q0_pix_off_q[15:8], 1'b1}  + {1'b0, qt2_delta[15:8], 1'b1};
      q2p_b1_1  = q2p_b1_1c[9:1];
      q2p_c16   = q2p_b0[8] ? q2p_b1_1[8] : q2p_b1_0[8];
      q2p_b2_0  = {1'b0, saved_q0_pix_off_q[23:16]}       + {1'b0, qt2_delta[23:16]};
      q2p_b2_1c = {1'b0, saved_q0_pix_off_q[23:16], 1'b1} + {1'b0, qt2_delta[23:16], 1'b1};
      q2p_b2_1  = q2p_b2_1c[9:1];
      q2p_c24   = q2p_b0[8] ? (q2p_b1_1[8] ? q2p_b2_1[8] : q2p_b2_0[8])
                            : (q2p_b1_0[8] ? q2p_b2_1[8] : q2p_b2_0[8]);
      q2p_b3_0  = saved_q0_pix_off_q[31:24]               + qt2_delta[31:24];
      q2p_b3_1c = {saved_q0_pix_off_q[31:24], 1'b1}       + {qt2_delta[31:24], 1'b1};
      q2p_b3_1  = q2p_b3_1c[8:1];
      qt2_pix_off = {(q2p_c24 ? q2p_b3_1 : q2p_b3_0),
                     (q2p_c16 ? q2p_b2_1[7:0] : q2p_b2_0[7:0]),
                     (q2p_b0[8] ? q2p_b1_1[7:0] : q2p_b1_0[7:0]),
                     q2p_b0[7:0]};
    end
  end

  // 0 气泡背靠背出队：当 ST_STREAM 末拍完成且下一描述符全命中连续性缓存时直接弹出并无缝衔接
  (* keep = "true" *) wire b2b_cfg_ok_k = !tq_empty && cfg_valid_q && !error_q && tq_head_q.desc_ok_geom;
  (* keep = "true" *) wire b2b_hit_ok   = b2b_cfg_ok_k && hit_p_any && hit_q_any;
  (* keep = "true" *) wire tq_pop_idle  = (st_q == ST_IDLE) && !(cfg_valid && cfg_ready) && !tq_empty;
  (* keep = "true" *) wire tq_pop_b2b   = (st_q == ST_STREAM) && s0_can_advance && s0_row_done && s0_tile_last && b2b_hit_ok;
  wire tq_pop       = tq_pop_idle || tq_pop_b2b;
  wire tq_push      = tq_in_valid;
  wire tq_idle_fire = tq_pop_idle;

  // --------------------------------------------------------------------------
  // 11. 顶层握手与状态机时序逻辑
  // --------------------------------------------------------------------------
  assign cfg_ready  = (st_q == ST_IDLE) && tq_empty && !cache_cfg_valid_q && cache_idle_q &&
                      meta_empty && !s1_valid_q && !sp_r1_valid_q && !sp_rsp_valid;
  // tile_ready 纯寄存器输出（2 项输入队列），彻底解耦 ST_STREAM/u_cache 组合反压并支持 1 beat/cycle 连续吞吐
  assign tile_ready = !tq_full && !cache_cfg_valid_q && cfg_valid_q && !error_q;
  assign tile_done  = tile_done_q;
  assign tile_error = tile_error_q;
  assign error      = error_q;
  assign busy       = !cfg_ready;

  // ST_IDLE / b2b 全命中快速启动的初始坐标和（<=6 输入 LUT6 隔离 + 3+6+6+4 进位选择，压缩至 <= 11 级）
  (* keep = "true" *) wire use_idle_init_k = (st_q == ST_IDLE) || tq_pop_b2b;
  wire [31:0] q_off_plus_step_k = {(q_lo_carry_k ? q_off_hi_p1 : cur_q_off_q[31:5]), q_lo_sum_k};
  assign nxt_q_pix_off_k = nxt_q_pix_off;
  (* keep = "true" *) wire [31:0] nxt_q_off_k = s0_past_active ? cur_q_off_q : (s0_ch_wrap ? q_pix_off_wrap_eff : q_off_plus_step_k);
  (* keep = "true" *) wire [31:0] idle_q_off_g0 = ({32{hit_q0}}   & saved_q0_off_q)  |
                                                  ({32{hit_qn}}   & saved_qn_off_q)  |
                                                  ({32{hit_qt1}}  & saved_qt1_off_q);
  (* keep = "true" *) wire [31:0] idle_q_off_g1 = ({32{hit_qt2}}  & saved_qt2_off_q) |
                                                  ({32{hit_qf}}   & saved_qf_off_q)  |
                                                  ({32{hit_qrow}} & saved_qrow_off_q);
  wire [31:0] idle_q_off_g2 = ({32{hit_q_tap0 || hit_q_tap1}} & tq_head_q.tap01_off);
  (* keep = "true" *) wire [31:0] idle_q_off_k      = idle_q_off_g0 | idle_q_off_g1 | idle_q_off_g2;
  (* keep = "true" *) wire [31:0] cur_q_off_other_k = use_idle_init_k ? idle_q_off_k : saved_q0_off_q;

  (* keep = "true" *) wire [31:0] idle_q_pix_g0 = ({32{hit_q0}}   & saved_q0_pix_off_q)  |
                                                  ({32{hit_qn}}   & saved_qn_pix_off_q)  |
                                                  ({32{hit_qt1}}  & saved_qt1_pix_off_q);
  (* keep = "true" *) wire [31:0] idle_q_pix_g1 = ({32{hit_qt2}}  & saved_qt2_pix_off_q) |
                                                  ({32{hit_qf}}   & saved_qf_pix_off_q)  |
                                                  ({32{hit_qrow}} & saved_qrow_pix_off_q);
  wire [31:0] idle_q_pix_g2 = ({32{hit_q_tap1}} & tap1_pix_off_q);
  (* keep = "true" *) wire [31:0] idle_q_pix_off_k      = idle_q_pix_g0 | idle_q_pix_g1 | idle_q_pix_g2;
  (* keep = "true" *) wire [31:0] cur_q_pix_off_other_k = use_idle_init_k ? idle_q_pix_off_k : saved_q0_pix_off_q;

  // <=6 输入 LUT6 隔离 (iy_s, ix_s, iyr_s, ixr_s, dy_s, dx_s, kx4_s)
  (* keep = "true" *) wire signed [17:0] iy_s_k  = hit_p0 ? saved_p0_iy_q     : (hit_pn ? saved_pn_iy_q     : -$signed({2'b00, c_q.pad_top}));
  (* keep = "true" *) wire signed [17:0] ix_s_k  = hit_p0 ? saved_p0_ix_q     : (hit_pn ? saved_pn_ix_q     : -$signed({2'b00, c_q.pad_left}));
  (* keep = "true" *) wire signed [18:0] iyr_s_k = hit_p0 ? saved_p0_iy_rem_q : (hit_pn ? saved_pn_iy_rem_q : in_h_plus_pad_top_q);
  (* keep = "true" *) wire signed [18:0] ixr_s_k = hit_p0 ? saved_p0_ix_rem_q : (hit_pn ? saved_pn_ix_rem_q : in_w_plus_pad_left_q);

  (* keep = "true" *) wire [17:0] dy_g0_k = ({18{hit_q0}}  & saved_q0_dy_q)  | ({18{hit_qn}} & saved_qn_dy_q) | ({18{hit_qt1}}  & saved_qt1_dy_q);
  (* keep = "true" *) wire [17:0] dy_g1_k = ({18{hit_qt2}} & saved_qt2_dy_q) | ({18{hit_qf}} & saved_qf_dy_q) | ({18{hit_qrow}} & saved_qrow_dy_q);
  (* keep = "true" *) wire [17:0] dx_g0_k = ({18{hit_q0}}  & saved_q0_dx_q)  | ({18{hit_qn}} & saved_qn_dx_q) | ({18{hit_qt1}}  & saved_qt1_dx_q);
  (* keep = "true" *) wire [17:0] dx_g1_k = ({18{hit_qt2}} & saved_qt2_dx_q) | ({18{hit_qf}} & saved_qf_dx_q) | ({18{hit_qrow}} & saved_qrow_dx_q);
  (* keep = "true" *) wire signed [17:0] dy_s_k = $signed(dy_g0_k | dy_g1_k | ({18{hit_q_tap1}} & tap1_dy_q));
  (* keep = "true" *) wire signed [17:0] dx_s_k = $signed(dx_g0_k | dx_g1_k | ({18{hit_q_tap1}} & tap1_dx_q));
  (* keep = "true" *) wire [3:0] kx4_g0_k = ({4{hit_q0}}  & saved_q0_kx_q[3:0])  | ({4{hit_qn}} & saved_qn_kx_q[3:0]) | ({4{hit_qt1}}  & saved_qt1_kx_q[3:0]);
  (* keep = "true" *) wire [3:0] kx4_g1_k = ({4{hit_qt2}} & saved_qt2_kx_q[3:0]) | ({4{hit_qf}} & saved_qf_kx_q[3:0]) | ({4{hit_qrow}} & saved_qrow_kx_q[3:0]);
  (* keep = "true" *) wire [3:0] kx4_s_k  = kx4_g0_k | kx4_g1_k | ({4{hit_q_tap1}} & tap1_kx_q[3:0]);
  (* keep = "true" *) wire [3:0] idle_kx_rem_m1_k = kernel_w_m1_q[3:0] - kx4_s_k;
  (* keep = "true" *) wire signed [17:0] cur_dx_other_k = use_idle_init_k ? dx_s_k : saved_q0_dx_q;

  wire signed [18:0] ndy19_w = $signed(~{dy_s_k[17], dy_s_k});
  wire signed [18:0] ndx19_w = $signed(~{dx_s_k[17], dx_s_k});

  // 3+7+8 进位选择拆分 in_y / in_x（最大 2 级 CARRY4）
  wire [3:0] iny_b0_w    = {1'b0, iy_s_k[2:0]}       + {1'b0, dy_s_k[2:0]};
  wire [7:0] iny_b1_0_w  = {1'b0, iy_s_k[9:3]}       + {1'b0, dy_s_k[9:3]};
  wire [8:0] iny_b1_1c_w = {1'b0, iy_s_k[9:3], 1'b1} + {1'b0, dy_s_k[9:3], 1'b1};
  wire [7:0] iny_b1_1_w  = iny_b1_1c_w[8:1];
  wire [7:0] iny_b2_0_w  = iy_s_k[17:10]             + dy_s_k[17:10];
  wire [8:0] iny_b2_1c_w = {iy_s_k[17:10], 1'b1}     + {dy_s_k[17:10], 1'b1};
  wire [7:0] iny_b2_1_w  = iny_b2_1c_w[8:1];
  (* keep = "true" *) wire iny_c1_k = iny_b0_w[3] ? iny_b1_1_w[7] : iny_b1_0_w[7];
  (* keep = "true" *) wire signed [17:0] idle_init_in_y = $signed({(iny_c1_k ? iny_b2_1_w : iny_b2_0_w),
                                                                   (iny_b0_w[3] ? iny_b1_1_w[6:0] : iny_b1_0_w[6:0]),
                                                                   iny_b0_w[2:0]});

  wire [3:0] inx_b0_w    = {1'b0, ix_s_k[2:0]}       + {1'b0, dx_s_k[2:0]};
  wire [7:0] inx_b1_0_w  = {1'b0, ix_s_k[9:3]}       + {1'b0, dx_s_k[9:3]};
  wire [8:0] inx_b1_1c_w = {1'b0, ix_s_k[9:3], 1'b1} + {1'b0, dx_s_k[9:3], 1'b1};
  wire [7:0] inx_b1_1_w  = inx_b1_1c_w[8:1];
  wire [7:0] inx_b2_0_w  = ix_s_k[17:10]             + dx_s_k[17:10];
  wire [8:0] inx_b2_1c_w = {ix_s_k[17:10], 1'b1}     + {dx_s_k[17:10], 1'b1};
  wire [7:0] inx_b2_1_w  = inx_b2_1c_w[8:1];
  (* keep = "true" *) wire inx_c1_k = inx_b0_w[3] ? inx_b1_1_w[7] : inx_b1_0_w[7];
  (* keep = "true" *) wire signed [17:0] idle_init_in_x = $signed({(inx_c1_k ? inx_b2_1_w : inx_b2_0_w),
                                                                   (inx_b0_w[3] ? inx_b1_1_w[6:0] : inx_b1_0_w[6:0]),
                                                                   inx_b0_w[2:0]});

  // 3+8+8 进位选择拆分 y_rem_m1（每段 <= 2 级 CARRY4）
  wire [3:0] yrm_b0_w    = {1'b0, iyr_s_k[2:0]}        + {1'b0, ndy19_w[2:0]};
  wire [8:0] yrm_b1_0_w  = {1'b0, iyr_s_k[10:3]}       + {1'b0, ndy19_w[10:3]};
  wire [9:0] yrm_b1_1c_w = {1'b0, iyr_s_k[10:3], 1'b1} + {1'b0, ndy19_w[10:3], 1'b1};
  wire [8:0] yrm_b1_1_w  = yrm_b1_1c_w[9:1];
  wire [7:0] yrm_b2_0_w  = iyr_s_k[18:11]              + ndy19_w[18:11];
  wire [8:0] yrm_b2_1c_w = {iyr_s_k[18:11], 1'b1}      + {ndy19_w[18:11], 1'b1};
  wire [7:0] yrm_b2_1_w  = yrm_b2_1c_w[8:1];
  (* keep = "true" *) wire yrm_c1_k = yrm_b0_w[3] ? yrm_b1_1_w[8] : yrm_b1_0_w[8];
  (* keep = "true" *) wire signed [18:0] idle_init_y_rem_m1 = $signed({(yrm_c1_k ? yrm_b2_1_w : yrm_b2_0_w),
                                                                       (yrm_b0_w[3] ? yrm_b1_1_w[7:0] : yrm_b1_0_w[7:0]),
                                                                       yrm_b0_w[2:0]});

  // 3+8+8 进位选择拆分 x_rem_m1（仅 1 级进位 xrm_c1_k，消除 xrm_c2_k 级联）
  wire [3:0] xrm_b0_w    = {1'b0, ixr_s_k[2:0]}        + {1'b0, ndx19_w[2:0]};
  wire [8:0] xrm_b1_0_w  = {1'b0, ixr_s_k[10:3]}       + {1'b0, ndx19_w[10:3]};
  wire [9:0] xrm_b1_1c_w = {1'b0, ixr_s_k[10:3], 1'b1} + {1'b0, ndx19_w[10:3], 1'b1};
  wire [8:0] xrm_b1_1_w  = xrm_b1_1c_w[9:1];
  wire [7:0] xrm_b2_0_w  = ixr_s_k[18:11]              + ndx19_w[18:11];
  wire [8:0] xrm_b2_1c_w = {ixr_s_k[18:11], 1'b1}      + {ndx19_w[18:11], 1'b1};
  wire [7:0] xrm_b2_1_w  = xrm_b2_1c_w[8:1];
  (* keep = "true" *) wire xrm_c1_k = xrm_b0_w[3] ? xrm_b1_1_w[8] : xrm_b1_0_w[8];
  (* keep = "true" *) wire signed [18:0] idle_init_x_rem_m1 = $signed({(xrm_c1_k ? xrm_b2_1_w : xrm_b2_0_w),
                                                                       (xrm_b0_w[3] ? xrm_b1_1_w[7:0] : xrm_b1_0_w[7:0]),
                                                                       xrm_b0_w[2:0]});
  wire xrm_b1_0_nz = (|xrm_b1_0_w[7:0]);
  wire xrm_b1_1_nz = (|xrm_b1_1_w[7:0]);
  wire xrm_b2_0_nz = (|xrm_b2_0_w[6:0]);
  wire xrm_b2_1_nz = (|xrm_b2_1_w[6:0]);
  (* keep = "true" *) wire idle_init_x_rem_hi_nz = (xrm_b0_w[3] ? xrm_b1_1_nz : xrm_b1_0_nz) ||
                                                   (xrm_c1_k    ? xrm_b2_1_nz : xrm_b2_0_nz);

  // 控制/状态/有效位/指针/计数器寄存器（仅 66-bit 保留异步低有效复位，大幅降低 FDCE 与 Control Set）
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q              <= ST_IDLE;
      cfg_valid_q       <= 1'b0;
      error_q           <= 1'b0;
      tile_done_q       <= 1'b0;
      tile_error_q      <= 1'b0;
      stream_err_q      <= 1'b0;
      cfg_basic_ok_q    <= 1'b0;
      mul_step_q        <= 4'd0;
      mul_issuing_q     <= 1'b0;
      mul_v1_q          <= 1'b0;
      mul_s1_q          <= 4'd0;
      mul_v2_q          <= 1'b0;
      mul_s2_q          <= 4'd0;
      cache_cfg_valid_q <= 1'b0;
      sp_fast_en_q      <= 1'b0;
      sp_r1_valid_q     <= 1'b0;
      sp_rsp_wptr_q     <= '0;
      sp_rsp_rptr_q     <= '0;
      sp_rsp_cnt_q      <= '0;
      need_div_p_q      <= 1'b0;
      need_div_q_q      <= 1'b0;
      t_qn_valid_q      <= 1'b0;
      t_pn_valid_q      <= 1'b0;
      saved_p0_v_q      <= 1'b0; saved_pn_v_q <= 1'b0;
      saved_q0_v_q      <= 1'b0; saved_qn_v_q <= 1'b0;
      saved_qt1_v_q     <= 1'b0; saved_qt2_v_q <= 1'b0; saved_qf_v_q <= 1'b0; saved_qrow_v_q <= 1'b0;
      qt_pend_q         <= 1'b0;
      t_new_p_q         <= 1'b0;
      s1_valid_q        <= 1'b0;
      meta_wptr_q       <= '0; meta_rptr_q <= '0; meta_cnt_q <= '0;
      meta_full_q       <= 1'b0; meta_empty_q <= 1'b1; cache_idle_q <= 1'b1;
      tq_cnt_q          <= 2'd0;
      div_start         <= 1'b0;
    end else begin
      tile_done_q       <= 1'b0;
      tile_error_q      <= 1'b0;
      div_start         <= 1'b0;
      cache_cfg_valid_q <= 1'b0;

      // Local-SRAM 2 级寄存直通流水更新（R1 -> R2 响应 FIFO）
      sp_r1_valid_q <= sp_req_fire;
      if (sp_req_fire) begin
      end
      begin
        logic sp_bypass, sp_wr, sp_rd;
        sp_bypass = sp_rsp_empty && sp_r1_valid_q && sp_rsp_pop;
        sp_wr     = sp_r1_valid_q && !sp_bypass;
        sp_rd     = sp_rsp_pop    && !sp_bypass;
        if (sp_wr) begin
          sp_rsp_wptr_q                <= sp_rsp_wptr_q + META_AW'(1);
        end
        if (sp_rd) begin
          sp_rsp_rptr_q <= sp_rsp_rptr_q + META_AW'(1);
          if ((sp_rsp_cnt_q == (META_AW+1)'(1)) && sp_wr) begin
          end else begin
          end
        end else if (sp_rsp_empty && sp_wr) begin
        end
        sp_rsp_cnt_q <= sp_rsp_cnt_q + {{META_AW{1'b0}}, sp_wr} - {{META_AW{1'b0}}, sp_rd};
      end

      // 元数据 FIFO 推送与弹出（Local-SRAM 直通由 S0 直接推入，DDR 缓存路径由 S1 推入）
      begin
        logic       meta_push_en;
        beat_meta_t meta_push_val;
        meta_push_en  = sp_fast_en_q ? s0_can_advance : s1_can_issue;
        meta_push_val = sp_fast_en_q ? beat_meta_t'{
          slot:     t_slot_q,
          row:      cur_row_q[CW-1:0],
          col:      cur_col_q[CW-1:0],
          mask:     s0_beat_mask,
          byte_off: s0_byte_off,
          is_pad:   s0_is_pad,
          last:     s0_tile_last
        } : beat_meta_t'{
          slot:     s1_slot_q,
          row:      s1_row_q,
          col:      s1_col_q,
          mask:     s1_mask_q,
          byte_off: s1_byte_off_q,
          is_pad:   s1_is_pad_q,
          last:     s1_last_q
        };
        if (meta_push_en) begin
          meta_wptr_q <= meta_wptr_q + META_AW'(1);
        end
        if (meta_pop) begin
          meta_rptr_q <= meta_rptr_q + META_AW'(1);
          if ((meta_cnt_q == (META_AW+1)'(1)) && meta_push_en) begin
          end else begin
          end
        end else if (meta_empty && meta_push_en) begin
        end
        begin
          logic [META_AW:0] meta_cnt_nxt;
          meta_cnt_nxt = meta_cnt_q + {{META_AW{1'b0}}, meta_push_en} - {{META_AW{1'b0}}, meta_pop};
          meta_cnt_q   <= meta_cnt_nxt;
          meta_full_q  <= (meta_cnt_nxt == (META_AW+1)'(META_DEPTH));
          meta_empty_q <= (meta_cnt_nxt == '0);
        end
        cache_idle_q <= cache_idle;
      end

      // 2 项移位寄存 Tile 输入队列推送与弹出（零读指针 MUX）
      case ({tq_push, tq_pop})
        2'b10: begin
          if (tq_cnt_q == 2'd0) begin
          end else begin
          end
          tq_cnt_q <= tq_cnt_q + 2'd1;
        end
        2'b01: begin
          tq_cnt_q  <= tq_cnt_q - 2'd1;
        end
        2'b11: begin
          if (tq_cnt_q == 2'd0) begin
            // 空队列直通旁路，不入队
          end else if (tq_cnt_q == 2'd1) begin
          end else begin
          end
        end
        default: ;
      endcase

      // Stage 1 消费更新
      if (s1_can_issue && !s0_can_advance) begin
        s1_valid_q <= 1'b0;
      end

      // 捕获 AXI 读错误并在末拍出队时回报 tile_done / tile_error（流水完成，无 ST_DRAIN 气泡）
      if (out_err_seen) begin
        stream_err_q <= 1'b1;
        tile_error_q <= 1'b1;
        error_q      <= 1'b1;
      end
      if (out_wr_fire && meta_head.last) begin
        tile_done_q  <= 1'b1;
      end

      // 单周期并行预计算 +1/+2*group_c 并记录新像素首 tap / 行首 ox=0 首 tap
      if ((st_q == ST_STREAM) && qt_pend_q && !tq_pop_b2b) begin
        saved_qt1_v_q            <= !qt1_ovf;

        saved_qt2_v_q            <= !qt1_ovf && !qt2_ovf;
        qt_pend_q                <= 1'b0;
      end
      if ((st_q == ST_STREAM) && t_new_p_q) begin
        saved_qf_v_q            <= 1'b1;
        if (saved_p0_ox_q == 16'd0) begin
          saved_qrow_v_q            <= 1'b1;
        end
        t_new_p_q <= 1'b0;
      end

      // 主状态机
      case (st_q)
        ST_IDLE: begin
          if (cfg_valid && cfg_ready) begin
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
            saved_qrow_v_q <= 1'b0;
            qt_pend_q      <= 1'b0;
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
              saved_q0_v_q    <= 1'b1;
              if (hit_qt1) begin
                saved_qt1_v_q            <= saved_qt2_v_q;
                saved_qt2_v_q            <= 1'b0;
              end else begin
                saved_qt1_v_q            <= 1'b0;
                saved_qt2_v_q            <= 1'b0;
              end
              qt_pend_q <= 1'b1;
              t_new_p_q       <= !hit_p0;
              t_qn_valid_q    <= tq_head.q_has_more;
              t_pn_valid_q    <= tile_p_has_more;

              // 检查 p0 1-tile 连续性（直接复用 saved_p0_*，0 气泡直达）
              if (hit_p0) begin
                need_div_p_q <= 1'b0;
              end else if (hit_pn) begin
                need_div_p_q      <= 1'b0;
              end else if (hit_p_zero) begin
                need_div_p_q      <= 1'b0;
              end else begin
                need_div_p_q      <= 1'b1;
              end

              // 检查 q0 连续性（含 +1/+2*group_c 跨 tap、首 tap 快照与 tap0 直接命中，0 气泡直达）
              if (hit_q0) begin
                need_div_q_q <= 1'b0;
              end else if (hit_qn) begin
                need_div_q_q            <= 1'b0;
              end else if (hit_qt1) begin
                need_div_q_q            <= 1'b0;
              end else if (hit_qt2) begin
                need_div_q_q            <= 1'b0;
              end else if (hit_qf) begin
                need_div_q_q            <= 1'b0;
              end else if (hit_qrow) begin
                need_div_q_q            <= 1'b0;
              end else if (hit_q_tap0) begin
                need_div_q_q            <= 1'b0;
              end else if (hit_q_tap1) begin
                need_div_q_q            <= 1'b0;
              end else begin
                need_div_q_q            <= 1'b1;
              end

              // 路由：全命中直接进入 ST_STREAM（0 周期坐标恢复气泡！）
              if (hit_p_any && hit_q_any) begin

                if (hit_p0) begin
                end else if (hit_pn) begin
                end else begin
                end

                if (hit_q0) begin
                end else if (hit_qn) begin
                end else if (hit_qt1) begin
                end else if (hit_qt2) begin
                end else if (hit_qf) begin
                end else if (hit_qrow) begin
                end else if (hit_q_tap0) begin
                end else begin
                end

                st_q <= ST_STREAM;
              end else if (!hit_p_any) begin
                div_start    <= 1'b1;
                st_q         <= ST_DIV_P;
              end else begin
                div_start    <= 1'b1;
                st_q         <= ST_DIV_Q1;
              end
            end
          end
        end

        ST_CFG1: begin
          // Stage M0 -> M1: 寄存乘法输入
          if (mul_issuing_q) begin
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
          end
          mul_v2_q <= mul_v1_q;
          mul_s2_q <= mul_s1_q;

          // Stage M2: 从已寄存乘积提交配置与溢出判定
          if (mul_v2_q) begin
            if (mul_s2_q == 4'd6) begin
              cfg_basic_ok_q <= cfg_basic_ok_q && (sh_mul_p_q[47:32] == 16'd0);
            end else if (mul_s2_q == 4'd7) begin
              cfg_basic_ok_q <= cfg_basic_ok_q && (sh_mul_p_q[48:32] == 17'd0);
            end else if (mul_s2_q == 4'd13) begin
              st_q           <= ST_CFG4;
            end
          end
        end

        ST_CFG4: begin
          if (cfg_basic_ok_q && !cfg_end_addr_33[32]) begin
            cfg_valid_q       <= 1'b1;
            error_q           <= 1'b0;
            cache_cfg_valid_q <= 1'b1;
            sp_fast_en_q      <= (i_sp_fast_bytes != 32'd0) &&
                                 (c_q.input_base[31:16] == 16'hF000) &&
                                 (cache_cfg_bytes_q[31:17] == 15'd0) &&
                                 ((|i_sp_fast_bytes[31:17]) ||
                                  (({2'b00, c_q.input_base[15:0]} + {1'b0, cache_cfg_bytes_q[16:0]}) <=
                                   {1'b0, i_sp_fast_bytes[16:0]}));
          end else begin
            cfg_valid_q  <= 1'b0;
            error_q      <= 1'b1;
            sp_fast_en_q <= 1'b0;
          end
          st_q <= ST_IDLE;
        end

        ST_DIV_P: begin
          if (div_done) begin
            if (need_div_q_q) begin
              div_start    <= 1'b1;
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
            div_start     <= 1'b1;
            st_q          <= ST_DIV_Q2;
          end
        end

        ST_DIV_Q2: begin
          if (div_done) begin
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
          end
          mul_v2_q <= mul_v1_q;
          mul_s2_q <= mul_s1_q;



          if (!mul_issuing_q && !mul_v1_q && !mul_v2_q) begin

            begin
              logic signed [18:0] init_a_xr;
              init_a_xr          = saved_p0_ix_rem_q + $signed(~{saved_q0_dx_q[17], saved_q0_dx_q});
            end

            mul_step_q          <= 4'd0;
            st_q                <= ST_STREAM;
          end
        end

        ST_STREAM: begin
          if (s0_can_advance) begin
            // 寄存到 Stage 1（仅 DDR 缓存路径使用，Local-SRAM 直通路径已由 S0 直接发射）
            if (!sp_fast_en_q) begin
              s1_valid_q     <= 1'b1;
            end

            if (s0_row_done) begin
              // 在第 0 行末尾缓存 q_next（下一顺序 q tile 0 气泡直达）
              if ((cur_row_q == '0) && t_qn_valid_q) begin
                saved_qn_v_q            <= 1'b1;
              end

              if (s0_tile_last) begin
                // 在最后一行末尾缓存 p_next（下一顺序 p tile 0 气泡直达）
                if (t_pn_valid_q) begin
                  saved_pn_v_q      <= 1'b1;
                end
                if (b2b_hit_ok) begin
                  saved_p0_v_q    <= 1'b1;
                  saved_q0_v_q    <= 1'b1;
                  if (hit_qt1) begin
                    saved_qt1_v_q            <= saved_qt2_v_q;
                    saved_qt2_v_q            <= 1'b0;
                  end else begin
                    saved_qt1_v_q            <= 1'b0;
                    saved_qt2_v_q            <= 1'b0;
                  end
                  qt_pend_q       <= 1'b1;
                  t_new_p_q       <= !hit_p0;
                  t_qn_valid_q    <= tq_head.q_has_more;
                  t_pn_valid_q    <= tile_p_has_more;
                  need_div_p_q    <= 1'b0;
                  need_div_q_q    <= 1'b0;


                  if (hit_p0) begin
                  end else if (hit_pn) begin
                  end else begin
                  end

                  if (hit_q0) begin
                  end else if (hit_qn) begin
                  end else if (hit_qt1) begin
                  end else if (hit_qt2) begin
                  end else if (hit_qf) begin
                  end else if (hit_qrow) begin
                  end else if (hit_q_tap0) begin
                  end else begin
                  end
                  st_q              <= ST_STREAM;
                end else begin
                  st_q <= ST_IDLE;
                end
              end else begin
                // 换到下一行：复位 q 到 q0，p 步进到下一输出位置
              end
            end else begin
              // 同行内推进 q
              if (!s0_past_active) begin
              end
            end
          end
        end

        default: st_q <= ST_IDLE;
      endcase
    end
  end

  // 纯数据通路/配置/坐标/FIFO 载荷寄存器（使用前必先写入，无异步复位，零 FDCE）
  always_ff @(posedge clk) begin

    // Local-SRAM 2 级寄存直通流水更新（R1 -> R2 响应 FIFO）
    if (sp_req_fire) begin
      sp_r1_lane_q <= s0_sp_lane;
    end
    begin
      logic sp_bypass, sp_wr, sp_rd;
      sp_bypass = sp_rsp_empty && sp_r1_valid_q && sp_rsp_pop;
      sp_wr     = sp_r1_valid_q && !sp_bypass;
      sp_rd     = sp_rsp_pop    && !sp_bypass;
      if (sp_wr) begin
        sp_rsp_fifo_q[sp_rsp_wptr_q] <= sp_r1_word;
      end
      if (sp_rd) begin
        if ((sp_rsp_cnt_q == (META_AW+1)'(1)) && sp_wr) begin
          sp_rsp_head_q <= sp_r1_word;
        end else begin
          sp_rsp_head_q <= sp_rsp_fifo_q[sp_rsp_rptr_q + META_AW'(1)];
        end
      end else if (sp_rsp_empty && sp_wr) begin
        sp_rsp_head_q <= sp_r1_word;
      end
    end

    // 元数据 FIFO 推送与弹出（Local-SRAM 直通由 S0 直接推入，DDR 缓存路径由 S1 推入）
    begin
      logic       meta_push_en;
      beat_meta_t meta_push_val;
      meta_push_en  = sp_fast_en_q ? s0_can_advance : s1_can_issue;
      meta_push_val = sp_fast_en_q ? beat_meta_t'{
        slot:     t_slot_q,
        row:      cur_row_q[CW-1:0],
        col:      cur_col_q[CW-1:0],
        mask:     s0_beat_mask,
        byte_off: s0_byte_off,
        is_pad:   s0_is_pad,
        last:     s0_tile_last
      } : beat_meta_t'{
        slot:     s1_slot_q,
        row:      s1_row_q,
        col:      s1_col_q,
        mask:     s1_mask_q,
        byte_off: s1_byte_off_q,
        is_pad:   s1_is_pad_q,
        last:     s1_last_q
      };
      if (meta_push_en) begin
        meta_fifo_q[meta_wptr_q] <= meta_push_val;
      end
      if (meta_pop) begin
        if ((meta_cnt_q == (META_AW+1)'(1)) && meta_push_en) begin
          meta_head_q <= meta_push_val;
        end else begin
          meta_head_q <= meta_fifo_q[meta_rptr_q + META_AW'(1)];
        end
      end else if (meta_empty && meta_push_en) begin
        meta_head_q <= meta_push_val;
      end
    end

    // 2 项移位寄存 Tile 输入队列推送与弹出（零读指针 MUX）
    case ({tq_push, tq_pop})
      2'b10: begin
        if (tq_cnt_q == 2'd0) begin
          tq_head_q <= tq_in_desc;
        end else begin
          tq_next_q <= tq_in_desc;
        end
      end
      2'b01: begin
        tq_head_q <= tq_next_q;
      end
      2'b11: begin
        if (tq_cnt_q == 2'd0) begin
          // 空队列直通旁路，不入队
        end else if (tq_cnt_q == 2'd1) begin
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
    end

    // 捕获 AXI 读错误并在末拍出队时回报 tile_done / tile_error（流水完成，无 ST_DRAIN 气泡）
    if (out_err_pop) begin
    end
    if (out_wr_fire && meta_head.last) begin
    end

    // 单周期并行预计算 +1/+2*group_c 并记录新像素首 tap / 行首 ox=0 首 tap
    if ((st_q == ST_STREAM) && qt_pend_q && !tq_pop_b2b) begin
      saved_qt1_idx_q          <= qt1_idx;
      saved_qt1_ky_q           <= qt1_ky;
      saved_qt1_kx_q           <= qt1_kx;
      saved_qt1_kx_last_q      <= qt1_kx_last;
      saved_qt1_ch_rem_q       <= saved_q0_ch_rem_q;
      saved_qt1_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
      saved_qt1_dy_q           <= qt1_dy;
      saved_qt1_dx_q           <= qt1_dx;
      saved_qt1_off_q          <= qt1_off;
      saved_qt1_pix_off_q      <= qt1_pix_off;

      saved_qt2_idx_q          <= qt2_idx;
      saved_qt2_ky_q           <= qt2_ky;
      saved_qt2_kx_q           <= qt2_kx;
      saved_qt2_kx_last_q      <= qt2_kx_last;
      saved_qt2_ch_rem_q       <= saved_q0_ch_rem_q;
      saved_qt2_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
      saved_qt2_dy_q           <= qt2_dy;
      saved_qt2_dx_q           <= qt2_dx;
      saved_qt2_off_q          <= qt2_off;
      saved_qt2_pix_off_q      <= qt2_pix_off;
    end
    if ((st_q == ST_STREAM) && t_new_p_q) begin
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
      if (saved_p0_ox_q == 16'd0) begin
        saved_qrow_idx_q          <= saved_q0_idx_q;
        saved_qrow_ky_q           <= saved_q0_ky_q;
        saved_qrow_kx_q           <= saved_q0_kx_q;
        saved_qrow_kx_last_q      <= saved_q0_kx_last_q;
        saved_qrow_ch_rem_q       <= saved_q0_ch_rem_q;
        saved_qrow_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
        saved_qrow_dy_q           <= saved_q0_dy_q;
        saved_qrow_dx_q           <= saved_q0_dx_q;
        saved_qrow_off_q          <= saved_q0_off_q;
        saved_qrow_pix_off_q      <= saved_q0_pix_off_q;
      end
    end

    // 主状态机
    case (st_q)
      ST_IDLE: begin
        if (cfg_valid && cfg_ready) begin
          c_q            <= cfg;
        end else if (tq_idle_fire) begin
          if (!tile_desc_ok) begin
          end else begin
            saved_p0_idx_q  <= tq_head.p0;
            saved_q0_idx_q  <= tq_head.q0;
            if (hit_qt1) begin
              saved_qt1_idx_q          <= saved_qt2_idx_q;
              saved_qt1_ky_q           <= saved_qt2_ky_q;
              saved_qt1_kx_q           <= saved_qt2_kx_q;
              saved_qt1_kx_last_q      <= saved_qt2_kx_last_q;
              saved_qt1_ch_rem_q       <= saved_qt2_ch_rem_q;
              saved_qt1_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q;
              saved_qt1_dy_q           <= saved_qt2_dy_q;
              saved_qt1_dx_q           <= saved_qt2_dx_q;
              saved_qt1_off_q          <= saved_qt2_off_q;
              saved_qt1_pix_off_q      <= saved_qt2_pix_off_q;
            end else begin
            end
            t_rows_q        <= tq_head.rows;
            t_rows_m1_q     <= tq_head.rows - RW'(1);
            t_cols_q        <= tile_cols_eff;
            t_active_cols_q <= tile_active_cols_c;
            t_slot_q        <= tq_head.slot;
            t_narrow_q      <= tq_head.narrow;
            t_qn_idx_q      <= tq_head.q0 + {{(32-RW){1'b0}}, tile_cols_eff};
            t_pn_idx_q      <= tile_p_end_32;

            // 检查 p0 1-tile 连续性（直接复用 saved_p0_*，0 气泡直达）
            if (hit_p0) begin
            end else if (hit_pn) begin
              saved_p0_oy_q      <= saved_pn_oy_q;
              saved_p0_ox_q      <= saved_pn_ox_q;
              saved_p0_ox_last_q <= saved_pn_ox_last_q;
              saved_p0_iy_q     <= saved_pn_iy_q;
              saved_p0_ix_q     <= saved_pn_ix_q;
              saved_p0_iy_rem_q <= saved_pn_iy_rem_q;
              saved_p0_ix_rem_q <= saved_pn_ix_rem_q;
              saved_p0_addr_q   <= saved_pn_addr_q;
            end else if (hit_p_zero) begin
              saved_p0_oy_q      <= 16'd0;
              saved_p0_ox_q      <= 16'd0;
              saved_p0_ox_last_q <= (output_w_m1_q == 16'd0);
              saved_p0_iy_q     <= -$signed({2'b00, c_q.pad_top});
              saved_p0_ix_q     <= -$signed({2'b00, c_q.pad_left});
              saved_p0_iy_rem_q <= in_h_plus_pad_top_q;
              saved_p0_ix_rem_q <= in_w_plus_pad_left_q;
              saved_p0_addr_q   <= base_pad_addr_q;
            end else begin
            end

            // 检查 q0 连续性（含 +1/+2*group_c 跨 tap、首 tap 快照与 tap0 直接命中，0 气泡直达）
            if (hit_q0) begin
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
            end else if (hit_qrow) begin
              saved_q0_ky_q           <= saved_qrow_ky_q;
              saved_q0_kx_q           <= saved_qrow_kx_q;
              saved_q0_kx_last_q      <= saved_qrow_kx_last_q;
              saved_q0_ch_rem_q       <= saved_qrow_ch_rem_q;
              saved_q0_ch_rem_hi_nz_q <= saved_qrow_ch_rem_hi_nz_q;
              saved_q0_dy_q           <= saved_qrow_dy_q;
              saved_q0_dx_q           <= saved_qrow_dx_q;
              saved_q0_off_q          <= saved_qrow_off_q;
              saved_q0_pix_off_q      <= saved_qrow_pix_off_q;
            end else if (hit_q_tap0) begin
              saved_q0_ky_q           <= 16'd0;
              saved_q0_kx_q           <= 16'd0;
              saved_q0_kx_last_q      <= kernel_w_eq1_q;
              saved_q0_ch_rem_q       <= tq_head_q.tap01_ch_rem;
              saved_q0_ch_rem_hi_nz_q <= tq_head_q.tap01_ch_rem_hi_nz;
              saved_q0_dy_q           <= 18'sd0;
              saved_q0_dx_q           <= 18'sd0;
              saved_q0_off_q          <= tq_head_q.tap01_off;
              saved_q0_pix_off_q      <= 32'd0;
            end else if (hit_q_tap1) begin
              saved_q0_ky_q           <= tap1_ky_q;
              saved_q0_kx_q           <= tap1_kx_q;
              saved_q0_kx_last_q      <= tap1_kx_last_q;
              saved_q0_ch_rem_q       <= tq_head_q.tap01_ch_rem;
              saved_q0_ch_rem_hi_nz_q <= tq_head_q.tap01_ch_rem_hi_nz;
              saved_q0_dy_q           <= tap1_dy_q;
              saved_q0_dx_q           <= tap1_dx_q;
              saved_q0_off_q          <= tq_head_q.tap01_off;
              saved_q0_pix_off_q      <= tap1_pix_off_q;
            end else begin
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
                cur_dy_q           <= saved_q0_dy_q;
                
              end else if (hit_qn) begin
                cur_ky_q           <= saved_qn_ky_q; cur_kx_q <= saved_qn_kx_q; cur_kx_last_q <= saved_qn_kx_last_q;
                cur_ch_rem_q       <= saved_qn_ch_rem_q;
                cur_ch_rem_hi_nz_q <= saved_qn_ch_rem_hi_nz_q;
                cur_dy_q           <= saved_qn_dy_q;
                
              end else if (hit_qt1) begin
                cur_ky_q           <= saved_qt1_ky_q; cur_kx_q <= saved_qt1_kx_q; cur_kx_last_q <= saved_qt1_kx_last_q;
                cur_ch_rem_q       <= saved_qt1_ch_rem_q;
                cur_ch_rem_hi_nz_q <= saved_qt1_ch_rem_hi_nz_q;
                cur_dy_q           <= saved_qt1_dy_q;
                
              end else if (hit_qt2) begin
                cur_ky_q           <= saved_qt2_ky_q; cur_kx_q <= saved_qt2_kx_q; cur_kx_last_q <= saved_qt2_kx_last_q;
                cur_ch_rem_q       <= saved_qt2_ch_rem_q;
                cur_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q;
                cur_dy_q           <= saved_qt2_dy_q;
                
              end else if (hit_qf) begin
                cur_ky_q           <= saved_qf_ky_q; cur_kx_q <= saved_qf_kx_q; cur_kx_last_q <= saved_qf_kx_last_q;
                cur_ch_rem_q       <= saved_qf_ch_rem_q;
                cur_ch_rem_hi_nz_q <= saved_qf_ch_rem_hi_nz_q;
                cur_dy_q           <= saved_qf_dy_q;
                
              end else if (hit_qrow) begin
                cur_ky_q           <= saved_qrow_ky_q; cur_kx_q <= saved_qrow_kx_q; cur_kx_last_q <= saved_qrow_kx_last_q;
                cur_ch_rem_q       <= saved_qrow_ch_rem_q;
                cur_ch_rem_hi_nz_q <= saved_qrow_ch_rem_hi_nz_q;
                cur_dy_q           <= saved_qrow_dy_q;
                
              end else if (hit_q_tap0) begin
                cur_ky_q           <= 16'd0; cur_kx_q <= 16'd0; cur_kx_last_q <= kernel_w_eq1_q;
                cur_ch_rem_q       <= tq_head_q.tap01_ch_rem;
                cur_ch_rem_hi_nz_q <= tq_head_q.tap01_ch_rem_hi_nz;
                cur_dy_q           <= 18'sd0;
                
              end else begin
                cur_ky_q           <= tap1_ky_q; cur_kx_q <= tap1_kx_q; cur_kx_last_q <= tap1_kx_last_q;
                cur_ch_rem_q       <= tq_head_q.tap01_ch_rem;
                cur_ch_rem_hi_nz_q <= tq_head_q.tap01_ch_rem_hi_nz;
                cur_dy_q           <= tap1_dy_q;
                
              end
              cur_dx_q           <= cur_dx_other_k;
              cur_q_off_q        <= cur_q_off_other_k;
                cur_q_pix_off_q    <= cur_q_pix_off_other_k;

              cur_in_y_q     <= idle_init_in_y;
              cur_in_x_q     <= idle_init_in_x;
              cur_y_rem_m1_q    <= idle_init_y_rem_m1;
              cur_x_rem_m1_q    <= idle_init_x_rem_m1;
              cur_x_rem_hi_nz_q <= idle_init_x_rem_hi_nz;
              cur_kx_rem_m1_q   <= idle_kx_rem_m1_k;
            end else if (!hit_p_any) begin
              div_dividend <= tq_head.p0;
              div_divisor  <= c_q.output_w;
            end else begin
              div_dividend <= tq_head.q0;
              div_divisor  <= c_q.group_c;
            end
          end
        end
      end

      ST_CFG1: begin
        // Stage M0 -> M1: 寄存乘法输入
        if (mul_issuing_q) begin
          sh_mul_a_q <= sh_mul_a_c;
          sh_mul_b_q <= sh_mul_b_c;
          if (mul_step_q == 4'd13) begin
          end else begin
          end
        end else begin
        end

        // Stage M1 -> M2: 寄存 32x17 乘积
        if (mul_v1_q) begin
          sh_mul_p_q <= 49'(sh_mul_a_q) * 49'(sh_mul_b_q);
        end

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
            end
            4'd7: begin
              cache_cfg_bytes_q <= sh_mul_p_q[31:0];
            end
            4'd8:  stride_y_bytes_q <= sh_mul_p_q[31:0];
            4'd9:  dil_y_bytes_q    <= sh_mul_p_q[31:0];
            4'd10: ox_wrap_bytes_q  <= sh_mul_p_q[31:0];
            4'd11: kx_wrap_bytes_q  <= sh_mul_p_q[31:0];
            4'd12: base_pad_addr_q  <= base_pad_addr_q - sh_mul_p_q[31:0];
            default: begin
              base_pad_addr_q <= base_pad_addr_q - sh_mul_p_q[31:0];
            end
          endcase
        end
      end

      ST_CFG4: begin
        ox_wrap_bytes_q      <= stride_y_bytes_q - ox_wrap_bytes_q;
        kx_wrap_bytes_q      <= dil_y_bytes_q - kx_wrap_bytes_q;
        kernel_w_m1_q        <= c_q.kernel_w - 16'd1;
        kernel_w_m2_q        <= c_q.kernel_w - 16'd2;
        kernel_w_eq1_q       <= (c_q.kernel_w == 16'd1);
        pack_c1_en_q         <= !c_q.input_s16 && (c_q.dilation_w == 16'd1) &&
                                (c_q.kernel_w > 16'd1) && (c_q.kernel_w <= 16'd16) &&
                                (c_q.group_c == 16'd1) && (c_q.input_c == 16'd1);
        pack_c3_en_q         <= !c_q.input_s16 && (c_q.dilation_w == 16'd1) &&
                                (c_q.kernel_w > 16'd1) && (c_q.kernel_w <= 16'd16) &&
                                (c_q.group_c == 16'd3) && (c_q.input_c == 16'd3);
        group_c_2x_q         <= {c_q.group_c, 1'b0};
        dil_x_2x_bytes_q     <= {dil_x_bytes_q[30:0], 1'b0};
        dil_y_2x_bytes_q     <= {dil_y_bytes_q[30:0], 1'b0};
        kx_wrap_plus_dx_q    <= (dil_y_bytes_q - kx_wrap_bytes_q) + dil_x_bytes_q;
        tap1_ky_q            <= (c_q.kernel_w == 16'd1) ? 16'd1 : 16'd0;
        tap1_kx_q            <= (c_q.kernel_w == 16'd1) ? 16'd0 : 16'd1;
        tap1_kx_last_q       <= (c_q.kernel_w <= 16'd2);
        tap1_dy_q            <= (c_q.kernel_w == 16'd1) ? $signed({2'b00, c_q.dilation_h}) : 18'sd0;
        tap1_dx_q            <= (c_q.kernel_w == 16'd1) ? 18'sd0 : $signed({2'b00, c_q.dilation_w});
        tap1_pix_off_q       <= (c_q.kernel_w == 16'd1) ? dil_y_bytes_q : dil_x_bytes_q;
        output_w_m1_q        <= c_q.output_w - 16'd1;
        group_c_hi_nz_q      <= (|c_q.group_c[15:4]);
        in_h_plus_pad_top_q  <= $signed({3'b000, c_q.input_h}) + $signed({3'b000, c_q.pad_top});
        in_w_plus_pad_left_q <= $signed({3'b000, c_q.input_w}) + $signed({3'b000, c_q.pad_left});
        if (cfg_basic_ok_q && !cfg_end_addr_33[32]) begin
        end else begin
        end
      end

      ST_DIV_P: begin
        if (div_done) begin
          saved_p0_oy_q <= div_quot[15:0];
          saved_p0_ox_q <= div_rem;
          if (need_div_q_q) begin
            div_dividend <= saved_q0_idx_q;
            div_divisor  <= c_q.group_c;
          end else begin
          end
        end
      end

      ST_DIV_Q1: begin
        if (div_done) begin
          saved_q0_ch_q <= div_rem;
          div_dividend  <= div_quot;
          div_divisor   <= c_q.kernel_w;
        end
      end

      ST_DIV_Q2: begin
        if (div_done) begin
          saved_q0_ky_q <= div_quot[15:0];
          saved_q0_kx_q <= div_rem;
        end
      end

      ST_INIT_A: begin
        // Stage M0 -> M1
        if (mul_issuing_q) begin
          sh_mul_a_q <= sh_mul_a_c;
          sh_mul_b_q <= sh_mul_b_c;
          if (mul_step_q == 4'd3) begin
            if (need_div_q_q) begin
            end else begin
            end
          end else if (mul_step_q == 4'd7) begin
          end else begin
          end
        end else begin
        end

        // Stage M1 -> M2
        if (mul_v1_q) begin
          sh_mul_p_q <= 49'(sh_mul_a_q) * 49'(sh_mul_b_q);
        end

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
          cur_dx_q           <= cur_dx_other_k;
          cur_in_y_q         <= saved_p0_iy_q + saved_q0_dy_q;
          cur_in_x_q         <= saved_p0_ix_q + saved_q0_dx_q;
          begin
            logic signed [18:0] init_a_xr;
            init_a_xr          = saved_p0_ix_rem_q + $signed(~{saved_q0_dx_q[17], saved_q0_dx_q});
            cur_y_rem_m1_q     <= saved_p0_iy_rem_q + $signed(~{saved_q0_dy_q[17], saved_q0_dy_q});
            cur_x_rem_m1_q     <= init_a_xr;
            cur_x_rem_hi_nz_q  <= (|init_a_xr[17:3]);
            cur_kx_rem_m1_q    <= kernel_w_m1_q[3:0] - saved_q0_kx_q[3:0];
          end
          cur_q_off_q        <= cur_q_off_other_k;
                cur_q_pix_off_q    <= cur_q_pix_off_other_k;
          

          cur_row_q           <= '0;
          cur_col_q           <= '0;
          cur_cols_rem_tile_q <= t_cols_q;
          cur_cols_rem_act_q  <= t_active_cols_q;
        end
      end

      ST_STREAM: begin
        if (s0_can_advance) begin
          // 寄存到 Stage 1（仅 DDR 缓存路径使用，Local-SRAM 直通路径已由 S0 直接发射）
          if (!sp_fast_en_q) begin
            s1_slot_q      <= t_slot_q;
            s1_row_q       <= cur_row_q[CW-1:0];
            s1_col_q       <= cur_col_q[CW-1:0];
            s1_mask_q      <= s0_beat_mask;
            s1_is_pad_q    <= s0_is_pad;
            s1_last_q      <= s0_tile_last;
            s1_byte_addr_q <= s0_byte_addr;
            s1_byte_off_q  <= s0_byte_off;
          end

          if (s0_row_done) begin
            // 在第 0 行末尾缓存 q_next（下一顺序 q tile 0 气泡直达）
            if ((cur_row_q == '0) && t_qn_valid_q) begin
              saved_qn_idx_q          <= t_qn_idx_q;
              saved_qn_ky_q           <= nxt_ky;
              saved_qn_kx_q           <= nxt_kx;
              saved_qn_kx_last_q      <= nxt_kx_last;
              saved_qn_ch_rem_q       <= nxt_ch_rem;
              saved_qn_ch_rem_hi_nz_q <= nxt_ch_rem_hi_nz;
              saved_qn_dy_q           <= nxt_dy;
              saved_qn_dx_q           <= nxt_dx;
              saved_qn_off_q          <= nxt_q_off;
              saved_qn_pix_off_q      <= pack_c1_en_q ? nxt_q_off_k : nxt_q_pix_off_k;
            end

            if (s0_tile_last) begin
              // 在最后一行末尾缓存 p_next（下一顺序 p tile 0 气泡直达）
              if (t_pn_valid_q) begin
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
              if (b2b_hit_ok) begin
                saved_p0_idx_q  <= tq_head.p0;
                saved_q0_idx_q  <= tq_head.q0;
                if (hit_qt1) begin
                  saved_qt1_idx_q          <= saved_qt2_idx_q;
                  saved_qt1_ky_q           <= saved_qt2_ky_q;
                  saved_qt1_kx_q           <= saved_qt2_kx_q;
                  saved_qt1_kx_last_q      <= saved_qt2_kx_last_q;
                  saved_qt1_ch_rem_q       <= saved_qt2_ch_rem_q;
                  saved_qt1_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q;
                  saved_qt1_dy_q           <= saved_qt2_dy_q;
                  saved_qt1_dx_q           <= saved_qt2_dx_q;
                  saved_qt1_off_q          <= saved_qt2_off_q;
                  saved_qt1_pix_off_q      <= saved_qt2_pix_off_q;
                end else begin
                end
                t_rows_q        <= tq_head.rows;
                t_rows_m1_q     <= tq_head.rows - RW'(1);
                t_cols_q        <= tile_cols_eff;
                t_active_cols_q <= tile_active_cols_c;
                t_slot_q        <= tq_head.slot;
                t_narrow_q      <= tq_head.narrow;
                t_qn_idx_q      <= tq_head.q0 + {{(32-RW){1'b0}}, tile_cols_eff};
                t_pn_idx_q      <= tile_p_end_32;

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
                  saved_p0_oy_q      <= saved_pn_oy_q;      cur_oy_q     <= saved_pn_oy_q;
                  saved_p0_ox_q      <= saved_pn_ox_q;      cur_ox_q     <= saved_pn_ox_q;
                  saved_p0_ox_last_q <= saved_pn_ox_last_q; cur_ox_last_q <= saved_pn_ox_last_q;
                  saved_p0_iy_q      <= saved_pn_iy_q;      cur_iy_q     <= saved_pn_iy_q;
                  saved_p0_ix_q      <= saved_pn_ix_q;      cur_ix_q     <= saved_pn_ix_q;
                  saved_p0_iy_rem_q  <= saved_pn_iy_rem_q;  cur_iy_rem_q <= saved_pn_iy_rem_q;
                  saved_p0_ix_rem_q  <= saved_pn_ix_rem_q;  cur_ix_rem_q <= saved_pn_ix_rem_q;
                  saved_p0_addr_q    <= saved_pn_addr_q;    cur_p_addr_q <= saved_pn_addr_q;
                end else begin
                  saved_p0_oy_q      <= 16'd0;                          cur_oy_q     <= 16'd0;
                  saved_p0_ox_q      <= 16'd0;                          cur_ox_q     <= 16'd0;
                  saved_p0_ox_last_q <= (output_w_m1_q == 16'd0);       cur_ox_last_q <= (output_w_m1_q == 16'd0);
                  saved_p0_iy_q      <= -$signed({2'b00, c_q.pad_top}); cur_iy_q     <= -$signed({2'b00, c_q.pad_top});
                  saved_p0_ix_q      <= -$signed({2'b00, c_q.pad_left});cur_ix_q     <= -$signed({2'b00, c_q.pad_left});
                  saved_p0_iy_rem_q  <= in_h_plus_pad_top_q;            cur_iy_rem_q <= in_h_plus_pad_top_q;
                  saved_p0_ix_rem_q  <= in_w_plus_pad_left_q;           cur_ix_rem_q <= in_w_plus_pad_left_q;
                  saved_p0_addr_q    <= base_pad_addr_q;                cur_p_addr_q <= base_pad_addr_q;
                end

                if (hit_q0) begin
                  cur_ky_q           <= saved_q0_ky_q; cur_kx_q <= saved_q0_kx_q; cur_kx_last_q <= saved_q0_kx_last_q;
                  cur_ch_rem_q       <= saved_q0_ch_rem_q;
                  cur_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
                  cur_dy_q           <= saved_q0_dy_q;
                end else if (hit_qn) begin
                  saved_q0_ky_q           <= saved_qn_ky_q;           cur_ky_q           <= saved_qn_ky_q;
                  saved_q0_kx_q           <= saved_qn_kx_q;           cur_kx_q           <= saved_qn_kx_q;
                  saved_q0_kx_last_q      <= saved_qn_kx_last_q;      cur_kx_last_q      <= saved_qn_kx_last_q;
                  saved_q0_ch_rem_q       <= saved_qn_ch_rem_q;       cur_ch_rem_q       <= saved_qn_ch_rem_q;
                  saved_q0_ch_rem_hi_nz_q <= saved_qn_ch_rem_hi_nz_q; cur_ch_rem_hi_nz_q <= saved_qn_ch_rem_hi_nz_q;
                  saved_q0_dy_q           <= saved_qn_dy_q;           cur_dy_q           <= saved_qn_dy_q;
                  saved_q0_dx_q           <= saved_qn_dx_q;
                  saved_q0_off_q          <= saved_qn_off_q;
                  saved_q0_pix_off_q      <= saved_qn_pix_off_q;      
                end else if (hit_qt1) begin
                  saved_q0_ky_q           <= saved_qt1_ky_q;           cur_ky_q           <= saved_qt1_ky_q;
                  saved_q0_kx_q           <= saved_qt1_kx_q;           cur_kx_q           <= saved_qt1_kx_q;
                  saved_q0_kx_last_q      <= saved_qt1_kx_last_q;      cur_kx_last_q      <= saved_qt1_kx_last_q;
                  saved_q0_ch_rem_q       <= saved_qt1_ch_rem_q;       cur_ch_rem_q       <= saved_qt1_ch_rem_q;
                  saved_q0_ch_rem_hi_nz_q <= saved_qt1_ch_rem_hi_nz_q; cur_ch_rem_hi_nz_q <= saved_qt1_ch_rem_hi_nz_q;
                  saved_q0_dy_q           <= saved_qt1_dy_q;           cur_dy_q           <= saved_qt1_dy_q;
                  saved_q0_dx_q           <= saved_qt1_dx_q;           cur_dx_q           <= saved_qt1_dx_q;
                  saved_q0_off_q          <= saved_qt1_off_q;
                  saved_q0_pix_off_q      <= saved_qt1_pix_off_q;      
                end else if (hit_qt2) begin
                  saved_q0_ky_q           <= saved_qt2_ky_q;           cur_ky_q           <= saved_qt2_ky_q;
                  saved_q0_kx_q           <= saved_qt2_kx_q;           cur_kx_q           <= saved_qt2_kx_q;
                  saved_q0_kx_last_q      <= saved_qt2_kx_last_q;      cur_kx_last_q      <= saved_qt2_kx_last_q;
                  saved_q0_ch_rem_q       <= saved_qt2_ch_rem_q;       cur_ch_rem_q       <= saved_qt2_ch_rem_q;
                  saved_q0_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q; cur_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q;
                  saved_q0_dy_q           <= saved_qt2_dy_q;           cur_dy_q           <= saved_qt2_dy_q;
                  saved_q0_dx_q           <= saved_qt2_dx_q;           cur_dx_q           <= saved_qt2_dx_q;
                  saved_q0_off_q          <= saved_qt2_off_q;
                  saved_q0_pix_off_q      <= saved_qt2_pix_off_q;      
                end else if (hit_qf) begin
                  saved_q0_ky_q           <= saved_qf_ky_q;           cur_ky_q           <= saved_qf_ky_q;
                  saved_q0_kx_q           <= saved_qf_kx_q;           cur_kx_q           <= saved_qf_kx_q;
                  saved_q0_kx_last_q      <= saved_qf_kx_last_q;      cur_kx_last_q      <= saved_qf_kx_last_q;
                  saved_q0_ch_rem_q       <= saved_qf_ch_rem_q;       cur_ch_rem_q       <= saved_qf_ch_rem_q;
                  saved_q0_ch_rem_hi_nz_q <= saved_qf_ch_rem_hi_nz_q; cur_ch_rem_hi_nz_q <= saved_qf_ch_rem_hi_nz_q;
                  saved_q0_dy_q           <= saved_qf_dy_q;           cur_dy_q           <= saved_qf_dy_q;
                  saved_q0_dx_q           <= saved_qf_dx_q;
                  saved_q0_off_q          <= saved_qf_off_q;
                  saved_q0_pix_off_q      <= saved_qf_pix_off_q;      
                end else if (hit_qrow) begin
                  saved_q0_ky_q           <= saved_qrow_ky_q;           cur_ky_q           <= saved_qrow_ky_q;
                  saved_q0_kx_q           <= saved_qrow_kx_q;           cur_kx_q           <= saved_qrow_kx_q;
                  saved_q0_kx_last_q      <= saved_qrow_kx_last_q;      cur_kx_last_q      <= saved_qrow_kx_last_q;
                  saved_q0_ch_rem_q       <= saved_qrow_ch_rem_q;       cur_ch_rem_q       <= saved_qrow_ch_rem_q;
                  saved_q0_ch_rem_hi_nz_q <= saved_qrow_ch_rem_hi_nz_q; cur_ch_rem_hi_nz_q <= saved_qrow_ch_rem_hi_nz_q;
                  saved_q0_dy_q           <= saved_qrow_dy_q;           cur_dy_q           <= saved_qrow_dy_q;
                  saved_q0_dx_q           <= saved_qrow_dx_q;           cur_dx_q           <= saved_qrow_dx_q;
                  saved_q0_off_q          <= saved_qrow_off_q;
                  saved_q0_pix_off_q      <= saved_qrow_pix_off_q;      
                end else if (hit_q_tap0) begin
                  saved_q0_ky_q           <= 16'd0;                      cur_ky_q           <= 16'd0;
                  saved_q0_kx_q           <= 16'd0;                      cur_kx_q           <= 16'd0;
                  saved_q0_kx_last_q      <= kernel_w_eq1_q;             cur_kx_last_q      <= kernel_w_eq1_q;
                  saved_q0_ch_rem_q       <= tq_head_q.tap01_ch_rem;       cur_ch_rem_q       <= tq_head_q.tap01_ch_rem;
                  saved_q0_ch_rem_hi_nz_q <= tq_head_q.tap01_ch_rem_hi_nz; cur_ch_rem_hi_nz_q <= tq_head_q.tap01_ch_rem_hi_nz;
                  saved_q0_dy_q           <= 18'sd0;                     cur_dy_q           <= 18'sd0;
                  saved_q0_dx_q           <= 18'sd0;
                  saved_q0_off_q          <= tq_head_q.tap01_off;
                  saved_q0_pix_off_q      <= 32'd0;                    end else begin
                  saved_q0_ky_q           <= tap1_ky_q;                  cur_ky_q           <= tap1_ky_q;
                  saved_q0_kx_q           <= tap1_kx_q;                  cur_kx_q           <= tap1_kx_q;
                  saved_q0_kx_last_q      <= tap1_kx_last_q;             cur_kx_last_q      <= tap1_kx_last_q;
                  saved_q0_ch_rem_q       <= tq_head_q.tap01_ch_rem;       cur_ch_rem_q       <= tq_head_q.tap01_ch_rem;
                  saved_q0_ch_rem_hi_nz_q <= tq_head_q.tap01_ch_rem_hi_nz; cur_ch_rem_hi_nz_q <= tq_head_q.tap01_ch_rem_hi_nz;
                  saved_q0_dy_q           <= tap1_dy_q;                  cur_dy_q           <= tap1_dy_q;
                  saved_q0_dx_q           <= tap1_dx_q;
                  saved_q0_off_q          <= tq_head_q.tap01_off;
                  saved_q0_pix_off_q      <= tap1_pix_off_q;             
                end
                cur_dx_q       <= cur_dx_other_k;
                cur_q_off_q    <= cur_q_off_other_k;
                  cur_q_pix_off_q <= cur_q_pix_off_other_k;
                cur_in_y_q     <= idle_init_in_y;
                cur_in_x_q     <= idle_init_in_x;
                cur_y_rem_m1_q    <= idle_init_y_rem_m1;
                cur_x_rem_m1_q    <= idle_init_x_rem_m1;
                cur_x_rem_hi_nz_q <= idle_init_x_rem_hi_nz;
                cur_kx_rem_m1_q   <= idle_kx_rem_m1_k;
              end else begin
              end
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
              cur_dx_q            <= cur_dx_other_k;
              cur_in_y_q          <= nxt_row_in_y;
              cur_in_x_q          <= nxt_row_in_x;
              cur_y_rem_m1_q      <= nxt_row_y_rem_m1;
              cur_x_rem_m1_q      <= nxt_row_x_rem_m1;
              cur_x_rem_hi_nz_q   <= (|nxt_row_x_rem_m1[17:3]);
              cur_kx_rem_m1_q     <= kernel_w_m1_q[3:0] - saved_q0_kx_q[3:0];
              cur_q_off_q         <= cur_q_off_other_k;
              cur_q_pix_off_q     <= cur_q_pix_off_other_k;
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
            cur_x_rem_hi_nz_q  <= nxt_x_rem_hi_nz_c;
            cur_kx_rem_m1_q    <= nxt_kx_rem_m1;
            cur_q_off_q        <= nxt_q_off_k;
            cur_q_pix_off_q    <= nxt_q_pix_off_k;
          end
        end
      end

    endcase
  end
endmodule

`default_nettype wire
