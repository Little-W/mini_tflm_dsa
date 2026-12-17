// -----------------------------------------------------------------------------
// 模块文件: kernel_loader_buffer.sv
// 功能说明: 权重加载器片上行缓冲与脉动阵列喂数单元
// -----------------------------------------------------------------------------
`default_nettype none
// 管理两个逻辑装载槽和独立发送存储，输出计算阵列需要的权重排列。
module kernel_loader_buffer #(
    parameter int unsigned DATA_WIDTH = 8,
    parameter int unsigned SIZE = 4,
    parameter bit p_external_lane_gate = 1'b0
) (
    input  wire logic clk, // 权重存储及槽位控制的工作时钟。
    input  wire logic rst_n, // 低有效同步复位。
    input  wire logic cache_flush, // 同步清空槽位占用和发送状态。
    input  wire logic discard_head, // 请求释放队首已装载分块。
    input  wire logic load_start, // 请求预留下一逻辑槽位用于装载。
    output wire load_slot_id, // 当前可用于装载的逻辑槽号。
    input  wire logic row_valid, // 输入的一整行权重数据有效。
    input  wire logic row_slot, // 输入行所属的逻辑槽号。
    input  wire logic [$clog2(SIZE)-1:0] row_idx, // 输入行在分块内的行索引。
    input  wire logic signed [DATA_WIDTH-1:0] row_data [SIZE], // 输入行中各列的有符号权重元素。
    input  wire logic load_done, // 当前装载分块的全部行已经返回。
    input  wire logic done_slot, // 装载完成的逻辑槽号。
    input  wire logic send_start, // 请求发送队首已装载分块。
    output wire load_ready, // 下一装载槽位空闲，可接受装载请求。
    output wire load_commit, // 装载完成信息已经写入槽位状态。
    output wire load_commit_slot, // 本周期完成装载登记的逻辑槽号。
    output wire discard_ready, // 队首分块已装载且当前可被释放。
    output wire weight_data_valid, // 队首分块可启动发送。
    output wire weight_sending_done, // 当前分块的最后一组权重已经输出。
    output wire store_weight_req, // 本周期输出的权重需要写入计算阵列。
    output wire signed [DATA_WIDTH-1:0] weight_out [SIZE] // 按阵列对角输入顺序排列的权重向量。
);
    //! 0. 常量与内部信号
    //! --------------------

  logic load_commit_int;
  logic load_commit_slot_int;
  logic weight_sending_done_int;
  logic store_weight_req_int;
  assign load_commit = load_commit_int;
  assign load_commit_slot = load_commit_slot_int;
  assign weight_sending_done = weight_sending_done_int;
  assign store_weight_req = store_weight_req_int;

    localparam int p_slot_count = 2;
    localparam int p_storage_slots = 3;
    localparam int p_index_width = (SIZE <= 1) ? 1 : $clog2(SIZE);
    localparam int p_valid_width = $clog2(SIZE + 1);
    localparam int p_row_width = DATA_WIDTH * SIZE;
    localparam int p_depth = p_storage_slots * SIZE;
    localparam int p_addr_width = $clog2(p_depth);

    logic wr_slot, rd_slot;
    logic [p_slot_count-1:0] slot_reserved, slot_loaded;
    logic [p_valid_width-1:0] load_valid_cols [p_slot_count];
    logic [p_valid_width-1:0] slot_valid_cols [p_slot_count];
    logic [p_valid_width-1:0] send_valid_cols;
    logic [p_index_width-1:0] emit_col_idx;
    logic [p_index_width-1:0] output_column_q;
    logic [SIZE-1:0] output_lane_valid_q;
    logic send_active, send_pending, send_prefetch;
    logic row_valid_q, row_slot_q, load_done_q, done_slot_q;
    logic [p_index_width-1:0] row_idx_q;
    logic [p_row_width-1:0] row_data_vec, row_data_vec_q;
    logic [1:0] slot_storage [p_slot_count];
    logic [1:0] active_storage;
    logic load_fire, send_fire, discard_fire, emit_fire, send_complete_event;
    logic [p_valid_width-1:0] row_count_nxt;
    logic [p_index_width-1:0] read_column;
    logic [p_index_width:0] read_row_ext [SIZE];
    logic [p_index_width-1:0] read_row [SIZE];
    logic [p_index_width:0] output_bank_ext [SIZE];
    logic [p_index_width-1:0] output_bank [SIZE];
    logic [DATA_WIDTH-1:0] output_column_data [SIZE];

    logic column_i_wr_en, column_i_rd_en;
    logic [p_addr_width-1:0] column_i_wr_addr;
    logic [p_addr_width-1:0] column_i_rd_addr [SIZE];
    logic [DATA_WIDTH-1:0] column_i_wr_data [SIZE];
    logic column_i_wr_mask;
    logic [DATA_WIDTH-1:0] column_o_rd_data [SIZE];

    //! 1. 输入与发送地址
    //! --------------------

    assign load_fire = load_start && load_ready;
    assign discard_fire = discard_head && discard_ready;
    assign send_fire = send_start && weight_data_valid && !discard_fire;
    assign emit_fire = !send_pending && (send_active || send_prefetch);
    assign send_complete_event = emit_fire && ((SIZE == 1) || (!send_prefetch && emit_col_idx == '0));
    logic [p_valid_width-1:0] row_idx_p1;
    assign row_idx_p1 = p_valid_width'(row_idx_q) + p_valid_width'(1);
    assign row_count_nxt = row_valid_q && (row_idx_p1 > load_valid_cols[row_slot_q]) ?
        row_idx_p1 : load_valid_cols[row_slot_q];
    assign read_column = send_prefetch ? p_index_width'(SIZE - 1) : emit_col_idx;

    // 每列存储器使用一个同步读端口和一个写端口，完整行并行写入各列；二次幂尺寸直接拼接地址消除乘加。
    // 输出列号与同步读取同时更新，生成阵列要求的对角排列。
    assign column_i_wr_en = row_valid_q && slot_reserved[row_slot_q] && !cache_flush;
    if ((SIZE > 1) && ((SIZE & (SIZE - 1)) == 0)) begin : g_wr_addr_pow2
        assign column_i_wr_addr = p_addr_width'({slot_storage[row_slot_q], row_idx_q});
    end else begin : g_wr_addr_gen
        assign column_i_wr_addr = p_addr_width'(slot_storage[row_slot_q] * SIZE) + p_addr_width'(row_idx_q);
    end
    assign column_i_wr_mask = 1'b1;
    assign column_i_rd_en = rst_n && !cache_flush && emit_fire;
    for (genvar column = 0; column < SIZE; column++) begin : g_column_address
        assign row_data_vec[column*DATA_WIDTH+:DATA_WIDTH] = row_data[column];
        assign column_i_wr_data[column] = row_data_vec_q[column*DATA_WIDTH+:DATA_WIDTH];
        if ((SIZE & (SIZE - 1)) == 0) begin : g_pow2_idx
            assign read_row_ext[column] = '0;
            assign read_row[column] = p_index_width'(column) - read_column;
            assign output_bank_ext[column] = '0;
            assign output_bank[column] = output_column_q + p_index_width'(column);
        end else begin : g_gen_idx
            assign read_row_ext[column] = (read_column <= p_index_width'(column)) ?
                ((p_index_width+1)'(column) - {1'b0, read_column}) :
                ((p_index_width+1)'(column + SIZE) - {1'b0, read_column});
            assign read_row[column] = read_row_ext[column][p_index_width-1:0];
            assign output_bank_ext[column] = {1'b0, output_column_q} + (p_index_width+1)'(column);
            assign output_bank[column] = (output_bank_ext[column] >= (p_index_width+1)'(SIZE)) ?
                p_index_width'(output_bank_ext[column] - (p_index_width+1)'(SIZE)) :
                p_index_width'(output_bank_ext[column]);
        end
        if ((SIZE > 1) && ((SIZE & (SIZE - 1)) == 0)) begin : g_rd_addr_pow2
            assign column_i_rd_addr[column] = p_addr_width'({active_storage, read_row[column]});
        end else begin : g_rd_addr_gen
            assign column_i_rd_addr[column] = p_addr_width'(active_storage * SIZE) + p_addr_width'(read_row[column]);
        end
        assign weight_out[column] = $signed(output_column_data[column]);
    end

    if ((SIZE & (SIZE - 1)) == 0) begin : g_output_rotation
        localparam int p_stages = (p_index_width + 1) / 2;
        logic [DATA_WIDTH-1:0] rotated_data [p_stages+1][SIZE];
        // 每级并行选择四种固定距离，复用前一级的完整通道结果。
        for (genvar column = 0; column < SIZE; column++) begin : g_input
            assign rotated_data[0][column] = column_o_rd_data[column];
        end
        for (genvar stage = 0; stage < p_stages; stage++) begin : g_stage
            localparam int p_low_bit = (p_index_width > 2 * stage + 1) ?
                p_index_width - 2 * stage - 2 : 0;
            localparam int p_select_bits = (p_index_width > 2 * stage + 1) ? 2 : 1;
            if ((stage == p_stages - 1) && !p_external_lane_gate) begin : g_last_stage
                // 末级旋转复用器内联折叠 output_lane_valid_q 置零门控，消除独立的 256-LUT2 后置清零层。
                for (genvar column = 0; column < SIZE; column++) begin : g_column
                    logic [1:0] sel;
                    assign sel = 2'(output_column_q[p_low_bit +: p_select_bits]);
                    always_comb begin
                        if (!output_lane_valid_q[column]) begin
                            rotated_data[stage+1][column] = '0;
                        end else begin
                            unique case (sel)
                                2'd0:    rotated_data[stage+1][column] = rotated_data[stage][column];
                                2'd1:    rotated_data[stage+1][column] = rotated_data[stage][(column + (1 << p_low_bit)) % SIZE];
                                2'd2:    rotated_data[stage+1][column] = rotated_data[stage][(column + (2 << p_low_bit)) % SIZE];
                                default: rotated_data[stage+1][column] = rotated_data[stage][(column + (3 << p_low_bit)) % SIZE];
                            endcase
                        end
                    end
                end
            end else begin : g_mid_stage
                for (genvar column = 0; column < SIZE; column++) begin : g_column
                    kernel_column_select4 #(.p_width(DATA_WIDTH)) u_select (
                        .i_select(2'(output_column_q[p_low_bit +: p_select_bits])),
                        .i_data0(rotated_data[stage][column]),
                        .i_data1(rotated_data[stage][(column + (1 << p_low_bit)) % SIZE]),
                        .i_data2(rotated_data[stage][(column + (2 << p_low_bit)) % SIZE]),
                        .i_data3(rotated_data[stage][(column + (3 << p_low_bit)) % SIZE]),
                        .o_data(rotated_data[stage+1][column])
                    );
                end
            end
        end
        for (genvar column = 0; column < SIZE; column++) begin : g_output
            assign output_column_data[column] = rotated_data[p_stages][column];
        end
    end else begin : g_output_index
        for (genvar column = 0; column < SIZE; column++) begin : g_column
            assign output_column_data[column] = (p_external_lane_gate || output_lane_valid_q[column]) ?
                column_o_rd_data[output_bank[column]] : '0;
        end
    end

    //! 2. 输入寄存与槽位管理
    //! ------------------------

    always_ff @(posedge clk) begin
        if (!rst_n || cache_flush) begin
            row_valid_q <= 1'b0;
            load_done_q <= 1'b0;
        end else begin
            row_valid_q <= row_valid;
            load_done_q <= load_done;
        end
    end

    always_ff @(posedge clk) begin
        row_slot_q  <= row_slot;
        row_idx_q   <= row_idx;
        done_slot_q <= done_slot;
    end

    // 数据寄存仅在 row_valid 有效时采样，避免 256 位数据总线的无效翻转与同步复位开销。
    always_ff @(posedge clk) begin
        if (row_valid) begin
            row_data_vec_q <= row_data_vec;
        end
    end

    // 两个逻辑槽位用于预取，第三个物理槽位保存正在发送的权重。
    // send_pending 周期交换物理槽位，释放的逻辑槽位可立即接收下一块权重。
    always_ff @(posedge clk) begin
        if (!rst_n || cache_flush) begin
            wr_slot <= 1'b0;
            rd_slot <= 1'b0;
            slot_reserved <= '0;
            slot_loaded <= '0;
            slot_storage[0] <= 2'd0;
            slot_storage[1] <= 2'd1;
            active_storage <= 2'd2;
            load_commit_int <= 1'b0;
        end else begin
            load_commit_int <= 1'b0;
            if (load_fire) begin
                if (wr_slot) begin
                    slot_reserved[1] <= 1'b1;
                    slot_loaded[1] <= 1'b0;
                end else begin
                    slot_reserved[0] <= 1'b1;
                    slot_loaded[0] <= 1'b0;
                end
                wr_slot <= ~wr_slot;
            end
            // 完成指示与最后一行可以同时到达，行数使用本周期更新值。
            if (load_done_q) begin
                load_commit_int <= 1'b1;
                if (done_slot_q) slot_loaded[1] <= 1'b1;
                else slot_loaded[0] <= 1'b1;
            end
            if (discard_fire) begin
                if (rd_slot) begin
                    slot_reserved[1] <= 1'b0;
                    slot_loaded[1] <= 1'b0;
                end else begin
                    slot_reserved[0] <= 1'b0;
                    slot_loaded[0] <= 1'b0;
                end
                rd_slot <= ~rd_slot;
            end
            if (send_pending) begin
                if (rd_slot) begin
                    slot_reserved[1] <= 1'b0;
                    slot_loaded[1] <= 1'b0;
                    active_storage <= slot_storage[1];
                    slot_storage[1] <= active_storage;
                end else begin
                    slot_reserved[0] <= 1'b0;
                    slot_loaded[0] <= 1'b0;
                    active_storage <= slot_storage[0];
                    slot_storage[0] <= active_storage;
                end
            end
            if (send_complete_event) begin
                rd_slot <= ~rd_slot;
            end
        end
    end

    // 槽位有效列数与提交槽号在装载/完成事件中写入后再消费，去除同步复位以压缩控制集。
    always_ff @(posedge clk) begin
        if (load_fire) begin
            if (wr_slot) load_valid_cols[1] <= '0;
            else load_valid_cols[0] <= '0;
        end
        if (row_valid_q) begin
            if (row_slot_q) load_valid_cols[1] <= row_count_nxt;
            else load_valid_cols[0] <= row_count_nxt;
        end
        if (load_done_q) begin
            load_commit_slot_int <= done_slot_q;
            if (done_slot_q) begin
                slot_valid_cols[1] <= (row_valid_q && row_slot_q) ?
                    row_count_nxt : load_valid_cols[1];
            end else begin
                slot_valid_cols[0] <= (row_valid_q && !row_slot_q) ?
                    row_count_nxt : load_valid_cols[0];
            end
        end
    end

    // 接收发送请求后的第二个周期输出首组权重，后续每周期输出一组。
    always_ff @(posedge clk) begin
        if (!rst_n || cache_flush) begin
            send_active <= 1'b0;
            send_pending <= 1'b0;
            send_prefetch <= 1'b0;
            store_weight_req_int <= 1'b0;
            weight_sending_done_int <= 1'b0;
            output_lane_valid_q <= '0;
        end else begin
            store_weight_req_int <= 1'b0;
            weight_sending_done_int <= 1'b0;
            if (send_fire) begin
                send_pending <= 1'b1;
            end
            if (send_pending) begin
                send_pending <= 1'b0;
                send_prefetch <= 1'b1;
            end else if (emit_fire) begin
                send_prefetch <= 1'b0;
                send_active <= !send_complete_event;
                store_weight_req_int <= 1'b1;
                weight_sending_done_int <= send_complete_event;
                for (int column = 0; column < SIZE; column++) begin
                    output_lane_valid_q[column] <= p_valid_width'(column) < send_valid_cols;
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (send_fire) send_valid_cols <= slot_valid_cols[rd_slot];
        if (!send_pending && emit_fire) begin
            output_column_q <= read_column;
            if (!send_complete_event) begin
                emit_col_idx <= send_prefetch ? p_index_width'(SIZE - 2) : (emit_col_idx - 1'b1);
            end
        end
    end

    //! 3. 输出与权重存储器
    //! ----------------------

    assign load_slot_id = wr_slot;
    assign load_ready = !cache_flush && !slot_reserved[wr_slot];
    assign weight_data_valid = !cache_flush && slot_loaded[rd_slot] && !send_active && !send_pending && !send_prefetch;
    assign discard_ready = weight_data_valid;

    generate if (1) begin : g_column_storage
        for (genvar column = 0; column < SIZE; column++) begin : g_column_ram
            // 三个物理槽位在读写间严格互斥（slot_storage[0/1] 与 active_storage 互不相同），
            // 启用 p_no_change_collision 消除每列 1R1W SRAM 外的写缓冲与转发寄存器。
            regfile #(
                .p_data_width(DATA_WIDTH),
                .p_depth(p_depth),
                .p_addr_width(p_addr_width),
                .p_write_unit(DATA_WIDTH),
                .p_sync_read(1'b1),
                .p_no_change_collision(1'b1),
                .p_asic_force_sram(SIZE == 16 && DATA_WIDTH == 16)
            ) u_column (
                .clk(clk),
                .i_wr_en(column_i_wr_en),
                .i_wr_addr(column_i_wr_addr),
                .i_wr_data(column_i_wr_data[column]),
                .i_wr_mask(column_i_wr_mask),
                .i_rd_en(column_i_rd_en),
                .i_rd_addr(column_i_rd_addr[column]),
                .o_rd_data(column_o_rd_data[column])
            );
        end
    end endgenerate

endmodule

`default_nettype wire
