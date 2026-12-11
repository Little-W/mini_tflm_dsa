// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 准备普通请求、连续像素首项和后续项的地址与像素位置并选择输出。
module conv_im2col_request_payload #(
  parameter int unsigned p_word_shift = 4,
  parameter bit p_control_select = 1'b0
) (
  input wire logic [2:0] i_select,
  input wire logic i_issue,
  input wire logic i_continuing,
  input wire logic [31:0] i_address,
  input wire logic [31:0] i_pixel,
  input wire logic [31:0] i_seed_address,
  input wire logic [31:0] i_seed_pixel,
  input wire logic [31:0] i_saved_address,
  input wire logic [31:0] i_saved_pixel,
  output logic [31:0] o_address,
  output logic [31:0] o_pixel
);
  logic [31:p_word_shift] next_word;
  logic [31:0] next_pixel;
  assign next_word = i_saved_address[31:p_word_shift] + (32-p_word_shift)'(1);
  assign next_pixel = i_saved_pixel + 32'd1;
  always_comb begin
    if (p_control_select) begin
      if (!i_issue) begin
        o_address = i_address;
        o_pixel   = i_pixel;
      end else if (i_continuing) begin
        o_address = {next_word, {p_word_shift{1'b0}}};
        o_pixel   = next_pixel;
      end else begin
        o_address = i_seed_address;
        o_pixel   = i_seed_pixel;
      end
    end else begin
      o_address = ({32{i_select[0]}} & i_address) |
                  ({32{i_select[1]}} & i_seed_address) |
                  ({32{i_select[2]}} & {next_word, {p_word_shift{1'b0}}});
      o_pixel   = ({32{i_select[0]}} & i_pixel) |
                  ({32{i_select[1]}} & i_seed_pixel) |
                  ({32{i_select[2]}} & next_pixel);
    end
  end
  logic unused_low_saved;
  assign unused_low_saved = ^{i_saved_address[p_word_shift-1:0], i_select, i_issue, i_continuing};
endmodule

`default_nettype wire
