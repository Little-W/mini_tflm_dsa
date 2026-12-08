// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module parallel_weight_return_tb;
    logic [127:0] bank_zero, chunk [4], saved, data, reference;
    logic return_bank, return_matches;
    logic [1:0] return_chunk;
    weight_return_reference u_reference (
        .i_bank_zero(bank_zero), .i_chunk(chunk), .i_saved(saved),
        .i_return_bank(return_bank), .i_return_chunk(return_chunk),
        .i_return_matches(return_matches), .o_data(reference)
    );
    parallel_weight_return u_candidate (
        .i_bank_zero(bank_zero), .i_chunk(chunk), .i_saved(saved),
        .i_return_bank(return_bank), .i_return_chunk(return_chunk),
        .i_return_matches(return_matches), .o_data(data)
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
            bank_zero = {$urandom, $urandom, $urandom, $urandom};
            saved = {$urandom, $urandom, $urandom, $urandom};
            for (int i = 0; i < 4; i++) chunk[i] = {$urandom, $urandom, $urandom, $urandom};
            {return_bank, return_chunk, return_matches} = 4'($urandom);
            #1;
            if (data !== reference) $fatal(1, "Mismatch at trial %0d", trial);
        end
        $display("PASS: 10000 binary selections");
`ifndef VERILATOR
        for (int trial = 0; trial < 10000; trial++) begin
            bank_zero = {$urandom, $urandom, $urandom, $urandom};
            saved = {$urandom, $urandom, $urandom, $urandom};
            for (int i = 0; i < 4; i++) chunk[i] = {$urandom, $urandom, $urandom, $urandom};
            return_bank = four_state($urandom_range(0, 3));
            return_matches = four_state($urandom_range(0, 3));
            return_chunk[0] = four_state($urandom_range(0, 3));
            return_chunk[1] = four_state($urandom_range(0, 3));
            chunk[$urandom_range(0, 3)][$urandom_range(0, 127)] = four_state($urandom_range(0, 3));
            saved[$urandom_range(0, 127)] = four_state($urandom_range(0, 3));
            #1;
            if (data !== reference) $fatal(1, "Four-state mismatch at trial %0d", trial);
        end
        $display("PASS: 10000 four-state selections");
`endif
        $finish;
    end
endmodule

`default_nettype wire
