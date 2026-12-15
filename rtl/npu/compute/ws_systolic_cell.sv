// -----------------------------------------------------------------------------
// 模块文件: ws_systolic_cell.sv
// 功能说明: 脉动阵列单个乘加处理单元（Weight-Stationary PE）
// -----------------------------------------------------------------------------
`default_nettype none

// 计算单元保留独立综合边界，逐行权重寄存与本单元乘加共同实现。
module ws_systolic_cell #(
    parameter int unsigned DATA_IN_WIDTH = 16,  // s16 输入数据
    parameter int unsigned WEIGHT_WIDTH  = 8,   // s8  权重
    parameter int unsigned ACC_WIDTH     = 32,  // 累加/输出位宽，默认32位
    parameter bit p_exchange_weights = 1'b1
) (
    input  wire logic                            clk, // 模块工作时钟。
    input  wire logic                            commit_weight, // 将预取权重切换为当前计算权重。
    input  wire logic                            store_weight_req,  // 置位时加载新权重
    input  wire logic signed [ WEIGHT_WIDTH-1:0] weight_in, // 本周期装入的逐列有符号权重。
    input  wire logic signed [DATA_IN_WIDTH-1:0] data_in, // 送入计算单元的有符号输入数据。
    input  wire logic signed [    ACC_WIDTH-1:0] sum_in, // 各计算通道的累加初值。
    output wire signed [DATA_IN_WIDTH-1:0] data_out, // 经过本单元寄存后传向下一行的输入数据。
    output wire signed [ WEIGHT_WIDTH-1:0] weight_out, // 传向下一行的预取权重。
    output wire signed [    ACC_WIDTH-1:0] sum_out // 各计算通道的乘加结果。
);

    // 工作权重和预取权重分别寄存，数据及部分和按原有周期传递。
    logic signed [DATA_IN_WIDTH-1:0] data_reg;
    logic signed [WEIGHT_WIDTH-1:0] weight_active;
    // 权重输出保留寄存节点，各行只在装载边沿接收上一行的权重。
    logic signed [WEIGHT_WIDTH-1:0] weight_prefetch;
    // 累加结果寄存于乘加输出端，使综合器自然吸收至 DSP PREG，消除独立输入部分和触发器。
    logic signed [ACC_WIDTH-1:0] sum_out_reg;
    logic [WEIGHT_WIDTH-1:0] weight_prefetch_data;
    logic weight_prefetch_enable;

    logic signed [WEIGHT_WIDTH-1:0] selected_weight;

    // 预取写入优先于权重交换，覆盖模式只接收外部权重。
    assign weight_prefetch_enable = store_weight_req || (p_exchange_weights && commit_weight);
    if (p_exchange_weights) begin : g_prefetch_selection
        assign weight_prefetch_data = store_weight_req ? weight_in : weight_active;
    end else begin : g_overwrite_selection
        assign weight_prefetch_data = weight_in;
    end

    logic signed [ACC_WIDTH-1:0] mac_result;
    assign selected_weight = weight_active;
    assign mac_result = data_reg * selected_weight + sum_in;

    always_ff @(posedge clk) begin
        if (commit_weight) begin
            weight_active <= weight_prefetch;
        end
        if (weight_prefetch_enable) begin
            weight_prefetch <= weight_prefetch_data;
        end
        data_reg    <= data_in;
        sum_out_reg <= mac_result;
    end

    // 输出透传到相邻单元
    assign data_out = data_reg;
    assign weight_out = weight_prefetch;

    // 累加结果保留完整乘加运算的低 ACC_WIDTH 位（由乘加输出寄存器直接驱动）。
    assign sum_out = sum_out_reg;

endmodule

`default_nettype wire
