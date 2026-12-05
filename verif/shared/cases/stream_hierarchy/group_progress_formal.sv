module group_progress_formal #(
  parameter int LANES = 4,
  parameter int NARROW = 2,
  parameter bit CONTIGUOUS = 1'b1
) (
  input logic [LANES:0] group_range,
  input logic [LANES-1:0] active_lane, column_lane, static_lane, word_s8, word_s16,
  input logic narrow_output, past_active, word_output, input_s16,
  output logic equivalent
);
  logic actual_end, actual_after, expected_end, expected_after;
  conv_stream_group_progress #(.p_lanes(LANES), .p_narrow_lanes(NARROW), .p_contiguous(CONTIGUOUS)) dut (
    .i_group_range(group_range), .i_active_lane(active_lane), .i_column_lane(column_lane),
    .i_static_lane(static_lane), .i_word_s8(word_s8), .i_word_s16(word_s16),
    .i_narrow_output(narrow_output), .i_past_active(past_active), .i_word_output(word_output),
    .i_input_s16(input_s16), .o_end(actual_end), .o_after(actual_after)
  );
  conv_stream_group_end #(.p_lanes(LANES), .p_narrow_lanes(NARROW), .p_contiguous(CONTIGUOUS)) reference_end (
    .i_group_range(group_range), .i_active_lane(active_lane), .i_column_lane(column_lane),
    .i_word_s8(word_s8), .i_word_s16(word_s16), .i_narrow_output(narrow_output),
    .i_past_active(past_active), .i_word_output(word_output), .i_input_s16(input_s16), .o_end(expected_end)
  );
  conv_stream_format_range #(.p_lanes(LANES)) reference_after (
    .i_first_allowed(group_range[0]), .i_static_lane(static_lane), .i_word_s8(word_s8),
    .i_word_s16(word_s16), .i_after_lane(group_range[LANES:1]), .i_word_output(word_output),
    .i_input_s16(input_s16), .o_after(expected_after)
  );
  assign equivalent = {actual_end, actual_after} == {expected_end, expected_after};
endmodule
