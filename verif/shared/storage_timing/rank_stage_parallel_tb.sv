// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module rank_stage_parallel_tb;
    logic clk, rst_n, bypass, valid, ready;
    logic [162:0] data;
    logic reference_ready, reference_valid, candidate_ready, candidate_valid, select_live;
    logic [162:0] reference_data, candidate_data, live_data, saved_data;
    integer count;
    conv_im2col_rank_stage #(.p_width(163)) u_reference (
        .i_clk(clk), .i_rst_n(rst_n), .i_bypass(bypass), .i_valid(valid),
        .o_ready(reference_ready), .i_data(data), .o_valid(reference_valid),
        .i_ready(ready), .o_data(reference_data)
    );
    rank_stage_parallel #(.p_width(163)) u_candidate (
        .i_clk(clk), .i_rst_n(rst_n), .i_bypass(bypass), .i_valid(valid),
        .i_ready(ready), .i_data(data), .o_ready(candidate_ready),
        .o_valid(candidate_valid), .o_data(candidate_data), .o_select_live(select_live),
        .o_live_data(live_data), .o_saved_data(saved_data)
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
        clk = 0; rst_n = 0; bypass = 0; valid = 0; ready = 0; data = '0; count = 0;
        #1; clk = 1; #1; clk = 0; rst_n = 1;
        for (int cycle = 0; cycle < 10000; cycle++) begin
            data = {$urandom, $urandom, $urandom, $urandom, $urandom, 3'($urandom)};
            {bypass, valid, ready} = 3'($urandom);
            rst_n = (cycle % 97 != 0);
`ifndef VERILATOR
            if (cycle >= 1000) begin
                bypass = four_state($urandom_range(0, 3));
                valid = four_state($urandom_range(0, 3));
                ready = four_state($urandom_range(0, 3));
                data[$urandom_range(0, 162)] = four_state($urandom_range(0, 3));
            end
`endif
            #1;
            if ({candidate_ready, candidate_valid, candidate_data} !==
                {reference_ready, reference_valid, reference_data}) $fatal(1, "Mismatch before edge %0d", cycle);
            clk = 1; #1;
            if ({candidate_ready, candidate_valid, candidate_data} !==
                {reference_ready, reference_valid, reference_data}) $fatal(1, "Mismatch after edge %0d", cycle);
            clk = 0; count++;
        end
        $display("PASS: %0d rank stage cycles", count);
        $finish;
    end
endmodule

`default_nettype wire
