module word_range_formal #(
  parameter int SHIFT = 3,
  parameter int BYTES = 1 << SHIFT
) (
  input logic [4:0][SHIFT-1:0] source_low,
  input logic chunk_end, group_end, coordinate_valid,
  output logic equivalent
);
  logic [BYTES-1:0][4:0] actual, expected;
  logic [BYTES-1:0] running, row_value, tap_value, step_value, expected_running;
  conv_stream_word_range #(.p_word_shift(SHIFT), .p_bytes(BYTES)) dut (
    .i_source_low(source_low), .i_chunk_end(chunk_end), .i_group_end(group_end),
    .i_coordinate_valid(coordinate_valid), .o_source_available(actual), .o_running_available(running)
  );
  for (genvar byte_index = 0; byte_index < BYTES; byte_index++) begin : g_byte
    for (genvar source = 0; source < 5; source++) begin : g_source
      assign expected[byte_index][source] = {1'b0, source_low[source]} < (SHIFT+1)'(BYTES-byte_index);
    end
    assign row_value[byte_index] = expected[byte_index][1];
    assign tap_value[byte_index] = expected[byte_index][2];
    assign step_value[byte_index] = expected[byte_index][3];
  end
  assign expected_running = chunk_end ? row_value : (group_end && coordinate_valid) ? tap_value : step_value;
  assign equivalent = (actual == expected) && (running == expected_running);
endmodule
