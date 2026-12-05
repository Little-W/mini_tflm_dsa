// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 保存矩阵输出组预留请求，直到接收或任务取消。
module requant_group_wait_tracker (
    input wire logic clk, rst_n,
    input wire logic i_candidate, i_accept, i_cancel,
    output logic o_waiting
);
    logic armed, pending;
    assign o_waiting = pending || (i_candidate && armed);
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            armed <= 1'b1;
            pending <= 1'b0;
        end else if (i_cancel) begin
            armed <= 1'b1;
            pending <= 1'b0;
        end else begin
            if (!i_candidate) armed <= 1'b1;
            if (i_candidate && armed) pending <= 1'b1;
            if (i_accept) begin
                armed <= 1'b0;
                pending <= 1'b0;
            end
        end
    end
endmodule
`default_nettype wire
