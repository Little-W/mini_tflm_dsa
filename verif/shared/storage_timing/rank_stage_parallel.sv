// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// Keep both request sources available for parallel downstream comparisons.
module rank_stage_parallel #(
    parameter int unsigned p_width = 163
) (
    input wire logic i_clk, i_rst_n, i_bypass, i_valid, i_ready,
    input wire logic [p_width-1:0] i_data,
    output logic o_ready, o_valid,
    output logic [p_width-1:0] o_data,
    output logic o_select_live,
    output logic [p_width-1:0] o_live_data, o_saved_data
);
    logic saved_valid;
    logic [p_width-1:0] saved_data;
    logic save_valid;

    assign o_ready = !saved_valid || i_ready;
    assign o_valid = i_rst_n && (saved_valid || (i_bypass && i_valid));
    assign o_select_live = i_rst_n && !saved_valid && i_bypass && i_valid;
    assign o_live_data = i_data;
    assign o_saved_data = saved_data;
    assign o_data = o_select_live ? o_live_data : o_saved_data;
    assign save_valid = o_ready && i_valid && (saved_valid || !i_bypass || !i_ready);
    always_ff @(posedge i_clk or negedge i_rst_n) begin
        if (!i_rst_n) saved_valid <= 1'b0;
        else if (o_ready) saved_valid <= save_valid;
    end
    always_ff @(posedge i_clk) begin
        if (o_ready && i_valid) saved_data <= i_data;
    end
endmodule

`default_nettype wire
