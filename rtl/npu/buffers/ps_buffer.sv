// -----------------------------------------------------------------------------
// 模块文件: ps_buffer.sv
// 功能说明: 部分和（Partial-Sum）缓冲顶层封装，协调宽 FIFO 与外部共享存储接口
// -----------------------------------------------------------------------------
`default_nettype none

/* 保存及回放中间部分和，并将最终累加结果送入输出流水。 */ module ps_buffer #(
    parameter int unsigned SIZE       = 16,
    parameter int unsigned DATA_WIDTH = 32,
    parameter int unsigned FRAME_COUNT = SIZE,
    parameter int unsigned MAX_IA_REUSE = 2,
    parameter int unsigned STORAGE_ROWS = 0,
    parameter int unsigned PS_EXTERNAL_RAM = 0,
    parameter bit p_fixed_ps_channels = 1'b0,
    parameter bit PS_COMPRESS_ENABLE = 1'b0,
    parameter int unsigned PS_POOL_BYTES = 12288,
    parameter int unsigned PS_BANK_BYTES = 2048,
    parameter int unsigned PS_DIRECTORY_ROWS = FRAME_COUNT * MAX_IA_REUSE * SIZE,
    parameter int unsigned PS_RAM_ADDR_BITS = PS_EXTERNAL_RAM!=0 ? $clog2(PS_POOL_BYTES/16) :
        ($clog2(PS_POOL_BYTES/64)>0 ? $clog2(PS_POOL_BYTES/64) : 1)
) (
    input  wire logic                         clk /* 工作时钟 */,
    input  wire logic                         rst_n /* 低有效复位 */,
    input  wire logic                         ps_store_cfg_valid = 1'b0 /* 接收部分和存储容量及目录配置 */,
    input  wire logic [31:0]                  ps_pool_bank_words = PS_EXTERNAL_RAM!=0 ? PS_BANK_BYTES/16 : PS_POOL_BYTES/64 /* 每个物理部分和存储块可使用的存储字数 */,
    input  wire logic [31:0]                  ps_pool_bank_count = PS_EXTERNAL_RAM!=0 ? PS_POOL_BYTES/PS_BANK_BYTES : 4 /* 当前分配给部分和的物理存储块数 */,
    input  wire logic [31:0]                  ps_directory_stride = MAX_IA_REUSE*SIZE /* 相邻帧在部分和行目录中的地址间隔 */,
    output wire [3:0]                    ps_ram_read_en /* 四个部分和存储通道的读使能 */,
    output wire [PS_RAM_ADDR_BITS-1:0]    ps_ram_read_addr [0:3] /* 四个部分和通道的存储字读取地址 */,
    input  wire [127:0]                  ps_ram_read_data [0:3] /* 四个部分和通道同步返回的各128 位数据 */,
    output wire [3:0]                    ps_ram_write_en /* 四个部分和存储通道的写使能 */,
    output wire [PS_RAM_ADDR_BITS-1:0]    ps_ram_write_addr [0:3] /* 四个部分和通道的存储字写入地址 */,
    output wire [127:0]                  ps_ram_write_data [0:3] /* 四个部分和通道的各128 位写数据 */,
    input  wire logic signed [DATA_WIDTH-1:0] data_in       [0:SIZE-1] /* 阵列产生的完整部分和行 */,
    input  wire logic                         ia_row_valid /* 当前完整输入行有效 */,
    input  wire logic                         ia_calc_done /* 当前有效行完成最终归约累加 */,
    input  wire logic                         ia_l1_switch /* 当前输入复用分组边界切换 */,
    input  wire logic                         send_ia_trigger /* 启动已就绪输入分组的行输出 */,
    input  wire logic                         ia_is_init_data /* 当前有效行属于部分和初始化阶段 */,
    input  wire logic                         replay_enable /* 允许读取已保存的中间部分和 */,
    input  wire logic                         direct_final_stream = 1'b0 /* 最终归约结果直接送入输出流水 */,
    input  wire logic                         frame_request = 1'b0 /* 当前帧命令请求检查存储资源 */,
    input  wire logic [((FRAME_COUNT > 1) ? $clog2(FRAME_COUNT) : 1)-1:0] frame_id = '0 /* 当前部分和帧的物理槽号 */,
    input  wire logic                         frame_accept = 1'b0 /* 当前帧命令已被接收 */,
    input  wire logic [31:0]                  frame_rows = 32'd0 /* 当前部分和帧的有效行数 */,
    input  wire logic [31:0]                  frame_reserve_rows = 32'd0 /* 本次帧命令需要预留的部分和行数 */,
    input  wire logic                         frame_init = 1'b0 /* 当前帧开始首次归约并初始化部分和 */,
    input  wire logic                         frame_final = 1'b0 /* 当前帧执行最终归约并输出结果 */,
    output wire                         frame_ready /* 部分和存储可接收当前帧命令 */,
    output wire                         frame_pressure /* 剩余部分和存储需要提前结束当前切片 */,
    output wire                         frame_complete /* 当前部分和帧的读写处理完成 */,
    output wire signed [DATA_WIDTH-1:0] data_out      [0:SIZE-1] /* 回送阵列继续累加的部分和行 */,
    output wire signed [DATA_WIDTH-1:0] acc_data_out  [0:SIZE-1] /* 送入量化输出通路的最终累加结果行 */,
    output wire                         acc_data_valid /* 当前最终累加结果行有效 */,
    output wire                         tile_calc_over /* 当前最终输出矩阵块已经完成计算 */,
    output wire                         capacity_fault /* 容量配置或实际存储访问超出限制 */,
    input  wire logic                    i_out_inplace_busy = 1'b0 /* 统一输出池仍有未读完的原地覆写行 */,
    output wire                         acc_inplace_valid /* 当前最终输出行采用原地覆写 PS 槽位 */,
    output wire [PS_RAM_ADDR_BITS-1:0]  acc_inplace_addr /* 当前最终输出行的原地覆写 PS 行地址 */
);
  logic signed [DATA_WIDTH-1:0] data_out_int [0:SIZE-1];
  logic signed [DATA_WIDTH-1:0] acc_data_out_int [0:SIZE-1];
  assign data_out = data_out_int;
  assign acc_data_out = acc_data_out_int;

    localparam int unsigned MAX_FRAME_LEN = MAX_IA_REUSE * SIZE;
    localparam int unsigned DEPTH = STORAGE_ROWS != 0 ? STORAGE_ROWS :
                                   MAX_FRAME_LEN * (FRAME_COUNT + 1);
    localparam int unsigned FIFO_VEC_WIDTH = DATA_WIDTH * SIZE;
    localparam int unsigned ROW_COUNT_WIDTH = SIZE > 1 ? $clog2(SIZE) : 1;

    logic [FIFO_VEC_WIDTH-1:0] matrix_data_vec, replay_data_vec;
    logic stream_calc_over;
    logic [ROW_COUNT_WIDTH-1:0] output_row;
    wire row_tile_end = ia_row_valid &&
        (output_row == ROW_COUNT_WIDTH'(SIZE-1) || ia_l1_switch);

    // DiP outputs one complete matrix row per valid cycle. PS RAM stores
    // that same row representation and supplies it directly to the array.
    always_comb begin
        for (int lane=0; lane<SIZE; lane++) begin
            matrix_data_vec[lane*DATA_WIDTH +: DATA_WIDTH] = data_in[lane];
            acc_data_out_int[lane] = data_in[lane];
            data_out_int[lane] = replay_data_vec[lane*DATA_WIDTH +: DATA_WIDTH];
        end
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            output_row <= '0;
        end else if (ia_row_valid) begin
            output_row <= row_tile_end ? '0 : output_row + ROW_COUNT_WIDTH'(1);
        end
    end

    localparam bit COMPRESS_ENABLED = PS_COMPRESS_ENABLE && (SIZE == 16) && (DATA_WIDTH == 32);

    generate if (COMPRESS_ENABLED) begin : g_compressed
        localparam bit INPLACE_MODE = (PS_EXTERNAL_RAM != 0) && p_fixed_ps_channels;
        logic frame_final_q;
        wire store_ready, store_complete;
        wire [FIFO_VEC_WIDTH-1:0] store_replay_data;
        wire [PS_RAM_ADDR_BITS-1:0] store_accept_start_row;
        logic [PS_RAM_ADDR_BITS-1:0] final_base_q [4];
        logic [3:0]                  final_inplace_q;
        logic [1:0]                  final_wr_ptr_q, final_rd_ptr_q;
        logic [PS_RAM_ADDR_BITS-1:0] final_row_off_q;
        logic [2:0]                  final_inflight_cnt_q;
        logic                        final_inflight_nz_q; // 预寄存 final_inflight_cnt_q != 0，缩短 init_blocked_by_inplace 组合深度
        logic                        final_last_d1_q;
        wire final_push = INPLACE_MODE && frame_accept && !direct_final_stream && frame_final;
        wire final_push_inplace = final_push && !frame_init;
        wire final_pop = INPLACE_MODE && acc_data_valid && !direct_final_stream && ia_l1_switch;
        wire final_pop_inplace = final_pop && final_inplace_q[final_rd_ptr_q];
        wire init_blocked_by_inplace = INPLACE_MODE && frame_init && !direct_final_stream &&
            (i_out_inplace_busy || final_inflight_nz_q || final_last_d1_q);
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                frame_final_q        <= 1'b0;
                final_inplace_q      <= 4'b0;
                final_wr_ptr_q       <= 2'd0;
                final_rd_ptr_q       <= 2'd0;
                final_row_off_q      <= '0;
                final_inflight_cnt_q <= 3'd0;
                final_inflight_nz_q  <= 1'b0;
                final_last_d1_q      <= 1'b0;
                for (int i = 0; i < 4; i++) final_base_q[i] <= '0;
            end else if (ps_store_cfg_valid) begin
                final_inplace_q      <= 4'b0;
                final_wr_ptr_q       <= 2'd0;
                final_rd_ptr_q       <= 2'd0;
                final_row_off_q      <= '0;
                final_inflight_cnt_q <= 3'd0;
                final_inflight_nz_q  <= 1'b0;
                final_last_d1_q      <= 1'b0;
            end else begin
                if (frame_accept) frame_final_q <= frame_final;
                if (final_push) begin
                    final_base_q[final_wr_ptr_q]    <= store_accept_start_row;
                    final_inplace_q[final_wr_ptr_q] <= !frame_init;
                    final_wr_ptr_q                  <= final_wr_ptr_q + 2'd1;
                end
                if (INPLACE_MODE && acc_data_valid && !direct_final_stream) begin
                    if (ia_l1_switch) begin
                        final_row_off_q <= '0;
                        final_rd_ptr_q  <= final_rd_ptr_q + 2'd1;
                    end else begin
                        final_row_off_q <= final_row_off_q + PS_RAM_ADDR_BITS'(1);
                    end
                end
                case ({final_push_inplace, final_pop_inplace})
                    2'b10: begin
                        final_inflight_cnt_q <= final_inflight_cnt_q + 3'd1;
                        final_inflight_nz_q  <= 1'b1;
                    end
                    2'b01: begin
                        final_inflight_cnt_q <= final_inflight_cnt_q - 3'd1;
                        final_inflight_nz_q  <= (final_inflight_cnt_q != 3'd1);
                    end
                    default: ;
                endcase
                final_last_d1_q <= final_pop_inplace;
            end
        end
        assign acc_inplace_valid = INPLACE_MODE && !direct_final_stream && final_inplace_q[final_rd_ptr_q];
        assign acc_inplace_addr  = final_base_q[final_rd_ptr_q] + final_row_off_q;
        // u_store.frame_request 已包含 !init_blocked_by_inplace，store_ready 本身已隐含该条件
        assign frame_ready = direct_final_stream || store_ready;
        assign frame_complete = direct_final_stream ? stream_calc_over : store_complete;
        assign replay_data_vec = direct_final_stream ? '0 : store_replay_data;
        ps_frame_store #(
            .MAX_FRAME_ROWS(MAX_IA_REUSE * SIZE),
            .FRAME_COUNT(FRAME_COUNT),
            .POOL_BYTES(PS_POOL_BYTES),
            .BANK_BYTES(PS_BANK_BYTES),
            .EXTERNAL_RAM(PS_EXTERNAL_RAM),
            .p_fixed_ps_channels(p_fixed_ps_channels),
            .DIRECTORY_ROWS(PS_DIRECTORY_ROWS),
            .RAM_ADDR_BITS(PS_RAM_ADDR_BITS)
        ) u_store (
            .clk(clk), .rst_n(rst_n),
            .cfg_valid(ps_store_cfg_valid), .cfg_pool_bank_words(ps_pool_bank_words),
            .cfg_pool_bank_count(ps_pool_bank_count),
            .cfg_directory_stride(ps_directory_stride),
            .ram_read_en(ps_ram_read_en), .ram_read_addr(ps_ram_read_addr),
            .ram_read_data(ps_ram_read_data), .ram_write_en(ps_ram_write_en),
            .ram_write_addr(ps_ram_write_addr), .ram_write_data(ps_ram_write_data),
            .frame_request(frame_request && !direct_final_stream && !init_blocked_by_inplace),
            .frame_accept(frame_accept), .frame_accept_permit(!direct_final_stream),
            .frame_id(frame_id), .frame_reserve_rows(frame_reserve_rows),
            .frame_rows(frame_rows),
            .frame_init(frame_init), .frame_final(frame_final),
            .frame_ready(store_ready), .capacity_fault(capacity_fault),
            .frame_pressure(frame_pressure), .frame_complete(store_complete),
            .write_valid(ia_row_valid && !frame_final_q && !direct_final_stream), .write_data(matrix_data_vec),
            .write_frame_end(ia_l1_switch && !direct_final_stream),
            .replay_trigger(send_ia_trigger && !direct_final_stream),
            .replay_data(store_replay_data), .replay_valid(),
            .o_accept_start_row(store_accept_start_row)
        );
    end else begin : g_raw
        assign acc_inplace_valid = 1'b0;
        assign acc_inplace_addr  = '0;
        assign ps_ram_read_en = '0;
        assign ps_ram_write_en = '0;
        assign ps_ram_read_addr = '{default:'0};
        assign ps_ram_write_addr = '{default:'0};
        assign ps_ram_write_data = '{default:'0};
        assign frame_ready = 1'b1;
        assign frame_pressure = 1'b0;
        assign frame_complete = direct_final_stream && stream_calc_over;
        ps_buffer_wide_fifo #(
            .DEPTH(DEPTH), .DATA_WIDTH(FIFO_VEC_WIDTH),
            .FRAME_COUNT(FRAME_COUNT), .MAX_FRAME_LEN(MAX_FRAME_LEN)
        ) u_ps_buffer_fifo (
            .clk(clk), .rst_n(rst_n), .data_in(matrix_data_vec),
            .input_valid_i(ia_row_valid && !ia_calc_done),
            .ia_l1_switch_i(ia_l1_switch && !direct_final_stream),
            .send_ia_trigger_i(send_ia_trigger && !direct_final_stream),
            .replay_enable_i(replay_enable), .capacity_fault(capacity_fault),
            .replay_ready(), .data_out(replay_data_vec)
        );
    end endgenerate

    assign acc_data_valid = ia_row_valid && ia_calc_done;
    assign tile_calc_over = row_tile_end && ia_calc_done;
    assign stream_calc_over = ia_l1_switch && ia_calc_done;
`ifdef NPU_SIM_ASSERT
    initial forever @(posedge clk) if (rst_n && direct_final_stream) begin
        if (frame_accept) assert (frame_init && frame_final)
            else $fatal(1, "Direct output requires a single reduction tile");
        if (ia_row_valid) assert (ia_is_init_data && ia_calc_done)
            else $fatal(1, "Direct output rows must have no partial-sum dependency");
    end
`endif
endmodule

`default_nettype wire
