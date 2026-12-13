// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 按各选择位屏蔽候选数据并归并输出；扁平化为单模块 OR-AND 循环，消除碎片子实例。
module onehot_mux #(
    parameter int unsigned p_choices = 8,
    parameter int unsigned p_width = 1,
    parameter bit p_preserve_groups = 1'b0 // 保留接口兼容参数
) (
    input  wire logic [p_choices-1:0]                i_select, // 候选数据选择条件
    input  wire logic [p_choices-1:0][p_width-1:0]   i_data, // 各候选数据
    output wire logic [p_width-1:0]                  o_data // 选择后的输出数据
);
    logic [p_width-1:0] mux_data;

    always_comb begin
        mux_data = '0;
        for (int unsigned choice = 0; choice < p_choices; choice++) begin
            mux_data = mux_data | ({p_width{i_select[choice]}} & i_data[choice]);
        end
    end

    assign o_data = mux_data;
endmodule

`default_nettype wire
