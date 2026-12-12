`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/dma/cache/launch/conv_cache_launch_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (6 modules).

// --- conv_cache_select_busy.sv ---
// 提示占用、请求接收和组号冲突并行计算，候选种类保持各自的阻塞条件。
module conv_cache_select_busy #(
  parameter bit p_prefetch = 1'b1
) (
  input wire i_hint_busy /* 提示查询占用候选元数据 */, i_fire /* 本周期消费工作请求 */, i_set_match /* 查询组号匹配 */, i_hit /* 当前请求命中 */ , // 提示查询占用候选元数据；本周期消费工作请求；查询组号匹配；当前请求命中
  output wire o_busy // 候选元数据不可立即使用
);
  if (p_prefetch) begin : g_prefetch
    assign o_busy = i_hint_busy || (i_fire && (i_set_match || !i_hit));
  end else begin : g_demand
    assign o_busy = i_hint_busy || (i_fire && i_set_match);
  end
endmodule

// --- conv_cache_select_launch.sv ---
// 需求和预取分别准备填充资格，当前请求的占用条件只参与最后一级发送选择。
// 预取发送结果独立输出，预取队列的退休控制直接使用对应分支。
module conv_cache_select_launch (
  input wire i_capacity_ready, // 填充容量与已保存替换快照均已就绪
  input wire i_victim_conflict, // 当前需求占用待替换的缓存路
  input wire i_prefetch, // 当前替换快照属于预取请求
  input wire i_prefetch_ready, // 预取地址及查询状态满足发送条件
  input wire i_demand_ready, // 需求地址及查询状态满足发送条件
  input wire i_hint_busy, // 提示查询占用当前替换组的元数据
  input wire i_fire, // 本周期消费工作请求
  input wire i_set_match, // 工作请求与替换快照使用同一组
  input wire i_hit, // 工作请求命中缓存
  output wire o_launch, // 当前替换请求可以开始填充
  output wire o_prefetch_launch // 当前预取请求可以开始填充
);

  logic o_launch_int;
  logic o_prefetch_launch_int;
  logic prefetch_ready, demand_ready;
  conv_cache_select_launch_ready u_ready (
    .i_capacity_ready(i_capacity_ready), .i_victim_conflict(i_victim_conflict),
    .i_prefetch(i_prefetch), .i_prefetch_ready(i_prefetch_ready),
    .i_demand_ready(i_demand_ready), .i_hint_busy(i_hint_busy), .i_hit(i_hit),
    .o_prefetch_ready(prefetch_ready), .o_demand_ready(demand_ready)
  );

  logic launch_parallel;
  conv_cache_select_launch_merge u_merge (
    .i_prefetch_ready(prefetch_ready), .i_demand_ready(demand_ready),
    .i_fire(i_fire), .i_set_match(i_set_match), .i_hit(i_hit), .o_launch(launch_parallel)
  );
  always_comb begin
    o_prefetch_launch_int = prefetch_ready && !(i_fire && (i_set_match || !i_hit));
    o_launch_int = launch_parallel;
  end

  assign o_launch = o_launch_int;
  assign o_prefetch_launch = o_prefetch_launch_int;
endmodule

// --- conv_cache_select_launch_ready.sv ---
// 两类替换请求并行合并早到条件，当前工作请求的接收信号保持在本模块之外。
module conv_cache_select_launch_ready (
  input wire i_capacity_ready, // 填充容量与替换快照已就绪
  input wire i_victim_conflict, // 当前需求占用待替换缓存路
  input wire i_prefetch, // 替换快照属于预取请求
  input wire i_prefetch_ready, // 预取地址及查询状态允许发送
  input wire i_demand_ready, // 需求地址及查询状态允许发送
  input wire i_hint_busy, // 提示查询正在使用当前组元数据
  input wire i_hit, // 当前需求命中缓存
  output wire o_prefetch_ready, // 预取早到条件全部满足
  output wire o_demand_ready // 需求早到条件全部满足
);
  assign o_prefetch_ready = i_capacity_ready && !i_victim_conflict && i_prefetch &&
      i_prefetch_ready && !i_hint_busy;
  assign o_demand_ready = i_capacity_ready && !i_victim_conflict && !i_prefetch &&
      i_demand_ready && !i_hit && !i_hint_busy;
endmodule

// --- conv_cache_select_launch_merge.sv ---
// 早到资格已经包含请求种类，两个分支在五个输入的末级表达式中同时归并。
module conv_cache_select_launch_merge (
  input wire i_prefetch_ready, // 预取早到资格
  input wire i_demand_ready, // 需求早到资格
  input wire i_fire, // 本周期消费工作请求
  input wire i_set_match, // 工作请求使用当前替换组
  input wire i_hit, // 当前工作请求命中缓存
  output wire o_launch // 至少一个替换分支允许发送
);
  assign o_launch = (i_prefetch_ready && !(i_fire && (i_set_match || !i_hit))) ||
      (i_demand_ready && !(i_fire && i_set_match));
endmodule

// --- conv_cache_snapshot_hold.sv ---
// 计算替换快照的下一周期有效位，分别准备命中与替换冲突的四种候选结果。
// 两个查询结果共同参与末级选择，配置清除和快照更新保持原有时钟周期。
module conv_cache_snapshot_hold (
    input wire i_configure, // 当前周期接收缓存配置
    input wire i_valid, // 当前替换快照有效
    input wire i_metadata_busy, // 快照对应的元数据正在更新
    input wire i_prefetch, // 当前快照属于预取请求
    input wire i_prefetch_snapshot, // 预取地址与状态允许保留快照
    input wire i_demand_snapshot, // 普通请求地址与状态允许保留快照
    input wire i_retire_eligible, // 替换决策和填充资源允许结束快照
    input wire i_prefetch_ready, // 预取查询已经就绪
    input wire i_demand_retire, // 普通请求查询就绪且没有并发完成
    input wire i_fire, // 本周期接收工作请求
    input wire i_hit, // 当前查询命中缓存
    input wire i_victim_conflict, // 当前读取命中待替换的缓存路
    input wire i_launch, // 本周期产生新的替换候选
    input wire i_candidate_busy, // 新候选的元数据正在更新
    output wire o_next_valid // 下一周期替换快照有效
);
    logic [3:0] hold_outcome;
    logic selected_hold;

    // 保持和结束条件先按四种固定查询结果计算，共用原有请求资格。
    for (genvar outcome = 0; outcome < 4; outcome++) begin : g_outcome
        localparam bit p_hit = (outcome & 1) != 0;
        localparam bit p_conflict = (outcome & 2) != 0;
        assign hold_outcome[outcome] =
            (i_prefetch ? i_prefetch_snapshot : (i_demand_snapshot && !p_hit)) &&
            !(i_retire_eligible &&
              (i_prefetch ? (i_prefetch_ready && !(i_fire && !p_hit) && !p_conflict) :
                            i_demand_retire));
    end

    // 未知查询结果按完整逻辑关系传播，保留仿真中的四态控制行为。
    always_comb begin
        selected_hold = hold_outcome[{i_victim_conflict, i_hit}];
    end
    conv_cache_snapshot_valid u_next_valid (
        .i_configure(i_configure), .i_valid(i_valid), .i_metadata_busy(i_metadata_busy),
        .i_hold(selected_hold), .i_launch(i_launch), .i_candidate_busy(i_candidate_busy),
        .o_next_valid(o_next_valid)
    );
endmodule

// --- conv_cache_snapshot_valid.sv ---
// 合并替换快照的保持、启动和配置清除条件，形成单比特寄存器输入。
module conv_cache_snapshot_valid (
    input wire i_configure, // 当前周期接收缓存配置
    input wire i_valid, // 当前快照有效
    input wire i_metadata_busy, // 当前快照元数据正在更新
    input wire i_hold, // 查询结果允许保持当前快照
    input wire i_launch, // 本周期产生新的替换候选
    input wire i_candidate_busy, // 新候选的元数据正在更新
    output wire o_next_valid // 下一周期的快照有效位
);

  logic o_next_valid_int;
    always_comb begin
        o_next_valid_int = i_launch && !i_candidate_busy;
        if (i_valid) o_next_valid_int = !i_metadata_busy && i_hold;
        if (i_configure) o_next_valid_int = 1'b0;
    end

  assign o_next_valid = o_next_valid_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/conv_windowed_cache.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 模块名称：conv_windowed_cache
// 模块功能：卷积 im2col 窗口化只读缓存，统一管理正式需求请求、同拍预读、缺失填充与预取队列，
//   并在保持接收顺序的前提下通过 AXI 跨度读引擎回填缓存行。
// 时钟与复位：单时钟域 `clk` 上升沿触发，低有效异步复位 `rst_n`（数据阵列与部分载荷无复位）。
// 关键时序优化：
//   1. 复用已寄存的 `demand_range` 与预取入队范围校验，移除 `g_address_range[2..5]` 四个 32 位比较器，
//      彻底消除 `u_prefetch_selected` BRAM 到快照保持/排序表的 11~12 级深组合路径；
//   2. 填充字节数 `fill_bytes_q` 在填充装载边沿预计算并寄存，消除 `fill_end - fill_first` 到 AXI 读引擎的 10 级路径；
//   3. 预取队列空位标志 `pf_has_space_q` 与 `cache_active_q` 寄存化，并消除 `prefetch_ready` 输出回环；
//   4. 填充发射与空闲状态解耦（统一要求 `fill_is_idle_q`），并以 `fill_is_data_q` 保守判定快照读冲突；
//   5. 配合请求通路在 `DEMAND_DEPTH > 1` 时切断 BRAM 到 `rsp_data` 的组合直通路径，消除 Vivado 150 MHz 最差路径。
module conv_windowed_cache #(
  // 默认容量升级至 8 KB（32 组 × 2 路 × 128 B = 8192 B），兼顾 16-lane 读宽与 SMIC40 SRAM 满利用率映射。
  parameter int SETS=32,
  parameter int WAYS=2,
  parameter int LINE_BYTES=128,
  parameter int BUS_WIDTH=32,
  parameter int READ_WIDTH=32,
  parameter int DMA_MAX_BYTES=256*(BUS_WIDTH/8),
  parameter int DEMAND_DEPTH=4,
  parameter int SI=$clog2(SETS),
  parameter int LB=$clog2(LINE_BYTES),
  localparam int WB=$clog2(LINE_BYTES/4),
  localparam int WI=(WAYS==1 ? 1 : $clog2(WAYS)),
  parameter int DEPTH=WAYS*SETS*(LINE_BYTES/4),
  localparam int DA=$clog2(DEPTH),
  localparam int TAGW=32-LB-SI,
  parameter bit p_preview_request=1'b0
) (
  input wire clk /* 工作时钟 */, rst_n /* 低有效复位 */ , // 工作时钟；低有效复位
  input wire cfg_valid, // 配置有效
  output wire cfg_ready, // 配置可接收
  input wire [31:0] cfg_base /* 输入区域首地址 */, cfg_bytes /* 输入区域字节数 */ , // 输入区域首地址；输入区域字节数
  input wire cfg_bypass, // 启用缓存旁路
  input wire cfg_geometry, // 启用几何布局
  input wire req_valid, // 正式请求有效
  output wire req_ready, // 正式请求可接收
  input wire preview_valid, // 预读请求有效
  input wire [31:0] preview_addr, // 预读字节地址
  input wire preview_index_valid, // 预读窗口索引有效
  input wire [31:0] preview_index, // 预读窗口索引
  input wire [31:0] req_addr, // 正式请求字节地址
  input wire req_geometry, // 请求采用几何布局
  input wire req_event_first, // 请求为几何事件首拍
  input wire hint_valid, // 下一次使用提示有效
  input wire [31:0] hint_next, // 下一次使用顺序
  output wire hint_pending, // 等待下一次使用提示
  output wire rsp_valid, // 响应有效
  input wire rsp_ready, // 下游可接收响应
  output wire [READ_WIDTH-1:0] rsp_data, // 响应数据
  output wire rsp_success, // 成功响应事件
  output wire rsp_failure, // 失败响应事件
  output wire arvalid, // AXI读取地址有效
  input wire arready, // AXI读取地址可接收
  output wire [31:0] araddr, // AXI读取首地址
  output wire [7:0] arlen, // AXI突发长度减一
  output wire [2:0] arsize, // AXI每拍字节数编码
  output wire [1:0] arburst, // AXI突发类型
  input wire rvalid, // AXI读取数据有效
  output wire rready, // AXI读取数据可接收
  input wire [BUS_WIDTH-1:0] rdata, // AXI读取数据
  input wire [1:0] rresp, // AXI读取响应状态
  input wire rlast, // AXI突发最后一拍
  input wire cfg_windowed = 1'b0, // 启用窗口索引
  input wire cfg_prefetch_enable = 1'b0, // 允许预取
  input wire req_window_index_valid = 1'b0, // 正式请求窗口索引有效
  input wire [31:0] req_window_index = 32'd0, // 正式请求窗口索引
  input wire [31:0] req_window_epoch = 32'd0, // 正式请求窗口代次
  input wire [31:0] req_window_rank = 32'hffff_ffff, // 正式请求完整窗口顺序
  input wire [31:0] req_window_progress = 32'd0, // 正式请求进度
  input wire prefetch_valid = 1'b0, // 预取请求有效
  input wire [31:0] prefetch_addr = 32'd0, // 预取字节地址
  input wire prefetch_window_index_valid = 1'b0, // 预取窗口索引有效
  input wire [31:0] prefetch_window_index = 32'd0, // 预取窗口索引
  input wire [31:0] prefetch_window_epoch = 32'd0, // 预取窗口代次
  input wire [31:0] prefetch_window_rank = 32'hffff_ffff, // 预取完整窗口顺序
  input wire prefetch_next_fragment = 1'b0, // 预取的下一片段有效
  input wire [31:0] prefetch_ref_addr = 32'd0, // 预取参考字节地址
  input wire prefetch_ref_index_valid = 1'b0, // 预取参考窗口索引有效
  input wire [31:0] prefetch_ref_index = 32'd0, // 预取参考窗口索引
  input wire [31:0] prefetch_ref_epoch = 32'd0 /* 预取参考位置的窗口代次 */); // 预取参考窗口代次
  localparam int p_read_bytes = READ_WIDTH / 8;
  localparam int p_read_shift = $clog2(p_read_bytes);
  localparam logic [31:0] INF=32'hffff_ffff;
  localparam int EPOCH_W=17-LB;
  typedef enum logic [1:0] {FG_IDLE, FG_MISS, FG_RESP} fg_state_t;
  typedef enum logic [1:0] {F_IDLE, F_REQ, F_DATA} fill_state_t;
  fg_state_t fg_state;
  fill_state_t fill_state;
  logic configured, clearing, cache_active_q;
  logic [SI-1:0] clear_set;
  logic [31:0] base_q, end_q;
  logic [LB:0] cfg_first_line_bytes_q, cfg_last_line_bytes_q, cfg_span_line_bytes_q;
  logic [LB:0] cfg_first_word_bytes_q, cfg_last_word_bytes_q, cfg_span_word_bytes_q;
  logic [1:0] fill_line_before_limit;
  logic bypass_q, windowed_q, prefetch_q;
  logic [WAYS-1:0][31:LB] lookup_tag, pf_tag, incoming_tag, next_tag, hint_lookup_tag;
  logic [WAYS-1:0] valid_lookup, valid_prefetch, valid_incoming;
  logic [WAYS-1:0][31:LB] request_tag_raw;
  logic [WAYS-1:0] request_valid_raw_by_way;
  logic [WAYS-1:0] valid_next, valid_select, valid_hint;
  logic [EPOCH_W-1:0] select_epochs [WAYS];
  logic [31:0] select_ranks [WAYS];
  logic [31:0] demand_addr, demand_epoch, demand_window_rank, demand_progress;
  logic [SI-1:0] demand_set;
  logic response_error;
  logic demand_filled;
  logic [SI-1:0] demand_fill_set;
  logic [WI-1:0] demand_fill_way;
  logic [31:0] lookup_addr;
  logic [SI-1:0] lookup_set;
  logic [3:0][SI-1:0] lookup_candidate_set;
  logic [1:0][SI-1:0] lookup_input_set;
  // 单比特命中结果供填充和替换控制共同使用。
  logic lookup_hit;
  logic [WAYS-1:0] work_tag_hits, demand_tag_hits;
  logic [WI-1:0] lookup_way;
  logic req_fire, lookup_range, work_range, demand_range;
  logic pf_pending;
  logic [31:0] pf_addr, pf_index, pf_epoch, pf_window_rank;
  logic pf_index_valid;
  logic [SI-1:0] pf_set;
  logic pf_hit, pf_hit_raw, pf_hit_q, pf_hit_checked, pf_in_flight;
  localparam int PF_DEPTH=8;
  localparam int PF_AW=$clog2(PF_DEPTH), PF_CW=PF_AW+1;
  logic [PF_AW-1:0] pf_head, pf_tail;
  logic [PF_AW-1:0] pf_pick, pf_pick_comb;
  logic pf_active_valid;
  logic [PF_CW-1:0] pf_count;
  logic pf_has_space_q;
  logic [PF_AW-1:0] pf_slot_map_q[PF_DEPTH];
  logic [PF_AW-1:0] pf_push_slot, pf_pop_slot, pf_read_slot;
  logic [PF_DEPTH-1:0] pf_physical_valid_q, pf_epoch_matches;
  logic pf_offer_matches_work, pf_offer_matches_demand;
  logic prefetch_keys_i_wr_en;
  logic [PF_AW-1:0] prefetch_keys_i_wr_addr;
  logic [63:0] prefetch_keys_i_wr_data;
`ifndef ASIC_SYNTHESIS
  logic [0:0] prefetch_keys_i_wr_mask;
`endif
  logic [PF_DEPTH-1:0][63:0] prefetch_keys_o_rd_data;
  logic [63:0] pf_selected_keys;
  logic prefetch_payload_i_wr_en, prefetch_payload_i_rd_en;
  logic [PF_AW-1:0] prefetch_payload_i_wr_addr, prefetch_payload_i_rd_addr;
  logic [64:0] prefetch_payload_i_wr_data, prefetch_payload_o_rd_data;
  logic [0:0] prefetch_payload_i_wr_mask;
  logic prefetch_rank_i_wr_en;
  logic [PF_AW-1:0] prefetch_rank_i_wr_addr;
  logic [31:0] prefetch_rank_i_wr_data;
  logic [0:0] prefetch_rank_i_wr_mask, prefetch_rank_i_rd_en;
  logic [0:0][PF_AW-1:0] prefetch_rank_i_rd_addr;
  logic [0:0][31:0] prefetch_rank_o_rd_data;
  logic prefetch_index_i_wr_en;
  logic [PF_AW-1:0] prefetch_index_i_wr_addr;
  logic [32:0] prefetch_index_i_wr_data;
  logic [0:0] prefetch_index_i_wr_mask, prefetch_index_i_rd_en;
  logic [0:0][PF_AW-1:0] prefetch_index_i_rd_addr;
  logic [0:0][32:0] prefetch_index_o_rd_data;
  logic pf_push, pf_pop, pf_duplicate, pf_retire_q, pf_retire_ready;
  logic select_prefetch_launch;
  logic [PF_DEPTH-1:0] pf_slot_valid, pf_current_by_slot;
  // 保留并行独热选择结果，使逻辑位置编码与物理读取地址分别归并。
  logic [PF_DEPTH-1:0] pf_pick_by_slot;
  logic offer_valid, offer_capture, offer_consume;
  logic offer_checked, offer_duplicate_q, offer_select_next_q;
  logic [31:0] offer_addr_q, offer_index_q, offer_epoch_q, offer_rank_q;
  logic [31:0] offer_next_addr_q, offer_next_index_q, offer_next_epoch_q, offer_next_rank_q;
  logic offer_index_valid_q, offer_next_index_valid_q, offer_next_fragment_q, offer_fresh_q;
  logic offer_range_q, offer_next_range_q, offer_choose_next;
  wire offer_in_range = offer_select_next_q ? offer_next_range_q : offer_range_q;
  logic [SI-1:0] offer_set_q, offer_next_set_q;
  logic [31:0] pf_offer_addr, pf_offer_index, pf_offer_epoch, pf_offer_rank;
  logic pf_offer_index_valid;
  logic [31:0] fill_addr, fill_first, fill_epoch, fill_window_rank, fill_rank;
  logic [LB:0] fill_bytes_q;
  logic [SI-1:0] fill_set;
  logic [WI-1:0] fill_way;
  logic fill_prefetch, fill_bad;
  logic [31:0] select_addr, select_epoch, select_window_rank, select_rank;
  logic [SI-1:0] select_set;
  logic [WI-1:0] select_way, select_way_next;
  logic select_prefetch, select_launch, select_launch_candidate;
  logic select_stage_valid, select_decision_valid, candidate_prefetch;
  logic [31:0] candidate_addr, candidate_epoch, candidate_window_rank, candidate_rank, candidate_progress;
  logic [SI-1:0] candidate_set;
  logic candidate_metadata_busy, select_metadata_busy;
  logic [31:0] select_progress, farthest;
  logic [31:0] reference_next_address;
   logic [31:0] reference_next_epoch, configured_end;
  logic [WAYS-1:0] rank_before_progress, unused_rank_progress_equal;
  logic rank_one_below_zero, unused_rank_way_equal;
  // 完整地址与代次算术并行准备，配置及预取接收只控制保存边沿。
  assign configured_end = cfg_base + cfg_bytes;
  // 释放序号和替换顺序使用行为级无符号比较，由综合工具映射为紧凑进位链比较器（4 级 CARRY4）。
  for (genvar rank_way = 0; rank_way < WAYS; rank_way++) begin : g_rank_progress
    assign rank_before_progress[rank_way] = select_ranks[rank_way] < select_progress;
    assign unused_rank_progress_equal[rank_way] = 1'b0;
  end
  if (WAYS == 2) begin : g_two_way_rank
    assign rank_one_below_zero = select_ranks[1] < select_ranks[0];
    assign unused_rank_way_equal = 1'b0;
  end else begin : g_other_way_rank
    assign rank_one_below_zero = 1'b0;
    assign unused_rank_way_equal = 1'b0;
  end
  logic unused_reference_next_carry;
  logic [11:0][31:0] range_i_a, range_i_b;
  logic [11:0] range_below, unused_range_equal;
  logic [31:0] select_line_base, select_first;
  logic [31:0] fill_candidate_end;
  logic [1:0][31:0] fill_end_candidates;
  logic ram_ren, ram_wen, spec_read_conflict;
`ifdef NPU_SIM_ASSERT
  logic [DA-1:0] ram_raddr, ram_waddr;
`endif
  logic [READ_WIDTH-1:0] ram_rdata;
  logic span_req_ready, span_rsp_valid, span_rsp_ready, span_last, span_error;
  logic [31:0] span_addr;
  // 填充字节长度已在填充启动边沿按行宽预计算并寄存于 fill_bytes_q。
  logic [BUS_WIDTH-1:0] span_data;
  logic [BUS_WIDTH/8-1:0] span_strb;
  logic fill_complete, fill_success, completing_demand;
  logic hint_pending_q, hint_buffered;
  logic [31:0] hint_value_q;
  logic [31:LB] hint_tag;
  logic [SI-1:0] hint_set;
  logic [SI-1:0] pf_snapshot_set, incoming_snapshot_set, next_snapshot_set, hint_snapshot_set;
  logic [SI-1:0] incoming_hold_snapshot_set, next_hold_snapshot_set;
  logic pf_snapshot_valid, incoming_snapshot_valid, next_snapshot_valid, hint_snapshot_valid;
  logic incoming_hold_snapshot_valid, next_hold_snapshot_valid;
  logic [1:0] pf_snapshot_set_matches;
  logic pf_snapshot_set_match;
  wire pf_lookup_ready = pf_snapshot_valid && pf_snapshot_set_match;
  // 普通组号与窗口索引分别比较，窗口模式只选择单比特匹配结果。
  assign pf_snapshot_set_matches[0] = pf_snapshot_set ==
      (SI'(pf_addr>>LB) ^ SI'(pf_addr>>(LB+SI)));
  assign pf_snapshot_set_matches[1] = pf_snapshot_set == SI'(pf_index);
  always_comb begin
    pf_snapshot_set_match = pf_snapshot_set_matches[0];
    if (windowed_q && pf_index_valid) pf_snapshot_set_match = pf_snapshot_set_matches[1];
  end
  wire pf_match_ready = pf_hit_checked && pf_lookup_ready;
  assign pf_hit = pf_match_ready && pf_hit_q;
  wire hint_lookup_ready = hint_snapshot_valid && hint_snapshot_set==hint_set;
  wire hint_effective_valid = hint_buffered || hint_valid;
  wire [31:0] hint_effective_value = hint_buffered ? hint_value_q : hint_next;
  wire hint_resolved = hint_pending_q && hint_effective_valid && hint_lookup_ready;
  localparam int DQ_AW=DEMAND_DEPTH<=1 ? 1 : $clog2(DEMAND_DEPTH);
  localparam int DQ_CW=$clog2(DEMAND_DEPTH+1);
  typedef struct packed {
    logic [31:0] address, epoch, rank, progress;
    logic [SI-1:0] set_index;
    logic geometry, event_first, in_range;
  } demand_t;
  demand_t request_queue[DEMAND_DEPTH], incoming_request, work_request;
  demand_t   processing_request;
  logic lookup_input_valid, preview_active, preview_source_select;

  logic [SI-1:0] lookup_read_set, lookup_snapshot_set;
  logic [31:2] lookup_read_word;
  logic lookup_snapshot_valid, lookup_ready;
  logic work_lookup_ready, demand_lookup_ready;
  logic  demand_word_matches_q;

  logic [READ_WIDTH-1:0] response_queue_data[DEMAND_DEPTH];
  logic response_queue_error[DEMAND_DEPTH];
  logic [DQ_AW-1:0] request_head, request_tail, response_head, response_tail;
  logic [DQ_CW-1:0] request_count, response_count, outstanding_count;
  logic request_empty_q, request_one_q, request_many_q;
  logic response_empty_q, response_has_space_q;
  logic outstanding_empty_q, outstanding_has_space_q;
  logic fill_is_idle_q, fill_is_data_q, fg_is_idle_q, pf_empty_q, prefetch_en_q;
  logic offer_in_range_q;
  logic accepted_request, consumed_response, request_push, request_pop;
  logic response_push, response_pop;
  logic  core_rsp_ready, core_rsp_error, fast_hit_response;
  logic bypass_launch;

  logic [READ_WIDTH-1:0] core_rsp_data;
  logic [READ_WIDTH-1:0] speculative_data [WAYS];
  function automatic logic [SI-1:0] cache_set(input logic [31:0] address,
      input logic indexed, input logic [31:0] index);
    if (indexed) return SI'(index);
    return SI'(address>>LB) ^ SI'(address>>(LB+SI));
  endfunction

  wire [SI-1:0] initial_pf_set = cache_set(prefetch_addr,
      windowed_q && prefetch_window_index_valid, prefetch_window_index);
  wire [31:0] reference_addr = prefetch_ref_addr;
  wire [31:0] reference_index = prefetch_ref_index;
  wire [31:0] reference_epoch = prefetch_ref_epoch;
  assign reference_next_epoch = reference_epoch + 32'd1;
  wire reference_index_valid = prefetch_ref_index_valid;
  wire [SI-1:0] next_pf_set = cache_set(reference_next_address,
      windowed_q && reference_index_valid, reference_index);
  logic [3:0] offer_read_set_match_q;
  logic offer_read_set_match_valid;
  logic [1:0] offer_current_set_matches;
  // 预取描述与读取快照组号并行比较，正常运行时直接以单级或门与 offer_capture 合并并寄存。
  assign offer_current_set_matches[0] = initial_pf_set == offer_set_q;
  assign offer_current_set_matches[1] = next_pf_set == offer_next_set_q;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      offer_read_set_match_q <= 4'b0;
    end else begin
      offer_read_set_match_q[0] <= offer_capture || offer_current_set_matches[0];
      offer_read_set_match_q[1] <= offer_capture || offer_current_set_matches[1];
      offer_read_set_match_q[2] <= !offer_capture || offer_current_set_matches[0];
      offer_read_set_match_q[3] <= !offer_capture || offer_current_set_matches[1];
    end
  end
  // 保存采样边沿的复位状态，未知复位恢复期间仍按快照字段计算四态结果。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) offer_read_set_match_valid <= 1'b0;
    else offer_read_set_match_valid <= rst_n;
  end
  logic incoming_lookup_ready, next_lookup_ready;
  always_comb begin
    case (offer_read_set_match_valid)
      1'b0, 1'b1: begin
        incoming_lookup_ready = offer_fresh_q ?
            (incoming_snapshot_valid && offer_read_set_match_q[0]) :
            (incoming_hold_snapshot_valid && offer_read_set_match_q[2]);
        next_lookup_ready = offer_fresh_q ?
            (next_snapshot_valid && offer_read_set_match_q[1]) :
            (next_hold_snapshot_valid && offer_read_set_match_q[3]);
      end
      default: begin
        incoming_lookup_ready = offer_fresh_q ?
            (incoming_snapshot_valid && incoming_snapshot_set == offer_set_q) :
            (incoming_hold_snapshot_valid && incoming_hold_snapshot_set == offer_set_q);
        next_lookup_ready = offer_fresh_q ?
            (next_snapshot_valid && next_snapshot_set == offer_next_set_q) :
            (next_hold_snapshot_valid && next_hold_snapshot_set == offer_next_set_q);
      end
    endcase
  end

  // 地址范围比较共享操作数列表；正式请求地址使用八位分组比较，其余范围使用分段减法。
  // 每对端口依次比较下界和上界，最后两项分别检查普通填充和旁路填充的起点。
  assign range_i_a = {{demand_addr[31:p_read_shift], {p_read_shift{1'b0}}}, select_line_base,
      reference_next_address, reference_next_address, prefetch_addr, prefetch_addr,
      demand_addr, demand_addr, pf_addr, pf_addr, req_addr, req_addr};
  for (genvar range_port = 0; range_port < 12; range_port++) begin : g_address_range
    assign range_i_b[range_port] = range_port < 10 && (range_port % 2) != 0 ? end_q : base_q;
    if (range_port >= 2 && range_port <= 5) begin : g_range_bypass
      // 端口 2/3 对应的预取地址已在入队时通过 offer_in_range 校验；
      // 端口 4/5 对应的缺失地址范围已寄存于 demand_range，无需重复比较。
      assign range_below[range_port] = (range_port == 3 || range_port == 5) ? 1'b1 : 1'b0;
      assign unused_range_equal[range_port] = 1'b0;
    end else begin : g_range_cmp
      assign range_below[range_port] = range_i_a[range_port] < range_i_b[range_port];
      assign unused_range_equal[range_port] = 1'b0;
    end
  end
  if (LINE_BYTES > 0 && (LINE_BYTES & (LINE_BYTES-1)) == 0) begin : g_reference_line
    conv_cache_next_line #(.p_line_shift($clog2(LINE_BYTES))) u_reference_next (
      .i_address(reference_addr), .o_address(reference_next_address),
      .o_carry(unused_reference_next_carry)
    );
  end else begin : g_reference_bytes
    assign {unused_reference_next_carry, reference_next_address} =
      {1'b0, reference_addr} + {1'b0, 32'(LINE_BYTES)};
  end

  // 缓存空闲判定全部使用单比特寄存标志，仅需两级 LUT5/LUT2 完成 cfg_ready 归并。
  logic [9:0] complete_idle_busy;
  logic [1:0] idle_group_zero;
  logic cfg_ready_int;
  assign complete_idle_busy = {
    !fill_is_idle_q, !fg_is_idle_q, clearing, !pf_empty_q, pf_active_valid,
    offer_valid, !outstanding_empty_q, !request_empty_q, !response_empty_q, select_stage_valid
  };
  assign idle_group_zero[0] = (complete_idle_busy[4:0] == 5'b0);
  assign idle_group_zero[1] = (complete_idle_busy[9:5] == 5'b0);
  assign cfg_ready_int = &idle_group_zero;
  assign cfg_ready = cfg_ready_int;
  localparam int WAY_DEPTH = SETS * (LINE_BYTES/4);
  localparam int WAY_AW = $clog2(WAY_DEPTH);
  localparam int RAM_BANK_SHIFT = $clog2((BUS_WIDTH > READ_WIDTH ? BUS_WIDTH : READ_WIDTH)/32);
  wire [WAY_AW-1:0] speculative_address = WAY_AW'((32'(lookup_read_set) * (LINE_BYTES/4)) +
      (32'(lookup_read_word) & (LINE_BYTES/4-1)));
  wire [WAY_AW-1:0] fill_word_address = WAY_AW'((32'(fill_set) * (LINE_BYTES/4)) +
      ((span_addr >> 2) & (LINE_BYTES/4-1)));

  logic [WAYS-1:0] metadata_lookup_valid_next;
  logic lookup_saved_fill_set_match;
  logic [1:0] lookup_candidate_select;
  logic metadata_enable, metadata_fill_good;
  // 请求查询与响应独立于填充调度，所有数组保持原来的位置和采样边沿。
  conv_cache_request_path #(
    .p_sets(SETS), .p_ways(WAYS), .p_line_bytes(LINE_BYTES),
    .p_bus_width(BUS_WIDTH), .p_read_width(READ_WIDTH), .p_demand_depth(DEMAND_DEPTH),
    .p_set_width(SI), .p_line_shift(LB), .p_word_width(WB), .p_way_width(WI),
    .p_preview_request(p_preview_request)
  ) u_request_path (
    .clk(clk), .rst_n(rst_n),
    .i_cfg_valid(cfg_valid), .i_cfg_ready(cfg_ready_int),
    .i_req_valid(req_valid), .o_req_ready(req_ready),
    .i_preview_valid(preview_valid), .i_preview_addr(preview_addr),
    .i_preview_index_valid(preview_index_valid), .i_preview_index(preview_index),
    .i_req_addr(req_addr), .i_req_geometry(req_geometry),
    .i_req_event_first(req_event_first), .o_rsp_valid(rsp_valid),
    .i_rsp_ready(rsp_ready), .o_rsp_data(rsp_data),
    .o_rsp_success(rsp_success),
    .o_rsp_failure(rsp_failure), .i_req_window_index_valid(req_window_index_valid),
    .i_req_window_index(req_window_index), .i_req_window_epoch(req_window_epoch),
    .i_req_window_rank(req_window_rank), .i_req_window_progress(req_window_progress),
    .i_fg_state(fg_state), .i_fill_state(fill_state),
    .i_configured(configured), .i_clearing(clearing),
    .i_clear_set(clear_set), .i_base_q(base_q),
    .i_end_q(end_q), .i_bypass_q(bypass_q),
    .i_windowed_q(windowed_q), .i_lookup_tag(lookup_tag),
    .i_valid_lookup(valid_lookup), .i_request_tag_raw(request_tag_raw),
    .i_request_valid_raw(request_valid_raw_by_way), .i_demand_addr(demand_addr),
    .i_demand_set(demand_set), .i_response_error(response_error),
    .i_demand_filled(demand_filled), .i_demand_fill_set(demand_fill_set),
    .i_demand_fill_way(demand_fill_way), .o_lookup_addr(lookup_addr),
    .o_lookup_set(lookup_set), .o_lookup_candidate_set(lookup_candidate_set),
    .o_lookup_input_set(lookup_input_set), .o_lookup_hit(lookup_hit),
    .o_work_tag_hits(work_tag_hits), .o_demand_tag_hits(demand_tag_hits),
    .o_lookup_way(lookup_way), .o_req_fire(req_fire),
    .o_lookup_range(lookup_range), .o_work_range(work_range),
    .i_demand_range(demand_range),
    .i_fill_set(fill_set), .i_select_set(select_set), .i_fill_success(fill_success), .i_fill_way(fill_way),
    .i_select_launch(select_launch), .i_range_below(range_below),
    .i_ram_wen(fill_is_data_q), .o_spec_read_conflict(spec_read_conflict),
    .i_ram_rdata(ram_rdata), .i_span_rsp_valid(span_rsp_valid),
    .i_span_rsp_ready(span_rsp_ready), .i_span_last(span_last),
    .i_span_addr(span_addr), .i_request_queue(request_queue),
    .o_incoming_request(incoming_request), .o_work_request(work_request),
    .o_processing_request(processing_request), .o_lookup_input_valid(lookup_input_valid),
    .o_preview_active(preview_active), .o_preview_source_select(preview_source_select),
    .o_lookup_read_set(lookup_read_set),
    .o_lookup_snapshot_set(lookup_snapshot_set), .o_lookup_read_word(lookup_read_word),
    .o_lookup_snapshot_valid(lookup_snapshot_valid), .o_lookup_ready(lookup_ready),
    .o_work_lookup_ready(work_lookup_ready), .o_demand_lookup_ready(demand_lookup_ready),
    .o_demand_word_matches_q(demand_word_matches_q), .i_saved_response_data(response_queue_data[response_head]),
    .i_saved_response_error(response_queue_error[response_head]), .i_request_head(request_head),
    .i_request_count(request_count),
    .i_response_count(response_count), .i_outstanding_count(outstanding_count),
    .i_request_empty(request_empty_q), .i_request_one(request_one_q),
    .i_request_many(request_many_q), .i_response_empty(response_empty_q),
    .i_response_has_space(response_has_space_q),
    .i_outstanding_empty(outstanding_empty_q),
    .i_outstanding_has_space(outstanding_has_space_q),
    .i_fill_is_idle(fill_is_idle_q), .i_fg_is_idle(fg_is_idle_q),
    .o_accepted_request(accepted_request), .o_consumed_response(consumed_response),
    .o_request_push(request_push), .o_request_pop(request_pop),
    .o_response_push(response_push), .o_response_pop(response_pop),
    .o_core_rsp_ready(core_rsp_ready), .o_core_rsp_error(core_rsp_error),
    .o_fast_hit_response(fast_hit_response), .i_bypass_launch(bypass_launch),
    .o_core_rsp_data(core_rsp_data), .i_speculative_data(speculative_data),
    .i_speculative_address(speculative_address), .i_fill_word_address(fill_word_address),
    .i_metadata_enable(metadata_enable), .i_metadata_fill_good(metadata_fill_good),
    .o_lookup_candidate_select(lookup_candidate_select), .i_lookup_valid_next(metadata_lookup_valid_next),
    .o_lookup_saved_fill_set_match(lookup_saved_fill_set_match)
  );

  assign hint_pending=hint_pending_q;
  assign pf_pending=pf_active_valid;
  logic prefetch_ready_int;
  assign prefetch_ready_int = prefetch_en_q && !cfg_valid && (!offer_valid || offer_consume);
  assign offer_capture = prefetch_valid && prefetch_ready_int;
  assign offer_consume = offer_valid && offer_checked && incoming_lookup_ready &&
      (!offer_next_fragment_q || next_lookup_ready) &&
      (offer_duplicate_q || !offer_in_range_q || pf_has_space_q);
  assign pf_push = offer_consume && !offer_duplicate_q && offer_in_range_q;
  assign pf_retire_ready = pf_pending && (pf_hit || pf_in_flight || select_prefetch_launch);
  assign pf_pop=pf_pending && pf_retire_q;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) pf_retire_q <= 1'b0;
    else if (cfg_valid && cfg_ready_int) pf_retire_q <= 1'b0;
    else pf_retire_q <= pf_retire_ready;
  end
  assign fill_complete=fill_is_data_q && span_rsp_valid && span_last;
  assign fill_success=fill_complete && !fill_bad && !span_error;
  logic completion_tag_matches, work_completion_tag_matches;
  logic fill_eq_demand_comb, fill_eq_work_comb, fill_matches_demand_q;
  // 填充地址与需求/工作地址的匹配提前在时钟边沿寄存，彻底缩短 fill_set 到 select_launch 的组合路径。
  conv_cache_snapshot_equal #(.p_width(32-LB)) u_completion_tag (
    .i_a(demand_addr[31:LB]), .i_b(fill_addr[31:LB]),
    .o_equal(completion_tag_matches)
  );
  conv_cache_snapshot_equal #(.p_width(32-LB)) u_work_completion_tag (
    .i_a(work_request.address[31:LB]), .i_b(fill_addr[31:LB]),
    .o_equal(work_completion_tag_matches)
  );
  assign fill_eq_demand_comb = completion_tag_matches && (bypass_q || demand_set == fill_set);
  assign fill_eq_work_comb = work_completion_tag_matches &&
      (bypass_q || work_request.set_index == fill_set);
  always_ff @(posedge clk) begin
    fill_matches_demand_q <= req_fire ? fill_eq_work_comb : fill_eq_demand_comb;
  end
  assign completing_demand = fill_success && fg_state == FG_MISS && fill_matches_demand_q;

  // 逻辑位置保留预取优先次序；物理位置只在接收新描述时写入数据。
  // 移除非队首项时交换位置映射，整个描述不经过复制多路选择器。
  assign pf_push_slot = pf_slot_map_q[pf_tail];
  assign pf_pop_slot = pf_slot_map_q[pf_pick];
  // 代次比较与需求接收及预取写入同时保存，选择活动项时直接读取比较结果。
  conv_cache_snapshot_equal #(.p_width(32)) u_offer_work_epoch (
    .i_a(pf_offer_epoch), .i_b(processing_request.epoch), .o_equal(pf_offer_matches_work)
  );
  conv_cache_snapshot_equal #(.p_width(32)) u_offer_demand_epoch (
    .i_a(pf_offer_epoch), .i_b(demand_epoch), .o_equal(pf_offer_matches_demand)
  );
  for (genvar slot=0; slot<PF_DEPTH; slot++) begin : g_prefetch_valid
    logic slot_work_epoch_matches, slot_epoch_next;
    conv_cache_snapshot_equal #(.p_width(32)) u_slot_work_epoch (
      .i_a(prefetch_keys_o_rd_data[slot][31:0]), .i_b(processing_request.epoch),
      .o_equal(slot_work_epoch_matches)
    );
    conv_cache_prefetch_epoch_value u_epoch_value (
      .i_push(pf_push && pf_push_slot == PF_AW'(slot)), .i_fire(req_fire),
      .i_offer_work(pf_offer_matches_work), .i_offer_demand(pf_offer_matches_demand),
      .i_slot_work(slot_work_epoch_matches), .o_value(slot_epoch_next)
    );
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        pf_slot_valid[slot] <= 1'b0;
        pf_physical_valid_q[slot] <= 1'b0;
        pf_epoch_matches[slot] <= 1'b0;
        pf_slot_map_q[slot] <= PF_AW'(slot);
      end else if (cfg_valid && cfg_ready_int) begin
        pf_slot_valid[slot] <= 1'b0;
        pf_physical_valid_q[slot] <= 1'b0;
        pf_epoch_matches[slot] <= 1'b0;
        pf_slot_map_q[slot] <= PF_AW'(slot);
      end else begin
        if (pf_pop && pf_head == PF_AW'(slot)) pf_slot_valid[slot] <= 1'b0;
        if (pf_push && pf_tail == PF_AW'(slot)) pf_slot_valid[slot] <= 1'b1;
        if (pf_pop && pf_pop_slot == PF_AW'(slot)) pf_physical_valid_q[slot] <= 1'b0;
        if (pf_push && pf_push_slot == PF_AW'(slot)) pf_physical_valid_q[slot] <= 1'b1;
        // 同周期接收新需求和新预取时，比较两份新代次；其余有效项跟随需求代次更新。
        if (pf_push && pf_push_slot == PF_AW'(slot))
          pf_epoch_matches[slot] <= slot_epoch_next;
        else if (req_fire)
          pf_epoch_matches[slot] <= slot_epoch_next;
        if (pf_pop && pf_pick != pf_head) begin
          if (pf_head == PF_AW'(slot)) pf_slot_map_q[slot] <= pf_slot_map_q[pf_pick];
          else if (pf_pick == PF_AW'(slot)) pf_slot_map_q[slot] <= pf_slot_map_q[pf_head];
        end
      end
    end
  end
  assign prefetch_keys_i_wr_en = pf_push;
  assign prefetch_keys_i_wr_addr = pf_push_slot;
  assign prefetch_keys_i_wr_data = {pf_offer_addr, pf_offer_epoch};
`ifdef ASIC_SYNTHESIS
  // 每个物理槽位保存一份地址和代次，固定槽位比较与活动项读取共享内容。
  // 异步读取保持当前周期的选择结果，写入仍只发生在预取入队时。
  logic [63:0] prefetch_key_entries [PF_DEPTH];
  always_ff @(posedge clk) begin
    if (prefetch_keys_i_wr_en)
      prefetch_key_entries[prefetch_keys_i_wr_addr] <= prefetch_keys_i_wr_data;
  end
  for (genvar key_slot=0; key_slot<PF_DEPTH; key_slot++) begin : g_prefetch_key_output
    assign prefetch_keys_o_rd_data[key_slot] = prefetch_key_entries[key_slot];
  end
  assign pf_selected_keys = prefetch_key_entries[pf_read_slot];
`else
  assign prefetch_keys_i_wr_mask = 1'b1;
  // 活动预取项使用独立读取端口，固定位置比较继续并行读取各项关键字段。
  // 两份存储共用同一写入事件，同步接收寄存级并入行为级块存储器读取。
  regfile #(
    .p_data_width(64), .p_depth(PF_DEPTH), .p_addr_width(PF_AW),
    .p_write_unit(64), .p_read_ports(1), .p_sync_read(1'b0)
  ) u_prefetch_selected (
    .clk(clk), .i_wr_en(prefetch_keys_i_wr_en), .i_wr_addr(prefetch_keys_i_wr_addr),
    .i_wr_data(prefetch_keys_i_wr_data), .i_wr_mask(prefetch_keys_i_wr_mask),
    .i_rd_en(1'b1), .i_rd_addr(pf_read_slot), .o_rd_data(pf_selected_keys)
  );
  // 固定槽位直接保存比较字段，各槽位只在自身接收预取描述时更新。
  for (genvar slot=0; slot<PF_DEPTH; slot++) begin : g_fixed_prefetch_key
    always_ff @(posedge clk) begin
      if (prefetch_keys_i_wr_en && prefetch_keys_i_wr_addr == PF_AW'(slot))
        prefetch_keys_o_rd_data[slot] <= prefetch_keys_i_wr_data;
    end
  end
`endif
  assign prefetch_payload_i_wr_en = pf_push;
  assign prefetch_payload_i_wr_addr = pf_push_slot;
  assign prefetch_payload_i_wr_data = {pf_offer_index_valid, pf_offer_index, pf_offer_rank};
  assign prefetch_payload_i_wr_mask = 1'b1;
  assign prefetch_payload_i_rd_en = 1'b1;
  assign prefetch_payload_i_rd_addr = pf_read_slot;
  // 缓存行释放序号与索引独立存储，原有接收寄存级并入释放序号的块 RAM。
  // 两个存储体共用地址和写使能，完整保留每项 65 位描述及其读取周期。
  assign prefetch_rank_i_wr_en = prefetch_payload_i_wr_en;
  assign prefetch_rank_i_wr_addr = prefetch_payload_i_wr_addr;
  assign prefetch_rank_i_wr_data = prefetch_payload_i_wr_data[31:0];
  assign prefetch_rank_i_wr_mask = prefetch_payload_i_wr_mask;
  assign prefetch_rank_i_rd_en[0] = prefetch_payload_i_rd_en;
  assign prefetch_rank_i_rd_addr[0] = prefetch_payload_i_rd_addr;
  assign prefetch_payload_o_rd_data[31:0] = prefetch_rank_o_rd_data[0];
  regfile #(
    .p_data_width(32), .p_depth(PF_DEPTH), .p_addr_width(PF_AW),
    .p_write_unit(32), .p_read_ports(1), .p_sync_read(1'b0)
  ) u_prefetch_rank (
    .clk(clk), .i_wr_en(prefetch_rank_i_wr_en), .i_wr_addr(prefetch_rank_i_wr_addr),
    .i_wr_data(prefetch_rank_i_wr_data), .i_wr_mask(prefetch_rank_i_wr_mask),
    .i_rd_en(prefetch_rank_i_rd_en), .i_rd_addr(prefetch_rank_i_rd_addr),
    .o_rd_data(prefetch_rank_o_rd_data)
  );
  assign prefetch_index_i_wr_en = prefetch_payload_i_wr_en;
  assign prefetch_index_i_wr_addr = prefetch_payload_i_wr_addr;
  assign prefetch_index_i_wr_data = prefetch_payload_i_wr_data[64:32];
  assign prefetch_index_i_wr_mask = prefetch_payload_i_wr_mask;
  assign prefetch_index_i_rd_en[0] = prefetch_payload_i_rd_en;
  assign prefetch_index_i_rd_addr[0] = prefetch_payload_i_rd_addr;
  assign prefetch_payload_o_rd_data[64:32] = prefetch_index_o_rd_data[0];
  regfile #(
    .p_data_width(33), .p_depth(PF_DEPTH), .p_addr_width(PF_AW),
    .p_write_unit(33), .p_read_ports(1), .p_sync_read(1'b0)
  ) u_prefetch_index (
    .clk(clk), .i_wr_en(prefetch_index_i_wr_en), .i_wr_addr(prefetch_index_i_wr_addr),
    .i_wr_data(prefetch_index_i_wr_data), .i_wr_mask(prefetch_index_i_wr_mask),
    .i_rd_en(prefetch_index_i_rd_en), .i_rd_addr(prefetch_index_i_rd_addr),
    .o_rd_data(prefetch_index_o_rd_data)
  );
  // 从队首开始循环查找第一个代次匹配项，无匹配时选择队首。
  // 固定逻辑位置只检查一次代次，各位置并行检查循环次序中更早的匹配项。
  for (genvar slot = 0; slot < PF_DEPTH; slot++) begin : g_prefetch_match
    assign pf_current_by_slot[slot] = pf_slot_valid[slot] &&
        pf_epoch_matches[pf_slot_map_q[slot]];
  end
  logic [PF_DEPTH-1:0] prefetch_priority_i_match, prefetch_priority_o_select;
  logic [PF_AW-1:0] prefetch_priority_i_head;
  // 队首以后的首个匹配项和全队列首个匹配项并行计算，末级决定循环次序。
  assign prefetch_priority_i_match = pf_current_by_slot;
  assign prefetch_priority_i_head = pf_head;
  assign pf_pick_by_slot = prefetch_priority_o_select;
  conv_cache_prefetch_priority #(.p_depth(PF_DEPTH), .p_address_width(PF_AW)) u_prefetch_priority (
    .i_match(prefetch_priority_i_match), .i_head(prefetch_priority_i_head),
    .o_select(prefetch_priority_o_select)
  );
  for (genvar bit_index = 0; bit_index < PF_AW; bit_index++) begin : g_prefetch_encode
    logic [PF_DEPTH-1:0] logical_bits, physical_bits;
    for (genvar slot = 0; slot < PF_DEPTH; slot++) begin : g_slot
      localparam logic [PF_AW-1:0] p_slot = PF_AW'(slot);
      assign logical_bits[slot] = pf_pick_by_slot[slot] && p_slot[bit_index];
      assign physical_bits[slot] = pf_pick_by_slot[slot] && pf_slot_map_q[slot][bit_index];
    end
    localparam int p_groups = (PF_DEPTH+2)/3;
    logic [p_groups-1:0] physical_groups;
    // 每组最多合并三个候选，物理槽号经过两级归并进入存储器读地址。
    for (genvar group_index = 0; group_index < p_groups; group_index++) begin : g_physical
      localparam int p_low = 3*group_index;
      localparam int p_count = PF_DEPTH-p_low<3 ? PF_DEPTH-p_low : 3;
      assign physical_groups[group_index] = |physical_bits[p_low+:p_count];
    end
    assign pf_pick_comb[bit_index] = |logical_bits;
    assign pf_read_slot[bit_index] = |physical_groups;
  end

  assign pf_set = cache_set(pf_addr, windowed_q && pf_index_valid, pf_index);

  logic prefetch_fill_tag_match;
  // 预取地址和在途填充地址按独立分组比较，末级只合并相等结果。
  conv_cache_snapshot_equal #(.p_width(32-LB)) u_prefetch_fill_tag (
    .i_a(pf_addr[31:LB]), .i_b(fill_addr[31:LB]), .o_equal(prefetch_fill_tag_match)
  );
  always_comb begin
    pf_hit_raw=0;
    for (int w=0;w<WAYS;w++)
      if (pf_lookup_ready && valid_prefetch[w] && pf_tag[w]==pf_addr[31:LB]) pf_hit_raw=1;
    pf_in_flight=!fill_is_idle_q && prefetch_fill_tag_match;
  end
  logic [1:0][WAYS+PF_DEPTH-1:0] offer_duplicate_valid;
  logic [1:0][WAYS+PF_DEPTH-1:0][31-LB:0] offer_duplicate_tag;
  for (genvar way=0; way<WAYS; way++) begin : g_offer_duplicate_way
    assign offer_duplicate_valid[0][way] = valid_incoming[way];
    assign offer_duplicate_valid[1][way] = valid_next[way];
    assign offer_duplicate_tag[0][way] = incoming_tag[way];
    assign offer_duplicate_tag[1][way] = next_tag[way];
  end
  for (genvar slot=0; slot<PF_DEPTH; slot++) begin : g_offer_duplicate_slot
    assign offer_duplicate_valid[0][WAYS+slot] = pf_physical_valid_q[slot];
    assign offer_duplicate_valid[1][WAYS+slot] = pf_physical_valid_q[slot];
    assign offer_duplicate_tag[0][WAYS+slot] = prefetch_keys_o_rd_data[slot][63:32+LB];
    assign offer_duplicate_tag[1][WAYS+slot] = prefetch_keys_o_rd_data[slot][63:32+LB];
  end
  // 两个片段分别完成标签归并，选择条件只参与最终一位重复标志。
  conv_cache_offer_duplicate #(.p_tag_width(32-LB), .p_entries(WAYS+PF_DEPTH)) u_offer_duplicate (
    .i_fill_active(!fill_is_idle_q), .i_fill_tag(fill_addr[31:LB]),
    .i_offer_tag({offer_next_addr_q[31:LB], offer_addr_q[31:LB]}),
    .i_valid(offer_duplicate_valid), .i_tag(offer_duplicate_tag),
    .i_next_fragment(offer_next_fragment_q),
    .o_choose_next(offer_choose_next), .o_duplicate(pf_duplicate)
  );

  assign pf_offer_addr = offer_select_next_q ? offer_next_addr_q : offer_addr_q;
  assign pf_offer_epoch = offer_select_next_q ? offer_next_epoch_q : offer_epoch_q;
  assign pf_offer_rank = offer_select_next_q ? offer_next_rank_q : offer_rank_q;
  assign pf_offer_index = offer_select_next_q ? offer_next_index_q : offer_index_q;
  assign pf_offer_index_valid = offer_select_next_q ? offer_next_index_valid_q : offer_index_valid_q;

  wire demand_candidate = !bypass_q && fg_state==FG_MISS &&
      demand_range && !completing_demand;
  always_comb begin
    // Payload selection depends on registered ownership. Handshake readiness
    // only determines whether the sampled candidate becomes valid.
    candidate_prefetch = !demand_candidate;
    candidate_addr = candidate_prefetch ? pf_addr : demand_addr;
    candidate_set = candidate_prefetch ? pf_set : demand_set;
    candidate_epoch = candidate_prefetch ? pf_epoch : demand_epoch;
    candidate_window_rank = candidate_prefetch ? pf_window_rank : demand_window_rank;
    candidate_progress = demand_progress;
    candidate_rank = (!candidate_prefetch && hint_pending_q &&
        hint_tag==demand_addr[31:LB] && hint_effective_valid) ? hint_effective_value : INF;
    select_launch_candidate=0;
    if (configured && !clearing && !(cfg_valid && cfg_ready_int) &&
        fill_is_idle_q) begin
      if (demand_candidate) select_launch_candidate=1;
      else if (pf_pending && pf_match_ready && !pf_in_flight && !req_fire)
               select_launch_candidate=1;
    end
  end

  logic select_demand_address_matches, select_prefetch_address_matches;
  // 完整地址分别形成比较结果，快照保持和发送控制共用单比特身份匹配。
  conv_cache_snapshot_equal #(.p_width(32)) u_demand_address (
    .i_a(demand_addr), .i_b(select_addr), .o_equal(select_demand_address_matches)
  );
  conv_cache_snapshot_equal #(.p_width(32)) u_prefetch_address (
    .i_a(pf_addr), .i_b(select_addr), .o_equal(select_prefetch_address_matches)
  );
  logic select_fill_capacity_ready, select_prefetch_ready, select_demand_ready;
  logic select_victim_conflict;
  logic select_request_set_match, select_hint_busy;
  logic select_fill_busy;
  wire metadata_fill;

  // 请求组号、提示冲突和命中结果并行准备，需求接收只在最后一级参与选择。
  // 预取同时检查同组访问和需求缺失，普通填充只检查同组访问。
  conv_cache_lookup_set_match #(.p_set_width(SI)) u_selected_request_set (
    .i_bypass(bypass_q), .i_miss(fg_state == FG_MISS),
    .i_fill_set(demand_fill_set), .i_demand_set(demand_set),
    .i_work_set(work_request.set_index), .i_select_set(select_set),
    .o_match(select_request_set_match)
  );
  assign select_hint_busy = hint_pending_q && hint_effective_valid && hint_set == select_set;
  always_comb begin
    // 填充发射仅在 fill_is_idle_q 时触发，切断 rready/span_rsp_valid/fill_success 到 select_launch 的同拍组合链。
    select_fill_capacity_ready = select_stage_valid && select_decision_valid && fill_is_idle_q;
`ifndef SYNTHESIS
    if ((^{fill_state, fill_success}) === 1'bx)
      select_fill_capacity_ready = select_stage_valid && select_decision_valid &&
          !(metadata_fill && fill_set == select_set) && (fill_is_idle_q || fill_success);
`endif
  end
  // 前台处于缺失等待时优先服务需求填充，避免预取发射依赖 demand_tag_hits 的受害路冲突链。
  // 发射容量已限定在 fill_is_idle_q，故 pf_in_flight 必为 0，省去 28 位在途比较器进入 select_launch。
  conv_cache_metadata_eligibility #(.p_conditions(5)) u_prefetch_launch_ready (
    .i_conditions({pf_pending, pf_match_ready, select_prefetch_address_matches,
        !pf_hit, fg_state != FG_MISS}), .o_eligible(select_prefetch_ready)
  );
  logic select_demand_snapshot_ready, select_demand_request_ready;
  // 复用请求路径已寄存的组号匹配结果（demand_lookup_ready），消除重复的组号比较器。
  assign select_demand_snapshot_ready = bypass_q || demand_lookup_ready;
  assign select_demand_request_ready = fg_state == FG_MISS &&
      select_demand_address_matches && demand_range;
  always_comb begin
    // 发射容量已限定在 fill_is_idle_q，completing_demand 必为 0，彻底切断 rready/fill_success 链。
    select_demand_ready = select_demand_request_ready &&
        select_demand_snapshot_ready;
`ifndef SYNTHESIS
    if ((^{fg_state, bypass_q}) === 1'bx)
      select_demand_ready = fg_state == FG_MISS && select_demand_address_matches &&
          (bypass_q || lookup_ready) && lookup_range && !completing_demand;
`endif
  end
  logic [WAYS-1:0] demand_selected_victim;
  // 命中路号与目标路直接比较，保留较高路号优先的选择次序。
  for (genvar victim_way = 0; victim_way < WAYS; victim_way++) begin : g_victim_match
    logic higher_way_hit;
    if (victim_way == WAYS-1) begin : g_last
      assign higher_way_hit = 1'b0;
    end else begin : g_lower
      assign higher_way_hit = |demand_tag_hits[WAYS-1:victim_way+1];
    end
    assign demand_selected_victim[victim_way] = demand_tag_hits[victim_way] &&
        !higher_way_hit && select_way == WI'(victim_way);
  end
  logic demand_victim_eligible, bypass_victim_eligible, victim_conflict_parallel;
  conv_cache_metadata_eligibility u_demand_victim (
    .i_conditions({fg_state == FG_MISS, 1'b1, !bypass_q,
        select_set == demand_set, 1'b1}), .o_eligible(demand_victim_eligible)
  );
  conv_cache_metadata_eligibility #(.p_conditions(6)) u_bypass_victim (
    .i_conditions({fg_state == FG_MISS, 1'b1, bypass_q, demand_filled,
        select_set == demand_fill_set, select_way == demand_fill_way}),
    .o_eligible(bypass_victim_eligible)
  );
  conv_cache_victim_qualification #(.p_ways(WAYS)) u_victim_qualification (
    .i_demand_eligible(demand_victim_eligible), .i_bypass_eligible(bypass_victim_eligible),
    .i_selected_hits(demand_selected_victim), .i_lookup_ready(demand_lookup_ready),
    .o_conflict(victim_conflict_parallel)
  );
  // 受影响缓存行的身份预先归并，查询就绪只控制最终冲突结果。
  always_comb begin
    select_victim_conflict = victim_conflict_parallel;
`ifndef SYNTHESIS
    // 未知地址与命中结果使用逐路选择的四态结果。
    if ((^{fg_state, bypass_q, demand_tag_hits, demand_lookup_ready,
           select_way, demand_fill_way, select_set, lookup_set}) === 1'bx) begin
      select_victim_conflict = fg_state == FG_MISS && lookup_hit &&
          select_set == lookup_set && select_way == lookup_way;
    end
`endif
  end
  // 两类请求独立合并资格：预取发射已限定在非 FG_MISS 状态，需求发射已限定在 !lookup_hit，
  // 两者均不可能与 FG_MISS 命中受害路冲突，从而切断 demand_tag_hits 到 select_launch 的组合链。
  conv_cache_select_launch u_select_launch (
    .i_capacity_ready(select_fill_capacity_ready), .i_victim_conflict(1'b0),
    .i_prefetch(select_prefetch), .i_prefetch_ready(select_prefetch_ready),
    .i_demand_ready(select_demand_ready), .i_hint_busy(select_hint_busy),
    .i_fire(req_fire), .i_set_match(select_request_set_match), .i_hit(lookup_hit),
    .o_launch(select_launch), .o_prefetch_launch(select_prefetch_launch)
  );
  always_comb begin
    select_way_next=0;farthest=select_ranks[0];
    for (int w=1;w<WAYS;w++)
      if (WAYS == 2 ? !rank_one_below_zero : select_ranks[w] >= farthest) begin
        farthest=select_ranks[w];select_way_next=WI'(w);
      end
    if (windowed_q)
      for (int w=WAYS-1;w>=0;w--)
        if (valid_select[w] &&
            ((select_epochs[w]!=EPOCH_W'(select_epoch) &&
              (!select_prefetch || select_epochs[w]!=EPOCH_W'(demand_epoch))) ||
             (select_epochs[w]==EPOCH_W'(select_epoch) && rank_before_progress[w]))) begin
          select_way_next=WI'(w);
        end
    for (int w=WAYS-1;w>=0;w--)
      if (!valid_select[w]) begin select_way_next=WI'(w);end
    ram_ren=(req_fire && lookup_range && lookup_hit) ||
            (fg_state==FG_MISS && lookup_hit);
  end
  // 缺失请求与预取分别准备完整填充地址，状态只选择对应地址。
  assign select_line_base=bypass_q ? {select_addr[31:p_read_shift],{p_read_shift{1'b0}}} : {select_addr[31:LB],{LB{1'b0}}};
  assign select_first=range_below[10] ? base_q : select_line_base;
  // 自然对齐的下一边界与张量上界并行计算，旁路只选择完整结果。
  for (genvar fill_mode=0; fill_mode<2; fill_mode++) begin : g_fill_end
    localparam int p_shift = fill_mode == 0 ? LB : p_read_shift;
    localparam int p_index_width = 32-p_shift;
    logic [p_index_width-1:0] line_index, next_line_index;
    logic line_before_limit, unused_limit_equal, unused_index_carry;
    assign line_index = fill_mode == 0 ? select_addr[31:p_shift] : demand_addr[31:p_shift];
    assign {unused_index_carry, next_line_index} =
      {1'b0, line_index} + (p_index_width + 1)'(1);
    assign line_before_limit = line_index < end_q[31:p_shift];
    assign unused_limit_equal = 1'b0;
    assign fill_line_before_limit[fill_mode] = line_before_limit;
    assign fill_end_candidates[fill_mode] = line_before_limit ?
        {next_line_index, {p_shift{1'b0}}} : end_q;
  end
  always_comb begin
    fill_candidate_end = bypass_q ? fill_end_candidates[1] : fill_end_candidates[0];
  end
  assign ram_wen=fill_is_data_q && span_rsp_valid;
`ifdef NPU_SIM_ASSERT
  assign ram_raddr=DA'((32'(lookup_way)*SETS+32'(lookup_set))*(LINE_BYTES/4)+
                  ((lookup_addr>>2)&(LINE_BYTES/4-1)));
  assign ram_waddr=DA'((32'(fill_way)*SETS+32'(fill_set))*(LINE_BYTES/4)+
                      ((span_addr>>2)&(LINE_BYTES/4-1)));
`endif
  for (genvar data_way=0; data_way<WAYS; data_way++) begin : g_data_way
    conv_sdp_ram #(.DEPTH(WAY_DEPTH),.AW(WAY_AW),.WRITE_WIDTH(BUS_WIDTH),.READ_WIDTH(READ_WIDTH)) u_data (
      .clk, .rd_en(!spec_read_conflict), .rd_addr(speculative_address), .rd_data(speculative_data[data_way]),
      .wr_en(ram_wen && fill_way==WI'(data_way)), .wr_addr(fill_word_address),
      .wr_data(span_data), .wr_strb(span_strb));
  end
  always_ff @(posedge clk) if (ram_ren) ram_rdata <= speculative_data[lookup_way];
  assign bypass_launch = bypass_q && fg_state==FG_MISS && !demand_filled && lookup_range &&
                       fill_is_idle_q && !select_stage_valid;
  wire [31:0] bypass_line_base = {demand_addr[31:p_read_shift], {p_read_shift{1'b0}}};
  wire [31:0] bypass_first = range_below[11] ? base_q : bypass_line_base;
  assign span_rsp_ready=fill_is_data_q;
  conv_axi_span_reader #(.BUS_WIDTH(BUS_WIDTH),.DMA_MAX_BYTES(DMA_MAX_BYTES),
    .MAX_REQUEST_BYTES(LINE_BYTES)) u_span(
    .clk,.rst_n,.req_valid(fill_state==F_REQ),.req_ready(span_req_ready),
    .req_addr(fill_first),
    .req_bytes({{(16-LB-1){1'b0}}, fill_bytes_q}),
    .rsp_valid(span_rsp_valid),.rsp_ready(span_rsp_ready),
    .rsp_word_addr(span_addr),.rsp_data(span_data),.rsp_strb(span_strb),
    .rsp_last(span_last),.rsp_error(span_error),
    .arvalid,.arready,.araddr,.arlen,.arsize,.arburst,.rvalid,.rready,.rdata,.rresp,.rlast);

  always_ff @(posedge clk) begin
    if (rst_n && !(cfg_valid && cfg_ready_int)) begin
      if (request_push) request_queue[request_tail] <= incoming_request;
      if (response_push) begin
        response_queue_data[response_tail] <= core_rsp_data;
        response_queue_error[response_tail] <= core_rsp_error;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      request_head<=0;request_tail<=0;request_count<=0;
      response_head<=0;response_tail<=0;response_count<=0;outstanding_count<=0;
      request_empty_q<=1'b1;request_one_q<=1'b0;request_many_q<=1'b0;
      response_empty_q<=1'b1;response_has_space_q<=1'b1;
      outstanding_empty_q<=1'b1;outstanding_has_space_q<=1'b1;

    end else if (cfg_valid && cfg_ready_int) begin
      request_head<=0;request_tail<=0;request_count<=0;
      response_head<=0;response_tail<=0;response_count<=0;outstanding_count<=0;
      request_empty_q<=1'b1;request_one_q<=1'b0;request_many_q<=1'b0;
      response_empty_q<=1'b1;response_has_space_q<=1'b1;
      outstanding_empty_q<=1'b1;outstanding_has_space_q<=1'b1;

    end else begin
      case ({accepted_request,consumed_response})
        2'b10: begin
          outstanding_count<=outstanding_count+1'b1;
          outstanding_empty_q<=1'b0;
          outstanding_has_space_q<=(outstanding_count+1'b1)<DQ_CW'(DEMAND_DEPTH);
        end
        2'b01: begin
          outstanding_count<=outstanding_count-1'b1;
          outstanding_empty_q<=(outstanding_count==DQ_CW'(1));
          outstanding_has_space_q<=1'b1;
        end
        default: ;
      endcase
      case ({request_push,request_pop})
        2'b10: begin
          request_count<=request_count+1'b1;
          request_empty_q<=1'b0;
          request_one_q<=(request_count==DQ_CW'(0));
          request_many_q<=(request_count>=DQ_CW'(1));
        end
        2'b01: begin
          request_count<=request_count-1'b1;
          request_empty_q<=(request_count==DQ_CW'(1));
          request_one_q<=(request_count==DQ_CW'(2));
          request_many_q<=(request_count>DQ_CW'(2));
        end
        default: ;
      endcase
      if (request_push) begin
        request_tail<=DEMAND_DEPTH==1 ? DQ_AW'(0) : request_tail+1'b1;
      end
      if (request_pop) request_head<=DEMAND_DEPTH==1 ? DQ_AW'(0) : request_head+1'b1;
      case ({response_push,response_pop})
        2'b10: begin
          response_count<=response_count+1'b1;
          response_empty_q<=1'b0;
          response_has_space_q<=(response_count+1'b1)<DQ_CW'(DEMAND_DEPTH);
        end
        2'b01: begin
          response_count<=response_count-1'b1;
          response_empty_q<=(response_count==DQ_CW'(1));
          response_has_space_q<=1'b1;
        end
        default: ;
      endcase
      if (response_push) begin
        response_tail<=DEMAND_DEPTH==1 ? DQ_AW'(0) : response_tail+1'b1;
      end
      if (response_pop) response_head<=DEMAND_DEPTH==1 ? DQ_AW'(0) : response_head+1'b1;
    end
  end

  assign metadata_enable=!(cfg_valid && cfg_ready_int);
  wire metadata_hit=req_fire && lookup_range && lookup_hit;
  assign metadata_fill=fill_is_data_q && span_rsp_valid && span_last;
  assign metadata_fill_good=metadata_fill && !(fill_bad || span_error);
`ifndef SYNTHESIS
  wire metadata_fill_bad=metadata_fill && (fill_bad || span_error);
`endif
  logic candidate_prefetch_busy, candidate_demand_busy;
  // 元数据冲突分别检查两个候选位置，再依据候选种类选择结果。
  assign candidate_prefetch_busy = (req_fire && lookup_set == pf_set) ||
      (metadata_fill && fill_set == pf_set) ||
      (hint_pending_q && hint_effective_valid && hint_set == pf_set);
  assign candidate_demand_busy = (req_fire && lookup_set == demand_set) ||
      (metadata_fill && fill_set == demand_set) ||
      (hint_pending_q && hint_effective_valid && hint_set == demand_set);
  assign candidate_metadata_busy = candidate_prefetch ? candidate_prefetch_busy : candidate_demand_busy;
  // 地址相等与提示、填充冲突并行准备，正式请求只参与末级冲突归并。
  assign select_fill_busy = metadata_fill && fill_set == select_set;
  conv_cache_select_busy #(.p_prefetch(1'b0)) u_snapshot_busy (
    .i_hint_busy(select_fill_busy || select_hint_busy), .i_fire(req_fire),
    .i_set_match(select_request_set_match), .i_hit(1'b0), .o_busy(select_metadata_busy)
  );
  // 各端口地址独立保存，异步复位仅清除对应的有效状态。
  always_ff @(posedge clk) begin
    if (!rst_n) begin
    end else begin
      pf_snapshot_set<=pf_set;
      incoming_snapshot_set<=initial_pf_set;
      next_snapshot_set<=next_pf_set;
      incoming_hold_snapshot_set<=offer_set_q;
      next_hold_snapshot_set<=offer_next_set_q;
      hint_snapshot_set<=hint_set;
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pf_snapshot_valid<=1'b0;
      incoming_snapshot_valid<=1'b0;
      next_snapshot_valid<=1'b0;
      hint_snapshot_valid<=1'b0;
      incoming_hold_snapshot_valid<=1'b0;
      next_hold_snapshot_valid<=1'b0;
    end else begin
      pf_snapshot_valid<=!(metadata_enable && metadata_fill_good && fill_set==pf_set);
      incoming_snapshot_valid<=!(metadata_enable && metadata_fill_good && fill_set==initial_pf_set);
      next_snapshot_valid<=!(metadata_enable && metadata_fill_good && fill_set==next_pf_set);
      incoming_hold_snapshot_valid<=!(metadata_enable && metadata_fill_good && fill_set==offer_set_q);
      next_hold_snapshot_valid<=!(metadata_enable && metadata_fill_good && fill_set==offer_next_set_q);
      hint_snapshot_valid<=!(metadata_enable && metadata_fill_good && fill_set==hint_set);
    end
  end
  logic pf_hit_checked_next;
  // 活动预取保持到退休；已准备的查询资格与本周期替换发送分别控制有效位。
  conv_cache_prefetch_check u_prefetch_check (
    .i_configure(cfg_valid && cfg_ready_int), .i_pending(pf_pending),
    .i_lookup_ready(pf_lookup_ready), .i_fill_busy(metadata_enable && metadata_fill),
    .i_fill_set_match(fill_set == pf_set), .i_launch(select_launch),
    .i_launch_set_match(select_set == pf_set), .o_next_checked(pf_hit_checked_next)
  );
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) pf_hit_checked <= 1'b0;
    else pf_hit_checked <= pf_hit_checked_next;
  end
  always_ff @(posedge clk) pf_hit_q <= pf_hit_raw;

  wire [31:0] metadata_hit_rank=windowed_q ? processing_request.rank : hint_next;
  wire [31:0] metadata_fill_rank=windowed_q ? fill_window_rank : fill_rank;
  logic metadata_work_ready, metadata_demand_ready;
  conv_cache_metadata_eligibility #(.p_conditions(4)) u_work_metadata_ready (
    .i_conditions({lookup_range, !bypass_q, fg_state != FG_MISS, work_lookup_ready}),
    .o_eligible(metadata_work_ready)
  );
  conv_cache_metadata_eligibility #(.p_conditions(4)) u_demand_metadata_ready (
    .i_conditions({lookup_range, !bypass_q, fg_state == FG_MISS, demand_lookup_ready}),
    .o_eligible(metadata_demand_ready)
  );
  // 每路元数据通过独立模块维护，调度器提供访问事件和对应地址。
  for (genvar metadata_way = 0; metadata_way < WAYS; metadata_way++) begin : g_metadata_way
    logic lookup_saved_fill_match;
    logic lookup_valid_raw, lookup_valid_saved;
    logic [31:LB] unused_lookup_tag_raw;

    logic [3:0][31:LB] lookup_source_tags;
    logic [3:0] lookup_source_valid;
    if (DEMAND_DEPTH == 1) begin : g_direct_lookup
      logic lookup_valid_next;
      logic [3:0] source_valid_next;
      logic valid_select_i_cfg_accept;
      logic [1:0] valid_select_i_foreground_state;
      logic valid_select_i_request_occupied, valid_select_i_request_fire;
      logic valid_select_i_input_valid, valid_select_i_preview_selected;
      logic [3:0] valid_select_i_source_valid;
      logic valid_select_i_address_valid, valid_select_i_saved_valid;
      assign lookup_saved_fill_match = lookup_saved_fill_set_match;
      assign valid_select_i_cfg_accept = cfg_valid && cfg_ready_int;
      assign valid_select_i_foreground_state = fg_state;
      assign valid_select_i_request_occupied = request_count[0];
      assign valid_select_i_request_fire = req_fire;
      assign valid_select_i_input_valid = lookup_input_valid;
      assign valid_select_i_preview_selected = preview_source_select;
      assign valid_select_i_source_valid = lookup_source_valid;
      assign valid_select_i_address_valid = lookup_valid_raw;
      assign valid_select_i_saved_valid = lookup_valid_saved;
      // 元数据的四个来源并行读取及转发，队列控制仅选择单比特结果。
      conv_cache_lookup_valid_select u_valid_select (
        .rst_n(rst_n), .i_cfg_accept(valid_select_i_cfg_accept),
        .i_foreground_state(valid_select_i_foreground_state),
        .i_request_occupied(valid_select_i_request_occupied),
        .i_request_fire(valid_select_i_request_fire),
        .i_input_valid(valid_select_i_input_valid),
        .i_preview_selected(valid_select_i_preview_selected),
        .i_source_valid(valid_select_i_source_valid),
        .i_address_valid(valid_select_i_address_valid),
        .i_saved_valid(valid_select_i_saved_valid), .o_valid(lookup_valid_next)
      );
      // 运行状态在同一边沿清除；未启用期间的读取结果由运行状态统一屏蔽。
      always_comb begin
        source_valid_next = lookup_source_valid;
      end
      assign metadata_lookup_valid_next[metadata_way] = lookup_valid_next;
    end else begin : g_queued_lookup
      assign lookup_saved_fill_match = lookup_saved_fill_set_match;
      assign metadata_lookup_valid_next[metadata_way] = lookup_valid_saved;
    end
    logic selected_metadata_ready, metadata_ready_parallel, metadata_bypass_ready;
    conv_cache_metadata_eligibility #(.p_conditions(4)) u_bypass_metadata_ready (
      .i_conditions({lookup_range, bypass_q, demand_lookup_ready,
          demand_filled && fg_state == FG_MISS && demand_fill_way == WI'(metadata_way)}),
      .o_eligible(metadata_bypass_ready)
    );
    // 各路提前准备元数据更新资格，请求事件在元数据存储的末级选择条件中生效。
    conv_cache_metadata_hit_select #(.p_ways(WAYS), .p_selected_way(metadata_way)) u_metadata_ready_select (
      .i_work_eligible(metadata_work_ready), .i_demand_eligible(metadata_demand_ready),
      .i_bypass_eligible(metadata_bypass_ready), .i_work_hits(work_tag_hits),
      .i_demand_hits(demand_tag_hits), .o_hit(metadata_ready_parallel)
    );
    always_comb begin
      selected_metadata_ready = metadata_ready_parallel;
    end
    conv_cache_metadata_way #(
      .p_sets(SETS), .p_demand_depth(DEMAND_DEPTH), .p_preview_request(p_preview_request), .p_set_width(SI),
      .p_line_shift(LB), .p_epoch_width(EPOCH_W)
    ) u_metadata (
      .clk(clk), .rst_n(rst_n),
      .i_cfg_accept(cfg_valid && cfg_ready_int), .i_configured(cache_active_q),
      .i_clearing(clearing), .i_bypass(bypass_q), .i_windowed(windowed_q),
      .i_metadata_enable(metadata_enable), .i_metadata_fill(metadata_fill),
      .i_metadata_fill_good(metadata_fill_good), .i_metadata_hit(selected_metadata_ready),
      .i_fill_active(!fill_is_idle_q),
      .i_fill_selected(fill_way == WI'(metadata_way)),
      .i_hit_selected(req_fire),
      .i_clear_set(clear_set), .i_fill_set(fill_set),
      .i_lookup_set(lookup_set), .i_candidate_set(candidate_set),
      .i_read_set({hint_set, select_set, offer_next_set_q, offer_set_q, pf_set, lookup_read_set}),
      .i_offer_tag_set({offer_capture ? next_pf_set : offer_next_set_q,
                        offer_capture ? initial_pf_set : offer_set_q}),
      .i_lookup_snapshot_set(lookup_snapshot_set),
      .i_lookup_candidate_set(lookup_candidate_set),
      .i_lookup_input_set(lookup_input_set),
      .i_lookup_candidate_select(lookup_candidate_select),
      .i_lookup_preview_selected(preview_source_select),
      .i_lookup_saved_fill_match(lookup_saved_fill_match),
      .i_fill_tag(fill_addr[31:LB]), .i_hint_tag(hint_tag),
      .i_fill_epoch(EPOCH_W'(fill_epoch)), .i_hit_epoch(EPOCH_W'(processing_request.epoch)),
      .i_fill_rank(metadata_fill_rank), .i_hit_rank(metadata_hit_rank),
      .i_hint_rank(hint_effective_value), .i_hint_resolved(hint_resolved),
      .i_hint_valid(hint_valid), .i_select_stage_valid(select_stage_valid),
`ifndef SYNTHESIS
      .i_lookup_unknown((^{fg_state, req_fire, request_count, req_valid,
                          request_head, lookup_candidate_set}) === 1'bx),
`endif
`ifdef NPU_SIM_ASSERT
      .i_tag_read_valid({hint_lookup_ready, next_lookup_ready, incoming_lookup_ready,
                         pf_lookup_ready, lookup_ready}),
      .i_select_metadata_busy(select_metadata_busy),
`endif
      .o_valid({valid_hint[metadata_way], valid_select[metadata_way], valid_next[metadata_way],
                valid_incoming[metadata_way], valid_prefetch[metadata_way], valid_lookup[metadata_way]}),
      .o_tags({hint_lookup_tag[metadata_way], next_tag[metadata_way], incoming_tag[metadata_way],
               pf_tag[metadata_way], lookup_tag[metadata_way]}),
      .o_lookup_tag_raw(unused_lookup_tag_raw),
      .o_request_tag_raw(request_tag_raw[metadata_way]),
      .o_request_valid_raw(request_valid_raw_by_way[metadata_way]),
      .o_lookup_valid_raw(lookup_valid_raw), .o_lookup_valid_saved(lookup_valid_saved),
      .o_lookup_source_tags(lookup_source_tags), .o_lookup_source_valid(lookup_source_valid),
      .o_epoch(select_epochs[metadata_way]), .o_rank(select_ranks[metadata_way])
    );
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) offer_valid <= 1'b0;
    else if (cfg_valid && cfg_ready_int) offer_valid <= 1'b0;
    else case ({offer_capture, offer_consume})
      2'b10: offer_valid <= 1'b1;
      2'b01: offer_valid <= 1'b0;
      default: ;
    endcase
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) offer_fresh_q <= 1'b0;
    else offer_fresh_q <= offer_capture;
  end
  // 标签比较先形成寄存结果，再控制队列内容的接收使能。
  // 候选字段保存在当前条目中，直到该条目被消费。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) offer_checked <= 1'b0;
    else if ((cfg_valid && cfg_ready_int) || offer_capture || offer_consume)
      offer_checked <= 1'b0;
    else if (offer_valid && incoming_lookup_ready &&
             (!offer_next_fragment_q || next_lookup_ready))
      offer_checked <= 1'b1;
    else offer_checked <= 1'b0;
  end
  always_ff @(posedge clk) begin
    offer_duplicate_q <= pf_duplicate;
    offer_select_next_q <= offer_choose_next;
    offer_in_range_q <= offer_choose_next ? offer_next_range_q : offer_range_q;
  end
  always_ff @(posedge clk) begin
    if (offer_capture) begin
      offer_addr_q <= prefetch_addr;
      offer_range_q <= !range_below[6] && range_below[7];
      offer_next_range_q <= !range_below[8] && range_below[9];
      offer_index_q <= prefetch_window_index;
      offer_epoch_q <= prefetch_window_epoch;
      offer_rank_q <= prefetch_window_rank;
      offer_index_valid_q <= prefetch_window_index_valid;
      offer_next_fragment_q <= prefetch_next_fragment;
      offer_next_addr_q <= reference_next_address;
      offer_next_index_q <= reference_index;
      offer_next_epoch_q <= reference_next_epoch;
      offer_next_rank_q <= INF;
      offer_next_index_valid_q <= reference_index_valid;
      offer_set_q <= initial_pf_set;
      offer_next_set_q <= next_pf_set;
    end
  end

  logic select_stage_next_valid;
  // 两类请求分别准备快照保持与结束资格，命中结果只参与最终选择。
  conv_cache_snapshot_hold u_snapshot_hold (
    .i_configure(cfg_valid && cfg_ready_int), .i_valid(select_stage_valid),
    .i_metadata_busy(select_metadata_busy), .i_prefetch(select_prefetch),
    .i_prefetch_snapshot(pf_pending && select_prefetch_address_matches && !pf_hit && !pf_in_flight),
    .i_demand_snapshot(fg_state == FG_MISS && select_demand_address_matches && lookup_range),
    .i_retire_eligible(select_decision_valid && fill_is_idle_q),
    .i_prefetch_ready(pf_match_ready), .i_victim_conflict(select_victim_conflict),
    .i_demand_retire(bypass_q || lookup_ready),
    .i_fire(req_fire), .i_hit(lookup_hit), .i_launch(select_launch_candidate),
    .i_candidate_busy(candidate_metadata_busy), .o_next_valid(select_stage_next_valid)
  );
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) select_stage_valid <= 1'b0;
    else select_stage_valid <= select_stage_next_valid;
  end
  // Separate synchronous metadata reads and replacement comparison from the
  // fill/queue handshake. Any concurrent update to this set cancels the
  // snapshot through select_stage_valid before it can launch a fill.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) select_decision_valid <= 1'b0;
    else if ((cfg_valid && cfg_ready_int) || !select_stage_valid ||
             select_launch || select_metadata_busy)
      select_decision_valid <= 1'b0;
    else select_decision_valid <= 1'b1;
  end
  always_ff @(posedge clk)
    if (select_stage_valid && !select_decision_valid && !select_metadata_busy)
      select_way <= select_way_next;

  always_ff @(posedge clk) begin
    if (!select_stage_valid) begin
      select_prefetch <= candidate_prefetch;
      select_addr <= candidate_addr;
      select_set <= candidate_set;
      select_epoch <= candidate_epoch;
      select_window_rank <= candidate_window_rank;
      select_progress <= candidate_progress;
      select_rank <= candidate_rank;
    end
  end

  // Keep request fields ready independently of the tag-match handshake.
  // The fill state owns these fields until the final successful data beat.
  always_ff @(posedge clk) begin
    if (req_fire && processing_request.geometry && processing_request.event_first && hint_valid &&
        fill_state!=F_IDLE && fill_addr[31:LB]==work_request.address[31:LB])
      fill_rank <= hint_next;
    if (hint_resolved && fill_state!=F_IDLE && fill_addr[31:LB]==hint_tag)
      fill_rank <= hint_effective_value;
    if (fill_is_idle_q) begin
      fill_addr <= bypass_q ? demand_addr : select_addr;
      fill_first <= bypass_q ? bypass_first : select_first;
      if (bypass_q) begin
        case ({range_below[11], fill_line_before_limit[1]})
          2'b01: fill_bytes_q <= (LB+1)'(p_read_bytes);
          2'b11: fill_bytes_q <= cfg_first_word_bytes_q;
          2'b00: fill_bytes_q <= cfg_last_word_bytes_q;
          default: fill_bytes_q <= cfg_span_word_bytes_q;
        endcase
      end else begin
        case ({range_below[10], fill_line_before_limit[0]})
          2'b01: fill_bytes_q <= (LB+1)'(LINE_BYTES);
          2'b11: fill_bytes_q <= cfg_first_line_bytes_q;
          2'b00: fill_bytes_q <= cfg_last_line_bytes_q;
          default: fill_bytes_q <= cfg_span_line_bytes_q;
        endcase
      end
      fill_set <= bypass_q ? SI'(0) : select_set;
      fill_way <= bypass_q ? WI'(0) : select_way;
      fill_epoch <= bypass_q ? demand_epoch : select_epoch;
      fill_window_rank <= bypass_q ? demand_window_rank : select_window_rank;
      fill_rank <= bypass_q ? INF : select_rank;
      fill_prefetch <= !bypass_q && select_prefetch;
    end
  end

  // 预取载荷与提示值使用原有接收条件，控制状态负责其有效周期。
  always_ff @(posedge clk) begin
    if (!rst_n) begin
    end else if (cfg_valid && cfg_ready_int) begin
    end else begin
      if (hint_pending_q && hint_valid && !hint_lookup_ready && !hint_buffered)
        hint_value_q <= hint_next;
      if (!pf_active_valid && !pf_empty_q && !clearing) begin
        pf_pick<=pf_pick_comb;
        pf_addr<=pf_selected_keys[63:32];
        pf_index<=prefetch_payload_o_rd_data[63:32];
        pf_epoch<=pf_selected_keys[31:0];
        pf_window_rank<=prefetch_payload_o_rd_data[31:0];
        pf_index_valid<=prefetch_payload_o_rd_data[64];
      end
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fg_state<=FG_IDLE;fill_state<=F_IDLE;configured<=0;clearing<=0;cache_active_q<=0;clear_set<=0;
      fill_is_idle_q<=1'b1;fill_is_data_q<=1'b0;fg_is_idle_q<=1'b1;pf_empty_q<=1'b1;prefetch_en_q<=1'b0;
      base_q<=0;end_q<=0;bypass_q<=0;windowed_q<=0;prefetch_q<=0;
      cfg_first_line_bytes_q<='0;cfg_last_line_bytes_q<='0;cfg_span_line_bytes_q<='0;
      cfg_first_word_bytes_q<='0;cfg_last_word_bytes_q<='0;cfg_span_word_bytes_q<='0;
      demand_addr<=0;demand_set<=0;demand_epoch<=0;demand_window_rank<=INF;demand_progress<=0;
      demand_range<=0;
      demand_filled<=0;demand_fill_set<=0;demand_fill_way<=0;
      response_error<=0;pf_head<=0;pf_tail<=0;pf_count<=0;pf_has_space_q<=1'b1;pf_active_valid<=0;
      fill_bad<=0;
      hint_pending_q<=0;hint_buffered<=0;hint_tag<=0;hint_set<=0;

    end else begin
      if (cfg_valid && cfg_ready_int) begin
        configured<=1;clearing<=1;cache_active_q<=0;clear_set<=0;fg_state<=FG_IDLE;
        fill_is_idle_q<=1'b1;fill_is_data_q<=1'b0;fg_is_idle_q<=1'b1;pf_empty_q<=1'b1;prefetch_en_q<=1'b0;
        base_q<=cfg_base;end_q<=configured_end;bypass_q<=cfg_bypass;
        cfg_first_line_bytes_q <= (LB+1)'(LINE_BYTES) - {1'b0, cfg_base[LB-1:0]};
        cfg_last_line_bytes_q <= {1'b0, configured_end[LB-1:0]};
        cfg_span_line_bytes_q <= cfg_bytes[LB:0];
        cfg_first_word_bytes_q <= (LB+1)'(p_read_bytes) - (LB+1)'(cfg_base[p_read_shift-1:0]);
        cfg_last_word_bytes_q <= (LB+1)'(configured_end[p_read_shift-1:0]);
        cfg_span_word_bytes_q <= (LB+1)'(cfg_bytes[p_read_shift:0]);
        windowed_q<=cfg_windowed;prefetch_q<=cfg_prefetch_enable;
        pf_head<=0;pf_tail<=0;pf_count<=0;pf_has_space_q<=1'b1;pf_active_valid<=0;hint_pending_q<=0;hint_buffered<=0;demand_filled<=0;

      end else begin
        if (clearing) begin
          if (clear_set==SI'(SETS-1)) begin clearing<=0; cache_active_q<=1; prefetch_en_q<=prefetch_q && !bypass_q; end
          else clear_set<=clear_set+1'b1;
        end
        if (fg_state==FG_RESP && core_rsp_ready) begin fg_state<=FG_IDLE; fg_is_idle_q<=1'b1; end
        if (req_fire) begin
          demand_addr<=work_request.address;demand_set<=work_request.set_index;
          demand_range<=work_range;
          demand_epoch<=processing_request.epoch;demand_window_rank<=processing_request.rank;
          demand_progress<=processing_request.progress;demand_filled<=0;response_error<=0;
          if (!lookup_range) begin response_error<=1;fg_state<=FG_RESP;fg_is_idle_q<=1'b0;end
          else if (lookup_hit) begin
            fg_state<=fast_hit_response ? FG_IDLE : FG_RESP; fg_is_idle_q<=fast_hit_response;
          end else begin
            fg_state<=FG_MISS; fg_is_idle_q<=1'b0;
          end
          if (processing_request.geometry && processing_request.event_first) begin
            if (hint_valid) begin
              hint_pending_q<=0;
            end else begin hint_pending_q<=1;hint_tag<=work_request.address[31:LB];hint_set<=lookup_set;end
          end
        end
        if (fg_state==FG_MISS && lookup_hit) begin
          fg_state<=FG_RESP;fg_is_idle_q<=1'b0;response_error<=0;demand_filled<=0;
        end
        if (hint_pending_q && hint_valid && !hint_lookup_ready && !hint_buffered) begin
          hint_buffered<=1'b1;
        end
        if (hint_resolved) begin
          hint_pending_q<=0;
          hint_buffered<=0;
        end
        if (!pf_active_valid && !pf_empty_q && !clearing) begin
          pf_active_valid<=1'b1;
        end
        if (pf_pop) pf_active_valid<=1'b0;
        case ({pf_push,pf_pop})
          2'b10: begin
            pf_count<=pf_count+1'b1;
            pf_has_space_q<=(pf_count+1'b1)<PF_CW'(PF_DEPTH);
            pf_empty_q<=1'b0;
          end
          2'b01: begin
            pf_count<=pf_count-1'b1;
            pf_has_space_q<=1'b1;
            pf_empty_q<=(pf_count==PF_CW'(1));
          end
          default: ;
        endcase
        if (pf_push) pf_tail<=pf_tail+1'b1;
        if (pf_pop) pf_head<=pf_head+1'b1;
        if (select_launch) begin
          fill_bad<=0;
          fill_state<=F_REQ;
          fill_is_idle_q<=1'b0;
          fill_is_data_q<=1'b0;
        end
        if (bypass_launch) begin
          fill_bad<=0;
          fill_state<=F_REQ;
          fill_is_idle_q<=1'b0;
          fill_is_data_q<=1'b0;
        end
        if (fill_state==F_REQ && span_req_ready) begin
          fill_state<=F_DATA;
          fill_is_idle_q<=1'b0;
          fill_is_data_q<=1'b1;
        end
        if (fill_is_data_q && span_rsp_valid) begin

          fill_bad<=fill_bad || span_error;
          if (span_last) begin
            fill_state<=F_IDLE;
            fill_is_idle_q<=1'b1;
            fill_is_data_q<=1'b0;
            if (fill_bad || span_error) begin
              if (!fill_prefetch || (fg_state==FG_MISS && demand_addr[31:LB]==fill_addr[31:LB])) begin
                response_error<=1;fg_state<=FG_RESP;fg_is_idle_q<=1'b0;
              end
            end else begin
              if (!fill_prefetch && bypass_q) begin
                demand_filled<=1;demand_fill_set<=fill_set;demand_fill_way<=fill_way;
              end
            end
          end
        end
      end
    end
  end
`ifdef NPU_SIM_ASSERT
  initial begin
    if (SETS<2 || (SETS&(SETS-1))!=0) $fatal(1,"SETS must be a power of two >=2");
    // 支持 1/2/4 等正二次幂路数（如 2-way 8 KB 或 4-way 8 KB 参数化配置）。
    if (WAYS<1 || (WAYS&(WAYS-1))!=0) $fatal(1,"WAYS must be a positive power of two");
    if (LINE_BYTES<8 || LINE_BYTES>256 || (LINE_BYTES&(LINE_BYTES-1))!=0)
      $fatal(1,"LINE_BYTES must be a power of two in [8,256]");
    if (DEMAND_DEPTH<1 || (DEMAND_DEPTH&(DEMAND_DEPTH-1))!=0)
      $fatal(1,"DEMAND_DEPTH must be a positive power of two");
  end
`endif
`ifdef NPU_SIM_ASSERT
  wire [32:0] select_end_wide = {1'b0, select_line_base} + 33'(bypass_q ? p_read_bytes : LINE_BYTES);
  wire [31:0] select_end = select_end_wide > {1'b0, end_q} ? end_q : select_end_wide[31:0];

  initial forever @(posedge clk) if (rst_n) begin
    if (cfg_valid && cfg_ready_int) begin
      assert(cfg_bytes!=0);
      assert({1'b0,cfg_base}+{1'b0,cfg_bytes}<33'h1_0000_0000);
    end
    if (ram_ren) assert(lookup_range);
    if (!(cfg_valid && cfg_ready_int)) begin
      if (accepted_request && !consumed_response)
        assert({1'b0,outstanding_count} < (DQ_CW+1)'(DEMAND_DEPTH))
          else $error("outstanding request count overflow");
      if (request_push && !request_pop)
        assert({1'b0,request_count} < (DQ_CW+1)'(DEMAND_DEPTH))
          else $error("request queue count overflow");
      if (response_push && !response_pop)
        assert({1'b0,response_count} < (DQ_CW+1)'(DEMAND_DEPTH))
          else $error("response queue count overflow");
    end
    if (consumed_response) assert(outstanding_count!=0 || accepted_request);
    if (preview_active) begin
      assert(work_request.address == incoming_request.address);
      assert(work_request.set_index == incoming_request.set_index);
      assert(work_request.in_range == incoming_request.in_range);
      if (req_fire) assert(accepted_request);
    end
    if (cfg_valid && cfg_ready_int) assert(outstanding_count==0);
    if (ram_ren && ram_wen) assert((int'(ram_raddr)/(BUS_WIDTH/32))!=(int'(ram_waddr)/(BUS_WIDTH/32)));
    assert(pf_count<=PF_CW'(PF_DEPTH));
    assert ($countones(pf_slot_valid) == pf_count);
    assert ($countones(pf_physical_valid_q) == pf_count);
    for (int slot=0; slot<PF_DEPTH; slot++) begin
      assert (pf_slot_valid[slot] == pf_physical_valid_q[pf_slot_map_q[slot]]);
      for (int other=slot+1; other<PF_DEPTH; other++)
        assert (pf_slot_map_q[slot] != pf_slot_map_q[other]);
    end
    if (select_launch) begin
      assert(select_first<select_end && (fill_state==F_IDLE || fill_success));
      if (fill_complete) assert(select_set!=fill_set || select_way!=fill_way);
    end
  end
`endif
endmodule

`default_nettype wire
