// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// ============================================================================
// 模块名称: conv_im2col_frontend
// 功能概述: 卷积隐式 Im2Col 前端顶层（高吞吐双级流水步进器 + 紧凑低延迟缓存引擎）。
//           - Stage 0（坐标生成与 1-tile 连续性预判）：维护 (oy, ox, ky, kx, ch_rem) 与
//             可分离的 p/q 1-tile 连续性缓存（saved_p0/pn/0 与 saved_q0/qn/qt1/qt2/qf/qrow/tap0/tap1），
//             顺序 tile 与 q 步进 0 气泡，随机跳跃复用 1 个共享 Radix-4 串行除模单元。
//           - 共享非级联双 16x17 DSP48E1 + 寄存合并乘法流水（切断 PCIN 级联关键路径），
//             并复用单一 32-bit 配置/初始化加减器。
//           - 预寄存低位字节偏移 cur_byte_off_q[OFF_W-1:0] 与 4-bit 借位快速判定
//             cur_x_rem_hi_nz_q，彻底切断 cur_q_off_q -> cur_x_rem_hi_nz_q 长组合链。
//           - Stage 1（地址/边界/跨字切分寄存级）：寄存 (in_y, in_x, oob, byte_addr)
//             并解耦推送至 4 项元数据 FIFO 与流水缓存。
//           - Stage 2（流式对齐打包器）：单份紧凑 conv_stream_formatter，缓存命中时
//             维持 1 beat/cycle 满吞吐。
// 时钟复位: 单时钟域 clk，异步低有效复位 rst_n。
// 综合说明: 100% ASIC-First 可综合 SystemVerilog，全部端口显式声明 wire。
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
    ST_CFG4    = 4'd4,
    ST_DIV_P   = 4'd5,
    ST_DIV_Q1  = 4'd6,
    ST_DIV_Q2  = 4'd7,
    ST_INIT_A  = 4'd8,
    ST_STREAM  = 4'd9,
    ST_CFG5    = 4'd10
  } st_t;

  st_t st_q;

  conv_cfg_t   c_q;
  logic        cfg_valid_q;
  logic        error_q;
  logic        tile_done_q;
  logic        tile_error_q;
  logic        stream_err_q;

  // 预计算步长与张量边界（流式运行零乘法）
  logic [31:0] pos_count_q;       // output_h * output_w
  logic [31:0] red_len_q;         // kernel_h * kernel_w * group_c（step 1..3 兼存 kernel_w*group_c）
  logic [31:0] stride_x_bytes_q;  // stride_w * pix_bytes
  logic [31:0] dil_x_wrap_q;      // dil_x_bytes - group_c_bytes
  logic [26:0] dil_x_wrap_hi_p1_q, dil_x_wrap_hi_p2_q;
  logic [31:0] ox_wrap_bytes_q;   // stride_y_bytes - (output_w - 1) * stride_x_bytes
  logic [31:0] kx_wrap_bytes_q;   // dil_y_bytes - (kernel_w - 1) * dil_x_bytes（相对于 ch=0 的像素基址）
  logic [26:0] kx_wrap_hi_p1_q, kx_wrap_hi_p2_q;
  logic [31:0] dil_x_2x_bytes_q;  // 2 * dil_x_bytes（qt2 快速步进）
  logic [31:0] dil_y_2x_bytes_q;  // 2 * dil_y_bytes（kernel_w==1 时 qt2 快速步进）
  logic [31:0] kx_wrap_plus_dx_q; // (dil_y_bytes - (kernel_w - 1) * dil_x_bytes) + dil_x_bytes
  logic [31:0] tap1_pix_off_q;    // tap 1 像素基址偏移（kernel_w==1 ? dil_y_bytes : dil_x_bytes）
  // 8x32 1W2R 配置常量阵列（槽 0:row_bytes, 1:stride_y_bytes, 2:dil_x_bytes, 3:dil_y_bytes, 4:base_pad_addr, 5:cache_cfg_bytes）
  logic [31:0] cfg_mem_q [8];
  logic [31:0] cfg_base_pad_q;
  logic [2:0]  cfg_mem_ra, cfg_mem_rb, cfg_mem_wa;
  logic        cfg_mem_we;
  logic [31:0] cfg_mem_wd;
  wire  [31:0] cfg_mem_rda = cfg_mem_q[cfg_mem_ra];
  wire  [31:0] cfg_mem_rdb = cfg_mem_q[cfg_mem_rb];

  // 预寄存边界常量
  logic [15:0] kernel_w_m1_q;     // kernel_w - 1
  logic [15:0] kernel_w_m2_q;     // kernel_w - 2
  logic [15:0] output_w_m1_q;     // output_w - 1
  logic [15:0] input_w_m1_q;      // input_w - 1
  logic        group_c_hi_nz_q;   // |group_c[15:4]
  logic        kernel_w_eq1_q;    // kernel_w == 1
  logic        tap1_kx_last_q;    // kernel_w <= 2
  logic        pack_c1_en_q;
  logic        pack_c3_en_q;

  wire [16:0] pix_bytes_w       = c_q.input_s16 ? {c_q.input_c, 1'b0}      : {1'b0, c_q.input_c};
  wire [16:0] group_off_bytes_w = c_q.input_s16 ? {c_q.group_offset, 1'b0} : {1'b0, c_q.group_offset};
  wire [16:0]        group_c_bytes_w = c_q.input_s16 ? {c_q.group_c, 1'b0} : {1'b0, c_q.group_c};
  wire [16:0]        group_c_2x_w    = {c_q.group_c, 1'b0};
  wire [15:0]        tap1_kx_w       = kernel_w_eq1_q ? 16'd0 : 16'd1;
  wire signed [17:0] tap1_dy_w       = kernel_w_eq1_q ? $signed({2'b00, c_q.dilation_h}) : 18'sd0;
  wire signed [17:0] tap1_dx_w       = kernel_w_eq1_q ? 18'sd0 : $signed({2'b00, c_q.dilation_w});

  logic        cfg_basic_ok_q;
  logic [3:0]  mul_step_q;
  logic        mul_issuing_q;
  logic        mul_v1_q;
  logic [3:0]  mul_s1_q;
  logic        mul_v2_q;
  logic [3:0]  mul_s2_q;
  logic        mul_v3_q;
  logic [3:0]  mul_s3_q;

  // 缓存配置脉冲（cfg_mem_q[5] 在 step 1..7 期间兼存 input_h*input_w）
  logic        cache_cfg_valid_q;
  logic        sp_fast_en_q;

  // --------------------------------------------------------------------------
  // 2. 当前 Tile 描述符与 1-Tile 可分离 p/q 连续性缓存（saved_p0/pn 与 saved_q0/qn）
  // --------------------------------------------------------------------------
  logic [RW-1:0]     t_rows_q;
  logic [RW-1:0]     t_rows_m1_q;       // tile_rows - 1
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

  // 1-tile 连续性快照（支持 p0/p_next/0 与 q0/q_next/tap0 0 气泡直达）
  logic               saved_p0_v_q, saved_pn_v_q;
  logic [31:0]        saved_p0_idx_q, saved_pn_idx_q;
  logic [15:0]        saved_p0_oy_q, saved_p0_ox_q, saved_pn_ox_q;
  logic               saved_p0_ox_last_q, saved_pn_ox_last_q;
  logic signed [17:0] saved_p0_iy_q, saved_p0_ix_q, saved_pn_iy_q, saved_pn_ix_q;
  logic [31:0]        saved_p0_addr_q, saved_pn_addr_q;

  logic               saved_q0_v_q, saved_qn_v_q;
  logic [31:0]        saved_q0_idx_q, saved_qn_idx_q;
  logic [15:0]        saved_q0_ky_q, saved_q0_kx_q, saved_q0_ch_q;
  logic [15:0]        saved_qn_kx_q;
  logic               saved_q0_kx_last_q, saved_qn_kx_last_q;
  logic [15:0]        saved_q0_ch_rem_q, saved_qn_ch_rem_q;
  logic               saved_q0_ch_rem_hi_nz_q, saved_qn_ch_rem_hi_nz_q;
  logic signed [17:0] saved_q0_dy_q, saved_q0_dx_q, saved_qn_dy_q, saved_qn_dx_q;
  logic [31:0]        saved_q0_off_q, saved_qn_off_q;

  // DWConv/Conv/Pool 完整跨 tap / 首 tap / 行首 tap 连续性缓存（+1/+2*group_c、qf、qrow）
  logic               saved_qt1_v_q, saved_qt2_v_q, saved_qf_v_q, saved_qrow_v_q;
  logic [31:0]        saved_qt1_idx_q, saved_qt2_idx_q, saved_qf_idx_q, saved_qrow_idx_q;
  logic [15:0]        saved_qt1_kx_q, saved_qt2_kx_q, saved_qf_kx_q, saved_qrow_kx_q;
  logic               saved_qt1_kx_last_q, saved_qt2_kx_last_q, saved_qf_kx_last_q, saved_qrow_kx_last_q;
  logic [15:0]        saved_qt1_ch_rem_q, saved_qt2_ch_rem_q, saved_qf_ch_rem_q, saved_qrow_ch_rem_q;
  logic               saved_qt1_ch_rem_hi_nz_q, saved_qt2_ch_rem_hi_nz_q, saved_qf_ch_rem_hi_nz_q, saved_qrow_ch_rem_hi_nz_q;
  logic signed [17:0] saved_qt1_dy_q, saved_qt1_dx_q, saved_qt2_dy_q, saved_qt2_dx_q;
  logic signed [17:0] saved_qf_dy_q, saved_qf_dx_q, saved_qrow_dy_q, saved_qrow_dx_q;
  logic [31:0]        saved_qt1_off_q, saved_qt2_off_q, saved_qf_off_q, saved_qrow_off_q;
  logic               qt_pend_q;
  logic               t_new_p_q;

  // 共享 4 级流水非级联 32x17 -> 49-bit 乘法器：
  // M0 输入寄存 -> M1a 独立高低 16x17 乘法寄存（无 PCIN 级联） -> M1b 33-bit 合并加法寄存 -> M2 提交
  logic [31:0] sh_mul_a_c, sh_mul_a_q;
  logic [16:0] sh_mul_b_c, sh_mul_b_q;
  logic [32:0] sh_mul_lo_q;
  logic [32:0] sh_mul_hi_q;
  logic [48:0] sh_mul_p_q;

  // cfg_mem_q 读地址译码：Port A 服务乘法器与 u_cache.cfg_bytes，Port B 服务加减器与 base_pad_addr
  always_comb begin
    cfg_mem_ra = 3'd5; // ST_CFG4 / ST_IDLE 默认读 cache_cfg_bytes
    if (st_q == ST_CFG1) begin
      unique case (mul_step_q)
        4'd7:             cfg_mem_ra = 3'd5; // cache_cfg_bytes
        4'd11:            cfg_mem_ra = 3'd2; // dil_x_bytes
        default:          cfg_mem_ra = 3'd0; // row_bytes (steps 8, 9, 12)
      endcase
    end else if (st_q == ST_INIT_A) begin
      unique case (mul_step_q)
        4'd2:             cfg_mem_ra = 3'd1; // stride_y_bytes
        4'd6:             cfg_mem_ra = 3'd3; // dil_y_bytes
        default:          cfg_mem_ra = 3'd2; // dil_x_bytes (step 7)
      endcase
    end

    cfg_mem_rb = 3'd4; // ST_INIT_A / ST_IDLE / ST_STREAM 默认读 base_pad_addr
    if (st_q == ST_CFG1) begin
      unique case (mul_s3_q)
        4'd5:    cfg_mem_rb = 3'd2; // dil_x_bytes
        4'd8:    cfg_mem_rb = 3'd5; // cache_cfg_bytes (overflow check)
        4'd10:   cfg_mem_rb = 3'd1; // stride_y_bytes
        4'd11:   cfg_mem_rb = 3'd3; // dil_y_bytes
        default: cfg_mem_rb = 3'd4; // base_pad_addr (steps 12, 13)
      endcase
    end else if (st_q == ST_CFG4) begin
      cfg_mem_rb = 3'd2; // dil_x_bytes（用于计算 kx_wrap_plus_dx_q）
    end
  end

  always_comb begin
    sh_mul_a_c = 32'd0;
    sh_mul_b_c = 17'd0;
    if (st_q == ST_CFG1) begin
      // 步骤 0..5 全为独立操作数，步骤 6..13 均与前驱间隔 >= 6 拍（4 级流水 0 气泡）
      unique case (mul_step_q)
        4'd0:    begin sh_mul_a_c = {16'd0, c_q.kernel_w};   sh_mul_b_c = {1'b0, c_q.group_c}; end
        4'd1:    begin sh_mul_a_c = {16'd0, c_q.input_h};    sh_mul_b_c = {1'b0, c_q.input_w}; end
        4'd2:    begin sh_mul_a_c = {16'd0, c_q.input_w};    sh_mul_b_c = pix_bytes_w; end
        4'd3:    begin sh_mul_a_c = {16'd0, c_q.stride_w};   sh_mul_b_c = pix_bytes_w; end
        4'd4:    begin sh_mul_a_c = {16'd0, c_q.dilation_w}; sh_mul_b_c = pix_bytes_w; end
        4'd5:    begin sh_mul_a_c = {16'd0, c_q.output_h};   sh_mul_b_c = {1'b0, c_q.output_w}; end
        4'd6:    begin sh_mul_a_c = red_len_q;               sh_mul_b_c = {1'b0, c_q.kernel_h}; end
        4'd7:    begin sh_mul_a_c = cfg_mem_rda;             sh_mul_b_c = pix_bytes_w; end
        4'd8:    begin sh_mul_a_c = cfg_mem_rda;             sh_mul_b_c = {1'b0, c_q.stride_h}; end
        4'd9:    begin sh_mul_a_c = cfg_mem_rda;             sh_mul_b_c = {1'b0, c_q.dilation_h}; end
        4'd10:   begin sh_mul_a_c = stride_x_bytes_q;        sh_mul_b_c = {1'b0, output_w_m1_q}; end
        4'd11:   begin sh_mul_a_c = cfg_mem_rda;             sh_mul_b_c = {1'b0, kernel_w_m1_q}; end
        4'd12:   begin sh_mul_a_c = cfg_mem_rda;             sh_mul_b_c = {1'b0, c_q.pad_top}; end
        default: begin sh_mul_a_c = {15'd0, pix_bytes_w};    sh_mul_b_c = {1'b0, c_q.pad_left}; end
      endcase
    end else if (st_q == ST_INIT_A) begin
      unique case (mul_step_q)
        4'd0:    begin sh_mul_a_c = {16'd0, saved_p0_oy_q};  sh_mul_b_c = {1'b0, c_q.stride_h}; end
        4'd1:    begin sh_mul_a_c = {16'd0, saved_p0_ox_q};  sh_mul_b_c = {1'b0, c_q.stride_w}; end
        4'd2:    begin sh_mul_a_c = cfg_mem_rda;             sh_mul_b_c = {1'b0, saved_p0_oy_q}; end
        4'd3:    begin sh_mul_a_c = stride_x_bytes_q;        sh_mul_b_c = {1'b0, saved_p0_ox_q}; end
        4'd4:    begin sh_mul_a_c = {16'd0, saved_q0_ky_q};  sh_mul_b_c = {1'b0, c_q.dilation_h}; end
        4'd5:    begin sh_mul_a_c = {16'd0, saved_q0_kx_q};  sh_mul_b_c = {1'b0, c_q.dilation_w}; end
        4'd6:    begin sh_mul_a_c = cfg_mem_rda;             sh_mul_b_c = {1'b0, saved_q0_ky_q}; end
        default: begin sh_mul_a_c = cfg_mem_rda;             sh_mul_b_c = {1'b0, saved_q0_kx_q}; end
      endcase
    end
  end

  // 共享单条进位链 33-bit 配置/初始化/Tile 终点加减器（服务 ST_CFG1、ST_CFG4、ST_INIT_A、ST_IDLE/ST_STREAM）
  wire [31:0] init_ch_bytes = c_q.input_s16 ? {15'd0, saved_q0_ch_q, 1'b0} : {16'd0, saved_q0_ch_q};
  logic [31:0] setup_add_a;
  logic [31:0] setup_add_b;
  logic        setup_add_sub;
  wire  [32:0] setup_addsub_res33 = {1'b0, setup_add_a} +
                                    {1'b0, (setup_add_sub ? ~setup_add_b : setup_add_b)} +
                                    {32'd0, setup_add_sub};
  wire  [31:0] setup_addsub_res   = setup_addsub_res33[31:0];

  // cfg_mem_q 写使能与写数据译码
  always_comb begin
    cfg_mem_we = 1'b0;
    cfg_mem_wa = 3'd0;
    cfg_mem_wd = sh_mul_p_q[31:0];
    if ((st_q == ST_CFG1) && mul_v3_q) begin
      case (mul_s3_q)
        4'd1, 4'd7:         begin cfg_mem_we = 1'b1; cfg_mem_wa = 3'd5; cfg_mem_wd = sh_mul_p_q[31:0]; end
        4'd2:               begin cfg_mem_we = 1'b1; cfg_mem_wa = 3'd0; cfg_mem_wd = sh_mul_p_q[31:0]; end
        4'd4:               begin cfg_mem_we = 1'b1; cfg_mem_wa = 3'd2; cfg_mem_wd = sh_mul_p_q[31:0]; end
        4'd8:               begin cfg_mem_we = 1'b1; cfg_mem_wa = 3'd1; cfg_mem_wd = sh_mul_p_q[31:0]; end
        4'd9:               begin cfg_mem_we = 1'b1; cfg_mem_wa = 3'd3; cfg_mem_wd = sh_mul_p_q[31:0]; end
        default: ;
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
  logic [15:0]        cur_ox_q;
  logic               cur_ox_last_q;
  logic signed [17:0] cur_iy_q, cur_ix_q;
  logic signed [17:0] cur_in_y_q, cur_in_x_q;
  logic signed [18:0] cur_x_rem_m1_q;
  logic [31:0]        cur_p_addr_q;
  logic [OFF_W-1:0]   cur_byte_off_q;      // 预寄存 (cur_p_addr_q + cur_q_off_q)[OFF_W-1:0]

  logic [15:0]        cur_kx_q;
  logic               cur_kx_last_q;
  logic [3:0]         cur_kx_rem_m1_q;
  logic               cur_x_rem_hi_nz_q;
  logic [15:0]        cur_ch_rem_q;        // c_q.group_c - cur_ch_q（恒 >= 1）
  logic               cur_ch_rem_hi_nz_q;  // |cur_ch_rem_q[15:4]
  logic [31:0]        cur_q_off_q;

  // --------------------------------------------------------------------------
  // 4. Stage 1 寄存级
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
    .cfg_bytes        (cfg_mem_rda),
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
  // 7. 4 项解耦元数据 FIFO（Stage 1 -> Stage 2）与 4 项 Local-SRAM 响应 FIFO
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic [SLOT_W-1:0] slot;
    logic [CW-1:0]     row;
    logic [CW-1:0]     col;
    logic [LANES-1:0]  mask;
    logic [OFF_W-1:0]  byte_off;
    logic              is_pad;
    logic              last;
  } beat_meta_t;

  beat_meta_t          meta_fifo_q [META_DEPTH];
  beat_meta_t          meta_head_q;
  logic [META_AW-1:0]  meta_wptr_q;
  logic [META_AW-1:0]  meta_rptr_q;
  logic [META_AW:0]    meta_cnt_q;
  logic                meta_full_q;
  logic                meta_empty_q;
  logic                cache_idle_q;
  wire meta_full  = meta_full_q;
  wire meta_empty = meta_empty_q;
  wire beat_meta_t meta_head = meta_head_q;

  localparam int SP_LANE_W = (BUS_WIDTH >= 128) ? 1 : $clog2(128 / BUS_WIDTH);
  logic                      sp_r1_valid_q;
  logic [SP_LANE_W-1:0]      sp_r1_lane_q;
  logic [BUS_WIDTH-1:0]      sp_rsp_fifo_q [META_DEPTH];
  logic [META_AW-1:0]        sp_rsp_wptr_q;
  logic [META_AW-1:0]        sp_rsp_rptr_q;
  logic [META_AW:0]          sp_rsp_cnt_q;

  logic        s0_is_pad;
  logic [31:0] s0_byte_addr;

  // Local-SRAM 直通路径从 S0 直接发射（复用 s0_byte_addr 低 16 位）
  wire [15:0] sp_s0_addr16 = s0_byte_addr[15:0];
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

  // 4:1 单级 LUT6 展平 sp_r1_lane_q / use_sp_bypass / sp_fast_en_q 三级串联 mux，0 额外周期缩短 RAMB36E1->fe_slot1 路径
  wire sp_rsp_empty      = (sp_rsp_cnt_q == '0);
  wire sp_rsp_valid      = !sp_rsp_empty || sp_r1_valid_q;
  wire data_rsp_valid    = sp_fast_en_q ? sp_rsp_valid : cache_rsp_valid;
  wire data_rsp_error    = sp_fast_en_q ? 1'b0         : cache_rsp_error;
  wire [BUS_WIDTH-1:0] alt_word      = sp_fast_en_q ? sp_rsp_fifo_q[sp_rsp_rptr_q] : cache_rsp_data;
  wire                 use_sp_bypass = sp_fast_en_q && sp_rsp_empty;
  wire [1:0]           rsp_word_sel  = !sp_fast_en_q   ? 2'd0 :
                                       !sp_rsp_empty   ? 2'd1 :
                                       sp_r1_lane_q[0] ? 2'd3 : 2'd2;
  logic [BUS_WIDTH-1:0] data_rsp_word;
  always_comb begin
    if (BUS_WIDTH == 64) begin
      unique case (rsp_word_sel)
        2'd0:    data_rsp_word = cache_rsp_data;
        2'd1:    data_rsp_word = sp_rsp_fifo_q[sp_rsp_rptr_q];
        2'd2:    data_rsp_word = i_sp_fast_rd_data[63:0];
        default: data_rsp_word = i_sp_fast_rd_data[127:64];
      endcase
    end else begin
      data_rsp_word = use_sp_bypass ? sp_r1_word : alt_word;
    end
  end

  // Stage 1 推送至元数据 FIFO
  wire s1_can_issue      = s1_valid_q && !sp_fast_en_q && !meta_full &&
                           (s1_is_pad_q || cache_req_ready);
  assign cache_req_valid = s1_valid_q && !s1_is_pad_q && !sp_fast_en_q && !meta_full;
  assign cache_req_addr  = {s1_byte_addr_q[31:OFF_W], {OFF_W{1'b0}}};

  // Stage 2 消费条件
  wire out_can_pop       = !meta_empty && !stream_err_q && (meta_head.is_pad || data_rsp_valid);
  wire out_err_seen      = !meta_empty && !stream_err_q && !meta_head.is_pad && data_rsp_valid && data_rsp_error;
  wire out_err_pop       = out_err_seen && wr_ready;
  wire out_wr_valid_int  = out_can_pop && !out_err_seen;
  wire out_wr_fire       = out_wr_valid_int && wr_ready;
  wire meta_pop          = out_wr_fire || out_err_pop || (stream_err_q && !meta_empty && (meta_head.is_pad || data_rsp_valid));
  wire data_rsp_pop      = !meta_empty && !meta_head.is_pad && (stream_err_q || wr_ready);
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
  // 8. 配置校验与 2 项寄存 Tile 输入队列
  // --------------------------------------------------------------------------
  logic cfg_dims_nz;
  logic cfg_grp_ok;
  logic cfg_fmt_ok;
  logic cfg_basic_valid;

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
  end

  typedef struct packed {
    logic [31:0]       p0;
    logic [31:0]       q0;
    logic [RW-1:0]     rows;
    logic [RW-1:0]     cols;
    logic [SLOT_W-1:0] slot;
    logic              narrow;
    logic [RW-1:0]     active_cols;
    logic              p_has_more;
    logic              q_has_more;
    logic              desc_ok_geom;
    logic              q_is_tap0;
    logic              q_is_tap1;
    logic [15:0]       tap01_ch_rem;
    logic              tap01_ch_rem_hi_nz;
    logic [31:0]       tap01_off;
  } tile_desc_t;

  tile_desc_t   tq_head_q, tq_next_q;
  logic [1:0]   tq_cnt_q;
  wire          tq_empty    = (tq_cnt_q == 2'd0);
  wire          tq_full     = (tq_cnt_q == 2'd2);
  wire          tq_in_valid = tile_valid && tile_ready;
  wire tile_desc_t tq_head  = tq_head_q;

  logic [RW-1:0] tile_cols_eff;
  logic [RW-1:0] tile_active_cols_c;
  logic [31:0]   tile_p_end_32;
  logic          tile_p_has_more;
  logic          tile_desc_ok;
  tile_desc_t    tq_in_desc;

  always_comb begin
    // ST_IDLE / ST_STREAM 默认计算 tile_p_end_32 = tq_head.p0 + tq_head.rows
    setup_add_a   = tq_head.p0;
    setup_add_b   = {{(32-RW){1'b0}}, tq_head.rows};
    setup_add_sub = 1'b0;
    if (st_q == ST_CFG1) begin
      unique case (mul_s3_q)
        4'd0: begin
          setup_add_a   = c_q.input_base;
          setup_add_b   = {15'd0, group_off_bytes_w};
          setup_add_sub = 1'b0;
        end
        4'd1: begin
          setup_add_a   = {16'd0, c_q.output_w};
          setup_add_b   = 32'd1;
          setup_add_sub = 1'b1;
        end
        4'd2: begin
          setup_add_a   = {16'd0, c_q.kernel_w};
          setup_add_b   = 32'd1;
          setup_add_sub = 1'b1;
        end
        4'd3: begin
          setup_add_a   = {16'd0, c_q.input_w};
          setup_add_b   = 32'd1;
          setup_add_sub = 1'b1;
        end
        4'd5: begin
          setup_add_a   = cfg_mem_rdb; // dil_x_bytes
          setup_add_b   = {15'd0, group_c_bytes_w};
          setup_add_sub = 1'b1;
        end
        4'd8: begin
          setup_add_a   = c_q.input_base;
          setup_add_b   = cfg_mem_rdb; // cache_cfg_bytes
          setup_add_sub = 1'b0;
        end
        4'd10, 4'd11: begin
          setup_add_a   = cfg_mem_rdb; // stride_y_bytes / dil_y_bytes
          setup_add_b   = sh_mul_p_q[31:0];
          setup_add_sub = 1'b1;
        end
        default: begin
          setup_add_a   = cfg_base_pad_q; // base_pad_addr (steps 12, 13)
          setup_add_b   = sh_mul_p_q[31:0];
          setup_add_sub = 1'b1;
        end
      endcase
    end else if (st_q == ST_CFG4) begin
      setup_add_a   = kx_wrap_bytes_q;
      setup_add_b   = {15'd0, group_c_bytes_w};
      setup_add_sub = 1'b1;
    end else if (st_q == ST_INIT_A) begin
      unique case (mul_s3_q)
        4'd0: begin
          setup_add_a   = {16'd0, sh_mul_p_q[15:0]};
          setup_add_b   = {16'd0, c_q.pad_top};
          setup_add_sub = 1'b1;
        end
        4'd1: begin
          setup_add_a   = {16'd0, sh_mul_p_q[15:0]};
          setup_add_b   = {16'd0, c_q.pad_left};
          setup_add_sub = 1'b1;
        end
        4'd4: begin
          setup_add_a   = {16'd0, c_q.group_c};
          setup_add_b   = {16'd0, saved_q0_ch_q};
          setup_add_sub = 1'b1;
        end
        default: begin
          setup_add_a   = (mul_s3_q[2]) ? saved_q0_off_q : saved_p0_addr_q;
          setup_add_b   = sh_mul_p_q[31:0];
          setup_add_sub = 1'b0;
        end
      endcase
    end
  end

  always_comb begin
    logic [RW-1:0] in_cols_eff;
    logic [32:0]   q_rem_33, p_rem_33;
    logic [31:0]   q_rem, p_rem;
    logic          q_rem_hi_nz, p_rem_hi_nz;
    logic          p_ge_rows, p_gt_rows;
    logic          q_in_range, q_rem_ge_cols, q_rem_gt_cols;
    logic [RW-1:0] in_active_cols;
    logic          in_desc_ok_k;
    logic          in_q_is_tap0;
    logic          in_q_is_tap1;
    logic [15:0]   in_tap0_ch_rem;
    logic [15:0]   in_tap1_ch;
    logic [15:0]   in_tap1_ch_rem;
    logic [15:0]   in_tap01_ch_rem;
    logic [31:0]   in_tap0_off;
    logic [31:0]   in_tap1_ch_bytes;
    logic [31:0]   in_tap1_off;

    in_cols_eff    = (tile_cols == '0) ? RW'(SIZE) : tile_cols;

    q_rem_33       = {1'b0, red_len_q} - {1'b0, tile_q0};
    q_rem          = q_rem_33[31:0];
    q_rem_hi_nz    = (|q_rem[31:RW]);
    q_in_range     = !q_rem_33[32] && (q_rem_hi_nz || (q_rem[RW-1:0] != '0));
    q_rem_ge_cols  = q_in_range && (q_rem_hi_nz || (q_rem[RW-1:0] >= in_cols_eff));
    q_rem_gt_cols  = q_in_range && (q_rem_hi_nz || (q_rem[RW-1:0] >  in_cols_eff));
    in_active_cols = q_rem_ge_cols ? in_cols_eff : (q_in_range ? q_rem[RW-1:0] : '0);

    p_rem_33       = {1'b0, pos_count_q} - {1'b0, tile_p0};
    p_rem          = p_rem_33[31:0];
    p_rem_hi_nz    = (|p_rem[31:RW]);
    p_ge_rows      = !p_rem_33[32] && (p_rem_hi_nz || (p_rem[RW-1:0] >= tile_rows));
    p_gt_rows      = !p_rem_33[32] && (p_rem_hi_nz || (p_rem[RW-1:0] >  tile_rows));

    in_q_is_tap0     = (tile_q0[31:16] == 16'd0) && (tile_q0[15:0] < c_q.group_c);
    in_q_is_tap1     = (tile_q0[31:17] == 15'd0) && !in_q_is_tap0 && (tile_q0[16:0] < group_c_2x_w);
    in_tap0_ch_rem   = c_q.group_c - tile_q0[15:0];
    in_tap1_ch       = tile_q0[15:0] - c_q.group_c;
    in_tap1_ch_rem   = c_q.group_c - in_tap1_ch;
    in_tap01_ch_rem  = in_q_is_tap0 ? in_tap0_ch_rem : in_tap1_ch_rem;
    in_tap0_off      = c_q.input_s16 ? {15'd0, tile_q0[15:0], 1'b0} : {16'd0, tile_q0[15:0]};
    in_tap1_ch_bytes = c_q.input_s16 ? {15'd0, in_tap1_ch, 1'b0}    : {16'd0, in_tap1_ch};
    in_tap1_off      = tap1_pix_off_q + in_tap1_ch_bytes;

    in_desc_ok_k = (tile_rows != '0) && (tile_rows <= RW'(SIZE)) &&
                   (tile_cols <= RW'(SIZE)) && q_in_range && p_ge_rows;
    tq_in_desc = tile_desc_t'{
      p0:                 tile_p0,
      q0:                 tile_q0,
      rows:               tile_rows,
      cols:               tile_cols,
      slot:               tile_slot,
      narrow:             tile_narrow,
      active_cols:        in_active_cols,
      p_has_more:         p_gt_rows,
      q_has_more:         q_rem_gt_cols,
      desc_ok_geom:       in_desc_ok_k,
      q_is_tap0:          in_q_is_tap0,
      q_is_tap1:          in_q_is_tap1,
      tap01_ch_rem:       in_tap01_ch_rem,
      tap01_ch_rem_hi_nz: (|in_tap01_ch_rem[15:4]),
      tap01_off:          in_q_is_tap0 ? in_tap0_off : in_tap1_off
    };

    tile_cols_eff      = (tq_head.cols == '0) ? RW'(SIZE) : tq_head.cols;
    tile_active_cols_c = tq_head.active_cols;
    tile_p_end_32      = setup_addsub_res;
    tile_p_has_more    = tq_head.p_has_more;
    tile_desc_ok       = cfg_valid_q && !error_q && tq_head.desc_ok_geom;
  end

  // --------------------------------------------------------------------------
  // 9. Stage 0 步进组合计算（共享加减器与紧凑打包掩码）
  // --------------------------------------------------------------------------
  logic               s0_can_advance;
  logic               s0_past_active;
  logic               s0_oob_coord;
  logic [OFF_W-1:0]   s0_byte_off;
  logic [3:0]         s0_step_cols;
  logic [LANES-1:0]   s0_beat_mask;
  logic               s0_row_done;
  logic               s0_tile_last;

  logic [15:0]        nxt_ch_rem, nxt_kx;
  logic               nxt_kx_last;
  logic [3:0]         nxt_kx_rem_m1;
  logic               nxt_ch_rem_hi_nz;
  logic [31:0]        nxt_q_off;
  logic [RW-1:0]      nxt_col;
  logic [RW-1:0]      nxt_cols_rem_tile;
  logic [RW-1:0]      nxt_cols_rem_act;

  logic [15:0]        nxt_ox;
  logic               nxt_ox_last;
  logic signed [17:0] nxt_ix, nxt_iy;
  logic [31:0]        nxt_p_addr;
  logic signed [17:0] nxt_in_y, nxt_in_x;
  logic signed [17:0] qn_nxt_dx_c, qn_nxt_dy_c;
  logic signed [18:0] nxt_x_rem_m1;
  logic               nxt_x_rem_hi_nz_c;

  assign s0_can_advance = (st_q == ST_STREAM) &&
                          (sp_fast_en_q ? (!meta_full && (s0_is_pad || i_sp_fast_rd_gnt))
                                        : (!s1_valid_q || s1_can_issue));

  // 直接使用预寄存低位字节偏移，0 级组合逻辑送入 m_cap_k
  assign s0_byte_off = cur_byte_off_q;

  wire [LANES-1:0] m_tile_k;
  wire [LANES-1:0] m_max_k;
  wire [LANES-1:0] m_act_max_k;
  wire [LANES-1:0] m_cap_k;
  wire [LANES-1:0] m_ch_k;
  wire [LANES-1:0] m_c1_kx_k;
  wire [LANES-1:0] m_c1_x_k;
  wire [LANES-1:0] m_c3_kx_k;
  wire [LANES-1:0] m_c3_x_k;
  wire [LANES-1:0] m_pack_k;
  wire [LANES-1:0] mask_val_k;

  assign m_tile_k[0]    = 1'b1;
  assign m_max_k[0]     = 1'b1;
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
    assign m_tile_k[l]    = (RW'(l) < cur_cols_rem_tile_q);
    assign m_max_k[l]     = t_narrow_q ? (l < NARROW_LANES) : 1'b1;
    assign m_act_max_k[l] = (RW'(l) < cur_cols_rem_act_q) && m_max_k[l];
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

  always_comb begin
    logic [LANES-1:0] mask_tail;
    logic [LANES-1:0] mask_oob;
    logic [7:0]       m8_sel;
    logic [7:0]       m8_val;
    logic [3:0]       pack_c1_step;
    logic             tile_le_lanes;
    logic             ch_le_lanes;
    logic             s0_ch_wrap;
    logic             pack_en;
    logic             pack_val_active;
    logic             kx_rem_ge7, kx_ge2, kx_ge3;
    logic             dkx_ge1, dkx_ge2, dkx_ge3;
    logic [1:0]       pack_c3_dkx;
    logic [1:0]       pack_c3_nxt_ch_rem;
    logic [3:0]       pack_dkx;
    logic             pack_ky_elig;
    logic             pack_ky_wrap;
    logic [4:0]       q_step_bytes;
    logic [31:0]      q_wrap_delta;
    logic [6:0]       q_off_lo_sum;
    logic [26:0]      q_off_hi_sum;
    logic [15:0]      ch_rem_dec;
    logic [15:0]      x_step_w;
    logic [3:0]       x_hi_nz_step;
    logic             x_hi_nz_fast;
    logic signed [17:0] step_inx_val;
    logic signed [18:0] step_xrem_val;
    logic signed [18:0] xr_wrap_val;
    logic signed [17:0] iny_plus_dh;

    // 1) 空间越界判定（直接由 cur_in_y_q 比较 input_h，省去全部 y_rem/iy_rem 寄存器链）
    s0_past_active = (cur_cols_rem_act_q == '0);
    s0_oob_coord   = cur_in_y_q[17] || (cur_in_y_q >= $signed({2'b00, c_q.input_h})) ||
                     cur_in_x_q[17] || cur_x_rem_m1_q[18];
    s0_is_pad      = s0_past_active || s0_oob_coord;
    s0_byte_addr   = cur_p_addr_q + cur_q_off_q;

    // 2) 温度计掩码选择与单份步长译码
    mask_tail    = m_tile_k & m_max_k;
    mask_oob     = m_act_max_k & m_ch_k;
    s0_beat_mask = s0_past_active ? mask_tail : (s0_oob_coord ? mask_oob : mask_val_k);

    m8_sel          = 8'(s0_beat_mask);
    s0_step_cols[3] = m8_sel[7];
    s0_step_cols[2] = m8_sel[3] & ~m8_sel[7];
    s0_step_cols[1] = (m8_sel[1] & ~m8_sel[3]) | (m8_sel[5] & ~m8_sel[7]);
    s0_step_cols[0] = (~m8_sel[1]) | (m8_sel[2] & ~m8_sel[3]) |
                      (m8_sel[4] & ~m8_sel[5]) | (m8_sel[6] & ~m8_sel[7]);

    pack_en          = pack_c1_en_q || pack_c3_en_q;
    pack_val_active  = pack_en && !s0_is_pad;
    tile_le_lanes = (cur_cols_rem_tile_q <= RW'(LANES));
    ch_le_lanes   = !cur_ch_rem_hi_nz_q && (cur_ch_rem_q[3:0] <= 4'(LANES));
    begin
      logic row_done_tail, row_done_act, row_done_ch, row_done_cap;
      logic row_done_c1, row_done_c3, row_done_oob, row_done_val;
      row_done_tail = ((m_tile_k & ~m_max_k)     == '0);
      row_done_act  = ((m_tile_k & ~m_act_max_k) == '0);
      row_done_ch   = ((m_tile_k & ~m_ch_k)      == '0);
      row_done_cap  = ((m_tile_k & ~m_cap_k)     == '0);
      row_done_c1   = ((m_tile_k & ~m_c1_kx_k)   == '0) && ((m_tile_k & ~m_c1_x_k) == '0);
      row_done_c3   = ((m_tile_k & ~m_c3_kx_k)   == '0) && ((m_tile_k & ~m_c3_x_k) == '0);
      row_done_oob  = row_done_act && row_done_ch;
      row_done_val  = row_done_act && row_done_cap &&
                      (pack_en ? (pack_c1_en_q ? row_done_c1 : row_done_c3) : row_done_ch);
      s0_row_done   = tile_le_lanes &&
                      (s0_past_active ? row_done_tail : (s0_oob_coord ? row_done_oob : row_done_val));
    end
    s0_tile_last  = s0_row_done && (cur_row_q == t_rows_m1_q);

    nxt_col           = cur_col_q           + RW'(s0_step_cols);
    nxt_cols_rem_tile = cur_cols_rem_tile_q - RW'(s0_step_cols);
    nxt_cols_rem_act  = cur_cols_rem_act_q  - RW'(s0_step_cols);

    // 3) 窄通道 C=1 / C=3 打包步进译码（并行分解温度计掩码比较，旁路 mask_val_k 串行链）
    kx_rem_ge7       = cur_kx_rem_m1_q[3];
    kx_ge2           = kx_rem_ge7 || (|cur_kx_rem_m1_q[2:1]);
    kx_ge3           = kx_rem_ge7 || (cur_kx_rem_m1_q[2:0] >= 3'd3);
    pack_ky_elig     = pack_c1_en_q ? !kx_rem_ge7 :
                                      (!kx_ge3 && !(kx_ge2 && (cur_ch_rem_q[1:0] == 2'd3)));
    begin
      logic ky_wrap_c1, ky_wrap_c3;
      ky_wrap_c1   = ((m_c1_kx_k & ~m_act_max_k) == '0) &&
                     ((m_c1_kx_k & ~m_cap_k)     == '0) &&
                     ((m_c1_kx_k & ~m_c1_x_k)    == '0);
      ky_wrap_c3   = ((m_c3_kx_k & ~m_act_max_k) == '0) &&
                     ((m_c3_kx_k & ~m_cap_k)     == '0) &&
                     ((m_c3_kx_k & ~m_c3_x_k)    == '0);
      pack_ky_wrap = pack_ky_elig && (pack_c1_en_q ? ky_wrap_c1 : ky_wrap_c3);
    end
    s0_ch_wrap       = pack_val_active ? pack_ky_wrap : (ch_le_lanes && ((m_ch_k & ~s0_beat_mask) == '0));

    m8_val          = 8'(mask_val_k);
    pack_c1_step[3] = m8_val[7];
    pack_c1_step[2] = m8_val[3] & ~m8_val[7];
    pack_c1_step[1] = (m8_val[1] & ~m8_val[3]) | (m8_val[5] & ~m8_val[7]);
    pack_c1_step[0] = (~m8_val[1]) | (m8_val[2] & ~m8_val[3]) |
                      (m8_val[4] & ~m8_val[5]) | (m8_val[6] & ~m8_val[7]);

    dkx_ge1 = (cur_ch_rem_q[1:0] == 2'd3) ? m8_val[2] : ((cur_ch_rem_q[1:0] == 2'd2) ? m8_val[1] : 1'b1);
    dkx_ge2 = (cur_ch_rem_q[1:0] == 2'd3) ? m8_val[5] : ((cur_ch_rem_q[1:0] == 2'd2) ? m8_val[4] : m8_val[3]);
    dkx_ge3 = (cur_ch_rem_q[1:0] == 2'd3) ? 1'b0      : ((cur_ch_rem_q[1:0] == 2'd2) ? m8_val[7] : m8_val[6]);
    pack_c3_dkx  = {dkx_ge2, dkx_ge3 | (dkx_ge1 & ~dkx_ge2)};
    pack_dkx     = pack_c1_en_q ? pack_c1_step : {2'b00, pack_c3_dkx};

    unique case ({cur_ch_rem_q[1:0], s0_step_cols})
      6'b11_0001, 6'b11_0100, 6'b11_0111,
      6'b10_0011, 6'b10_0110,
      6'b01_0010, 6'b01_0101, 6'b01_1000: pack_c3_nxt_ch_rem = 2'd2;
      6'b11_0010, 6'b11_0101, 6'b11_1000,
      6'b10_0001, 6'b10_0100, 6'b10_0111,
      6'b01_0011, 6'b01_0110:             pack_c3_nxt_ch_rem = 2'd1;
      default:                            pack_c3_nxt_ch_rem = 2'd3;
    endcase

    // 4) 统一 q 偏移步进：先并行完成 27-bit 基址加法，再分段进位选择（高 19-bit 仅单级 2:1 MUX，杜绝 opt_share 将 CARRY4 推至 s0_step_cols 之后）
    q_step_bytes = c_q.input_s16 ? {s0_step_cols, 1'b0} : {1'b0, s0_step_cols};
    q_wrap_delta = (pack_val_active || cur_kx_last_q) ? kx_wrap_bytes_q : dil_x_wrap_q;
    begin
      logic        use_kx_wrap;
      logic [5:0]  q_off_lo_nowrap;
      logic [6:0]  q_off_lo_wrap_base, q_off_lo_wrap;
      logic [26:0] hi_nowrap_p1;
      logic [26:0] hi_wrap_base;
      logic [7:0]  hi_wrap_lo_sel;
      logic [18:0] hi_wrap_hi_p1, hi_wrap_hi_sel;
      logic        hi_wrap_carry_hi;
      logic [26:0] hi_nowrap_sel, hi_wrap_sel;
      use_kx_wrap        = pack_val_active || cur_kx_last_q;
      q_off_lo_nowrap    = {1'b0, cur_q_off_q[4:0]} + {1'b0, q_step_bytes};
      q_off_lo_wrap_base = {2'b00, cur_q_off_q[4:0]} + {2'b00, q_wrap_delta[4:0]};
      q_off_lo_wrap      = q_off_lo_wrap_base + {2'b00, q_step_bytes};
      hi_nowrap_p1       = cur_q_off_q[31:5] + 27'd1;
      hi_wrap_base       = cur_q_off_q[31:5] + (use_kx_wrap ? kx_wrap_bytes_q[31:5] : dil_x_wrap_q[31:5]);
      hi_wrap_lo_sel     = hi_wrap_base[7:0] + {6'd0, q_off_lo_wrap[6:5]};
      hi_wrap_hi_p1      = hi_wrap_base[26:8] + 19'd1;
      hi_wrap_carry_hi   = (q_off_lo_wrap[6:5] == 2'd1 && (&hi_wrap_base[7:0])) ||
                           (q_off_lo_wrap[6:5] == 2'd2 && (&hi_wrap_base[7:1]));
      hi_wrap_hi_sel     = hi_wrap_carry_hi ? hi_wrap_hi_p1 : hi_wrap_base[26:8];
      hi_wrap_sel        = {hi_wrap_hi_sel, hi_wrap_lo_sel};
      hi_nowrap_sel      = q_off_lo_nowrap[5] ? hi_nowrap_p1 : cur_q_off_q[31:5];
      q_off_lo_sum       = s0_ch_wrap ? q_off_lo_wrap : {1'b0, q_off_lo_nowrap};
      q_off_hi_sum       = s0_ch_wrap ? hi_wrap_sel   : hi_nowrap_sel;
    end

    ch_rem_dec = cur_ch_rem_q - {12'd0, s0_step_cols};

    // 共享 2 份 18/19-bit x 步进加减器；cur_x_rem_hi_nz_q 仅在 pack_en=1（dilation_w==1）时使用，
    // 直接由 4-bit 借位公式计算，彻底旁路 19-bit 减法器与 15-bit OR 树！
    x_step_w      = pack_val_active ? {12'd0, pack_dkx} : c_q.dilation_w;
    x_hi_nz_step  = pack_val_active ? pack_dkx : 4'd1;
    x_hi_nz_fast  = (|cur_x_rem_m1_q[17:4]) ||
                    (cur_x_rem_m1_q[3] ^ ({1'b0, cur_x_rem_m1_q[2:0]} < x_hi_nz_step));
    step_inx_val  = cur_in_x_q     + $signed({2'b00, x_step_w});
    step_xrem_val = cur_x_rem_m1_q - $signed({3'b000, x_step_w});
    xr_wrap_val   = $signed({3'b000, input_w_m1_q}) - $signed({cur_ix_q[17], cur_ix_q});
    iny_plus_dh   = cur_in_y_q     + $signed({2'b00, c_q.dilation_h});

    nxt_ch_rem        = cur_ch_rem_q;
    nxt_ch_rem_hi_nz  = cur_ch_rem_hi_nz_q;
    nxt_kx            = cur_kx_q;
    nxt_kx_last       = cur_kx_last_q;
    nxt_kx_rem_m1     = cur_kx_rem_m1_q;
    nxt_q_off         = s0_past_active ? cur_q_off_q : {q_off_hi_sum, q_off_lo_sum[4:0]};
    nxt_in_y          = cur_in_y_q;
    nxt_in_x          = cur_in_x_q;
    begin
      logic signed [17:0] qn_cur_dx_c, qn_cur_dy_c;
      logic               qn_wrap_y_c, qn_step_x_c;
      qn_cur_dx_c = cur_in_x_q - cur_ix_q;
      qn_cur_dy_c = cur_in_y_q - cur_iy_q;
      qn_wrap_y_c = !s0_past_active && (pack_val_active ? pack_ky_wrap : (s0_ch_wrap && cur_kx_last_q));
      qn_step_x_c = !s0_past_active && (pack_val_active ? !pack_ky_wrap : (s0_ch_wrap && !cur_kx_last_q));
      qn_nxt_dx_c = qn_wrap_y_c ? 18'sd0 :
          (qn_step_x_c ? (qn_cur_dx_c + $signed({2'b00, x_step_w})) : qn_cur_dx_c);
      qn_nxt_dy_c = qn_wrap_y_c ? (qn_cur_dy_c + $signed({2'b00, c_q.dilation_h})) : qn_cur_dy_c;
    end
    nxt_x_rem_m1      = cur_x_rem_m1_q;
    nxt_x_rem_hi_nz_c = cur_x_rem_hi_nz_q;

    if (!s0_past_active) begin
      if (pack_val_active) begin
        nxt_ch_rem_hi_nz = 1'b0;
        if (!pack_ky_wrap) begin
          nxt_ch_rem        = pack_c1_en_q ? 16'd1 : {14'd0, pack_c3_nxt_ch_rem};
          nxt_kx            = {12'd0, cur_kx_q[3:0] + pack_dkx};
          nxt_kx_last       = (cur_kx_rem_m1_q == pack_dkx);
          nxt_kx_rem_m1     = cur_kx_rem_m1_q - pack_dkx;
          nxt_in_x          = step_inx_val;
          nxt_x_rem_m1      = step_xrem_val;
          nxt_x_rem_hi_nz_c = x_hi_nz_fast;
        end else begin
          nxt_ch_rem        = c_q.group_c;
          nxt_kx            = 16'd0;
          nxt_kx_last       = 1'b0;
          nxt_kx_rem_m1     = kernel_w_m1_q[3:0];
          nxt_in_x          = cur_ix_q;
          nxt_x_rem_m1      = xr_wrap_val;
          nxt_x_rem_hi_nz_c = (|xr_wrap_val[17:3]);
          nxt_in_y          = iny_plus_dh;
        end
      end else if (!s0_ch_wrap) begin
        nxt_ch_rem       = ch_rem_dec;
        nxt_ch_rem_hi_nz = (|ch_rem_dec[15:4]);
      end else begin
        nxt_ch_rem       = c_q.group_c;
        nxt_ch_rem_hi_nz = group_c_hi_nz_q;
        if (!cur_kx_last_q) begin
          nxt_kx            = cur_kx_q + 16'd1;
          nxt_kx_last       = ((cur_kx_q + 16'd1) == kernel_w_m1_q);
          nxt_kx_rem_m1     = cur_kx_rem_m1_q - 4'd1;
          nxt_in_x          = step_inx_val;
          nxt_x_rem_m1      = step_xrem_val;
          nxt_x_rem_hi_nz_c = x_hi_nz_fast;
        end else begin
          nxt_kx            = 16'd0;
          nxt_kx_last       = kernel_w_eq1_q;
          nxt_kx_rem_m1     = kernel_w_m1_q[3:0];
          nxt_in_x          = cur_ix_q;
          nxt_x_rem_m1      = xr_wrap_val;
          nxt_x_rem_hi_nz_c = (|xr_wrap_val[17:3]);
          nxt_in_y          = iny_plus_dh;
        end
      end
    end

    // 5) 下一行 p 坐标（ox+1 或换行 oy+1）
    if (!cur_ox_last_q) begin
      nxt_ox      = cur_ox_q + 16'd1;
      nxt_ox_last = ((cur_ox_q + 16'd1) == output_w_m1_q);
      nxt_ix      = cur_ix_q + $signed({2'b00, c_q.stride_w});
      nxt_iy      = cur_iy_q;
    end else begin
      nxt_ox      = 16'd0;
      nxt_ox_last = (output_w_m1_q == 16'd0);
      nxt_ix      = -$signed({2'b00, c_q.pad_left});
      nxt_iy      = cur_iy_q + $signed({2'b00, c_q.stride_h});
    end
    nxt_p_addr = cur_p_addr_q + (cur_ox_last_q ? ox_wrap_bytes_q : stride_x_bytes_q);
  end

  // --------------------------------------------------------------------------
  // 10. 1-Tile 连续性快速匹配寄存信号（0-cycle-delta 次态预计算，切断 tq_head_q -> 比较器 -> cur_* 关键路径）
  // --------------------------------------------------------------------------
  logic hit_p0_q, hit_pn_q, hit_p_any_q;
  logic hit_q0_q, hit_qn_q, hit_qt1_q, hit_qt2_q, hit_qf_q, hit_qrow_q, hit_q_tap0_q, hit_q_any_q;

  // 单周期并行预计算 +1*group_c (qt1) 与 +2*group_c (qt2) 跨 tap 坐标（与 ST_STREAM 首拍重叠，零额外周期开销）
  logic               qt1_ovf, qt2_ovf;
  logic [31:0]        qt1_idx, qt2_idx;
  logic [15:0]        qt1_kx_p1, qt1_kx;
  logic               qt1_kx_last;
  logic signed [17:0] qt1_dy, qt1_dx;
  logic [31:0]        qt1_delta, qt1_off;

  logic [15:0]        qt2_kx_p2, qt2_kx;
  logic               qt2_kx_last;
  logic signed [17:0] qt2_dy, qt2_dx;
  logic [31:0]        qt2_delta, qt2_off;

  always_comb begin
    // +1*group_c
    {qt1_ovf, qt1_idx} = {1'b0, saved_q0_idx_q} + {17'd0, c_q.group_c};
    qt1_kx_p1          = saved_q0_kx_q + 16'd1;
    qt1_kx             = saved_q0_kx_last_q ? 16'd0 : qt1_kx_p1;
    qt1_kx_last        = saved_q0_kx_last_q ? kernel_w_eq1_q : (qt1_kx_p1 == kernel_w_m1_q);
    qt1_dx             = saved_q0_kx_last_q ? 18'sd0 : (saved_q0_dx_q + $signed({2'b00, c_q.dilation_w}));
    qt1_dy             = saved_q0_kx_last_q ? (saved_q0_dy_q + $signed({2'b00, c_q.dilation_h})) : saved_q0_dy_q;
    // kx_wrap_bytes_q 与 dil_x_wrap_q 均已扣除 group_c_bytes_w，跨 tap（ch 不变）加回 group_c_bytes_w
    qt1_delta          = saved_q0_kx_last_q ? kx_wrap_bytes_q : dil_x_wrap_q;
    qt1_off            = saved_q0_off_q + qt1_delta + {15'd0, group_c_bytes_w};

    // +2*group_c（与 qt1 完全并行）
    {qt2_ovf, qt2_idx} = {1'b0, saved_q0_idx_q} + {16'd0, group_c_2x_w};
    qt2_kx_p2          = saved_q0_kx_q + 16'd2;
    if (kernel_w_eq1_q) begin
      qt2_kx      = 16'd0;
      qt2_kx_last = 1'b1;
      qt2_dx      = 18'sd0;
      qt2_dy      = saved_q0_dy_q + $signed({1'b0, c_q.dilation_h, 1'b0});
      qt2_delta   = dil_y_2x_bytes_q;
    end else if (saved_q0_kx_last_q) begin
      qt2_kx      = 16'd1;
      qt2_kx_last = (kernel_w_m1_q == 16'd1);
      qt2_dx      = $signed({2'b00, c_q.dilation_w});
      qt2_dy      = saved_q0_dy_q + $signed({2'b00, c_q.dilation_h});
      qt2_delta   = kx_wrap_plus_dx_q;
    end else if (saved_q0_kx_q == kernel_w_m2_q) begin
      qt2_kx      = 16'd0;
      qt2_kx_last = 1'b0;
      qt2_dx      = 18'sd0;
      qt2_dy      = saved_q0_dy_q + $signed({2'b00, c_q.dilation_h});
      qt2_delta   = kx_wrap_plus_dx_q;
    end else begin
      qt2_kx      = qt2_kx_p2;
      qt2_kx_last = (qt2_kx_p2 == kernel_w_m1_q);
      qt2_dx      = saved_q0_dx_q + $signed({1'b0, c_q.dilation_w, 1'b0});
      qt2_dy      = saved_q0_dy_q;
      qt2_delta   = dil_x_2x_bytes_q;
    end
    qt2_off = saved_q0_off_q + qt2_delta;
  end

  // 0 气泡背靠背出队与统一命中装载使能（直接消费 0-cycle-delta 预寄存的 hit_*_q）
  wire b2b_hit_ok    = !tq_empty && cfg_valid_q && !error_q && tq_head_q.desc_ok_geom && hit_p_any_q && hit_q_any_q;
  wire tq_pop_idle   = (st_q == ST_IDLE) && !(cfg_valid && cfg_ready) && !tq_empty;
  wire tq_pop_b2b    = (st_q == ST_STREAM) && s0_can_advance && s0_row_done && s0_tile_last && b2b_hit_ok;
  wire tq_pop        = tq_pop_idle || tq_pop_b2b;
  wire tq_push       = tq_in_valid;
  wire tile_accept   = (tq_pop_idle && tile_desc_ok) || tq_pop_b2b;
  wire load_hit_tile = (tq_pop_idle && tile_desc_ok && hit_p_any_q && hit_q_any_q) || tq_pop_b2b;

  // --------------------------------------------------------------------------
  // 11. 顶层握手与共享坐标初始化束
  // --------------------------------------------------------------------------
  assign cfg_ready  = (st_q == ST_IDLE) && tq_empty && !cache_cfg_valid_q && cache_idle_q &&
                      meta_empty && !s1_valid_q && !sp_r1_valid_q && !sp_rsp_valid;
  assign tile_ready = !tq_full && !cache_cfg_valid_q && cfg_valid_q && !error_q;
  assign tile_done  = tile_done_q;
  assign tile_error = tile_error_q;
  assign error      = error_q;
  assign busy       = !cfg_ready;

  // 8 路 q 选择束（hit_q0 / hit_qn / hit_qt1 / hit_qt2 / hit_qf / hit_qrow / hit_q_tap0 / hit_q_tap1）
  logic [15:0]        sel_q_kx;
  logic               sel_q_kx_last;
  logic [15:0]        sel_q_ch_rem;
  logic               sel_q_ch_rem_hi_nz;
  logic signed [17:0] sel_q_dy;
  logic signed [17:0] sel_q_dx;
  logic [31:0]        sel_q_off;

  always_comb begin
    if (hit_q0_q) begin
      sel_q_kx           = saved_q0_kx_q;
      sel_q_kx_last      = saved_q0_kx_last_q;
      sel_q_ch_rem       = saved_q0_ch_rem_q;
      sel_q_ch_rem_hi_nz = saved_q0_ch_rem_hi_nz_q;
      sel_q_dy           = saved_q0_dy_q;
      sel_q_dx           = saved_q0_dx_q;
      sel_q_off          = saved_q0_off_q;
    end else if (hit_qn_q) begin
      sel_q_kx           = saved_qn_kx_q;
      sel_q_kx_last      = saved_qn_kx_last_q;
      sel_q_ch_rem       = saved_qn_ch_rem_q;
      sel_q_ch_rem_hi_nz = saved_qn_ch_rem_hi_nz_q;
      sel_q_dy           = saved_qn_dy_q;
      sel_q_dx           = saved_qn_dx_q;
      sel_q_off          = saved_qn_off_q;
    end else if (hit_qt1_q) begin
      sel_q_kx           = saved_qt1_kx_q;
      sel_q_kx_last      = saved_qt1_kx_last_q;
      sel_q_ch_rem       = saved_qt1_ch_rem_q;
      sel_q_ch_rem_hi_nz = saved_qt1_ch_rem_hi_nz_q;
      sel_q_dy           = saved_qt1_dy_q;
      sel_q_dx           = saved_qt1_dx_q;
      sel_q_off          = saved_qt1_off_q;
    end else if (hit_qt2_q) begin
      sel_q_kx           = saved_qt2_kx_q;
      sel_q_kx_last      = saved_qt2_kx_last_q;
      sel_q_ch_rem       = saved_qt2_ch_rem_q;
      sel_q_ch_rem_hi_nz = saved_qt2_ch_rem_hi_nz_q;
      sel_q_dy           = saved_qt2_dy_q;
      sel_q_dx           = saved_qt2_dx_q;
      sel_q_off          = saved_qt2_off_q;
    end else if (hit_qf_q) begin
      sel_q_kx           = saved_qf_kx_q;
      sel_q_kx_last      = saved_qf_kx_last_q;
      sel_q_ch_rem       = saved_qf_ch_rem_q;
      sel_q_ch_rem_hi_nz = saved_qf_ch_rem_hi_nz_q;
      sel_q_dy           = saved_qf_dy_q;
      sel_q_dx           = saved_qf_dx_q;
      sel_q_off          = saved_qf_off_q;
    end else if (hit_qrow_q) begin
      sel_q_kx           = saved_qrow_kx_q;
      sel_q_kx_last      = saved_qrow_kx_last_q;
      sel_q_ch_rem       = saved_qrow_ch_rem_q;
      sel_q_ch_rem_hi_nz = saved_qrow_ch_rem_hi_nz_q;
      sel_q_dy           = saved_qrow_dy_q;
      sel_q_dx           = saved_qrow_dx_q;
      sel_q_off          = saved_qrow_off_q;
    end else if (hit_q_tap0_q) begin
      sel_q_kx           = 16'd0;
      sel_q_kx_last      = kernel_w_eq1_q;
      sel_q_ch_rem       = tq_head_q.tap01_ch_rem;
      sel_q_ch_rem_hi_nz = tq_head_q.tap01_ch_rem_hi_nz;
      sel_q_dy           = 18'sd0;
      sel_q_dx           = 18'sd0;
      sel_q_off          = tq_head_q.tap01_off;
    end else begin
      sel_q_kx           = tap1_kx_w;
      sel_q_kx_last      = tap1_kx_last_q;
      sel_q_ch_rem       = tq_head_q.tap01_ch_rem;
      sel_q_ch_rem_hi_nz = tq_head_q.tap01_ch_rem_hi_nz;
      sel_q_dy           = tap1_dy_w;
      sel_q_dx           = tap1_dx_w;
      sel_q_off          = tq_head_q.tap01_off;
    end
  end

  // 3 路 p 选择束（hit_p0_q / hit_pn_q / hit_p_zero）
  wire [15:0]        sel_p_ox      = hit_p0_q ? saved_p0_ox_q      : (hit_pn_q ? saved_pn_ox_q      : 16'd0);
  wire               sel_p_ox_last = hit_p0_q ? saved_p0_ox_last_q : (hit_pn_q ? saved_pn_ox_last_q : (output_w_m1_q == 16'd0));
  wire signed [17:0] sel_p_iy      = hit_p0_q ? saved_p0_iy_q      : (hit_pn_q ? saved_pn_iy_q      : -$signed({2'b00, c_q.pad_top}));
  wire signed [17:0] sel_p_ix      = hit_p0_q ? saved_p0_ix_q      : (hit_pn_q ? saved_pn_ix_q      : -$signed({2'b00, c_q.pad_left}));
  wire [31:0]        sel_p_addr    = hit_p0_q ? saved_p0_addr_q    : (hit_pn_q ? saved_pn_addr_q    : cfg_base_pad_q);

  // 坐标初始化加减器（ST_IDLE/b2b 与 ST_INIT_A）与换行独立加减器（ST_STREAM 换行），彻底移出 s0_tile_last 前置选择
  wire coord_use_init_a = (st_q == ST_INIT_A);

  wire signed [17:0] coord_iy_in  = coord_use_init_a ? saved_p0_iy_q    : sel_p_iy;
  wire signed [17:0] coord_ix_in  = coord_use_init_a ? saved_p0_ix_q    : sel_p_ix;
  wire signed [17:0] coord_dy_in  = coord_use_init_a ? saved_q0_dy_q    : sel_q_dy;
  wire signed [17:0] coord_dx_in  = coord_use_init_a ? saved_q0_dx_q    : sel_q_dx;
  wire [3:0]         coord_kx_in  = coord_use_init_a ? saved_q0_kx_q[3:0] : sel_q_kx[3:0];

  wire signed [17:0] shared_init_in_y        = coord_iy_in + coord_dy_in;
  wire signed [17:0] shared_init_in_x        = coord_ix_in + coord_dx_in;
  wire signed [18:0] shared_init_x_rem_m1    = $signed({3'b000, input_w_m1_q}) - $signed({shared_init_in_x[17], shared_init_in_x});
  wire               shared_init_x_rem_hi_nz = (|shared_init_x_rem_m1[17:3]);
  wire [3:0]         shared_kx_rem_m1        = kernel_w_m1_q[3:0] - coord_kx_in;

  wire signed [17:0] rw_in_y        = nxt_iy + saved_q0_dy_q;
  wire signed [17:0] rw_in_x        = nxt_ix + saved_q0_dx_q;
  wire signed [18:0] rw_x_rem_m1    = $signed({3'b000, input_w_m1_q}) - $signed({rw_in_x[17], rw_in_x});
  wire               rw_x_rem_hi_nz = (|rw_x_rem_m1[17:3]);
  wire [3:0]         rw_kx_rem_m1   = kernel_w_m1_q[3:0] - saved_q0_kx_q[3:0];

  // 次态精确匹配预计算（严格 0-cycle-delta 等价于组合匹配）
  logic        hit_p0_nxt, hit_pn_nxt, hit_p_zero_nxt, hit_p_any_nxt;
  logic        hit_q0_nxt, hit_qn_nxt, hit_qt1_nxt, hit_qt2_nxt;
  logic        hit_qf_nxt, hit_qrow_nxt, hit_q_tap0_nxt, hit_q_tap1_nxt, hit_q_any_nxt;
  always_comb begin
    logic [31:0] nxt_hd_p0, nxt_hd_q0;
    logic        nxt_hd_tap0, nxt_hd_tap1, nxt_tq_empty;
    logic        cfg_clr, pn_upd, qn_upd, qt_calc, qf_upd, qrow_upd;
    logic        p0_v_n, pn_v_n, q0_v_n, qn_v_n, qt1_v_n, qt2_v_n, qf_v_n, qrow_v_n;
    logic [31:0] p0_i_n, pn_i_n, q0_i_n, qn_i_n, qt1_i_n, qt2_i_n, qf_i_n, qrow_i_n;
    case ({tq_push, tq_pop})
      2'b10: begin
        nxt_tq_empty = 1'b0;
        nxt_hd_p0    = (tq_cnt_q == 2'd0) ? tq_in_desc.p0        : tq_head_q.p0;
        nxt_hd_q0    = (tq_cnt_q == 2'd0) ? tq_in_desc.q0        : tq_head_q.q0;
        nxt_hd_tap0  = (tq_cnt_q == 2'd0) ? tq_in_desc.q_is_tap0 : tq_head_q.q_is_tap0;
        nxt_hd_tap1  = (tq_cnt_q == 2'd0) ? tq_in_desc.q_is_tap1 : tq_head_q.q_is_tap1;
      end
      2'b01: begin
        nxt_tq_empty = (tq_cnt_q == 2'd1);
        nxt_hd_p0    = tq_next_q.p0;
        nxt_hd_q0    = tq_next_q.q0;
        nxt_hd_tap0  = tq_next_q.q_is_tap0;
        nxt_hd_tap1  = tq_next_q.q_is_tap1;
      end
      2'b11: begin
        nxt_tq_empty = 1'b0;
        nxt_hd_p0    = (tq_cnt_q == 2'd1) ? tq_in_desc.p0        : tq_next_q.p0;
        nxt_hd_q0    = (tq_cnt_q == 2'd1) ? tq_in_desc.q0        : tq_next_q.q0;
        nxt_hd_tap0  = (tq_cnt_q == 2'd1) ? tq_in_desc.q_is_tap0 : tq_next_q.q_is_tap0;
        nxt_hd_tap1  = (tq_cnt_q == 2'd1) ? tq_in_desc.q_is_tap1 : tq_next_q.q_is_tap1;
      end
      default: begin
        nxt_tq_empty = tq_empty;
        nxt_hd_p0    = tq_head_q.p0;
        nxt_hd_q0    = tq_head_q.q0;
        nxt_hd_tap0  = tq_head_q.q_is_tap0;
        nxt_hd_tap1  = tq_head_q.q_is_tap1;
      end
    endcase
    cfg_clr  = (st_q == ST_IDLE) && cfg_valid && cfg_ready;
    pn_upd   = (st_q == ST_STREAM) && s0_can_advance && s0_row_done && s0_tile_last && t_pn_valid_q;
    qn_upd   = (st_q == ST_STREAM) && s0_can_advance && s0_row_done && (cur_row_q == '0) && t_qn_valid_q;
    qt_calc  = (st_q == ST_STREAM) && qt_pend_q && !tq_pop_b2b;
    qf_upd   = (st_q == ST_STREAM) && t_new_p_q;
    qrow_upd = qf_upd && (saved_p0_ox_q == 16'd0);
    p0_v_n   = cfg_clr ? 1'b0 : (tile_accept ? 1'b1 : saved_p0_v_q);
    p0_i_n   = tile_accept ? tq_head_q.p0 : saved_p0_idx_q;
    pn_v_n   = cfg_clr ? 1'b0 : (pn_upd ? 1'b1 : saved_pn_v_q);
    pn_i_n   = pn_upd ? t_pn_idx_q : saved_pn_idx_q;
    q0_v_n   = cfg_clr ? 1'b0 : (tile_accept ? 1'b1 : saved_q0_v_q);
    q0_i_n   = tile_accept ? tq_head_q.q0 : saved_q0_idx_q;
    qn_v_n   = cfg_clr ? 1'b0 : (qn_upd ? 1'b1 : saved_qn_v_q);
    qn_i_n   = qn_upd ? t_qn_idx_q : saved_qn_idx_q;
    qt1_v_n  = cfg_clr ? 1'b0 :
               tile_accept ? (hit_qt1_q ? saved_qt2_v_q : (!hit_q0_q ? 1'b0 : saved_qt1_v_q)) :
               qt_calc ? !qt1_ovf : saved_qt1_v_q;
    qt1_i_n  = (tile_accept && hit_qt1_q) ? saved_qt2_idx_q : (qt_calc ? qt1_idx : saved_qt1_idx_q);
    qt2_v_n  = cfg_clr ? 1'b0 :
               (tile_accept && (hit_qt1_q || !hit_q0_q)) ? 1'b0 :
               qt_calc ? (!qt1_ovf && !qt2_ovf) : saved_qt2_v_q;
    qt2_i_n  = qt_calc ? qt2_idx : saved_qt2_idx_q;
    qf_v_n   = cfg_clr ? 1'b0 : (qf_upd ? 1'b1 : saved_qf_v_q);
    qf_i_n   = qf_upd ? saved_q0_idx_q : saved_qf_idx_q;
    qrow_v_n = cfg_clr ? 1'b0 : (qrow_upd ? 1'b1 : saved_qrow_v_q);
    qrow_i_n = qrow_upd ? saved_q0_idx_q : saved_qrow_idx_q;
    hit_p0_nxt     = p0_v_n   && (nxt_hd_p0 == p0_i_n);
    hit_pn_nxt     = pn_v_n   && (nxt_hd_p0 == pn_i_n);
    hit_p_zero_nxt = !nxt_tq_empty && (nxt_hd_p0 == 32'd0);
    hit_p_any_nxt  = hit_p0_nxt || hit_pn_nxt || hit_p_zero_nxt;
    hit_q0_nxt     = q0_v_n   && (nxt_hd_q0 == q0_i_n);
    hit_qn_nxt     = qn_v_n   && (nxt_hd_q0 == qn_i_n);
    hit_qt1_nxt    = qt1_v_n  && (nxt_hd_q0 == qt1_i_n);
    hit_qt2_nxt    = qt2_v_n  && (nxt_hd_q0 == qt2_i_n);
    hit_qf_nxt     = qf_v_n   && (nxt_hd_q0 == qf_i_n);
    hit_qrow_nxt   = qrow_v_n && (nxt_hd_q0 == qrow_i_n);
    hit_q_tap0_nxt = !nxt_tq_empty && nxt_hd_tap0;
    hit_q_tap1_nxt = !nxt_tq_empty && nxt_hd_tap1;
    hit_q_any_nxt  = hit_q0_nxt || hit_qn_nxt || hit_qt1_nxt || hit_qt2_nxt ||
                     hit_qf_nxt || hit_qrow_nxt || hit_q_tap0_nxt || hit_q_tap1_nxt;
  end

  // 控制/状态/有效位/指针/计数器寄存器（仅少量控制位保留异步低有效复位）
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
      mul_v3_q          <= 1'b0;
      mul_s3_q          <= 4'd0;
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
      saved_q0_v_q      <= 1'b0; saved_qn_v_q  <= 1'b0;
      saved_qt1_v_q     <= 1'b0; saved_qt2_v_q <= 1'b0;
      saved_qf_v_q      <= 1'b0; saved_qrow_v_q <= 1'b0;
      qt_pend_q         <= 1'b0; t_new_p_q     <= 1'b0;
      s1_valid_q        <= 1'b0;
      meta_wptr_q       <= '0; meta_rptr_q <= '0; meta_cnt_q <= '0;
      meta_full_q       <= 1'b0; meta_empty_q <= 1'b1; cache_idle_q <= 1'b1;
      tq_cnt_q          <= 2'd0;
      hit_p0_q          <= 1'b0; hit_pn_q    <= 1'b0; hit_p_any_q <= 1'b0;
      hit_q0_q          <= 1'b0; hit_qn_q    <= 1'b0; hit_qt1_q   <= 1'b0;
      hit_qt2_q         <= 1'b0; hit_qf_q    <= 1'b0; hit_qrow_q  <= 1'b0;
      hit_q_tap0_q      <= 1'b0; hit_q_any_q <= 1'b0;
      div_start         <= 1'b0;
    end else begin
      tile_done_q       <= 1'b0;
      tile_error_q      <= 1'b0;
      div_start         <= 1'b0;
      cache_cfg_valid_q <= 1'b0;

      // Local-SRAM 2 级寄存直通流水指针
      sp_r1_valid_q <= sp_req_fire;
      begin
        logic sp_bypass, sp_wr, sp_rd;
        sp_bypass = sp_rsp_empty && sp_r1_valid_q && sp_rsp_pop;
        sp_wr     = sp_r1_valid_q && !sp_bypass;
        sp_rd     = sp_rsp_pop    && !sp_bypass;
        if (sp_wr) sp_rsp_wptr_q <= sp_rsp_wptr_q + META_AW'(1);
        if (sp_rd) sp_rsp_rptr_q <= sp_rsp_rptr_q + META_AW'(1);
        sp_rsp_cnt_q <= sp_rsp_cnt_q + {{META_AW{1'b0}}, sp_wr} - {{META_AW{1'b0}}, sp_rd};
      end

      // 元数据 FIFO 指针与满空状态
      begin
        logic             meta_push_en;
        logic [META_AW:0] meta_cnt_nxt;
        meta_push_en = sp_fast_en_q ? s0_can_advance : s1_can_issue;
        if (meta_push_en) meta_wptr_q <= meta_wptr_q + META_AW'(1);
        if (meta_pop)     meta_rptr_q <= meta_rptr_q + META_AW'(1);
        meta_cnt_nxt = meta_cnt_q + {{META_AW{1'b0}}, meta_push_en} - {{META_AW{1'b0}}, meta_pop};
        meta_cnt_q   <= meta_cnt_nxt;
        meta_full_q  <= (meta_cnt_nxt == (META_AW+1)'(META_DEPTH));
        meta_empty_q <= (meta_cnt_nxt == '0);
        cache_idle_q <= cache_idle;
      end

      // 2 项移位寄存 Tile 输入队列计数与预寄存命中缓存更新
      case ({tq_push, tq_pop})
        2'b10:   tq_cnt_q <= tq_cnt_q + 2'd1;
        2'b01:   tq_cnt_q <= tq_cnt_q - 2'd1;
        default: ;
      endcase
      hit_p0_q      <= hit_p0_nxt;
      hit_pn_q      <= hit_pn_nxt;
      hit_p_any_q   <= hit_p_any_nxt;
      hit_q0_q      <= hit_q0_nxt;
      hit_qn_q      <= hit_qn_nxt;
      hit_qt1_q     <= hit_qt1_nxt;
      hit_qt2_q     <= hit_qt2_nxt;
      hit_qf_q      <= hit_qf_nxt;
      hit_qrow_q    <= hit_qrow_nxt;
      hit_q_tap0_q  <= hit_q_tap0_nxt;
      hit_q_any_q   <= hit_q_any_nxt;

      // Stage 1 消费更新
      if (s1_can_issue && !s0_can_advance) begin
        s1_valid_q <= 1'b0;
      end

      // AXI 读错误与 tile_done 回报
      if (out_err_seen) begin
        stream_err_q <= 1'b1;
        tile_error_q <= 1'b1;
        error_q      <= 1'b1;
      end
      if (out_wr_fire && meta_head.last) begin
        tile_done_q <= 1'b1;
      end

      // 单周期并行预计算 +1/+2*group_c 并记录新像素首 tap / 行首 ox=0 首 tap 有效位
      if ((st_q == ST_STREAM) && qt_pend_q && !tq_pop_b2b) begin
        saved_qt1_v_q <= !qt1_ovf;
        saved_qt2_v_q <= !qt1_ovf && !qt2_ovf;
        qt_pend_q     <= 1'b0;
      end
      if ((st_q == ST_STREAM) && t_new_p_q) begin
        saved_qf_v_q <= 1'b1;
        if (saved_p0_ox_q == 16'd0) begin
          saved_qrow_v_q <= 1'b1;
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
            mul_step_q     <= 4'd0;
            mul_issuing_q  <= 1'b1;
            mul_v1_q       <= 1'b0;
            mul_v2_q       <= 1'b0;
            mul_v3_q       <= 1'b0;
            st_q           <= ST_CFG1;
          end else if (tq_pop_idle) begin
            if (!tile_desc_ok) begin
              tile_error_q <= 1'b1;
              error_q      <= 1'b1;
            end else begin
              saved_p0_v_q <= 1'b1;
              saved_q0_v_q <= 1'b1;
              if (hit_qt1_q) begin
                saved_qt1_v_q <= saved_qt2_v_q;
                saved_qt2_v_q <= 1'b0;
                qt_pend_q     <= 1'b1;
              end else if (!hit_q0_q) begin
                saved_qt1_v_q <= 1'b0;
                saved_qt2_v_q <= 1'b0;
                qt_pend_q     <= 1'b1;
              end
              t_new_p_q    <= !hit_p0_q;
              t_qn_valid_q <= tq_head.q_has_more;
              t_pn_valid_q <= tile_p_has_more;
              need_div_p_q <= !hit_p_any_q;
              need_div_q_q <= !hit_q_any_q;

              if (hit_p_any_q && hit_q_any_q) begin
                st_q <= ST_STREAM;
              end else if (!hit_p_any_q) begin
                div_start <= 1'b1;
                st_q      <= ST_DIV_P;
              end else begin
                div_start <= 1'b1;
                st_q      <= ST_DIV_Q1;
              end
            end
          end
        end

        ST_CFG1: begin
          if (mul_issuing_q) begin
            mul_v1_q <= 1'b1;
            mul_s1_q <= mul_step_q;
            if (mul_step_q == 4'd13) begin
              mul_issuing_q <= 1'b0;
              mul_step_q    <= 4'd0;
            end else begin
              mul_step_q <= mul_step_q + 4'd1;
            end
          end else begin
            mul_v1_q <= 1'b0;
          end

          mul_v2_q <= mul_v1_q;
          mul_s2_q <= mul_s1_q;
          mul_v3_q <= mul_v2_q;
          mul_s3_q <= mul_s2_q;

          if (mul_v3_q) begin
            if (mul_s3_q == 4'd6) begin
              cfg_basic_ok_q <= cfg_basic_ok_q && (sh_mul_p_q[47:32] == 16'd0);
            end else if (mul_s3_q == 4'd7) begin
              cfg_basic_ok_q <= cfg_basic_ok_q && (sh_mul_p_q[48:32] == 17'd0);
            end else if (mul_s3_q == 4'd8) begin
              cfg_basic_ok_q <= cfg_basic_ok_q && !setup_addsub_res33[32];
            end else if (mul_s3_q == 4'd13) begin
              st_q <= ST_CFG4;
            end
          end
        end

        ST_CFG4: begin
          st_q <= ST_CFG5;
        end

        ST_CFG5: begin
          if (cfg_basic_ok_q) begin
            cfg_valid_q       <= 1'b1;
            error_q           <= 1'b0;
            cache_cfg_valid_q <= 1'b1;
            sp_fast_en_q      <= (i_sp_fast_bytes != 32'd0) &&
                                 (c_q.input_base[31:16] == 16'hF000) &&
                                 (cfg_mem_rda[31:17] == 15'd0) &&
                                 ((|i_sp_fast_bytes[31:17]) ||
                                  (({2'b00, c_q.input_base[15:0]} + {1'b0, cfg_mem_rda[16:0]}) <=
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
              div_start <= 1'b1;
              st_q      <= ST_DIV_Q1;
            end else begin
              mul_step_q    <= 4'd0;
              mul_issuing_q <= 1'b1;
              mul_v1_q      <= 1'b0;
              mul_v2_q      <= 1'b0;
              mul_v3_q      <= 1'b0;
              st_q          <= ST_INIT_A;
            end
          end
        end

        ST_DIV_Q1: begin
          if (div_done) begin
            div_start <= 1'b1;
            st_q      <= ST_DIV_Q2;
          end
        end

        ST_DIV_Q2: begin
          if (div_done) begin
            mul_step_q    <= need_div_p_q ? 4'd0 : 4'd4;
            mul_issuing_q <= 1'b1;
            mul_v1_q      <= 1'b0;
            mul_v2_q      <= 1'b0;
            mul_v3_q      <= 1'b0;
            st_q          <= ST_INIT_A;
          end
        end

        ST_INIT_A: begin
          if (mul_issuing_q) begin
            mul_v1_q <= 1'b1;
            mul_s1_q <= mul_step_q;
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

          mul_v2_q <= mul_v1_q;
          mul_s2_q <= mul_s1_q;
          mul_v3_q <= mul_v2_q;
          mul_s3_q <= mul_s2_q;

          if (!mul_issuing_q && !mul_v1_q && !mul_v2_q && !mul_v3_q) begin
            mul_step_q <= 4'd0;
            st_q       <= ST_STREAM;
          end
        end

        ST_STREAM: begin
          if (s0_can_advance) begin
            if (!sp_fast_en_q) begin
              s1_valid_q <= 1'b1;
            end

            if (s0_row_done) begin
              if ((cur_row_q == '0) && t_qn_valid_q) begin
                saved_qn_v_q <= 1'b1;
              end

              if (s0_tile_last) begin
                if (t_pn_valid_q) begin
                  saved_pn_v_q <= 1'b1;
                end
                if (b2b_hit_ok) begin
                  saved_p0_v_q <= 1'b1;
                  saved_q0_v_q <= 1'b1;
                  if (hit_qt1_q) begin
                    saved_qt1_v_q <= saved_qt2_v_q;
                    saved_qt2_v_q <= 1'b0;
                    qt_pend_q     <= 1'b1;
                  end else if (!hit_q0_q) begin
                    saved_qt1_v_q <= 1'b0;
                    saved_qt2_v_q <= 1'b0;
                    qt_pend_q     <= 1'b1;
                  end
                  t_new_p_q    <= !hit_p0_q;
                  t_qn_valid_q <= tq_head.q_has_more;
                  t_pn_valid_q <= tile_p_has_more;
                  need_div_p_q <= 1'b0;
                  need_div_q_q <= 1'b0;
                  st_q         <= ST_STREAM;
                end else begin
                  st_q <= ST_IDLE;
                end
              end
            end
          end
        end

        default: st_q <= ST_IDLE;
      endcase
    end
  end

  // 独立 Local-SRAM 响应 FIFO 与元数据 FIFO 写口（纯标准存储模板，便于工具推断分布式存储）
  wire sp_fifo_wr_en = sp_r1_valid_q && !(sp_rsp_empty && sp_rsp_pop);
  always_ff @(posedge clk) begin
    if (sp_fifo_wr_en) begin
      sp_rsp_fifo_q[sp_rsp_wptr_q] <= sp_r1_word;
    end
  end

  wire meta_fifo_wr_en = sp_fast_en_q ? s0_can_advance : s1_can_issue;
  wire beat_meta_t meta_fifo_wr_val = sp_fast_en_q ? beat_meta_t'{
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
  wire [META_AW-1:0] meta_rptr_p1 = meta_rptr_q + META_AW'(1);
  wire meta_head_from_wr   = meta_fifo_wr_en && (meta_empty_q || (meta_pop && (meta_cnt_q == (META_AW+1)'(1))));
  wire meta_head_from_fifo = meta_pop && (meta_cnt_q > (META_AW+1)'(1));
  always_ff @(posedge clk) begin
    if (meta_fifo_wr_en) begin
      meta_fifo_q[meta_wptr_q] <= meta_fifo_wr_val;
    end
    if (meta_head_from_wr) begin
      meta_head_q <= meta_fifo_wr_val;
    end else if (meta_head_from_fifo) begin
      meta_head_q <= meta_fifo_q[meta_rptr_p1];
    end
  end

  // --------------------------------------------------------------------------
  // 12. 独立洁净使能（Clean-CE）数据通路寄存器块（无异步复位，零 FDCE）
  // --------------------------------------------------------------------------
  wire init_a_done     = (st_q == ST_INIT_A) && !mul_issuing_q && !mul_v1_q && !mul_v2_q && !mul_v3_q;
  wire stream_row_wrap = (st_q == ST_STREAM) && s0_can_advance && s0_row_done && !s0_tile_last;
  wire stream_q_step   = (st_q == ST_STREAM) && s0_can_advance && !s0_row_done;

  // 配置常量阵列 1W 写口（cfg_base_pad_q 独立为 FF，切断 RAM32M -> 7xCARRY4 -> RAM32M 环路）
  wire cfg_base_pad_we = (st_q == ST_CFG1) && mul_v3_q &&
                         ((mul_s3_q == 4'd0) || (mul_s3_q == 4'd12) || (mul_s3_q == 4'd13));
  always_ff @(posedge clk) begin
    if (cfg_mem_we) begin
      cfg_mem_q[cfg_mem_wa] <= cfg_mem_wd;
    end
    if (cfg_base_pad_we) begin
      cfg_base_pad_q <= setup_addsub_res;
    end
  end

  // c_q 洁净 CE
  always_ff @(posedge clk) begin
    if ((st_q == ST_IDLE) && cfg_valid && cfg_ready) begin
      c_q <= cfg;
    end
  end

  // Stage 1 流水寄存器洁净 CE
  always_ff @(posedge clk) begin
    if ((st_q == ST_STREAM) && s0_can_advance && !sp_fast_en_q) begin
      s1_slot_q      <= t_slot_q;
      s1_row_q       <= cur_row_q[CW-1:0];
      s1_col_q       <= cur_col_q[CW-1:0];
      s1_mask_q      <= s0_beat_mask;
      s1_is_pad_q    <= s0_is_pad;
      s1_last_q      <= s0_tile_last;
      s1_byte_addr_q <= s0_byte_addr;
      s1_byte_off_q  <= s0_byte_off;
    end
  end

  // 当前 Tile 描述符寄存器洁净 CE
  always_ff @(posedge clk) begin
    if (tile_accept) begin
      t_rows_q        <= tq_head.rows;
      t_rows_m1_q     <= tq_head.rows - RW'(1);
      t_cols_q        <= tile_cols_eff;
      t_active_cols_q <= tile_active_cols_c;
      t_slot_q        <= tq_head.slot;
      t_narrow_q      <= tq_head.narrow;
      t_qn_idx_q      <= tq_head.q0 + {{(32-RW){1'b0}}, tile_cols_eff};
      t_pn_idx_q      <= tile_p_end_32;
    end
  end

  // 下一顺序 p/q 连续性快照洁净 CE
  always_ff @(posedge clk) begin
    if ((st_q == ST_STREAM) && s0_can_advance && s0_row_done && s0_tile_last && t_pn_valid_q) begin
      saved_pn_idx_q     <= t_pn_idx_q;
      saved_pn_ox_q      <= nxt_ox;
      saved_pn_ox_last_q <= nxt_ox_last;
      saved_pn_iy_q      <= nxt_iy;
      saved_pn_ix_q      <= nxt_ix;
      saved_pn_addr_q    <= nxt_p_addr;
    end
  end



  always_ff @(posedge clk) begin
    if ((st_q == ST_STREAM) && s0_can_advance && s0_row_done && (cur_row_q == '0) && t_qn_valid_q) begin
      saved_qn_idx_q          <= t_qn_idx_q;
      saved_qn_kx_q           <= nxt_kx;
      saved_qn_kx_last_q      <= nxt_kx_last;
      saved_qn_ch_rem_q       <= nxt_ch_rem;
      saved_qn_ch_rem_hi_nz_q <= nxt_ch_rem_hi_nz;
      saved_qn_dy_q           <= qn_nxt_dy_c;
      saved_qn_dx_q           <= qn_nxt_dx_c;
      saved_qn_off_q          <= nxt_q_off;
    end
  end

  // +1/+2*group_c 跨 tap 与首 tap / 行首 tap 连续性快照洁净 CE
  wire qt1_promote_en = tile_accept && hit_qt1_q;
  wire qt_calc_en     = (st_q == ST_STREAM) && qt_pend_q && !tq_pop_b2b;
  always_ff @(posedge clk) begin
    if (qt1_promote_en) begin
      saved_qt1_idx_q          <= saved_qt2_idx_q;
      saved_qt1_kx_q           <= saved_qt2_kx_q;
      saved_qt1_kx_last_q      <= saved_qt2_kx_last_q;
      saved_qt1_ch_rem_q       <= saved_qt2_ch_rem_q;
      saved_qt1_ch_rem_hi_nz_q <= saved_qt2_ch_rem_hi_nz_q;
      saved_qt1_dy_q           <= saved_qt2_dy_q;
      saved_qt1_dx_q           <= saved_qt2_dx_q;
      saved_qt1_off_q          <= saved_qt2_off_q;
    end else if (qt_calc_en) begin
      saved_qt1_idx_q          <= qt1_idx;
      saved_qt1_kx_q           <= qt1_kx;
      saved_qt1_kx_last_q      <= qt1_kx_last;
      saved_qt1_ch_rem_q       <= saved_q0_ch_rem_q;
      saved_qt1_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
      saved_qt1_dy_q           <= qt1_dy;
      saved_qt1_dx_q           <= qt1_dx;
      saved_qt1_off_q          <= qt1_off;
    end
  end

  always_ff @(posedge clk) begin
    if (qt_calc_en) begin
      saved_qt2_idx_q          <= qt2_idx;
      saved_qt2_kx_q           <= qt2_kx;
      saved_qt2_kx_last_q      <= qt2_kx_last;
      saved_qt2_ch_rem_q       <= saved_q0_ch_rem_q;
      saved_qt2_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
      saved_qt2_dy_q           <= qt2_dy;
      saved_qt2_dx_q           <= qt2_dx;
      saved_qt2_off_q          <= qt2_off;
    end
  end

  always_ff @(posedge clk) begin
    if ((st_q == ST_STREAM) && t_new_p_q) begin
      saved_qf_idx_q          <= saved_q0_idx_q;
      saved_qf_kx_q           <= saved_q0_kx_q;
      saved_qf_kx_last_q      <= saved_q0_kx_last_q;
      saved_qf_ch_rem_q       <= saved_q0_ch_rem_q;
      saved_qf_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
      saved_qf_dy_q           <= saved_q0_dy_q;
      saved_qf_dx_q           <= saved_q0_dx_q;
      saved_qf_off_q          <= saved_q0_off_q;
    end
  end

  always_ff @(posedge clk) begin
    if ((st_q == ST_STREAM) && t_new_p_q && (saved_p0_ox_q == 16'd0)) begin
      saved_qrow_idx_q          <= saved_q0_idx_q;
      saved_qrow_kx_q           <= saved_q0_kx_q;
      saved_qrow_kx_last_q      <= saved_q0_kx_last_q;
      saved_qrow_ch_rem_q       <= saved_q0_ch_rem_q;
      saved_qrow_ch_rem_hi_nz_q <= saved_q0_ch_rem_hi_nz_q;
      saved_qrow_dy_q           <= saved_q0_dy_q;
      saved_qrow_dx_q           <= saved_q0_dx_q;
      saved_qrow_off_q          <= saved_q0_off_q;
    end
  end

  // Stage 0 行坐标 cur_p_* 洁净 CE
  wire cur_p_en = load_hit_tile || init_a_done || stream_row_wrap;
  always_ff @(posedge clk) begin
    if (cur_p_en) begin
      if (load_hit_tile) begin
        cur_row_q     <= '0;
        cur_ox_q      <= sel_p_ox;
        cur_ox_last_q <= sel_p_ox_last;
        cur_iy_q      <= sel_p_iy;
        cur_ix_q      <= sel_p_ix;
        cur_p_addr_q  <= sel_p_addr;
      end else if (init_a_done) begin
        cur_row_q     <= '0;
        cur_ox_q      <= saved_p0_ox_q;
        cur_ox_last_q <= (saved_p0_ox_q == output_w_m1_q);
        cur_iy_q      <= saved_p0_iy_q;
        cur_ix_q      <= saved_p0_ix_q;
        cur_p_addr_q  <= saved_p0_addr_q;
      end else begin
        cur_row_q     <= cur_row_q + RW'(1);
        cur_ox_q      <= nxt_ox;
        cur_ox_last_q <= nxt_ox_last;
        cur_iy_q      <= nxt_iy;
        cur_ix_q      <= nxt_ix;
        cur_p_addr_q  <= nxt_p_addr;
      end
    end
  end

  // Stage 0 活跃列剩余计数 cur_cols_rem_act_q 洁净 CE
  wire cur_act_en = load_hit_tile || init_a_done || stream_row_wrap || (stream_q_step && !s0_past_active);
  always_ff @(posedge clk) begin
    if (cur_act_en) begin
      if (load_hit_tile) begin
        cur_cols_rem_act_q <= tile_active_cols_c;
      end else if (init_a_done || stream_row_wrap) begin
        cur_cols_rem_act_q <= t_active_cols_q;
      end else begin
        cur_cols_rem_act_q <= nxt_cols_rem_act;
      end
    end
  end

  // Stage 0 列坐标与空间坐标 cur_q_* / cur_in_* 洁净 CE（cur_x_rem_hi_nz_q 仅 2:1 选通）
  // 解耦 cur_q_en 与 s0_row_done/s0_tile_last（tile 末拍退出 ST_STREAM 后 cur_* 为无关态），切断 17 级 CE 路径
  wire cur_q_en = (tq_pop_idle && tile_desc_ok && hit_p_any_q && hit_q_any_q) || init_a_done || ((st_q == ST_STREAM) && s0_can_advance);
  always_ff @(posedge clk) begin
    if (cur_q_en) begin
      cur_in_y_q        <= stream_q_step ? nxt_in_y          : (stream_row_wrap ? rw_in_y        : shared_init_in_y);
      cur_in_x_q        <= stream_q_step ? nxt_in_x          : (stream_row_wrap ? rw_in_x        : shared_init_in_x);
      cur_x_rem_m1_q    <= stream_q_step ? nxt_x_rem_m1      : (stream_row_wrap ? rw_x_rem_m1    : shared_init_x_rem_m1);
      cur_x_rem_hi_nz_q <= stream_q_step ? nxt_x_rem_hi_nz_c : (stream_row_wrap ? rw_x_rem_hi_nz : shared_init_x_rem_hi_nz);
      cur_kx_rem_m1_q   <= stream_q_step ? nxt_kx_rem_m1     : (stream_row_wrap ? rw_kx_rem_m1   : shared_kx_rem_m1);
      if (load_hit_tile) begin
        cur_col_q           <= '0;
        cur_cols_rem_tile_q <= tile_cols_eff;
        cur_kx_q            <= sel_q_kx;
        cur_kx_last_q       <= sel_q_kx_last;
        cur_ch_rem_q        <= sel_q_ch_rem;
        cur_ch_rem_hi_nz_q  <= sel_q_ch_rem_hi_nz;
        cur_q_off_q         <= sel_q_off;
        cur_byte_off_q      <= sel_p_addr[OFF_W-1:0] + sel_q_off[OFF_W-1:0];
      end else if (init_a_done) begin
        cur_col_q           <= '0;
        cur_cols_rem_tile_q <= t_cols_q;
        cur_kx_q            <= saved_q0_kx_q;
        cur_kx_last_q       <= (saved_q0_kx_q == kernel_w_m1_q);
        cur_ch_rem_q        <= saved_q0_ch_rem_q;
        cur_ch_rem_hi_nz_q  <= saved_q0_ch_rem_hi_nz_q;
        cur_q_off_q         <= saved_q0_off_q;
        cur_byte_off_q      <= saved_p0_addr_q[OFF_W-1:0] + saved_q0_off_q[OFF_W-1:0];
      end else if (stream_row_wrap) begin
        cur_col_q           <= '0;
        cur_cols_rem_tile_q <= t_cols_q;
        cur_kx_q            <= saved_q0_kx_q;
        cur_kx_last_q       <= saved_q0_kx_last_q;
        cur_ch_rem_q        <= saved_q0_ch_rem_q;
        cur_ch_rem_hi_nz_q  <= saved_q0_ch_rem_hi_nz_q;
        cur_q_off_q         <= saved_q0_off_q;
        cur_byte_off_q      <= nxt_p_addr[OFF_W-1:0] + saved_q0_off_q[OFF_W-1:0];
      end else begin
        cur_col_q           <= nxt_col;
        cur_cols_rem_tile_q <= nxt_cols_rem_tile;
        cur_kx_q            <= nxt_kx;
        cur_kx_last_q       <= nxt_kx_last;
        cur_ch_rem_q        <= nxt_ch_rem;
        cur_ch_rem_hi_nz_q  <= nxt_ch_rem_hi_nz;
        cur_q_off_q         <= nxt_q_off;
        cur_byte_off_q      <= cur_p_addr_q[OFF_W-1:0] + nxt_q_off[OFF_W-1:0];
      end
    end
  end

  // 其余配置预计算、共享乘法器、除模与首拍快照寄存器
  always_ff @(posedge clk) begin
    if (sp_req_fire) begin
      sp_r1_lane_q <= s0_sp_lane;
    end

    // 2 项移位寄存 Tile 输入队列数据通路（零读指针 MUX）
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
        if (tq_cnt_q == 2'd1) begin
          tq_head_q <= tq_in_desc;
        end else begin
          tq_head_q <= tq_next_q;
          tq_next_q <= tq_in_desc;
        end
      end
      default: ;
    endcase

    // 共享 4 级非级联乘法器数据通路（ST_CFG1 与 ST_INIT_A 复用）
    if (mul_issuing_q) begin
      sh_mul_a_q <= sh_mul_a_c;
      sh_mul_b_q <= sh_mul_b_c;
    end
    if (mul_v1_q) begin
      sh_mul_lo_q <= {17'd0, sh_mul_a_q[15:0]}  * {16'd0, sh_mul_b_q};
      sh_mul_hi_q <= {17'd0, sh_mul_a_q[31:16]} * {16'd0, sh_mul_b_q};
    end
    if (mul_v2_q) begin
      sh_mul_p_q[15:0]  <= sh_mul_lo_q[15:0];
      sh_mul_p_q[48:16] <= {16'd0, sh_mul_lo_q[32:16]} + sh_mul_hi_q;
    end

    // 合并 ST_IDLE 与 b2b_hit_ok 的首拍快照装载
    if (tile_accept) begin
      saved_p0_idx_q <= tq_head.p0;
      saved_q0_idx_q <= tq_head.q0;

      if (hit_p_any_q) begin
        saved_p0_ox_q      <= sel_p_ox;
        saved_p0_ox_last_q <= sel_p_ox_last;
        saved_p0_iy_q      <= sel_p_iy;
        saved_p0_ix_q      <= sel_p_ix;
        saved_p0_addr_q    <= sel_p_addr;
      end
      if (hit_q_any_q) begin
        saved_q0_kx_q           <= sel_q_kx;
        saved_q0_kx_last_q      <= sel_q_kx_last;
        saved_q0_ch_rem_q       <= sel_q_ch_rem;
        saved_q0_ch_rem_hi_nz_q <= sel_q_ch_rem_hi_nz;
        saved_q0_dy_q           <= sel_q_dy;
        saved_q0_dx_q           <= sel_q_dx;
        saved_q0_off_q          <= sel_q_off;
      end
    end

    // 主状态机配置与初始化数据通路
    case (st_q)
      ST_IDLE: begin
        if (tq_pop_idle && tile_desc_ok && !(hit_p_any_q && hit_q_any_q)) begin
          if (!hit_p_any_q) begin
            div_dividend <= tq_head.p0;
            div_divisor  <= c_q.output_w;
          end else begin
            div_dividend <= tq_head.q0;
            div_divisor  <= c_q.group_c;
          end
        end
      end

      ST_CFG1: begin
        if (mul_v3_q) begin
          unique case (mul_s3_q)
            4'd0:  red_len_q        <= sh_mul_p_q[31:0];
            4'd1:  output_w_m1_q    <= setup_addsub_res[15:0];
            4'd2:  kernel_w_m1_q    <= setup_addsub_res[15:0];
            4'd3: begin
              stride_x_bytes_q <= sh_mul_p_q[31:0];
              input_w_m1_q     <= setup_addsub_res[15:0];
            end
            4'd4: begin
              dil_x_2x_bytes_q <= {sh_mul_p_q[30:0], 1'b0};
              if (c_q.kernel_w != 16'd1) begin
                tap1_pix_off_q <= sh_mul_p_q[31:0];
              end
            end
            4'd5: begin
              pos_count_q  <= sh_mul_p_q[31:0];
              dil_x_wrap_q <= setup_addsub_res;
            end
            4'd6:  red_len_q        <= sh_mul_p_q[31:0];
            4'd9: begin
              dil_y_2x_bytes_q <= {sh_mul_p_q[30:0], 1'b0};
              if (c_q.kernel_w == 16'd1) begin
                tap1_pix_off_q <= sh_mul_p_q[31:0];
              end
            end
            4'd10: ox_wrap_bytes_q  <= setup_addsub_res;
            4'd11: kx_wrap_bytes_q  <= setup_addsub_res;
            default: ;
          endcase
        end
      end

      ST_CFG4: begin
        kx_wrap_bytes_q    <= setup_addsub_res;
        dil_x_wrap_hi_p1_q <= dil_x_wrap_q[31:5] + 27'd1;
        dil_x_wrap_hi_p2_q <= dil_x_wrap_q[31:5] + 27'd2;
        kx_wrap_plus_dx_q  <= kx_wrap_bytes_q + cfg_mem_rdb;
        kernel_w_m2_q     <= kernel_w_m1_q - 16'd1;
        kernel_w_eq1_q    <= (c_q.kernel_w == 16'd1);
        tap1_kx_last_q    <= (c_q.kernel_w <= 16'd2);
        pack_c1_en_q    <= !c_q.input_s16 && (c_q.dilation_w == 16'd1) &&
                           (c_q.kernel_w > 16'd1) && (c_q.kernel_w <= 16'd16) &&
                           (c_q.group_c == 16'd1) && (c_q.input_c == 16'd1);
        pack_c3_en_q    <= !c_q.input_s16 && (c_q.dilation_w == 16'd1) &&
                           (c_q.kernel_w > 16'd1) && (c_q.kernel_w <= 16'd16) &&
                           (c_q.group_c == 16'd3) && (c_q.input_c == 16'd3);
        group_c_hi_nz_q <= (|c_q.group_c[15:4]);
      end

      ST_CFG5: begin
        kx_wrap_hi_p1_q    <= kx_wrap_bytes_q[31:5] + 27'd1;
        kx_wrap_hi_p2_q    <= kx_wrap_bytes_q[31:5] + 27'd2;
      end

      ST_DIV_P: begin
        if (div_done) begin
          saved_p0_oy_q <= div_quot[15:0];
          saved_p0_ox_q <= div_rem;
          if (need_div_q_q) begin
            div_dividend <= saved_q0_idx_q;
            div_divisor  <= c_q.group_c;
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
        if (mul_v3_q) begin
          unique case (mul_s3_q)
            4'd0: begin
              saved_p0_iy_q   <= $signed(setup_addsub_res[17:0]);
              saved_p0_addr_q <= cfg_base_pad_q;
            end
            4'd1: begin
              saved_p0_ix_q   <= $signed(setup_addsub_res[17:0]);
            end
            4'd2: saved_p0_addr_q <= setup_addsub_res;
            4'd3: saved_p0_addr_q <= setup_addsub_res;
            4'd4: begin
              saved_q0_dy_q     <= $signed({2'b00, sh_mul_p_q[15:0]});
              saved_q0_off_q    <= init_ch_bytes;
              saved_q0_ch_rem_q <= setup_addsub_res[15:0];
            end
            4'd5: begin
              saved_q0_dx_q           <= $signed({2'b00, sh_mul_p_q[15:0]});
              saved_q0_ch_rem_hi_nz_q <= (|saved_q0_ch_rem_q[15:4]);
            end
            4'd6:    saved_q0_off_q <= setup_addsub_res;
            default: saved_q0_off_q <= setup_addsub_res;
          endcase
        end

        if (init_a_done) begin
          saved_p0_ox_last_q <= (saved_p0_ox_q == output_w_m1_q);
          saved_q0_kx_last_q <= (saved_q0_kx_q == kernel_w_m1_q);
        end
      end

      default: ;
    endcase
  end
endmodule

`default_nettype wire
