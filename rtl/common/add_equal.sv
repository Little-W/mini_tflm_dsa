// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查定宽两操作数与输入进位的模加结果是否等于目标值。
module add_equal #(
    parameter int unsigned p_width = 32,
    parameter bit p_preserve_bits = 1'b0,
    parameter bit p_keep_bits = p_preserve_bits, // 是否保留各位比较结果，结构选择保持独立。
    parameter bit p_keep_groups = 1'b0, // 是否保留六位比较组，使完整等式按平衡结构归并。
    parameter bit p_late_carry = 1'b0, // 高位匹配先独立归并，输入进位仅参与末级比较。
    parameter bit p_bit_hierarchy = 1'b0 // 分别映射每位的六输入关系，限制共享表达式形成串行级数。
) (
    input  wire logic [p_width-1:0] i_a, // 第一个定宽操作数
    input  wire logic [p_width-1:0] i_b, // 第二个定宽操作数
    input  wire logic [p_width-1:0] i_target, // 需要比较的目标值
    input  wire logic               i_carry_in, // 最低位输入进位
    output logic                   o_equal // 定宽运算结果与目标值相等
);
    (* keep = p_keep_bits *) logic [p_width-1:0] bit_equal;
    logic complete_equal;

    if (p_preserve_bits) begin : g_parallel_bits
        localparam int unsigned p_groups = (p_width+5)/6;
        (* keep = p_keep_groups *) logic [p_groups-1:0] group_equal;
        for (genvar bit_index = 0; bit_index < p_width; bit_index++) begin : g_bit
            logic [1:0] a_pair, b_pair, target_pair;
            assign a_pair[1] = i_a[bit_index];
            assign b_pair[1] = i_b[bit_index];
            assign target_pair[1] = i_target[bit_index];
            if (bit_index == 0) begin : g_first
                assign a_pair[0] = 1'b0;
                assign b_pair[0] = 1'b0;
                assign target_pair[0] = 1'b0;
            end else begin : g_previous
                assign a_pair[0] = i_a[bit_index-1];
                assign b_pair[0] = i_b[bit_index-1];
                assign target_pair[0] = i_target[bit_index-1];
            end
            (* keep_hierarchy = p_bit_hierarchy *) add_equal_bit #(.p_first(bit_index == 0)) u_bit (
                .i_a(a_pair), .i_b(b_pair), .i_target(target_pair),
                .i_carry_in(i_carry_in), .o_equal(bit_equal[bit_index])
            );
        end
        for (genvar group = 0; group < p_groups; group++) begin : g_group
            localparam int unsigned p_first = 6*group;
            localparam int unsigned p_count = p_width-p_first < 6 ? p_width-p_first : 6;
            add_equal_reduce #(.p_width(p_count)) u_reduce (
                .i_equal(bit_equal[p_first+:p_count]), .o_equal(group_equal[group])
            );
        end
        assign complete_equal = &group_equal;
    end else begin : g_combined_bits
        assign bit_equal[0] = ~(i_a[0] ^ i_b[0] ^ i_target[0] ^ i_carry_in);
        for (genvar bit_index = 1; bit_index < p_width; bit_index++) begin : g_bit
            // 目标和值确定低位产生的进位，再与本位所需的进位比较。
            assign bit_equal[bit_index] = ~((i_a[bit_index] ^ i_b[bit_index] ^ i_target[bit_index]) ^
                ((i_a[bit_index-1] & i_b[bit_index-1]) |
                 ((i_a[bit_index-1] | i_b[bit_index-1]) & ~i_target[bit_index-1])));
        end
        assign complete_equal = &bit_equal;
    end

    if (p_late_carry && p_width > 1) begin : g_late_carry
        localparam int unsigned p_groups = (p_width+4)/6;
        (* keep = 1 *) logic [p_groups-1:0] group_equal;
        (* keep = 1 *) logic upper_equal;
        // 高于最低位的相邻位关系由操作数和目标值确定，与输入进位并行计算。
        // 六位一组独立归并，使高位匹配保持并行树形结构。
        for (genvar group = 0; group < p_groups; group++) begin : g_group
            localparam int unsigned p_first = 1+6*group;
            localparam int unsigned p_count = p_width-p_first < 6 ? p_width-p_first : 6;
            assign group_equal[group] = &bit_equal[p_first+:p_count];
        end
        assign upper_equal = &group_equal;
        assign o_equal = upper_equal && bit_equal[0];
    end else begin : g_complete_compare
        assign o_equal = complete_equal;
    end
endmodule

`default_nettype wire
