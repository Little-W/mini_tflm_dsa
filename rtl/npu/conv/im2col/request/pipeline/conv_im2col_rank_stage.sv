// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 保存带完整窗口顺序的请求；停顿期间保持整项数据。
module conv_im2col_rank_stage #(
  parameter int unsigned p_width = 163
) (
  input wire logic i_clk,
  input wire logic i_rst_n,
  input wire logic i_bypass,
  input wire logic i_valid,
  output logic o_ready,
  input wire logic [p_width-1:0] i_data,
  output logic o_valid,
  input wire logic i_ready,
  output logic [p_width-1:0] o_data
);
  logic saved_valid;
  logic [p_width-1:0] saved_data;
  logic save_valid;

  // 空缓冲可直接发送窗口请求；未完成的请求保存在本级。
  assign o_ready = !saved_valid || i_ready;
  assign o_valid = i_rst_n && (saved_valid || (i_bypass && i_valid));
  assign o_data = (i_rst_n && !saved_valid && i_bypass && i_valid) ? i_data : saved_data;
  assign save_valid = o_ready && i_valid && (saved_valid || !i_bypass || !i_ready);
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) saved_valid <= 1'b0;
    else if (o_ready) saved_valid <= save_valid;
  end
  always_ff @(posedge i_clk) begin
    if (o_ready && i_valid) saved_data <= i_data;
  end
endmodule

`default_nettype wire
