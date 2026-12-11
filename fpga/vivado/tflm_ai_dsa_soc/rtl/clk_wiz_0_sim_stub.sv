`timescale 1ns / 1ps

`ifndef XILINX_CLK_WIZ_IP
module clk_wiz_0 (
    output wire clk_out1,
    input  wire reset,
    output wire locked,
    input  wire clk_in1,
    input  wire clk_in1_p,
    input  wire clk_in1_n
);

    wire unused_clk_in1_n = clk_in1_n;
    wire clk_in1_selected = (clk_in1_p === 1'bz) ? clk_in1 : clk_in1_p;

    assign clk_out1 = clk_in1_selected;
    assign locked   = ~reset;

endmodule
`endif
