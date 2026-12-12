// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Determine whether a transfer reaches or remains within its channel group.
module conv_stream_group_progress #(
  parameter int p_lanes = 8,
  parameter int p_narrow_lanes = 8,
  parameter bit p_contiguous = 1'b1
) (
  input wire logic [p_lanes:0] i_group_range,
  input wire logic [p_lanes-1:0] i_active_lane, i_column_lane, i_static_lane,
  input wire logic [p_lanes-1:0] i_word_s8, i_word_s16,
  input wire logic i_narrow_output, i_past_active, i_word_output, i_input_s16,
  output logic o_end, o_after
);
  conv_stream_group_end #(.p_lanes(p_lanes), .p_narrow_lanes(p_narrow_lanes),
      .p_contiguous(p_contiguous)) u_end (
    .i_group_range(i_group_range), .i_active_lane(i_active_lane), .i_column_lane(i_column_lane),
    .i_word_s8(i_word_s8), .i_word_s16(i_word_s16), .i_narrow_output(i_narrow_output),
    .i_past_active(i_past_active), .i_word_output(i_word_output), .i_input_s16(i_input_s16),
    .o_end(o_end)
  );
  conv_stream_format_range #(.p_lanes(p_lanes)) u_after (
    .i_first_allowed(i_group_range[0]), .i_static_lane(i_static_lane),
    .i_word_s8(i_word_s8), .i_word_s16(i_word_s16), .i_after_lane(i_group_range[p_lanes:1]),
    .i_word_output(i_word_output), .i_input_s16(i_input_s16), .o_after(o_after)
  );
endmodule

`default_nettype wire
