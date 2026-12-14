// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Writeback Streaming Residual Fusion (Conv2D + ADD_S8):
// Sits between requant_to_oa_packer and oa_writer.
// When i_fuse_add_en == 0, provides 0-cycle combinational bypass.
// When i_fuse_add_en == 1 (and !i_run_vector):
//   1. Prefetches residual B tile via idle dw_rd DMA channel in parallel with Conv2D compute.
//   2. Collects Conv2D requantized A tile beats from requant_to_oa_packer while holding vec_requant
//      from fetching tile T+1.
//   3. Time-multiplexes vec_requant's 4-lane i_vec_add_* datapath (3 phases per 8-group sub-batch)
//      for 0-LSB TFLM-exact ADD_S8(A, B).
//   4. Streams fused S8 beats to oa_writer.
module npu_fusion_add #(
    parameter int unsigned p_bus_width     = 32'd64,
    parameter int unsigned p_compute_lanes = 32'd4
) (
    input  wire logic clk,
    input  wire logic rst_n,

    input  wire logic i_init_oa,
    input  wire logic i_run_vector,

    // Fusion configuration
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

    // Tile geometry from oa_writer
    input  wire logic        i_tile_ready,
    input  wire logic [31:0] i_tile_offset,
    input  wire logic [31:0] i_row_stride,
    input  wire logic [4:0]  i_tile_rows,
    input  wire logic [4:0]  i_tile_beats_per_row,

    // Fetch hold handshake with vec_requant
    input  wire logic i_tile_fetch_last,
    input  wire logic i_rq_pipe_busy,
    output wire logic o_fuse_hold_fetch,

    // Upstream requant_to_oa_packer interface
    input  wire logic                       i_in_valid,
    output wire logic                       o_in_ready,
    input  wire logic [p_bus_width-1:0]     i_in_data,
    input  wire logic [p_bus_width/8-1:0]   i_in_mask,
    input  wire logic                       i_in_is_dw,
    input  wire logic                       i_in_dw_tag,

    // Downstream oa_writer interface
    output wire logic                       o_out_valid,
    input  wire logic                       i_out_ready,
    output wire logic [p_bus_width-1:0]     o_out_data,
    output wire logic [p_bus_width/8-1:0]   o_out_mask,
    output wire logic                       o_out_is_dw,
    output wire logic                       o_out_dw_tag,

    // Shared dw_rd DMA channel (muxed in npu_top when !i_run_vector)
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

    // Shared vec_requant 4-lane ADD_S8 datapath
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

    localparam int unsigned BYTE_PER_BEAT = p_bus_width / 8;

    wire logic fuse_active = i_fuse_add_en && !i_run_vector;

    // Main tile processing FSM
    typedef enum logic [2:0] {
        ST_WAIT_TILE = 3'd0,
        ST_COLLECT   = 3'd1,
        ST_COMPUTE   = 3'd2,
        ST_DRAIN     = 3'd3,
        ST_OUT       = 3'd4
    } state_e;

    // Residual B prefetch FSM
    typedef enum logic [1:0] {
        RD_IDLE = 2'd0,
        RD_REQ  = 2'd1,
        RD_WAIT = 2'd2,
        RD_DONE = 2'd3
    } rd_state_e;

    state_e    st_q;
    rd_state_e st_rd_q;

    // Tile buffers: up to 32 x 64-bit beats (16 rows x 16 bytes)
    logic [31:0]              buf_a_lo  [0:31];
    logic [31:0]              buf_a_hi  [0:31];
    logic [BYTE_PER_BEAT-1:0] buf_mask  [0:31];
    logic [31:0]              buf_b_lo  [0:31];
    logic [31:0]              buf_b_hi  [0:31];
    logic signed [31:0]       buf_acc   [p_compute_lanes][0:7];
    logic signed [31:0]       acc_wb_rd_q [p_compute_lanes];

    // Tile geometry registers
    logic [4:0]  tile_rows_q;
    logic [1:0]  tile_beats_per_row_q;
    logic [5:0]  total_beats_q;
    logic [6:0]  n_groups_q;
    logic [2:0]  last_sb_q;
    logic [31:0] rd_base_addr_q;
    logic [31:0] rd_row_stride_q;
    logic        rd_coalesce_q;

    logic [5:0]  wr_beat_q;
    logic [5:0]  rd_beat_q;
    logic [5:0]  out_beat_q;
    logic        fuse_hold_fetch_q;

    // Compute pipeline registers
    logic [2:0]  sb_q;
    logic [1:0]  phase_q;
    logic [2:0]  slot_q;
    logic [7:0]  pipe_vld_q;
    logic [1:0]  pipe_ph_q   [0:7];
    logic [2:0]  pipe_sb_q   [0:7];
    logic [2:0]  pipe_slot_q [0:7];

    logic               vec_add_en_q;
    logic               vec_add_valid_q;
    logic signed [31:0] vec_add_mul_q;
    logic [5:0]         vec_add_shift_q;
    logic signed [31:0] vec_add_offset_q;
    logic signed [31:0] vec_add_value_q [p_compute_lanes];

    // Combinational helpers
    wire logic [5:0] total_beats_c = (i_tile_beats_per_row == 5'd2) ? {i_tile_rows, 1'b0} : {1'b0, i_tile_rows};
    wire logic [5:0] total_beats_m1_c = total_beats_c - 6'd1;
    wire logic [31:0] row_bytes_c = {27'd0, i_tile_beats_per_row[1:0], 3'b000};
    wire logic rd_coalesce_c = (i_row_stride == row_bytes_c) && (i_tile_rows > 5'd1);

    wire logic collect_full = (wr_beat_q >= total_beats_q);
    wire logic collect_fire = (st_q == ST_COLLECT) && !collect_full && i_in_valid;
    wire logic out_fire     = (st_q == ST_OUT) && i_out_ready;

    wire logic in_run    = (st_q == ST_COMPUTE);
    wire logic in_active = (st_q == ST_COMPUTE) || (st_q == ST_DRAIN);
    wire logic [5:0] grp_idx    = {sb_q, slot_q};
    wire logic       grp_in_rng = ({1'b0, grp_idx} < n_groups_q);
    wire logic       launch_s0  = in_run && (phase_q == 2'd0) && grp_in_rng;
    wire logic       launch_s1  = in_run && (phase_q == 2'd1) && grp_in_rng;
    wire logic       launch_s2  = in_run && (phase_q == 2'd2) && grp_in_rng;
    wire logic       launch_any = launch_s0 || launch_s1 || launch_s2;

    wire logic wb_s0 = in_active && pipe_vld_q[6] && (pipe_ph_q[6] == 2'd0);
    wire logic wb_s1 = in_active && pipe_vld_q[6] && (pipe_ph_q[6] == 2'd1);
    wire logic wb_s2 = in_active && pipe_vld_q[7] && (pipe_ph_q[7] == 2'd2);

    wire [4:0] rd_beat_idx = {sb_q, slot_q[2:1]};
    wire [31:0] raw_a_half = slot_q[0] ? buf_a_hi[rd_beat_idx] : buf_a_lo[rd_beat_idx];
    wire [31:0] raw_b_half = slot_q[0] ? buf_b_hi[rd_beat_idx] : buf_b_lo[rd_beat_idx];
    wire [4:0] wb_s2_beat  = {pipe_sb_q[7], pipe_slot_q[7][2:1]};
    wire       wb_s2_hi    = pipe_slot_q[7][0];
    wire [2:0] wb_acc_idx  = pipe_slot_q[6];
    wire [2:0] pre_acc_idx = pipe_slot_q[5];

    logic signed [31:0] add_val_d [p_compute_lanes];
    logic [31:0]        wb_out_half;

    for (genvar lane = 0; lane < p_compute_lanes; lane++) begin : g_fuse_lanes
        wire signed [7:0]  a_byte = $signed(raw_a_half[8*lane +: 8]);
        wire signed [7:0]  b_byte = $signed(raw_b_half[8*lane +: 8]);
        wire signed [8:0]  a_off  = $signed({a_byte[7], a_byte}) + i_fuse_in1_zp;
        wire signed [8:0]  b_off  = $signed({b_byte[7], b_byte}) + i_fuse_in2_zp;
        wire signed [31:0] acc_rd = buf_acc[lane][slot_q];

        assign add_val_d[lane] = (phase_q == 2'd0) ? {{23{a_off[8]}}, a_off} :
                                 (phase_q == 2'd1) ? {{23{b_off[8]}}, b_off} : acc_rd;
        assign wb_out_half[8*lane +: 8] = i_vec_add_s8[lane];
        assign o_vec_add_value[lane]    = vec_add_value_q[lane];
    end

    wire logic last_sb = (sb_q >= last_sb_q);

    // Control FSM
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st_q                 <= ST_WAIT_TILE;
            st_rd_q              <= RD_IDLE;
            tile_rows_q          <= 5'd0;
            tile_beats_per_row_q <= 2'd0;
            total_beats_q        <= 6'd0;
            n_groups_q           <= 7'd0;
            last_sb_q            <= 3'd0;
            rd_base_addr_q       <= 32'd0;
            rd_row_stride_q      <= 32'd0;
            rd_coalesce_q        <= 1'b0;
            wr_beat_q            <= 6'd0;
            rd_beat_q            <= 6'd0;
            out_beat_q           <= 6'd0;
            fuse_hold_fetch_q    <= 1'b0;
            sb_q                 <= 3'd0;
            phase_q              <= 2'd0;
            slot_q               <= 3'd0;
            pipe_vld_q           <= 8'd0;
            vec_add_en_q         <= 1'b0;
            vec_add_valid_q      <= 1'b0;
        end else if (i_init_oa || !fuse_active) begin
            st_q                 <= ST_WAIT_TILE;
            st_rd_q              <= RD_IDLE;
            tile_rows_q          <= 5'd0;
            tile_beats_per_row_q <= 2'd0;
            total_beats_q        <= 6'd0;
            n_groups_q           <= 7'd0;
            last_sb_q            <= 3'd0;
            rd_base_addr_q       <= 32'd0;
            rd_row_stride_q      <= 32'd0;
            rd_coalesce_q        <= 1'b0;
            wr_beat_q            <= 6'd0;
            rd_beat_q            <= 6'd0;
            out_beat_q           <= 6'd0;
            fuse_hold_fetch_q    <= 1'b0;
            sb_q                 <= 3'd0;
            phase_q              <= 2'd0;
            slot_q               <= 3'd0;
            pipe_vld_q           <= 8'd0;
            vec_add_en_q         <= 1'b0;
            vec_add_valid_q      <= 1'b0;
        end else begin
            // Hold vec_requant from fetching tile T+1 as soon as tile T's last fetch issues
            if (i_tile_fetch_last) begin
                fuse_hold_fetch_q <= 1'b1;
            end

            vec_add_en_q    <= in_run || ((st_q == ST_DRAIN) && (|pipe_vld_q));
            vec_add_valid_q <= launch_any;
            pipe_vld_q      <= in_active ? {pipe_vld_q[6:0], launch_any} : 8'd0;

            // Residual B prefetch FSM
            case (st_rd_q)
                RD_IDLE: begin
                    if ((st_q == ST_WAIT_TILE) && i_tile_ready) begin
                        rd_beat_q <= 6'd0;
                        st_rd_q   <= RD_REQ;
                    end
                end
                RD_REQ: begin
                    if (i_dw_rd_granted) begin
                        rd_beat_q <= 6'd0;
                        st_rd_q   <= RD_WAIT;
                    end
                end
                RD_WAIT: begin
                    if (i_dw_rd_raw_valid) begin
                        rd_beat_q <= rd_beat_q + 6'd1;
                    end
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

            // Main tile FSM
            case (st_q)
                ST_WAIT_TILE: begin
                    if (i_tile_ready) begin
                        tile_rows_q          <= i_tile_rows;
                        tile_beats_per_row_q <= i_tile_beats_per_row[1:0];
                        total_beats_q        <= total_beats_c;
                        n_groups_q           <= {total_beats_c, 1'b0};
                        last_sb_q            <= total_beats_m1_c[4:2];
                        rd_base_addr_q       <= i_fuse_rhs_base + i_tile_offset;
                        rd_row_stride_q      <= i_row_stride;
                        rd_coalesce_q        <= rd_coalesce_c;
                        wr_beat_q            <= 6'd0;
                        out_beat_q           <= 6'd0;
                        st_q                 <= ST_COLLECT;
                    end
                end

                ST_COLLECT: begin
                    if (collect_fire) begin
                        wr_beat_q <= wr_beat_q + 6'd1;
                    end
                    if (collect_full && (st_rd_q == RD_DONE) && !i_rq_pipe_busy) begin
                        sb_q       <= 3'd0;
                        phase_q    <= 2'd0;
                        slot_q     <= 3'd0;
                        pipe_vld_q <= 8'd0;
                        st_q       <= ST_COMPUTE;
                    end
                end

                ST_COMPUTE: begin
                    if (slot_q == 3'd7) begin
                        slot_q <= 3'd0;
                        if (phase_q == 2'd2) begin
                            phase_q <= 2'd0;
                            if (last_sb) begin
                                st_q <= ST_DRAIN;
                            end else begin
                                sb_q <= sb_q + 3'd1;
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
                        st_q       <= ST_OUT;
                    end
                end

                ST_OUT: begin
                    if (out_fire) begin
                        if ((out_beat_q + 6'd1) >= total_beats_q) begin
                            fuse_hold_fetch_q <= 1'b0;
                            st_q              <= ST_WAIT_TILE;
                        end else begin
                            out_beat_q <= out_beat_q + 6'd1;
                        end
                    end
                end

                default: st_q <= ST_WAIT_TILE;
            endcase
        end
    end

    // Datapath & buffers (no async reset on arrays)
    always_ff @(posedge clk) begin
        if (collect_fire) begin
            buf_a_lo[wr_beat_q[4:0]] <= i_in_data[31:0];
            buf_a_hi[wr_beat_q[4:0]] <= i_in_data[63:32];
            buf_mask[wr_beat_q[4:0]] <= i_in_mask;
        end else if (wb_s2) begin
            if (!wb_s2_hi) begin
                buf_a_lo[wb_s2_beat] <= wb_out_half;
            end else begin
                buf_a_hi[wb_s2_beat] <= wb_out_half;
            end
        end

        if ((st_rd_q == RD_WAIT) && i_dw_rd_raw_valid) begin
            buf_b_lo[rd_beat_q[4:0]] <= i_dw_rd_raw_data[31:0];
            buf_b_hi[rd_beat_q[4:0]] <= i_dw_rd_raw_data[63:32];
        end

        if (in_active) begin
            pipe_ph_q[0]   <= phase_q;
            pipe_sb_q[0]   <= sb_q;
            pipe_slot_q[0] <= slot_q;
            for (int p = 1; p < 8; p++) begin
                pipe_ph_q[p]   <= pipe_ph_q[p-1];
                pipe_sb_q[p]   <= pipe_sb_q[p-1];
                pipe_slot_q[p] <= pipe_slot_q[p-1];
            end
            for (int lane_i = 0; lane_i < p_compute_lanes; lane_i++) begin
                acc_wb_rd_q[lane_i] <= buf_acc[lane_i][pre_acc_idx];
            end
        end

        if (in_run) begin
            vec_add_mul_q    <= (phase_q == 2'd0) ? i_fuse_in1_mult :
                                (phase_q == 2'd1) ? i_fuse_in2_mult : i_fuse_out_mult;
            vec_add_shift_q  <= (phase_q == 2'd0) ? i_fuse_s0_shift :
                                (phase_q == 2'd1) ? i_fuse_s1_shift : i_fuse_s2_shift;
            vec_add_offset_q <= (phase_q == 2'd2) ? {{24{i_fuse_out_zp[7]}}, i_fuse_out_zp} : 32'sd0;
            for (int lane_i = 0; lane_i < p_compute_lanes; lane_i++) begin
                vec_add_value_q[lane_i] <= add_val_d[lane_i];
            end
        end

        if (wb_s0) begin
            for (int lane_i = 0; lane_i < p_compute_lanes; lane_i++) begin
                buf_acc[lane_i][wb_acc_idx] <= i_vec_add_rounded[lane_i];
            end
        end else if (wb_s1) begin
            for (int lane_i = 0; lane_i < p_compute_lanes; lane_i++) begin
                buf_acc[lane_i][wb_acc_idx] <= acc_wb_rd_q[lane_i] + i_vec_add_rounded[lane_i];
            end
        end
    end

    // Outputs with 0-cycle combinational bypass when !fuse_active
    assign o_fuse_hold_fetch = fuse_active && fuse_hold_fetch_q;

    assign o_in_ready   = fuse_active ? ((st_q == ST_COLLECT) && !collect_full) : i_out_ready;
    assign o_out_valid  = fuse_active ? (st_q == ST_OUT) : i_in_valid;
    assign o_out_data   = fuse_active ? {buf_a_hi[out_beat_q[4:0]], buf_a_lo[out_beat_q[4:0]]} : i_in_data;
    assign o_out_mask   = fuse_active ? buf_mask[out_beat_q[4:0]] : i_in_mask;
    assign o_out_is_dw  = fuse_active ? 1'b0 : i_in_is_dw;
    assign o_out_dw_tag = fuse_active ? 1'b0 : i_in_dw_tag;

    // dw_rd DMA outputs
    assign o_dw_rd_req          = fuse_active && (st_rd_q == RD_REQ);
    assign o_dw_rd_start        = o_dw_rd_req && i_dw_rd_granted;
    assign o_dw_rd_base_addr    = rd_base_addr_q;
    assign o_dw_rd_row_stride   = rd_row_stride_q;
    assign o_dw_rd_rows_to_read = rd_coalesce_q ? 32'd1 : {27'd0, tile_rows_q};
    assign o_dw_rd_valid_cols   = rd_coalesce_q ? {23'd0, total_beats_q, 3'b000} :
                                                  {27'd0, tile_beats_per_row_q, 3'b000};
    assign o_dw_rd_burst_len_m1 = rd_coalesce_q ? ({2'd0, total_beats_q} - 8'd1) :
                                                  ({6'd0, tile_beats_per_row_q} - 8'd1);

    // vec_requant ADD_S8 outputs
    assign o_vec_add_en         = vec_add_en_q;
    assign o_vec_add_valid      = vec_add_valid_q;
    assign o_vec_add_multiplier = vec_add_mul_q;
    assign o_vec_add_shift      = vec_add_shift_q;
    assign o_vec_add_offset     = vec_add_offset_q;
    assign o_vec_add_min        = {{24{i_fuse_act_min[7]}}, i_fuse_act_min};
    assign o_vec_add_max        = {{24{i_fuse_act_max[7]}}, i_fuse_act_max};

    wire logic _unused_fuse = ^{i_dw_rd_error};

endmodule

`default_nettype wire
