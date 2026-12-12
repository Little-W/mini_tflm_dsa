// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (15 modules).

// --- conv_cache_queued_read_select.sv ---
// 为保持队首和消费队首分别准备读写冲突及快照资格，接收事件只选择最终结果。
// 缺失请求优先使用已保存的需求地址；空队列直接使用当前输入地址。
module conv_cache_queued_read_select (
  input wire logic i_miss, // 前台正在处理缺失请求
  input wire logic i_empty, // 请求队列当前为空
  input wire logic i_many, // 请求队列包含多个条目
  input wire logic i_fire, // 当前需求请求被接收
  input wire logic i_input_valid, // 当前输入请求有效
  input wire logic [3:0][1:0] i_result, // 队首、下一项、输入及缺失请求的冲突与快照资格
  output logic [1:0] o_result // 所选地址的冲突与快照资格
);
  //! 0. Helper
  //! ---------

  logic [1:0] held_result, advanced_result;

  //! 1. Candidate Selection
  //! ----------------------

  assign held_result = i_empty ? i_result[2] : i_result[0];
  assign advanced_result = i_empty ? i_result[2] :
      (i_many ? i_result[1] : (i_input_valid ? i_result[2] : i_result[0]));

  //! 2. Output Generation
  //! --------------------

  assign o_result = i_miss ? i_result[3] : (i_fire ? advanced_result : held_result);
endmodule

// --- conv_cache_queued_preview.sv ---
// 比较正式请求与同步读取的预读内容，形成多项队列的地址匹配资格。
// 地址比较和控制条件并行归并，组号匹配只参与末级资格，接收及容量由请求通路处理。
module conv_cache_queued_preview (
  input wire logic i_preview_selected, // 前一拍同步读取了有效预读地址
  input wire logic i_queue_empty, // 正式请求队列当前为空
  input wire logic i_foreground_idle, // 前台读取状态当前空闲
  input wire logic [31:0] i_request_address, // 正式请求的完整字节地址
  input wire logic [31:0] i_saved_address, // 预读保存的完整字节地址
  input wire logic i_set_match, // 正式请求与预读快照的缓存组号相同
  input wire logic i_saved_range, // 预读时保存的范围检查结果
  output logic o_match // 地址和状态允许使用已经同步读取的内容
);
  localparam int unsigned p_address_groups = 11;
  localparam int unsigned p_conditions = p_address_groups+3;
  localparam int unsigned p_partitions = (p_conditions+5)/6;
  logic [p_address_groups-1:0] group_equal;
  logic [p_conditions-1:0] conditions;
  logic [p_partitions-1:0] partition_match;
  logic combined_match;

  for (genvar group_index = 0; group_index < p_address_groups; group_index++) begin : g_address
    localparam int unsigned p_first = group_index == 0 ? 0 : 2+3*(group_index-1);
    localparam int unsigned p_bits = group_index == 0 ? 2 : 3;
    assign group_equal[group_index] =
        i_request_address[p_first+:p_bits] == i_saved_address[p_first+:p_bits];
  end
  assign conditions = {i_preview_selected, i_queue_empty, i_foreground_idle, group_equal};
  for (genvar partition_index = 0; partition_index < p_partitions; partition_index++) begin : g_partition
    localparam int unsigned p_first = 6*partition_index;
    localparam int unsigned p_bits = p_conditions-p_first < 6 ? p_conditions-p_first : 6;
    assign partition_match[partition_index] = &conditions[p_first+:p_bits];
  end
  assign combined_match = (&partition_match) && i_set_match;
  always_comb begin
    o_match = 1'b0;
    case (combined_match)
      1'b1: o_match = 1'b1;
      default: begin end
    endcase
    case (i_saved_range)
      1'b0, 1'b1: begin end
      default: o_match = 1'b0;
    endcase
  end
endmodule

// --- conv_cache_preview_set_match.sv ---
// 并行比较正式请求的哈希组号与窗口索引，末级选择预读快照的组号匹配结果。
// 两位哈希比较直接归并异或关系，窗口模式控制只参与单比特来源选择。
module conv_cache_preview_set_match #(
  parameter int p_set_width = 4,
  parameter int p_line_shift = 7
) (
  input wire logic [31:0] i_request_address, // 正式请求的完整字节地址
  input wire logic [31:0] i_request_index, // 正式请求的窗口索引
  input wire logic i_windowed, // 当前配置启用窗口索引
  input wire logic i_index_valid, // 正式请求提供有效的窗口索引
  input wire logic [p_set_width-1:0] i_saved_set, // 预读快照保存的缓存组号
  output logic o_match // 当前请求的组号与预读快照相同
);
  //! 0. 分组匹配信号
  //! ----------------

  localparam int p_groups = (p_set_width + 1) / 2;
  logic [p_set_width-1:0] address_low;
  logic [p_set_width-1:0] address_high;
  logic [p_groups-1:0] hashed_match;
  logic [p_groups-1:0] indexed_match;

  //! 1. 并行比较两类组号
  //! --------------------

  assign address_low = p_set_width'(i_request_address >> p_line_shift);
  assign address_high = p_set_width'(i_request_address >> (p_line_shift + p_set_width));
  for (genvar group_index = 0; group_index < p_groups; group_index++) begin : g_group
    localparam int p_low = group_index * 2;
    localparam int p_bits = p_set_width-p_low < 2 ? p_set_width-p_low : 2;
    assign hashed_match[group_index] =
        (address_low[p_low+:p_bits] ^ address_high[p_low+:p_bits]) == i_saved_set[p_low+:p_bits];
    assign indexed_match[group_index] =
        i_request_index[p_low+:p_bits] == i_saved_set[p_low+:p_bits];
  end

  //! 2. 末级选择匹配结果
  //! --------------------

  always_comb begin
    if (i_windowed && i_index_valid) o_match = &indexed_match;
    else o_match = &hashed_match;
  end
endmodule

// --- conv_cache_input_set_match.sv ---
// 两位哈希组号在同一比较项中形成，索引模式在完整比较后选择。
module conv_cache_input_set_match #(
  parameter int p_set_width = 4,
  parameter int p_line_shift = 7
) (
  input wire logic [31:0] i_address /* 输入字节地址 */, i_index /* 窗口索引 */ , // 输入字节地址；窗口索引
  input wire logic i_indexed, // 使用窗口索引选择组号
  input wire logic [p_set_width-1:0] i_fill_set, // 填充缓存组号
  output logic o_match // 所选字段匹配结果
);
  localparam int p_groups = (p_set_width + 1) / 2;
  logic [p_set_width-1:0] address_low, address_high;
  logic [p_groups-1:0] hashed_matches, indexed_matches;
  assign address_low = p_set_width'(i_address >> p_line_shift);
  assign address_high = p_set_width'(i_address >> (p_line_shift+p_set_width));
  for (genvar group_index = 0; group_index < p_groups; group_index++) begin : g_group
    localparam int p_low = group_index * 2;
    localparam int p_width = p_set_width-p_low < 2 ? p_set_width-p_low : 2;
    assign hashed_matches[group_index] =
        (address_low[p_low+:p_width] ^ address_high[p_low+:p_width]) == i_fill_set[p_low+:p_width];
    assign indexed_matches[group_index] = i_index[p_low+:p_width] == i_fill_set[p_low+:p_width];
  end
  always_comb begin
    if (i_indexed) o_match = &indexed_matches;
    else o_match = &hashed_matches;
  end
endmodule

// --- conv_cache_lookup_hit.sv ---
// 缺失请求和工作请求分别形成命中结果，工作快照只参与末级归并。
module conv_cache_lookup_hit #(
  parameter int p_ways = 2
) (
  input wire logic i_bypass /* 启用缓存旁路 */, i_miss /* 前台处于缺失处理状态 */, i_filled /* 缺失请求已经填充 */, i_demand_ready /* 缺失请求查询就绪 */, i_work_ready /* 工作请求查询就绪 */ , // 启用缓存旁路；前台处于缺失处理状态；缺失请求已经填充；缺失请求查询就绪；工作请求查询就绪
  input wire logic [p_ways-1:0] i_demand_hits /* 缺失请求各路命中结果 */, i_work_hits /* 工作请求各路命中结果 */ , // 缺失请求各路命中结果；工作请求各路命中结果
  output logic o_hit // 当前缓存路或请求命中
);
  logic demand_eligible, work_eligible, parallel_hit;
  conv_cache_lookup_qualifier #(.p_ways(p_ways)) u_qualifier (
    .i_bypass(i_bypass), .i_miss(i_miss), .i_filled(i_filled),
    .i_demand_hits(i_demand_hits), .i_work_hits(i_work_hits),
    .o_demand_eligible(demand_eligible), .o_work_eligible(work_eligible)
  );
  assign parallel_hit = (i_demand_ready && demand_eligible) ||
      (i_work_ready && work_eligible);
  always_comb begin
    o_hit = parallel_hit;
`ifndef SYNTHESIS
    if ((^i_bypass) === 1'bx)
      o_hit = i_bypass ? i_filled && i_miss && i_demand_ready :
          ((i_miss && i_demand_ready && (|i_demand_hits)) ||
           (!i_miss && i_work_ready && (|i_work_hits)));
`endif
  end
endmodule

// --- conv_cache_demand_lookup.sv ---
// 在组号比较完成后，一次归并缺失请求的快照有效、地址匹配和旁路选择。
module conv_cache_demand_lookup (
  input wire logic i_valid, // 已保存的查询快照有效
  input wire logic i_word_match, // 快照地址与缺失请求地址相同
  input wire logic i_bypass, // 选择旁路填充组号
  input wire logic i_demand_set_match, // 普通缺失请求组号匹配
  input wire logic i_fill_set_match, // 旁路填充组号匹配
  output logic o_ready // 当前缺失请求可使用快照
);
  assign o_ready = i_valid && i_word_match &&
      (i_bypass ? i_fill_set_match : i_demand_set_match);
endmodule

// --- conv_cache_lookup_qualifier.sv ---
// 预先归并缓存模式与各路标签命中，查询快照就绪信号只参与末级选择。
module conv_cache_lookup_qualifier #(
  parameter int p_ways = 2
) (
  input wire logic i_bypass, // 使用旁路填充结果
  input wire logic i_miss, // 前台处于缺失处理状态
  input wire logic i_filled, // 缺失请求已经填充
  input wire logic [p_ways-1:0] i_demand_hits, // 缺失请求各缓存路标签匹配
  input wire logic [p_ways-1:0] i_work_hits, // 工作请求各缓存路标签匹配
  output logic o_demand_eligible, // 缺失请求满足命中资格
  output logic o_work_eligible // 工作请求满足命中资格
);
  assign o_demand_eligible = i_miss && (i_bypass ? i_filled : (|i_demand_hits));
  assign o_work_eligible = !i_bypass && !i_miss && (|i_work_hits);
endmodule

// --- conv_cache_lookup_qualification.sv ---
// 已保存来源与预读来源分别完成计算，较晚的预读比较只进入这一层资格选择。
module conv_cache_lookup_qualification (
  input wire logic i_stored_conflict /* 已保存来源的读写冲突 */, i_stored_valid /* 存储器读出的有效位 */, i_preview_selected /* 选择预读来源 */ , // 已保存来源的读写冲突；存储器读出的有效位；选择预读来源
  input wire logic i_preview_set_match /* 预读组号与填充组号匹配 */, i_preview_word_match /* 预读字位置与填充字位置匹配 */ , // 预读组号与填充组号匹配；预读字位置与填充字位置匹配
  input wire logic i_data_write /* 本周期写入缓存数据 */, i_metadata_write /* 本周期完成元数据写入 */ , // 本周期写入缓存数据；本周期完成元数据写入
  output logic o_conflict /* 当前读取存在写入冲突 */, o_valid /* 读取或传输有效结果 */  // 当前读取存在写入冲突；读取或传输有效结果
);
  assign o_conflict = i_stored_conflict ||
      (i_preview_selected && i_preview_set_match && i_preview_word_match && i_data_write);
  assign o_valid = i_stored_valid ||
      (i_preview_selected && !(i_preview_set_match &&
        (i_metadata_write || (i_data_write && i_preview_word_match))));
endmodule

// --- conv_cache_request_qualification.sv ---
// 容量资格提前形成，字地址匹配只参与最终请求接收条件。
module conv_cache_request_qualification (
  input wire logic i_available /* 当前请求容量可用 */, i_bypass /* 启用缓存旁路 */, i_snapshot_valid /* 查询快照有效 */, i_snapshot_match /* 查询快照与请求匹配 */ , // 当前请求容量可用；启用缓存旁路；查询快照有效；查询快照与请求匹配
  output logic o_fire // 当前请求可消费
);
  assign o_fire = i_available && (i_bypass || (i_snapshot_valid && i_snapshot_match));
endmodule

// --- conv_cache_response_data_select.sv ---
// 每路完整响应已经准备，较高编号的命中路在末级保持选择优先级。
module conv_cache_response_data_select #(
  parameter int p_ways = 2,
  parameter int p_width = 128
) (
  input wire logic [p_ways-1:0] i_hits, // 各缓存路命中结果
  input wire logic [p_ways-1:0][p_width-1:0] i_data, // 各缓存路响应数据
  output logic [p_width-1:0] o_data // 按命中优先级选择的响应数据
);
  always_comb begin
    o_data = i_data[0];
    for (int way = 1; way < p_ways; way++) begin
      if (i_hits[way]) o_data = i_data[way];
    end
  end
endmodule

// --- conv_cache_registered_equal.sv ---
// 在查询采样边沿保存分组相等关系，采样后归并完整比较结果。
// 输入到寄存器只经过组内比较，输出对应前一个采样边沿的两个操作数。
module conv_cache_registered_equal #(
    parameter int unsigned p_width = 30,
    parameter int unsigned p_group_width = 3
) (
    input wire logic clk, // 查询字段的采样时钟
    input wire logic [p_width-1:0] i_a, // 本次查询的第一个比较操作数
    input wire logic [p_width-1:0] i_b, // 本次查询的第二个比较操作数
    output logic o_equal // 已采样两个操作数的完整相等结果
);
    localparam int unsigned p_groups = (p_width + p_group_width - 1) / p_group_width;
    logic [p_groups-1:0] group_equal;

    // 各组在同一边沿采样，未知位按关系运算符和归约运算的四态语义传播。
    for (genvar group = 0; group < p_groups; group++) begin : g_group
        localparam int unsigned p_low = group * p_group_width;
        localparam int unsigned p_bits = p_width - p_low < p_group_width ?
            p_width - p_low : p_group_width;
        always_ff @(posedge clk)
            group_equal[group] <= i_a[p_low+:p_bits] == i_b[p_low+:p_bits];
    end

    assign o_equal = &group_equal;
endmodule

// --- conv_cache_snapshot_response.sv ---
// 响应状态、字地址和范围结果并行归并，保持同步查询后的直接返回。
module conv_cache_snapshot_response #(
  parameter int p_ways = 2
) (
  input wire logic i_saved_valid /* 已完成响应有效 */, i_control_ready /* 当前状态允许返回响应 */, i_snapshot_match /* 查询快照与请求匹配 */, i_range /* 当前请求位于有效范围 */ , // 已完成响应有效；当前状态允许返回响应；查询快照与请求匹配；当前请求位于有效范围
  input wire logic [p_ways-1:0] i_hits, // 各缓存路命中结果
  output logic o_valid // 读取或传输有效结果
);
  assign o_valid = i_saved_valid ||
      (i_control_ready && i_snapshot_match && i_range && (|i_hits));
endmodule

// --- conv_cache_tag_qualification.sv ---
// 标签与有效位独立完成读取，命中资格只合并运行和填充状态。
module conv_cache_tag_qualification (
  input wire logic i_cache_active /* 缓存已配置且有效位清除完成 */, i_valid /* 当前查询有效 */, i_tag_match /* 当前查询标签匹配 */ , // 缓存已配置且有效位清除完成；当前查询有效；当前查询标签匹配
  input wire logic i_fill_active /* 填充传输正在进行 */, i_fill_selected /* 当前缓存路承担填充 */, i_fill_set_match /* 当前查询组号与填充组号匹配 */ , // 填充传输正在进行；当前缓存路承担填充；当前查询组号与填充组号匹配
  output logic o_hit // 当前缓存路或请求命中
);
  assign o_hit = i_cache_active && i_valid && i_tag_match &&
      !(i_fill_active && i_fill_selected && i_fill_set_match);
endmodule

// --- conv_cache_work_lookup.sv ---
// 旁路和普通查询分别提供匹配条件，有效状态只参与最终读取资格。
module conv_cache_work_lookup (
  input wire logic i_valid /* 当前查询有效 */, i_bypass /* 启用缓存旁路 */, i_set_match /* 查询组号匹配 */, i_word_match /* 查询字地址匹配 */, i_snapshot_match /* 查询快照与请求匹配 */ , // 当前查询有效；启用缓存旁路；查询组号匹配；查询字地址匹配；查询快照与请求匹配
  output logic o_ready // 当前查询结果可使用
);
  assign o_ready = i_valid &&
      (i_bypass ? (i_set_match && i_word_match) : i_snapshot_match);
endmodule

// --- conv_cache_snapshot_range.sv ---
module conv_cache_snapshot_range (
  input wire logic [31:0] i_address, i_bound,
  output logic o_below
);
  assign o_below = (i_address < i_bound);
endmodule

`default_nettype wire
