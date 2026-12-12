// SPDX-License-Identifier: Apache-2.0
`default_nettype none

/* 按输出矩阵的行列布局接收直连打包流，生成带字节掩码的 DMA 写回命令（统一支持 GEMM 与 VCE 2D 写回）。 */
module oa_writer #(
    parameter int unsigned VLEN           = 16,
    parameter int unsigned REG_WIDTH      = 32,
    parameter int unsigned BUS_WIDTH      = 32,
    parameter int unsigned COUNT_WIDTH    = REG_WIDTH,
    parameter int unsigned ENABLE_IS_MODE = 1
) (
    input  wire logic clk,   /* 工作时钟 */
    input  wire logic rst_n, /* 低有效异步复位 */

    input  wire logic init_cfg,        /* 接收任务参数并初始化当前模块 */
    output wire logic      write_oa_req,    /* 请求共享 DMA 执行输出结果写回 */
    input  wire logic write_oa_granted, /* 输出写回请求已获得共享 DMA 授予 */

    input  wire logic [REG_WIDTH-1:0] dst_base,         /* 输出矩阵的首字节地址 */
    input  wire logic [REG_WIDTH-1:0] dst_row_stride_b, /* 输出矩阵相邻行的字节步长 */
    input  wire logic [REG_WIDTH-1:0] k,                /* 输出矩阵行数 */
    input  wire logic [REG_WIDTH-1:0] m,                /* 输出矩阵列数 */
    input  wire logic [REG_WIDTH-1:0] ia_reuse_num,     /* 一组输入缓存的复用矩阵块数 */
    input  wire logic                 is_mode,          /* 选择输入驻留数据流 */
    input  wire logic                 output_16bits,    /* 写回结果采用 16 位有符号格式 */

    input  wire logic                   output_valid, /* 当前输出数据拍有效 */
    output wire logic                        output_ready, /* 下游可接收当前输出数据拍 */
    input  wire logic [BUS_WIDTH/8-1:0] output_mask,  /* 当前输出拍的有效字节掩码 */
    input  wire logic [BUS_WIDTH-1:0]   output_data,  /* 当前输出拍的总线数据 */

    input  wire logic                   i_vce_mode,       /* 向量子系统 2D 写回模式使能 */
    input  wire logic                   i_vce_beat_valid, /* VCE 打包输出拍有效 */
    input  wire logic [REG_WIDTH-1:0]   i_vce_addr,       /* VCE 本次写回首字节地址 */
    input  wire logic [4:0]             i_vce_cols,       /* VCE 本次写回有效列数 */
    input  wire logic                   i_vce_tag,        /* VCE 写回事务标签 */
    input  wire logic                   i_vce_flush = 1'b0, /* VCE 任务结束刷新聚合缓冲 */
    output wire logic                        o_vce_idle,       /* VCE 写回与聚合缓冲全部空闲 */
    output wire logic                        o_vce_wr_done,    /* VCE 本次写回事务完成脉冲 */
    output wire logic                        o_vce_wr_tag,     /* VCE 已完成写回事务标签 */

    output wire logic                        dma_start,         /* DMA 接口：启动本次块传输 */
    output wire logic [REG_WIDTH-1:0]        dma_base_addr,     /* 本次输出写回的首字节地址 */
    output wire logic [REG_WIDTH-1:0]        dma_row_stride,    /* DMA 接口：相邻传输行的字节步长 */
    output wire logic [REG_WIDTH-1:0]        dma_rows_to_write, /* 本次输出写回命令的行数 */
    output wire logic [7:0]                  dma_burst_len_m1,  /* DMA 接口：每行突发传输拍数减一 */
    output wire logic [BUS_WIDTH-1:0]        dma_src_wdata,     /* DMA 接口：发送到写引擎的总线数据 */
    output wire logic [BUS_WIDTH/8-1:0]      dma_src_wmask,     /* DMA 接口：发送到写引擎的逐字节使能 */
    output wire logic                        dma_src_wvalid,    /* DMA 接口：待发送写数据有效 */
    input  wire logic                   dma_src_wready,    /* DMA 接口：写引擎可接收当前数据拍 */
    input  wire logic                   dma_busy,          /* DMA 接口：块传输正在执行 */
    input  wire logic                   dma_done,          /* DMA 接口：本次块传输完成 */

    output wire logic oa_calc_over /* 当前任务的全部输出结果已经写回 */
);

    localparam int unsigned BYTE_PER_BEAT = BUS_WIDTH / 8;
    localparam int unsigned VCOL_W        = $clog2(VLEN);
    localparam int unsigned LOG2_BPB      = $clog2(BYTE_PER_BEAT);
    localparam int unsigned TOTAL_BEATS_W = ((2 * (VCOL_W + 1)) < 9) ? 9 : (2 * (VCOL_W + 1));
    localparam int unsigned MAX_BEAT_BIT  = ((LOG2_BPB >= 1) && (VCOL_W >= (LOG2_BPB - 1)))
                                          ? (VCOL_W - (LOG2_BPB - 1)) : VCOL_W;
    localparam logic [VCOL_W:0] VLEN_COUNT = (VCOL_W + 1)'(VLEN);
    localparam int unsigned CNT_W         = (COUNT_WIDTH < 1) ? 1 : COUNT_WIDTH;
    localparam int unsigned ADDR_LOW_W    = (REG_WIDTH < 8) ? REG_WIDTH : 8;
    typedef logic [CNT_W-1:0] count_t;

    typedef enum logic [2:0] {
        S_IDLE,
        S_REQ,
        S_START,
        S_WRITE,
        S_DONE
    } state_t;

    (* fsm_encoding = "sequential" *) state_t state;

    logic [REG_WIDTH-1:0] cfg_dst_base;
    logic [REG_WIDTH-1:0] cfg_dst_row_stride_b;
    count_t               cfg_ia_reuse_num;
    logic                 cfg_has_tiles;
    logic                 cfg_is_mode;
    logic                 cfg_output_16bits;
    logic                 cfg_lat_tick;
    count_t               row_tiles_total;
    count_t               col_tiles_total;
    count_t               row_tiles_last_idx;
    count_t               col_tiles_last_idx;
    logic [VCOL_W:0]      k_last_valid;
    logic [VCOL_W:0]      m_last_valid;

    count_t               tile_row_idx;
    count_t               tile_col_idx;
    count_t               row_group_base_idx;
    count_t               row_group_next_base_idx;
    logic [VCOL_W:0]      rows_valid_cur_tile;
    logic [VCOL_W:0]      beats_per_row_cur_tile;
    logic                 coalesced_tile_q;
    logic [7:0]           coalesced_burst_len_m1_q;
    logic [REG_WIDTH-1:0] tile_base_addr_cur;
    logic [REG_WIDTH-1:0] row_addr_step_cur;
    logic [REG_WIDTH-1:0] col_addr_step_cur;
    logic [REG_WIDTH-1:0] group_row_addr_step_cur;
    logic [REG_WIDTH-1:0] row_group_base_addr_cur;
    logic [REG_WIDTH-1:0] column_base_addr;
    logic [REG_WIDTH-1:0] address_base, address_step;
    logic [REG_WIDTH-1:0] next_address_base, next_address_step;
    logic [REG_WIDTH-1:0] next_address;
    logic [ADDR_LOW_W-1:0] next_address_low;
    logic                 next_address_carry;
    logic                 unused_next_address_carry;
    logic                 tile_row_is_last;
    logic                 tile_col_is_last;
    logic                 dma_done_q;
    logic                 write_done;
    logic                 oa_calc_over_r;

    localparam int unsigned VCE_COAL_DEPTH = 16;
    localparam int unsigned VCE_COAL_IDX_W = $clog2(VCE_COAL_DEPTH);

    logic                 vce_active_q;
    logic [REG_WIDTH-1:0] vce_base_addr_q;
    logic [7:0]           vce_burst_len_m1_q;
    logic                 vce_tag_q;
    logic                 vce_wr_done_r;
    logic                 vce_wr_tag_r;
    logic [4:0]           vce_beats_calc;

    (* ram_style = "distributed" *) logic [BUS_WIDTH-1:0]     vce_coal_data_q [0:VCE_COAL_DEPTH-1];
    (* ram_style = "distributed" *) logic [BYTE_PER_BEAT-1:0] vce_coal_mask_q [0:VCE_COAL_DEPTH-1];
    logic [REG_WIDTH-1:0]     vce_coal_base_q;
    logic [REG_WIDTH-1:0]     vce_coal_next_q;
    logic [REG_WIDTH-1:0]     vce_coal_prev_q;
    logic                     vce_coal_next_same_4k_q;
    logic [4:0]               vce_coal_cnt_q;
    logic [4:0]               vce_coal_rd_idx_q;
    logic                     vce_coal_draining_q;
    logic                     vce_pix_beat_q;

    logic [REG_WIDTH-1:0]      vce_cur_addr;
    logic                      vce_cur_is_last;
    logic                      vce_beat_eligible;
    logic                      vce_coal_empty;
    logic                      vce_coal_full;
    logic                      vce_same_4k_page;
    logic                      vce_addr_contig;
    logic                      vce_can_append;
    logic                      vce_need_flush;
    logic                      vce_in_idle_or_done;
    logic                      vce_absorb_fire;
    logic                      vce_coal_rd_valid;
    logic [VCE_COAL_IDX_W-1:0] vce_coal_rd_ptr;
    logic [VCE_COAL_IDX_W-1:0] vce_coal_wr_ptr;

    assign vce_beats_calc = (i_vce_cols == 5'd0) ? 5'd1 :
        5'(({1'b0, i_vce_cols} + 6'(BYTE_PER_BEAT - 1)) >> LOG2_BPB);
    assign vce_cur_addr = vce_pix_beat_q ? (i_vce_addr + REG_WIDTH'(BYTE_PER_BEAT)) : i_vce_addr;
    assign vce_cur_is_last = (vce_beats_calc <= 5'd1) || vce_pix_beat_q;
    assign vce_beat_eligible =
        ((i_vce_cols == 5'(BYTE_PER_BEAT)) || (i_vce_cols == 5'(2 * BYTE_PER_BEAT))) &&
        (i_vce_addr[LOG2_BPB-1:0] == '0) &&
        (output_mask == {BYTE_PER_BEAT{1'b1}});
    assign vce_coal_empty      = (vce_coal_cnt_q == 5'd0);
    assign vce_coal_full       = (vce_coal_cnt_q == 5'(VCE_COAL_DEPTH));
    // When vce_addr_contig is true, vce_cur_addr == vce_coal_next_q, and for beat 1
    // (vce_pix_beat_q==1), (i_vce_addr + BYTE_PER_BEAT == vce_coal_next_q) iff (i_vce_addr == vce_coal_prev_q).
    assign vce_same_4k_page    = vce_coal_next_same_4k_q;
    assign vce_addr_contig     = (i_vce_addr == (vce_pix_beat_q ? vce_coal_prev_q : vce_coal_next_q));
    assign vce_can_append      = vce_beat_eligible && !vce_coal_full &&
                                 (vce_coal_empty || (vce_addr_contig && vce_same_4k_page));
    assign vce_need_flush      = !vce_coal_empty &&
                                 (vce_coal_full || i_vce_flush || !i_vce_mode ||
                                  (i_vce_beat_valid && !vce_can_append));
    assign vce_in_idle_or_done = (state == S_IDLE) || (state == S_DONE);
    assign vce_absorb_fire     = vce_in_idle_or_done && !vce_need_flush &&
                                 i_vce_mode && i_vce_beat_valid && vce_can_append;
    assign vce_coal_rd_valid   = vce_coal_draining_q && (vce_coal_rd_idx_q < vce_coal_cnt_q);
    assign vce_coal_rd_ptr     = vce_coal_rd_idx_q[VCE_COAL_IDX_W-1:0];
    assign vce_coal_wr_ptr     = vce_coal_cnt_q[VCE_COAL_IDX_W-1:0];

    assign o_vce_idle    = vce_coal_empty && !vce_coal_draining_q && !vce_active_q && vce_in_idle_or_done;
    assign o_vce_wr_done = vce_wr_done_r;
    assign o_vce_wr_tag  = vce_wr_tag_r;

    wire logic is_mode_eff = (ENABLE_IS_MODE != 0) ? is_mode : 1'b0;

    logic [1:0] initial_axis_is_last;
    logic [REG_WIDTH-1:0] k_tiles_pre_w, m_tiles_pre_w;
    if ((VLEN == (1 << VCOL_W)) && (REG_WIDTH > VCOL_W) && (VCOL_W > 0)) begin : g_rounded_tile_counts
        localparam int p_quotient_width = REG_WIDTH - VCOL_W;
        logic [REG_WIDTH-1:0] dimensions [2];
        logic [p_quotient_width-1:0] rounded [2];

        assign dimensions[0] = k;
        assign dimensions[1] = m;
        for (genvar axis = 0; axis < 2; axis++) begin : g_axis
            logic [p_quotient_width-1:0] quotient;
            logic round_up;
            assign quotient = dimensions[axis][REG_WIDTH-1:VCOL_W];
            assign round_up = |dimensions[axis][VCOL_W-1:0];
            assign rounded[axis] = quotient + p_quotient_width'(round_up);
            if ((CNT_W >= p_quotient_width) && (p_quotient_width > 1)) begin : g_fast_last
                // (quotient + round_up) mod 2^W <= 1 without waiting for the 28-bit carry chain.
                assign initial_axis_is_last[axis] =
                    ((quotient[p_quotient_width-1:1] == '0) && !(quotient[0] && round_up)) ||
                    ((&quotient) && round_up);
            end else begin : g_gen_last
                assign initial_axis_is_last[axis] = count_t'(REG_WIDTH'(rounded[axis])) <= count_t'(1);
            end
        end
        assign k_tiles_pre_w = REG_WIDTH'(rounded[0]);
        assign m_tiles_pre_w = REG_WIDTH'(rounded[1]);
    end else begin : g_general_tile_counts
        assign k_tiles_pre_w = (k == '0) ? '0 : ((k + REG_WIDTH'(VLEN - 1)) >> VCOL_W);
        assign m_tiles_pre_w = (m == '0) ? '0 : ((m + REG_WIDTH'(VLEN - 1)) >> VCOL_W);
        assign initial_axis_is_last[0] = count_t'(k_tiles_pre_w) <= count_t'(1);
        assign initial_axis_is_last[1] = count_t'(m_tiles_pre_w) <= count_t'(1);
    end

    wire count_t      k_tiles_pre = count_t'(k_tiles_pre_w);
    wire count_t      m_tiles_pre = count_t'(m_tiles_pre_w);
    wire [VCOL_W-1:0] k_tail_pre  = k[VCOL_W-1:0];
    wire [VCOL_W-1:0] m_tail_pre  = m[VCOL_W-1:0];
    wire [VCOL_W:0]   k_last_valid_pre =
        (k == '0) ? '0 : ((k_tail_pre == '0) ? VLEN_COUNT : {1'b0, k_tail_pre});
    wire [VCOL_W:0]   m_last_valid_pre =
        (m == '0) ? '0 : ((m_tail_pre == '0) ? VLEN_COUNT : {1'b0, m_tail_pre});
    wire count_t row_tiles_total_pre = is_mode_eff ? m_tiles_pre : k_tiles_pre;
    wire count_t col_tiles_total_pre = is_mode_eff ? k_tiles_pre : m_tiles_pre;

    logic row_initial_is_last_pre, col_initial_is_last_pre;
    always_comb begin
        row_initial_is_last_pre = is_mode_eff ? initial_axis_is_last[1] : initial_axis_is_last[0];
        col_initial_is_last_pre = is_mode_eff ? initial_axis_is_last[0] : initial_axis_is_last[1];
`ifndef SYNTHESIS
        if ((^is_mode_eff) === 1'bx) begin
            row_initial_is_last_pre = row_tiles_total_pre <= count_t'(1);
            col_initial_is_last_pre = col_tiles_total_pre <= count_t'(1);
        end
`endif
    end

    count_t tile_row_inc;
    count_t tile_col_inc;
    count_t row_group_next_sum;
    count_t tile_row_inc_q, tile_col_inc_q;
    logic   row_inc_in_range_q, col_inc_in_range_q, group_inc_in_range_q;
    logic   row_total_less, row_group_less, column_total_less, group_total_less;
    logic   row_inc_is_last_q, col_inc_is_last_q;
    logic   group_base_is_last_q, group_next_is_last_q;
    count_t next_tile_row_cur;
    count_t next_tile_col_cur;
    logic   next_tile_row_is_last_cur;
    logic   next_tile_col_is_last_cur;
    logic   next_tile_wrap_cur;
    logic   next_tile_row_advance_cur;
    logic   next_tile_col_advance_cur;
    logic   next_tile_group_advance_cur;
    logic   next_tile_row_is_last_r;
    logic   next_tile_col_is_last_r;
    logic   next_tile_wrap_r;
    logic   next_tile_row_advance_r;
    logic   next_tile_col_advance_r;
    logic   next_tile_group_advance_r;
    logic [VCOL_W:0]      rows_valid_calc;
    logic [VCOL_W:0]      cols_valid_calc;
    logic [VCOL_W:0]          beats_per_row_calc;
    logic [REG_WIDTH-1:0]     row_bytes_calc;
    logic [TOTAL_BEATS_W-1:0] total_beats_calc;
    logic                     rows_contiguous_calc;
    logic                     coalesce_tile_calc;
    count_t               init_reuse_num_eff;
    logic [REG_WIDTH-1:0] init_tile_linear_step;
    logic [REG_WIDTH-1:0] init_tile_stride_step;
    logic [REG_WIDTH-1:0] init_row_addr_step;
    logic [REG_WIDTH-1:0] init_col_addr_step;
    logic [REG_WIDTH-1:0] init_group_row_addr_step;
    count_t               row_tiles_decrement, col_tiles_decrement;

    // Carry-select split for row_group_next_sum to halve carry chain depth.
    if (CNT_W > 8) begin : g_split_group_next_sum
        localparam int unsigned SUM_LO_W = CNT_W / 2;
        localparam int unsigned SUM_HI_W = CNT_W - SUM_LO_W;
        wire logic [SUM_LO_W:0]   grp_sum_lo  = {1'b0, row_group_next_base_idx[SUM_LO_W-1:0]} +
                                                {1'b0, cfg_ia_reuse_num[SUM_LO_W-1:0]};
        wire logic [SUM_HI_W-1:0] grp_sum_hi0 = row_group_next_base_idx[CNT_W-1:SUM_LO_W] +
                                                cfg_ia_reuse_num[CNT_W-1:SUM_LO_W];
        wire logic [SUM_HI_W-1:0] grp_sum_hi1 = row_group_next_base_idx[CNT_W-1:SUM_LO_W] +
                                                cfg_ia_reuse_num[CNT_W-1:SUM_LO_W] + SUM_HI_W'(1);
        assign row_group_next_sum = {grp_sum_lo[SUM_LO_W] ? grp_sum_hi1 : grp_sum_hi0, grp_sum_lo[SUM_LO_W-1:0]};
    end else begin : g_flat_group_next_sum
        assign row_group_next_sum = row_group_next_base_idx + cfg_ia_reuse_num;
    end
    // Split wide -1 into two parallel halves (borrow-select) to halve carry chain depth.
    if (CNT_W > 8) begin : g_split_tile_dec
        localparam int unsigned DEC_LO_W = CNT_W / 2;
        localparam int unsigned DEC_HI_W = CNT_W - DEC_LO_W;
        wire logic [DEC_LO_W-1:0] row_dec_lo = row_tiles_total[DEC_LO_W-1:0] - DEC_LO_W'(1);
        wire logic [DEC_HI_W-1:0] row_dec_hi = row_tiles_total[CNT_W-1:DEC_LO_W] - DEC_HI_W'(1);
        wire logic                row_lo_zero = (row_tiles_total[DEC_LO_W-1:0] == '0);
        wire logic [DEC_LO_W-1:0] col_dec_lo = col_tiles_total[DEC_LO_W-1:0] - DEC_LO_W'(1);
        wire logic [DEC_HI_W-1:0] col_dec_hi = col_tiles_total[CNT_W-1:DEC_LO_W] - DEC_HI_W'(1);
        wire logic                col_lo_zero = (col_tiles_total[DEC_LO_W-1:0] == '0);
        assign row_tiles_decrement = {row_lo_zero ? row_dec_hi : row_tiles_total[CNT_W-1:DEC_LO_W], row_dec_lo};
        assign col_tiles_decrement = {col_lo_zero ? col_dec_hi : col_tiles_total[CNT_W-1:DEC_LO_W], col_dec_lo};
    end else begin : g_flat_tile_dec
        assign row_tiles_decrement = row_tiles_total - count_t'(1);
        assign col_tiles_decrement = col_tiles_total - count_t'(1);
    end

    // 3:2 CSA + carry-select split for 25x = (x << 4) + (x << 3) + x to break 32-bit MACC carry chain.
    logic [REG_WIDTH-1:0] row_addr_step_25x;
    if (REG_WIDTH > 8) begin : g_step_25x_csa
        localparam int unsigned S25_LO_W = REG_WIDTH / 2;
        localparam int unsigned S25_HI_W = REG_WIDTH - S25_LO_W;
        wire logic [REG_WIDTH-1:0] s25_a   = row_addr_step_cur << 4;
        wire logic [REG_WIDTH-1:0] s25_b   = row_addr_step_cur << 3;
        wire logic [REG_WIDTH-1:0] s25_c   = row_addr_step_cur;
        wire logic [REG_WIDTH-1:0] s25_sum = s25_a ^ s25_b ^ s25_c;
        wire logic [REG_WIDTH-1:0] s25_cry = ((s25_a & s25_b) | (s25_a & s25_c) | (s25_b & s25_c)) << 1;
        wire logic [S25_LO_W:0]    s25_lo  = {1'b0, s25_sum[S25_LO_W-1:0]} + {1'b0, s25_cry[S25_LO_W-1:0]};
        wire logic [S25_HI_W-1:0]  s25_hi0 = s25_sum[REG_WIDTH-1:S25_LO_W] + s25_cry[REG_WIDTH-1:S25_LO_W];
        wire logic [S25_HI_W-1:0]  s25_hi1 = s25_sum[REG_WIDTH-1:S25_LO_W] + s25_cry[REG_WIDTH-1:S25_LO_W] + S25_HI_W'(1);
        assign row_addr_step_25x = {s25_lo[S25_LO_W] ? s25_hi1 : s25_hi0, s25_lo[S25_LO_W-1:0]};
    end else begin : g_step_25x_flat
        assign row_addr_step_25x = (row_addr_step_cur << 4) + (row_addr_step_cur << 3) + row_addr_step_cur;
    end

    always_comb begin
        init_reuse_num_eff    = (ia_reuse_num == '0) ? count_t'(1) : count_t'(ia_reuse_num);
        init_tile_linear_step = REG_WIDTH'(VLEN) << (output_16bits ? 1 : 0);
        init_tile_stride_step = dst_row_stride_b << VCOL_W;
        init_row_addr_step    = is_mode_eff ? init_tile_linear_step : init_tile_stride_step;
        init_col_addr_step    = is_mode_eff ? init_tile_stride_step : init_tile_linear_step;

        // 纯移位/加法复用步长选择（支持合法 2 的幂及 25，无需 DSP 乘法器）。
        case (cfg_ia_reuse_num)
            count_t'(2):  init_group_row_addr_step = row_addr_step_cur << 1;
            count_t'(4):  init_group_row_addr_step = row_addr_step_cur << 2;
            count_t'(8):  init_group_row_addr_step = row_addr_step_cur << 3;
            count_t'(16): init_group_row_addr_step = row_addr_step_cur << 4;
            count_t'(25): init_group_row_addr_step = row_addr_step_25x;
            count_t'(32): init_group_row_addr_step = row_addr_step_cur << 5;
            count_t'(64): init_group_row_addr_step = row_addr_step_cur << 6;
            default:      init_group_row_addr_step = row_addr_step_cur;
        endcase

        tile_row_inc = tile_row_idx + count_t'(1);
        tile_col_inc = tile_col_idx + count_t'(1);

        next_tile_row_is_last_cur   = (row_tiles_last_idx == '0);
        next_tile_col_is_last_cur   = (col_tiles_last_idx == '0);
        next_tile_wrap_cur          = 1'b0;
        next_tile_row_advance_cur   = 1'b0;
        next_tile_col_advance_cur   = 1'b0;
        next_tile_group_advance_cur = 1'b0;

        if (row_inc_in_range_q) begin
            next_tile_row_cur         = tile_row_inc_q;
            next_tile_col_cur         = tile_col_idx;
            next_tile_row_is_last_cur = row_inc_is_last_q;
            next_tile_col_is_last_cur = tile_col_is_last;
            next_tile_row_advance_cur = 1'b1;
        end else if (col_inc_in_range_q) begin
            next_tile_row_cur         = row_group_base_idx;
            next_tile_col_cur         = tile_col_inc_q;
            next_tile_row_is_last_cur = group_base_is_last_q;
            next_tile_col_is_last_cur = col_inc_is_last_q;
            next_tile_col_advance_cur = 1'b1;
        end else if (group_inc_in_range_q) begin
            next_tile_row_cur           = row_group_next_base_idx;
            next_tile_col_cur           = '0;
            next_tile_row_is_last_cur   = group_next_is_last_q;
            next_tile_col_is_last_cur   = (col_tiles_last_idx == '0);
            next_tile_group_advance_cur = 1'b1;
        end else begin
            next_tile_row_cur  = '0;
            next_tile_col_cur  = '0;
            next_tile_wrap_cur = 1'b1;
        end

        rows_valid_calc = cfg_is_mode
                        ? (tile_col_is_last ? k_last_valid : VLEN_COUNT)
                        : (tile_row_is_last ? k_last_valid : VLEN_COUNT);
        cols_valid_calc = cfg_is_mode
                        ? (tile_row_is_last ? m_last_valid : VLEN_COUNT)
                        : (tile_col_is_last ? m_last_valid : VLEN_COUNT);
        if (cfg_output_16bits) begin
            beats_per_row_calc = (cols_valid_calc + (VCOL_W + 1)'(BYTE_PER_BEAT/2 - 1)) >> (LOG2_BPB - 1);
        end else begin
            beats_per_row_calc = (cols_valid_calc + (VCOL_W + 1)'(BYTE_PER_BEAT - 1)) >> LOG2_BPB;
        end

        // 连续行写突发合并：在 S_REQ 阶段基于已寄存的 rows_valid_cur_tile / beats_per_row_cur_tile 计算（无 DSP 乘法器）。
        row_bytes_calc = REG_WIDTH'(beats_per_row_cur_tile) << LOG2_BPB;
        if (MAX_BEAT_BIT <= 3) begin
            logic [TOTAL_BEATS_W-1:0] pp0, pp1, pp2, pp3;
            pp0 = beats_per_row_cur_tile[0] ? TOTAL_BEATS_W'(rows_valid_cur_tile) : '0;
            pp1 = ((MAX_BEAT_BIT >= 1) && beats_per_row_cur_tile[1])
                ? (TOTAL_BEATS_W'(rows_valid_cur_tile) << 1) : '0;
            pp2 = ((MAX_BEAT_BIT >= 2) && beats_per_row_cur_tile[2])
                ? (TOTAL_BEATS_W'(rows_valid_cur_tile) << 2) : '0;
            pp3 = ((MAX_BEAT_BIT >= 3) && beats_per_row_cur_tile[3])
                ? (TOTAL_BEATS_W'(rows_valid_cur_tile) << 3) : '0;
            total_beats_calc = (pp0 + pp1) + (pp2 + pp3);
        end else begin
            total_beats_calc = '0;
            for (int unsigned b = 0; b <= MAX_BEAT_BIT; b++) begin
                if (beats_per_row_cur_tile[b]) begin
                    total_beats_calc = total_beats_calc + (TOTAL_BEATS_W'(rows_valid_cur_tile) << b);
                end
            end
        end
        rows_contiguous_calc = (cfg_dst_row_stride_b == row_bytes_calc) &&
                               (rows_valid_cur_tile > (VCOL_W + 1)'(1)) &&
                               (beats_per_row_cur_tile != '0);
        coalesce_tile_calc   = rows_contiguous_calc &&
                               (total_beats_calc != '0) &&
                               (total_beats_calc <= TOTAL_BEATS_W'(256));
    end

    oa_writer_compare #(.p_width(CNT_W)) u_row_total (
        .i_value(tile_row_inc_q), .i_limit(row_tiles_total), .o_less(row_total_less));
    oa_writer_compare #(.p_width(CNT_W)) u_row_group (
        .i_value(tile_row_inc_q), .i_limit(row_group_next_base_idx), .o_less(row_group_less));
    oa_writer_compare #(.p_width(CNT_W)) u_column_total (
        .i_value(tile_col_inc_q), .i_limit(col_tiles_total), .o_less(column_total_less));
    oa_writer_compare #(.p_width(CNT_W)) u_group_total (
        .i_value(row_group_next_base_idx), .i_limit(row_tiles_total), .o_less(group_total_less));

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tile_row_inc_q       <= '0;
            tile_col_inc_q       <= '0;
            row_inc_in_range_q   <= 1'b0;
            col_inc_in_range_q   <= 1'b0;
            group_inc_in_range_q <= 1'b0;
            row_inc_is_last_q    <= 1'b0;
            col_inc_is_last_q    <= 1'b0;
            group_base_is_last_q <= 1'b0;
            group_next_is_last_q <= 1'b0;
        end else begin
            tile_row_inc_q       <= tile_row_inc;
            tile_col_inc_q       <= tile_col_inc;
            row_inc_in_range_q   <= row_total_less && row_group_less;
            col_inc_in_range_q   <= column_total_less;
            group_inc_in_range_q <= group_total_less;
            row_inc_is_last_q    <= (tile_row_inc_q == row_tiles_last_idx);
            col_inc_is_last_q    <= (tile_col_inc_q == col_tiles_last_idx);
            group_base_is_last_q <= (row_group_base_idx == row_tiles_last_idx);
            group_next_is_last_q <= (row_group_next_base_idx == row_tiles_last_idx);
        end
    end

    always_comb begin
        if (next_tile_row_advance_cur) begin
            address_base = tile_base_addr_cur;
            address_step = row_addr_step_cur;
        end else if (next_tile_col_advance_cur) begin
            address_base = column_base_addr;
            address_step = col_addr_step_cur;
        end else begin
            address_base = row_group_base_addr_cur;
            address_step = group_row_addr_step_cur;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            next_address_base  <= '0;
            next_address_step  <= '0;
            next_address_carry <= 1'b0;
            next_address_low   <= '0;
        end else begin
            next_address_base <= address_base;
            next_address_step <= address_step;
            {next_address_carry, next_address_low} <=
                {1'b0, address_base[ADDR_LOW_W-1:0]} + {1'b0, address_step[ADDR_LOW_W-1:0]};
        end
    end
    assign next_address[ADDR_LOW_W-1:0] = next_address_low;
    if (REG_WIDTH > ADDR_LOW_W) begin : g_address_high
        assign {unused_next_address_carry, next_address[REG_WIDTH-1:ADDR_LOW_W]} =
            {1'b0, next_address_base[REG_WIDTH-1:ADDR_LOW_W]} +
            {1'b0, next_address_step[REG_WIDTH-1:ADDR_LOW_W]} + next_address_carry;
    end else begin : g_address_low_only
        assign unused_next_address_carry = next_address_carry;
    end

    assign write_oa_req      = (state == S_REQ) || (state == S_START);
    assign output_ready      = ((state == S_WRITE) && !vce_coal_draining_q && dma_src_wready) ||
                               vce_absorb_fire;
    assign dma_src_wvalid    = (state == S_WRITE) &&
                               (vce_coal_draining_q ? vce_coal_rd_valid : output_valid);
    always_ff @(posedge clk) begin
        if (rst_n && !init_cfg && ((state == S_IDLE) || (state == S_DONE)) && !vce_need_flush && vce_absorb_fire) begin
            vce_coal_data_q[vce_coal_wr_ptr] <= output_data;
            vce_coal_mask_q[vce_coal_wr_ptr] <= output_mask;
        end
    end

    assign dma_src_wdata     = vce_coal_draining_q ? vce_coal_data_q[vce_coal_rd_ptr] : output_data;
    assign dma_src_wmask     = vce_coal_draining_q ? vce_coal_mask_q[vce_coal_rd_ptr] : output_mask;
    assign dma_start         = (state == S_START) && write_oa_granted;
    assign dma_base_addr     = vce_active_q ? vce_base_addr_q : tile_base_addr_cur;
    assign dma_row_stride    = vce_active_q ? dst_row_stride_b : cfg_dst_row_stride_b;
    assign dma_rows_to_write = (vce_active_q || coalesced_tile_q)
        ? REG_WIDTH'(1) : REG_WIDTH'(rows_valid_cur_tile);
    assign dma_burst_len_m1  = vce_active_q ? vce_burst_len_m1_q :
        (coalesced_tile_q ? coalesced_burst_len_m1_q :
         ((beats_per_row_cur_tile == '0) ? 8'd0 : 8'(beats_per_row_cur_tile - 1'b1)));

    assign write_done   = (state == S_WRITE) && dma_done && !dma_done_q;
    assign oa_calc_over = oa_calc_over_r;

    wire logic unused_signals = ^{dma_busy, unused_next_address_carry};

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cfg_dst_base         <= '0;
            cfg_dst_row_stride_b <= '0;
            cfg_ia_reuse_num     <= count_t'(1);
            cfg_has_tiles        <= 1'b0;
            cfg_is_mode          <= 1'b0;
            cfg_output_16bits    <= 1'b0;
            cfg_lat_tick         <= 1'b0;
            row_tiles_total      <= '0;
            col_tiles_total      <= '0;
            row_tiles_last_idx   <= '0;
            col_tiles_last_idx   <= '0;
            k_last_valid         <= '0;
            m_last_valid         <= '0;
        end else if (init_cfg) begin
            cfg_dst_base         <= dst_base;
            cfg_dst_row_stride_b <= dst_row_stride_b;
            cfg_ia_reuse_num     <= (ia_reuse_num == '0) ? count_t'(1) : count_t'(ia_reuse_num);
            cfg_has_tiles        <= (k != '0) && (m != '0);
            cfg_is_mode          <= is_mode_eff;
            cfg_output_16bits    <= output_16bits;
            cfg_lat_tick         <= 1'b1;
            row_tiles_total      <= row_tiles_total_pre;
            col_tiles_total      <= col_tiles_total_pre;
            row_tiles_last_idx   <= '0;
            col_tiles_last_idx   <= '0;
            k_last_valid         <= k_last_valid_pre;
            m_last_valid         <= m_last_valid_pre;
        end else if (cfg_lat_tick) begin
            cfg_lat_tick       <= 1'b0;
            row_tiles_last_idx <= (row_tiles_total == '0) ? '0 : row_tiles_decrement;
            col_tiles_last_idx <= (col_tiles_total == '0) ? '0 : col_tiles_decrement;
        end else begin
            cfg_lat_tick <= 1'b0;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state                     <= S_IDLE;
            tile_row_idx              <= '0;
            tile_col_idx              <= '0;
            row_group_base_idx        <= '0;
            row_group_next_base_idx   <= count_t'(1);
            rows_valid_cur_tile       <= '0;
            beats_per_row_cur_tile    <= '0;
            coalesced_tile_q          <= 1'b0;
            coalesced_burst_len_m1_q  <= 8'd0;
            tile_base_addr_cur        <= '0;
            row_addr_step_cur         <= '0;
            col_addr_step_cur         <= '0;
            group_row_addr_step_cur   <= '0;
            row_group_base_addr_cur   <= '0;
            column_base_addr          <= '0;
            tile_row_is_last          <= 1'b1;
            tile_col_is_last          <= 1'b1;
            next_tile_row_is_last_r   <= 1'b1;
            next_tile_col_is_last_r   <= 1'b1;
            next_tile_wrap_r          <= 1'b1;
            next_tile_row_advance_r   <= 1'b0;
            next_tile_col_advance_r   <= 1'b0;
            next_tile_group_advance_r <= 1'b0;
            dma_done_q                <= 1'b0;
            oa_calc_over_r            <= 1'b0;
            vce_active_q              <= 1'b0;
            vce_base_addr_q           <= '0;
            vce_burst_len_m1_q        <= 8'd0;
            vce_tag_q                 <= 1'b0;
            vce_wr_done_r             <= 1'b0;
            vce_wr_tag_r              <= 1'b0;
            vce_coal_base_q           <= '0;
            vce_coal_next_q           <= '0;
            vce_coal_prev_q           <= '0;
            vce_coal_next_same_4k_q   <= 1'b0;
            vce_coal_cnt_q            <= 5'd0;
            vce_coal_rd_idx_q         <= 5'd0;
            vce_coal_draining_q       <= 1'b0;
            vce_pix_beat_q            <= 1'b0;
        end else begin
            dma_done_q     <= dma_done;
            oa_calc_over_r <= 1'b0;
            vce_wr_done_r  <= 1'b0;

            if (init_cfg) begin
                vce_active_q              <= 1'b0;
                vce_coal_base_q           <= '0;
                vce_coal_next_q           <= '0;
                vce_coal_prev_q           <= '0;
                vce_coal_next_same_4k_q   <= 1'b0;
                vce_coal_cnt_q            <= 5'd0;
                vce_coal_rd_idx_q         <= 5'd0;
                vce_coal_draining_q       <= 1'b0;
                vce_pix_beat_q            <= 1'b0;
                state                     <= S_IDLE;
                tile_row_idx              <= '0;
                tile_col_idx              <= '0;
                row_group_base_idx        <= '0;
                row_group_next_base_idx   <= init_reuse_num_eff;
                rows_valid_cur_tile       <= '0;
                beats_per_row_cur_tile    <= '0;
                coalesced_tile_q          <= 1'b0;
                coalesced_burst_len_m1_q  <= 8'd0;
                tile_base_addr_cur        <= dst_base;
                row_addr_step_cur         <= init_row_addr_step;
                col_addr_step_cur         <= init_col_addr_step;
                group_row_addr_step_cur   <= '0;
                row_group_base_addr_cur   <= dst_base;
                column_base_addr          <= dst_base;
                tile_row_is_last          <= row_initial_is_last_pre;
                tile_col_is_last          <= col_initial_is_last_pre;
                next_tile_row_is_last_r   <= 1'b1;
                next_tile_col_is_last_r   <= 1'b1;
                next_tile_wrap_r          <= 1'b1;
                next_tile_row_advance_r   <= 1'b0;
                next_tile_col_advance_r   <= 1'b0;
                next_tile_group_advance_r <= 1'b0;
                oa_calc_over_r            <= 1'b0;
            end else begin
                case (state)
                    S_IDLE: begin
                        if (cfg_lat_tick) begin
                            group_row_addr_step_cur <= init_group_row_addr_step;
                        end
                        if (vce_need_flush) begin
                            vce_coal_draining_q <= 1'b1;
                            vce_active_q        <= 1'b1;
                            vce_base_addr_q     <= vce_coal_base_q;
                            vce_burst_len_m1_q  <= 8'(vce_coal_cnt_q - 5'd1);
                            vce_coal_rd_idx_q   <= 5'd0;
                            state               <= S_REQ;
                        end else if (vce_absorb_fire) begin
                            begin
                                logic [REG_WIDTH-1:0] vce_next_addr_w;
                                // Single adder: beat 0 adds +BPB, beat 1 adds +2*BPB directly to i_vce_addr.
                                // Next beat stays in the same 4KB page iff current beat is not the last beat in its 4KB page.
                                vce_next_addr_w = i_vce_addr + (vce_pix_beat_q ? REG_WIDTH'(2 * BYTE_PER_BEAT) : REG_WIDTH'(BYTE_PER_BEAT));
                                if (vce_coal_empty) begin
                                    vce_coal_base_q <= vce_cur_addr;
                                end
                                vce_coal_prev_q         <= vce_cur_addr;
                                vce_coal_next_q         <= vce_next_addr_w;
                                vce_coal_next_same_4k_q <= !(&vce_cur_addr[11:LOG2_BPB]);
                            end
                            vce_coal_cnt_q  <= vce_coal_cnt_q + 5'd1;
                            if (vce_cur_is_last) begin
                                vce_wr_done_r  <= 1'b1;
                                vce_wr_tag_r   <= i_vce_tag;
                                vce_pix_beat_q <= 1'b0;
                            end else begin
                                vce_pix_beat_q <= 1'b1;
                            end
                        end else if (i_vce_mode && i_vce_beat_valid) begin
                            vce_active_q       <= 1'b1;
                            vce_base_addr_q    <= vce_cur_addr;
                            vce_burst_len_m1_q <= vce_pix_beat_q ? 8'd0 :
                                ((vce_beats_calc == 5'd0) ? 8'd0 : 8'(vce_beats_calc - 5'd1));
                            vce_tag_q          <= i_vce_tag;
                            vce_pix_beat_q     <= 1'b0;
                            state              <= S_REQ;
                        end else if (!i_vce_mode && cfg_has_tiles && output_valid) begin
                            vce_active_q           <= 1'b0;
                            rows_valid_cur_tile    <= rows_valid_calc;
                            beats_per_row_cur_tile <= beats_per_row_calc;
                            state                  <= S_REQ;
                        end
                    end

                    S_REQ: begin
                        if (write_oa_granted) begin
                            if (vce_active_q) begin
                                rows_valid_cur_tile      <= (VCOL_W + 1)'(1);
                                beats_per_row_cur_tile   <= (VCOL_W + 1)'(vce_burst_len_m1_q) + (VCOL_W + 1)'(1);
                                coalesced_tile_q         <= 1'b0;
                                coalesced_burst_len_m1_q <= 8'd0;
                            end else begin
                                coalesced_tile_q         <= coalesce_tile_calc;
                                coalesced_burst_len_m1_q <= coalesce_tile_calc
                                    ? 8'(total_beats_calc - TOTAL_BEATS_W'(1)) : 8'd0;
                            end
                            state <= S_START;
                        end
                    end

                    S_START: begin
                        if (dma_start) begin
                            if (!vce_active_q) begin
                                next_tile_row_is_last_r   <= next_tile_row_is_last_cur;
                                next_tile_col_is_last_r   <= next_tile_col_is_last_cur;
                                next_tile_wrap_r          <= next_tile_wrap_cur;
                                next_tile_row_advance_r   <= next_tile_row_advance_cur;
                                next_tile_col_advance_r   <= next_tile_col_advance_cur;
                                next_tile_group_advance_r <= next_tile_group_advance_cur;
                            end
                            state <= S_WRITE;
                        end
                    end

                    S_WRITE: begin
                        if (vce_coal_draining_q && vce_coal_rd_valid && dma_src_wready) begin
                            vce_coal_rd_idx_q <= vce_coal_rd_idx_q + 5'd1;
                        end
                        if (write_done) begin
                            if (vce_active_q) begin
                                vce_active_q <= 1'b0;
                                if (vce_coal_draining_q) begin
                                    vce_coal_draining_q <= 1'b0;
                                    vce_coal_cnt_q      <= 5'd0;
                                    vce_coal_rd_idx_q   <= 5'd0;
                                end else begin
                                    vce_wr_done_r <= 1'b1;
                                    vce_wr_tag_r  <= vce_tag_q;
                                end
                                state <= S_IDLE;
                            end else if (next_tile_wrap_r) begin
                                oa_calc_over_r          <= 1'b1;
                                state                   <= S_DONE;
                                tile_row_idx            <= '0;
                                tile_col_idx            <= '0;
                                row_group_base_idx      <= '0;
                                row_group_next_base_idx <= cfg_ia_reuse_num;
                                tile_base_addr_cur      <= cfg_dst_base;
                                row_group_base_addr_cur <= cfg_dst_base;
                                column_base_addr        <= cfg_dst_base;
                                tile_row_is_last        <= (row_tiles_last_idx == '0);
                                tile_col_is_last        <= (col_tiles_last_idx == '0);
                            end else begin
                                tile_row_idx     <= next_tile_row_cur;
                                tile_col_idx     <= next_tile_col_cur;
                                tile_row_is_last <= next_tile_row_is_last_r;
                                tile_col_is_last <= next_tile_col_is_last_r;
                                if (next_tile_row_advance_r) begin
                                    tile_base_addr_cur <= next_address;
                                end else if (next_tile_col_advance_r) begin
                                    tile_base_addr_cur <= next_address;
                                    column_base_addr   <= next_address;
                                end else if (next_tile_group_advance_r) begin
                                    row_group_base_idx      <= row_group_next_base_idx;
                                    row_group_next_base_idx <= row_group_next_sum;
                                    row_group_base_addr_cur <= next_address;
                                    tile_base_addr_cur      <= next_address;
                                    column_base_addr        <= next_address;
                                end
                                state <= S_IDLE;
                            end
                        end
                    end

                    S_DONE: begin
                        if (vce_need_flush) begin
                            vce_coal_draining_q <= 1'b1;
                            vce_active_q        <= 1'b1;
                            vce_base_addr_q     <= vce_coal_base_q;
                            vce_burst_len_m1_q  <= 8'(vce_coal_cnt_q - 5'd1);
                            vce_coal_rd_idx_q   <= 5'd0;
                            state               <= S_REQ;
                        end else if (vce_absorb_fire) begin
                            if (vce_coal_empty) begin
                                vce_coal_base_q <= vce_cur_addr;
                            end
                            vce_coal_next_q <= vce_cur_addr + REG_WIDTH'(BYTE_PER_BEAT);
                            vce_coal_cnt_q  <= vce_coal_cnt_q + 5'd1;
                            if (vce_cur_is_last) begin
                                vce_wr_done_r  <= 1'b1;
                                vce_wr_tag_r   <= i_vce_tag;
                                vce_pix_beat_q <= 1'b0;
                            end else begin
                                vce_pix_beat_q <= 1'b1;
                            end
                            state <= S_IDLE;
                        end else if (i_vce_mode && i_vce_beat_valid) begin
                            vce_active_q       <= 1'b1;
                            vce_base_addr_q    <= vce_cur_addr;
                            vce_burst_len_m1_q <= vce_pix_beat_q ? 8'd0 :
                                ((vce_beats_calc == 5'd0) ? 8'd0 : 8'(vce_beats_calc - 5'd1));
                            vce_tag_q          <= i_vce_tag;
                            vce_pix_beat_q     <= 1'b0;
                            state              <= S_REQ;
                        end else begin
                            state <= S_DONE;
                        end
                    end

                    default: state <= S_IDLE;
                endcase
            end
        end
    end

endmodule

`default_nettype wire
