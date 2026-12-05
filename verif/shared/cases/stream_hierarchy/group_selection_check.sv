module group_selection_check #(
  parameter int WIDTH = 9
) (
  input wire conv_im2col_frontend_pkg::st_t state,
  input logic q_nonzero, group_shape, group_three, q_before_limit, decode_match,
  input logic configure, commit, chunk_end,
  input logic [7:0][WIDTH-1:0] candidate,
  output logic [7:0] actual_select, expected_select,
  output logic [WIDTH-1:0] actual_value, expected_value,
  output logic equivalent
);
  logic [3:0] decoded_source;
  conv_stream_group_selection #(.p_width(WIDTH)) dut (
    .i_state(state), .i_q_nonzero(q_nonzero), .i_group_shape(group_shape), .i_group_three(group_three),
    .i_q_before_limit(q_before_limit), .i_decode_match(decode_match), .i_configure(configure),
    .i_commit(commit), .i_chunk_end(chunk_end), .i_candidate(candidate),
    .o_select(actual_select), .o_value(actual_value)
  );
  conv_group_decode_select reference_decode (
    .i_state(state), .i_q_nonzero(q_nonzero), .i_group_shape(group_shape), .i_group_three(group_three),
    .i_q_before_limit(q_before_limit), .i_decode_match(decode_match), .o_select(decoded_source)
  );
  conv_group_range_choice reference_choice (
    .i_configure(configure), .i_commit(commit), .i_decoded_source(decoded_source),
    .i_chunk_end(chunk_end), .o_select(expected_select)
  );
  conv_stream_group_value #(.p_width(WIDTH)) reference_value (
    .i_configure(configure), .i_commit(commit), .i_decoded_source(decoded_source),
    .i_chunk_end(chunk_end), .i_candidate(candidate), .o_value(expected_value)
  );
  assign equivalent = {actual_select, actual_value} == {expected_select, expected_value};
endmodule
