// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module s16_accum_mask_split (
    input wire logic clk, rst_n, i_flush, i_initialize,
    input wire logic [1023:0] i_bias,
    input wire logic i_issue_valid,
    output logic o_issue_ready,
    input wire logic [4:0] i_issue_base,
    input wire logic [7:0] i_issue_mask,
    input wire logic [127:0] i_activation,
    input wire logic [63:0] i_weight,
    input wire logic i_snapshot_request,
    output logic o_snapshot_valid,
    input wire logic i_snapshot_ready,
    output logic [1023:0] o_snapshot_data,
    output logic o_pending, o_snapshot_overflow
);
    logic signed [31:0] accum [16];
    logic signed [23:0] product [8], issue_product [8];
    logic signed [63:0] bias [16], snapshot_sum [16];
    logic signed [31:0] snapshot_accum [16], issue_base [8], fallback_base [8], fallback_sum [8];
    logic signed [32:0] issue_sum [8], pending_sum [8];
    logic [7:0] lane_overflow, fallback_overflow, pending_mask;
    (* keep = "true", dont_touch = "true" *) logic [7:0] overflow_mask;
    logic issue_ready, issue_fire, snapshot_valid, snapshot_fire;
    logic pending, pending_group, overflow_sticky;

    assign issue_ready = rst_n && !i_flush && !i_initialize && !i_snapshot_request &&
        ((i_issue_base == 5'd0) || (i_issue_base == 5'd8));
    assign issue_fire = i_issue_valid && issue_ready;
    assign snapshot_valid = rst_n && !i_flush && !i_initialize && i_snapshot_request;
    assign snapshot_fire = snapshot_valid && i_snapshot_ready;

    for (genvar lane = 0; lane < 8; lane++) begin : g_lane
        assign issue_product[lane] = $signed(i_activation[16*lane+:16]) * $signed(i_weight[8*lane+:8]);
        always_comb begin
            issue_base[lane] = i_issue_base[3] ? accum[lane+8] : accum[lane];
            if (pending && pending_mask[lane] && (pending_group == i_issue_base[3]))
                issue_base[lane] = pending_sum[lane][31:0];
        end
        assign issue_sum[lane] = {issue_base[lane][31], issue_base[lane]} +
            {{9{issue_product[lane][23]}}, issue_product[lane]};
        assign fallback_base[lane] = pending_group ? accum[lane+8] : accum[lane];
        assign fallback_sum[lane] = fallback_base[lane] + {{8{product[lane][23]}}, product[lane]};
        assign fallback_overflow[lane] = (fallback_base[lane][31] == product[lane][23]) &&
            (fallback_sum[lane][31] != fallback_base[lane][31]);
        always_comb begin
            case (pending)
                1'b0: lane_overflow[lane] = 1'b0;
                1'b1: lane_overflow[lane] = overflow_mask[lane] &&
                    (pending_sum[lane][32] != pending_sum[lane][31]);
                default: lane_overflow[lane] = pending && overflow_mask[lane] && fallback_overflow[lane];
            endcase
        end
        always_ff @(posedge clk) begin
            if (rst_n && !i_flush) begin
                if (i_initialize || snapshot_fire) begin
                    bias[lane] <= $signed(i_bias[64*lane+:64]);
                    bias[lane+8] <= $signed(i_bias[64*(lane+8)+:64]);
                    accum[lane] <= 32'sd0;
                    accum[lane+8] <= 32'sd0;
                end else if (pending && pending_mask[lane]) begin
                    if (pending_group) accum[lane+8] <= pending_sum[lane][31:0];
                    else accum[lane] <= pending_sum[lane][31:0];
                end
            end
        end
        always_comb begin
            case (pending)
                1'b0: begin
                    snapshot_accum[lane] = accum[lane];
                    snapshot_accum[lane+8] = accum[lane+8];
                end
                1'b1: begin
                    snapshot_accum[lane] = pending_mask[lane] && !pending_group ? pending_sum[lane][31:0] : accum[lane];
                    snapshot_accum[lane+8] = pending_mask[lane] && pending_group ? pending_sum[lane][31:0] : accum[lane+8];
                end
                default: begin
                    snapshot_accum[lane] = pending && pending_mask[lane] && !pending_group ? fallback_sum[lane] : accum[lane];
                    snapshot_accum[lane+8] = pending && pending_mask[lane] && pending_group ? fallback_sum[lane] : accum[lane+8];
                end
            endcase
        end
        assign snapshot_sum[lane] = bias[lane] + {{32{snapshot_accum[lane][31]}}, snapshot_accum[lane]};
        assign snapshot_sum[lane+8] = bias[lane+8] + {{32{snapshot_accum[lane+8][31]}}, snapshot_accum[lane+8]};
        assign o_snapshot_data[64*lane+:64] = snapshot_sum[lane];
        assign o_snapshot_data[64*(lane+8)+:64] = snapshot_sum[lane+8];
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pending <= 1'b0; pending_mask <= '0; overflow_mask <= '0;
            pending_group <= 1'b0; overflow_sticky <= 1'b0;
        end else if (i_flush) begin
            pending <= 1'b0; pending_mask <= '0; overflow_mask <= '0; overflow_sticky <= 1'b0;
        end else if (i_initialize || snapshot_fire) begin
            pending <= 1'b0; pending_mask <= '0; overflow_mask <= '0; overflow_sticky <= 1'b0;
        end else begin
            if (|lane_overflow) overflow_sticky <= 1'b1;
            pending <= issue_fire;
            if (issue_fire) begin
                pending_group <= i_issue_base[3];
                pending_mask <= i_issue_mask;
                overflow_mask <= i_issue_mask;
                for (int lane = 0; lane < 8; lane++) begin
                    pending_sum[lane] <= issue_sum[lane];
                    product[lane] <= issue_product[lane];
                end
            end
        end
    end
    assign o_issue_ready = issue_ready;
    assign o_snapshot_valid = snapshot_valid;
    assign o_pending = pending;
    assign o_snapshot_overflow = overflow_sticky || (|lane_overflow);
endmodule

`default_nettype wire
