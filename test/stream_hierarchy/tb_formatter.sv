`timescale 1ns/1ps
module tb;
  parameter integer LANES = 8;
  parameter integer SHIFT = 3;
  localparam integer WIDTH = 8 * (1 << SHIFT);
  reg [WIDTH-1:0] word;
  reg [SHIFT-1:0] byte_offset;
  reg stream_context, input_s16;
  reg [8:0] input_offset;
  reg [LANES-1:0] mask;
  wire signed [15:0] actual [LANES];
  reg signed [15:0] expected [LANES];
  reg [WIDTH-1:0] selected_word;
  reg [7:0] selected_byte;
  reg [8:0] sum;
  integer seed = 32'h49af1203;

  conv_stream_formatter #(.p_lanes(LANES), .p_word_shift(SHIFT),
      .p_cache_read_width(WIDTH)) dut (
    .i_word(word), .i_byte_offset(byte_offset), .i_stream_context(stream_context),
    .i_input_s16(input_s16), .i_input_offset(input_offset), .i_mask(mask), .o_data(actual)
  );
  initial begin
    for (integer sample = 0; sample < 20000; sample++) begin
      for (integer bit_index = 0; bit_index < WIDTH; bit_index++) begin
        case ($unsigned($random(seed)) % 16)
          0: word[bit_index] = 1'bx;
          1: word[bit_index] = 1'bz;
          default: word[bit_index] = $random(seed);
        endcase
      end
      byte_offset = $random(seed);
      input_offset = $random(seed);
      mask = $random(seed);
      stream_context = $random(seed);
      input_s16 = $random(seed);
      if (sample % 7 == 0) input_s16 = 1'bx;
      if (sample % 11 == 0) stream_context = 1'bz;
      if (sample % 13 == 0) mask[sample % LANES] = 1'bx;
      if (sample % 17 == 0) byte_offset[0] = 1'bz;
      if (sample % 19 == 0) input_offset[0] = 1'bx;
      selected_word = word >> (8*byte_offset);
      for (integer lane = 0; lane < LANES; lane++) begin
        selected_byte = 8'(selected_word >> (lane*8));
        sum = {selected_byte[7], selected_byte} + input_offset;
        expected[lane] = '0;
        if (stream_context && mask[lane]) begin
          if (input_s16) expected[lane] = $signed(16'(selected_word >> (lane*16)));
          else expected[lane] = $signed({{7{sum[8]}}, sum});
        end
      end
      #1;
      for (integer lane = 0; lane < LANES; lane++)
        if (actual[lane] !== expected[lane]) $fatal(1, "sample=%0d lane=%0d", sample, lane);
    end
    $display("FORMATTER_PASS lanes=%0d shift=%0d checks=20000", LANES, SHIFT);
    $finish;
  end
endmodule
