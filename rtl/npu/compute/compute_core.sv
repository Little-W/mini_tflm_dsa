// 协调脉动阵列、偏置及部分和缓存，按分块和帧输出矩阵累加结果。
module compute_core #(
    parameter int unsigned SIZE       = 16,
    parameter int unsigned DATA_WIDTH = 16,
    parameter int unsigned WEIGHT_WIDTH = 16,
    parameter int unsigned ACC_WIDTH = 32,
    parameter int unsigned PS_FRAME_COUNT = SIZE,
    parameter int unsigned MAX_IA_REUSE = 2,
    parameter int unsigned PS_STORAGE_ROWS = 0,
    parameter int unsigned PS_EXTERNAL_RAM = 0,
    parameter bit p_fixed_ps_channels = 1'b0,
    parameter bit PS_COMPRESS_ENABLE = 1'b0,
    parameter int unsigned PS_POOL_BYTES = 12288,
    parameter int unsigned PS_BANK_BYTES = 2048,
    parameter int unsigned PS_DIRECTORY_ROWS = PS_FRAME_COUNT * MAX_IA_REUSE * SIZE,
    parameter int unsigned PS_RAM_ADDR_BITS = PS_EXTERNAL_RAM!=0 ? $clog2(PS_POOL_BYTES/16) :
        ($clog2(PS_POOL_BYTES/64)>0 ? $clog2(PS_POOL_BYTES/64) : 1)
) (
    input wire                         clk, // 模块工作时钟。
    input wire                         rst_n, // 低有效复位输入。
    input wire                         ps_store_cfg_valid = 1'b0, // 接收部分和存储容量配置。
    input wire [31:0]                  ps_pool_bank_words = PS_EXTERNAL_RAM!=0 ? PS_BANK_BYTES/16 : PS_POOL_BYTES/64, // 每个部分和存储分组的可用数据字数。
    input wire [31:0]                  ps_pool_bank_count = PS_EXTERNAL_RAM!=0 ? PS_POOL_BYTES/PS_BANK_BYTES : 4, // 部分和存储池的可用分组数。
    input wire [31:0]                  ps_directory_stride = MAX_IA_REUSE*SIZE, // 相邻部分和帧在行目录中的间隔。
    output wire [3:0]                    ps_ram_read_en, // 部分和共享存储：各端口读取使能。
    output wire [PS_RAM_ADDR_BITS-1:0]    ps_ram_read_addr [0:3], // 部分和共享存储：各端口读取地址。
    input  wire [127:0]                  ps_ram_read_data [0:3] = '{default:'0}, // 部分和共享存储：各端口返回的读取数据。
    output wire [3:0]                    ps_ram_write_en, // 部分和共享存储：各端口写入使能。
    output wire [PS_RAM_ADDR_BITS-1:0]    ps_ram_write_addr [0:3], // 部分和共享存储：各端口写入地址。
    output wire [127:0]                  ps_ram_write_data [0:3], // 部分和共享存储：各端口写入数据。

    input wire                         weight_commit, // 提交已装入的权重块供计算使用。
    input wire                         store_weight_req, // 使能本周期的权重装载。
    input wire signed [WEIGHT_WIDTH-1:0] weight_in [SIZE], // 本周期装入的逐列有符号权重。
    input wire signed [DATA_WIDTH-1:0] ia_vec_in   [SIZE], // 本周期送入阵列的输入激活向量。
    input wire                         ia_row_valid, // 本周期输入激活行有效。
    input wire                         final_output_overlap = 1'b0, // 允许最终输出与后续部分和处理重叠。
    input wire                         direct_final_stream = 1'b0, // 最终结果直接输出而不进入部分和存储。
    input wire                         ia_tile_start, // 启动当前输入分块的阵列计算。
    input wire                         ia_calc_done, // 当前输入行属于最后一个归约分块。
    input wire                         ia_is_init_data, // 当前输入行开始一次新的部分和累加。
    input wire                         ia_sending_done, // 当前输入行是一组输入的最后一行。
    input wire                         send_ia_trigger, // 接受帧描述符并开始发送输入数据。
    input wire                         ps_frame_request = 1'b0, // 请求接收新的部分和帧描述符。
    input wire [((PS_FRAME_COUNT > 1) ? $clog2(PS_FRAME_COUNT) : 1)-1:0] ps_frame_id = '0, // 待处理的部分和帧编号。
    input wire [31:0]                  ps_frame_rows = 32'd0, // 本帧的有效输出行数。
    input wire [31:0]                  ps_frame_reserve_rows = 32'd0, // 本帧需要预留的部分和行数。
    input wire                         ps_frame_init = 1'b0, // 本帧执行首次部分和累加。
    input wire                         ps_frame_final = 1'b0, // 本帧执行最后一次归约并产生最终结果。
    output wire                         ps_frame_ready, // 部分和缓存能够接收当前帧。
    output wire                         ps_frame_pressure, // 部分和缓存当前存在容量压力。
    output wire                         ps_frame_complete, // 当前部分和帧处理完成。
    input wire                         bias_sleep, // 置位时使用缓存部分和作为累加初值。
    input wire signed [31:0]           bias_in     [SIZE], // 各计算通道的有符号偏置初值。

    output wire signed [31:0]           acc_data_out[SIZE], // 完成部分和处理后的逐通道累加结果。
    output wire                         acc_data_valid, // 输出累加结果有效。
    output wire                         partial_sum_calc_over, // 当前部分和计算阶段完成。
    output wire                         tile_calc_over, // 当前矩阵分块的计算结果已全部处理。
    output wire                         ps_capacity_fault, // 部分和存储容量不足或访问越界。
    input  wire logic                    i_out_inplace_busy = 1'b0, // 统一输出池存在未读完的原地覆写行。
    output wire                         acc_inplace_valid, // 最终累加结果采用原地覆写 PS 行。
    output wire [PS_RAM_ADDR_BITS-1:0]  acc_inplace_addr // 最终累加结果的原地覆写 PS 行地址。
);
  logic signed [31:0] acc_data_out_int [SIZE];
  logic acc_data_valid_int;
  logic tile_calc_over_int;
  logic acc_inplace_valid_int;
  logic [PS_RAM_ADDR_BITS-1:0] acc_inplace_addr_int;
  assign acc_data_out = acc_data_out_int;
  assign acc_data_valid = acc_data_valid_int;
  assign tile_calc_over = tile_calc_over_int;
  assign acc_inplace_valid = acc_inplace_valid_int;
  assign acc_inplace_addr = acc_inplace_addr_int;


    logic signed [31:0] bias_or_ps_sum [0:SIZE-1];
    logic signed [31:0] systolic_sum [0:SIZE-1];
    logic signed [31:0] ps_data_out [0:SIZE-1];
    logic signed [31:0] ps_acc_out [0:SIZE-1];
    logic ps_acc_data_valid, ps_tile_calc_over;
    logic ps_acc_inplace_valid;
    logic [PS_RAM_ADDR_BITS-1:0] ps_acc_inplace_addr;
    logic [SIZE-1:0] row_valid_pipe, row_final_pipe, row_last_pipe;
    logic final_group_complete_q;
    logic final_output_complete;

    // A PE registers the input and the incoming sum in the same cycle.
    // After SIZE such stages, all output columns belong to one matrix row.
    // Metadata follows the same stages and never creates padding rows.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            row_valid_pipe <= '0;
            row_final_pipe <= '0;
            row_last_pipe <= '0;
            final_group_complete_q <= 1'b0;
        end else begin
            final_group_complete_q <= row_last_pipe[SIZE-1] &&
                row_final_pipe[SIZE-1] && !final_output_overlap;
            row_valid_pipe[0] <= ia_row_valid;
            row_final_pipe[0] <= ia_row_valid && ia_calc_done;
            row_last_pipe[0] <= ia_row_valid && ia_sending_done;
            for (int stage=1; stage<SIZE; stage++) begin
                row_valid_pipe[stage] <= row_valid_pipe[stage-1];
                row_final_pipe[stage] <= row_final_pipe[stage-1];
                row_last_pipe[stage] <= row_last_pipe[stage-1];
            end
        end
    end

`ifdef NPU_SIM_ASSERT
    // Simulation-only metadata pipeline consumed exclusively by ps_buffer assertions.
    logic [SIZE-1:0] row_init_pipe;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            row_init_pipe <= '0;
        end else begin
            row_init_pipe[0] <= ia_row_valid && ia_is_init_data;
            for (int stage=1; stage<SIZE; stage++) begin
                row_init_pipe[stage] <= row_init_pipe[stage-1];
            end
        end
    end
    wire ps_is_init_data_d = row_init_pipe[SIZE-1];
`else
    wire ps_is_init_data_d = 1'b0;
`endif

    wire ps_stream_valid_d = row_valid_pipe[SIZE-1];
    wire ps_calc_done_d = row_final_pipe[SIZE-1];
    wire ps_group_switch_d = row_last_pipe[SIZE-1];
    localparam int unsigned PS_EFFECTIVE_FRAME_COUNT =
        (PS_FRAME_COUNT < 1) ? MAX_IA_REUSE : PS_FRAME_COUNT;

    bias_mux #(.SIZE(SIZE), .DATA_WIDTH(ACC_WIDTH)) u_bias_mux (
        .bias_sleep(bias_sleep), .bias_in(bias_in), .ps_in(ps_data_out),
        .sum_in(bias_or_ps_sum)
    );

    // 每块权重在提交前完成 SIZE 次装载，预取寄存器采用覆盖写入。
    ws_systolic_array #(
        .SIZE(SIZE), .DATA_IN_WIDTH(DATA_WIDTH), .WEIGHT_WIDTH(WEIGHT_WIDTH),
        .ACC_WIDTH(ACC_WIDTH), .p_exchange_weights(1'b0)
    ) u_systolic_array (
        .clk(clk), .rst_n(rst_n),
        .store_weight_req(store_weight_req), .weight_commit(weight_commit),
        .weight_in(weight_in), .data_in(ia_vec_in), .sum_in(bias_or_ps_sum),
        .sum_out(systolic_sum)
    );

    ps_buffer #(
        .SIZE      (SIZE),
        .DATA_WIDTH(ACC_WIDTH),
        .FRAME_COUNT(PS_EFFECTIVE_FRAME_COUNT),
        .MAX_IA_REUSE(MAX_IA_REUSE),
        .STORAGE_ROWS(PS_STORAGE_ROWS),
        .PS_EXTERNAL_RAM(PS_EXTERNAL_RAM),
        .p_fixed_ps_channels(p_fixed_ps_channels),
        .PS_COMPRESS_ENABLE(PS_COMPRESS_ENABLE),
        .PS_POOL_BYTES(PS_POOL_BYTES),
        .PS_BANK_BYTES(PS_BANK_BYTES),
        .PS_DIRECTORY_ROWS(PS_DIRECTORY_ROWS),
        .PS_RAM_ADDR_BITS(PS_RAM_ADDR_BITS)
    ) u_ps_buffer (
        .clk(clk), .rst_n(rst_n),
        .ps_store_cfg_valid(ps_store_cfg_valid), .ps_pool_bank_words(ps_pool_bank_words),
        .ps_pool_bank_count(ps_pool_bank_count), .ps_directory_stride(ps_directory_stride),
        .ps_ram_read_en(ps_ram_read_en), .ps_ram_read_addr(ps_ram_read_addr),
        .ps_ram_read_data(ps_ram_read_data), .ps_ram_write_en(ps_ram_write_en),
        .ps_ram_write_addr(ps_ram_write_addr), .ps_ram_write_data(ps_ram_write_data),
        .capacity_fault(ps_capacity_fault),
        .direct_final_stream(direct_final_stream),
        .frame_request(ps_frame_request),
        .frame_id(ps_frame_id), .frame_accept(send_ia_trigger),
        .frame_rows(ps_frame_rows), .frame_reserve_rows(ps_frame_reserve_rows),
        .frame_init(ps_frame_init),
        .frame_final(ps_frame_final),
        .frame_ready(ps_frame_ready), .frame_pressure(ps_frame_pressure),
        .frame_complete(ps_frame_complete),
        .data_in(systolic_sum), .ia_row_valid(ps_stream_valid_d),
        .ia_calc_done(ps_calc_done_d),
        .ia_l1_switch(ps_group_switch_d), .send_ia_trigger(ia_tile_start),
        .ia_is_init_data(ps_is_init_data_d), .replay_enable(bias_sleep),
        .data_out(ps_data_out), .acc_data_out(ps_acc_out),
        .acc_data_valid(ps_acc_data_valid), .tile_calc_over(ps_tile_calc_over),
        .i_out_inplace_busy(i_out_inplace_busy),
        .acc_inplace_valid(ps_acc_inplace_valid), .acc_inplace_addr(ps_acc_inplace_addr)
    );

    // 最终结果先寄存再进入重量化流水，隔离累加输出与重量化组合路径。
    // 数据寄存器不需要复位；有效标志清零后，复位期间的数值不会被接收。
    always_ff @(posedge clk) begin
        for (int lane = 0; lane < SIZE; lane++) begin
            acc_data_out_int[lane] <= ps_acc_out[lane];
        end
        acc_inplace_addr_int <= ps_acc_inplace_addr;
    end

    // 最终分组的完成事件随输出延迟一拍，保留重叠模式与参数切换的先后关系。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_data_valid_int <= 1'b0;
            acc_inplace_valid_int <= 1'b0;
            tile_calc_over_int <= 1'b0;
            final_output_complete <= 1'b0;
        end else begin
            acc_data_valid_int <= ps_acc_data_valid;
            acc_inplace_valid_int <= ps_acc_inplace_valid;
            tile_calc_over_int <= ps_tile_calc_over;
            final_output_complete <= final_group_complete_q ||
                (ps_group_switch_d && ps_calc_done_d && final_output_overlap);
        end
    end

    // 中间部分和仍按 PS 存储的原有完成周期推进。
    assign partial_sum_calc_over = final_output_complete ||
        (ps_group_switch_d && !ps_calc_done_d);

`ifdef NPU_SIM_ASSERT
    initial forever @(posedge clk) if (rst_n) begin
        assert (!ia_sending_done || ia_row_valid)
            else $fatal(1, "DiP stream completion requires a valid input row");
    end
`endif
endmodule

// --- bias_mux.sv ---
module bias_mux #( // 根据偏置选择条件，为脉动阵列提供偏置或已保存的部分和初值。
    parameter int unsigned SIZE       = 4,
    parameter int unsigned DATA_WIDTH = 32
) (
    input wire                          bias_sleep, // 置位时使用缓存部分和作为累加初值。
    input wire signed [DATA_WIDTH-1:0]   bias_in   [SIZE], // 各计算通道的有符号偏置初值。
    input wire signed [DATA_WIDTH-1:0]   ps_in     [SIZE], // 各计算通道已保存的部分和。
    output wire signed [DATA_WIDTH-1:0]   sum_in    [SIZE] // 选择偏置或已有部分和得到的阵列累加初值。
);
  logic signed [DATA_WIDTH-1:0] sum_in_int [SIZE];
  assign sum_in = sum_in_int;


  always_comb begin
    for (int i = 0; i < SIZE; i++) begin
      sum_in_int[i] = bias_sleep ? ps_in[i] : bias_in[i];
    end
  end

endmodule
