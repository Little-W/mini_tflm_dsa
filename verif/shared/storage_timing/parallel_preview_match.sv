// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// Compare both request sources before selecting the active request.
module parallel_preview_match #(
    parameter int p_set_width = 4,
    parameter int p_line_shift = 7
) (
    input wire logic i_select,
    input wire logic [31:0] i_address_a, i_address_b,
    input wire logic [31:0] i_index_a, i_index_b,
    input wire logic i_index_valid_a, i_index_valid_b,
    input wire logic i_windowed,
    input wire logic [p_set_width-1:0] i_saved_set,
    output logic o_match
);
    logic match_a, match_b, match_unknown;
    logic [31:0] selected_address, selected_index;
    logic selected_index_valid;

    conv_cache_preview_set_match #(.p_set_width(p_set_width), .p_line_shift(p_line_shift)) u_a (
        .i_request_address(i_address_a), .i_request_index(i_index_a),
        .i_windowed(i_windowed), .i_index_valid(i_index_valid_a),
        .i_saved_set(i_saved_set), .o_match(match_a)
    );
    conv_cache_preview_set_match #(.p_set_width(p_set_width), .p_line_shift(p_line_shift)) u_b (
        .i_request_address(i_address_b), .i_request_index(i_index_b),
        .i_windowed(i_windowed), .i_index_valid(i_index_valid_b),
        .i_saved_set(i_saved_set), .o_match(match_b)
    );
    assign selected_address = i_select ? i_address_a : i_address_b;
    assign selected_index = i_select ? i_index_a : i_index_b;
    assign selected_index_valid = i_select ? i_index_valid_a : i_index_valid_b;
    conv_cache_preview_set_match #(.p_set_width(p_set_width), .p_line_shift(p_line_shift)) u_unknown (
        .i_request_address(selected_address), .i_request_index(selected_index),
        .i_windowed(i_windowed), .i_index_valid(selected_index_valid),
        .i_saved_set(i_saved_set), .o_match(match_unknown)
    );
    always_comb begin
        o_match = match_unknown;
        case (i_select)
            1'b0: o_match = match_b;
            1'b1: o_match = match_a;
            default: begin end
        endcase
    end
endmodule

`default_nettype wire
