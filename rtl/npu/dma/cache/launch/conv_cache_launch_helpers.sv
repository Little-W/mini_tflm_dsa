// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (6 modules).

// --- conv_cache_select_busy.sv ---
// 提示占用、请求接收和组号冲突并行计算，候选种类保持各自的阻塞条件。
module conv_cache_select_busy #(
  parameter bit p_prefetch = 1'b1
) (
  input wire logic i_hint_busy /* 提示查询占用候选元数据 */, i_fire /* 本周期消费工作请求 */, i_set_match /* 查询组号匹配 */, i_hit /* 当前请求命中 */ , // 提示查询占用候选元数据；本周期消费工作请求；查询组号匹配；当前请求命中
  output logic o_busy // 候选元数据不可立即使用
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
  input wire logic i_capacity_ready, // 填充容量与已保存替换快照均已就绪
  input wire logic i_victim_conflict, // 当前需求占用待替换的缓存路
  input wire logic i_prefetch, // 当前替换快照属于预取请求
  input wire logic i_prefetch_ready, // 预取地址及查询状态满足发送条件
  input wire logic i_demand_ready, // 需求地址及查询状态满足发送条件
  input wire logic i_hint_busy, // 提示查询占用当前替换组的元数据
  input wire logic i_fire, // 本周期消费工作请求
  input wire logic i_set_match, // 工作请求与替换快照使用同一组
  input wire logic i_hit, // 工作请求命中缓存
  output logic o_launch, // 当前替换请求可以开始填充
  output logic o_prefetch_launch // 当前预取请求可以开始填充
);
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
    o_prefetch_launch = prefetch_ready && !(i_fire && (i_set_match || !i_hit));
    o_launch = launch_parallel;
    case (^{i_capacity_ready, i_victim_conflict, i_prefetch, i_prefetch_ready,
             i_demand_ready, i_hint_busy, i_fire, i_set_match, i_hit})
      1'b0, 1'b1: begin end
      default: begin
        // 未知控制保留条件选择的逐位合并及过程条件赋值语义。
        o_launch = i_capacity_ready &&
            (i_prefetch ?
                (i_prefetch_ready && !(i_hint_busy || (i_fire && (i_set_match || !i_hit)))) :
                (i_demand_ready && !i_hit && !(i_hint_busy || (i_fire && i_set_match))));
        if (o_launch && i_victim_conflict) o_launch = 1'b0;
        o_prefetch_launch = o_launch && i_prefetch;
      end
    endcase
  end
endmodule

// --- conv_cache_select_launch_ready.sv ---
// 两类替换请求并行合并早到条件，当前工作请求的接收信号保持在本模块之外。
module conv_cache_select_launch_ready (
  input wire logic i_capacity_ready, // 填充容量与替换快照已就绪
  input wire logic i_victim_conflict, // 当前需求占用待替换缓存路
  input wire logic i_prefetch, // 替换快照属于预取请求
  input wire logic i_prefetch_ready, // 预取地址及查询状态允许发送
  input wire logic i_demand_ready, // 需求地址及查询状态允许发送
  input wire logic i_hint_busy, // 提示查询正在使用当前组元数据
  input wire logic i_hit, // 当前需求命中缓存
  output logic o_prefetch_ready, // 预取早到条件全部满足
  output logic o_demand_ready // 需求早到条件全部满足
);
  assign o_prefetch_ready = i_capacity_ready && !i_victim_conflict && i_prefetch &&
      i_prefetch_ready && !i_hint_busy;
  assign o_demand_ready = i_capacity_ready && !i_victim_conflict && !i_prefetch &&
      i_demand_ready && !i_hit && !i_hint_busy;
endmodule

// --- conv_cache_select_launch_merge.sv ---
// 早到资格已经包含请求种类，两个分支在五个输入的末级表达式中同时归并。
module conv_cache_select_launch_merge (
  input wire logic i_prefetch_ready, // 预取早到资格
  input wire logic i_demand_ready, // 需求早到资格
  input wire logic i_fire, // 本周期消费工作请求
  input wire logic i_set_match, // 工作请求使用当前替换组
  input wire logic i_hit, // 当前工作请求命中缓存
  output logic o_launch // 至少一个替换分支允许发送
);
  assign o_launch = (i_prefetch_ready && !(i_fire && (i_set_match || !i_hit))) ||
      (i_demand_ready && !(i_fire && i_set_match));
endmodule

// --- conv_cache_snapshot_hold.sv ---
// 计算替换快照的下一周期有效位，分别准备命中与替换冲突的四种候选结果。
// 两个查询结果共同参与末级选择，配置清除和快照更新保持原有时钟周期。
module conv_cache_snapshot_hold (
    input wire logic i_configure, // 当前周期接收缓存配置
    input wire logic i_valid, // 当前替换快照有效
    input wire logic i_metadata_busy, // 快照对应的元数据正在更新
    input wire logic i_prefetch, // 当前快照属于预取请求
    input wire logic i_prefetch_snapshot, // 预取地址与状态允许保留快照
    input wire logic i_demand_snapshot, // 普通请求地址与状态允许保留快照
    input wire logic i_retire_eligible, // 替换决策和填充资源允许结束快照
    input wire logic i_prefetch_ready, // 预取查询已经就绪
    input wire logic i_demand_retire, // 普通请求查询就绪且没有并发完成
    input wire logic i_fire, // 本周期接收工作请求
    input wire logic i_hit, // 当前查询命中缓存
    input wire logic i_victim_conflict, // 当前读取命中待替换的缓存路
    input wire logic i_launch, // 本周期产生新的替换候选
    input wire logic i_candidate_busy, // 新候选的元数据正在更新
    output logic o_next_valid // 下一周期替换快照有效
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
        case (^{i_victim_conflict, i_hit})
            1'b0, 1'b1: begin end
            default: begin
                selected_hold =
                        (i_prefetch ? i_prefetch_snapshot : (i_demand_snapshot && !i_hit)) &&
                        !(i_retire_eligible &&
                          (i_prefetch ? (i_prefetch_ready && !(i_fire && !i_hit) && !i_victim_conflict) :
                                        i_demand_retire));
            end
        endcase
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
    input wire logic i_configure, // 当前周期接收缓存配置
    input wire logic i_valid, // 当前快照有效
    input wire logic i_metadata_busy, // 当前快照元数据正在更新
    input wire logic i_hold, // 查询结果允许保持当前快照
    input wire logic i_launch, // 本周期产生新的替换候选
    input wire logic i_candidate_busy, // 新候选的元数据正在更新
    output logic o_next_valid // 下一周期的快照有效位
);
    always_comb begin
        o_next_valid = i_launch && !i_candidate_busy;
        if (i_valid) o_next_valid = !i_metadata_busy && i_hold;
        if (i_configure) o_next_valid = 1'b0;
    end
endmodule

`default_nettype wire
