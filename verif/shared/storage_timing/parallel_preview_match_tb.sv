// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module parallel_preview_match_tb;
    logic select_request, windowed, valid_a, valid_b;
    logic [31:0] address_a, address_b, index_a, index_b;
    logic [3:0] saved_set;
    logic candidate, reference;
    logic [31:0] address_selected, index_selected;
    logic valid_selected;

    assign address_selected = select_request ? address_a : address_b;
    assign index_selected = select_request ? index_a : index_b;
    assign valid_selected = select_request ? valid_a : valid_b;
    conv_cache_preview_set_match #(.p_set_width(4), .p_line_shift(7)) u_reference (
        .i_request_address(address_selected), .i_request_index(index_selected),
        .i_windowed(windowed), .i_index_valid(valid_selected),
        .i_saved_set(saved_set), .o_match(reference)
    );
    parallel_preview_match #(.p_set_width(4), .p_line_shift(7)) u_candidate (
        .i_select(select_request), .i_address_a(address_a), .i_address_b(address_b),
        .i_index_a(index_a), .i_index_b(index_b), .i_index_valid_a(valid_a),
        .i_index_valid_b(valid_b), .i_windowed(windowed), .i_saved_set(saved_set),
        .o_match(candidate)
    );

    function automatic logic four_state(input int value);
        case (value)
            0: four_state = 1'b0;
            1: four_state = 1'b1;
            2: four_state = 1'bx;
            default: four_state = 1'bz;
        endcase
    endfunction

    initial begin
        for (int trial = 0; trial < 10000; trial++) begin
            address_a = $urandom; address_b = $urandom;
            index_a = $urandom; index_b = $urandom;
            saved_set = 4'($urandom);
            {select_request, windowed, valid_a, valid_b} = 4'($urandom);
`ifndef VERILATOR
            if (trial >= 1000) begin
                select_request = four_state($urandom_range(0, 3));
                windowed = four_state($urandom_range(0, 3));
                valid_a = four_state($urandom_range(0, 3));
                valid_b = four_state($urandom_range(0, 3));
                address_a[$urandom_range(0, 31)] = four_state($urandom_range(0, 3));
                address_b[$urandom_range(0, 31)] = four_state($urandom_range(0, 3));
                index_a[$urandom_range(0, 3)] = four_state($urandom_range(0, 3));
                index_b[$urandom_range(0, 3)] = four_state($urandom_range(0, 3));
                saved_set[$urandom_range(0, 3)] = four_state($urandom_range(0, 3));
            end
`endif
            #1;
            if (candidate !== reference) $fatal(1, "Mismatch at trial %0d", trial);
        end
        $display("PASS: 10000 preview comparisons");
        $finish;
    end
endmodule

`default_nettype wire
