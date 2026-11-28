`timescale 1ns/1ps
module tb;
  parameter integer LANES = 4;
  parameter bit CONTIGUOUS = 1'b1;
  reg [LANES:0] group_range;
  reg [LANES-1:0] active_lane, column_lane, static_lane, word_s8, word_s16;
  reg narrow_output, past_active, word_output, input_s16;
  wire equivalent;
  integer seed = 32'h321af874;
  group_progress_formal #(.LANES(LANES), .NARROW(2), .CONTIGUOUS(CONTIGUOUS)) dut (
    .group_range(group_range), .active_lane(active_lane), .column_lane(column_lane),
    .static_lane(static_lane), .word_s8(word_s8), .word_s16(word_s16),
    .narrow_output(narrow_output), .past_active(past_active), .word_output(word_output),
    .input_s16(input_s16), .equivalent(equivalent)
  );
  initial begin
    for (integer sample = 0; sample < 20000; sample++) begin
      group_range = $random(seed);
      active_lane = $random(seed);
      column_lane = $random(seed);
      static_lane = $random(seed);
      word_s8 = $random(seed);
      word_s16 = $random(seed);
      narrow_output = $random(seed);
      past_active = $random(seed);
      word_output = $random(seed);
      input_s16 = $random(seed);
      if (sample % 3 == 0) group_range[sample % (LANES+1)] = 1'bx;
      if (sample % 5 == 0) active_lane[sample % LANES] = 1'bz;
      if (sample % 7 == 0) static_lane[sample % LANES] = 1'bx;
      if (sample % 11 == 0) word_output = 1'bz;
      if (sample % 13 == 0) input_s16 = 1'bx;
      #1;
      if ({dut.actual_end, dut.actual_after} !== {dut.expected_end, dut.expected_after})
        $fatal(1, "group progress mismatch at sample %0d", sample);
    end
    $display("GROUP_PROGRESS_PASS lanes=%0d contiguous=%0d checks=20000", LANES, CONTIGUOUS);
    $finish;
  end
endmodule
