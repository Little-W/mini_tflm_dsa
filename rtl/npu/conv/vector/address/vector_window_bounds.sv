// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 通过并行字节比较检查窗口坐标，并拒绝负数和超出十六位范围的坐标。
module vector_window_bounds (
  input wire logic signed [33:0] i_x, // 窗口左上角的有符号列坐标。
  input wire logic signed [33:0] i_y, // 窗口左上角的有符号行坐标。
  input wire logic [15:0] i_width, // 输入图像的列数。
  input wire logic [15:0] i_height, // 输入图像的行数。
  output logic o_in_bounds // 横纵坐标均落在输入图像范围内。
);
  //! 0. Helper
  //! ---------

  logic x_high_less, x_high_equal, x_low_less, x_less;
  logic y_high_less, y_high_equal, y_low_less, y_less;
  logic binary_in_bounds;

  //! 1. Input Decode
  //! ---------------

  // 高字节先比较，只有相等时才由低字节决定严格小于关系。
  assign x_high_less = i_x[15:8] < i_width[15:8];
  assign x_high_equal = i_x[15:8] == i_width[15:8];
  assign x_low_less = i_x[7:0] < i_width[7:0];
  assign x_less = x_high_less || (x_high_equal && x_low_less);

  assign y_high_less = i_y[15:8] < i_height[15:8];
  assign y_high_equal = i_y[15:8] == i_height[15:8];
  assign y_low_less = i_y[7:0] < i_height[7:0];
  assign y_less = y_high_less || (y_high_equal && y_low_less);

  assign binary_in_bounds = !(|i_x[33:16]) && !(|i_y[33:16]) &&
      x_less && y_less;

  //! 2. Output Generation
  //! --------------------

  always_comb begin
    case (^{i_x, i_y, i_width, i_height})
      1'b0, 1'b1: o_in_bounds = binary_in_bounds;
      default: o_in_bounds = i_x >= 34'sd0 && i_y >= 34'sd0 &&
          i_x < $signed(34'(i_width)) && i_y < $signed(34'(i_height));
    endcase
  end
endmodule

`default_nettype wire
