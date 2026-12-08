// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module s16_accum_mask_split_tb;
    logic clk = 0, rst_n = 0, flush = 0, initialize = 0;
    logic issue_valid = 0, snapshot_request = 0, snapshot_ready = 0;
    logic [4:0] issue_base = 0;
    logic [7:0] issue_mask = 0;
    logic [127:0] activation = 0;
    logic [63:0] weight = 0;
    logic [1023:0] bias = 0, reference_data, candidate_data;
    logic reference_ready, reference_valid, reference_pending, reference_overflow;
    logic candidate_ready, candidate_valid, candidate_pending, candidate_overflow;

    s16_dw_vector_accum_grouped reference_dut (
        .clk(clk), .rst_n(rst_n), .i_flush(flush), .i_initialize(initialize),
        .i_bias(bias), .i_issue_valid(issue_valid), .o_issue_ready(reference_ready),
        .i_issue_base(issue_base), .i_issue_mask(issue_mask), .i_activation(activation), .i_weight(weight),
        .i_snapshot_request(snapshot_request), .o_snapshot_valid(reference_valid),
        .i_snapshot_ready(snapshot_ready), .o_snapshot_data(reference_data),
        .o_pending(reference_pending), .o_snapshot_overflow(reference_overflow)
    );
    s16_accum_mask_split candidate_dut (
        .clk(clk), .rst_n(rst_n), .i_flush(flush), .i_initialize(initialize),
        .i_bias(bias), .i_issue_valid(issue_valid), .o_issue_ready(candidate_ready),
        .i_issue_base(issue_base), .i_issue_mask(issue_mask), .i_activation(activation), .i_weight(weight),
        .i_snapshot_request(snapshot_request), .o_snapshot_valid(candidate_valid),
        .i_snapshot_ready(snapshot_ready), .o_snapshot_data(candidate_data),
        .o_pending(candidate_pending), .o_snapshot_overflow(candidate_overflow)
    );
    task automatic check(input int cycle, input bit after_edge);
        if ({candidate_ready, candidate_valid, candidate_pending, candidate_overflow, candidate_data} !==
            {reference_ready, reference_valid, reference_pending, reference_overflow, reference_data})
            $fatal(1, "Mismatch cycle %0d after_edge %0d", cycle, after_edge);
    endtask
    initial begin
        #1; clk = 1; #1; clk = 0; rst_n = 1; initialize = 1;
        #1; clk = 1; #1; clk = 0; initialize = 0;
        reference_dut.accum[0] = 32'sh7fff_ffff;
        candidate_dut.accum[0] = 32'sh7fff_ffff;
        issue_valid = 1; issue_mask = 8'h01; issue_base = 0;
        activation = 128'd1; weight = 64'd1;
        #1; check(-1, 0); clk = 1; #1; check(-1, 1);
        if (!reference_overflow) $fatal(1, "Directed overflow missing");
        clk = 0; issue_valid = 0; initialize = 1;
        #1; clk = 1; #1; clk = 0; initialize = 0;
        for (int cycle = 0; cycle < 20000; cycle++) begin
            rst_n = (cycle % 997 != 0);
            flush = ($urandom_range(0, 120) == 0);
            initialize = ($urandom_range(0, 120) == 0);
            issue_valid = 1'($urandom);
            issue_base = 1'($urandom) ? 5'd8 : 5'd0;
            if ($urandom_range(0, 30) == 0) issue_base = 5'd3;
            issue_mask = 8'($urandom);
            activation = {$urandom, $urandom, $urandom, $urandom};
            weight = {$urandom, $urandom};
            for (int word_index = 0; word_index < 32; word_index++) bias[32*word_index+:32] = $urandom;
            snapshot_request = ($urandom_range(0, 15) == 0);
            snapshot_ready = 1'($urandom);
            #1; check(cycle, 0); clk = 1; #1; check(cycle, 1); clk = 0;
        end
        $display("PASS: 20000 accumulator cycles");
        $finish;
    end
endmodule

`default_nettype wire
