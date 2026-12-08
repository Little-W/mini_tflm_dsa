// SPDX-License-Identifier: Apache-2.0
// =============================================================================
// 模块名称：shared_ram_read_mux
// 功能说明：共享存储体同步读数据多路选择器。
//           针对 5~7 路输入采用“一级 4:1 + 二级 4:1（共享 2 位选择编码）”的两级
//           树形选择结构，每比特仅需 2 级 LUT6 即可完成选择，显著降低宽位宽读
//           数据通路的 LUT 占用与组合逻辑深度；对 8~16 路输入沿用分组二级选择。
// =============================================================================
`default_nettype none
`timescale 1ns/1ps

module shared_ram_read_mux #(
    parameter int p_width = 128,
    parameter int p_inputs = 7,
    parameter int p_select_width = $clog2(p_inputs)
) (
    input  wire logic [p_width-1:0]        i_data [p_inputs], // 各候选物理存储体同步返回的读数据
    input  wire logic [p_select_width-1:0] i_select,          // 目标读取物理存储体的选择编号
    output logic      [p_width-1:0]        o_data             // 选中物理存储体输出的同步读数据
);
    //! 0. 辅助常量
    //! -----------
    localparam int p_groups = (p_inputs <= 8) ? 2 : 4;

    //! 1. 读数据树形选择逻辑
    //! ---------------------
    generate
        if (p_inputs > 4 && p_inputs <= 7) begin : g_two_level_4to1
            logic [p_width-1:0] group0_data;
            logic [p_width-1:0] hi_data [3];
            (* keep = 1 *) logic [1:0] top_select;

            // 将索引 4..6 的高位输入补齐为 3 路，超出 p_inputs 的高位固定补零
            for (genvar idx = 0; idx < 3; idx++) begin : g_hi_pad
                if ((4 + idx) < p_inputs) begin : g_present
                    assign hi_data[idx] = i_data[4 + idx];
                end else begin : g_unused
                    assign hi_data[idx] = '0;
                end
            end

            // 第一级 4:1 选择：在低 4 个存储体（0..3）中选出候选数据
            assign group0_data = i_select[1] ?
                (i_select[0] ? i_data[3] : i_data[2]) :
                (i_select[0] ? i_data[1] : i_data[0]);

            // 生成第二级 2 位共享选择编码：
            // 2'd0 -> group0_data (0..3), 2'd1 -> i_data[4], 2'd2 -> i_data[5], 2'd3 -> i_data[6]
            always_comb begin
                top_select = 2'd0;
                if (i_select[2]) begin
                    case (i_select[1:0])
                        2'd0:    top_select = 2'd1;
                        2'd1:    top_select = 2'd2;
                        2'd2:    top_select = 2'd3;
                        default: top_select = 2'd0;
                    endcase
                end
            end

            // 第二级 4:1 选择：在 group0_data 与高位 3 路之间输出最终读数据
            assign o_data = top_select[1] ?
                (top_select[0] ? hi_data[2] : hi_data[1]) :
                (top_select[0] ? hi_data[0] : group0_data);
        end else if (p_inputs >= 8 && p_inputs <= 16) begin : g_grouped
            logic [p_width-1:0] group_data [p_groups];
            logic [p_width-1:0] padded_data [4 * p_groups];

            for (genvar bank = 0; bank < 4 * p_groups; bank++) begin : g_pad
                if (bank < p_inputs) begin : g_present
                    assign padded_data[bank] = i_data[bank];
                end else begin : g_unused
                    assign padded_data[bank] = '0;
                end
            end

            for (genvar group_index = 0; group_index < p_groups; group_index++) begin : g_group
                assign group_data[group_index] = i_select[1] ?
                    (i_select[0] ? padded_data[4 * group_index + 3] : padded_data[4 * group_index + 2]) :
                    (i_select[0] ? padded_data[4 * group_index + 1] : padded_data[4 * group_index]);
            end

            if (p_inputs <= 8) begin : g_eight
                assign o_data = group_data[i_select[2]];
            end else begin : g_sixteen
                assign o_data = group_data[i_select[3:2]];
            end
        end else begin : g_direct
            assign o_data = i_data[i_select];
        end
    endgenerate
endmodule

`default_nettype wire
