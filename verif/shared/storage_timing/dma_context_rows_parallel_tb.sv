// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module dma_context_rows_parallel_tb;
    logic clk = 0, write_en = 0;
    logic [1:0] write_addr = 0, read_addr = 0;
    logic [4:0] write_rows = 0, current_row = 0;
    logic reference_equal, candidate_equal;
    dma_context_rows_reference u_reference (
        .clk(clk), .i_write(write_en), .i_write_addr(write_addr), .i_read_addr(read_addr),
        .i_write_rows(write_rows), .i_current_row(current_row), .o_equal(reference_equal)
    );
    dma_context_rows_parallel u_candidate (
        .clk(clk), .i_write(write_en), .i_write_addr(write_addr), .i_read_addr(read_addr),
        .i_write_rows(write_rows), .i_current_row(current_row), .o_equal(candidate_equal)
    );
    initial begin
        for (int slot = 0; slot < 4; slot++) begin
            write_en = 1; write_addr = 2'(slot); write_rows = 5'(slot+1);
            #1; clk = 1; #1; clk = 0;
        end
        for (int cycle = 0; cycle < 20000; cycle++) begin
            write_en = 1'($urandom); write_addr = 2'($urandom); read_addr = 2'($urandom);
            write_rows = 5'($urandom); current_row = 5'($urandom);
            #1;
            if (candidate_equal !== reference_equal) $fatal(1, "Mismatch before edge %0d", cycle);
            clk = 1; #1;
            if (candidate_equal !== reference_equal) $fatal(1, "Mismatch after edge %0d", cycle);
            clk = 0;
        end
        $display("PASS: 20000 context row comparison cycles");
        $finish;
    end
endmodule

`default_nettype wire
