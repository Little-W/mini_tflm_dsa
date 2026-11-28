// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 利用起始通道已经保存的高段关系检查列范围，低段进位仅参与末级选择。
module conv_descriptor_group_fits #(
  parameter int unsigned p_low_width = 5,
  parameter bit p_saved_high = 1'b1,
  localparam int unsigned p_high_width = 16 - p_low_width
) (
  input  wire logic [15:0] i_channel,              // 当前分块的组内起始通道
  input  wire logic [15:0] i_group,                // 当前配置的组内通道数
  input  wire logic [p_low_width-1:0] i_columns,   // 当前分块实际保存的列数
  input  wire logic [2:0] i_high_relation,         // 已保存的高段加一相等、相等、小于标志
  output logic o_fits                        // 当前列范围满足完整模减法的余量条件
);

  //! 0. 高段关系
  //! -------------

  logic [2:0] reference_relation;
  logic [2:0] selected_relation;
  assign reference_relation[0] = i_channel[15:p_low_width] < i_group[15:p_low_width];
  assign reference_relation[1] = i_channel[15:p_low_width] == i_group[15:p_low_width];
  add_equal #(.p_width(p_high_width)) u_high_next (
    .i_a(i_channel[15:p_low_width]), .i_b({p_high_width{1'b0}}),
    .i_carry_in(1'b1), .i_target(i_group[15:p_low_width]), .o_equal(reference_relation[2])
  );
  // 通道和组宽已知时读取同边沿保存的关系，未知位沿原比较表达式传播。
  always_comb begin
    selected_relation = reference_relation;
    if (p_saved_high) begin
      case (^{i_channel, i_group})
        1'b0, 1'b1: selected_relation = i_high_relation;
        default: begin end
      endcase
    end
  end

  //! 1. 低段范围
  //! -------------

  logic [p_low_width:0] column_end;
  logic low_within, remaining_wrap, reference_fits;
  logic [p_low_width:0] remaining;
  logic low_borrow, complete_columns_fit, parallel_fits;
  // 各低位组提前准备两种借位结果，列数只比较已经完成的低段余量。
  borrow_select_subtract #(.p_width(p_low_width)) u_remaining (
    .i_a(i_group[p_low_width-1:0]), .i_b(i_channel[p_low_width-1:0]), .o_difference(remaining)
  );
  assign low_borrow = remaining[p_low_width];
  assign complete_columns_fit = (!selected_relation[0] && !selected_relation[1]) ||
      (selected_relation[1] && low_borrow) ||
      (selected_relation[0] && (!low_borrow || !selected_relation[2]));
  assign parallel_fits = complete_columns_fit || i_columns <= remaining[p_low_width-1:0];
  assign column_end = {1'b0, i_channel[p_low_width-1:0]} + {1'b0, i_columns};
  assign low_within = column_end[p_low_width-1:0] <= i_group[p_low_width-1:0];
  assign remaining_wrap = (!selected_relation[0] && !selected_relation[1]) ||
      (selected_relation[1] && i_channel[p_low_width-1:0] > i_group[p_low_width-1:0]);
  assign reference_fits = remaining_wrap ||
      (selected_relation[0] && (!column_end[p_low_width] || !selected_relation[2] || low_within)) ||
      (selected_relation[1] && !column_end[p_low_width] && low_within);
  always_comb begin
    o_fits = reference_fits;
    case (^{i_channel, i_group, i_columns, selected_relation})
      1'b0, 1'b1: o_fits = parallel_fits;
      default: begin end
    endcase
  end

endmodule

`default_nettype wire
