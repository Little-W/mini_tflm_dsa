`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/dma/cache/request/snapshot/conv_cache_snapshot_equal.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
module conv_cache_snapshot_equal #(
  parameter int p_width = 30
) (
  input wire [p_width-1:0] i_a,
  input wire [p_width-1:0] i_b,
  output wire o_equal
);
  assign o_equal = (i_a == i_b);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/request/snapshot/conv_cache_snapshot_fields.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 请求字段与完整匹配结果在同一查询边沿保存，后级直接使用保存的资格。
module conv_cache_snapshot_fields #(
  parameter int p_set_width = 4,
  localparam int p_request_width = 131+p_set_width,
  parameter bit p_capture_range = 1'b0
) (
  input wire clk, // 工作时钟
  input wire [p_request_width-1:0] i_request, // 待保存的完整请求字段
  input wire [1:0] i_fg_state, // 前台请求处理状态
  input wire i_request_count /* 单项请求队列占用状态 */, i_req_fire /* 当前请求消费事件 */, i_lookup_input_valid /* 输入请求可供查询 */, i_preview_source_select /* 查询输入选择预读来源 */ , // 单项请求队列占用状态；当前请求消费事件；输入请求可供查询；查询输入选择预读来源
  input wire [31:2] i_work_word /* 工作请求字地址 */, i_demand_word /* 缺失请求字地址 */ , // 工作请求字地址；缺失请求字地址
  input wire [p_set_width-1:0] i_expected_set, // 缺失请求的目标组号
  input wire [31:0] i_base /* 有效地址范围起点 */, i_end /* 有效地址范围终点 */ , // 有效地址范围起点；有效地址范围终点
  input wire i_request_range /* 正式输入位于有效范围 */, i_head_range /* 队首请求位于有效范围 */ , // 正式输入位于有效范围；队首请求位于有效范围
`ifndef SYNTHESIS
  input wire [4:0] i_reference, // 完整字段计算的四态参考结果
`endif
  output wire [p_request_width-1:0] o_request, // 已保存的完整请求字段
  output wire o_work_word_matches /* 工作请求字地址匹配 */, o_work_snapshot_matches /* 工作请求字地址与组号匹配 */, o_demand_word_matches /* 缺失请求字地址匹配 */ , // 工作请求字地址匹配；工作请求字地址与组号匹配；缺失请求字地址匹配
  output wire o_response_snapshot_ready // 响应快照匹配且地址有效
);
  localparam logic [1:0] p_miss_state = 2'd1;
  logic [p_request_width-2:0] request_fields_q;
  logic was_miss_q, request_fire_q;
  logic [31:0] saved_address;
  logic [31:0] request_address;
  logic [p_set_width-1:0] request_set;
  logic current_demand_equal, current_work_equal, previous_word_equal, set_equal;
  logic work_word_match, work_snapshot_match, demand_word_match, work_range;
  logic [4:0] results;

  always_ff @(posedge clk) begin
    request_fields_q <= i_request[p_request_width-1:1];
    was_miss_q <= i_fg_state == p_miss_state;
    request_fire_q <= i_req_fire;
  end
  assign saved_address = request_fields_q[p_request_width-2-:32];
  assign request_address = i_request[p_request_width-1-:32];
  assign request_set = i_request[3+:p_set_width];
  // 缺失请求的三十位字地址分成五组保存，响应条件只需归并五个比较结果。
  // 其余比较使用三位分组，保持输入采样路径较短。
  conv_cache_registered_equal #(.p_width(30), .p_group_width(6)) u_current_demand (
    .clk(clk),
    .i_a(request_address[31:2]), .i_b(i_demand_word), .o_equal(current_demand_equal)
  );
  conv_cache_registered_equal #(.p_width(30)) u_current_work (
    .clk(clk),
    .i_a(request_address[31:2]), .i_b(i_work_word), .o_equal(current_work_equal)
  );
  conv_cache_registered_equal #(.p_width(30)) u_previous_words (
    .clk(clk),
    .i_a(i_demand_word), .i_b(i_work_word), .o_equal(previous_word_equal)
  );
  conv_cache_registered_equal #(.p_width(p_set_width)) u_set (
    .clk(clk),
    .i_a(request_set), .i_b(i_expected_set), .o_equal(set_equal)
  );
  // 完整请求已包含同一来源的范围结果，可随其余字段直接保存。
  if (p_capture_range) begin : g_request_range
    logic request_range;
    always_ff @(posedge clk) request_range <= i_request[0];
    assign work_range = request_range;
  end else begin : g_saved_range
    logic [31:0] range_base_q, range_end_q;
    logic preview_range_q, stored_range_q, read_input, below_base, below_end;
    assign read_input = !i_request_count ||
        (i_fg_state != p_miss_state && i_req_fire && i_lookup_input_valid);
    always_ff @(posedge clk) begin
      range_base_q <= i_base;
      range_end_q <= i_end;
      preview_range_q <= read_input && i_preview_source_select;
      stored_range_q <= read_input ? i_request_range : i_head_range;
    end
    conv_cache_snapshot_range u_base (
      .i_address(saved_address), .i_bound(range_base_q), .o_below(below_base)
    );
    conv_cache_snapshot_range u_end (
      .i_address(saved_address), .i_bound(range_end_q), .o_below(below_end)
    );
    assign work_range = preview_range_q ? (!below_base && below_end) : stored_range_q;
  end
  assign work_word_match = !was_miss_q || current_demand_equal;
  assign work_snapshot_match = !was_miss_q || (current_demand_equal && set_equal);
  assign demand_word_match = was_miss_q ? (!request_fire_q || previous_word_equal) :
      (request_fire_q ? current_work_equal : current_demand_equal);
`ifndef SYNTHESIS
  logic unknown_control_q;
  logic [4:0] reference_q;
  always_ff @(posedge clk) begin
    unknown_control_q <= (^{i_fg_state, i_request_count, i_req_fire,
                            i_lookup_input_valid, i_preview_source_select}) === 1'bx;
    reference_q <= i_reference;
  end
`endif
  always_comb begin
    results = {work_snapshot_match && work_range, work_snapshot_match,
               work_word_match, demand_word_match, work_range};
`ifndef SYNTHESIS
    // 未知来源控制继续使用完整描述选择的采样结果。
    if (unknown_control_q) results = reference_q;
`endif
  end
  assign o_request = {request_fields_q, results[0]};
  assign {o_response_snapshot_ready, o_work_snapshot_matches,
          o_work_word_matches, o_demand_word_matches} = results[4:1];
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/request/conv_cache_request_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (15 modules).

// --- conv_cache_queued_read_select.sv ---
// 为保持队首和消费队首分别准备读写冲突及快照资格，接收事件只选择最终结果。
// 缺失请求优先使用已保存的需求地址；空队列直接使用当前输入地址。
module conv_cache_queued_read_select (
  input wire i_miss, // 前台正在处理缺失请求
  input wire i_empty, // 请求队列当前为空
  input wire i_many, // 请求队列包含多个条目
  input wire i_fire, // 当前需求请求被接收
  input wire i_input_valid, // 当前输入请求有效
  input wire [3:0][1:0] i_result, // 队首、下一项、输入及缺失请求的冲突与快照资格
  output wire [1:0] o_result // 所选地址的冲突与快照资格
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
  input wire i_preview_selected, // 前一拍同步读取了有效预读地址
  input wire i_queue_empty, // 正式请求队列当前为空
  input wire i_foreground_idle, // 前台读取状态当前空闲
  input wire [31:0] i_request_address, // 正式请求的完整字节地址
  input wire [31:0] i_saved_address, // 预读保存的完整字节地址
  input wire i_set_match, // 正式请求与预读快照的缓存组号相同
  input wire i_saved_range, // 预读时保存的范围检查结果
  output wire o_match // 地址和状态允许使用已经同步读取的内容
);

  logic o_match_int;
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
    o_match_int = 1'b0;
    case (combined_match)
      1'b1: o_match_int = 1'b1;
      default: begin end
    endcase
    case (i_saved_range)
      1'b0, 1'b1: begin end
      default: o_match_int = 1'b0;
    endcase
  end

  assign o_match = o_match_int;
endmodule

// --- conv_cache_preview_set_match.sv ---
// 并行比较正式请求的哈希组号与窗口索引，末级选择预读快照的组号匹配结果。
// 两位哈希比较直接归并异或关系，窗口模式控制只参与单比特来源选择。
module conv_cache_preview_set_match #(
  parameter int p_set_width = 4,
  parameter int p_line_shift = 7
) (
  input wire [31:0] i_request_address, // 正式请求的完整字节地址
  input wire [31:0] i_request_index, // 正式请求的窗口索引
  input wire i_windowed, // 当前配置启用窗口索引
  input wire i_index_valid, // 正式请求提供有效的窗口索引
  input wire [p_set_width-1:0] i_saved_set, // 预读快照保存的缓存组号
  output wire o_match // 当前请求的组号与预读快照相同
);
  //! 0. 分组匹配信号
  //! ----------------


  logic o_match_int;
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
    if (i_windowed && i_index_valid) o_match_int = &indexed_match;
    else o_match_int = &hashed_match;
  end

  assign o_match = o_match_int;
endmodule

// --- conv_cache_input_set_match.sv ---
// 两位哈希组号在同一比较项中形成，索引模式在完整比较后选择。
module conv_cache_input_set_match #(
  parameter int p_set_width = 4,
  parameter int p_line_shift = 7
) (
  input wire [31:0] i_address /* 输入字节地址 */, i_index /* 窗口索引 */ , // 输入字节地址；窗口索引
  input wire i_indexed, // 使用窗口索引选择组号
  input wire [p_set_width-1:0] i_fill_set, // 填充缓存组号
  output wire o_match // 所选字段匹配结果
);

  logic o_match_int;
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
    if (i_indexed) o_match_int = &indexed_matches;
    else o_match_int = &hashed_matches;
  end

  assign o_match = o_match_int;
endmodule

// --- conv_cache_lookup_hit.sv ---
// 缺失请求和工作请求分别形成命中结果，工作快照只参与末级归并。
module conv_cache_lookup_hit #(
  parameter int p_ways = 2
) (
  input wire i_bypass /* 启用缓存旁路 */, i_miss /* 前台处于缺失处理状态 */, i_filled /* 缺失请求已经填充 */, i_demand_ready /* 缺失请求查询就绪 */, i_work_ready /* 工作请求查询就绪 */ , // 启用缓存旁路；前台处于缺失处理状态；缺失请求已经填充；缺失请求查询就绪；工作请求查询就绪
  input wire [p_ways-1:0] i_demand_hits /* 缺失请求各路命中结果 */, i_work_hits /* 工作请求各路命中结果 */ , // 缺失请求各路命中结果；工作请求各路命中结果
  output wire o_hit // 当前缓存路或请求命中
);

  logic o_hit_int;
  logic demand_eligible, work_eligible, parallel_hit;
  conv_cache_lookup_qualifier #(.p_ways(p_ways)) u_qualifier (
    .i_bypass(i_bypass), .i_miss(i_miss), .i_filled(i_filled),
    .i_demand_hits(i_demand_hits), .i_work_hits(i_work_hits),
    .o_demand_eligible(demand_eligible), .o_work_eligible(work_eligible)
  );
  assign parallel_hit = (i_demand_ready && demand_eligible) ||
      (i_work_ready && work_eligible);
  always_comb begin
    o_hit_int = parallel_hit;
`ifndef SYNTHESIS
    if ((^i_bypass) === 1'bx)
      o_hit_int = i_bypass ? i_filled && i_miss && i_demand_ready :
          ((i_miss && i_demand_ready && (|i_demand_hits)) ||
           (!i_miss && i_work_ready && (|i_work_hits)));
`endif
  end

  assign o_hit = o_hit_int;
endmodule

// --- conv_cache_demand_lookup.sv ---
// 在组号比较完成后，一次归并缺失请求的快照有效、地址匹配和旁路选择。
module conv_cache_demand_lookup (
  input wire i_valid, // 已保存的查询快照有效
  input wire i_word_match, // 快照地址与缺失请求地址相同
  input wire i_bypass, // 选择旁路填充组号
  input wire i_demand_set_match, // 普通缺失请求组号匹配
  input wire i_fill_set_match, // 旁路填充组号匹配
  output wire o_ready // 当前缺失请求可使用快照
);
  assign o_ready = i_valid && i_word_match &&
      (i_bypass ? i_fill_set_match : i_demand_set_match);
endmodule

// --- conv_cache_lookup_qualifier.sv ---
// 预先归并缓存模式与各路标签命中，查询快照就绪信号只参与末级选择。
module conv_cache_lookup_qualifier #(
  parameter int p_ways = 2
) (
  input wire i_bypass, // 使用旁路填充结果
  input wire i_miss, // 前台处于缺失处理状态
  input wire i_filled, // 缺失请求已经填充
  input wire [p_ways-1:0] i_demand_hits, // 缺失请求各缓存路标签匹配
  input wire [p_ways-1:0] i_work_hits, // 工作请求各缓存路标签匹配
  output wire o_demand_eligible, // 缺失请求满足命中资格
  output wire o_work_eligible // 工作请求满足命中资格
);
  assign o_demand_eligible = i_miss && (i_bypass ? i_filled : (|i_demand_hits));
  assign o_work_eligible = !i_bypass && !i_miss && (|i_work_hits);
endmodule

// --- conv_cache_lookup_qualification.sv ---
// 已保存来源与预读来源分别完成计算，较晚的预读比较只进入这一层资格选择。
module conv_cache_lookup_qualification (
  input wire i_stored_conflict /* 已保存来源的读写冲突 */, i_stored_valid /* 存储器读出的有效位 */, i_preview_selected /* 选择预读来源 */ , // 已保存来源的读写冲突；存储器读出的有效位；选择预读来源
  input wire i_preview_set_match /* 预读组号与填充组号匹配 */, i_preview_word_match /* 预读字位置与填充字位置匹配 */ , // 预读组号与填充组号匹配；预读字位置与填充字位置匹配
  input wire i_data_write /* 本周期写入缓存数据 */, i_metadata_write /* 本周期完成元数据写入 */ , // 本周期写入缓存数据；本周期完成元数据写入
  output wire o_conflict /* 当前读取存在写入冲突 */, o_valid /* 读取或传输有效结果 */  // 当前读取存在写入冲突；读取或传输有效结果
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
  input wire i_available /* 当前请求容量可用 */, i_bypass /* 启用缓存旁路 */, i_snapshot_valid /* 查询快照有效 */, i_snapshot_match /* 查询快照与请求匹配 */ , // 当前请求容量可用；启用缓存旁路；查询快照有效；查询快照与请求匹配
  output wire o_fire // 当前请求可消费
);
  assign o_fire = i_available && (i_bypass || (i_snapshot_valid && i_snapshot_match));
endmodule

// --- conv_cache_response_data_select.sv ---
// 每路完整响应已经准备，较高编号的命中路在末级保持选择优先级。
module conv_cache_response_data_select #(
  parameter int p_ways = 2,
  parameter int p_width = 128
) (
  input wire [p_ways-1:0] i_hits, // 各缓存路命中结果
  input wire [p_ways-1:0][p_width-1:0] i_data, // 各缓存路响应数据
  output wire [p_width-1:0] o_data // 按命中优先级选择的响应数据
);

  logic [p_width-1:0] o_data_int;
  always_comb begin
    o_data_int = i_data[0];
    for (int way = 1; way < p_ways; way++) begin
      if (i_hits[way]) o_data_int = i_data[way];
    end
  end

  assign o_data = o_data_int;
endmodule

// --- conv_cache_registered_equal.sv ---
// 在查询采样边沿保存分组相等关系，采样后归并完整比较结果。
// 输入到寄存器只经过组内比较，输出对应前一个采样边沿的两个操作数。
module conv_cache_registered_equal #(
    parameter int unsigned p_width = 30,
    parameter int unsigned p_group_width = 3
) (
    input wire clk, // 查询字段的采样时钟
    input wire [p_width-1:0] i_a, // 本次查询的第一个比较操作数
    input wire [p_width-1:0] i_b, // 本次查询的第二个比较操作数
    output wire o_equal // 已采样两个操作数的完整相等结果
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
  input wire i_saved_valid /* 已完成响应有效 */, i_control_ready /* 当前状态允许返回响应 */, i_snapshot_match /* 查询快照与请求匹配 */, i_range /* 当前请求位于有效范围 */ , // 已完成响应有效；当前状态允许返回响应；查询快照与请求匹配；当前请求位于有效范围
  input wire [p_ways-1:0] i_hits, // 各缓存路命中结果
  output wire o_valid // 读取或传输有效结果
);
  assign o_valid = i_saved_valid ||
      (i_control_ready && i_snapshot_match && i_range && (|i_hits));
endmodule

// --- conv_cache_tag_qualification.sv ---
// 标签与有效位独立完成读取，命中资格只合并运行和填充状态。
module conv_cache_tag_qualification (
  input wire i_cache_active /* 缓存已配置且有效位清除完成 */, i_valid /* 当前查询有效 */, i_tag_match /* 当前查询标签匹配 */ , // 缓存已配置且有效位清除完成；当前查询有效；当前查询标签匹配
  input wire i_fill_active /* 填充传输正在进行 */, i_fill_selected /* 当前缓存路承担填充 */, i_fill_set_match /* 当前查询组号与填充组号匹配 */ , // 填充传输正在进行；当前缓存路承担填充；当前查询组号与填充组号匹配
  output wire o_hit // 当前缓存路或请求命中
);
  assign o_hit = i_cache_active && i_valid && i_tag_match &&
      !(i_fill_active && i_fill_selected && i_fill_set_match);
endmodule

// --- conv_cache_work_lookup.sv ---
// 旁路和普通查询分别提供匹配条件，有效状态只参与最终读取资格。
module conv_cache_work_lookup (
  input wire i_valid /* 当前查询有效 */, i_bypass /* 启用缓存旁路 */, i_set_match /* 查询组号匹配 */, i_word_match /* 查询字地址匹配 */, i_snapshot_match /* 查询快照与请求匹配 */ , // 当前查询有效；启用缓存旁路；查询组号匹配；查询字地址匹配；查询快照与请求匹配
  output wire o_ready // 当前查询结果可使用
);
  assign o_ready = i_valid &&
      (i_bypass ? (i_set_match && i_word_match) : i_snapshot_match);
endmodule

// --- conv_cache_snapshot_range.sv ---
module conv_cache_snapshot_range (
  input wire [31:0] i_address, i_bound,
  output wire o_below
);
  assign o_below = (i_address < i_bound);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/request/conv_cache_request_path.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 模块名称：conv_cache_request_path
// 模块功能：卷积缓存请求读取通路，并行准备正式请求、同拍预读和缺失地址，
//   保存查询快照并输出保序响应数据与命中状态。
// 时钟与复位：单时钟域 `clk` 上升沿触发，低有效异步复位 `rst_n`（数据快照无复位）。
// 关键时序优化：
//   1. 当 `p_demand_depth > 1` 时禁用 BRAM 到 `o_rsp_data` 的同拍组合直通，统一经由
//      `response_queue` 寄存器输出，彻底切断 Vivado 150 MHz 实测最差路径（im2col BRAM -> DMA 输出寄存器）；
//   2. 预寄存 `lookup_fill_set_match_reg`、`demand_snapshot_set_match_q` 与 `fill_snapshot_set_match_q`，
//      并采用 `fill_is_data_q` 保守门控 `lookup_snapshot_good`，消除填充返回握手到快照有效位的深组合锥。
module conv_cache_request_path #(
  parameter int p_sets = 32,
  parameter int p_ways = 2,
  parameter int p_line_bytes = 16,
  parameter int p_bus_width = 32,
  parameter int p_read_width = 32,
  parameter int p_demand_depth = 4,
  parameter int p_set_width = $clog2(p_sets),
  parameter int p_line_shift = $clog2(p_line_bytes),
  parameter int p_word_width = $clog2(p_line_bytes/4),
  parameter int p_way_width = p_ways == 1 ? 1 : $clog2(p_ways),
  parameter bit p_preview_request = 1'b0,
  localparam int p_queue_addr_width = p_demand_depth <= 1 ? 1 : $clog2(p_demand_depth),
  localparam int p_queue_count_width = $clog2(p_demand_depth+1),
  localparam int p_way_addr_width = $clog2(p_sets*(p_line_bytes/4)),
  localparam int p_request_width = 131+p_set_width
) (
  input wire clk, // 工作时钟
  input wire rst_n, // 低有效复位
  input wire i_cfg_valid, // 配置请求有效
  input wire i_cfg_ready, // 配置请求可接收
  input wire i_req_valid, // 正式读取请求有效
  output wire o_req_ready, // 正式读取请求可接收
  input wire i_preview_valid, // 同拍预读请求有效
  input wire [31:0] i_preview_addr, // 预读字节地址
  input wire i_preview_index_valid, // 预读窗口索引有效
  input wire [31:0] i_preview_index, // 预读窗口索引
  input wire [31:0] i_req_addr, // 正式请求字节地址
  input wire i_req_geometry, // 正式请求采用几何布局
  input wire i_req_event_first, // 正式请求为几何事件首拍
  output wire o_rsp_valid, // 返回数据有效
  input wire i_rsp_ready, // 下游可接收返回数据
  output wire [p_read_width-1:0] o_rsp_data, // 返回数据
  output wire o_rsp_success, // 成功返回事件
  output wire o_rsp_failure, // 错误返回事件
  input wire i_req_window_index_valid, // 正式请求窗口索引有效
  input wire [31:0] i_req_window_index, // 正式请求窗口索引
  input wire [31:0] i_req_window_epoch, // 正式请求窗口代次
  input wire [31:0] i_req_window_rank, // 正式请求的完整窗口顺序
  input wire [31:0] i_req_window_progress, // 正式请求进度
  input wire [1:0] i_fg_state, // 前台请求处理状态
  input wire [1:0] i_fill_state, // 缓存行填充状态
  input wire i_configured, // 配置已完成
  input wire i_clearing, // 正在清除元数据
  input wire [p_set_width-1:0] i_clear_set, // 当前清除组号
  input wire [31:0] i_base_q, // 已配置输入区域首地址
  input wire [31:0] i_end_q, // 已配置输入区域结束地址
  input wire i_bypass_q, // 启用缓存旁路
  input wire i_windowed_q, // 启用窗口索引
  input wire [p_ways-1:0][31:p_line_shift] i_lookup_tag, // 各路同步读出的标签
  input wire [p_ways-1:0] i_valid_lookup, // 各路保存查询的有效位
  input wire [p_ways-1:0][31:p_line_shift] i_request_tag_raw, // 正式输入集合的各路异步标签
  input wire [p_ways-1:0] i_request_valid_raw, // 正式输入集合的各路转发有效位
  input wire [31:0] i_demand_addr, // 当前缺失请求字节地址
  input wire [p_set_width-1:0] i_demand_set, // 当前缺失请求组号
  input wire i_response_error, // 已保存普通响应的错误状态
  input wire i_demand_filled, // 当前缺失请求已完成填充
  input wire [p_set_width-1:0] i_demand_fill_set, // 旁路填充组号
  input wire [p_way_width-1:0] i_demand_fill_way, // 旁路填充路号
  output wire [31:0] o_lookup_addr, // 当前工作查询字节地址
  output wire [p_set_width-1:0] o_lookup_set, // 当前工作查询组号
  output wire [3:0][p_set_width-1:0] o_lookup_candidate_set, // 队首、下一项、输入和缺失请求的组号
  output wire [1:0][p_set_width-1:0] o_lookup_input_set, // 正式输入与预读输入的组号
  output wire o_lookup_hit, // 当前工作查询命中
  output wire [p_ways-1:0] o_work_tag_hits, // 各路工作请求命中
  output wire [p_ways-1:0] o_demand_tag_hits, // 各路缺失请求命中
  output wire [p_way_width-1:0] o_lookup_way, // 当前查询选择的缓存路号
  output wire o_req_fire, // 当前工作请求处理事件
  output wire o_lookup_range, // 当前工作查询位于输入区域
  output wire o_work_range, // 已保存工作请求位于输入区域
  input wire i_demand_range, // 当前缺失请求位于输入区域
  input wire [p_set_width-1:0] i_fill_set, // 当前填充组号
  input wire [p_set_width-1:0] i_select_set, // 替换选择目标缓存组号
  input wire i_fill_success, // 当前填充最后一拍成功完成
  input wire [p_way_width-1:0] i_fill_way, // 当前填充路号
  input wire i_select_launch, // 替换选择发出新填充
  input wire [11:0] i_range_below, // 各地址范围比较结果
  input wire i_ram_wen, // 本周期写入缓存数据
  output wire o_spec_read_conflict, // 查询读取与填充写入存在冲突
  input wire [p_read_width-1:0] i_ram_rdata, // 已保存普通读取数据
  input wire i_span_rsp_valid, // 填充传输返回有效
  input wire i_span_rsp_ready, // 填充传输返回可接收
  input wire i_span_last, // 填充传输最后一拍
  input wire [31:0] i_span_addr, // 填充传输当前字节地址
  input wire [p_request_width-1:0] i_request_queue[p_demand_depth], // 按接收顺序保存的请求描述数组
  output wire [p_request_width-1:0] o_incoming_request, // 正式输入请求描述
  output wire [p_request_width-1:0] o_work_request, // 已保存工作请求描述
  output wire [p_request_width-1:0] o_processing_request, // 补充同拍元数据后的工作请求描述
  output wire o_lookup_input_valid, // 正式输入或预读输入可供查询
  output wire o_preview_active, // 当前工作项使用前一拍预读结果
  output wire o_preview_source_select, // 当前输入来源选择预读请求
  output wire [p_set_width-1:0] o_lookup_read_set, // 当前存储读取组号
  output wire [p_set_width-1:0] o_lookup_snapshot_set, // 已保存存储读取组号
  output wire [31:2] o_lookup_read_word, // 当前存储读取字地址
  output wire o_lookup_snapshot_valid, // 已保存查询结果有效
  output wire o_lookup_ready, // 当前工作查询具备有效快照
  output wire o_work_lookup_ready, // 已保存工作请求具备有效快照
  output wire o_demand_lookup_ready, // 缺失请求具备有效快照
  output wire o_demand_word_matches_q, // 已保存字地址与缺失请求相同
  input wire [p_read_width-1:0] i_saved_response_data, // 返回队列队首的数据
  input wire i_saved_response_error, // 返回队列队首的错误状态
  input wire [p_queue_addr_width-1:0] i_request_head, // 请求队列队首位置
  input wire [p_queue_count_width-1:0] i_request_count, // 请求队列占用数量
  input wire [p_queue_count_width-1:0] i_response_count, // 返回队列占用数量
  input wire [p_queue_count_width-1:0] i_outstanding_count, // 已接收且尚未返回的请求数量
  input wire i_request_empty, // 请求队列为空标志（寄存）
  input wire i_request_one, // 请求队列恰好有一项标志（寄存）
  input wire i_request_many, // 请求队列多于一项标志（寄存）
  input wire i_response_empty, // 返回队列为空标志（寄存）
  input wire i_response_has_space, // 返回队列尚有空位标志（寄存）
  input wire i_outstanding_empty, // 在途请求为空标志（寄存）
  input wire i_outstanding_has_space, // 在途请求未满标志（寄存）
  input wire i_fill_is_idle, // 填充状态机空闲标志（寄存）
  input wire i_fg_is_idle, // 前台状态机空闲标志（寄存）
  output wire o_accepted_request, // 正式请求接收事件
  output wire o_consumed_response, // 返回数据消费事件
  output wire o_request_push, // 正式请求进入请求队列
  output wire o_request_pop, // 队首请求处理完成
  output wire o_response_push, // 处理结果进入返回队列
  output wire o_response_pop, // 队首返回数据被消费
  output wire o_core_rsp_ready, // 返回队列可保存当前处理结果
  output wire o_core_rsp_error, // 当前处理结果的错误状态
  output wire o_fast_hit_response, // 当前命中可直接返回
  input wire i_bypass_launch, // 旁路请求发出新填充
  output wire [p_read_width-1:0] o_core_rsp_data, // 当前处理结果的数据
  input wire [p_read_width-1:0] i_speculative_data[p_ways], // 各路同步读出的缓存数据
  input wire [p_way_addr_width-1:0] i_speculative_address, // 当前存储读取的行内字地址
  input wire [p_way_addr_width-1:0] i_fill_word_address, // 当前填充写入的行内字地址
  input wire i_metadata_enable, // 当前周期允许元数据更新
  input wire i_metadata_fill_good, // 当前周期填充成功
  output wire [1:0] o_lookup_candidate_select, // 当前查询选择的候选编号
  input wire [p_ways-1:0] i_lookup_valid_next, // 各路当前查询需要保存的有效位
  output wire o_lookup_saved_fill_set_match // 已保存查询组号与当前填充组号相同
);
  localparam int SETS=p_sets, WAYS=p_ways, LINE_BYTES=p_line_bytes;
  localparam int BUS_WIDTH=p_bus_width, READ_WIDTH=p_read_width, DEMAND_DEPTH=p_demand_depth;
  localparam int SI=p_set_width, LB=p_line_shift, WB=p_word_width, WI=p_way_width;
  localparam int DQ_AW=p_queue_addr_width, DQ_CW=p_queue_count_width, WAY_AW=p_way_addr_width;
  localparam int RAM_BANK_SHIFT=$clog2((BUS_WIDTH > READ_WIDTH ? BUS_WIDTH : READ_WIDTH)/32);
  localparam logic [1:0] FG_IDLE=2'd0, FG_MISS=2'd1, FG_RESP=2'd2;
  localparam logic [1:0] F_IDLE=2'd0, F_REQ=2'd1, F_DATA=2'd2;
  typedef struct packed {
    logic [31:0] address, epoch, rank, progress;
    logic [SI-1:0] set_index;
    logic geometry, event_first, in_range;
  } demand_t;

  //! 1. 接口字段与内部状态
  //! ---------------------
  logic cfg_valid;
  logic cfg_ready;
  logic req_valid;
  logic req_ready;
  logic preview_valid;
  logic [31:0] preview_addr;
  logic preview_index_valid;
  logic [31:0] preview_index;
  logic [31:0] req_addr;
  logic req_geometry;
  logic req_event_first;
  logic rsp_valid;
  logic rsp_ready;
  logic [READ_WIDTH-1:0] rsp_data;
  logic rsp_error;
  logic rsp_success;
  logic rsp_failure;
  logic req_window_index_valid;
  logic [31:0] req_window_index;
  logic [31:0] req_window_epoch;
  logic [31:0] req_window_rank;
  logic [31:0] req_window_progress;
  logic [1:0] fg_state;
  logic [1:0] fill_state;
  logic configured;
  logic clearing;
  logic [SI-1:0] clear_set;
  logic [31:0] base_q;
  logic [31:0] end_q;
  logic bypass_q;
  logic windowed_q;
  logic [WAYS-1:0][31:LB] lookup_tag;
  logic [WAYS-1:0] valid_lookup;
  logic [31:0] demand_addr;
  logic [SI-1:0] demand_set;
  logic response_error;
  logic demand_filled;
  logic [SI-1:0] demand_fill_set;
  logic [WI-1:0] demand_fill_way;
  logic [31:0] lookup_addr;
  logic [SI-1:0] lookup_set;
  logic [3:0][SI-1:0] lookup_candidate_set;
  logic [1:0][SI-1:0] lookup_input_set;
  logic lookup_hit;
  logic [WAYS-1:0] work_tag_hits;
  logic [WAYS-1:0] demand_tag_hits;
  logic [WI-1:0] lookup_way;
  logic req_fire;
  logic queued_read_fire;
  logic read_result_capture;
  logic read_result_valid;
  logic read_result_consumed;
  logic [WI-1:0] read_result_way;
  logic regular_lookup_hit;
  logic regular_fast_hit_response;
  logic [1:0][1:0] input_conflict_results;
  logic [1:0] selected_input_conflict;
  logic lookup_range;
  logic work_range;
  logic demand_range;
  logic [SI-1:0] fill_set;
  logic [WI-1:0] fill_way;
  logic select_launch;
  logic [11:0] range_below;
  logic ram_wen;
  logic spec_read_conflict;
  logic [READ_WIDTH-1:0] ram_rdata;
  logic span_rsp_valid;
  logic span_rsp_ready;
  logic span_last;
  logic [31:0] span_addr;
  demand_t request_queue[DEMAND_DEPTH];
  demand_t incoming_request;
  demand_t work_request;
  demand_t lookup_read_request;
  demand_t preview_request;
  demand_t lookup_input_request;
  demand_t processing_request;
  logic lookup_input_valid;
  logic preview_selected_q;
  logic preview_active;
  logic preview_source_select;
  logic preview_below_base;
  logic preview_below_end;
  logic unused_preview_base_equal;
  logic unused_preview_end_equal;
  logic [SI-1:0] lookup_read_set;
  logic [SI-1:0] lookup_snapshot_set;
  logic [31:2] lookup_read_word;
  logic lookup_snapshot_valid;
  logic lookup_ready;
  logic work_lookup_ready;
  logic demand_lookup_ready;
  logic work_word_matches_q;
  logic demand_word_matches_q;
  logic work_snapshot_matches_q;
  logic work_word_matches_next;
  logic work_snapshot_matches_next;
  logic response_snapshot_ready;
  logic demand_word_matches_next;
  logic direct_response_snapshot_ready;
  logic lookup_idle_set_match;
  logic [1:0] lookup_head_matches;
  logic [1:0] lookup_input_matches;
  logic [1:0] lookup_preview_matches;
  logic [1:0] lookup_request_matches;
  logic lookup_next_work_match;
  logic lookup_idle_demand_match;
  logic lookup_pop_work_match;
  logic [READ_WIDTH-1:0] saved_response_data;
  logic saved_response_error;
  logic [DQ_AW-1:0] request_head;
  logic [DQ_CW-1:0] request_count;
  logic [DQ_CW-1:0] response_count;
  logic [DQ_CW-1:0] outstanding_count;
  logic accepted_request;
  logic consumed_response;
  logic request_push;
  logic request_pop;
  logic response_push;
  logic response_pop;
  logic work_valid;
  logic work_ready;
  logic core_rsp_valid;
  logic core_rsp_ready;
  logic core_rsp_error;
  logic fast_hit_response;
  logic bypass_launch;
  logic incoming_range;
  logic [READ_WIDTH-1:0] core_rsp_data;
  logic [READ_WIDTH-1:0] speculative_data[WAYS];
  wire [WAY_AW-1:0] speculative_address;
  wire [WAY_AW-1:0] fill_word_address;
  logic metadata_enable;
  logic metadata_fill_good;
  logic [1:0] lookup_candidate_select;
  logic [WAYS-1:0] lookup_valid_next;
  logic lookup_saved_fill_set_match;

  assign cfg_valid = i_cfg_valid;
  assign cfg_ready = i_cfg_ready;
  assign req_valid = i_req_valid;
  assign o_req_ready = req_ready;
  assign preview_valid = i_preview_valid;
  assign preview_addr = i_preview_addr;
  assign preview_index_valid = i_preview_index_valid;
  assign preview_index = i_preview_index;
  assign req_addr = i_req_addr;
  assign req_geometry = i_req_geometry;
  assign req_event_first = i_req_event_first;
  assign o_rsp_valid = rsp_valid;
  assign rsp_ready = i_rsp_ready;
  assign o_rsp_data = rsp_data;
  assign o_rsp_success = rsp_success;
  assign o_rsp_failure = rsp_failure;
  assign req_window_index_valid = i_req_window_index_valid;
  assign req_window_index = i_req_window_index;
  assign req_window_epoch = i_req_window_epoch;
  assign req_window_rank = i_req_window_rank;
  assign req_window_progress = i_req_window_progress;
  assign fg_state = i_fg_state;
  assign fill_state = i_fill_state;
  assign configured = i_configured;
  assign clearing = i_clearing;
  assign clear_set = i_clear_set;
  assign base_q = i_base_q;
  assign end_q = i_end_q;
  assign bypass_q = i_bypass_q;
  assign windowed_q = i_windowed_q;
  assign lookup_tag = i_lookup_tag;
  assign valid_lookup = i_valid_lookup;
  assign demand_addr = i_demand_addr;
  assign demand_set = i_demand_set;
  assign response_error = i_response_error;
  assign demand_filled = i_demand_filled;
  assign demand_fill_set = i_demand_fill_set;
  assign demand_fill_way = i_demand_fill_way;
  assign o_lookup_addr = lookup_addr;
  assign o_lookup_set = lookup_set;
  assign o_lookup_candidate_set = lookup_candidate_set;
  assign o_lookup_input_set = lookup_input_set;
  assign o_lookup_hit = lookup_hit;
  assign o_work_tag_hits = work_tag_hits;
  assign o_demand_tag_hits = demand_tag_hits;
  assign o_lookup_way = lookup_way;
  assign o_req_fire = req_fire;
  assign o_lookup_range = lookup_range;
  assign o_work_range = work_range;
  assign demand_range = i_demand_range;
  assign fill_set = i_fill_set;
  assign fill_way = i_fill_way;
  assign select_launch = i_select_launch;
  assign range_below = i_range_below;
  assign ram_wen = i_ram_wen;
  assign o_spec_read_conflict = spec_read_conflict;
  assign ram_rdata = i_ram_rdata;
  assign span_rsp_valid = i_span_rsp_valid;
  assign span_rsp_ready = i_span_rsp_ready;
  assign span_last = i_span_last;
  assign span_addr = i_span_addr;
  for (genvar request_slot = 0; request_slot < DEMAND_DEPTH; request_slot++) begin : g_request_input
    assign request_queue[request_slot] = demand_t'(i_request_queue[request_slot]);
  end
  assign o_incoming_request = incoming_request;
  assign o_work_request = work_request;
  assign o_processing_request = processing_request;
  assign o_lookup_input_valid = lookup_input_valid;
  assign o_preview_active = preview_active;
  assign o_preview_source_select = preview_source_select;
  assign o_lookup_read_set = lookup_read_set;
  assign o_lookup_snapshot_set = lookup_snapshot_set;
  assign o_lookup_read_word = lookup_read_word;
  assign o_lookup_snapshot_valid = lookup_snapshot_valid;
  assign o_lookup_ready = lookup_ready;
  assign o_work_lookup_ready = work_lookup_ready;
  assign o_demand_lookup_ready = demand_lookup_ready;
  assign o_demand_word_matches_q = demand_word_matches_q;
  assign saved_response_data = i_saved_response_data;
  assign saved_response_error = i_saved_response_error;
  assign request_head = i_request_head;
  assign request_count = i_request_count;
  assign response_count = i_response_count;
  assign outstanding_count = i_outstanding_count;
  assign o_accepted_request = accepted_request;
  assign o_consumed_response = consumed_response;
  assign o_request_push = request_push;
  assign o_request_pop = request_pop;
  assign o_response_push = response_push;
  assign o_response_pop = response_pop;
  assign o_core_rsp_ready = core_rsp_ready;
  assign o_core_rsp_error = core_rsp_error;
  assign o_fast_hit_response = fast_hit_response;
  assign bypass_launch = i_bypass_launch;
  assign o_core_rsp_data = core_rsp_data;
  assign speculative_data = i_speculative_data;
  assign speculative_address = i_speculative_address;
  assign fill_word_address = i_fill_word_address;
  assign metadata_enable = i_metadata_enable;
  assign metadata_fill_good = i_metadata_fill_good;
  assign o_lookup_candidate_select = lookup_candidate_select;
  assign lookup_valid_next = i_lookup_valid_next;
  assign o_lookup_saved_fill_set_match = lookup_saved_fill_set_match;

  function automatic logic [SI-1:0] cache_set(input logic [31:0] address,
      input logic indexed, input logic [31:0] index);
    if (indexed) return SI'(index);
    return SI'(address>>LB) ^ SI'(address>>(LB+SI));
  endfunction

  //! 2. 请求读取、匹配与响应
  //! -----------------------
  if (DEMAND_DEPTH == 1) begin : g_direct_request_ready
    logic enabled, saved_ready, fast_ready;
    assign enabled = configured && !clearing && !cfg_valid;
    assign saved_ready = enabled && (i_outstanding_empty ||
        (rsp_ready && (!i_response_empty || fg_state == FG_RESP)));
    assign fast_ready = enabled && rsp_ready &&
        g_direct_response_lookup.fast_response_conditions[0] && lookup_snapshot_valid;
    // 空闲名额、已保存响应和当前命中独立准备，接收资格直接归并。
    conv_cache_snapshot_response #(.p_ways(WAYS)) u_ready (
      .i_saved_valid(saved_ready), .i_control_ready(fast_ready),
      .i_snapshot_match(work_snapshot_matches_q), .i_range(work_range),
      .i_hits(work_tag_hits), .o_valid(req_ready)
    );
  end else begin : g_queued_request_ready
    logic credit_returned;
    // 已保存的同步读取结果与响应队列按消费事件释放在途名额。
    assign credit_returned = consumed_response;
    assign req_ready = configured && !clearing && !cfg_valid &&
        (i_outstanding_has_space || credit_returned) &&
        (windowed_q || i_outstanding_empty || credit_returned);
  end
  assign accepted_request=req_valid && req_ready;
  assign consumed_response=rsp_valid && rsp_ready;
  assign incoming_range = !range_below[0] && range_below[1];
  assign incoming_request={req_addr,req_window_epoch,req_window_rank,req_window_progress,
                           cache_set(req_addr, windowed_q && req_window_index_valid, req_window_index),
                           req_geometry,req_event_first,incoming_range};
  // 完整请求保存时同步读取标签和数据，正式接收沿使用对应的读取快照。
  assign preview_below_base        = (preview_addr < base_q);
  assign unused_preview_base_equal = 1'b0;
  assign preview_below_end         = (preview_addr < end_q);
  assign unused_preview_end_equal  = 1'b0;
  always_comb begin
    preview_request = incoming_request;
    preview_request.address = preview_addr;
    preview_request.set_index = cache_set(preview_addr,
        windowed_q && preview_index_valid, preview_index);
    preview_request.in_range = !preview_below_base && preview_below_end;
  end
  // 读取数据来源只依赖已保存的请求状态；预读有效信号独立保存资格。
  // 正式请求等待进入队列时准备其自身地址，空闲或直接处理时准备下一候选。
  if (DEMAND_DEPTH == 1) begin : g_single_preview_select
    assign preview_source_select = p_preview_request &&
        (!req_valid || (preview_active && req_fire));
  end else if (p_preview_request) begin : g_queued_preview_select
    // 空闲输入准备候选；当前预读内容可处理时，同时读取下一候选。
    // 地址选择只使用保存的匹配和读取容量，正式握手保持独立。
    always_comb begin
      preview_source_select = 1'b0;
      case (req_valid)
        1'b0: preview_source_select = 1'b1;
        1'b1: begin
          case ({g_queued_preview_active.preview_match, work_ready})
            2'b11: preview_source_select = 1'b1;
            default: begin end
          endcase
        end
        default: begin end
      endcase
    end
  end else begin : g_no_preview_select
    assign preview_source_select = 1'b0;
  end
  assign lookup_input_request = preview_source_select ? preview_request : incoming_request;
  assign lookup_input_valid = req_valid || p_preview_request;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) preview_selected_q <= 1'b0;
    else preview_selected_q <= preview_valid && preview_source_select && fg_state != FG_MISS &&
        (i_request_empty || (queued_read_fire && i_request_one));
  end
  // 空闲请求名额可直接消费前一边沿准备的快照，正式请求仍完整握手。
  if (DEMAND_DEPTH == 1) begin : g_single_preview_active
    // A preview prepared while idle may belong to a different subsequent request.
    assign preview_active = p_preview_request && req_valid && preview_selected_q &&
        i_request_empty && i_outstanding_empty && !cfg_valid &&
        work_request.address == incoming_request.address &&
        work_request.set_index == incoming_request.set_index &&
        work_request.in_range == incoming_request.in_range;
  end else if (p_preview_request) begin : g_queued_preview_active
    // 预读提前完成同步读取，正式接收后按既有返回规则使用准备的数据。
    // 完整地址及组号必须与前一拍保存内容一致，配置和容量由处理事件统一检查。
    // 地址相同且配置保持时，保存的范围结果与正式请求一致，范围运算不参与来源选择。
    logic preview_match, accepted_known;
    logic preview_set_match;
    // 哈希组号与窗口索引各自比较，窗口模式只在末级选择一位匹配结果。
    conv_cache_preview_set_match #(.p_set_width(SI), .p_line_shift(LB)) u_set_match (
      .i_request_address(req_addr), .i_request_index(req_window_index),
      .i_windowed(windowed_q), .i_index_valid(req_window_index_valid),
      .i_saved_set(work_request.set_index), .o_match(preview_set_match)
    );
    // 地址身份与正式接收并行计算，处理事件末级合并读取匹配和容量资格。
    conv_cache_queued_preview u_active (
      .i_preview_selected(preview_selected_q),
      .i_queue_empty(i_request_empty), .i_foreground_idle(i_fg_is_idle),
      .i_request_address(incoming_request.address), .i_saved_address(work_request.address),
      .i_set_match(preview_set_match),
      .i_saved_range(work_request.in_range), .o_match(preview_match)
    );
    always_comb begin
      accepted_known = 1'b0;
      case (accepted_request)
        1'b1: accepted_known = 1'b1;
        default: begin end
      endcase
    end
    assign preview_active = preview_match && accepted_known;
  end else begin : g_no_preview_active
    assign preview_active = 1'b0;
  end
  // 队首位置直接选择元数据，较晚的处理资格只控制状态更新。
  // 空队列只有预读请求可以被处理，此时元数据来自正式输入。
  always_comb begin
    processing_request = work_request;
    if ((DEMAND_DEPTH > 1 && p_preview_request) ? i_request_empty : preview_active) begin
      processing_request.epoch = incoming_request.epoch;
      processing_request.rank = incoming_request.rank;
      processing_request.progress = incoming_request.progress;
      processing_request.geometry = incoming_request.geometry;
      processing_request.event_first = incoming_request.event_first;
    end
  end
  // 各个队列位置先比较字地址，最后根据队列状态选择一位结果。
  assign lookup_head_matches = {request_queue[request_head].address[31:2] == work_request.address[31:2],
                                request_queue[request_head].address[31:2] == demand_addr[31:2]};
  assign lookup_next_work_match =
      request_queue[DQ_AW'(request_head + DQ_AW'(1))].address[31:2] == work_request.address[31:2];
  // 两种输入地址并行比较，读取来源仅选择已经形成的单比特结果。
  logic [1:0] lookup_input_matches_parallel;
  logic [1:0][1:0][9:0] lookup_word_group_matches;
  for (genvar word_group = 0; word_group < 10; word_group++) begin : g_input_word_group
    localparam int p_low = 2 + word_group*3;
    assign lookup_word_group_matches[0][0][word_group] =
        incoming_request.address[p_low+:3] == demand_addr[p_low+:3];
    assign lookup_word_group_matches[0][1][word_group] =
        incoming_request.address[p_low+:3] == work_request.address[p_low+:3];
    assign lookup_word_group_matches[1][0][word_group] =
        preview_request.address[p_low+:3] == demand_addr[p_low+:3];
    assign lookup_word_group_matches[1][1][word_group] =
        preview_request.address[p_low+:3] == work_request.address[p_low+:3];
  end
  assign lookup_preview_matches = {&lookup_word_group_matches[1][1], &lookup_word_group_matches[1][0]};
  assign lookup_request_matches = {&lookup_word_group_matches[0][1], &lookup_word_group_matches[0][0]};
  onehot_mux #(.p_choices(2), .p_width(2)) u_input_word_match (
    .i_select({preview_source_select, !preview_source_select}),
    .i_data({lookup_preview_matches, lookup_request_matches}),
    .o_data(lookup_input_matches_parallel)
  );
  always_comb begin
    lookup_input_matches = lookup_input_matches_parallel;
    case (preview_source_select)
      1'b0, 1'b1: begin end
      default: lookup_input_matches =
          {lookup_input_request.address[31:2] == work_request.address[31:2],
           lookup_input_request.address[31:2] == demand_addr[31:2]};
    endcase
  end
  assign lookup_idle_demand_match = i_request_empty ? lookup_input_matches[0] : lookup_head_matches[0];
  assign lookup_idle_set_match =
      (bypass_q ? demand_fill_set : demand_set) == lookup_read_request.set_index;
  assign lookup_pop_work_match = (i_request_empty && lookup_input_matches[1]) ||
      (i_request_one && ((lookup_input_valid && lookup_input_matches[1]) ||
                                     (!lookup_input_valid && lookup_head_matches[1]))) ||
      (i_request_many && lookup_next_work_match);
  assign work_word_matches_next = fg_state != FG_MISS || lookup_idle_demand_match;
  assign work_snapshot_matches_next = fg_state != FG_MISS ||
      (lookup_idle_demand_match && lookup_idle_set_match);
  assign response_snapshot_ready = work_snapshot_matches_next && lookup_read_request.in_range;
  assign demand_word_matches_next = fg_state == FG_MISS ?
      (!req_fire || demand_addr[31:2] == work_request.address[31:2]) :
      (req_fire ? lookup_pop_work_match : lookup_idle_demand_match);
  // 单项队列在原查询边沿保存地址、范围边界和来源状态。
  // 范围、字地址与组号比较使用同拍字段，命中控制保持原有响应周期。
  if (DEMAND_DEPTH == 1) begin : g_direct_snapshot_fields
    logic [SI-1:0] expected_set;
    assign expected_set = bypass_q ? demand_fill_set : demand_set;
    conv_cache_snapshot_fields #(.p_set_width(SI), .p_capture_range(1'b1)) u_fields (
      .clk(clk), .i_request(lookup_read_request),
      .i_fg_state(fg_state), .i_request_count(request_count),
      .i_req_fire(req_fire), .i_lookup_input_valid(lookup_input_valid),
      .i_preview_source_select(preview_source_select),
      .i_work_word(work_request.address[31:2]), .i_demand_word(demand_addr[31:2]),
      .i_expected_set(expected_set), .i_base(base_q), .i_end(end_q),
      .i_request_range(incoming_request.in_range),
      .i_head_range(request_queue[request_head].in_range),
`ifndef SYNTHESIS
      .i_reference({response_snapshot_ready, work_snapshot_matches_next,
          work_word_matches_next, demand_word_matches_next, lookup_read_request.in_range}),
`endif
      .o_request(work_request), .o_work_word_matches(work_word_matches_q),
      .o_work_snapshot_matches(work_snapshot_matches_q),
      .o_demand_word_matches(demand_word_matches_q),
      .o_response_snapshot_ready(direct_response_snapshot_ready)
    );
  end else begin : g_queued_snapshot_fields
    always_ff @(posedge clk) begin
      work_request <= lookup_read_request;
      work_word_matches_q <= work_word_matches_next;
      work_snapshot_matches_q <= work_snapshot_matches_next;
      demand_word_matches_q <= demand_word_matches_next;
    end
    assign direct_response_snapshot_ready = 1'b0;
  end
  assign work_range = work_request.in_range;
  assign work_valid=!i_request_empty || preview_active;
  logic work_capacity_ready, work_snapshot_ready;
  // 工作请求的容量和快照资格独立计算，旁路只参与单比特选择。
  assign work_capacity_ready = configured && !clearing &&
      i_response_has_space &&
      (fg_state != FG_MISS);
  always_comb begin
    work_snapshot_ready = bypass_q || (lookup_snapshot_valid && work_snapshot_matches_q);
`ifndef SYNTHESIS
    if ((^bypass_q) === 1'bx)
      work_snapshot_ready = bypass_q || work_lookup_ready;
`endif
  end
  assign work_ready = work_capacity_ready && work_snapshot_ready;
  logic work_fire_parallel;
  conv_cache_request_qualification u_request_qualification (
    .i_available(work_valid && work_capacity_ready), .i_bypass(bypass_q),
    .i_snapshot_valid(lookup_snapshot_valid), .i_snapshot_match(work_snapshot_matches_q),
    .o_fire(work_fire_parallel)
  );
  if (DEMAND_DEPTH > 1 && p_preview_request) begin : g_parallel_preview_fire
    logic preview_capacity_ready;
    logic queued_capacity_ready;
    // 保存请求与预读请求独立形成容量资格，地址匹配只参与最终归并。
    assign preview_capacity_ready = g_queued_preview_active.accepted_known && work_ready;
    assign queued_capacity_ready = !i_request_empty && work_ready;
    assign req_fire = queued_capacity_ready ||
        (g_queued_preview_active.preview_match && preview_capacity_ready);
  end else begin : g_regular_request_fire
    always_comb begin
      req_fire = work_fire_parallel;
`ifndef SYNTHESIS
      if ((^bypass_q) === 1'bx) req_fire = work_valid && work_ready;
`endif
    end
  end
  if (DEMAND_DEPTH > 1 && p_preview_request) begin : g_queued_read_event
    logic parallel_queued_fire;
    // 只有已经入队的请求才改变下一项读取位置，预读直接处理不参与读取地址反馈。
    conv_cache_request_qualification u_fire (
      .i_available(!i_request_empty && work_capacity_ready), .i_bypass(bypass_q),
      .i_snapshot_valid(lookup_snapshot_valid), .i_snapshot_match(work_snapshot_matches_q),
      .o_fire(parallel_queued_fire)
    );
    always_comb begin
      queued_read_fire = parallel_queued_fire;
`ifndef SYNTHESIS
      if ((^bypass_q) === 1'bx) queued_read_fire = request_count != 0 && work_ready;
`endif
    end
  end else begin : g_shared_read_event
    assign queued_read_fire = req_fire;
  end
  assign request_push=accepted_request && !(preview_active && req_fire);
  assign request_pop=!i_request_empty && req_fire;
  // 为切断块 RAM 经组合选择直出 o_rsp_data 到后端 DMA 寄存器的跨模块关键路径，
  // DEMAND_DEPTH > 1 时统一经 response_queue 寄存输出（仍保持 1 字/拍流水吞吐）。
  assign read_result_capture = 1'b0;
  assign read_result_valid = 1'b0;
  assign read_result_way = '0;
  // 标签与请求字段共用原查询边沿，返回控制读取保存后的比较结果。
  // 工作地址与缺失地址分别匹配同拍标签，并独立形成命中资格。
  if (DEMAND_DEPTH > 1) begin : g_registered_tag_compare
    // 返回队列提供寄存边界，标签先同步读取，再与同拍保存的请求地址比较。
    for (genvar hit_way = 0; hit_way < WAYS; hit_way++) begin : g_way
      logic work_tag_matches, demand_tag_matches;
      conv_cache_snapshot_equal #(.p_width(32-LB)) u_work_tag (
        .i_a(lookup_tag[hit_way][31:LB]), .i_b(work_request.address[31:LB]),
        .o_equal(work_tag_matches)
      );
      conv_cache_snapshot_equal #(.p_width(32-LB)) u_demand_tag (
        .i_a(lookup_tag[hit_way][31:LB]), .i_b(demand_addr[31:LB]),
        .o_equal(demand_tag_matches)
      );
      assign work_tag_hits[hit_way] = valid_lookup[hit_way] && work_tag_matches;
      assign demand_tag_hits[hit_way] = valid_lookup[hit_way] && demand_tag_matches;
    end
  end else begin : g_direct_tag_compare
    logic cache_active_q;
    // 配置接收与最后一组清除在原时钟边沿保存运行状态。
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) cache_active_q <= 1'b0;
      else if (cfg_valid && cfg_ready) cache_active_q <= 1'b0;
      else begin
        cache_active_q <= configured && !clearing;
        if (clearing && clear_set == SI'(SETS-1)) cache_active_q <= configured;
      end
    end
    // 单个在途请求与标签在同一读取边沿保存，地址比较使用更新后的请求描述。
    for (genvar hit_way = 0; hit_way < WAYS; hit_way++) begin : g_lookup_tag
      logic lookup_forwarded_valid_q;
      logic work_saved_tag_matches, demand_saved_tag_matches;
      always_ff @(posedge clk) lookup_forwarded_valid_q <= lookup_valid_next[hit_way];
      // 完整标签匹配独立归并，替换状态和响应选择使用已完成的一位结果。
      conv_cache_snapshot_equal #(.p_width(32-LB)) u_work_tag (
        .i_a(lookup_tag[hit_way][31:LB]), .i_b(work_request.address[31:LB]),
        .o_equal(work_saved_tag_matches)
      );
      conv_cache_snapshot_equal #(.p_width(32-LB)) u_demand_tag (
        .i_a(lookup_tag[hit_way][31:LB]), .i_b(demand_addr[31:LB]),
        .o_equal(demand_saved_tag_matches)
      );
      conv_cache_tag_qualification u_work_qualification (
        .i_cache_active(cache_active_q), .i_valid(lookup_forwarded_valid_q),
        .i_tag_match(work_saved_tag_matches), .i_fill_active(g_saved_fill_match.fill_active_q),
        .i_fill_selected(fill_way == WI'(hit_way)),
        .i_fill_set_match(g_saved_fill_match.lookup_fill_set_match_q), .o_hit(work_tag_hits[hit_way])
      );
      conv_cache_tag_qualification u_demand_qualification (
        .i_cache_active(cache_active_q), .i_valid(lookup_forwarded_valid_q),
        .i_tag_match(demand_saved_tag_matches), .i_fill_active(g_saved_fill_match.fill_active_q),
        .i_fill_selected(fill_way == WI'(hit_way)),
        .i_fill_set_match(g_saved_fill_match.lookup_fill_set_match_q), .o_hit(demand_tag_hits[hit_way])
      );
    end
  end
  if (DEMAND_DEPTH == 1) begin : g_direct_response_lookup
    logic [READ_WIDTH-1:0] fast_hit_data;
    always_comb begin
      // 有效命中至少包含一路，较高路号继续保持优先选择。
      fast_hit_data = speculative_data[0];
      for (int hit_way = 1; hit_way < WAYS; hit_way++) begin
        if (work_tag_hits[hit_way]) begin
          fast_hit_data = speculative_data[hit_way];
        end
      end
    end
    logic [1:0] fast_response_conditions;
    logic response_snapshot_ready_q;
    // 范围与字匹配由同拍保存的原始字段形成，有效位独立控制响应资格。
    assign response_snapshot_ready_q = direct_response_snapshot_ready;
    // 请求、快照和命中状态并行合并，运行与填充状态使用独立保存的资格位。
    assign fast_response_conditions[0] = i_fg_is_idle && !bypass_q &&
        work_valid && i_response_has_space;
    assign fast_response_conditions[1] = lookup_snapshot_valid && response_snapshot_ready_q;
    assign regular_fast_hit_response = (&fast_response_conditions) && (|work_tag_hits);
    // 空闲阶段的有效响应使用命中数据，数据选择与命中接收资格并行。
    assign core_rsp_data=fg_state == FG_IDLE ? fast_hit_data :
                         response_error ? '0 : ram_rdata;
  end else begin : g_queued_response_lookup
    logic fast_control_ready, fast_snapshot_ready;
    // 队列容量、快照资格与数据命中并行检查，共用原有返回寄存边沿。
    assign fast_control_ready = i_fg_is_idle && configured && !clearing &&
        work_valid && i_response_has_space;
    assign fast_snapshot_ready = lookup_snapshot_valid && work_snapshot_matches_q;
    always_comb begin
      regular_fast_hit_response = fast_control_ready && fast_snapshot_ready &&
          work_range && !bypass_q && (|work_tag_hits);
`ifndef SYNTHESIS
      // 控制状态含未知值时，按完整查询条件计算四态结果。
      if ((^{fg_state, bypass_q}) === 1'bx)
        regular_fast_hit_response = fg_state == FG_IDLE && req_fire && lookup_range && lookup_hit;
`endif
    end
    assign core_rsp_data = fast_hit_response ? speculative_data[lookup_way] :
                           response_error ? '0 : ram_rdata;
  end
  assign fast_hit_response = read_result_valid || regular_fast_hit_response;
  assign core_rsp_valid=fg_state==FG_RESP || fast_hit_response;
  assign core_rsp_error = fast_hit_response ? 1'b0 : response_error;
  assign core_rsp_ready=i_response_has_space ||
                        (!i_response_empty && rsp_ready);
  always_comb begin
    read_result_consumed = 1'b0;
    case (read_result_valid && rsp_ready)
      1'b1: read_result_consumed = 1'b1;
      default: begin end
    endcase
  end
  if (DEMAND_DEPTH > 1) begin : g_registered_response
    // 响应数据与有效位统一来自已寄存的响应队列，彻底隔离块 RAM 读出到下游格式化的组合路径。
    assign rsp_valid = !i_response_empty;
    assign rsp_data = saved_response_data;
    assign rsp_error = saved_response_error;
    assign rsp_success = !i_response_empty && !saved_response_error;
    assign rsp_failure = !i_response_empty && saved_response_error;
    assign response_push = core_rsp_valid && core_rsp_ready;
  end else begin : g_single_response
    // 单个在途名额保持同步读出后的直接返回，以维持每周期一个字的吞吐率。
    conv_cache_snapshot_response #(.p_ways(WAYS)) u_valid (
      .i_saved_valid(response_count != 0 || fg_state == FG_RESP),
      .i_control_ready(g_direct_response_lookup.fast_response_conditions[0] && lookup_snapshot_valid),
      .i_snapshot_match(work_snapshot_matches_q), .i_range(work_range),
      .i_hits(work_tag_hits), .o_valid(rsp_valid)
    );
    logic [WAYS-1:0][READ_WIDTH-1:0] response_data_by_way;
    // 各路分别准备队列、命中和普通响应数据，较晚的命中位只选择完整结果。
    for (genvar response_way = 0; response_way < WAYS; response_way++) begin : g_response_way
      assign response_data_by_way[response_way] = response_count != 0 ?
          saved_response_data :
          (fg_state == FG_IDLE ? speculative_data[response_way] :
           (response_error ? '0 : ram_rdata));
    end
    conv_cache_response_data_select #(.p_ways(WAYS), .p_width(READ_WIDTH)) u_data (
      .i_hits(work_tag_hits), .i_data(response_data_by_way), .o_data(rsp_data)
    );
    assign rsp_error = response_count != 0 ? saved_response_error : core_rsp_error;
    assign response_push = core_rsp_valid && core_rsp_ready && (response_count != 0 || !rsp_ready);
    logic saved_success, parallel_success;
    assign saved_success = (response_count != 0 && !saved_response_error) ||
        (response_count == 0 && fg_state == FG_RESP && !response_error);
    conv_cache_snapshot_response #(.p_ways(WAYS)) u_success (
      .i_saved_valid(saved_success),
      .i_control_ready(g_direct_response_lookup.fast_response_conditions[0] && lookup_snapshot_valid),
      .i_snapshot_match(work_snapshot_matches_q), .i_range(work_range),
      .i_hits(work_tag_hits), .o_valid(parallel_success)
    );
    // 命中、已保存响应和普通响应并行形成传输资格，错误选择独立于命中有效。
    always_comb begin
      rsp_success = parallel_success;
      rsp_failure = (response_count != 0 && saved_response_error) ||
          (response_count == 0 && fg_state == FG_RESP && response_error);
    end
  end
  assign response_pop=!i_response_empty && rsp_ready;

  assign lookup_addr = fg_state==FG_MISS ? demand_addr : work_request.address;
  assign lookup_set = bypass_q ? demand_fill_set :
      (fg_state==FG_MISS ? demand_set : work_request.set_index);
  assign lookup_range = fg_state == FG_MISS ? demand_range : work_range;

  if (DEMAND_DEPTH == 1) begin : g_direct_read_source
    logic read_input;
    logic [2:0] source_select;
    logic [2:0][$bits(demand_t)-1:0] source_data;
    demand_t parallel_request;
    assign read_input = i_request_empty ||
        (fg_state != FG_MISS && req_fire && lookup_input_valid);
    assign source_select = {read_input && preview_source_select,
        read_input && !preview_source_select, !read_input};
    assign source_data = {preview_request, incoming_request, request_queue[request_head]};
    onehot_mux #(.p_choices(3), .p_width($bits(demand_t))) u_source (
      .i_select(source_select), .i_data(source_data), .o_data(parallel_request)
    );
    always_comb begin
      lookup_read_request = parallel_request;
`ifndef SYNTHESIS
      if ((^{fg_state, req_fire, lookup_input_valid, request_count,
             preview_source_select, source_data}) === 1'bx) begin
        lookup_read_request = request_count == 0 ? lookup_input_request : request_queue[request_head];
        if (fg_state != FG_MISS && req_fire && request_count != 0 && lookup_input_valid)
          lookup_read_request = lookup_input_request;
      end
`endif
    end
  end else begin : g_queued_read_source
    always_comb begin
      lookup_read_request = i_request_empty ? lookup_input_request : request_queue[request_head];
      if (fg_state != FG_MISS && queued_read_fire && !i_request_empty) begin
        if (i_request_many)
          lookup_read_request = request_queue[DQ_AW'(request_head + DQ_AW'(1))];
        else if (lookup_input_valid)
          lookup_read_request = lookup_input_request;
      end
    end
  end
  always_comb begin
    lookup_read_set = fg_state==FG_MISS ? lookup_set :
        lookup_read_request.set_index;
    lookup_read_word = fg_state==FG_MISS ? demand_addr[31:2] : lookup_read_request.address[31:2];
  end
  logic [3:0][31:2] lookup_candidate_word;
  logic [3:0] lookup_candidate_fill_match, lookup_candidate_conflict;
  logic lookup_fill_match, lookup_snapshot_good;
  // 四个位置独立读取有效位，出队状态只选择已经形成的单比特结果。
  assign lookup_candidate_set[0] = request_queue[request_head].set_index;
  assign lookup_candidate_set[1] = request_queue[DQ_AW'(request_head + DQ_AW'(1))].set_index;
  assign lookup_candidate_set[2] = lookup_input_request.set_index;
  assign lookup_candidate_set[3] = bypass_q ? demand_fill_set : demand_set;
  assign lookup_input_set = {preview_request.set_index, incoming_request.set_index};
  assign lookup_candidate_word[0] = request_queue[request_head].address[31:2];
  assign lookup_candidate_word[1] = request_queue[DQ_AW'(request_head + DQ_AW'(1))].address[31:2];
  assign lookup_candidate_word[2] = lookup_input_request.address[31:2];
  assign lookup_candidate_word[3] = demand_addr[31:2];
  always_comb begin
    lookup_candidate_select = i_request_empty ? 2'd2 : 2'd0;
    if (fg_state != FG_MISS && queued_read_fire && !i_request_empty) begin
      if (i_request_many) lookup_candidate_select = 2'd1;
      else if (lookup_input_valid) lookup_candidate_select = 2'd2;
    end
    if (fg_state == FG_MISS) lookup_candidate_select = 2'd3;
  end
  // 保存后的填充组号和查询组号直接比较，保持各自的更新和暂停条件。
  if (DEMAND_DEPTH == 1) begin : g_saved_fill_match
    logic lookup_fill_set_match_q, fill_active_q, next_fill_active;
    always_ff @(posedge clk) fill_active_q <= next_fill_active;
    // 填充活动状态独立保存，最后数据拍与下一填充可以同时发生。
    always_comb begin
      next_fill_active = fill_state != F_IDLE;
      if (!rst_n) next_fill_active = 1'b0;
      else if (cfg_valid && cfg_ready) begin
      end else begin
        if (select_launch || bypass_launch) next_fill_active = 1'b1;
        if (fill_state == F_DATA && span_rsp_valid && span_rsp_ready && span_last)
          next_fill_active = select_launch;
      end
    end
    assign lookup_fill_set_match_q = lookup_saved_fill_set_match;
  end
  logic demand_snapshot_set_match_q, fill_snapshot_set_match_q;
  logic demand_snapshot_set_match, fill_snapshot_set_match;
  logic parallel_demand_lookup_ready;
  // 快照组号与需求/旁路填充组号的相等判定已在快照采样边沿寄存，消除关键路径比较级数。
  assign demand_snapshot_set_match = demand_snapshot_set_match_q;
  assign fill_snapshot_set_match = fill_snapshot_set_match_q;

  // 两种请求分别匹配已有快照，队首出队直接使用工作请求的匹配结果。
  conv_cache_work_lookup u_work_lookup (
    .i_valid(lookup_snapshot_valid), .i_bypass(bypass_q),
    .i_set_match(fill_snapshot_set_match_q),
    .i_word_match(work_word_matches_q), .i_snapshot_match(work_snapshot_matches_q),
    .o_ready(work_lookup_ready)
  );
  conv_cache_demand_lookup u_demand_lookup (
    .i_valid(lookup_snapshot_valid), .i_word_match(demand_word_matches_q),
    .i_bypass(bypass_q), .i_demand_set_match(demand_snapshot_set_match),
    .i_fill_set_match(fill_snapshot_set_match), .o_ready(parallel_demand_lookup_ready)
  );
  // 旁路选择含未知值时保留先选择组号再比较的四态结果。
  always_comb begin
    case (bypass_q)
      1'b0, 1'b1: demand_lookup_ready = parallel_demand_lookup_ready;
      default: demand_lookup_ready = lookup_snapshot_valid && demand_word_matches_q &&
          (lookup_snapshot_set == (bypass_q ? demand_fill_set : demand_set));
    endcase
  end
  assign lookup_ready = fg_state == FG_MISS ? demand_lookup_ready : work_lookup_ready;

  conv_cache_lookup_hit #(.p_ways(WAYS)) u_lookup_hit (
    .i_bypass(bypass_q), .i_miss(fg_state == FG_MISS), .i_filled(demand_filled),
    .i_demand_ready(demand_lookup_ready), .i_work_ready(work_lookup_ready),
    .i_demand_hits(demand_tag_hits), .i_work_hits(work_tag_hits), .o_hit(regular_lookup_hit)
  );
  assign lookup_hit = read_result_valid || regular_lookup_hit;
  always_comb begin
    lookup_way = '0;
    for (int way = 0; way < WAYS; way++)
      if (lookup_ready && (fg_state == FG_MISS ? demand_tag_hits[way] : work_tag_hits[way]))
        lookup_way = WI'(way);
    if (bypass_q) lookup_way = demand_fill_way;
    if (read_result_valid) lookup_way = read_result_way;
  end


  for (genvar source_index = 0; source_index < 2; source_index++) begin : g_input_conflict
    logic [31:2] source_word;
    logic [WAY_AW-1:0] source_address;
    assign source_word = source_index == 0 ? incoming_request.address[31:2] : preview_request.address[31:2];
    assign source_address = WAY_AW'((32'(lookup_input_set[source_index]) * (LINE_BYTES/4)) +
        (32'(source_word) & (LINE_BYTES/4-1)));
    assign input_conflict_results[source_index][0] =
        (source_address >> RAM_BANK_SHIFT) == (fill_word_address >> RAM_BANK_SHIFT);
    assign input_conflict_results[source_index][1] = lookup_input_set[source_index] == fill_set;
  end
  onehot_mux #(.p_choices(2), .p_width(2)) u_input_conflict (
    .i_select({preview_source_select, !preview_source_select}),
    .i_data(input_conflict_results), .o_data(selected_input_conflict)
  );
  // 四个读取位置独立检查填充冲突，请求出队只选择单比特比较结果。
  // 原始地址仍驱动存储器端口，冲突状态与地址采用相同的位置选择。
  for (genvar candidate = 0; candidate < 4; candidate++) begin : g_lookup_conflict
    logic [WAY_AW-1:0] candidate_address;
    assign candidate_address = WAY_AW'((32'(lookup_candidate_set[candidate]) * (LINE_BYTES/4)) +
        (32'(lookup_candidate_word[candidate]) & (LINE_BYTES/4-1)));
    if (candidate == 2) begin : g_input
      // 输入来源仅选择已经计算完成的冲突和填充组号匹配结果。
      always_comb begin
        {lookup_candidate_fill_match[candidate], lookup_candidate_conflict[candidate]} =
            selected_input_conflict;
        case (preview_source_select)
          1'b0, 1'b1: begin end
          default: begin
            lookup_candidate_conflict[candidate] =
                (candidate_address >> RAM_BANK_SHIFT) == (fill_word_address >> RAM_BANK_SHIFT);
            lookup_candidate_fill_match[candidate] = lookup_candidate_set[candidate] == fill_set;
          end
        endcase
      end
    end else begin : g_stored
      assign lookup_candidate_conflict[candidate] =
          (candidate_address >> RAM_BANK_SHIFT) == (fill_word_address >> RAM_BANK_SHIFT);
      assign lookup_candidate_fill_match[candidate] = lookup_candidate_set[candidate] == fill_set;
    end
  end
  always_comb begin
    lookup_fill_match = lookup_candidate_fill_match[lookup_candidate_select];

  end
  if (DEMAND_DEPTH == 1 && WB >= RAM_BANK_SHIFT) begin : g_direct_lookup_qualification
    logic read_input;
    logic [3:0] source_select, source_set_matches, source_word_matches;
    logic [2:0][1:0] stored_results;
    logic [1:0] stored_selected;
    logic parallel_conflict, parallel_snapshot_good;
    logic metadata_write;

    // 正式输入、队首和缺失请求先完成资格；预读结果只参与最终单比特归并。
    assign read_input = request_count == 0 || (req_fire && lookup_input_valid);
    assign source_select[0] = fg_state != FG_MISS && !read_input;
    assign source_select[1] = fg_state != FG_MISS && read_input && !preview_source_select;
    assign source_select[2] = fg_state == FG_MISS;
    assign source_select[3] = fg_state != FG_MISS && read_input && preview_source_select;
    assign source_set_matches[0] = lookup_candidate_set[0] == fill_set;
    assign source_set_matches[2] = lookup_candidate_set[3] == fill_set;
    conv_cache_input_set_match #(.p_set_width(SI), .p_line_shift(LB)) u_formal_set (
      .i_address(req_addr), .i_index(req_window_index),
      .i_indexed(windowed_q && req_window_index_valid), .i_fill_set(fill_set),
      .o_match(source_set_matches[1])
    );
    conv_cache_input_set_match #(.p_set_width(SI), .p_line_shift(LB)) u_preview_set (
      .i_address(preview_addr), .i_index(preview_index),
      .i_indexed(windowed_q && preview_index_valid), .i_fill_set(fill_set),
      .o_match(source_set_matches[3])
    );
    if (WB > RAM_BANK_SHIFT) begin : g_word_offset
      assign source_word_matches[0] = lookup_candidate_word[0][LB-1:RAM_BANK_SHIFT+2] ==
          span_addr[LB-1:RAM_BANK_SHIFT+2];
      assign source_word_matches[1] = req_addr[LB-1:RAM_BANK_SHIFT+2] ==
          span_addr[LB-1:RAM_BANK_SHIFT+2];
      assign source_word_matches[2] = demand_addr[LB-1:RAM_BANK_SHIFT+2] ==
          span_addr[LB-1:RAM_BANK_SHIFT+2];
      assign source_word_matches[3] = preview_addr[LB-1:RAM_BANK_SHIFT+2] ==
          span_addr[LB-1:RAM_BANK_SHIFT+2];
    end else begin : g_complete_line
      assign source_word_matches = '1;
    end
    assign metadata_write = metadata_enable && metadata_fill_good;
    for (genvar source_index = 0; source_index < 3; source_index++) begin : g_stored
      assign stored_results[source_index][0] = ram_wen &&
          source_set_matches[source_index] && source_word_matches[source_index];
      assign stored_results[source_index][1] =
          !(source_set_matches[source_index] &&
            (metadata_write || (ram_wen && source_word_matches[source_index])));
    end
    onehot_mux #(.p_choices(3), .p_width(2)) u_stored (
      .i_select(source_select[2:0]), .i_data(stored_results), .o_data(stored_selected)
    );
    conv_cache_lookup_qualification u_preview_qualification (
      .i_stored_conflict(stored_selected[0]), .i_stored_valid(stored_selected[1]),
      .i_preview_selected(source_select[3]), .i_preview_set_match(source_set_matches[3]),
      .i_preview_word_match(source_word_matches[3]), .i_data_write(ram_wen),
      .i_metadata_write(metadata_write), .o_conflict(parallel_conflict),
      .o_valid(parallel_snapshot_good)
    );
    always_comb begin
      spec_read_conflict = parallel_conflict;
      lookup_snapshot_good = parallel_snapshot_good;
    end
  end else begin : g_queued_lookup_qualification
    logic [3:0][1:0] candidate_result;
    logic read_select_i_miss, read_select_i_empty, read_select_i_many;
    logic read_select_i_fire, read_select_i_input_valid;
    logic [3:0][1:0] read_select_i_result;
    logic [1:0] read_select_o_result;
    // 仅将候选组号冲突位与填充匹配位送入选择树，ram_wen 与 metadata_fill_good 在末级单级合并。
    for (genvar candidate=0; candidate<4; candidate++) begin : g_result
      if (candidate == 2 && DEMAND_DEPTH > 1 && p_preview_request) begin : g_formal
        assign candidate_result[candidate][0] = input_conflict_results[0][0];
        assign candidate_result[candidate][1] = input_conflict_results[0][1];
      end else begin : g_regular
        assign candidate_result[candidate][0] = lookup_candidate_conflict[candidate];
        assign candidate_result[candidate][1] = lookup_candidate_fill_match[candidate];
      end
    end
    assign read_select_i_miss = fg_state == FG_MISS;
    assign read_select_i_empty = i_request_empty;
    assign read_select_i_many = i_request_many;
    assign read_select_i_fire = queued_read_fire;
    assign read_select_i_input_valid = lookup_input_valid;
    assign read_select_i_result = candidate_result;
    conv_cache_queued_read_select u_read_select (
      .i_miss(read_select_i_miss), .i_empty(read_select_i_empty),
      .i_many(read_select_i_many), .i_fire(read_select_i_fire),
      .i_input_valid(read_select_i_input_valid), .i_result(read_select_i_result),
      .o_result(read_select_o_result)
    );
    logic [1:0] selected_raw_flags;
    if (DEMAND_DEPTH > 1 && p_preview_request) begin : g_preview_result
      logic read_uses_input;
      assign read_uses_input = !read_select_i_miss &&
          (read_select_i_empty ||
           (read_select_i_fire && !read_select_i_many && read_select_i_input_valid));
      assign selected_raw_flags = read_uses_input && preview_source_select ?
          input_conflict_results[1] : read_select_o_result;
    end else begin : g_regular_result
      assign selected_raw_flags = read_select_o_result;
    end
    always_comb begin
      spec_read_conflict = ram_wen && selected_raw_flags[0];
      lookup_snapshot_good = !(ram_wen && (selected_raw_flags[0] || selected_raw_flags[1]));
    end
  end

  // 四个候选组号并行与需求/工作/当前及下一填充组号比较，避免选择后再做组号比较。
  logic [3:0] cand_eq_work;
  logic [3:0] cand_eq_fill;
  logic [3:0] cand_eq_next_fill;
  logic [3:0] cand_eq_dfill;
  logic [3:0] cand_eq_demand;
  wire [SI-1:0] select_fill_set = bypass_q ? SI'(0) : i_select_set;
  for (genvar cand_idx = 0; cand_idx < 4; cand_idx++) begin : g_snap_set_eq
    assign cand_eq_demand[cand_idx]    = (lookup_candidate_set[cand_idx] == demand_set);
    assign cand_eq_work[cand_idx]      = (lookup_candidate_set[cand_idx] == work_request.set_index);
    assign cand_eq_fill[cand_idx]      = (lookup_candidate_set[cand_idx] == fill_set);
    assign cand_eq_next_fill[cand_idx] = (lookup_candidate_set[cand_idx] == select_fill_set);
    assign cand_eq_dfill[cand_idx]     = (lookup_candidate_set[cand_idx] == demand_fill_set);
  end
  logic lookup_fill_set_match_reg;
  // 快照内容在时钟边沿保存，由 lookup_snapshot_valid 负责复位和配置清空门控，省去多余同步清零级数。
  always_ff @(posedge clk) begin
    lookup_snapshot_set <= lookup_read_set;
    demand_snapshot_set_match_q <= (fg_state == FG_MISS) ?
        1'b1 : cand_eq_work[lookup_candidate_select];
    fill_snapshot_set_match_q <= (metadata_fill_good && bypass_q) ?
        cand_eq_fill[lookup_candidate_select] : cand_eq_dfill[lookup_candidate_select];
    lookup_fill_set_match_reg <= i_fill_is_idle ?
        cand_eq_next_fill[lookup_candidate_select] : cand_eq_fill[lookup_candidate_select];
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lookup_snapshot_valid <= 1'b0;
    end else if (cfg_valid && cfg_ready) begin
      lookup_snapshot_valid <= 1'b0;
    end else begin
      lookup_snapshot_valid <= lookup_snapshot_good;
    end
  end

  assign lookup_saved_fill_set_match = lookup_fill_set_match_reg;

endmodule

`default_nettype wire
