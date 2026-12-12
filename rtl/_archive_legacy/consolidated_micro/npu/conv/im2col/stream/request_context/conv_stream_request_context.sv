// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Prepare the stream and next-row cache request qualifications.
module conv_stream_request_context (
  input wire logic i_zero_stream,
  input wire logic i_column_after,
  input wire logic i_active_after,
  input wire logic i_group_after,
  input wire logic i_word_boundary,
  input wire logic [5:0] i_row_condition,
  input wire logic [2:0] i_row_phase,
  input wire logic i_row_word_hit,
  output logic o_stream_eligible,
  output logic o_row_eligible,
  output logic o_row_context
);
  conv_stream_request_eligible u_stream (
    .i_zero_stream(i_zero_stream), .i_column_after(i_column_after),
    .i_active_after(i_active_after), .i_group_after(i_group_after),
    .i_word_boundary(i_word_boundary), .o_eligible(o_stream_eligible)
  );
  conv_stream_row_request_context u_row (
    .i_condition(i_row_condition), .i_phase(i_row_phase), .i_word_hit(i_row_word_hit),
    .o_eligible(o_row_eligible), .o_context(o_row_context)
  );
endmodule

`default_nettype wire
