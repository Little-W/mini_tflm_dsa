// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 窗口请求在空缓冲时直接发送；其余情况保留完整请求。
module rank_stage_window_bypass #(
  parameter int unsigned p_width=163
) (
  input wire logic i_clk,i_rst_n,i_bypass,i_valid,i_ready,
  input wire logic [p_width-1:0] i_data,
  output logic o_ready,o_valid,
  output logic [p_width-1:0] o_data
);
  logic full_q;
  logic [p_width-1:0] data_q;
  logic capture;
  assign o_ready=!full_q || i_ready;
  assign o_valid=full_q || (i_bypass && i_valid);
  assign o_data=(!full_q && i_bypass && i_valid) ? i_data : data_q;
  assign capture=o_ready && i_valid && (full_q || !i_bypass || !i_ready);
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if(!i_rst_n) full_q<=1'b0;
    else if(o_ready) full_q<=capture;
  end
  always_ff @(posedge i_clk) if(o_ready && i_valid) data_q<=i_data;
endmodule

`default_nettype wire
