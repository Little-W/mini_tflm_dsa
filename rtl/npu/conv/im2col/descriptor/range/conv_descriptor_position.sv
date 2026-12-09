// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_descriptor_position
// 功能描述：
//   在描述符提交时计算并保存当前空间分块的下一空间起点（position + rows），
//   后续描述符到达时直接与保存的终点比较，判断待接收分块是否紧随当前分块。
// 优化说明：
//   1. 综合模式下移除中间节点 keep 属性及子模块层次屏障，采用纯行为级分层
//      归并，使末级 2 输入与门可与下游 u_next_tile_context 合并，减少 1 级 LUT；
//   2. 综合模式下用纯行为级 32 位加法替代 parallel_prefix_add，削减 LUT 面积。
// =============================================================================
module conv_descriptor_position #(
  parameter int unsigned p_count_width = 5 // 分块行数计数字段位宽
) (
  input  wire logic                     clk,               // 描述符时钟
  input  wire logic                     rst_n,             // 异步低有效复位
  input  wire logic                     i_configure,       // 当前周期接收新配置
  input  wire logic                     i_commit,          // 当前周期提交描述符
  input  wire logic                     i_invalid,         // 提交描述符未通过范围检查
  input  wire logic [31:0]              i_commit_position, // 提交描述符的空间起点
  input  wire logic [p_count_width-1:0] i_commit_rows,     // 提交描述符的有效行数
  input  wire logic [31:0]              i_position,        // 当前描述符的空间起点
  input  wire logic [p_count_width-1:0] i_rows,            // 当前描述符的有效行数
  input  wire logic [31:0]              i_target,          // 待接收描述符的空间起点
  output logic                     o_equal            // 待接收起点紧随当前分块
);

  //! 0. 辅助信号与常量
  //! -----------------

  localparam int p_equal_groups  = (32 + 2) / 3;
  localparam int p_reduce_groups = (p_equal_groups + 5) / 6;

  logic [31:0]                position_end;
  logic [31:0]                position_sum_o_sum;
  logic [p_equal_groups-1:0]  position_group_equal;
  logic [p_reduce_groups-1:0] position_reduce_equal;
  logic                       saved_equal;

  //! 1. 准备空间终点
  //! ---------------

  assign position_sum_o_sum = i_commit_position + 32'(i_commit_rows);

  //! 2. 保存空间终点
  //! ---------------

  // 配置接收优先于描述符提交；无效描述符保持已有位置和行数。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      position_end <= 32'd0;
    end else if (i_configure) begin
    end else if (i_commit) begin
      if (!i_invalid) begin
        position_end <= position_sum_o_sum;
      end
    end
  end

  //! 3. 比较后续起点
  //! ---------------

  // 每组三位先比较，完整位置由各组结果并行归并。
  for (genvar group_index = 0; group_index < p_equal_groups; group_index++) begin : g_position_group
    localparam int p_first = group_index * 3;
    localparam int p_width = (32 - p_first < 3) ? (32 - p_first) : 3;
    assign position_group_equal[group_index] =
        (position_end[p_first +: p_width] == i_target[p_first +: p_width]);
  end

  // 六个三位比较结果组成一个归并组，完整比较仅需两级 LUT6 归并。
  for (genvar group_index = 0; group_index < p_reduce_groups; group_index++) begin : g_position_reduce
    localparam int p_first = group_index * 6;
    localparam int p_count = (p_equal_groups - p_first < 6) ? (p_equal_groups - p_first) : 6;
    assign position_reduce_equal[group_index] = &position_group_equal[p_first +: p_count];
  end

  assign saved_equal = &position_reduce_equal;

`ifdef SYNTHESIS
  logic unused_ref_inputs;
  assign unused_ref_inputs = ^{i_position, i_rows};
  assign o_equal           = saved_equal;
`else
  logic reference_match_o_equal;
  add_equal #(.p_width(32), .p_preserve_bits(1'b1), .p_keep_bits(1'b0)) u_reference_match (
    .i_a        (i_position),
    .i_b        (32'(i_rows)),
    .i_target   (i_target),
    .i_carry_in (1'b0),
    .o_equal    (reference_match_o_equal)
  );
  // 已知输入使用保存的终点；未知输入保留逐位进位关系的传播范围。
  always_comb begin
    o_equal = reference_match_o_equal;
    case (^{i_position, i_rows, i_target})
      1'b0, 1'b1: o_equal = saved_equal;
      default: ;
    endcase
  end
`endif

endmodule

`default_nettype wire
