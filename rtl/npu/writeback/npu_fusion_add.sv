// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 写回流式残差融合模块（Conv2D + ADD_S8）：
// 位于 requant_to_oa_packer 与 oa_writer 之间。
// 当 i_fuse_add_en == 0 时提供 0 周期组合旁路；
// 当 i_fuse_add_en == 1（且 !i_run_vector）时：
//   1. 通过空闲的 dw_rd DMA 通道与 Conv2D 计算并行预取残差 B 分块；
//   2. 从 requant_to_oa_packer 收集量化后的 A 分块拍，同时保持 vec_requant 暂停取下一块；
//   3. 分时复用 vec_requant 的 4 通道 i_vec_add_* 数据通路完成 0-LSB 比特精确 ADD_S8(A, B)；
//   4. 将融合后的 S8 数据拍流式送往 oa_writer。
module npu_fusion_add #(
    parameter int unsigned p_bus_width     = 32'd64,
    parameter int unsigned p_compute_lanes = 32'd4
) (
    input  wire logic clk,
    input  wire logic rst_n,

    input  wire logic i_init_oa,
    input  wire logic i_run_vector,

    // 融合配置参数
    input  wire logic               i_fuse_add_en,
    input  wire logic [31:0]        i_fuse_rhs_base,
    input  wire logic signed [8:0]  i_fuse_in1_zp,
    input  wire logic signed [8:0]  i_fuse_in2_zp,
    input  wire logic signed [7:0]  i_fuse_out_zp,
    input  wire logic signed [7:0]  i_fuse_act_min,
    input  wire logic signed [7:0]  i_fuse_act_max,
    input  wire logic signed [31:0] i_fuse_in1_mult,
    input  wire logic signed [31:0] i_fuse_in2_mult,
    input  wire logic signed [31:0] i_fuse_out_mult,
    input  wire logic [5:0]         i_fuse_s0_shift,
    input  wire logic [5:0]         i_fuse_s1_shift,
    input  wire logic [5:0]         i_fuse_s2_shift,

    // 来自 oa_writer 的当前分块几何信息
    input  wire logic        i_tile_ready,
    input  wire logic [31:0] i_tile_offset,
    input  wire logic [31:0] i_row_stride,
    input  wire logic [4:0]  i_tile_rows,
    input  wire logic [4:0]  i_tile_beats_per_row,

    // 与 vec_requant 的取数暂停握手
    input  wire logic i_tile_fetch_last,
    input  wire logic i_rq_pipe_busy,
    output wire logic o_fuse_hold_fetch,

    // 上游 requant_to_oa_packer 接口
    input  wire logic                       i_in_valid,
    output wire logic                       o_in_ready,
    input  wire logic [p_bus_width-1:0]     i_in_data,
    input  wire logic [p_bus_width/8-1:0]   i_in_mask,
    input  wire logic                       i_in_is_dw,
    input  wire logic                       i_in_dw_tag,

    // 下游 oa_writer 接口
    output wire logic                       o_out_valid,
    input  wire logic                       i_out_ready,
    output wire logic [p_bus_width-1:0]     o_out_data,
    output wire logic [p_bus_width/8-1:0]   o_out_mask,
    output wire logic                       o_out_is_dw,
    output wire logic                       o_out_dw_tag,

    // 共享 dw_rd DMA 通道（!i_run_vector 时在顶层复用）
    output wire logic                       o_dw_rd_req,
    output wire logic                       o_dw_rd_start,
    input  wire logic                       i_dw_rd_granted,
    output wire logic [31:0]                o_dw_rd_base_addr,
    output wire logic [31:0]                o_dw_rd_row_stride,
    output wire logic [31:0]                o_dw_rd_rows_to_read,
    output wire logic [31:0]                o_dw_rd_valid_cols,
    output wire logic [7:0]                 o_dw_rd_burst_len_m1,
    input  wire logic                       i_dw_rd_done,
    input  wire logic                       i_dw_rd_error,
    input  wire logic [p_bus_width-1:0]     i_dw_rd_raw_data,
    input  wire logic                       i_dw_rd_raw_valid,

    // 共享 vec_requant 4 通道 ADD_S8 数据通路
    output wire logic                       o_vec_add_en,
    output wire logic                       o_vec_add_valid,
    output wire logic signed [31:0]         o_vec_add_value [p_compute_lanes],
    output wire logic signed [31:0]         o_vec_add_multiplier,
    output wire logic [5:0]                 o_vec_add_shift,
    output wire logic signed [31:0]         o_vec_add_offset,
    output wire logic signed [31:0]         o_vec_add_min,
    output wire logic signed [31:0]         o_vec_add_max,
    input  wire logic signed [31:0]         i_vec_add_rounded [p_compute_lanes],
    input  wire logic signed [7:0]          i_vec_add_s8 [p_compute_lanes]
);

    localparam int unsigned BYTE_PER_BEAT   = p_bus_width / 8;
    localparam int unsigned GROUPS_PER_BEAT = BYTE_PER_BEAT / p_compute_lanes;
    localparam int unsigned GROUP_W         = (GROUPS_PER_BEAT <= 1) ? 1 : $clog2(GROUPS_PER_BEAT);
    localparam int unsigned BEATS_PER_SB    = 8 / GROUPS_PER_BEAT;
    localparam int unsigned SB_BEAT_W       = (BEATS_PER_SB <= 1) ? 1 : $clog2(BEATS_PER_SB);
    localparam int unsigned SB_W            = 5 - SB_BEAT_W;
    localparam int unsigned GRP_BITS        = p_compute_lanes * 8;

    wire logic fuse_active = i_fuse_add_en && !i_run_vector;

    // 主分块处理状态机
    typedef enum logic [2:0] {
        ST_WAIT_TILE = 3'd0,
        ST_COLLECT   = 3'd1,
        ST_COMPUTE   = 3'd2,
        ST_DRAIN     = 3'd3,
        ST_OUT       = 3'd4
    } state_e;

    // 残差 B 预取状态机
    typedef enum logic [1:0] {
        RD_IDLE = 2'd0,
        RD_REQ  = 2'd1,
        RD_WAIT = 2'd2,
        RD_DONE = 2'd3
    } rd_state_e;

    state_e    st_q;
    rd_state_e st_rd_q;

    // 分块数据缓冲：最多 32 x 64-bit 拍（16 行 x 16 字节），buf_a 按 4x16-bit 分区支持 2-lane/4-lane 单写口回写
    logic [15:0]              buf_a_q0  [0:31];
    logic [15:0]              buf_a_q1  [0:31];
    logic [15:0]              buf_a_q2  [0:31];
    logic [15:0]              buf_a_q3  [0:31];
    logic [BYTE_PER_BEAT-1:0] buf_mask  [0:31];
    logic [31:0]              buf_b_lo  [0:31];
    logic [31:0]              buf_b_hi  [0:31];
    logic signed [31:0]       acc_wb_rd_q [p_compute_lanes];

    // 分块几何与 DMA 参数寄存器（使用前由 ST_WAIT_TILE 加载，无异步复位）
    logic [4:0]        tile_rows_q;
    logic [1:0]        tile_beats_per_row_q;
    logic [5:0]        total_beats_q;
    logic [SB_W-1:0]   last_sb_q;
    logic [31:0]       rd_base_addr_q;
    logic [31:0]       rd_row_stride_q;
    logic              rd_coalesce_q;

    logic [5:0]  wr_beat_q;
    logic [4:0]  rd_beat_q;
    logic [5:0]  out_beat_q;
    logic        fuse_hold_fetch_q;

    // 计算流水线控制与边带寄存器
    logic [SB_W-1:0] sb_q;
    logic [1:0]      phase_q;
    logic [2:0]      slot_q;
    logic [7:0]      pipe_vld_q;
    logic [1:0]      pipe_ph_q   [0:7];
    logic [SB_W-1:0] pipe_sb_q   [0:7];
    logic [2:0]      pipe_slot_q [0:7];

    logic               vec_add_en_q;
    logic               vec_add_valid_q;
    logic signed [31:0] vec_add_mul_q;
    logic [5:0]         vec_add_shift_q;
    logic signed [7:0]  vec_add_offset_q; // 仅寄存 8 位有符号零点偏移，输出时符号扩展以省 24 FF
    logic signed [31:0] vec_add_value_q [p_compute_lanes];

    // 组合辅助信号
    wire logic [5:0]  total_beats_c    = (i_tile_beats_per_row == 5'd2) ? {i_tile_rows, 1'b0} : {1'b0, i_tile_rows};
    wire logic [5:0]  total_beats_m1_c = total_beats_c - 6'd1;
    wire logic [31:0] row_bytes_c      = {27'd0, i_tile_beats_per_row[1:0], 3'b000};
    wire logic        rd_coalesce_c    = (i_row_stride == row_bytes_c) && (i_tile_rows > 5'd1);

    wire logic collect_full = (wr_beat_q >= total_beats_q);
    wire logic collect_fire = (st_q == ST_COLLECT) && !collect_full && i_in_valid;
    wire logic out_fire     = (st_q == ST_OUT) && i_out_ready;

    wire logic in_run    = (st_q == ST_COMPUTE);
    wire logic in_active = (st_q == ST_COMPUTE) || (st_q == ST_DRAIN);
    wire [4:0] rd_beat_idx = {sb_q, slot_q[2:GROUP_W]};
    // n_groups = GROUPS_PER_BEAT * total_beats_q，故 {sb_q, slot_q} < n_groups 等价于 rd_beat_idx < total_beats_q。
    wire logic grp_in_rng = ({1'b0, rd_beat_idx} < total_beats_q);
    wire logic launch_s0  = in_run && (phase_q == 2'd0) && grp_in_rng;
    wire logic launch_s1  = in_run && (phase_q == 2'd1) && grp_in_rng;
    wire logic launch_s2  = in_run && (phase_q == 2'd2) && grp_in_rng;
    wire logic launch_any = launch_s0 || launch_s1 || launch_s2;

    wire logic wb_s0 = in_active && pipe_vld_q[6] && (pipe_ph_q[6] == 2'd0);
    wire logic wb_s1 = in_active && pipe_vld_q[6] && (pipe_ph_q[6] == 2'd1);
    wire logic wb_s2 = in_active && pipe_vld_q[7] && (pipe_ph_q[7] == 2'd2);

    // ST_COMPUTE 与 ST_OUT 互斥读 buf_a，合并为单读口消除冗余 64-bit 32:1 读多路器/双倍 LUTRAM。
    wire [4:0]         buf_a_rd_idx  = (st_q == ST_OUT) ? out_beat_q[4:0] : rd_beat_idx;
    wire [63:0]        buf_a_word_rd = {buf_a_q3[buf_a_rd_idx], buf_a_q2[buf_a_rd_idx],
                                        buf_a_q1[buf_a_rd_idx], buf_a_q0[buf_a_rd_idx]};
    wire [63:0]        buf_b_word_rd = {buf_b_hi[rd_beat_idx], buf_b_lo[rd_beat_idx]};
    wire [GRP_BITS-1:0] raw_a_grp    = buf_a_word_rd[slot_q[GROUP_W-1:0] * GRP_BITS +: GRP_BITS];
    wire [GRP_BITS-1:0] raw_b_grp    = buf_b_word_rd[slot_q[GROUP_W-1:0] * GRP_BITS +: GRP_BITS];
    wire [4:0]         wb_s2_beat    = {pipe_sb_q[7], pipe_slot_q[7][2:GROUP_W]};
    wire [GROUP_W-1:0] wb_s2_sub     = pipe_slot_q[7][GROUP_W-1:0];
    wire [2:0]         wb_acc_idx    = pipe_slot_q[6];
    wire [2:0]         pre_acc_idx   = pipe_slot_q[5];

    logic signed [31:0]  add_val_d [p_compute_lanes];
    logic [GRP_BITS-1:0] wb_out_grp;

    // phase_q==0 (A) 与 phase_q==1 (B) 严格互斥，共享 p_compute_lanes 路 9-bit 零点加法器。
    wire [GRP_BITS-1:0] raw_ab_grp = (phase_q == 2'd1) ? raw_b_grp : raw_a_grp;
    wire signed [8:0]   ab_zp      = (phase_q == 2'd1) ? i_fuse_in2_zp : i_fuse_in1_zp;

    wire logic        buf_acc_we    = wb_s0 || wb_s1;
    wire logic [2:0]  buf_acc_waddr = wb_acc_idx;

    for (genvar lane = 0; lane < p_compute_lanes; lane++) begin : g_fuse_lanes
        // 1D 无复位 8x32-bit 单写双读阵列，便于综合器直接映射分布式 RAM32M。
        logic signed [31:0] lane_acc_mem [0:7];
        wire signed [7:0]   ab_byte     = $signed(raw_ab_grp[8*lane +: 8]);
        wire signed [8:0]   ab_off      = $signed({ab_byte[7], ab_byte}) + ab_zp;
        wire signed [31:0]  acc_rd      = lane_acc_mem[slot_q];
        wire signed [31:0]  acc_wb_rd_d = lane_acc_mem[pre_acc_idx];
        wire signed [31:0]  acc_wdata   = wb_s0 ? i_vec_add_rounded[lane] :
            (acc_wb_rd_q[lane] + i_vec_add_rounded[lane]);

        always_ff @(posedge clk) begin
            if (buf_acc_we) begin
                lane_acc_mem[buf_acc_waddr] <= acc_wdata;
            end
            if (in_active) begin
                acc_wb_rd_q[lane] <= acc_wb_rd_d;
            end
        end

        assign add_val_d[lane] = (phase_q == 2'd2) ? acc_rd : {{23{ab_off[8]}}, ab_off};
        assign wb_out_grp[8*lane +: 8] = i_vec_add_s8[lane];
        assign o_vec_add_value[lane]   = vec_add_value_q[lane];
    end

    wire logic last_sb = (sb_q >= last_sb_q);

    // 仅主/预取状态机与有效/握手标志保留异步复位，压缩 FDCE 控制集。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st_q              <= ST_WAIT_TILE;
            st_rd_q           <= RD_IDLE;
            fuse_hold_fetch_q <= 1'b0;
            pipe_vld_q        <= 8'd0;
            vec_add_en_q      <= 1'b0;
            vec_add_valid_q   <= 1'b0;
        end else if (i_init_oa || !fuse_active) begin
            st_q              <= ST_WAIT_TILE;
            st_rd_q           <= RD_IDLE;
            fuse_hold_fetch_q <= 1'b0;
            pipe_vld_q        <= 8'd0;
            vec_add_en_q      <= 1'b0;
            vec_add_valid_q   <= 1'b0;
        end else begin
            // 当块 T 最后一次取数发出后立即保持 vec_requant 暂停取块 T+1
            if (i_tile_fetch_last) begin
                fuse_hold_fetch_q <= 1'b1;
            end

            vec_add_en_q    <= in_run || ((st_q == ST_DRAIN) && (|pipe_vld_q));
            vec_add_valid_q <= launch_any;
            pipe_vld_q      <= in_active ? {pipe_vld_q[6:0], launch_any} : 8'd0;

            // 残差 B 预取状态机
            case (st_rd_q)
                RD_IDLE: begin
                    if ((st_q == ST_WAIT_TILE) && i_tile_ready) begin
                        st_rd_q <= RD_REQ;
                    end
                end
                RD_REQ: begin
                    if (i_dw_rd_granted) begin
                        st_rd_q <= RD_WAIT;
                    end
                end
                RD_WAIT: begin
                    if (i_dw_rd_done) begin
                        st_rd_q <= RD_DONE;
                    end
                end
                RD_DONE: begin
                    if (st_q == ST_COMPUTE) begin
                        st_rd_q <= RD_IDLE;
                    end
                end
                default: st_rd_q <= RD_IDLE;
            endcase

            // 主分块状态机
            case (st_q)
                ST_WAIT_TILE: begin
                    if (i_tile_ready) begin
                        st_q <= ST_COLLECT;
                    end
                end

                ST_COLLECT: begin
                    if (collect_full && (st_rd_q == RD_DONE) && !i_rq_pipe_busy) begin
                        pipe_vld_q <= 8'd0;
                        st_q       <= ST_COMPUTE;
                    end
                end

                ST_COMPUTE: begin
                    if ((slot_q == 3'd7) && (phase_q == 2'd2) && last_sb) begin
                        st_q <= ST_DRAIN;
                    end
                end

                ST_DRAIN: begin
                    if (pipe_vld_q == 8'd0) begin
                        st_q <= ST_OUT;
                    end
                end

                ST_OUT: begin
                    if (out_fire && ((out_beat_q + 6'd1) >= total_beats_q)) begin
                        fuse_hold_fetch_q <= 1'b0;
                        st_q              <= ST_WAIT_TILE;
                    end
                end

                default: st_q <= ST_WAIT_TILE;
            endcase
        end
    end

    // 几何参数、地址与内部计数器（进入对应状态前均已显式初始化，无异步复位）。
    always_ff @(posedge clk) begin
        if (!i_init_oa && fuse_active) begin
            case (st_rd_q)
                RD_IDLE: begin
                    if ((st_q == ST_WAIT_TILE) && i_tile_ready) begin
                        rd_beat_q <= 5'd0;
                    end
                end
                RD_REQ: begin
                    if (i_dw_rd_granted) begin
                        rd_beat_q <= 5'd0;
                    end
                end
                RD_WAIT: begin
                    if (i_dw_rd_raw_valid) begin
                        rd_beat_q <= rd_beat_q + 5'd1;
                    end
                end
                default: ;
            endcase

            case (st_q)
                ST_WAIT_TILE: begin
                    if (i_tile_ready) begin
                        tile_rows_q          <= i_tile_rows;
                        tile_beats_per_row_q <= i_tile_beats_per_row[1:0];
                        total_beats_q        <= total_beats_c;
                        last_sb_q            <= total_beats_m1_c[4:SB_BEAT_W];
                        rd_base_addr_q       <= i_fuse_rhs_base + i_tile_offset;
                        rd_row_stride_q      <= i_row_stride;
                        rd_coalesce_q        <= rd_coalesce_c;
                        wr_beat_q            <= 6'd0;
                        out_beat_q           <= 6'd0;
                    end
                end

                ST_COLLECT: begin
                    if (collect_fire) begin
                        wr_beat_q <= wr_beat_q + 6'd1;
                    end
                    if (collect_full && (st_rd_q == RD_DONE) && !i_rq_pipe_busy) begin
                        sb_q    <= '0;
                        phase_q <= 2'd0;
                        slot_q  <= 3'd0;
                    end
                end

                ST_COMPUTE: begin
                    if (slot_q == 3'd7) begin
                        slot_q <= 3'd0;
                        if (phase_q == 2'd2) begin
                            phase_q <= 2'd0;
                            if (!last_sb) begin
                                sb_q <= sb_q + SB_W'(1);
                            end
                        end else begin
                            phase_q <= phase_q + 2'd1;
                        end
                    end else begin
                        slot_q <= slot_q + 3'd1;
                    end
                end

                ST_DRAIN: begin
                    if (pipe_vld_q == 8'd0) begin
                        out_beat_q <= 6'd0;
                    end
                end

                ST_OUT: begin
                    if (out_fire && ((out_beat_q + 6'd1) < total_beats_q)) begin
                        out_beat_q <= out_beat_q + 6'd1;
                    end
                end

                default: ;
            endcase
        end
    end

    // 单写口多路选择（4x16-bit 分区支持 2-lane/4-lane 干净分布式 RAM 映射）
    wire logic        wb_q0_hit      = (p_compute_lanes == 2) ? (wb_s2_sub == GROUP_W'(0)) : !wb_s2_sub[0];
    wire logic        wb_q1_hit      = (p_compute_lanes == 2) ? (wb_s2_sub == GROUP_W'(1)) : !wb_s2_sub[0];
    wire logic        wb_q2_hit      = (p_compute_lanes == 2) ? (wb_s2_sub == GROUP_W'(2)) :  wb_s2_sub[0];
    wire logic        wb_q3_hit      = (p_compute_lanes == 2) ? (wb_s2_sub == GROUP_W'(3)) :  wb_s2_sub[0];
    wire logic [15:0] wb_out_lo16    = wb_out_grp[15:0];
    wire logic [15:0] wb_out_hi16    = (p_compute_lanes == 2) ? wb_out_grp[15:0] : wb_out_grp[GRP_BITS-1 -: 16];

    wire logic        buf_a_q0_we    = collect_fire || (wb_s2 && wb_q0_hit);
    wire logic [4:0]  buf_a_q0_waddr = collect_fire ? wr_beat_q[4:0] : wb_s2_beat;
    wire logic [15:0] buf_a_q0_wdata = collect_fire ? i_in_data[15:0] : wb_out_lo16;

    wire logic        buf_a_q1_we    = collect_fire || (wb_s2 && wb_q1_hit);
    wire logic [4:0]  buf_a_q1_waddr = collect_fire ? wr_beat_q[4:0] : wb_s2_beat;
    wire logic [15:0] buf_a_q1_wdata = collect_fire ? i_in_data[31:16] : wb_out_hi16;

    wire logic        buf_a_q2_we    = collect_fire || (wb_s2 && wb_q2_hit);
    wire logic [4:0]  buf_a_q2_waddr = collect_fire ? wr_beat_q[4:0] : wb_s2_beat;
    wire logic [15:0] buf_a_q2_wdata = collect_fire ? i_in_data[47:32] : wb_out_lo16;

    wire logic        buf_a_q3_we    = collect_fire || (wb_s2 && wb_q3_hit);
    wire logic [4:0]  buf_a_q3_waddr = collect_fire ? wr_beat_q[4:0] : wb_s2_beat;
    wire logic [15:0] buf_a_q3_wdata = collect_fire ? i_in_data[63:48] : wb_out_hi16;



    always_ff @(posedge clk) begin
        if (buf_a_q0_we) buf_a_q0[buf_a_q0_waddr] <= buf_a_q0_wdata;
    end
    always_ff @(posedge clk) begin
        if (buf_a_q1_we) buf_a_q1[buf_a_q1_waddr] <= buf_a_q1_wdata;
    end
    always_ff @(posedge clk) begin
        if (buf_a_q2_we) buf_a_q2[buf_a_q2_waddr] <= buf_a_q2_wdata;
    end
    always_ff @(posedge clk) begin
        if (buf_a_q3_we) buf_a_q3[buf_a_q3_waddr] <= buf_a_q3_wdata;
    end

    always_ff @(posedge clk) begin
        if (collect_fire) begin
            buf_mask[wr_beat_q[4:0]] <= i_in_mask;
        end
    end

    always_ff @(posedge clk) begin
        if ((st_rd_q == RD_WAIT) && i_dw_rd_raw_valid) begin
            buf_b_lo[rd_beat_q] <= i_dw_rd_raw_data[31:0];
            buf_b_hi[rd_beat_q] <= i_dw_rd_raw_data[63:32];
        end
    end

    // 数据通路与流水元数据寄存器（无异步复位）
    always_ff @(posedge clk) begin
        if (in_active) begin
            pipe_ph_q[0]   <= phase_q;
            pipe_sb_q[0]   <= sb_q;
            pipe_slot_q[0] <= slot_q;
            for (int p = 1; p < 8; p++) begin
                pipe_ph_q[p]   <= pipe_ph_q[p-1];
                pipe_sb_q[p]   <= pipe_sb_q[p-1];
                pipe_slot_q[p] <= pipe_slot_q[p-1];
            end
        end

        if (in_run) begin
            vec_add_mul_q    <= (phase_q == 2'd0) ? i_fuse_in1_mult :
                                (phase_q == 2'd1) ? i_fuse_in2_mult : i_fuse_out_mult;
            vec_add_shift_q  <= (phase_q == 2'd0) ? i_fuse_s0_shift :
                                (phase_q == 2'd1) ? i_fuse_s1_shift : i_fuse_s2_shift;
            vec_add_offset_q <= (phase_q == 2'd2) ? i_fuse_out_zp : 8'sd0;
            for (int lane_i = 0; lane_i < p_compute_lanes; lane_i++) begin
                vec_add_value_q[lane_i] <= add_val_d[lane_i];
            end
        end
    end

    // 输出口（!fuse_active 时保持 0 周期组合旁路）
    assign o_fuse_hold_fetch = fuse_active && fuse_hold_fetch_q;

    assign o_in_ready   = fuse_active ? ((st_q == ST_COLLECT) && !collect_full) : i_out_ready;
    assign o_out_valid  = fuse_active ? (st_q == ST_OUT) : i_in_valid;
    assign o_out_data   = fuse_active ? buf_a_word_rd : i_in_data;
    assign o_out_mask   = fuse_active ? buf_mask[out_beat_q[4:0]] : i_in_mask;
    assign o_out_is_dw  = fuse_active ? 1'b0 : i_in_is_dw;
    assign o_out_dw_tag = fuse_active ? 1'b0 : i_in_dw_tag;

    // dw_rd DMA 输出（合并突发拍数减一为单 6-bit 减法器）
    wire logic [5:0] dw_rd_beats_sel = rd_coalesce_q ? total_beats_q : {4'd0, tile_beats_per_row_q};
    assign o_dw_rd_req          = fuse_active && (st_rd_q == RD_REQ);
    assign o_dw_rd_start        = o_dw_rd_req && i_dw_rd_granted;
    assign o_dw_rd_base_addr    = rd_base_addr_q;
    assign o_dw_rd_row_stride   = rd_row_stride_q;
    assign o_dw_rd_rows_to_read = rd_coalesce_q ? 32'd1 : {27'd0, tile_rows_q};
    assign o_dw_rd_valid_cols   = rd_coalesce_q ? {23'd0, total_beats_q, 3'b000} :
                                                  {27'd0, tile_beats_per_row_q, 3'b000};
    assign o_dw_rd_burst_len_m1 = {2'd0, dw_rd_beats_sel - 6'd1};

    // vec_requant ADD_S8 输出
    assign o_vec_add_en         = vec_add_en_q;
    assign o_vec_add_valid      = vec_add_valid_q;
    assign o_vec_add_multiplier = vec_add_mul_q;
    assign o_vec_add_shift      = vec_add_shift_q;
    assign o_vec_add_offset     = {{24{vec_add_offset_q[7]}}, vec_add_offset_q};
    assign o_vec_add_min        = {{24{i_fuse_act_min[7]}}, i_fuse_act_min};
    assign o_vec_add_max        = {{24{i_fuse_act_max[7]}}, i_fuse_act_max};

    wire logic _unused_fuse = ^{i_dw_rd_error};

endmodule

`default_nettype wire
