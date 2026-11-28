module formatter_formal #(
  parameter int LANES = 2,
  parameter int SHIFT = 2,
  parameter int WIDTH = 8 * (1 << SHIFT)
) (
  input logic [WIDTH-1:0] word,
  input logic [SHIFT-1:0] byte_offset,
  input logic stream_context, input_s16,
  input logic [8:0] input_offset,
  input logic [LANES-1:0] mask,
  output logic equivalent
);
  logic signed [15:0] actual [LANES];
  logic [LANES-1:0] lane_equal;
  logic [WIDTH-1:0] selected_word;
  conv_stream_formatter #(.p_lanes(LANES), .p_word_shift(SHIFT), .p_cache_read_width(WIDTH)) dut (
    .i_word(word), .i_byte_offset(byte_offset), .i_stream_context(stream_context),
    .i_input_s16(input_s16), .i_input_offset(input_offset), .i_mask(mask), .o_data(actual)
  );
  assign selected_word = word >> (8*byte_offset);
  for (genvar lane = 0; lane < LANES; lane++) begin : g_lane
    logic [7:0] selected_byte;
    logic [8:0] sum;
    logic signed [15:0] expected;
    assign selected_byte = 8'(selected_word >> (lane*8));
    assign sum = {selected_byte[7], selected_byte} + input_offset;
    assign expected = stream_context && mask[lane] ?
        (input_s16 ? 16'(selected_word >> (lane*16)) : {{7{sum[8]}},sum}) : 16'b0;
    assign lane_equal[lane] = actual[lane] == expected;
  end
  assign equivalent = &lane_equal;
endmodule
