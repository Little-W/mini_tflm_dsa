module word_progress_formal #(
  parameter int LANES = 4,
  parameter int TAGS = 3,
  parameter int TAG_WIDTH = $clog2(TAGS)
) (
  input logic [LANES-1:0] static_lane, word_s8, word_s16, boundary_s8, boundary_s16,
  input logic word_output, input_s16,
  input logic [LANES:0] select_step, boundary,
  input logic [LANES:0][TAG_WIDTH-1:0] tag,
  input logic [TAGS-1:0] equal,
  input logic waiting, valid, aligned, reference,
  output logic equivalent
);
  logic actual_boundary, actual_hit, expected_boundary, expected_hit;
  conv_stream_word_progress #(.p_lanes(LANES), .p_tags(TAGS)) dut (
    .i_static_lane(static_lane), .i_word_s8(word_s8), .i_word_s16(word_s16),
    .i_boundary_s8(boundary_s8), .i_boundary_s16(boundary_s16),
    .i_word_output(word_output), .i_input_s16(input_s16), .i_select(select_step),
    .i_boundary(boundary), .i_tag(tag), .i_equal(equal), .i_wait(waiting),
    .i_valid(valid), .i_aligned(aligned), .i_reference(reference),
    .o_boundary(actual_boundary), .o_hit(actual_hit)
  );
  conv_stream_word_boundary #(.p_lanes(LANES)) reference_boundary (
    .i_static_lane(static_lane), .i_word_s8(word_s8), .i_word_s16(word_s16),
    .i_boundary_s8(boundary_s8), .i_boundary_s16(boundary_s16),
    .i_word_output(word_output), .i_input_s16(input_s16), .o_boundary(expected_boundary)
  );
  conv_stream_step_hit #(.p_steps(LANES+1), .p_tags(TAGS)) reference_hit (
    .i_select(select_step), .i_tag(tag), .i_boundary(boundary), .i_equal(equal),
    .i_wait(waiting), .i_valid(valid), .i_aligned(aligned), .i_reference(reference), .o_hit(expected_hit)
  );
  assign equivalent = {actual_boundary, actual_hit} == {expected_boundary, expected_hit};
endmodule
