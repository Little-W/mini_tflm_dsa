// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查窗口左上角坐标是否落在输入图像范围内（非负且严格小于宽高）。
module vector_window_bounds (
  input wire logic signed [33:0] i_x, // 窗口左上角的有符号列坐标。
  input wire logic signed [33:0] i_y, // 窗口左上角的有符号行坐标。
  input wire logic [15:0] i_width, // 输入图像的列数。
  input wire logic [15:0] i_height, // 输入图像的行数。
  output logic o_in_bounds // 横纵坐标均落在输入图像范围内。
);
  logic binary_in_bounds;

  assign binary_in_bounds = (i_x[33:16] == 18'd0) && (i_y[33:16] == 18'd0) &&
      (i_x[15:0] < i_width) && (i_y[15:0] < i_height);

  always_comb begin
    o_in_bounds = binary_in_bounds;
`ifndef SYNTHESIS
    case (^{i_x, i_y, i_width, i_height})
      1'b0, 1'b1: o_in_bounds = binary_in_bounds;
      default: o_in_bounds = i_x >= 34'sd0 && i_y >= 34'sd0 &&
          i_x < $signed(34'(i_width)) && i_y < $signed(34'(i_height));
    endcase
`endif
  end
endmodule

`default_nettype wire
