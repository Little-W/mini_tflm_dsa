// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 指数累加器先保存数据及舍入进位，再在下一边沿更新三十二位累计结果。
module vector_softmax_accumulator (
    input  wire logic        clk, // 模块工作时钟。
    input  wire logic        rst_n, // 低有效复位输入。
    input  wire logic        i_clear, // 清除指数累计值和待处理输入标志。
    input  wire logic        i_vld, // 本周期的指数值及舍入进位有效。
    input  wire logic [19:0] i_value, // 待累加的二十位指数近似值。
    input  wire logic        i_increment, // 待累加值的舍入增量。
    output logic [31:0] o_sum // 流水累计得到的三十二位指数和。
);
    //! 0. 辅助定义
    //! -----------

    logic add_pending;
    logic sum_clear;
    logic [19:0] value_stage;
    logic increment_stage;
    logic [31:0] sum;
    logic [31:0] sum_next;
    logic unused_sum_carry;

    //! 1. 输入处理
    //! -----------

    assign sum_clear = !rst_n || i_clear;
    assign {unused_sum_carry, sum_next} = {1'b0, sum} + {13'd0, value_stage} + 33'(increment_stage);

    //! 2. 保存输入与累计结果
    //! ---------------------

    // 任务初始化同时清除累计结果和待处理标志，新的有效数据不会跨任务保留。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            add_pending <= 1'b0;
        end else if (i_clear) begin
            add_pending <= 1'b0;
        end else begin
            add_pending <= i_vld;
        end
    end

    always_ff @(posedge clk) begin
        value_stage <= i_value;
        increment_stage <= i_increment;
        if (sum_clear) begin
            sum <= '0;
        end else if (add_pending) begin
            sum <= sum_next;
        end
    end
    //! 3. 输出累计结果
    //! ---------------

    assign o_sum = sum;
endmodule

`default_nettype wire
