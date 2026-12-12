// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Determine the current-word boundary and the selected next-word hit.
module conv_stream_word_progress #(
  parameter int p_lanes = 8,
  parameter int p_tags = 3,
  localparam int p_tag_width = $clog2(p_tags)
) (
  input wire logic [p_lanes-1:0] i_static_lane, i_word_s8, i_word_s16,
  input wire logic [p_lanes-1:0] i_boundary_s8, i_boundary_s16,
  input wire logic i_word_output, i_input_s16,
  input wire logic [p_lanes:0] i_select, i_boundary,
  input wire logic [p_lanes:0][p_tag_width-1:0] i_tag,
  input wire logic [p_tags-1:0] i_equal,
  input wire logic i_wait, i_valid, i_aligned, i_reference,
  output logic o_boundary, o_hit
);
  conv_stream_word_boundary #(.p_lanes(p_lanes)) u_boundary (
    .i_static_lane(i_static_lane), .i_word_s8(i_word_s8), .i_word_s16(i_word_s16),
    .i_boundary_s8(i_boundary_s8), .i_boundary_s16(i_boundary_s16),
    .i_word_output(i_word_output), .i_input_s16(i_input_s16), .o_boundary(o_boundary)
  );
  conv_stream_step_hit #(.p_steps(p_lanes+1), .p_tags(p_tags)) u_hit (
    .i_select(i_select), .i_tag(i_tag), .i_boundary(i_boundary), .i_equal(i_equal),
    .i_wait(i_wait), .i_valid(i_valid), .i_aligned(i_aligned),
    .i_reference(i_reference), .o_hit(o_hit)
  );
endmodule

`default_nettype wire
