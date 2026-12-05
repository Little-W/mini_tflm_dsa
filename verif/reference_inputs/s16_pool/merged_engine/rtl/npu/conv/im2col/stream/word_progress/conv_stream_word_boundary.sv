// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 数据格式先确定各通道的跨字资格，再与独立的通道范围按三路分组归并。
(* keep_hierarchy = "yes" *)
module conv_stream_word_boundary #(
  parameter int unsigned p_lanes = 8
) (
  input wire logic [p_lanes-1:0] i_static_lane, // 已满足列数、分组和有效归约范围的通道
  input wire logic [p_lanes-1:0] i_word_s8, // 八位样本格式下当前数据字覆盖的通道
  input wire logic [p_lanes-1:0] i_word_s16, // 十六位样本格式下当前数据字覆盖的通道
  input wire logic [p_lanes-1:0] i_boundary_s8, // 八位格式下各固定步长到达字末
  input wire logic [p_lanes-1:0] i_boundary_s16, // 十六位格式下各固定步长到达字末
  input wire logic i_word_output, // 当前输出使用缓存数据字
  input wire logic i_input_s16, // 当前输入样本采用十六位格式
  output logic o_boundary // 本次传输完成后到达或越过数据字边界
);
  logic [p_lanes-1:0] format_boundary;
  logic [1:0] reference_format;
  logic grouped_boundary;
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_format
    assign format_boundary[lane] = i_input_s16 ?
        (i_boundary_s16[lane] && (!i_word_output || i_word_s16[lane])) :
        (i_boundary_s8[lane] && (!i_word_output || i_word_s8[lane]));
  end
  (* keep_hierarchy = "yes" *) onehot_mux #(
    .p_choices(p_lanes), .p_width(1), .p_preserve_groups(1'b1)
  ) u_group (
    .i_select(i_static_lane), .i_data(format_boundary), .o_data(grouped_boundary)
  );
  assign reference_format[0] = |(i_static_lane & i_boundary_s8 &
      ({p_lanes{!i_word_output}} | i_word_s8));
  assign reference_format[1] = |(i_static_lane & i_boundary_s16 &
      ({p_lanes{!i_word_output}} | i_word_s16));
  always_comb begin
    o_boundary = i_input_s16 ? reference_format[1] : reference_format[0];
    case (^{i_static_lane, i_word_s8, i_word_s16, i_boundary_s8, i_boundary_s16,
             i_word_output, i_input_s16})
      1'b0, 1'b1: o_boundary = grouped_boundary;
      default: ;
    endcase
  end
endmodule

`default_nettype wire
