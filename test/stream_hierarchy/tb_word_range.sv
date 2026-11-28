`timescale 1ns/1ps
module tb;
  parameter integer SHIFT = 3;
  localparam integer BYTES = 1 << SHIFT;
  reg [5*SHIFT-1:0] source_low;
  reg chunk_end, group_end, coordinate_valid;
  wire [BYTES*5-1:0] actual;
  wire [BYTES-1:0] running;
  reg [BYTES*5-1:0] expected;
  reg [BYTES-1:0] row_value, tap_value, step_value, expected_running;
  integer seed = 32'h6748bc31;

  conv_stream_word_range #(.p_word_shift(SHIFT), .p_bytes(BYTES)) dut (
    .i_source_low(source_low), .i_chunk_end(chunk_end), .i_group_end(group_end),
    .i_coordinate_valid(coordinate_valid), .o_source_available(actual),
    .o_running_available(running)
  );
  initial begin
    for (integer sample = 0; sample < 20000; sample++) begin
      source_low = $random(seed);
      chunk_end = $random(seed);
      group_end = $random(seed);
      coordinate_valid = $random(seed);
      if (sample % 5 == 0) source_low[(sample % 5)*SHIFT] = 1'bx;
      if (sample % 7 == 0) chunk_end = 1'bz;
      if (sample % 11 == 0) group_end = 1'bx;
      if (sample % 13 == 0) coordinate_valid = 1'bz;
      for (integer byte_index = 0; byte_index < BYTES; byte_index++) begin
        for (integer source = 0; source < 5; source++)
          expected[byte_index*5+source] = {1'b0, source_low[source*SHIFT+:SHIFT]} < (SHIFT+1)'(BYTES-byte_index);
        row_value[byte_index] = expected[byte_index*5+1];
        tap_value[byte_index] = expected[byte_index*5+2];
        step_value[byte_index] = expected[byte_index*5+3];
      end
      expected_running = chunk_end ? row_value : (group_end && coordinate_valid) ? tap_value : step_value;
      #1;
      if (actual !== expected || running !== expected_running)
        $fatal(1, "word range mismatch at sample %0d", sample);
    end
    $display("WORD_RANGE_PASS shift=%0d checks=20000", SHIFT);
    $finish;
  end
endmodule
