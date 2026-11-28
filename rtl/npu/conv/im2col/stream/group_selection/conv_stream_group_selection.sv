// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Decode and select the registered channel-group range update.
module conv_stream_group_selection #(
  parameter int p_width = 9
) (
  input wire conv_im2col_frontend_pkg::st_t i_state,
  input wire logic i_q_nonzero,
  input wire logic i_group_shape,
  input wire logic i_group_three,
  input wire logic i_q_before_limit,
  input wire logic i_decode_match,
  input wire logic i_configure,
  input wire logic i_commit,
  input wire logic i_chunk_end,
  input wire logic [7:0][p_width-1:0] i_candidate,
  output logic [7:0] o_select,
  output logic [p_width-1:0] o_value
);
  logic [3:0] decoded_source;

  conv_group_decode_select u_decode (
    .i_state(i_state), .i_q_nonzero(i_q_nonzero), .i_group_shape(i_group_shape),
    .i_group_three(i_group_three), .i_q_before_limit(i_q_before_limit),
    .i_decode_match(i_decode_match), .o_select(decoded_source)
  );
  conv_group_range_choice u_choice (
    .i_configure(i_configure), .i_commit(i_commit), .i_decoded_source(decoded_source),
    .i_chunk_end(i_chunk_end), .o_select(o_select)
  );
  conv_stream_group_value #(.p_width(p_width)) u_value (
    .i_configure(i_configure), .i_commit(i_commit), .i_decoded_source(decoded_source),
    .i_chunk_end(i_chunk_end), .i_candidate(i_candidate), .o_value(o_value)
  );
endmodule

`default_nettype wire
