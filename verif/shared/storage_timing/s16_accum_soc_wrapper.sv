// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module s16_dw_vector_accum_grouped (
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
    s16_accum_mask_split u_mask_split (.*);
endmodule

`default_nettype wire
