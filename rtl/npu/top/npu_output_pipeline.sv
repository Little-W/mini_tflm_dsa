`default_nettype none

// 逐通道量化、偏置读取、输出分组和写回控制。
module npu_output_pipeline #(
    parameter int unsigned p_bus_width = 32'd64,
    parameter int unsigned p_dim_count_width = 32'd16,
    parameter int unsigned p_enable_is_mode = 32'd1,
    parameter int unsigned p_enable_per_channel = 32'd1,
    parameter int unsigned p_ia_reuse_num_max = 32'd32,
    parameter int unsigned p_oa_fifo_banks = 32'd32,
    parameter int unsigned p_oa_s16_fifo_banks = 32'd4,
    parameter int unsigned p_reg_width = 32'd32,
    parameter int unsigned p_requant_max_ia_reuse = 32'd32,
    parameter int unsigned p_size = 32'd16,
    parameter int unsigned p_requant_compute_lanes = 32'd2,
    parameter int unsigned p_s16_reserve_width = 32'd3,
    parameter int unsigned p_s8_reserve_width = 32'd6,
    parameter bit p_int8_profile = 1'b0
) (
    input wire logic signed [31:0] i_acc_data_out [p_size], // 计算阵列返回的有符号累加结果向量。
    input wire logic i_acc_data_valid, // 计算阵列累加结果有效。
    input wire logic signed [p_reg_width-1:0] i_act_max, // 量化输出的有符号激活上限。
    input wire logic signed [p_reg_width-1:0] i_act_min, // 量化输出的有符号激活下限。
    input wire logic i_cfg_dataflow_mode_eff, // 量化使用的数据流方式，一表示输入驻留。
    input wire logic clk, // 输出处理流水线的工作时钟。
    input wire logic rst_n, // 低有效复位，清除输出处理的有效状态。
    input wire logic [p_reg_width-1:0] i_dst_row_stride_b, // 外部输出矩阵相邻行的字节跨度。
    input wire logic signed [p_reg_width-1:0] i_dst_zp, // 量化结果需要加上的有符号输出零点。
    input wire logic signed [31:0] i_dw_quant_accumulator [p_size], // 深度卷积提交的有符号累加结果向量。
    input wire logic [p_size-1:0] i_dw_quant_mask, // 深度卷积量化请求的有效通道掩码。
    input wire logic signed [31:0] i_dw_quant_maximum, // 深度卷积量化结果的有符号上限。
    input wire logic signed [31:0] i_dw_quant_minimum, // 深度卷积量化结果的有符号下限。
    input wire logic signed [31:0] i_dw_quant_multiplier [p_size], // 深度卷积各通道的有符号量化乘数。
    input wire logic signed [31:0] i_dw_quant_offset, // 深度卷积量化结果需要加上的输出零点。
    input wire logic i_dw_quant_req_tag, // 随深度卷积量化结果返回的请求标签。
    input wire logic i_dw_quant_req_valid, // 深度卷积量化请求有效。
    input wire logic i_requant_group_waiting,
    input wire logic i_s16_quant_valid,
    output logic o_s16_quant_ready,
    input wire logic [4:0] i_s16_quant_tag,
    input wire logic signed [63:0] i_s16_quant_acc,
    input wire logic signed [31:0] i_s16_quant_multiplier,
    input wire logic signed [6:0] i_s16_quant_shift,
    input wire logic signed [15:0] i_s16_quant_min, i_s16_quant_max,
    output logic o_s16_quant_valid,
    input wire logic i_s16_quant_ready,
    output logic [4:0] o_s16_quant_tag,
    output logic signed [15:0] o_s16_quant_data,
    output logic o_s16_quant_error,
    input wire logic i_s16_quant_flush,
    output logic o_s16_quant_idle,
    input wire logic [5:0] i_dw_quant_right [p_size], // 深度卷积各通道乘积的右移位数。
    input wire logic [31:0] i_exec_dst_base, // 当前执行任务的输出起始字节地址。
    input wire logic i_exec_init_oa, // 初始化当前执行任务的输出写回控制。
    input wire logic i_exec_init_requant, // 初始化量化配置并屏蔽当拍累加输入。
    input wire logic [31:0] i_exec_k, // 输出写回的行维度长度。
    input wire logic [31:0] i_exec_m, // 输出写回的列维度长度及输入驻留偏置范围。
    input wire logic signed [31:0] i_exec_q_mult, // 整张量量化乘数或逐通道乘数表首地址。
    input wire logic signed [31:0] i_exec_q_shift, // 整张量量化移位量或逐通道移位表首地址。
    input wire logic [31:0] i_exec_stream_k, // 量化输入流的行维度长度。
    input wire logic [31:0] i_exec_stream_m, // 量化输入流的列维度长度。
    input wire logic [p_reg_width-1:0] i_ia_reuse_num_eff, // 当前输入复用组包含的输出行分块数。
    input wire logic i_init_cfg_oa, // 保存输出缓冲的行合并配置。
    input wire logic i_is_mode, // 当前任务采用输入驻留数据流。
    input wire logic i_load_quant_granted, // 量化参数装载请求取得资源授予。
    input wire logic [4:0] i_oa_chunk_cols_pre, // 待保存的权重驻留输出合并列数。
    input wire logic i_oa_dma_busy, // 输出 DMA 仍在执行写入。
    input wire logic i_oa_dma_done, // 当前输出 DMA 写入完成。
    input wire logic i_oa_dma_src_wready, // 输出 DMA 可接收当前写入数据拍。
    input wire logic i_oa_is_coalesce_pre, // 输入驻留模式允许合并相邻输出行。
    input wire logic i_oa_ws_coalesce_pre, // 权重驻留模式允许合并相邻输出行。
    input wire logic [p_s16_reserve_width-1:0] i_output_s16_ready_threshold, // 十六位输出缓冲允许接收的占用阈值。
    input wire logic [p_s8_reserve_width-1:0] i_output_s8_ready_threshold, // 八位输出缓冲允许接收的占用阈值。
    input wire logic i_output_pending, // 当前输入分组需要生成最终输出。
    input wire logic i_ps_capacity_fault, // 部分和容量异常，屏蔽待进入量化的累加结果。
    input wire logic [p_bus_width-1:0] i_quant_dma_raw_data, // DMA 返回的原始量化参数数据拍。
    input wire logic i_quant_dma_raw_valid, // DMA 返回的量化参数数据拍有效。
    input wire logic [31:0] i_requant_group_rows, // 即将送入量化器的分组行数。
    input wire logic i_requant_group_start, // 请求量化器预留下一组输入的处理容量。
    input wire logic i_run_16x8, // 当前任务采用十六位输出数据格式。
    input wire logic i_run_vector, // 当前执行向量任务，可使用共享深度卷积量化。
    input wire logic i_tile_calc_over, // 当前累加结果为分块最后一行。
    input wire logic i_use_per_channel_eff, // 当前任务启用逐通道量化参数。
    input wire logic i_write_oa_granted, // 输出写回请求取得 DMA 资源授予。
    output logic o_dw_quant_req_ready, // 共享量化器可接收深度卷积请求。
    output logic o_dw_quant_cancelled,
    output logic [1:0] o_dw_quant_cancelled_mask,
    output logic o_dw_quant_rsp_tag, // 深度卷积量化返回对应的请求标签。
    output logic o_dw_quant_rsp_valid, // 深度卷积量化结果有效。
    output logic o_fifo_full_flag, // 当前输出缓冲已达到需要暂停接收的容量阈值。
    output logic o_fifo_issue_full_flag, // 当前分组需要输出且缓冲容量不足。
    output logic [1:0] o_fifo_issue_blocked, // 八位和十六位输出格式各自的发送阻塞条件。
    output logic o_load_quant_req, // 请求装载逐通道量化参数。
    output logic o_oa_calc_over, // 当前任务的全部输出写回完成。
    output logic [p_reg_width-1:0] o_oa_dma_base_addr, // 当前输出 DMA 写入的起始字节地址。
    output logic [7:0] o_oa_dma_burst_len_m1, // 当前输出 DMA 每行的传输拍数减一。
    output logic [p_reg_width-1:0] o_oa_dma_row_stride, // 当前输出 DMA 相邻行起点的字节跨度。
    output logic [p_reg_width-1:0] o_oa_dma_rows_to_write, // 当前输出 DMA 需要写入的行数。
    output logic [p_bus_width-1:0] o_oa_dma_src_wdata, // 送往输出 DMA 的写入数据拍。
    output logic [p_bus_width/8-1:0] o_oa_dma_src_wmask, // 输出 DMA 数据拍的字节有效掩码。
    output logic o_oa_dma_src_wvalid, // 输出 DMA 写入数据拍有效。
    output logic o_oa_dma_start, // 启动当前输出 DMA 写入请求。
    output logic [p_reg_width-1:0] o_quant_dma_base_addr, // 当前量化参数 DMA 读取的起始字节地址。
    output logic [7:0] o_quant_dma_burst_len_m1, // 当前量化参数 DMA 的传输拍数减一。
    output logic o_quant_dma_start, // 启动量化参数 DMA 读取请求。
    output logic o_quant_params_valid, // 当前计算需要的量化参数已经准备完成。
    output logic o_requant_group_ready, // 量化器可接受下一组输入。
    output logic signed [7:0] o_requant_out [p_size], // 完成量化和激活限幅的八位结果向量。
    output logic o_write_oa_req // 请求取得输出 DMA 写回资源。
);

    logic [p_bus_width-1:0] fifo_output_data;
    logic [p_bus_width/8-1:0] fifo_output_mask;
    logic fifo_output_ready;
    logic fifo_output_req;
    logic fifo_output_switch_row;
    logic fifo_output_valid;
    logic fifo_s16_full_flag;
    logic [p_bus_width-1:0] fifo_s16_output_data;
    logic [p_bus_width/8-1:0] fifo_s16_output_mask;
    logic fifo_s16_output_req;
    logic fifo_s16_output_switch_row;
    logic fifo_s16_output_valid;
    logic fifo_s8_full_flag;
    logic [p_bus_width-1:0] fifo_s8_output_data;
    logic [p_bus_width/8-1:0] fifo_s8_output_mask;
    logic fifo_s8_output_req;
    logic fifo_s8_output_switch_row;
    logic fifo_s8_output_valid;
    logic [$clog2(p_size)-1:0] fifo_vec_valid_num_col;
    logic [$clog2(p_size)-1:0] fifo_vec_valid_num_row;
    logic [p_size*16-1:0] in_vec_s16;
    logic [p_size*8-1:0] in_vec_s8;
    logic load_quant_req_s8;
    logic [4:0] oa_coalesce_cols;
    logic [4:0] oa_coalesce_cols_pre;
    logic oa_coalesce_group_start;
    logic [4:0] oa_coalesce_rows;
    logic oa_row_coalesce;
    logic oa_row_coalesce_pre;
    logic quant_params_valid_s8;
    logic signed [15:0] requant_out_s16 [p_size];
    logic requant_out_tile_done;
    logic requant_out_valid;

    // 逐通道量化
    logic requant_in_clear;
    logic requant_init_cfg;
    assign requant_in_clear = i_exec_init_requant || i_ps_capacity_fault;
    // 矩阵配置只在矩阵任务期间初始化共享流水。
    assign requant_init_cfg = i_exec_init_requant && !i_run_vector;

`ifdef NPU_SIM_ASSERT
    // 检查矩阵启动、向量运行和任务切换时的初始化资格。
    assert property (@(posedge clk) disable iff (!rst_n)
        i_run_vector |-> !requant_init_cfg);
    assert property (@(posedge clk) disable iff (!rst_n)
        (!i_run_vector && i_exec_init_requant) |-> requant_init_cfg);
`endif
    assign o_load_quant_req = load_quant_req_s8;
    assign o_quant_params_valid = quant_params_valid_s8;
        vec_requant #(.BUS_WIDTH(p_bus_width),
            .VLEN        (p_size),
            .REG_WIDTH   (p_reg_width),
            .MAX_IA_REUSE(p_requant_max_ia_reuse),
            .p_compute_lanes(p_requant_compute_lanes),
            .p_parameter_output(1'b0),
            .p_input_rows(p_ia_reuse_num_max * p_size),
            .ENABLE_PER_CHANNEL(p_enable_per_channel),
            .ENABLE_IS_MODE(p_enable_is_mode),
            .ENABLE_S16(1)
    ) u_vec_requant (
        .i_dw_enable(i_run_vector),
        .i_dw_valid(i_dw_quant_req_valid), .o_dw_ready(o_dw_quant_req_ready),
        .o_dw_cancelled(o_dw_quant_cancelled), .o_dw_cancelled_mask(o_dw_quant_cancelled_mask),
        .i_s16_req_valid(i_s16_quant_valid), .o_s16_req_ready(o_s16_quant_ready),
        .i_s16_req_tag(i_s16_quant_tag), .i_s16_req_value(i_s16_quant_acc),
        .i_s16_req_multiplier(i_s16_quant_multiplier), .i_s16_req_shift(i_s16_quant_shift),
        .i_s16_req_minimum(i_s16_quant_min), .i_s16_req_maximum(i_s16_quant_max),
        .o_s16_rsp_valid(o_s16_quant_valid), .i_s16_rsp_ready(i_s16_quant_ready),
        .o_s16_rsp_tag(o_s16_quant_tag), .o_s16_rsp_data(o_s16_quant_data), .o_s16_rsp_error(o_s16_quant_error),
        .i_s16_flush(i_s16_quant_flush), .o_s16_idle(o_s16_quant_idle),
        .i_dw_tag(i_dw_quant_req_tag), .i_dw_accumulator(i_dw_quant_accumulator),
        .i_dw_multiplier(i_dw_quant_multiplier), .i_dw_right(i_dw_quant_right),
        .i_dw_mask(i_dw_quant_mask), .i_dw_offset(i_dw_quant_offset),
        .i_dw_minimum(i_dw_quant_minimum), .i_dw_maximum(i_dw_quant_maximum),
        .o_dw_valid(o_dw_quant_rsp_valid), .o_dw_tag(o_dw_quant_rsp_tag),
        .i_group_start(i_requant_group_start),
        .i_group_waiting(i_requant_group_waiting),
        .i_group_rows(i_requant_group_rows),
        .o_group_ready(o_requant_group_ready),
        .clk               (clk),
        .rst_n             (rst_n),
        .init_cfg          (requant_init_cfg),
        .cfg_per_channel   (i_use_per_channel_eff),
        .cfg_dataflow_mode (i_cfg_dataflow_mode_eff),
        .cfg_s16           (i_run_16x8),
        .activation_min_in (i_act_min),
        .activation_max_in (i_act_max),
        .dst_offset_in     (i_dst_zp),
        .multiplier_in     (i_exec_q_mult),
        .shift_in          (i_exec_q_shift),
        .load_quant_req    (load_quant_req_s8),
        .load_quant_granted(i_load_quant_granted),
        .quant_params_valid(quant_params_valid_s8),
            .k                 (i_exec_stream_k),
            .m                 (i_exec_stream_m),
            .ia_reuse_num_in   (i_ia_reuse_num_eff),
            .dma_start         (o_quant_dma_start),
            .dma_base_addr     (o_quant_dma_base_addr),
            .dma_burst_len_m1  (o_quant_dma_burst_len_m1),
            .dma_raw_data      (i_quant_dma_raw_data),
            .dma_raw_valid     (i_quant_dma_raw_valid),
            .in_valid          (i_acc_data_valid && !requant_in_clear),
            .in_tile_done      (i_tile_calc_over && i_acc_data_valid && !requant_in_clear),
            .in_vec_s32        (i_acc_data_out),
        .out_valid         (requant_out_valid),
        .out_tile_done     (requant_out_tile_done),
            .out_vec_s8        (o_requant_out),
            .out_vec_s16       (requant_out_s16),
            .quant_multiplier_lane(),
            .quant_shift_lane()
        );
    genvar i;
    generate
        for (i = 0; i < p_size; i = i + 1) begin : gen_unpack_in_vec
            assign in_vec_s8[i*8+:8] = o_requant_out[i];
            assign in_vec_s16[i*16+:16] = requant_out_s16[i];
        end
    endgenerate
    assign fifo_output_req = i_run_16x8 ? fifo_s16_output_req : fifo_s8_output_req;
    assign fifo_output_valid = i_run_16x8 ? fifo_s16_output_valid : fifo_s8_output_valid;
    assign fifo_output_switch_row = i_run_16x8 ? fifo_s16_output_switch_row
                                             : fifo_s8_output_switch_row;
    assign fifo_output_mask = i_run_16x8 ? fifo_s16_output_mask : fifo_s8_output_mask;
    assign fifo_output_data = i_run_16x8 ? fifo_s16_output_data : fifo_s8_output_data;
    assign o_fifo_full_flag = i_run_16x8 ? fifo_s16_full_flag : fifo_s8_full_flag;
    logic fifo_s16_issue_full;
    // 两种格式独立准备容量条件，输入发送末级同时检查两个结果。
    always_comb begin
        case (i_run_16x8)
            1'b0, 1'b1: o_fifo_issue_blocked = {fifo_s16_issue_full,
                (!i_run_16x8 && i_output_pending && fifo_s8_full_flag)};
            default: o_fifo_issue_blocked = {1'b0, (o_fifo_full_flag && i_output_pending)};
        endcase
    end
    assign o_fifo_issue_full_flag = |o_fifo_issue_blocked;
    assign oa_row_coalesce_pre = i_oa_ws_coalesce_pre || i_oa_is_coalesce_pre;
    assign oa_coalesce_cols_pre = i_is_mode ? i_ia_reuse_num_eff[4:0] : i_oa_chunk_cols_pre;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            oa_row_coalesce <= 0;
            oa_coalesce_cols <= 0;
        end else if (i_init_cfg_oa) begin
            oa_row_coalesce <= oa_row_coalesce_pre;
            oa_coalesce_cols <= oa_coalesce_cols_pre;
        end
    end
    // 输出缓冲
    vec_s8_to_fifo #(.BUS_WIDTH(p_bus_width),
        .VLEN (p_size),
        .BANKS(p_oa_fifo_banks),
        .ENABLE_TRANSPOSE(p_enable_is_mode),
        // 任务配置只在控制器和帧调度器均空闲时更新，合并输出期间保持方向。
        .p_cyclic_storage(1'b1)
    ) u_vec_s8_to_fifo (
        .clk              (clk),
        .rst_n            (rst_n),
        .in_valid         (requant_out_valid && !i_run_16x8),
        .in_tile_done     (requant_out_tile_done && !i_run_16x8),
        .in_vec_s8        (in_vec_s8),
        .oa_fifo_req      (fifo_s8_output_req),
        .transpose_mode   (i_is_mode),
        .coalesce_enable  (oa_row_coalesce),
        .coalesce_group_start(oa_coalesce_group_start),
        .coalesce_rows    (p_reg_width'(oa_coalesce_rows)),
        .coalesce_cols    (p_reg_width'(oa_coalesce_cols)),
        .i_ready_bank_threshold(32'(i_output_s8_ready_threshold)),
        .vec_valid_num_col(fifo_vec_valid_num_col),
        .vec_valid_num_row(fifo_vec_valid_num_row),
        .output_valid     (fifo_s8_output_valid),
        .output_row_switch(fifo_s8_output_switch_row),
        .output_ready     (fifo_output_ready && !i_run_16x8),
        .output_mask      (fifo_s8_output_mask),
        .output_data      (fifo_s8_output_data),
        .fifo_full_flag   (fifo_s8_full_flag)
    );
    generate
        if (p_int8_profile) begin : g_no_s16_fifo
            assign fifo_s16_output_req = 1'b0;
            assign fifo_s16_output_valid = 1'b0;
            assign fifo_s16_output_switch_row = 1'b0;
            assign fifo_s16_output_mask = '0;
            assign fifo_s16_output_data = '0;
            assign fifo_s16_full_flag = 1'b0;
            assign fifo_s16_issue_full = 1'b0;
        end else begin : g_s16_fifo
            vec_s16_to_fifo #(.BUS_WIDTH(p_bus_width),
                .VLEN (p_size),
                .BANKS(p_oa_s16_fifo_banks)
            ) u_vec_s16_to_fifo (
                .clk              (clk),
                .rst_n            (rst_n),
                .in_valid         (requant_out_valid && i_run_16x8),
                .in_tile_done     (requant_out_tile_done && i_run_16x8),
                .in_vec_s16       (in_vec_s16),
                .oa_fifo_req      (fifo_s16_output_req),
                .i_ready_bank_threshold(32'(i_output_s16_ready_threshold)),
                .vec_valid_num_col(fifo_vec_valid_num_col),
                .output_valid     (fifo_s16_output_valid),
                .output_ready     (fifo_output_ready && i_run_16x8),
                .output_row_switch(fifo_s16_output_switch_row),
                .output_mask      (fifo_s16_output_mask),
                .output_data      (fifo_s16_output_data),
                .fifo_full_flag   (fifo_s16_full_flag),
                .i_full_select    (i_run_16x8),
                .i_output_pending(i_output_pending),
                .i_other_full     (1'b0),
                .o_issue_full     (fifo_s16_issue_full)
            );
        end
    endgenerate
    // 输出写回
        oa_writer #(
            .VLEN      (p_size),
            .DATA_WIDTH(8),
            .REG_WIDTH (p_reg_width),
            .BUS_WIDTH (p_bus_width),
            .COUNT_WIDTH(p_dim_count_width),
            .ENABLE_IS_MODE(p_enable_is_mode)
        ) u_oa_writer (
        .clk              (clk),
        .rst_n            (rst_n),
        .init_cfg         (i_exec_init_oa),
        .oa_fifo_req      (fifo_output_req),
        .vec_valid_num_col(fifo_vec_valid_num_col),
        .vec_valid_num_row(fifo_vec_valid_num_row),
        .write_oa_req     (o_write_oa_req),
        .write_oa_granted (i_write_oa_granted),
            .dst_base         (i_exec_dst_base),
            .dst_row_stride_b (i_dst_row_stride_b),
            .k                (i_exec_k),
            .m                (i_exec_m),
        .ia_reuse_num     (i_ia_reuse_num_eff),
        .is_mode          (i_is_mode),
        .output_16bits    (i_run_16x8),
        .coalesce_enable  (oa_row_coalesce_pre),
        .coalesce_cols    (oa_coalesce_cols_pre),
        .coalesce_group_start(oa_coalesce_group_start),
        .coalesce_row_tiles(oa_coalesce_rows),
        .output_valid     (fifo_output_valid),
        .switch_row       (fifo_output_switch_row),
            .output_ready     (fifo_output_ready),
            .output_mask      (fifo_output_mask),
            .output_data      (fifo_output_data),
            .dma_start        (o_oa_dma_start),
            .dma_base_addr    (o_oa_dma_base_addr),
            .dma_row_stride   (o_oa_dma_row_stride),
            .dma_rows_to_write(o_oa_dma_rows_to_write),
            .dma_burst_len_m1 (o_oa_dma_burst_len_m1),
            .dma_src_wdata    (o_oa_dma_src_wdata),
            .dma_src_wmask    (o_oa_dma_src_wmask),
            .dma_src_wvalid   (o_oa_dma_src_wvalid),
            .dma_src_wready   (i_oa_dma_src_wready),
            .dma_busy         (i_oa_dma_busy),
            .dma_done         (i_oa_dma_done),
            .oa_calc_over     (o_oa_calc_over)
        );

endmodule

`default_nettype wire
