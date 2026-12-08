// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// Prepare both upper sums while the low four bits determine the carry.
(* use_dsp = "no" *)
module sample_offsets_split #(
    parameter int unsigned p_lanes = 8
) (
    input wire logic [p_lanes-1:0][7:0] i_data,
    input wire logic [8:0] i_offset,
    output logic [p_lanes-1:0][8:0] o_sum
);
    for (genvar lane = 0; lane < p_lanes; lane++) begin : g_lane
        logic [8:0] operand, reference_sum, split_sum;
        logic [4:0] low_sum, high_zero, high_one;
        assign operand = {i_data[lane][7], i_data[lane]};
        assign reference_sum = operand + i_offset;
        assign low_sum = {1'b0, operand[3:0]} + {1'b0, i_offset[3:0]};
        assign high_zero = operand[8:4] + i_offset[8:4];
        assign high_one = operand[8:4] + i_offset[8:4] + 5'd1;
        assign split_sum = {low_sum[4] ? high_one : high_zero, low_sum[3:0]};
        always_comb begin
            o_sum[lane] = reference_sum;
            case (^{operand, i_offset})
                1'b0, 1'b1: o_sum[lane] = split_sum;
                default: begin end
            endcase
        end
    end
endmodule

`default_nettype wire
