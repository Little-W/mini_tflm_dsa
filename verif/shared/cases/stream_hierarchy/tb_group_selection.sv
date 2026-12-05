`timescale 1ns/1ps
module tb;
  parameter integer WIDTH = 9;
  localparam integer STATE_WIDTH = $bits(conv_im2col_frontend_pkg::st_t);
  reg [STATE_WIDTH-1:0] state;
  reg [7:0] controls;
  reg [8*WIDTH-1:0] candidate;
  wire [7:0] actual_select, expected_select;
  wire [WIDTH-1:0] actual_value, expected_value;
  wire equivalent;
  integer seed = 32'h812cfd93;
  group_selection_check #(.WIDTH(WIDTH)) dut (
    .state(state), .q_nonzero(controls[0]), .group_shape(controls[1]), .group_three(controls[2]),
    .q_before_limit(controls[3]), .decode_match(controls[4]), .configure(controls[5]),
    .commit(controls[6]), .chunk_end(controls[7]), .candidate(candidate),
    .actual_select(actual_select), .expected_select(expected_select),
    .actual_value(actual_value), .expected_value(expected_value), .equivalent(equivalent)
  );
  initial begin
    for (integer sample = 0; sample < 20000; sample++) begin
      for (integer bit_index = 0; bit_index < STATE_WIDTH; bit_index++)
        state[bit_index] = $random(seed);
      for (integer bit_index = 0; bit_index < 8; bit_index++)
        controls[bit_index] = $random(seed);
      for (integer bit_index = 0; bit_index < 8*WIDTH; bit_index++)
        candidate[bit_index] = $random(seed);
      if (sample % 3 == 0) state[sample % STATE_WIDTH] = 1'bx;
      if (sample % 5 == 0) controls[sample % 8] = 1'bz;
      if (sample % 7 == 0) candidate[sample % (8*WIDTH)] = 1'bx;
      #1;
      if ({actual_select, actual_value} !== {expected_select, expected_value})
        $fatal(1, "group selection mismatch at sample %0d", sample);
    end
    $display("GROUP_SELECTION_PASS width=%0d checks=20000", WIDTH);
    $finish;
  end
endmodule
