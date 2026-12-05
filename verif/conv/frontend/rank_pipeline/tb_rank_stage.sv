`timescale 1ns/1ps
module tb_rank_stage;
  localparam int WIDTH = 163;
  logic clk = 0, rst_n = 0, in_valid = 0, in_ready, out_valid, out_ready = 0;
  logic [WIDTH-1:0] in_data = '0, out_data;
  logic [WIDTH-1:0] first, second, third;
  int checks = 0;
  always #5 clk = ~clk;

  conv_im2col_rank_stage #(.p_width(WIDTH)) dut (
    .i_clk(clk), .i_rst_n(rst_n), .i_bypass(1'b0), .i_valid(in_valid), .o_ready(in_ready),
    .i_data(in_data), .o_valid(out_valid), .i_ready(out_ready), .o_data(out_data)
  );

  task automatic check(input bit condition, input string message);
    checks++;
    if (!condition) $fatal(1, "%s", message);
  endtask

  initial begin
    first = {32'h12345678, 32'hffffffff, 32'h80000000, 32'h00000000, 32'hffffffff, 3'b101};
    second = {32'h87654321, 32'h00000000, 32'h7fffffff, 32'hffffffff, 32'h80000000, 3'b010};
    third = {32'hffffffff, 32'h12345678, 32'h00000000, 32'h80000000, 32'h00000001, 3'b111};
    repeat (2) @(negedge clk);
    rst_n = 1;
    check(in_ready && !out_valid, "empty stage after reset");
    in_data = first; in_valid = 1;
    @(negedge clk);
    check(out_valid && out_data === first && !in_ready, "first request stored");
    in_data = second;
    repeat (4) begin
      @(negedge clk);
      check(out_valid && out_data === first && !in_ready, "payload changed during stall");
    end
    in_valid = 0;
    @(negedge clk);
    check(out_valid && out_data === first && !in_ready, "cancel changed stalled request");
    in_valid = 1;
    out_ready = 1;
    @(negedge clk);
    check(out_valid && out_data === second && in_ready, "same-cycle replacement");
    in_valid = 0;
    @(negedge clk);
    check(!out_valid && in_ready, "stage did not drain");
    // 撤销尚未接收的请求时，上游撤回有效位，后续有效请求仍可接收。
    out_ready = 0; in_data = third; in_valid = 0;
    @(negedge clk);
    check(!out_valid, "cancelled input entered stage");
    in_valid = 1;
    @(negedge clk);
    check(out_valid && out_data === third, "request after cancellation");
    // 配置切换要求上游等待有效请求排空；复位立即清除有效位。
    rst_n = 0;
    #1;
    check(!out_valid && in_ready, "reset did not invalidate request");
    in_valid = 0; out_ready = 1;
    @(negedge clk); rst_n = 1;
    @(negedge clk);
    check(!out_valid, "stale request after reset");
    $display("RANK_STAGE_PASS checks=%0d", checks);
    $finish;
  end
endmodule
