`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/shared/conv_channel_increment_match.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 并行比较通道高位加一后的目标值，每两位的进位关系先独立形成匹配结果。
module conv_channel_increment_match #(
    parameter int unsigned p_width = 16
) (
    input wire [p_width-1:0] i_a, // 第一个定宽操作数
    input wire [p_width-1:0] i_target, // 需要比较的目标值
    output wire o_equal // 定宽运算结果与目标值相等
);
    localparam int unsigned p_pairs = (p_width+1)/2;
    logic [p_pairs-1:0] pair_equal;
    for (genvar pair = 0; pair < p_pairs; pair++) begin : g_pair
        localparam int unsigned p_count = p_width-2*pair < 2 ? 1 : 2;
        logic [2:0] a_pair, target_pair;
        for (genvar item = 0; item < 3; item++) begin : g_item
            localparam int p_bit = 2*pair+item-1;
            if (p_bit >= 0 && p_bit < p_width) begin : g_present
                assign a_pair[item] = i_a[p_bit];
                assign target_pair[item] = i_target[p_bit];
            end else begin : g_unused
                assign a_pair[item] = 1'b0;
                assign target_pair[item] = 1'b0;
            end
        end
        increment_equal_pair #(.p_first(pair == 0), .p_count(p_count)) u_pair (
            .i_a(a_pair), .i_target(target_pair), .o_equal(pair_equal[pair])
        );
    end
    assign o_equal = &pair_equal;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/shared/conv_coordinate_limit.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 检查坐标高位为零且低十六位小于上界。
module conv_coordinate_limit #(
  parameter int unsigned p_width = 35
) (
  input wire [p_width-1:0] i_coordinate,
  input wire [15:0] i_limit,
  output wire o_valid
);
  assign o_valid = !(|i_coordinate[p_width-1:16]) && (i_coordinate[15:0] < i_limit);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/shared/conv_coordinate_step.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 并行计算坐标步进量和低位范围关系，直接映射到原生进位链。
module conv_coordinate_step #(
  parameter int p_width = 35,
  parameter bit p_preserve_range = 1'b1
) (
  input wire [p_width-1:0] i_base,
  input wire [p_width-1:0] i_delta,
  input wire [15:0] i_limit,
  output wire [p_width-1:0] o_sum,
  output wire o_valid
);
  logic unused_preserve_range;
  assign unused_preserve_range = p_preserve_range;
  assign o_sum = i_base + i_delta;
  assign o_valid = !(|o_sum[p_width-1:16]) && (o_sum[15:0] < i_limit);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/shared/conv_descriptor_match.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
module conv_descriptor_match #(
  parameter int unsigned p_width = 32,
  parameter bit p_preserve_groups = 1'b0,
  parameter int unsigned p_reduce_group_width = 0,
  parameter bit p_preserve_result = 1'b1
) (
  input wire [p_width-1:0] i_a,
  input wire [p_width-1:0] i_b,
  output wire o_equal
);
  assign o_equal = (i_a == i_b);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/shared/conv_full_address_add.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// =============================================================================
// 模块名：conv_full_address_add
// 功能描述：
//   计算 32 位完整地址或索引的模加法结果，采用纯行为级 SystemVerilog 加法表达，
//   在保持二态综合与四态仿真一致性的同时最小化 LUT 开销。
// =============================================================================
module conv_full_address_add (
  input wire [31:0] i_a,   // 起始地址或完整索引
  input wire [31:0] i_b,   // 本次增加的定宽偏移
  output wire [31:0] o_sum  // 三十二位模加法结果
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_a} + {1'b0, i_b};

endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/shared/conv_geometry_movement_add.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// =============================================================================
// 模块名：conv_geometry_movement_add
// 功能描述：
//   计算卷积几何坐标/地址推进时的完整 32 位模加法结果，采用纯行为级加法表达式
//   以直接利用目标器件的快速进位链并减少 LUT 占用。
// =============================================================================
module conv_geometry_movement_add (
  input wire [31:0] i_base,  // 计算起始位置
  input wire [31:0] i_delta, // 本次有符号编码位移
  output wire [31:0] o_sum    // 本级 32 位模加法结果
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_base} + {1'b0, i_delta};

endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/shared/conv_group_range_select.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 按每组三路形成通道范围候选，再并行归并完整通道范围。
module conv_group_range_select #(
  parameter int unsigned p_choices = 8,
  parameter int unsigned p_width = 9,
  parameter logic [p_width-1:0] p_preserve_outputs = '1 // 各输出位对应的分组结果保留使能
) (
  input wire [p_choices-1:0] i_select, // 各通道范围候选的选择条件
  input wire [p_choices-1:0][p_width-1:0] i_data, // 各候选的完整通道范围
  output wire [p_width-1:0] o_data // 已选择的通道范围
);
  localparam int p_groups = (p_choices + 2) / 3;
  logic [p_width-1:0][p_groups-1:0] group_data;
  for (genvar bit_index = 0; bit_index < p_width; bit_index++) begin : g_bit
    for (genvar group_index = 0; group_index < p_groups; group_index++) begin : g_group
      localparam int p_first = group_index * 3;
      localparam int p_count = p_choices - p_first < 3 ? p_choices - p_first : 3;
      logic [p_count-1:0] selected_data;
      logic group_result;
      for (genvar item = 0; item < p_count; item++) begin : g_item
        assign selected_data[item] = i_select[p_first+item] && i_data[p_first+item][bit_index];
      end
      // 按输出位保留三路与或结果，所有输出仍使用完整分组归并。
      assign group_result = |selected_data;
      assign group_data[bit_index][group_index] = group_result;
    end
    assign o_data[bit_index] = |group_data[bit_index];
  end
endmodule

`default_nettype wire
