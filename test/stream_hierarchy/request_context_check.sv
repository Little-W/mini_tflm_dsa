module request_context_check (
  input logic zero_stream, column_after, active_after, group_after, word_boundary,
  input logic [5:0] row_condition,
  input logic [2:0] row_phase,
  input logic row_word_hit,
  output logic [2:0] actual, expected,
  output logic equivalent
);
  conv_stream_request_context dut (
    .i_zero_stream(zero_stream), .i_column_after(column_after), .i_active_after(active_after),
    .i_group_after(group_after), .i_word_boundary(word_boundary), .i_row_condition(row_condition),
    .i_row_phase(row_phase), .i_row_word_hit(row_word_hit),
    .o_stream_eligible(actual[0]), .o_row_eligible(actual[1]), .o_row_context(actual[2])
  );
  assign expected[0] = !zero_stream && column_after && active_after && group_after && word_boundary;
  assign expected[1] = (&row_condition) && !row_word_hit;
  assign expected[2] = ((&row_condition) && (|row_phase)) && !row_word_hit;
  assign equivalent = actual == expected;
endmodule

`timescale 1ns/1ps
module tb;
  reg [14:0] stimulus;
  wire [2:0] actual, expected;
  wire equivalent;
  integer seed = 32'h453982ae;
  request_context_check dut (
    .zero_stream(stimulus[0]), .column_after(stimulus[1]), .active_after(stimulus[2]),
    .group_after(stimulus[3]), .word_boundary(stimulus[4]), .row_condition(stimulus[10:5]),
    .row_phase(stimulus[13:11]), .row_word_hit(stimulus[14]), .actual(actual), .expected(expected),
    .equivalent(equivalent)
  );
  initial begin
    for (integer sample = 0; sample < 40000; sample++) begin
      stimulus = $random(seed);
      if (sample % 2 == 0) stimulus[sample % 15] = 1'bx;
      if (sample % 3 == 0) stimulus[(sample+1) % 15] = 1'bz;
      #1;
      if (actual !== expected) $fatal(1, "request context mismatch at sample %0d", sample);
    end
    $display("REQUEST_CONTEXT_PASS checks=40000");
    $finish;
  end
endmodule
