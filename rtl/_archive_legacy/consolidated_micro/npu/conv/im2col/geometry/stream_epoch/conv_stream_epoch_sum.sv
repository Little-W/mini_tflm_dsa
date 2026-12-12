// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 按独热步长选择累加当前通道与配置偏移，输出十八位通道索引。
module conv_stream_epoch_sum #(
  parameter int p_lanes = 8,
  parameter bit p_preserve_low_output = 1'b1,
  localparam int p_low_width = p_lanes > 1 ? $clog2(p_lanes+1) : 1
) (
  input wire logic [15:0] i_offset,
  input wire logic [17:0] i_channel,
  input wire logic [p_lanes:0] i_selected,
  output logic [17:0] o_sum
);
  logic unused_preserve_low;
  assign unused_preserve_low = p_preserve_low_output;
  logic [p_low_width-1:0] step_val;
  logic any_selected;
  always_comb begin
    step_val = '0;
    any_selected = 1'b0;
    for (int step = 0; step <= p_lanes; step++) begin
      if (i_selected[step]) begin
        step_val = p_low_width'(step);
        any_selected = 1'b1;
      end
    end
    o_sum = any_selected ? ({2'b0, i_offset} + i_channel + 18'(step_val)) : 18'd0;
  end
endmodule

`default_nettype wire
