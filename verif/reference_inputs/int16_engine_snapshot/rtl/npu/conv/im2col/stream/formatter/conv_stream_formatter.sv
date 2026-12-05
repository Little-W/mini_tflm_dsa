// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Select and format the samples covered by the current stream mask.
module conv_stream_formatter #(
  parameter int p_lanes = 2,
  parameter int p_word_shift = 2,
  parameter int p_cache_read_width = 32
) (
  input wire logic [p_cache_read_width-1:0] i_word,
  input wire logic [p_word_shift-1:0] i_byte_offset,
  input wire logic i_stream_context,
  input wire logic i_input_s16,
  input wire logic [8:0] i_input_offset,
  input wire logic [p_lanes-1:0] i_mask,
  output logic signed [15:0] o_data [p_lanes]
);
  logic [p_cache_read_width-1:0] selected_word;
  logic [p_lanes-1:0][7:0] selected_s8_byte;
  logic [p_lanes-1:0][8:0] corrected_s8_sum;
  logic [p_lanes-1:0][15:0] corrected_s8_value;

  assign selected_word = i_word >> (8*i_byte_offset);
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_signed_byte_offset
    assign selected_s8_byte[lane] = 8'(selected_word >> (lane * 8));
    assign corrected_s8_value[lane] = {{7{corrected_s8_sum[lane][8]}}, corrected_s8_sum[lane]};
  end
  conv_im2col_sample_offsets #(.p_lanes(p_lanes)) u_sample_offsets (
    .i_data(selected_s8_byte), .i_offset(i_input_offset), .o_sum(corrected_s8_sum)
  );
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_formatter
    always_comb begin
      o_data[lane] = '0;
      if (i_stream_context && i_mask[lane]) begin
        if (i_input_s16)
          o_data[lane] = $signed(16'(selected_word >> (lane*16)));
        else
          o_data[lane] = $signed(corrected_s8_value[lane]);
      end
    end
  end
endmodule

`default_nettype wire
