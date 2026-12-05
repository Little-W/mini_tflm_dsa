// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Prepare byte availability for each address source and select the running range.
module conv_stream_word_range #(
  parameter int p_word_shift = 3,
  parameter int p_bytes = 8
) (
  input wire logic [4:0][p_word_shift-1:0] i_source_low,
  input wire logic i_chunk_end, i_group_end, i_coordinate_valid,
  output logic [p_bytes-1:0][4:0] o_source_available,
  output logic [p_bytes-1:0] o_running_available
);
  logic [p_bytes-1:0] row_available, tap_available, step_available;
  for (genvar byte_index = 0; byte_index < p_bytes; byte_index++) begin : g_byte
    for (genvar source = 0; source < 5; source++) begin : g_source
      conv_word_byte_range #(.p_offset_width(p_word_shift), .p_word_bytes(p_bytes),
          .p_byte_index(byte_index)) u_range (
        .i_offset(i_source_low[source]), .o_available(o_source_available[byte_index][source])
      );
    end
    assign row_available[byte_index] = o_source_available[byte_index][1];
    assign tap_available[byte_index] = o_source_available[byte_index][2];
    assign step_available[byte_index] = o_source_available[byte_index][3];
  end
  conv_stream_word_select #(.p_bytes(p_bytes)) u_running_range (
    .i_chunk_end(i_chunk_end), .i_group_end(i_group_end), .i_coordinate_valid(i_coordinate_valid),
    .i_row(row_available), .i_tap(tap_available), .i_step(step_available), .o_available(o_running_available)
  );
endmodule

`default_nettype wire
