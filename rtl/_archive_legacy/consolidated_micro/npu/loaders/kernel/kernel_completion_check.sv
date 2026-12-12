// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查本周期发送结束后是否已经覆盖全部加载结果。
module kernel_completion_check (
    input wire logic [1:0] i_pending_loads, // 已发出而尚未完成加载的分块数量
    input wire logic [1:0] i_pending_sends, // 已发出而尚未完成发送的分块数量
    input wire logic i_issued_zero, // 完整发出计数为零
    input wire logic i_issued_one, // 完整发出计数为一
    input wire logic i_all_loads_done, // 先前周期已经完成全部加载
    input wire logic i_all_loads_issued, // 全部加载请求已经发出
    input wire logic i_load_done, // 本周期完成一个分块加载
    output logic o_complete // 本周期发送结束后已经覆盖全部加载结果
);
    logic [1:0] remaining_sends, remaining_loads;
    logic sends_wrap, loads_wrap, load_count_reached, covers;

    assign remaining_sends = i_pending_sends - 2'd1;
    assign sends_wrap = (remaining_sends != 2'd0 && i_issued_zero) ||
        (remaining_sends == 2'd2 && i_issued_one);
    assign load_count_reached = (i_pending_loads == 2'd1) || (i_pending_loads == 2'd2 && i_issued_zero);
    assign remaining_loads = i_pending_loads - 2'(i_load_done);
    assign loads_wrap = (remaining_loads != 2'd0 && i_issued_zero) ||
        (remaining_loads == 2'd2 && i_issued_one);
    assign covers = (sends_wrap != loads_wrap) ? sends_wrap : (remaining_sends <= remaining_loads);
    assign o_complete = (i_all_loads_done || (i_load_done && i_all_loads_issued && load_count_reached)) && covers;
endmodule

`default_nettype wire
