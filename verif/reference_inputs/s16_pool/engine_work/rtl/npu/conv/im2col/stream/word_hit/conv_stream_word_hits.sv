// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Select reusable words for the next tap, row, and incoming descriptor.
module conv_stream_word_hits #(
  parameter bit p_register_descriptor = 1'b1
) (
  input wire logic i_wait, i_valid, i_forward, i_saved_aligned,
  input wire logic i_tap_live, i_tap_saved, i_tap_reference,
  input wire logic i_row_live, i_row_saved, i_row_reference,
  input wire logic [9:0] i_incoming_select,
  input wire logic [9:0][1:0] i_incoming_candidate,
  input wire logic i_response_forward, i_incoming_saved_valid,
  input wire logic i_incoming_word_forward, i_incoming_reference,
  output logic o_tap_hit, o_row_hit, o_incoming_hit
);
  conv_word_source_hit u_tap (
    .i_live(i_tap_live), .i_saved(i_tap_saved), .i_wait(i_wait), .i_valid(i_valid),
    .i_forward(i_forward), .i_saved_aligned(i_saved_aligned),
    .i_reference(i_tap_reference), .o_hit(o_tap_hit)
  );
  conv_word_source_hit u_row (
    .i_live(i_row_live), .i_saved(i_row_saved), .i_wait(i_wait), .i_valid(i_valid),
    .i_forward(i_forward), .i_saved_aligned(i_saved_aligned),
    .i_reference(i_row_reference), .o_hit(o_row_hit)
  );
  if (p_register_descriptor) begin : g_registered
    conv_incoming_word_hit #(.p_fold_saved_forward(1'b1)) u_incoming (
      .i_select(i_incoming_select), .i_candidate(i_incoming_candidate),
      .i_response_forward(i_response_forward), .i_saved_valid(i_incoming_saved_valid),
      .i_word_forward(i_incoming_word_forward), .i_reference(i_incoming_reference),
      .o_hit(o_incoming_hit)
    );
  end else begin : g_direct
    assign o_incoming_hit = i_incoming_reference;
  end
endmodule

`default_nettype wire
