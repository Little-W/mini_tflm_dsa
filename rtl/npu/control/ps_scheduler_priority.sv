// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: ps_scheduler_priority
// 功能说明:
//   从候选帧有效位向量 i_eligible 中按低位优先（最低有效索引优先）原则
//   编码输出首个可调度帧的编号 o_id；若全零则输出 0。
// 关键结构与时序优化:
//   - 采用 4 位分组并行优先级编码树，取代原有的 2 位分组加 keep 串行链：
//     第 1 级每 4 位在单级 LUT4 内并行生成组存在标志与 2 位组内索引；
//     第 2 级针对常见 16 帧配置（4 组）在 1~2 级 LUT 内直接合并输出，
//     将原 8 级串行 LUT2 链（深度 11）压缩至 2~3 级并大幅减少 LUT 占用。
// =============================================================================
module ps_scheduler_priority #(
    parameter int p_frames   = 16,                             // 候选帧总数
    parameter int p_id_width = (p_frames <= 1) ? 1 : $clog2(p_frames) // 帧编号位宽
) (
    input  wire logic [p_frames-1:0]   i_eligible, // 各候选帧的可调度标记（低位优先）
    output logic      [p_id_width-1:0] o_id        // 按低位优先顺序选中的候选帧编号
);
    localparam int p_group_width = 4;
    localparam int p_groups      = (p_frames + p_group_width - 1) / p_group_width;

    logic [p_groups-1:0]   group_any;
    logic [p_id_width-1:0] group_id [p_groups];
    logic [p_id_width-1:0] tree_id;
    logic [p_id_width-1:0] flat_id;

    // 第 1 级: 每 4 位并行计算组有效标志和组内最低有效索引（单级 LUT4）
    generate
        for (genvar g = 0; g < p_groups; g++) begin : g_group
            localparam int p_first = g * p_group_width;
            localparam int p_bits  = (p_frames - p_first < p_group_width) ?
                                     (p_frames - p_first) : p_group_width;
            logic [p_bits-1:0] g_vec;
            assign g_vec        = i_eligible[p_first +: p_bits];
            assign group_any[g] = |g_vec;

            always_comb begin
                group_id[g] = p_id_width'(p_first);
                for (int b = p_bits - 1; b >= 0; b--) begin
                    if (g_vec[b]) begin
                        group_id[g] = p_id_width'(p_first + b);
                    end
                end
            end
        end
    endgenerate

    // 第 2 级: 在分组结果间并行选择最低有效组（常见 <=16 帧仅 4 组，2 级 LUT 完成）
    always_comb begin
        tree_id = '0;
        for (int g = p_groups - 1; g >= 0; g--) begin
            if (group_any[g]) begin
                tree_id = group_id[g];
            end
        end
    end

    // 仿真下含未知位时保留按位优先传播语义
    always_comb begin
        flat_id = '0;
`ifndef SYNTHESIS
        for (int f = p_frames - 1; f >= 0; f--) begin
            if (i_eligible[f]) begin
                flat_id = p_id_width'(f);
            end
        end
`endif
        o_id = tree_id;
`ifndef SYNTHESIS
        case (^i_eligible)
            1'b0, 1'b1: o_id = tree_id;
            default:    o_id = flat_id;
        endcase
`endif
    end
endmodule

`default_nettype wire
