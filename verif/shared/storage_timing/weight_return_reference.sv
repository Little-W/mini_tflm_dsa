// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module weight_return_reference #(
    parameter int p_width = 128
) (
    input wire logic [p_width-1:0] i_bank_zero,
    input wire logic [p_width-1:0] i_chunk [4],
    input wire logic [p_width-1:0] i_saved,
    input wire logic i_return_bank,
    input wire logic [1:0] i_return_chunk,
    input wire logic i_return_matches,
    output logic [p_width-1:0] o_data
);
    logic [p_width-1:0] bank_data [2];
    assign bank_data[0] = i_bank_zero;
    assign bank_data[1] = i_chunk[i_return_chunk];
    assign o_data = i_return_matches ? bank_data[i_return_bank] : i_saved;
endmodule

`default_nettype wire
