// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// Select saved weight data or a qualified RAM return without serial data muxes.
module parallel_weight_return #(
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
    logic [p_width-1:0] selected_bank, reference_data, parallel_data;
    logic [p_width-1:0] bank_data [2];
    logic [5:0] selection;
    assign bank_data[0] = i_bank_zero;
    assign bank_data[1] = i_chunk[i_return_chunk];
    assign selected_bank = bank_data[i_return_bank];
    assign reference_data = i_return_matches ? selected_bank : i_saved;
    assign selection[0] = !i_return_matches;
    assign selection[1] = i_return_matches && !i_return_bank;
    for (genvar chunk = 0; chunk < 4; chunk++) begin : g_select
        assign selection[chunk+2] = i_return_matches && i_return_bank && i_return_chunk == 2'(chunk);
    end
    assign parallel_data = (i_saved & {p_width{selection[0]}}) |
        (i_bank_zero & {p_width{selection[1]}}) |
        (i_chunk[0] & {p_width{selection[2]}}) |
        (i_chunk[1] & {p_width{selection[3]}}) |
        (i_chunk[2] & {p_width{selection[4]}}) |
        (i_chunk[3] & {p_width{selection[5]}});
    always_comb begin
        o_data = reference_data;
        case (^{i_return_bank, i_return_chunk, i_return_matches, i_bank_zero,
                i_chunk[0], i_chunk[1], i_chunk[2], i_chunk[3], i_saved})
            1'b0, 1'b1: o_data = parallel_data;
            default: begin end
        endcase
    end
endmodule

`default_nettype wire
