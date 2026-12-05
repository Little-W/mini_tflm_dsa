// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 缓存两个完整响应，接收资格只依赖已保存的占用状态。
module window_response_fifo2 #(
  parameter int unsigned p_width = 175
) (
  input wire logic i_clk,
  input wire logic i_rst_n,
  input wire logic i_clear,
  input wire logic i_valid,
  output logic o_ready,
  input wire logic [p_width-1:0] i_data,
  output logic o_valid,
  input wire logic i_ready,
  output logic [p_width-1:0] o_data,
  output logic o_busy
);
  logic [1:0] count_q;
  logic read_q,write_q;
  logic [p_width-1:0] data_q [2];
  logic push,pop;

  assign o_ready = !i_clear && count_q < 2;
  assign o_valid = !i_clear && count_q != 0;
  assign o_busy = count_q != 0;
  assign o_data = data_q[read_q];
  assign push = i_valid && o_ready;
  assign pop = o_valid && i_ready;
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin count_q<=0;read_q<=0;write_q<=0;end
    else if (i_clear) begin count_q<=0;read_q<=0;write_q<=0;end
    else begin
      case ({push,pop})
        2'b10: count_q<=count_q+1'b1;
        2'b01: count_q<=count_q-1'b1;
        default: ;
      endcase
      if(push) write_q<=~write_q;
      if(pop) read_q<=~read_q;
    end
  end
  always_ff @(posedge i_clk) if (push) data_q[write_q]<=i_data;
endmodule

`default_nettype wire
