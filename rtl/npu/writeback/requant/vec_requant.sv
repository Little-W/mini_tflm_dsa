// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 主动 Fetch 窄流水重量化引擎：
// 1. 彻底移除内部 16 宽 requant_group_buffer 与 16 宽 dw_*_q / dw_busy_q 11 拍阻塞。
// 2. 按 p_compute_lanes (4 路 = 128-bit) 主动从 Shared PS SRAM (ps_result_ring_bridge) 逐拍流水拉取，
//    将计算阵列尺寸 SIZE (VLEN) 与量化并行度 p_compute_lanes 彻底解耦。
// 3. GEMM (WS / IS 转置) 与 VCE (DW_CONV_2D) 共用同一条窄 Fetch 流水线与 7 级计算通道；
//    DW 逐通道 (mul, right) 经 i_dw_param_we 复用空闲的 ws_mul_q/ws_amt_q 存储。
// 4. 支持 ENABLE_S16 门控 S16 标量宽模式控制与乘法器，并支持 VCE 标量旁路复用 lane 0。
module vec_requant #(
    parameter int BUS_WIDTH = 64,
    parameter int VLEN         = 16,
    parameter int REG_WIDTH    = 32,
    parameter int MAX_IA_REUSE = 32,
    parameter int unsigned ENABLE_PER_CHANNEL = 1,
    parameter int unsigned ENABLE_IS_MODE = 1,
    parameter bit ENABLE_S16 = 1'b1,
    parameter int unsigned p_compute_lanes = 8
) (
    input  wire logic clk,
    input  wire logic rst_n,

    // 配置
    input  wire logic               init_cfg,
    input  wire logic               cfg_per_channel,
    input  wire logic               cfg_dataflow_mode,
    input  wire logic               cfg_s16,
    input  wire logic signed [31:0] activation_min_in,
    input  wire logic signed [31:0] activation_max_in,
    input  wire logic signed [31:0] dst_offset_in,
    input  wire logic signed [31:0] multiplier_in,
    input  wire logic signed [31:0] shift_in,
    input  wire logic        [31:0] k,
    input  wire logic        [31:0] m,
    input  wire logic        [31:0] ia_reuse_num_in,

    // 量化参数装载请求与许可
    output wire logic                    load_quant_req,
    input  wire logic               load_quant_granted,
    output wire logic                    quant_params_valid,

    // 逐通道量化参数的 DMA 读取接口
    output wire logic                    dma_start,
    output wire logic [REG_WIDTH-1:0]    dma_base_addr,
    output wire logic [7:0]              dma_burst_len_m1,
    input  wire logic [BUS_WIDTH-1:0] dma_raw_data,
    input  wire logic               dma_raw_valid,

    // 主动窄 Fetch 接口（对接 ps_result_ring_bridge）
    input  wire logic               i_fetch_avail,
    input  wire logic               i_fetch_is_dw,
    input  wire logic [4:0]         i_fetch_dw_count,
    output wire logic                    o_fetch_req,
    output wire logic [3:0]              o_fetch_row_sel,
    output wire logic [1:0]              o_fetch_batch_sel,
    output wire logic                    o_fetch_row_done,
    output wire logic                    o_fetch_tile_done,
    output wire logic                    o_pipe_busy,
    input  wire logic               i_fetch_grant,
    input  wire logic               i_fetch_rsp_valid,
    input  wire logic signed [31:0] i_fetch_rsp_data [p_compute_lanes],
    input  wire logic               i_fetch_rsp_is_dw,

    // 与 i_fetch_rsp_valid 同拍对齐的 VCE 元数据 + DW 逐通道参数直装口
    input  wire logic               i_dw_meta_tag,
    input  wire logic [p_compute_lanes-1:0] i_dw_meta_mask,
    input  wire logic signed [31:0] i_dw_meta_offset,
    input  wire logic signed [31:0] i_dw_meta_min,
    input  wire logic signed [31:0] i_dw_meta_max,
    input  wire logic               i_dw_param_we      = 1'b0,
    input  wire logic               i_dw_param_wr_slot = 1'b0,
    input  wire logic               i_dw_param_rd_slot = 1'b0,
    input  wire logic signed [31:0] i_dw_param_mul [VLEN],
    input  wire logic [5:0]         i_dw_param_right [VLEN],

    // 共享 S16 标量宽模式接口（lane 0 独享，ENABLE_S16=0 时静态停用）
    input  wire logic               i_dw_enable,
    input  wire logic               i_s16_req_valid,
    input  wire logic               i_s16_flush,
    output wire logic                    o_s16_req_ready,
    output wire logic                    o_s16_idle,
    input  wire logic [4:0]         i_s16_req_tag,
    input  wire logic signed [63:0] i_s16_req_value,
    input  wire logic signed [31:0] i_s16_req_multiplier,
    input  wire logic signed [6:0]  i_s16_req_shift,
    input  wire logic signed [15:0] i_s16_req_minimum,
    input  wire logic signed [15:0] i_s16_req_maximum,
    output wire logic                    o_s16_rsp_valid,
    input  wire logic               i_s16_rsp_ready,
    output wire logic [4:0]              o_s16_rsp_tag,
    output wire logic signed [15:0]      o_s16_rsp_data,
    output wire logic                    o_s16_rsp_error,

    // VCE 标量旁路接口（与 GEMM/DW/S16 严格互斥，复用 lane 0 乘法/移位/舍入/钳位）
    input  wire logic               i_vec_scalar_en         = 1'b0,
    input  wire logic               i_vec_scalar_shift_only = 1'b0,
    input  wire logic signed [31:0] i_vec_scalar_value      = '0,
    input  wire logic signed [31:0] i_vec_scalar_multiplier = '0,
    input  wire logic [5:0]         i_vec_scalar_shift      = '0,
    input  wire logic               i_vec_scalar_sr_en      = 1'b0,
    input  wire logic [7:0]         i_vec_scalar_sr_rand8   = '0,
    input  wire logic signed [31:0] i_vec_scalar_offset     = '0,
    input  wire logic signed [31:0] i_vec_scalar_min        = '0,
    input  wire logic signed [31:0] i_vec_scalar_max        = '0,
    output wire logic signed [63:0]      o_vec_scalar_product,
    output wire logic signed [7:0]       o_vec_scalar_floor_s8,
    output wire logic signed [7:0]       o_vec_scalar_shift_rounded_s8,
    output wire logic signed [7:0]       o_vec_scalar_clamped_s8,

    // vector_engine 8 通道并行 ADD_S8 / ADD_S16 复用接口（与矩阵/DW/S16/标量严格互斥）
    input  wire logic               i_vec_add_en            = 1'b0,
    input  wire logic               i_vec_add_valid         = 1'b0,
    input  wire logic               i_vec_add_s16           = 1'b0,
    input  wire logic signed [31:0] i_vec_add_value [p_compute_lanes],
    input  wire logic signed [31:0] i_vec_add_multiplier    = 32'sd0,
    input  wire logic [5:0]         i_vec_add_shift         = 6'd0,
    input  wire logic signed [31:0] i_vec_add_offset        = 32'sd0,
    input  wire logic signed [31:0] i_vec_add_min           = 32'sd0,
    input  wire logic signed [31:0] i_vec_add_max           = 32'sd0,
    output wire logic signed [31:0] o_vec_add_rounded [p_compute_lanes],

    // 下游窄流直连握手接口（对接 requant_to_oa_packer）
    output wire logic                    o_out_valid,
    input  wire logic               i_out_ready,
    output wire logic signed [7:0]       o_out_s8  [p_compute_lanes],
    output wire logic signed [15:0]      o_out_s16 [p_compute_lanes],
    output wire logic [p_compute_lanes-1:0] o_out_mask,
    output wire logic                    o_out_s16_mode,
    output wire logic                    o_out_row_last,
    output wire logic                    o_out_is_dw,
    output wire logic                    o_out_dw_tag,
    output wire logic                    o_out_half_lanes
);
    localparam int p_stages       = requant_pkg::REQUANT_LATENCY;
    localparam int BYTES_PER_WORD = REG_WIDTH / 8;
    localparam int QBUF_DEPTH     = VLEN * MAX_IA_REUSE;
    localparam int QBUF_IDX_W     = (QBUF_DEPTH <= 1) ? 1 : $clog2(QBUF_DEPTH);
    localparam int VLEN_SHIFT     = $clog2(VLEN);
    localparam int VLEN_CNT_W     = (VLEN <= 1) ? 1 : $clog2(VLEN + 1);
    localparam int VLEN_IDX_W     = (VLEN <= 1) ? 1 : $clog2(VLEN);
    localparam int TILE_CNT_W     = (REG_WIDTH < 16) ? REG_WIDTH : 16;
    localparam int PARAM_BANKS    = BUS_WIDTH / 32;
    localparam int LANE_SHIFT     = (p_compute_lanes <= 1) ? 0 : $clog2(p_compute_lanes);
    localparam int IS_BANKS       = p_compute_lanes;
    localparam int IS_BANK_DEPTH  = (QBUF_DEPTH + IS_BANKS - 1) / IS_BANKS;
    localparam int IS_BANK_ADDR_W = (IS_BANK_DEPTH <= 1) ? 1 : $clog2(IS_BANK_DEPTH);

    typedef logic [TILE_CNT_W-1:0] tile_idx_t;

    // ----------------------------
    // 配置寄存
    // ----------------------------
    logic s16_mode;
    logic serial_per_channel_q;
    logic signed [31:0] pt_multiplier_r, pt_shift_r;
    logic signed [31:0] pt_product_multiplier_r;
    logic [6:0]         pt_product_amount_r;
    logic signed [31:0] activation_min_r, activation_max_r, dst_offset_r;
    logic [31:0]        k_r, ia_reuse_num_r;
    logic               has_tiles_r;
    tile_idx_t          ia_reuse_mask_tile_r;
    logic               is_mode_r;
    tile_idx_t          num_row_tiles_next, num_col_tiles_next;
    tile_idx_t          last_row_tile, last_col_tile;
    logic [4:0]         last_row_need_r, last_col_need_r;

    assign num_row_tiles_next = (k == 0) ? '0 : tile_idx_t'((k + VLEN - 1) >> VLEN_SHIFT);
    assign num_col_tiles_next = (m == 0) ? '0 : tile_idx_t'((m + VLEN - 1) >> VLEN_SHIFT);

    wire logic cfg_per_channel_eff = (ENABLE_PER_CHANNEL != 0) ?
        (init_cfg ? cfg_per_channel : serial_per_channel_q) : 1'b0;
    wire logic cfg_dataflow_mode_eff = (ENABLE_IS_MODE != 0) ? cfg_dataflow_mode : 1'b0;

    assign pt_product_multiplier_r = requant_pkg::requant_prepare_multiplier(pt_multiplier_r, s16_mode);
    assign pt_product_amount_r     = requant_pkg::requant_prepare_amount(pt_shift_r, s16_mode);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s16_mode             <= 1'b0;
            serial_per_channel_q <= 1'b0;
            has_tiles_r          <= 1'b0;
            is_mode_r            <= 1'b0;
        end else if (init_cfg) begin
            s16_mode             <= ENABLE_S16 && cfg_s16;
            serial_per_channel_q <= cfg_per_channel;
            has_tiles_r          <= (k != 32'd0) && (m != 32'd0);
            is_mode_r            <= cfg_dataflow_mode_eff;
        end
    end

    // Pure job-configuration payload registers loaded on init_cfg before use; no async reset.
    always_ff @(posedge clk) begin
        if (init_cfg) begin
            pt_multiplier_r      <= multiplier_in;
            pt_shift_r           <= shift_in;
            activation_min_r     <= activation_min_in;
            activation_max_r     <= activation_max_in;
            dst_offset_r         <= dst_offset_in;
            k_r                  <= k;
            ia_reuse_num_r       <= (ia_reuse_num_in == 32'd0) ? 32'd1 : ia_reuse_num_in;
            ia_reuse_mask_tile_r <= (ia_reuse_num_in <= 32'd1) ? '0 : tile_idx_t'(ia_reuse_num_in - 32'd1);
            last_row_tile        <= (num_row_tiles_next == '0) ? '0 : (num_row_tiles_next - tile_idx_t'(1));
            last_col_tile        <= (num_col_tiles_next == '0) ? '0 : (num_col_tiles_next - tile_idx_t'(1));
            last_row_need_r      <= (k == 32'd0) ? 5'd0 :
                ((k[VLEN_SHIFT-1:0] == '0) ? 5'(VLEN) : 5'(k[VLEN_SHIFT-1:0]));
            last_col_need_r      <= (m == 32'd0) ? 5'd0 :
                ((m[VLEN_SHIFT-1:0] == '0) ? 5'(VLEN) : 5'(m[VLEN_SHIFT-1:0]));
            last_row_m1_r        <= (k == 32'd0) ? 4'd0 :
                ((k[VLEN_SHIFT-1:0] == '0) ? 4'(VLEN - 1) : 4'(k[VLEN_SHIFT-1:0] - 1'b1));
            last_col_m1_r        <= (m == 32'd0) ? 4'd0 :
                ((m[VLEN_SHIFT-1:0] == '0) ? 4'(VLEN - 1) : 4'(m[VLEN_SHIFT-1:0] - 1'b1));
            last_row_batch_r     <= (k == 32'd0) ? 2'd0 :
                ((k[VLEN_SHIFT-1:0] == '0) ? 2'((VLEN - 1) >> LANE_SHIFT) : 2'((k[VLEN_SHIFT-1:0] - 1'b1) >> LANE_SHIFT));
            last_col_batch_r     <= (m == 32'd0) ? 2'd0 :
                ((m[VLEN_SHIFT-1:0] == '0) ? 2'((VLEN - 1) >> LANE_SHIFT) : 2'((m[VLEN_SHIFT-1:0] - 1'b1) >> LANE_SHIFT));
        end
    end

    // ----------------------------
    // 参数装载状态机与分块坐标
    // ----------------------------
    typedef enum logic [1:0] {
        IDLE,
        LOAD,
        COMPUTE
    } state_e;
    state_e state;

    typedef enum logic [0:0] {
        PH_MUL   = 1'b0,
        PH_SHIFT = 1'b1
    } phase_e;
    phase_e load_phase;

    tile_idx_t tile_col, tile_row;
    tile_idx_t reuse_group_base_row, row_offset_in_group;
    logic [31:0] lane_need_cur, rows_need_cur, group_rows_need_cur;
    logic [31:0] quant_need_cur, quant_tile_idx_cur;
    logic [31:0] load_offset, quant_need_load_r;
    tile_idx_t   quant_tile_idx_load_r;
    logic [VLEN_CNT_W-1:0] rd_beats_cnt, beats_expect, cmd_beats_expect_r;
    logic cmd_busy, cmd_valid_r, cmd_has_more_r, load_meta_valid, all_tiles_done;
    logic [REG_WIDTH-1:0] cmd_base_addr_r;
    logic load_quant_req_q, quant_params_valid_q;
    logic [7:0] cmd_burst_len_m1_r;

    logic [3:0] last_row_m1_r, last_col_m1_r;
    logic [1:0] last_row_batch_r, last_col_batch_r;
    logic cur_last_row_tile_q, cur_last_col_tile_q, cur_last_row_in_group_q;
    wire logic cur_last_row_tile     = cur_last_row_tile_q;
    wire logic cur_last_col_tile     = cur_last_col_tile_q;
    wire logic cur_last_row_in_group = cur_last_row_in_group_q;
    logic next_last_row_tile, next_last_col_tile, next_last_row_in_group, unused_last_col_group;

    tile_idx_t reuse_group_base_row_q;
    assign reuse_group_base_row = reuse_group_base_row_q;
    assign row_offset_in_group  = tile_row & ia_reuse_mask_tile_r;

    logic [31:0] reuse_group_row_start, reuse_group_capacity;
    logic [31:0] group_rows_difference;
    logic        unused_group_rows_carry, group_rows_capacity_exceeds;
    tile_idx_t   next_tile_row_cur, next_tile_col_cur;
    logic        final_tile_cur, next_same_quant_group_cur;

    assign reuse_group_row_start = REG_WIDTH'(reuse_group_base_row) << VLEN_SHIFT;
    assign reuse_group_capacity  = ia_reuse_num_r << VLEN_SHIFT;
    // Low VLEN_SHIFT bits of reuse_group_row_start are zero; split upper subtraction 14/14 borrow-select.
    if (REG_WIDTH > VLEN_SHIFT + 4) begin : g_group_diff_split
        localparam int unsigned DIFF_HI_W = REG_WIDTH - VLEN_SHIFT;
        localparam int unsigned DIFF_LO_W = DIFF_HI_W / 2;
        localparam int unsigned DIFF_UP_W = DIFF_HI_W - DIFF_LO_W;
        wire logic [DIFF_HI_W-1:0] diff_a = k_r[REG_WIDTH-1:VLEN_SHIFT];
        wire logic [DIFF_HI_W-1:0] diff_b = reuse_group_row_start[REG_WIDTH-1:VLEN_SHIFT];
        wire logic [DIFF_LO_W:0]   diff_lo  = {1'b0, diff_a[DIFF_LO_W-1:0]} - {1'b0, diff_b[DIFF_LO_W-1:0]};
        wire logic [DIFF_UP_W-1:0] diff_hi0 = diff_a[DIFF_HI_W-1:DIFF_LO_W] - diff_b[DIFF_HI_W-1:DIFF_LO_W];
        wire logic [DIFF_UP_W-1:0] diff_hi1 = diff_a[DIFF_HI_W-1:DIFF_LO_W] + ~diff_b[DIFF_HI_W-1:DIFF_LO_W];
        assign group_rows_difference = {diff_lo[DIFF_LO_W] ? diff_hi1 : diff_hi0, diff_lo[DIFF_LO_W-1:0], k_r[VLEN_SHIFT-1:0]};
        assign unused_group_rows_carry = 1'b0;
    end else begin : g_group_diff_flat
        assign {unused_group_rows_carry, group_rows_difference} = {1'b0, k_r} - {1'b0, reuse_group_row_start};
    end
    // Low VLEN_SHIFT bits of reuse_group_row_start and reuse_group_capacity are zero,
    // so (S + C) > k_r <=> (S_hi + C_hi) > k_r_hi <=> (S_hi + C_hi + ~k_r_hi) >= 2^HI_W.
    // Single 3:2 CSA + narrow carry chain eliminates the 33-bit adder->comparator cascade.
    if (REG_WIDTH > VLEN_SHIFT) begin : g_group_cap_csa
        localparam int unsigned CAP_HI_W = REG_WIDTH - VLEN_SHIFT;
        wire logic [CAP_HI_W-1:0] cap_a  = reuse_group_row_start[REG_WIDTH-1:VLEN_SHIFT];
        wire logic [CAP_HI_W-1:0] cap_b  = reuse_group_capacity[REG_WIDTH-1:VLEN_SHIFT];
        wire logic [CAP_HI_W-1:0] cap_nk = ~k_r[REG_WIDTH-1:VLEN_SHIFT];
        wire logic [CAP_HI_W-1:0] cap_s  = cap_a ^ cap_b ^ cap_nk;
        wire logic [CAP_HI_W-1:0] cap_c  = (cap_a & cap_b) | (cap_a & cap_nk) | (cap_b & cap_nk);
        localparam int unsigned CAP_LO_W = CAP_HI_W / 2;
        localparam int unsigned CAP_UP_W = CAP_HI_W - CAP_LO_W;
        wire logic [CAP_LO_W:0] cap_lo  = {1'b0, cap_s[CAP_LO_W-1:0]} + {1'b0, cap_c[CAP_LO_W-2:0], 1'b0};
        wire logic cap_hi0_co = (cap_s[CAP_HI_W-1:CAP_LO_W] >  ~cap_c[CAP_HI_W-2:CAP_LO_W-1]);
        wire logic cap_hi1_co = (cap_s[CAP_HI_W-1:CAP_LO_W] >= ~cap_c[CAP_HI_W-2:CAP_LO_W-1]);
        assign group_rows_capacity_exceeds = cap_c[CAP_HI_W-1] | (cap_lo[CAP_LO_W] ? cap_hi1_co : cap_hi0_co);
        wire logic _unused_cap_sum = &{1'b0, cap_lo[CAP_LO_W-1:0]};
    end else begin : g_group_cap_gen
        assign group_rows_capacity_exceeds =
            ({1'b0, reuse_group_row_start} + {1'b0, reuse_group_capacity}) > {1'b0, k_r};
    end

    // Split k_r <= reuse_group_row_start into two parallel 14-bit halves (low VLEN_SHIFT bits of start are 0).
    logic group_rows_k_le_start;
    if (REG_WIDTH > VLEN_SHIFT + 4) begin : g_k_le_start_split
        localparam int unsigned KLE_HI_W = REG_WIDTH - VLEN_SHIFT;
        localparam int unsigned KLE_LO_W = KLE_HI_W / 2;
        wire logic [KLE_HI_W-1:0] kle_k = k_r[REG_WIDTH-1:VLEN_SHIFT];
        wire logic [KLE_HI_W-1:0] kle_s = reuse_group_row_start[REG_WIDTH-1:VLEN_SHIFT];
        wire logic kle_up_lt = kle_k[KLE_HI_W-1:KLE_LO_W] < kle_s[KLE_HI_W-1:KLE_LO_W];
        wire logic kle_up_eq = kle_k[KLE_HI_W-1:KLE_LO_W] == kle_s[KLE_HI_W-1:KLE_LO_W];
        wire logic kle_lo_lt = kle_k[KLE_LO_W-1:0] < kle_s[KLE_LO_W-1:0];
        wire logic kle_lo_eq = kle_k[KLE_LO_W-1:0] == kle_s[KLE_LO_W-1:0];
        wire logic kle_low_z = (k_r[VLEN_SHIFT-1:0] == '0);
        assign group_rows_k_le_start = kle_up_lt || (kle_up_eq && (kle_lo_lt || (kle_lo_eq && kle_low_z)));
    end else begin : g_k_le_start_flat
        assign group_rows_k_le_start = (k_r <= reuse_group_row_start);
    end

    always_comb begin
        logic step_row_in_group, step_col_in_group, step_next_group;
        lane_need_cur = !has_tiles_r ? 32'd0 :
            (cur_last_col_tile ? {27'd0, last_col_need_r} : 32'(VLEN));
        rows_need_cur = !has_tiles_r ? 32'd0 :
            (cur_last_row_tile ? {27'd0, last_row_need_r} : 32'(VLEN));

        group_rows_need_cur = group_rows_k_le_start ? 32'd0 :
            !group_rows_capacity_exceeds ? reuse_group_capacity : group_rows_difference;
        quant_need_cur     = is_mode_r ? group_rows_need_cur : lane_need_cur;
        quant_tile_idx_cur = is_mode_r ? 32'(reuse_group_base_row) : 32'(tile_col);

        step_row_in_group = !cur_last_row_in_group;
        step_col_in_group = cur_last_row_in_group && !cur_last_col_tile;
        step_next_group   = cur_last_row_in_group && cur_last_col_tile && !cur_last_row_tile;

        if (step_row_in_group) begin
            next_tile_row_cur = tile_row + tile_idx_t'(1);
            next_tile_col_cur = tile_col;
        end else if (step_col_in_group) begin
            next_tile_row_cur = reuse_group_base_row;
            next_tile_col_cur = tile_col + tile_idx_t'(1);
        end else if (step_next_group) begin
            next_tile_row_cur = reuse_group_base_row + tile_idx_t'(ia_reuse_num_r);
            next_tile_col_cur = '0;
        end else begin
            next_tile_row_cur = '0;
            next_tile_col_cur = '0;
        end
        final_tile_cur            = cur_last_col_tile && cur_last_row_tile;
        next_same_quant_group_cur = step_row_in_group || (step_col_in_group && is_mode_r);
    end

    // 参数 DMA 命令计算
    logic [VLEN_CNT_W-1:0] chunk_words, burst_word_index;
    logic [7:0] burst_len_cur;
    logic cmd_has_more_prepare;
    logic [REG_WIDTH-1:0] dma_base_addr_cur;
    logic [31:0] load_next_offset;

    // Parallelize remaining_words underflow (Q < L), > VLEN (Q + ~L + (2^32 - VLEN) >= 2^33),
    // and narrow low-bit chunk calculation to break the 33-bit subtractor -> 32-bit comparator chain.
    localparam logic [31:0] REM_NEG_VLEN = 32'd0 - 32'(VLEN);
    wire logic        rem_hi_lt     = (quant_need_load_r[31:16] < load_offset[31:16]);
    wire logic        rem_hi_eq     = (quant_need_load_r[31:16] == load_offset[31:16]);
    wire logic        rem_lo_lt     = (quant_need_load_r[15:0]  < load_offset[15:0]);
    wire logic        rem_underflow = rem_hi_lt | (rem_hi_eq & rem_lo_lt);
    wire logic [31:0] rem_nl        = ~load_offset;
    wire logic [31:0] rem_csa_s     = quant_need_load_r ^ rem_nl ^ REM_NEG_VLEN;
    wire logic [31:0] rem_csa_c     = (quant_need_load_r & rem_nl) |
                                      (quant_need_load_r & REM_NEG_VLEN) |
                                      (rem_nl & REM_NEG_VLEN);
    wire logic [16:0] rem_csa_lo    = {1'b0, rem_csa_s[15:0]} + {1'b0, rem_csa_c[14:0], 1'b0};
    wire logic        rem_csa_hi0_co = (rem_csa_s[31:16] >  ~rem_csa_c[30:15]);
    wire logic        rem_csa_hi1_co = (rem_csa_s[31:16] >= ~rem_csa_c[30:15]);
    wire logic        rem_gt_vlen    = rem_csa_c[31] & (rem_csa_lo[16] ? rem_csa_hi1_co : rem_csa_hi0_co);
    wire logic [VLEN_CNT_W-1:0] rem_low =
        quant_need_load_r[VLEN_CNT_W-1:0] - load_offset[VLEN_CNT_W-1:0];
    wire logic _unused_rem_csa = &{1'b0, rem_csa_lo[15:0]};

    assign burst_word_index = rem_low - VLEN_CNT_W'(1);
    always_comb begin
        if (rem_underflow) begin
            chunk_words   = '0;
            burst_len_cur = 8'd0;
        end else if (rem_gt_vlen) begin
            chunk_words   = VLEN_CNT_W'(VLEN);
            burst_len_cur = 8'((VLEN - 1) / PARAM_BANKS);
        end else begin
            chunk_words   = rem_low;
            burst_len_cur = (rem_low != '0) ?
                8'(burst_word_index / PARAM_BANKS) : 8'd0;
        end
    end
    assign cmd_has_more_prepare = rem_gt_vlen;
    // 16/16 carry-select for load_next_offset (4 CARRY4s vs 8 CARRY4s).
    wire logic [16:0] lno_lo  = {1'b0, load_offset[15:0]} + 17'(beats_expect);
    wire logic [15:0] lno_hi1 = load_offset[31:16] + 16'd1;
    assign load_next_offset   = {lno_lo[16] ? lno_hi1 : load_offset[31:16], lno_lo[15:0]};

    // Combine pt_base + (quant_tile_idx_load_r * VLEN * BYTES_PER_WORD) + (load_offset * BYTES_PER_WORD)
    // into a single 3:2 CSA + 16/16 carry-select (4 CARRY4s vs 2 chained 32-bit adders).
    localparam int unsigned BYTE_SHIFT = $clog2(BYTES_PER_WORD);
    wire logic [31:0] dma_pt_base  = (load_phase == PH_MUL) ? 32'(pt_multiplier_r) : 32'(pt_shift_r);
    wire logic [31:0] dma_tile_off = {16'd0, quant_tile_idx_load_r} << (VLEN_SHIFT + BYTE_SHIFT);
    wire logic [31:0] dma_load_off = load_offset << BYTE_SHIFT;
    wire logic [31:0] dma_csa_sum  = dma_pt_base ^ dma_tile_off ^ dma_load_off;
    wire logic [31:0] dma_csa_cry  = ((dma_pt_base & dma_tile_off) | (dma_pt_base & dma_load_off) | (dma_tile_off & dma_load_off)) << 1;
    wire logic [16:0] dma_addr_lo  = {1'b0, dma_csa_sum[15:0]} + {1'b0, dma_csa_cry[15:0]};
    wire logic [15:0] dma_addr_hi0 = dma_csa_sum[31:16] + dma_csa_cry[31:16];
    wire logic [16:0] dma_addr_hi1_ext = {dma_csa_sum[31:16], 1'b1} + {dma_csa_cry[31:16], 1'b1};
    wire logic [15:0] dma_addr_hi1 = dma_addr_hi1_ext[16:1];
    wire logic _unused_dma_hi1_lsb = dma_addr_hi1_ext[0];
    assign dma_base_addr_cur = REG_WIDTH'({dma_addr_lo[16] ? dma_addr_hi1 : dma_addr_hi0, dma_addr_lo[15:0]});

    wire logic dma_start_hskd = (state == LOAD) && !cmd_busy && cmd_valid_r && load_quant_granted;
    wire logic rsp_hskd       = dma_raw_valid && cmd_busy;
    assign dma_start          = dma_start_hskd;
    assign dma_base_addr      = cmd_base_addr_r;
    assign dma_burst_len_m1   = cmd_burst_len_m1_r;
    assign load_quant_req     = load_quant_req_q;
    assign quant_params_valid = quant_params_valid_q;

    // ----------------------------
    // 逐通道参数存储：
    // - WS / VCE DW 模式：共用紧凑 16 项寄存器 (ws_mul_q / ws_amt_q)
    // - IS 模式：4-bank 同步 regfile，单周期并发读出 4 路 (mul, amt) 与 PS SRAM 1 拍读延迟完美对齐
    // ----------------------------
    wire logic [QBUF_IDX_W-1:0] quant_rsp_idx = QBUF_IDX_W'(load_offset + 32'(rd_beats_cnt));
    wire logic signed [31:0] parameter_product_multiplier [PARAM_BANKS];
    wire logic [6:0]         parameter_product_amount     [PARAM_BANKS];
    wire logic [QBUF_IDX_W-1:0] parameter_index           [PARAM_BANKS];

    for (genvar word = 0; word < PARAM_BANKS; word++) begin : g_param_prep
        wire logic signed [31:0] val = $signed(dma_raw_data[word*32 +: 32]);
        assign parameter_product_multiplier[word] = requant_pkg::requant_prepare_multiplier(val, s16_mode);
        assign parameter_product_amount[word]     = requant_pkg::requant_prepare_amount(val, s16_mode);
        assign parameter_index[word]              = quant_rsp_idx + QBUF_IDX_W'(word);
    end

    // 参数解包至参数表写端口的单拍流水寄存：切断 DMA 读返回到 u_is_mul/u_is_amt 的组合路径
    logic                        param_wr_vld_q;
    logic                        param_drain_q;
    logic                        param_wr_is_mode_q;
    logic                        param_wr_is_mul_q;
    logic [PARAM_BANKS-1:0]      param_wr_lane_en_q;
    logic [QBUF_IDX_W-1:0]       param_wr_idx_q [PARAM_BANKS];
    logic signed [31:0]          param_wr_mul_q [PARAM_BANKS];
    logic [6:0]                  param_wr_amt_q [PARAM_BANKS];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            param_wr_vld_q <= 1'b0;
        end else if (init_cfg) begin
            param_wr_vld_q <= 1'b0;
        end else begin
            param_wr_vld_q <= rsp_hskd;
        end
    end

    always_ff @(posedge clk) begin
        if (rsp_hskd) begin
            param_wr_is_mode_q <= is_mode_r;
            param_wr_is_mul_q  <= (load_phase == PH_MUL);
            for (int word = 0; word < PARAM_BANKS; word++) begin
                param_wr_lane_en_q[word] <= ((32'(rd_beats_cnt) + 32'(word)) < 32'(beats_expect));
                param_wr_idx_q[word]     <= parameter_index[word];
                param_wr_mul_q[word]     <= parameter_product_multiplier[word];
                param_wr_amt_q[word]     <= parameter_product_amount[word];
            end
        end
    end

    // WS / DW 共享紧凑存储（DW 槽 0 复用 ws_mul_q/ws_amt_q，槽 1 独立缓存以支持 2-entry DW 队列）
    logic signed [31:0] ws_mul_q       [VLEN];
    logic [6:0]         ws_amt_q       [VLEN];
    logic signed [31:0] dw_mul_slot1_q [VLEN];
    logic [5:0]         dw_amt_slot1_q [VLEN];
    always_ff @(posedge clk) begin
        if (i_dw_param_we) begin
            if (!i_dw_param_wr_slot) begin
                for (int lane = 0; lane < VLEN; lane++) begin
                    ws_mul_q[lane] <= i_dw_param_mul[lane];
                    ws_amt_q[lane] <= {1'b0, i_dw_param_right[lane]};
                end
            end else begin
                for (int lane = 0; lane < VLEN; lane++) begin
                    dw_mul_slot1_q[lane] <= i_dw_param_mul[lane];
                    dw_amt_slot1_q[lane] <= i_dw_param_right[lane];
                end
            end
        end else if (param_wr_vld_q && !param_wr_is_mode_q) begin
            for (int word = 0; word < PARAM_BANKS; word++) begin
                if (param_wr_lane_en_q[word]) begin
                    if (param_wr_is_mul_q) ws_mul_q[VLEN_IDX_W'(param_wr_idx_q[word])] <= param_wr_mul_q[word];
                    else                   ws_amt_q[VLEN_IDX_W'(param_wr_idx_q[word])] <= param_wr_amt_q[word];
                end
            end
        end
    end

    // IS p_compute_lanes-bank 同步参数表（按 row_offset_in_group 与 fetch_batch_q 并发读 p_compute_lanes 路）
    logic [1:0] fetch_batch_q;
    logic [IS_BANK_ADDR_W-1:0] is_param_rd_addr;
    assign is_param_rd_addr = IS_BANK_ADDR_W'((32'(row_offset_in_group) << (VLEN_IDX_W - LANE_SHIFT)) + 32'(fetch_batch_q));
    logic signed [31:0] is_bank_mul_rd [IS_BANKS];
    logic [6:0]         is_bank_amt_rd [IS_BANKS];

    for (genvar bank = 0; bank < IS_BANKS; bank++) begin : g_is_param_bank
        logic wr_en_mul, wr_en_amt;
        logic [IS_BANK_ADDR_W-1:0] wr_addr;
        logic signed [31:0] wr_mul;
        logic [6:0]         wr_amt;
        logic [31:0]        rd_mul_raw;
        logic [6:0]         rd_amt_raw;

        always_comb begin
            wr_en_mul = 1'b0;
            wr_en_amt = 1'b0;
            wr_addr   = '0;
            wr_mul    = '0;
            wr_amt    = '0;
            for (int word = 0; word < PARAM_BANKS; word++) begin
                if (param_wr_vld_q && param_wr_is_mode_q &&
                    param_wr_lane_en_q[word] &&
                    (int'(param_wr_idx_q[word]) % IS_BANKS) == bank) begin
                    wr_en_mul = param_wr_is_mul_q;
                    wr_en_amt = !param_wr_is_mul_q;
                    wr_addr   = IS_BANK_ADDR_W'(param_wr_idx_q[word] / IS_BANKS);
                    wr_mul    = param_wr_mul_q[word];
                    wr_amt    = param_wr_amt_q[word];
                end
            end
        end

        regfile #(
            .p_data_width(32), .p_depth(IS_BANK_DEPTH), .p_addr_width(IS_BANK_ADDR_W),
            .p_write_unit(32), .p_sync_read(1'b1)
        ) u_is_mul (
            .clk(clk), .i_wr_en(wr_en_mul), .i_wr_addr(wr_addr), .i_wr_data(wr_mul), .i_wr_mask(1'b1),
            .i_rd_en(i_fetch_grant && is_mode_r && !i_fetch_is_dw),
            .i_rd_addr(is_param_rd_addr), .o_rd_data(rd_mul_raw)
        );
        regfile #(
            .p_data_width(7), .p_depth(IS_BANK_DEPTH), .p_addr_width(IS_BANK_ADDR_W),
            .p_write_unit(7), .p_sync_read(1'b1)
        ) u_is_amt (
            .clk(clk), .i_wr_en(wr_en_amt), .i_wr_addr(wr_addr), .i_wr_data(wr_amt), .i_wr_mask(1'b1),
            .i_rd_en(i_fetch_grant && is_mode_r && !i_fetch_is_dw),
            .i_rd_addr(is_param_rd_addr), .o_rd_data(rd_amt_raw)
        );
        assign is_bank_mul_rd[bank] = $signed(rd_mul_raw);
        assign is_bank_amt_rd[bank] = rd_amt_raw;
    end

    // ----------------------------
    // S16 NMSIS 标量宽模式控制（lane 0 独享；ENABLE_S16=0 时完全门控裁剪）
    // ----------------------------
    logic s16_busy_q, s16_accept, s16_step, s16_lane_valid, s16_lane_error;
    logic signed [15:0] s16_lane_result;
    logic pipe_busy;

    generate
        if (ENABLE_S16) begin : g_s16_ctrl
            logic s16_response_q, s16_error_q;
            logic [4:0] s16_tag_q, s16_tag_pipe [p_stages];
            logic signed [15:0] s16_result_q;
            logic [31:0] s16_tags_q;
            logic [5:0]  s16_count_q;
            logic s16_response_fire;

            assign s16_step          = !s16_response_q || i_s16_rsp_ready;
            assign s16_response_fire = o_s16_rsp_valid && i_s16_rsp_ready;
            assign o_s16_idle        = !s16_busy_q;
            assign o_s16_rsp_valid   = s16_response_q && !init_cfg;
            assign o_s16_rsp_tag     = s16_tag_q;
            assign o_s16_rsp_data    = s16_result_q;
            assign o_s16_rsp_error   = s16_error_q;

            assign o_s16_req_ready = !init_cfg && !i_s16_flush && s16_step &&
                !(i_fetch_avail && !s16_busy_q) &&
                (!s16_tags_q[i_s16_req_tag] || (s16_response_fire && o_s16_rsp_tag == i_s16_req_tag)) &&
                (s16_busy_q || !pipe_busy);
            assign s16_accept = i_s16_req_valid && o_s16_req_ready;

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    s16_busy_q <= 1'b0; s16_response_q <= 1'b0; s16_tags_q <= '0; s16_count_q <= '0;
                end else if (init_cfg || (i_s16_flush && s16_busy_q)) begin
                    s16_busy_q <= 1'b0; s16_response_q <= 1'b0; s16_tags_q <= '0; s16_count_q <= '0;
                end else begin
                    if (s16_accept) s16_busy_q <= 1'b1;
                    if (s16_busy_q && s16_step) begin
                        s16_response_q <= s16_lane_valid;
                    end
                    for (int t = 0; t < 32; t++) begin
                        if (s16_accept && (i_s16_req_tag == 5'(t))) begin
                            s16_tags_q[t] <= 1'b1;
                        end else if (s16_response_fire && (o_s16_rsp_tag == 5'(t))) begin
                            s16_tags_q[t] <= 1'b0;
                        end
                    end
                    case ({s16_accept, s16_response_fire})
                        2'b10: s16_count_q <= s16_count_q + 6'd1;
                        2'b01: s16_count_q <= s16_count_q - 6'd1;
                        default: ;
                    endcase
                    if (s16_response_fire && s16_count_q == 6'd1 && !s16_accept) s16_busy_q <= 1'b0;
                end
            end
            always_ff @(posedge clk) begin
                if (s16_busy_q && s16_step && s16_lane_valid) begin
                    s16_result_q <= s16_lane_result;
                    s16_error_q  <= s16_lane_error;
                    s16_tag_q    <= s16_tag_pipe[p_stages-1];
                end
            end
            always_ff @(posedge clk) begin
                if (s16_step) begin
                    s16_tag_pipe[0] <= i_s16_req_tag;
                    for (int st = 1; st < p_stages; st++) s16_tag_pipe[st] <= s16_tag_pipe[st-1];
                end
            end
        end else begin : g_no_s16_ctrl
            assign s16_busy_q      = 1'b0;
            assign s16_accept      = 1'b0;
            assign s16_step        = 1'b0;
            assign o_s16_idle      = 1'b1;
            assign o_s16_req_ready = 1'b0;
            assign o_s16_rsp_valid = 1'b0;
            assign o_s16_rsp_tag   = '0;
            assign o_s16_rsp_data  = '0;
            assign o_s16_rsp_error = 1'b0;

            wire logic _unused_s16 = &{1'b0,
                i_s16_req_valid, i_s16_flush, i_s16_req_tag, i_s16_req_value,
                i_s16_req_multiplier, i_s16_req_shift, i_s16_req_minimum,
                i_s16_req_maximum, i_s16_rsp_ready, s16_lane_valid,
                s16_lane_error, s16_lane_result, pipe_busy
            };
        end
    endgenerate

    // ----------------------------
    // 主动 Fetch 调度与 1-Entry Skid Buffer
    // ----------------------------
    logic [3:0] fetch_row_q;
    logic       in_buf_valid_q;
    logic       skid_valid_q;
    logic       pipe_advance;

    // 当前分块的有效输出行数与列数（IS 模式下已由 bridge 转置：行=lane_need_cur，列=rows_need_cur）
    wire logic [4:0] gemm_out_cols = is_mode_r ? 5'(rows_need_cur) : 5'(lane_need_cur);
    localparam logic [3:0] FULL_TILE_M1    = 4'(VLEN - 1);
    localparam logic [1:0] FULL_TILE_BATCH = 2'((VLEN - 1) >> LANE_SHIFT);
    wire logic [3:0] cur_row_m1   = !has_tiles_r ? 4'd0 : (cur_last_row_tile ? last_row_m1_r    : FULL_TILE_M1);
    wire logic [3:0] cur_col_m1   = !has_tiles_r ? 4'd0 : (cur_last_col_tile ? last_col_m1_r    : FULL_TILE_M1);
    wire logic [1:0] cur_row_bt   = !has_tiles_r ? 2'd0 : (cur_last_row_tile ? last_row_batch_r : FULL_TILE_BATCH);
    wire logic [1:0] cur_col_bt   = !has_tiles_r ? 2'd0 : (cur_last_col_tile ? last_col_batch_r : FULL_TILE_BATCH);
    wire logic [1:0] gemm_last_batch = is_mode_r ? cur_row_bt : cur_col_bt;
    wire logic [3:0] gemm_last_row   = is_mode_r ? cur_col_m1 : cur_row_m1;
    wire logic [1:0] dw_last_batch      = (i_fetch_dw_count == 5'd0) ? 2'd0 : 2'((i_fetch_dw_count - 5'd1) >> LANE_SHIFT);

    wire logic gemm_params_ready = !cfg_per_channel_eff || quant_params_valid;
    wire logic can_fetch_dw      = i_fetch_avail && i_fetch_is_dw && i_dw_enable;
    wire logic can_fetch_gemm    = i_fetch_avail && !i_fetch_is_dw && !i_dw_enable &&
        has_tiles_r && !all_tiles_done && gemm_params_ready;

    assign o_fetch_req       = !init_cfg && !s16_busy_q && !skid_valid_q && pipe_advance &&
        (can_fetch_dw || can_fetch_gemm);
    assign o_fetch_row_sel   = fetch_row_q;
    assign o_fetch_batch_sel = fetch_batch_q;

    wire logic fetch_is_row_last = can_fetch_dw ? (fetch_batch_q == dw_last_batch) :
                                                  (fetch_batch_q == gemm_last_batch);
    wire logic fetch_is_tile_last = can_fetch_dw ? fetch_is_row_last :
        (fetch_is_row_last && (fetch_row_q == gemm_last_row));

    // WS/VCE 按行释放桥接读指针；IS 转置模式在整块最后 1 拍释放分块槽位
    assign o_fetch_row_done = (is_mode_r && !can_fetch_dw) ? fetch_is_tile_last : fetch_is_row_last;
    assign o_fetch_tile_done = fetch_is_tile_last;

    // 预归约分块推进使能与次态坐标，使晚到的 i_fetch_grant 仅经末级单级 LUT 进入 tile_row/tile_col CE
    wire logic      tile_adv_ready_pre  = ((state == COMPUTE) ||
                                           ((state == IDLE) && !all_tiles_done &&
                                            !(cfg_per_channel_eff && has_tiles_r && !quant_params_valid))) &&
                                          !i_fetch_is_dw && fetch_is_tile_last;
    wire logic      tile_col_adv_en_pre = tile_adv_ready_pre && (final_tile_cur || cur_last_row_in_group);
    wire tile_idx_t tile_row_adv_next   = final_tile_cur ? '0 : next_tile_row_cur;
    wire tile_idx_t tile_col_adv_next   = final_tile_cur ? '0 : next_tile_col_cur;
    wire logic      gemm_tile_advance   = i_fetch_grant && tile_adv_ready_pre;

    // Fetch 游标更新
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fetch_row_q   <= 4'd0;
            fetch_batch_q <= 2'd0;
        end else if (init_cfg) begin
            fetch_row_q   <= 4'd0;
            fetch_batch_q <= 2'd0;
        end else if (i_fetch_grant) begin
            if (fetch_is_row_last) begin
                fetch_batch_q <= 2'd0;
                if (can_fetch_dw || fetch_is_tile_last) begin
                    fetch_row_q <= 4'd0;
                end else begin
                    fetch_row_q <= fetch_row_q + 4'd1;
                end
            end else begin
                fetch_batch_q <= fetch_batch_q + 2'd1;
            end
        end
    end

    // 参数装载与分块坐标主状态机（控制状态保留异步复位，数据/地址/计数器无异步复位）
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state                 <= IDLE;
            load_phase            <= PH_MUL;
            quant_params_valid_q  <= 1'b0;
            param_drain_q         <= 1'b0;
            cmd_busy              <= 1'b0;
            cmd_valid_r           <= 1'b0;
            cmd_has_more_r        <= 1'b0;
            load_meta_valid       <= 1'b0;
            load_quant_req_q      <= 1'b0;
            all_tiles_done        <= 1'b0;
        end else if (init_cfg) begin
            state                 <= IDLE;
            load_phase            <= PH_MUL;
            quant_params_valid_q  <= cfg_per_channel_eff ? 1'b0 : 1'b1;
            param_drain_q         <= 1'b0;
            cmd_busy              <= 1'b0;
            cmd_valid_r           <= 1'b0;
            cmd_has_more_r        <= 1'b0;
            load_meta_valid       <= 1'b0;
            load_quant_req_q      <= 1'b0;
            all_tiles_done        <= 1'b0;
        end else begin
            case (state)
                IDLE: begin
                    cmd_busy     <= 1'b0;
                    cmd_valid_r  <= 1'b0;
                    if (all_tiles_done) begin
                        load_quant_req_q <= 1'b0;
                    end else if (cfg_per_channel_eff && has_tiles_r && !quant_params_valid) begin
                        load_quant_req_q <= 1'b1;
                        if (load_quant_granted) begin
                            load_phase      <= PH_MUL;
                            load_meta_valid <= 1'b0;
                            state           <= LOAD;
                        end
                    end else if (gemm_tile_advance) begin
                        all_tiles_done <= final_tile_cur;
                        if (final_tile_cur) begin
                            load_quant_req_q     <= 1'b0;
                            quant_params_valid_q <= cfg_per_channel_eff ? 1'b0 : 1'b1;
                            state                <= IDLE;
                        end else begin
                            if (!cfg_per_channel_eff || next_same_quant_group_cur) begin
                                state <= COMPUTE;
                            end else begin
                                load_quant_req_q     <= 1'b0;
                                load_meta_valid      <= 1'b0;
                                load_phase           <= PH_MUL;
                                quant_params_valid_q <= 1'b0;
                                state                <= LOAD;
                            end
                        end
                    end else if (i_fetch_grant && !i_fetch_is_dw) begin
                        state <= COMPUTE;
                    end
                end

                LOAD: begin
                    if (param_drain_q) begin
                        param_drain_q        <= 1'b0;
                        quant_params_valid_q <= 1'b1;
                        load_meta_valid      <= 1'b0;
                        state                <= IDLE;
                    end else if (!load_meta_valid) begin
                        load_meta_valid  <= 1'b1;
                        load_quant_req_q <= 1'b1;
                    end else if (!cmd_busy) begin
                        if (!cmd_valid_r) begin
                            cmd_valid_r      <= 1'b1;
                            cmd_has_more_r   <= cmd_has_more_prepare;
                            load_quant_req_q <= 1'b1;
                        end else begin
                            load_quant_req_q <= 1'b1;
                        end
                        if (dma_start_hskd) begin
                            cmd_busy         <= 1'b1;
                            cmd_valid_r      <= 1'b0;
                            load_quant_req_q <= 1'b0;
                        end
                    end

                    if (rsp_hskd && cmd_busy) begin
                        if ((rd_beats_cnt + VLEN_CNT_W'(PARAM_BANKS)) >= beats_expect) begin
                            cmd_busy <= 1'b0;
                            if (load_phase == PH_MUL) begin
                                if (!cmd_has_more_r) begin
                                    load_phase <= PH_SHIFT;
                                end
                            end else begin
                                if (!cmd_has_more_r) begin
                                    param_drain_q <= 1'b1;
                                end
                            end
                        end
                    end
                end

                COMPUTE: begin
                    load_phase <= PH_MUL;
                    if (gemm_tile_advance) begin
                        all_tiles_done <= final_tile_cur;
                        if (final_tile_cur) begin
                            load_quant_req_q     <= 1'b0;
                            quant_params_valid_q <= cfg_per_channel_eff ? 1'b0 : 1'b1;
                            state                <= IDLE;
                        end else begin
                            if (!cfg_per_channel_eff || next_same_quant_group_cur) begin
                                state <= COMPUTE;
                            end else begin
                                load_quant_req_q     <= 1'b0;
                                load_meta_valid      <= 1'b0;
                                load_phase           <= PH_MUL;
                                quant_params_valid_q <= 1'b0;
                                state                <= LOAD;
                            end
                        end
                    end
                end

                default: state <= IDLE;
            endcase
        end
    end

    // DMA 参数装载数据/地址/计数器寄存器（在 LOAD 流程中加载，无需异步复位）
    always_ff @(posedge clk) begin
        if (init_cfg) begin
            rd_beats_cnt          <= '0;
            cmd_base_addr_r       <= '0;
            cmd_burst_len_m1_r    <= '0;
            cmd_beats_expect_r    <= '0;
            quant_need_load_r     <= 32'd0;
            quant_tile_idx_load_r <= '0;
            load_offset           <= 32'd0;
        end else if (state == IDLE) begin
            rd_beats_cnt <= '0;
            if (!all_tiles_done && cfg_per_channel_eff && has_tiles_r && !quant_params_valid && load_quant_granted) begin
                load_offset <= 32'd0;
            end else if (!all_tiles_done && !(cfg_per_channel_eff && has_tiles_r && !quant_params_valid) &&
                         gemm_tile_advance && !final_tile_cur && cfg_per_channel_eff && !next_same_quant_group_cur) begin
                load_offset <= 32'd0;
            end
        end else if (state == LOAD) begin
            if (!load_meta_valid) begin
                quant_need_load_r     <= quant_need_cur;
                quant_tile_idx_load_r <= quant_tile_idx_cur;
                load_offset           <= 32'd0;
            end else if (!cmd_busy) begin
                if (!cmd_valid_r) begin
                    cmd_base_addr_r    <= dma_base_addr_cur;
                    cmd_burst_len_m1_r <= burst_len_cur;
                    cmd_beats_expect_r <= chunk_words;
                end
                if (dma_start_hskd) begin
                    rd_beats_cnt <= '0;
                    beats_expect <= cmd_beats_expect_r;
                end
            end

            if (rsp_hskd && cmd_busy) begin
                rd_beats_cnt <= rd_beats_cnt + VLEN_CNT_W'(PARAM_BANKS);
                if ((rd_beats_cnt + VLEN_CNT_W'(PARAM_BANKS)) >= beats_expect) begin
                    load_offset <= cmd_has_more_r ? load_next_offset : 32'd0;
                end
            end
        end else if (state == COMPUTE) begin
            if (gemm_tile_advance && !final_tile_cur && cfg_per_channel_eff && !next_same_quant_group_cur) begin
                load_offset <= 32'd0;
            end
        end
    end

    // 预计算下一分块边界标志并与 tile_row/tile_col 同拍寄存（0 周期开销，彻底打断 tile_col -> gemm_last_batch -> state 路径）
    requant_group_last #(.p_tile_width(TILE_CNT_W)) u_group_last_next (
        .i_row(tile_row_adv_next), .i_last_row(last_row_tile), .i_mask(ia_reuse_mask_tile_r),
        .o_last_tile(next_last_row_tile), .o_last_group(next_last_row_in_group)
    );
    requant_group_last #(.p_tile_width(TILE_CNT_W)) u_column_last_next (
        .i_row(tile_col_adv_next), .i_last_row(last_col_tile), .i_mask('0),
        .o_last_tile(next_last_col_tile), .o_last_group(unused_last_col_group)
    );

    wire logic init_single_row_tile = (num_row_tiles_next <= tile_idx_t'(1));
    wire logic init_single_col_tile = (num_col_tiles_next <= tile_idx_t'(1));
    wire logic init_single_group    = (ia_reuse_num_in <= 32'd1);

    // 分块坐标独立寄存（将 i_fetch_grant 隔离在末级 CE 门控，缩短关键路径尾部）
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cur_last_row_tile_q     <= 1'b1;
            cur_last_col_tile_q     <= 1'b1;
            cur_last_row_in_group_q <= 1'b1;
        end else if (init_cfg) begin
            cur_last_row_tile_q     <= init_single_row_tile;
            cur_last_col_tile_q     <= init_single_col_tile;
            cur_last_row_in_group_q <= init_single_row_tile || init_single_group;
        end else begin
            if (i_fetch_grant && tile_adv_ready_pre) begin
                cur_last_row_tile_q     <= next_last_row_tile;
                cur_last_row_in_group_q <= next_last_row_in_group;
            end
            if (i_fetch_grant && tile_col_adv_en_pre) begin
                cur_last_col_tile_q <= next_last_col_tile;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (init_cfg) begin
            tile_row               <= '0;
            tile_col               <= '0;
            reuse_group_base_row_q <= '0;
        end else begin
            if (i_fetch_grant && tile_adv_ready_pre) begin
                tile_row               <= tile_row_adv_next;
                reuse_group_base_row_q <= tile_row_adv_next & ~ia_reuse_mask_tile_r;
            end
            if (i_fetch_grant && tile_col_adv_en_pre) begin
                tile_col <= tile_col_adv_next;
            end
        end
    end

    // 与 SRAM 读响应同拍对齐的元数据寄存（在 i_fetch_grant 边沿采样）
    logic [p_compute_lanes-1:0] rsp_gemm_mask_q;
    logic                       rsp_row_last_q, rsp_s16_q;
    logic                       rsp_use_is_bank_q;
    logic signed [31:0]         rsp_ws_mul_q [p_compute_lanes];
    logic [6:0]                 rsp_ws_amt_q [p_compute_lanes];
    logic [4:0]                 ws_col_idx   [p_compute_lanes];

    always_comb begin
        for (int lane = 0; lane < p_compute_lanes; lane++) begin
            ws_col_idx[lane] = 5'((32'(fetch_batch_q) << LANE_SHIFT) + 32'(lane));
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rsp_gemm_mask_q   <= '0;
            rsp_row_last_q    <= 1'b0;
            rsp_s16_q         <= 1'b0;
            rsp_use_is_bank_q <= 1'b0;
        end else if (init_cfg) begin
            rsp_gemm_mask_q   <= '0;
            rsp_row_last_q    <= 1'b0;
            rsp_use_is_bank_q <= 1'b0;
        end else if (i_fetch_grant) begin
            rsp_row_last_q    <= fetch_is_row_last;
            rsp_s16_q         <= can_fetch_dw ? 1'b0 : s16_mode;
            rsp_use_is_bank_q <= (!can_fetch_dw) && cfg_per_channel_eff && is_mode_r;
            for (int lane = 0; lane < p_compute_lanes; lane++) begin
                rsp_gemm_mask_q[lane] <= (ws_col_idx[lane] < gemm_out_cols);
            end
        end
    end

    // Per-lane WS/DW parameter pipeline registers: pure data sampled on i_fetch_grant, no async reset.
    if (VLEN == 2 * p_compute_lanes) begin : g_rsp_ws_2bank
        for (genvar lane = 0; lane < p_compute_lanes; lane++) begin : g_lane
            wire logic signed [31:0] ws_mul_sel = fetch_batch_q[0] ? ws_mul_q[lane + p_compute_lanes] : ws_mul_q[lane];
            wire logic [6:0]         ws_amt_sel = fetch_batch_q[0] ? ws_amt_q[lane + p_compute_lanes] : ws_amt_q[lane];
            wire logic signed [31:0] dw1_mul_sel = fetch_batch_q[0] ? dw_mul_slot1_q[lane + p_compute_lanes] : dw_mul_slot1_q[lane];
            wire logic [5:0]         dw1_amt_sel = fetch_batch_q[0] ? dw_amt_slot1_q[lane + p_compute_lanes] : dw_amt_slot1_q[lane];
            always_ff @(posedge clk) begin
                if (i_fetch_grant) begin
                    if (can_fetch_dw && i_dw_param_rd_slot) begin
                        rsp_ws_mul_q[lane] <= dw1_mul_sel;
                        rsp_ws_amt_q[lane] <= {1'b0, dw1_amt_sel};
                    end else if (can_fetch_dw || (!is_mode_r && cfg_per_channel_eff)) begin
                        rsp_ws_mul_q[lane] <= ws_mul_sel;
                        rsp_ws_amt_q[lane] <= ws_amt_sel;
                    end else begin
                        rsp_ws_mul_q[lane] <= pt_product_multiplier_r;
                        rsp_ws_amt_q[lane] <= pt_product_amount_r;
                    end
                end
            end
        end
    end else begin : g_rsp_ws_gen
        always_ff @(posedge clk) begin
            if (i_fetch_grant) begin
                for (int lane = 0; lane < p_compute_lanes; lane++) begin
                    if (can_fetch_dw && i_dw_param_rd_slot) begin
                        rsp_ws_mul_q[lane] <= dw_mul_slot1_q[VLEN_IDX_W'(ws_col_idx[lane])];
                        rsp_ws_amt_q[lane] <= {1'b0, dw_amt_slot1_q[VLEN_IDX_W'(ws_col_idx[lane])]};
                    end else if (can_fetch_dw || (!is_mode_r && cfg_per_channel_eff)) begin
                        rsp_ws_mul_q[lane] <= ws_mul_q[VLEN_IDX_W'(ws_col_idx[lane])];
                        rsp_ws_amt_q[lane] <= ws_amt_q[VLEN_IDX_W'(ws_col_idx[lane])];
                    end else begin
                        rsp_ws_mul_q[lane] <= pt_product_multiplier_r;
                        rsp_ws_amt_q[lane] <= pt_product_amount_r;
                    end
                end
            end
        end
    end

    // 组合组装当前 SRAM 响应拍的完整运算操作数
    logic signed [31:0]         rsp_mul_eff  [p_compute_lanes];
    logic [6:0]                 rsp_amt_eff  [p_compute_lanes];
    logic [p_compute_lanes-1:0] rsp_mask_eff;
    logic signed [31:0]         rsp_offset_eff, rsp_min_eff, rsp_max_eff;

    always_comb begin
        rsp_mask_eff   = i_fetch_rsp_is_dw ? i_dw_meta_mask   : rsp_gemm_mask_q;
        rsp_offset_eff = i_fetch_rsp_is_dw ? i_dw_meta_offset : dst_offset_r;
        rsp_min_eff    = i_fetch_rsp_is_dw ? i_dw_meta_min    : activation_min_r;
        rsp_max_eff    = i_fetch_rsp_is_dw ? i_dw_meta_max    : activation_max_r;
        for (int lane = 0; lane < p_compute_lanes; lane++) begin
            if (rsp_use_is_bank_q) begin
                rsp_mul_eff[lane] = is_bank_mul_rd[lane];
                rsp_amt_eff[lane] = is_bank_amt_rd[lane];
            end else begin
                rsp_mul_eff[lane] = rsp_ws_mul_q[lane];
                rsp_amt_eff[lane] = rsp_ws_amt_q[lane];
            end
        end
    end

    // 2-Entry 全寄存输入缓冲（in_buf + skid，彻底消除 BRAM DOADO -> u_product 组合旁路）
    logic signed [31:0]         in_buf_data_q [p_compute_lanes];
    logic signed [31:0]         in_buf_mul_q  [p_compute_lanes];
    logic [6:0]                 in_buf_amt_q  [p_compute_lanes];
    logic [p_compute_lanes-1:0] in_buf_mask_q;
    logic signed [31:0]         in_buf_offset_q, in_buf_min_q, in_buf_max_q;
    logic                       in_buf_s16_q, in_buf_row_last_q;
    logic                       in_buf_is_dw_q, in_buf_dw_tag_q;

    logic signed [31:0]         skid_data_q   [p_compute_lanes];
    logic signed [31:0]         skid_mul_q    [p_compute_lanes];
    logic [6:0]                 skid_amt_q    [p_compute_lanes];
    logic [p_compute_lanes-1:0] skid_mask_q;
    logic signed [31:0]         skid_offset_q, skid_min_q, skid_max_q;
    logic                       skid_s16_q, skid_row_last_q;
    logic                       skid_is_dw_q, skid_dw_tag_q;

    wire logic in_buf_take = !in_buf_valid_q || pipe_advance;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            in_buf_valid_q <= 1'b0;
            skid_valid_q   <= 1'b0;
        end else if (init_cfg) begin
            in_buf_valid_q <= 1'b0;
            skid_valid_q   <= 1'b0;
        end else begin
            if (in_buf_take) begin
                if (skid_valid_q) begin
                    in_buf_valid_q <= 1'b1;
                    skid_valid_q   <= i_fetch_rsp_valid;
                end else begin
                    in_buf_valid_q <= i_fetch_rsp_valid;
                    skid_valid_q   <= 1'b0;
                end
            end else if (i_fetch_rsp_valid) begin
                skid_valid_q <= 1'b1;
            end
        end
    end
    wire logic in_buf_load = in_buf_take && (skid_valid_q || i_fetch_rsp_valid);
    wire logic skid_load   = i_fetch_rsp_valid && (!in_buf_take || skid_valid_q);
    always_ff @(posedge clk) begin
        if (in_buf_load) begin
            for (int lane = 0; lane < p_compute_lanes; lane++) begin
                in_buf_data_q[lane] <= skid_valid_q ? skid_data_q[lane] : i_fetch_rsp_data[lane];
                in_buf_mul_q[lane]  <= skid_valid_q ? skid_mul_q[lane]  : rsp_mul_eff[lane];
                in_buf_amt_q[lane]  <= skid_valid_q ? skid_amt_q[lane]  : rsp_amt_eff[lane];
            end
            in_buf_mask_q     <= skid_valid_q ? skid_mask_q     : rsp_mask_eff;
            in_buf_offset_q   <= skid_valid_q ? skid_offset_q   : rsp_offset_eff;
            in_buf_min_q      <= skid_valid_q ? skid_min_q      : rsp_min_eff;
            in_buf_max_q      <= skid_valid_q ? skid_max_q      : rsp_max_eff;
            in_buf_s16_q      <= skid_valid_q ? skid_s16_q      : rsp_s16_q;
            in_buf_row_last_q <= skid_valid_q ? skid_row_last_q : rsp_row_last_q;
            in_buf_is_dw_q    <= skid_valid_q ? skid_is_dw_q    : i_fetch_rsp_is_dw;
            in_buf_dw_tag_q   <= skid_valid_q ? skid_dw_tag_q   : i_dw_meta_tag;
        end
    end
    always_ff @(posedge clk) begin
        if (skid_load) begin
            for (int lane = 0; lane < p_compute_lanes; lane++) begin
                skid_data_q[lane] <= i_fetch_rsp_data[lane];
                skid_mul_q[lane]  <= rsp_mul_eff[lane];
                skid_amt_q[lane]  <= rsp_amt_eff[lane];
            end
            skid_mask_q     <= rsp_mask_eff;
            skid_offset_q   <= rsp_offset_eff;
            skid_min_q      <= rsp_min_eff;
            skid_max_q      <= rsp_max_eff;
            skid_s16_q      <= rsp_s16_q;
            skid_row_last_q <= rsp_row_last_q;
            skid_is_dw_q    <= i_fetch_rsp_is_dw;
            skid_dw_tag_q   <= i_dw_meta_tag;
        end
    end

    // 送入 7 级量化流水的有效数据全部由本地寄存头槽 in_buf_*_q 驱动
    wire logic                       in_beat_valid    = in_buf_valid_q;
    wire logic [p_compute_lanes-1:0] in_beat_mask     = in_buf_mask_q;
    wire logic signed [31:0]         in_beat_offset   = in_buf_offset_q;
    wire logic signed [31:0]         in_beat_min      = in_buf_min_q;
    wire logic signed [31:0]         in_beat_max      = in_buf_max_q;
    wire logic                       in_beat_s16      = in_buf_s16_q;
    wire logic                       in_beat_row_last = in_buf_row_last_q;
    wire logic                       in_beat_is_dw    = in_buf_is_dw_q;
    wire logic                       in_beat_dw_tag   = in_buf_dw_tag_q;

    // ----------------------------
    // 7 级共享计算流水线与边带元数据对齐
    // ----------------------------
    logic [p_stages-1:0]            pipe_valid_q;
    logic [p_compute_lanes-1:0]     pipe_mask_q     [p_stages];
    logic [p_stages-1:0]            pipe_s16_q;
    logic [p_stages-1:0]            pipe_row_last_q;
    logic [p_stages-1:0]            pipe_is_dw_q;
    logic [p_stages-1:0]            pipe_dw_tag_q;

    // 下游反压直接冻结整条 7 级流水线（气泡允许自然排空，避免假死锁）
    assign pipe_advance = !o_out_valid || i_out_ready;
    assign pipe_busy    = (|pipe_valid_q) || in_buf_valid_q || skid_valid_q || i_fetch_rsp_valid;
    assign o_pipe_busy  = pipe_busy;

    wire logic lane_en     = s16_busy_q ? s16_step : pipe_advance;
    wire logic lane_clear  = init_cfg || (i_s16_flush && s16_busy_q);
    wire logic lane_en_eff    = i_vec_add_en ? 1'b1 : lane_en;
    wire logic lane_clear_eff = i_vec_add_en ? 1'b0 : lane_clear;
    wire logic lane0_en       = (i_vec_scalar_en || i_vec_add_en) ? 1'b1 : lane_en;
    wire logic lane0_clear    = (i_vec_scalar_en || i_vec_add_en) ? 1'b0 : lane_clear;

    // 共享 bounds 移位链（全部 8 路 lane 复用，含 lane 0 S16 宽模式与 ADD_S8/S16 并行模式）
    wire logic s16_data_sel_top = ENABLE_S16 && (s16_busy_q || (i_s16_req_valid && !in_beat_valid));
    logic signed [31:0] ser_offset_pipe_q [p_stages-2];
    logic signed [31:0] ser_min_pipe_q    [p_stages-1];
    logic signed [31:0] ser_max_pipe_q    [p_stages-1];

    always_ff @(posedge clk) begin
        if (rst_n && lane_en_eff && !lane_clear_eff) begin
            ser_offset_pipe_q[0] <= i_vec_add_en ? (i_vec_add_s16 ? 32'sd0 : i_vec_add_offset) :
                ((s16_data_sel_top || in_beat_s16) ? 32'sd0 : in_beat_offset);
            ser_min_pipe_q[0]    <= i_vec_add_en ? i_vec_add_min :
                (s16_data_sel_top ? {{16{i_s16_req_minimum[15]}}, i_s16_req_minimum} : in_beat_min);
            ser_max_pipe_q[0]    <= i_vec_add_en ? i_vec_add_max :
                (s16_data_sel_top ? {{16{i_s16_req_maximum[15]}}, i_s16_req_maximum} : in_beat_max);
            for (int st = 1; st < p_stages-2; st++) ser_offset_pipe_q[st] <= ser_offset_pipe_q[st-1];
            for (int st = 1; st < p_stages-1; st++) begin
                ser_min_pipe_q[st] <= ser_min_pipe_q[st-1];
                ser_max_pipe_q[st] <= ser_max_pipe_q[st-1];
            end
        end
    end

    // 边带元数据 7 级流水对齐（仅 pipe_valid_q 保留异步复位/清零，其余边带移位链可映射为 SRL16E）
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pipe_valid_q <= '0;
        end else if (lane_clear) begin
            pipe_valid_q <= '0;
        end else if (pipe_advance && !s16_busy_q) begin
            pipe_valid_q <= {pipe_valid_q[p_stages-2:0], in_beat_valid};
        end
    end
    always_ff @(posedge clk) begin
        if (pipe_advance && !s16_busy_q) begin
            pipe_s16_q      <= {pipe_s16_q[p_stages-2:0],      in_beat_s16};
            pipe_row_last_q <= {pipe_row_last_q[p_stages-2:0], in_beat_row_last};
            pipe_is_dw_q    <= {pipe_is_dw_q[p_stages-2:0],    in_beat_is_dw};
            pipe_dw_tag_q   <= {pipe_dw_tag_q[p_stages-2:0],   in_beat_dw_tag};
            pipe_mask_q[0]  <= in_beat_mask;
            for (int st = 1; st < p_stages; st++) begin
                pipe_mask_q[st] <= pipe_mask_q[st-1];
            end
        end
    end

    // p_compute_lanes 路并行量化通道实例化
    logic lane_o_valid      [p_compute_lanes];
    logic lane_o_wide_error [p_compute_lanes];
    logic signed [7:0]  lane_o_s8  [p_compute_lanes];
    logic signed [15:0] lane_o_s16 [p_compute_lanes];

    for (genvar lane = 0; lane < p_compute_lanes; lane++) begin : g_compute_lane
        wire logic signed [31:0] lane_val_eff = in_buf_data_q[lane];
        wire logic signed [31:0] lane_mul_eff = in_buf_mul_q[lane];
        wire logic [6:0]         lane_amt_eff = in_buf_amt_q[lane];

        logic               lane_i_en, lane_i_clear;
        logic               lane_i_valid, lane_i_lane_enable, lane_i_s16, lane_i_wide_mode;
        logic signed [31:0] lane_i_value, lane_i_multiplier, lane_i_dst_offset;
        logic signed [31:0] lane_i_activation_min, lane_i_activation_max;
        logic [6:0]         lane_i_amount;
        logic signed [63:0] lane_i_wide_value;
        logic signed [6:0]  lane_i_wide_shift;

        logic signed [63:0] lane_scalar_product;
        logic signed [31:0] lane_o_rounded;
        logic signed [7:0]  lane_scalar_floor_s8;
        logic signed [7:0]  lane_scalar_shift_rounded_s8;
        logic signed [7:0]  lane_scalar_clamped_s8;

        if (lane == 0) begin : g_lane0
            wire logic s16_sel      = ENABLE_S16 && s16_accept;
            // Fast datapath select decoupled from o_s16_req_ready (exact whenever lane_i_valid=1):
            // s16_accept implies s16_busy_q || !in_beat_valid; !s16_busy_q && in_beat_valid forces 0.
            wire logic s16_data_sel = ENABLE_S16 && (s16_busy_q || (i_s16_req_valid && !in_beat_valid));
            assign lane_i_en             = lane0_en;
            assign lane_i_clear          = lane0_clear;
            assign lane_i_value          = i_vec_add_en ? i_vec_add_value[0] :
                (i_vec_scalar_en ? i_vec_scalar_value : lane_val_eff);
            assign lane_i_valid          = i_vec_add_en ? i_vec_add_valid :
                (i_vec_scalar_en ? 1'b0 : (s16_sel || (!s16_busy_q && in_beat_valid)));
            assign lane_i_lane_enable    = (i_vec_add_en || i_vec_scalar_en) ? 1'b1 :
                (s16_data_sel ? 1'b1 : in_beat_mask[0]);
            assign lane_i_s16            = i_vec_add_en ? i_vec_add_s16 :
                (i_vec_scalar_en ? 1'b0 : (s16_data_sel ? 1'b1 : in_beat_s16));
            assign lane_i_multiplier     = i_vec_add_en ? i_vec_add_multiplier :
                (i_vec_scalar_en ? i_vec_scalar_multiplier :
                (s16_data_sel ? i_s16_req_multiplier : lane_mul_eff));
            assign lane_i_amount         = i_vec_add_en ? {1'b0, i_vec_add_shift} :
                (i_vec_scalar_en ? {1'b0, i_vec_scalar_shift} :
                (s16_data_sel ? 7'(15 - $signed(i_s16_req_shift)) : lane_amt_eff));
            assign lane_i_dst_offset     = ser_offset_pipe_q[p_stages-3];
            assign lane_i_activation_min = ser_min_pipe_q[p_stages-2];
            assign lane_i_activation_max = ser_max_pipe_q[p_stages-2];
            assign lane_i_wide_mode      = (i_vec_add_en || i_vec_scalar_en) ? 1'b0 : s16_data_sel;
            assign lane_i_wide_value     = i_s16_req_value;
            assign lane_i_wide_shift     = i_s16_req_shift;

            assign s16_lane_valid  = lane_o_valid[0];
            assign s16_lane_error  = lane_o_wide_error[0];
            assign s16_lane_result = lane_o_s16[0];

            assign o_vec_scalar_product          = lane_scalar_product;
            assign o_vec_scalar_floor_s8         = lane_scalar_floor_s8;
            assign o_vec_scalar_shift_rounded_s8 = lane_scalar_shift_rounded_s8;
            assign o_vec_scalar_clamped_s8       = lane_scalar_clamped_s8;
        end else begin : g_lane_n
            assign lane_i_en             = lane_en_eff;
            assign lane_i_clear          = lane_clear_eff;
            assign lane_i_value          = i_vec_add_en ? i_vec_add_value[lane] : lane_val_eff;
            assign lane_i_valid          = i_vec_add_en ? i_vec_add_valid : (!s16_busy_q && in_beat_valid);
            assign lane_i_lane_enable    = i_vec_add_en ? 1'b1 : in_beat_mask[lane];
            assign lane_i_s16            = i_vec_add_en ? i_vec_add_s16 : in_beat_s16;
            assign lane_i_multiplier     = i_vec_add_en ? i_vec_add_multiplier : lane_mul_eff;
            assign lane_i_amount         = i_vec_add_en ? {1'b0, i_vec_add_shift} : lane_amt_eff;
            assign lane_i_dst_offset     = ser_offset_pipe_q[p_stages-3];
            assign lane_i_activation_min = ser_min_pipe_q[p_stages-2];
            assign lane_i_activation_max = ser_max_pipe_q[p_stages-2];
            assign lane_i_wide_mode      = 1'b0;
            assign lane_i_wide_value     = 64'sd0;
            assign lane_i_wide_shift     = 7'sd0;

            wire logic _unused_scalar_n = &{1'b0,
                lane_scalar_product,
                lane_scalar_floor_s8, lane_scalar_shift_rounded_s8,
                lane_scalar_clamped_s8
            };
        end

        requant_compute_lane #(
            .p_delayed_parameters   (1'b0),
            .p_enable_wide          ((lane == 0) && ENABLE_S16),
            .p_external_bounds      (1'b1),
            .p_enable_scalar_bypass (lane == 0)
        ) u_lane (
            .clk                       (clk),
            .rst_n                     (rst_n),
            .i_en                      (lane_i_en),
            .i_clear                   (lane_i_clear),
            .i_valid                   (lane_i_valid),
            .i_lane_enable             (lane_i_lane_enable),
            .i_value                   (lane_i_value),
            .i_wide_mode               (lane_i_wide_mode),
            .i_wide_value              (lane_i_wide_value),
            .i_wide_shift              (lane_i_wide_shift),
            .i_multiplier              (lane_i_multiplier),
            .i_amount                  (lane_i_amount),
            .i_s16                     (lane_i_s16),
            .i_dst_offset              (lane_i_dst_offset),
            .i_activation_min          (lane_i_activation_min),
            .i_activation_max          (lane_i_activation_max),
            .o_valid                   (lane_o_valid[lane]),
            .o_wide_error              (lane_o_wide_error[lane]),
            .o_s8                      (lane_o_s8[lane]),
            .o_s16                     (lane_o_s16[lane]),
            .i_scalar_bypass_en        ((lane == 0) ? i_vec_scalar_en         : 1'b0),
            .i_scalar_shift_only       ((lane == 0) ? i_vec_scalar_shift_only : 1'b0),
            .i_scalar_shift_val        ((lane == 0) ? i_vec_scalar_value      : 32'sd0),
            .i_scalar_sr_en            ((lane == 0) ? i_vec_scalar_sr_en      : 1'b0),
            .i_scalar_sr_rand8         ((lane == 0) ? i_vec_scalar_sr_rand8   : 8'd0),
            .i_scalar_offset           ((lane == 0) ? i_vec_scalar_offset     : 32'sd0),
            .i_scalar_min              ((lane == 0) ? i_vec_scalar_min        : 32'sd0),
            .i_scalar_max              ((lane == 0) ? i_vec_scalar_max        : 32'sd0),
            .o_scalar_product          (lane_scalar_product),
            .o_rounded                 (lane_o_rounded),
            .o_scalar_floor_s8         (lane_scalar_floor_s8),
            .o_scalar_shift_rounded_s8 (lane_scalar_shift_rounded_s8),
            .o_scalar_clamped_s8       (lane_scalar_clamped_s8)
        );

        assign o_out_s8[lane]          = lane_o_s8[lane];
        assign o_out_s16[lane]         = lane_o_s16[lane];
        assign o_vec_add_rounded[lane] = lane_o_rounded;
    end

    // 下游窄流输出
    assign o_out_valid     = pipe_valid_q[p_stages-1] && !s16_busy_q && !i_vec_add_en;
    assign o_out_mask      = pipe_mask_q[p_stages-1];
    assign o_out_s16_mode  = pipe_s16_q[p_stages-1];
    assign o_out_row_last = pipe_row_last_q[p_stages-1];
    assign o_out_is_dw      = pipe_is_dw_q[p_stages-1];
    assign o_out_dw_tag     = pipe_dw_tag_q[p_stages-1];
    assign o_out_half_lanes = 1'b0;

endmodule

`default_nettype wire
