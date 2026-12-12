// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 模块名称：conv_cache_metadata_way
// 模块功能：单路缓存元数据子模块，维护有效位、标签、时间片（epoch）与替换优先级表，
//   支持多端口并行查询、预取去重与同拍写入前递。
// 时钟与复位：单时钟域 `clk` 上升沿触发，低有效异步复位 `rst_n`。
// 关键时序优化：
//   1. 复用父模块预寄存的组号匹配标志与 `cache_active_q`，移除冗余 `i_metadata_enable` 写使能门控；
//   2. 扁平化细粒度组合包装层，缩短有效位前递与替换候选判定的组合逻辑级数。
module conv_cache_metadata_way #(
  parameter int p_sets = 32,
  parameter int p_demand_depth = 4,
  parameter bit p_preview_request = 1'b0,
  parameter int p_set_width = $clog2(p_sets),
  parameter int p_line_shift = 4,
  parameter int p_epoch_width = 17 - p_line_shift
) (
  input wire logic clk /* 工作时钟 */, rst_n /* 低有效复位 */ , // 工作时钟；低有效复位
  input wire logic i_cfg_accept /* 本周期接收配置 */, i_configured /* 配置已完成 */, i_clearing /* 正在清除缓存有效位 */, i_bypass /* 启用缓存旁路 */, i_windowed /* 采用窗口索引 */ , // 本周期接收配置；配置已完成；正在清除缓存有效位；启用缓存旁路；采用窗口索引
  input wire logic i_metadata_enable /* 允许更新元数据 */, i_metadata_fill /* 填充元数据更新事件 */, i_metadata_fill_good /* 填充完成且数据有效 */, i_metadata_hit /* 命中元数据更新事件 */ , // 允许更新元数据；填充元数据更新事件；填充完成且数据有效；命中元数据更新事件
  input wire logic i_fill_active /* 填充传输正在进行 */, i_fill_selected /* 当前缓存路承担填充 */, i_hit_selected /* 当前缓存路被命中选择 */ , // 填充传输正在进行；当前缓存路承担填充；当前缓存路被命中选择
  input wire logic [p_set_width-1:0] i_clear_set /* 待清除缓存组号 */, i_fill_set /* 填充缓存组号 */, i_lookup_set /* 当前查询缓存组号 */, i_candidate_set /* 替换候选缓存组号 */ , // 待清除缓存组号；填充缓存组号；当前查询缓存组号；替换候选缓存组号
  input wire logic [5:0][p_set_width-1:0] i_read_set, // 各读取端口的缓存组号
  input wire logic [1:0][p_set_width-1:0] i_offer_tag_set, // 当前与下一预取候选的标签读取组号
  input wire logic [p_set_width-1:0] i_lookup_snapshot_set, // 已保存查询组号
  input wire logic [3:0][p_set_width-1:0] i_lookup_candidate_set, // 队首、下一项、输入和缺失请求的组号
  input wire logic [1:0][p_set_width-1:0] i_lookup_input_set, // 正式输入与预读输入的组号
  input wire logic [1:0] i_lookup_candidate_select, // 查询候选来源编号
  input wire logic i_lookup_preview_selected, // 当前输入读取选择预读来源
  input wire logic i_lookup_saved_fill_match, // 已保存查询组号与填充组号相同
  input wire logic [31:p_line_shift] i_fill_tag /* 填充标签 */, i_hint_tag /* 提示查询标签 */ , // 填充标签；提示查询标签
  input wire logic [p_epoch_width-1:0] i_fill_epoch /* 填充窗口代次 */, i_hit_epoch /* 命中窗口代次 */ , // 填充窗口代次；命中窗口代次
  input wire logic [31:0] i_fill_rank /* 填充替换顺序 */, i_hit_rank /* 命中替换顺序 */, i_hint_rank /* 提示替换顺序 */ , // 填充替换顺序；命中替换顺序；提示替换顺序
  input wire logic i_hint_resolved /* 提示查询已完成 */, i_hint_valid /* 下一次使用提示有效 */, i_select_stage_valid /* 替换选择阶段有效 */ , // 提示查询已完成；下一次使用提示有效；替换选择阶段有效
`ifndef SYNTHESIS
  input wire logic i_lookup_unknown, // 查询控制或地址含未知位
`endif
`ifdef NPU_SIM_ASSERT
  input wire logic [4:0] i_tag_read_valid, // 各标签读口的消费资格
  input wire logic i_select_metadata_busy, // 替换候选元数据正在更新
`endif
  output logic [5:0] o_valid, // 读取或传输有效结果
  output logic [4:0][31:p_line_shift] o_tags, // 各同步读口的标签
  output logic [31:p_line_shift] o_lookup_tag_raw, // 当前查询地址的异步标签
  output logic [31:p_line_shift] o_request_tag_raw, // 正式输入地址的异步标签
  output logic o_request_valid_raw, // 正式输入地址转发同拍更新后的有效位
  output logic o_lookup_valid_raw /* 当前查询地址的转发有效位 */, o_lookup_valid_saved /* 已保存查询有效位 */ , // 当前查询地址的转发有效位；已保存查询有效位
  output logic [3:0][31:p_line_shift] o_lookup_source_tags, // 各请求来源的异步标签
  output logic [3:0] o_lookup_source_valid, // 各请求来源的转发有效位
  output logic [p_epoch_width-1:0] o_epoch, // 选择后的窗口代次
  output logic [31:0] o_rank // 选择后的替换顺序
);
  localparam int SETS = p_sets;
  localparam int DEMAND_DEPTH = p_demand_depth;
  localparam int SI = p_set_width;
  localparam int LB = p_line_shift;
  localparam int EPOCH_W = p_epoch_width;

    logic valid_i_wr_en;
    logic [SI-1:0] valid_i_wr_addr;
    logic [0:0] valid_i_wr_data, valid_i_wr_mask;
    localparam bit p_parallel_preview = DEMAND_DEPTH == 1 && p_preview_request;
    localparam int p_valid_read_ports = DEMAND_DEPTH > 1 ? 10 + 2*int'(p_preview_request) :
        9 + int'(p_parallel_preview);
    logic [p_valid_read_ports-1:0] valid_i_rd_en;
    logic [p_valid_read_ports-1:0][SI-1:0] valid_i_rd_addr;
    logic [p_valid_read_ports-1:0][0:0] valid_o_rd_data;
    logic [5:0] valid_active;
    logic valid_clear_write, valid_fill_write, valid_fill_data;

    // 配置清除和填充结束共用一个写端口，填充期间屏蔽被替换行。
    // 前一行完成与下一行开始可以同周期发生，两行的有效状态独立处理。
    // cfg_ready 有效时 i_clearing 与 i_metadata_fill 必为 0，故省去 i_metadata_enable 以断开 cfg_ready 关键路径。
    assign valid_i_wr_en = rst_n && (i_clearing || (i_metadata_fill && i_fill_selected));
    assign valid_i_wr_addr = i_clearing ? i_clear_set : i_fill_set;
    assign valid_i_wr_data = !i_clearing && i_metadata_fill_good && !i_bypass;
    assign valid_i_wr_mask = 1'b1;
    assign valid_i_rd_en = '1;
    assign valid_clear_write = rst_n && i_clearing;
    assign valid_fill_write = rst_n && !i_clearing && i_metadata_fill && i_fill_selected;
    assign valid_fill_data = i_metadata_fill_good && !i_bypass;
    logic [5:0] valid_read_value;
    logic [5:0][SI-1:0] valid_match_address;
    // 有效位与标签同时准备，同拍写入显式转发到保存结果。
    if (DEMAND_DEPTH == 1) begin : g_saved_lookup_valid
      logic lookup_valid_q;
      assign valid_i_rd_addr[0] = i_read_set[0];
      // 队首、正式输入和缺失地址分别读取有效位，同拍写入各自转发。
      for (genvar candidate = 0; candidate < 3; candidate++) begin : g_candidate
        localparam int p_source = candidate == 0 ? 0 : candidate + 1;
        wire [SI-1:0] source_set = candidate == 1 ?
            i_lookup_input_set[0] : i_lookup_candidate_set[p_source];
        logic clear_matches, fill_matches;
        logic forwarded_valid;
        assign valid_i_rd_addr[6+candidate] = source_set;
        assign clear_matches = source_set == i_clear_set;
        assign fill_matches = source_set == i_fill_set;
        conv_cache_valid_forward u_forward (
          .i_clear_write(valid_clear_write), .i_clear_match(clear_matches),
          .i_fill_write(valid_fill_write), .i_fill_match(fill_matches),
          .i_fill_valid(valid_fill_data), .i_stored_valid(valid_o_rd_data[6+candidate][0]),
          .o_valid(forwarded_valid)
        );
        always_comb begin
          o_lookup_source_valid[candidate] = forwarded_valid;
          case (^{rst_n, i_metadata_enable, i_clearing, i_metadata_fill,
                   i_fill_selected, i_metadata_fill_good, i_bypass})
            1'b0, 1'b1: begin end
            default: o_lookup_source_valid[candidate] =
                valid_i_wr_en && valid_i_wr_addr == source_set ?
                valid_i_wr_data[0] : valid_o_rd_data[6+candidate][0];
          endcase
        end
      end
      if (p_parallel_preview) begin : g_preview
        logic clear_matches, fill_matches;
        logic forwarded_valid;
        assign valid_i_rd_addr[9] = i_lookup_input_set[1];
        assign clear_matches = i_lookup_input_set[1] == i_clear_set;
        assign fill_matches = i_lookup_input_set[1] == i_fill_set;
        conv_cache_valid_forward u_forward (
          .i_clear_write(valid_clear_write), .i_clear_match(clear_matches),
          .i_fill_write(valid_fill_write), .i_fill_match(fill_matches),
          .i_fill_valid(valid_fill_data), .i_stored_valid(valid_o_rd_data[9][0]),
          .o_valid(forwarded_valid)
        );
        always_comb begin
          o_lookup_source_valid[3] = forwarded_valid;
          case (^{rst_n, i_metadata_enable, i_clearing, i_metadata_fill,
                   i_fill_selected, i_metadata_fill_good, i_bypass})
            1'b0, 1'b1: begin end
            default: o_lookup_source_valid[3] =
                valid_i_wr_en && valid_i_wr_addr == i_lookup_input_set[1] ?
                valid_i_wr_data[0] : valid_o_rd_data[9][0];
          endcase
        end
      end else begin : g_no_preview
        assign o_lookup_source_valid[3] = 1'b0;
      end
      always_ff @(posedge clk) begin
        if (rst_n && !(i_cfg_accept))
          lookup_valid_q <= valid_i_wr_en && valid_i_wr_addr == i_read_set[0] ?
            valid_i_wr_data[0] : valid_o_rd_data[0][0];
      end
      assign valid_read_value[0] = lookup_valid_q;
    end else begin : g_current_lookup_valid
      assign o_lookup_source_valid = '0;
      logic lookup_valid_q;
      logic [3:0] lookup_candidate_valid;
      assign valid_i_rd_addr[0] = i_read_set[0];
      for (genvar candidate = 0; candidate < 4; candidate++) begin : g_candidate
        assign valid_i_rd_addr[6+candidate] = i_lookup_candidate_set[candidate];
        always_comb begin
          lookup_candidate_valid[candidate] = valid_o_rd_data[6+candidate][0];
          if (valid_i_wr_en && valid_i_wr_addr == i_lookup_candidate_set[candidate])
            lookup_candidate_valid[candidate] = valid_i_wr_data[0];
        end
      end
      logic lookup_selected_valid;
      if (p_preview_request) begin : g_parallel_input
        logic [1:0] input_forwarded_valid;
        logic [3:0] formal_candidates;
        logic parallel_selected_valid;
        // 两种输入分别读取有效位并转发同拍写入，来源选择只处理一位结果。
        for (genvar input_index = 0; input_index < 2; input_index++) begin : g_input
          assign valid_i_rd_addr[10+input_index] = i_lookup_input_set[input_index];
          always_comb begin
            input_forwarded_valid[input_index] = valid_o_rd_data[10+input_index][0];
            if (valid_i_wr_en && valid_i_wr_addr == i_lookup_input_set[input_index])
              input_forwarded_valid[input_index] = valid_i_wr_data[0];
          end
        end
        always_comb begin
          formal_candidates = lookup_candidate_valid;
          formal_candidates[2] = input_forwarded_valid[0];
          parallel_selected_valid = i_lookup_preview_selected && i_lookup_candidate_select == 2'd2 ?
              input_forwarded_valid[1] : formal_candidates[i_lookup_candidate_select];
          lookup_selected_valid = parallel_selected_valid;
          case (^{i_lookup_preview_selected, i_lookup_candidate_select,
                   i_lookup_input_set, i_lookup_candidate_set})
            1'b0, 1'b1: begin end
            default: lookup_selected_valid = lookup_candidate_valid[i_lookup_candidate_select];
          endcase
        end
      end else begin : g_selected_input
        assign lookup_selected_valid = lookup_candidate_valid[i_lookup_candidate_select];
      end
      // 每个候选位置独立处理同拍写入，时钟边沿仅保存选择结果。
      always_ff @(posedge clk) begin
        if (!rst_n) begin
        end else if (i_cfg_accept) begin
        end else begin
          lookup_valid_q <= lookup_selected_valid;
`ifndef SYNTHESIS
          // 未知地址按完整数组索引读取，保持部分未知索引的四态语义。
          if (i_lookup_unknown ||
              ((^{valid_i_wr_en, valid_i_wr_addr, valid_i_wr_data}) === 1'bx)) begin
            if (valid_i_wr_en && valid_i_wr_addr == i_read_set[0])
              lookup_valid_q <= valid_i_wr_data[0];
            else lookup_valid_q <= valid_o_rd_data[0][0];
          end
`endif
        end
      end
      assign valid_read_value[0] = lookup_valid_q;
    end
    assign o_lookup_valid_raw = valid_i_wr_en && valid_i_wr_addr == i_read_set[0] ?
        valid_i_wr_data[0] : valid_o_rd_data[0][0];
    if (DEMAND_DEPTH > 1 && p_preview_request) begin : g_request_valid
      assign o_request_valid_raw = valid_i_wr_en && valid_i_wr_addr == i_lookup_input_set[0] ?
          valid_i_wr_data[0] : valid_o_rd_data[10][0];
    end else begin : g_no_request_valid
      assign o_request_valid_raw = 1'b0;
    end
    assign o_lookup_valid_saved = valid_read_value[0];
    assign valid_match_address[0] = i_lookup_snapshot_set;
    for (genvar read_port = 1; read_port < 6; read_port++) begin : g_current_valid
      assign valid_read_value[read_port] = valid_o_rd_data[read_port][0];
      assign valid_match_address[read_port] = valid_i_rd_addr[read_port];
    end
    assign valid_i_rd_addr[1] = i_read_set[1];
    assign valid_i_rd_addr[2] = i_read_set[2];
    assign valid_i_rd_addr[3] = i_read_set[3];
    assign valid_i_rd_addr[4] = i_read_set[4];
    assign valid_i_rd_addr[5] = i_read_set[5];
    for (genvar read_port = 0; read_port < 6; read_port++) begin : g_valid_read
      logic fill_set_matches;
      if (read_port == 0) begin : g_saved
        assign fill_set_matches = i_lookup_saved_fill_match;
      end else begin : g_current
        localparam int p_set_groups = (SI + 2) / 3;
        logic [p_set_groups-1:0] fill_set_group_matches;
        // 填充组号按三位并行比较，读取有效位与替换行屏蔽在最后合并。
        for (genvar set_group = 0; set_group < p_set_groups; set_group++) begin : g_set_group
          localparam int p_low = set_group * 3;
          localparam int p_width = (SI - p_low < 3) ? SI - p_low : 3;
          assign fill_set_group_matches[set_group] =
              i_fill_set[p_low +: p_width] == valid_match_address[read_port][p_low +: p_width];
        end
        assign fill_set_matches = &fill_set_group_matches;
      end
      assign valid_active[read_port] = i_configured && valid_read_value[read_port] &&
          !(i_fill_active && i_fill_selected && fill_set_matches);
    end
    assign o_valid[0] = valid_active[0];
    assign o_valid[1] = valid_active[1];
    assign o_valid[2] = valid_active[2];
    assign o_valid[3] = valid_active[3];
    assign o_valid[4] = valid_active[4];
    assign o_valid[5] = valid_active[5];
    regfile #(
      .p_data_width(1), .p_depth(SETS), .p_addr_width(SI),
      .p_write_unit(1), .p_read_ports(p_valid_read_ports), .p_sync_read(1'b0),
      .p_ram_style(SETS >= 16 ? "distributed" : "auto")
    ) u_valid (
      .clk(clk), .i_wr_en(valid_i_wr_en), .i_wr_addr(valid_i_wr_addr),
      .i_wr_data(valid_i_wr_data), .i_wr_mask(valid_i_wr_mask),
      .i_rd_en(valid_i_rd_en), .i_rd_addr(valid_i_rd_addr), .o_rd_data(valid_o_rd_data)
    );
    localparam int p_tag_width = 32-LB;
`ifndef ASIC_SYNTHESIS
    logic [EPOCH_W-1:0] fill_epoch_q, hit_epoch_q;
    logic [31:0] fill_rank_q, hit_rank_q, hint_rank_q;
    logic [1:0] rank_source_q;
    logic rank_source_i_clear_en, rank_source_i_hit_valid, rank_source_i_read_en;
`endif
    logic fill_update, hit_update, hint_update, rank_hit_update;
    logic tags_i_wr_en;
    logic [SI-1:0] tags_i_wr_addr;
    logic [p_tag_width-1:0] tags_i_wr_data;
    logic [0:0] tags_i_wr_mask;
    localparam int p_tag_read_ports = DEMAND_DEPTH == 1 ? 8 + int'(p_parallel_preview) :
        5 + int'(p_preview_request);
    logic [p_tag_read_ports-1:0] tags_i_rd_en;
    logic [p_tag_read_ports-1:0][SI-1:0] tags_i_rd_addr;
    logic [p_tag_read_ports-1:0][p_tag_width-1:0] tags_raw_data;
    logic [4:0][p_tag_width-1:0] tags_o_rd_data;
    logic metadata_i_rd_en;
    logic [SI-1:0] metadata_i_rd_addr;
`ifndef ASIC_SYNTHESIS
    logic [0:0] metadata_i_wr_mask;
    logic fill_epoch_i_wr_en, fill_epoch_i_rd_en;
    logic [SI-1:0] fill_epoch_i_rd_addr;
    logic [0:0] fill_epoch_i_wr_mask;
    logic [SI-1:0] fill_epoch_i_wr_addr;
    logic [EPOCH_W-1:0] fill_epoch_i_wr_data, fill_epoch_o_rd_data;
    logic hit_epoch_i_wr_en, hit_epoch_i_rd_en;
    logic [SI-1:0] hit_epoch_i_rd_addr;
    logic [0:0] hit_epoch_i_wr_mask;
    logic [SI-1:0] hit_epoch_i_wr_addr;
    logic [EPOCH_W-1:0] hit_epoch_i_wr_data, hit_epoch_o_rd_data;
    logic fill_rank_i_wr_en, fill_rank_i_rd_en;
    logic [SI-1:0] fill_rank_i_rd_addr;
    logic [0:0] fill_rank_i_wr_mask;
    logic [SI-1:0] fill_rank_i_wr_addr;
    logic [31:0] fill_rank_i_wr_data, fill_rank_o_rd_data;
    logic hit_rank_i_wr_en, hit_rank_i_rd_en;
    logic [SI-1:0] hit_rank_i_rd_addr;
    logic [0:0] hit_rank_i_wr_mask;
    logic [SI-1:0] hit_rank_i_wr_addr;
    logic [31:0] hit_rank_i_wr_data, hit_rank_o_rd_data;
    logic hint_rank_i_wr_en, hint_rank_i_rd_en;
    logic [SI-1:0] hint_rank_i_rd_addr;
    logic [0:0] hint_rank_i_wr_mask;
    logic [SI-1:0] hint_rank_i_wr_addr;
    logic [31:0] hint_rank_i_wr_data, hint_rank_o_rd_data;
`endif

    assign fill_update = i_metadata_enable && i_metadata_fill_good && i_fill_selected;
    assign hit_update = i_metadata_enable && i_metadata_hit && i_hit_selected;
    conv_cache_metadata_rank_hit u_rank_hit (
      .i_enable(i_metadata_enable), .i_hit(i_metadata_hit), .i_selected(i_hit_selected),
      .i_windowed(i_windowed), .i_hint_valid(i_hint_valid), .o_update(rank_hit_update)
    );
    assign hint_update = i_metadata_enable && i_hint_resolved && !i_windowed &&
        o_valid[5] && o_tags[4] == i_hint_tag;
    assign tags_i_wr_en = fill_update;
    assign tags_i_wr_addr = i_fill_set;
    assign tags_i_wr_data = i_fill_tag;
    assign tags_i_wr_mask = 1'b1;
    assign tags_i_rd_en = '1;
    assign tags_i_rd_addr[0] = i_read_set[0];
    assign tags_i_rd_addr[1] = i_read_set[1];
    assign tags_i_rd_addr[2] = i_offer_tag_set[0];
    assign tags_i_rd_addr[3] = i_offer_tag_set[1];
    assign tags_i_rd_addr[4] = i_read_set[5];
    if (DEMAND_DEPTH == 1) begin : g_lookup_candidate_tags
      // 各候选独立读取标签，请求状态只选择完成比较后的命中位。
      for (genvar candidate = 0; candidate < 3; candidate++) begin : g_candidate
        localparam int p_source = candidate == 0 ? 0 : candidate + 1;
        assign tags_i_rd_addr[5+candidate] = candidate == 1 ?
            i_lookup_input_set[0] : i_lookup_candidate_set[p_source];
        assign o_lookup_source_tags[candidate] = tags_raw_data[5+candidate];
      end
      if (p_parallel_preview) begin : g_preview
        assign tags_i_rd_addr[8] = i_lookup_input_set[1];
        assign o_lookup_source_tags[3] = tags_raw_data[8];
      end else begin : g_no_preview
        assign o_lookup_source_tags[3] = '0;
      end
    end else begin : g_registered_lookup_tags
      assign o_lookup_source_tags = '0;
    end
    if (DEMAND_DEPTH > 1 && p_preview_request) begin : g_request_tag
      // 正式输入独立读取标签，队列位置选择与完整标签比较并行进行。
      assign tags_i_rd_addr[5] = i_lookup_input_set[0];
      assign o_request_tag_raw = tags_raw_data[5];
    end else begin : g_no_request_tag
      assign o_request_tag_raw = '0;
    end
    assign o_tags[0] = tags_o_rd_data[0];
    assign o_tags[1] = tags_o_rd_data[1];
    assign o_tags[2] = tags_o_rd_data[2];
    assign o_tags[3] = tags_o_rd_data[3];
    assign o_tags[4] = tags_o_rd_data[4];
    assign metadata_i_rd_en = !i_select_stage_valid;
    assign metadata_i_rd_addr = i_candidate_set;
    assign o_lookup_tag_raw = tags_raw_data[0];

`ifdef ASIC_SYNTHESIS
    // ASIC 单副本 FF 存储：将 FPGA 多端口分布式 RAM 副本折叠为单一数组，
    // 采用同步优先写入（fill > hint > hit，与 conv_cache_rank_table 严格同义）和多端口组合读取。
    logic [p_tag_width-1:0] tags_mem [SETS];
    logic [EPOCH_W-1:0]     epoch_mem [SETS];
    logic [31:0]            rank_mem [SETS];
    logic [EPOCH_W-1:0]     epoch_rd_q;
    logic [31:0]            rank_rd_q;

    always_comb begin
      for (int p = 0; p < p_tag_read_ports; p++) begin
        tags_raw_data[p] = tags_mem[tags_i_rd_addr[p]];
      end
    end

    always_ff @(posedge clk) begin
      for (int p = 0; p < 5; p++) begin
        if (tags_i_rd_en[p]) begin
          tags_o_rd_data[p] <= tags_mem[tags_i_rd_addr[p]];
        end
      end
      if (tags_i_wr_en && tags_i_wr_mask[0]) begin
        tags_mem[tags_i_wr_addr] <= tags_i_wr_data;
      end
    end

    always_ff @(posedge clk) begin
      if (metadata_i_rd_en) begin
        epoch_rd_q <= epoch_mem[metadata_i_rd_addr];
        rank_rd_q  <= rank_mem[metadata_i_rd_addr];
      end
      // 同一周期支持不同组号并行更新；同组号冲突时按 fill > hint > hit 覆盖。
      if (rank_hit_update) begin
        rank_mem[i_lookup_set] <= i_hit_rank;
      end
      if (hit_update) begin
        epoch_mem[i_lookup_set] <= EPOCH_W'(i_hit_epoch);
      end
      if (hint_update) begin
        rank_mem[i_read_set[5]] <= i_hint_rank;
      end
      if (fill_update) begin
        epoch_mem[i_fill_set] <= EPOCH_W'(i_fill_epoch);
        rank_mem[i_fill_set]  <= i_fill_rank;
      end
    end

    assign o_epoch = epoch_rd_q;
    assign o_rank  = rank_rd_q;
    wire unused_asic_meta_rd_en = |tags_i_rd_en[p_tag_read_ports-1:5];
`else
    assign metadata_i_wr_mask = 1'b1;

    // 同步标签端口直接保存存储器读出，地址与数据在同一时钟边沿采样。
    regfile #(
      .p_data_width(p_tag_width), .p_depth(SETS), .p_addr_width(SI),
      .p_write_unit(p_tag_width), .p_read_ports(5), .p_sync_read(1'b1)
    ) u_tags (
      .clk(clk), .i_wr_en(tags_i_wr_en), .i_wr_addr(tags_i_wr_addr),
      .i_wr_data(tags_i_wr_data), .i_wr_mask(tags_i_wr_mask),
      .i_rd_en(tags_i_rd_en[4:0]), .i_rd_addr(tags_i_rd_addr[4:0]), .o_rd_data(tags_o_rd_data)
    );
    // 即时候选读取使用独立读端口，同拍写入遵循相同的存储更新顺序。
    regfile #(
      .p_data_width(p_tag_width), .p_depth(SETS), .p_addr_width(SI),
      .p_write_unit(p_tag_width), .p_read_ports(p_tag_read_ports), .p_sync_read(1'b0)
    ) u_lookup_tags (
      .clk(clk), .i_wr_en(tags_i_wr_en), .i_wr_addr(tags_i_wr_addr),
      .i_wr_data(tags_i_wr_data), .i_wr_mask(tags_i_wr_mask),
      .i_rd_en(tags_i_rd_en), .i_rd_addr(tags_i_rd_addr), .o_rd_data(tags_raw_data)
    );

    // 填充、命中和提示各自保存替换信息，读取使能由已保存的候选状态控制。
    assign fill_epoch_i_rd_en = metadata_i_rd_en;
    assign fill_epoch_i_rd_addr = metadata_i_rd_addr;
    assign fill_epoch_i_wr_mask = metadata_i_wr_mask;
    assign fill_epoch_i_wr_en = fill_update;
    assign fill_epoch_i_wr_addr = i_fill_set;
    assign fill_epoch_i_wr_data = EPOCH_W'(i_fill_epoch);
    assign fill_epoch_q = fill_epoch_o_rd_data;
    regfile #(
      .p_data_width(EPOCH_W), .p_depth(SETS), .p_addr_width(SI),
      .p_write_unit(EPOCH_W), .p_read_ports(1), .p_sync_read(1'b1)
    ) u_fill_epoch (
      .clk(clk), .i_wr_en(fill_epoch_i_wr_en), .i_wr_addr(fill_epoch_i_wr_addr),
      .i_wr_data(fill_epoch_i_wr_data), .i_wr_mask(fill_epoch_i_wr_mask),
      .i_rd_en(fill_epoch_i_rd_en), .i_rd_addr(fill_epoch_i_rd_addr), .o_rd_data(fill_epoch_o_rd_data)
    );
    assign hit_epoch_i_rd_en = metadata_i_rd_en;
    assign hit_epoch_i_rd_addr = metadata_i_rd_addr;
    assign hit_epoch_i_wr_mask = metadata_i_wr_mask;
    assign hit_epoch_i_wr_en = hit_update;
    assign hit_epoch_i_wr_addr = i_lookup_set;
    assign hit_epoch_i_wr_data = EPOCH_W'(i_hit_epoch);
    assign hit_epoch_q = hit_epoch_o_rd_data;
    regfile #(
      .p_data_width(EPOCH_W), .p_depth(SETS), .p_addr_width(SI),
      .p_write_unit(EPOCH_W), .p_read_ports(1), .p_sync_read(1'b1)
    ) u_hit_epoch (
      .clk(clk), .i_wr_en(hit_epoch_i_wr_en), .i_wr_addr(hit_epoch_i_wr_addr),
      .i_wr_data(hit_epoch_i_wr_data), .i_wr_mask(hit_epoch_i_wr_mask),
      .i_rd_en(hit_epoch_i_rd_en), .i_rd_addr(hit_epoch_i_rd_addr), .o_rd_data(hit_epoch_o_rd_data)
    );
    assign fill_rank_i_rd_en = metadata_i_rd_en;
    assign fill_rank_i_rd_addr = metadata_i_rd_addr;
    assign fill_rank_i_wr_mask = metadata_i_wr_mask;
    assign fill_rank_i_wr_en = fill_update;
    assign fill_rank_i_wr_addr = i_fill_set;
    assign fill_rank_i_wr_data = i_fill_rank;
    assign fill_rank_q = fill_rank_o_rd_data;
    regfile #(
      .p_data_width(32), .p_depth(SETS), .p_addr_width(SI),
      .p_write_unit(32), .p_read_ports(1), .p_sync_read(1'b1)
    ) u_fill_rank (
      .clk(clk), .i_wr_en(fill_rank_i_wr_en), .i_wr_addr(fill_rank_i_wr_addr),
      .i_wr_data(fill_rank_i_wr_data), .i_wr_mask(fill_rank_i_wr_mask),
      .i_rd_en(fill_rank_i_rd_en), .i_rd_addr(fill_rank_i_rd_addr), .o_rd_data(fill_rank_o_rd_data)
    );
    assign hit_rank_i_rd_en = metadata_i_rd_en;
    assign hit_rank_i_rd_addr = metadata_i_rd_addr;
    assign hit_rank_i_wr_mask = metadata_i_wr_mask;
    assign hit_rank_i_wr_en = rank_hit_update;
    assign hit_rank_i_wr_addr = i_lookup_set;
    assign hit_rank_i_wr_data = i_hit_rank;
    assign hit_rank_q = hit_rank_o_rd_data;
    regfile #(
      .p_data_width(32), .p_depth(SETS), .p_addr_width(SI),
      .p_write_unit(32), .p_read_ports(1), .p_sync_read(1'b1)
    ) u_hit_rank (
      .clk(clk), .i_wr_en(hit_rank_i_wr_en), .i_wr_addr(hit_rank_i_wr_addr),
      .i_wr_data(hit_rank_i_wr_data), .i_wr_mask(hit_rank_i_wr_mask),
      .i_rd_en(hit_rank_i_rd_en), .i_rd_addr(hit_rank_i_rd_addr), .o_rd_data(hit_rank_o_rd_data)
    );
    assign hint_rank_i_rd_en = metadata_i_rd_en;
    assign hint_rank_i_rd_addr = metadata_i_rd_addr;
    assign hint_rank_i_wr_mask = metadata_i_wr_mask;
    assign hint_rank_i_wr_en = hint_update;
    assign hint_rank_i_wr_addr = i_read_set[5];
    assign hint_rank_i_wr_data = i_hint_rank;
    assign hint_rank_q = hint_rank_o_rd_data;
    regfile #(
      .p_data_width(32), .p_depth(SETS), .p_addr_width(SI),
      .p_write_unit(32), .p_read_ports(1), .p_sync_read(1'b1)
    ) u_hint_rank (
      .clk(clk), .i_wr_en(hint_rank_i_wr_en), .i_wr_addr(hint_rank_i_wr_addr),
      .i_wr_data(hint_rank_i_wr_data), .i_wr_mask(hint_rank_i_wr_mask),
      .i_rd_en(hint_rank_i_rd_en), .i_rd_addr(hint_rank_i_rd_addr), .o_rd_data(hint_rank_o_rd_data)
    );
    // 三个写入来源保留独立端口，同步读取组合后的来源编码。
    assign rank_source_i_clear_en = rst_n && i_metadata_enable && i_clearing;
    assign rank_source_i_hit_valid = rank_hit_update;
    assign rank_source_i_read_en = !i_select_stage_valid;
    conv_cache_rank_table #(.p_depth(SETS), .p_addr_width(SI)) u_rank_source (
      .clk(clk), .i_clear_en(rank_source_i_clear_en), .i_clear_addr(i_clear_set),
      .i_write_en(rst_n), .i_fill_valid(fill_update), .i_fill_addr(i_fill_set),
      .i_hint_valid(hint_update), .i_hint_addr(i_read_set[5]),
      .i_hit_valid(rank_source_i_hit_valid), .i_hit_addr(i_lookup_set),
      .i_read_en(rank_source_i_read_en), .i_read_addr(i_candidate_set), .o_read_data(rank_source_q)
    );
    // 窗口命中同步更新代次与替换顺序，来源标记选择相同一次访问的记录。
    assign o_epoch = rank_source_q == 2'd2 ? hit_epoch_q : fill_epoch_q;
    assign o_rank = rank_source_q == 2'd2 ? hit_rank_q :
        rank_source_q == 2'd1 ? hint_rank_q : fill_rank_q;
`endif
`ifdef NPU_SIM_ASSERT
`ifndef ASIC_SYNTHESIS
    // 根据逻辑写端口记录元数据，检查范围覆盖全部有效行。
    // 记录数组不依赖存储器内部层次，寄存器和 SRAM 实现使用相同检查。
    logic observed_valid [SETS];
    logic [p_tag_width-1:0] observed_tags [SETS];
    logic [EPOCH_W-1:0] observed_fill_epoch [SETS], observed_hit_epoch [SETS];
    logic [31:0] observed_fill_rank [SETS], observed_hit_rank [SETS], observed_hint_rank [SETS];
    logic [1:0] observed_rank_bank [3][SETS];
    wire [1:0] observed_rank_source [SETS];
    always_ff @(posedge clk) begin
      if (valid_i_wr_en && valid_i_wr_mask[0])
        observed_valid[valid_i_wr_addr] <= valid_i_wr_data[0];
      if (tags_i_wr_en && tags_i_wr_mask[0])
        observed_tags[tags_i_wr_addr] <= tags_i_wr_data;
      if (fill_epoch_i_wr_en && fill_epoch_i_wr_mask[0])
        observed_fill_epoch[fill_epoch_i_wr_addr] <= fill_epoch_i_wr_data;
      if (hit_epoch_i_wr_en && hit_epoch_i_wr_mask[0])
        observed_hit_epoch[hit_epoch_i_wr_addr] <= hit_epoch_i_wr_data;
      if (fill_rank_i_wr_en && fill_rank_i_wr_mask[0])
        observed_fill_rank[fill_rank_i_wr_addr] <= fill_rank_i_wr_data;
      if (hit_rank_i_wr_en && hit_rank_i_wr_mask[0])
        observed_hit_rank[hit_rank_i_wr_addr] <= hit_rank_i_wr_data;
      if (hint_rank_i_wr_en && hint_rank_i_wr_mask[0])
        observed_hint_rank[hint_rank_i_wr_addr] <= hint_rank_i_wr_data;
    end
    for (genvar source_bank=0; source_bank<3; source_bank++) begin : g_observed_source
      always_ff @(posedge clk) begin
        if (u_rank_source.bank_i_wr_en[source_bank] && u_rank_source.bank_i_wr_mask)
          observed_rank_bank[source_bank][u_rank_source.bank_i_wr_addr[source_bank]] <=
              u_rank_source.bank_i_wr_data[source_bank];
      end
    end
    for (genvar metadata_set=0; metadata_set<SETS; metadata_set++) begin : g_metadata_set
      assign observed_rank_source[metadata_set] = observed_rank_bank[0][metadata_set] ^
          observed_rank_bank[1][metadata_set] ^ observed_rank_bank[2][metadata_set];
      initial forever @(posedge clk) if (rst_n && i_configured && !i_clearing &&
          observed_valid[metadata_set] &&
          !(i_fill_active && i_fill_selected && i_fill_set == SI'(metadata_set))) begin
        assert (!$isunknown({observed_tags[metadata_set], observed_rank_source[metadata_set]}));
        assert (!$isunknown(observed_rank_source[metadata_set] == 2'd2 ?
                            observed_hit_epoch[metadata_set] : observed_fill_epoch[metadata_set]));
        assert (!$isunknown(observed_rank_source[metadata_set] == 2'd2 ? observed_hit_rank[metadata_set] :
                            observed_rank_source[metadata_set] == 2'd1 ? observed_hint_rank[metadata_set] :
                            observed_fill_rank[metadata_set]));
      end
    end
    // 消费有效读取结果时同时检查真实输出，覆盖存储器读取与选择逻辑。
    initial forever @(posedge clk) if (rst_n && i_configured && !i_clearing) begin
      if (i_tag_read_valid[0] && o_valid[0])
        assert (!$isunknown(o_tags[0]));
      if (i_tag_read_valid[1] && o_valid[1])
        assert (!$isunknown(o_tags[1]));
      if (i_tag_read_valid[2] && o_valid[2])
        assert (!$isunknown(o_tags[2]));
      if (i_tag_read_valid[3] && o_valid[3])
        assert (!$isunknown(o_tags[3]));
      if (i_tag_read_valid[4] && o_valid[5])
        assert (!$isunknown(o_tags[4]));
      if (i_select_stage_valid && !i_select_metadata_busy && o_valid[4])
        assert (!$isunknown({rank_source_q, o_epoch, o_rank}));
    end
`endif
`endif
endmodule

`default_nettype wire
