// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 用完整请求起点、长度及驻留结束位置检查请求末端是否越界。
module bias_request_end_compare #(
    parameter int unsigned p_count_width = 29
) (
    input  wire logic [p_count_width-1:0] i_base, // 计算起始位置
    input  wire logic [p_count_width-1:0] i_count, // 本次请求包含的元素数量
    input  wire logic [((p_count_width < 1) ? 1 : p_count_width):0] i_end, // 已驻留数据范围的结束位置
    output logic o_outside // 请求或通道超出有效范围
);
    assign o_outside = ({1'b0, i_base} + {1'b0, i_count}) > i_end;
endmodule

`default_nettype wire
