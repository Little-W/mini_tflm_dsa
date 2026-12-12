`default_nettype none

// 任务配置流水、共享容量检查和输出分组准备。
module npu_task_configuration #(
    parameter int unsigned p_bus_width = 32'd64,
    parameter int unsigned p_data_width = 32'd16,
    parameter int unsigned p_dim_count_width = 32'd16,
    parameter int unsigned p_enable_is_mode = 32'd1,
    parameter int unsigned p_enable_per_channel = 32'd1,
    parameter bit p_frame_exec_enabled = 1'h1,
    parameter int unsigned p_ia_cache_blocks = 32'd4,
    parameter int unsigned p_ia_compact_enable = 32'd1,
    parameter int unsigned p_ia_data_width = 32'd16,
    parameter int unsigned p_ia_reuse_num_max = 32'd32,
    parameter int unsigned p_ia_reuse_w = 32'd6,
    parameter int unsigned p_kernel_data_width = 32'd16,
    parameter int unsigned p_oa_fifo_banks = 32'd32,
    parameter int unsigned p_oa_s16_fifo_banks = 32'd4,
    parameter int unsigned p_ps_frame_count_width = 32'd5,
    parameter int unsigned p_ps_required_width = 32'd15,
    parameter int unsigned p_ps_row_count_width = 32'd10,
    parameter bit p_ps_compress_enable = 1'b0,
    parameter int unsigned p_ps_pool_bytes = 32'd12288,
    parameter bit p_int8_profile = 1'b0,
    parameter int unsigned p_ps_storage_rows = 32'd799,
    parameter int unsigned p_reg_width = 32'd32,
    parameter int unsigned p_shared_bank_bytes = 32'd8192,
    parameter int unsigned p_shared_physical_banks = 32'd7,
    parameter int unsigned p_shared_physical_banks_width = 32'd3,
    parameter int unsigned p_shared_ps_directory_rows = 32'd1024,
    parameter bit p_shared_ram_enabled = 1'h1,
    parameter bit p_fixed_ps_channels = 1'h1,
    parameter int unsigned p_shared_total_bytes = 32'd57344,
    parameter int unsigned p_size = 32'd16,
    parameter int unsigned p_size_shift = 32'd4,
    parameter int unsigned p_vector_shared_ia_banks = 32'd1,
    parameter int unsigned p_w_reuse_num_max = 32'd16,
    parameter int unsigned p_w_reuse_w = 32'd5,
    localparam int unsigned p_s8_reserve_width = (p_oa_fifo_banks <= 1) ? 1 : $clog2(p_oa_fifo_banks + 1),
    localparam int unsigned p_s16_reserve_width = (p_oa_s16_fifo_banks <= 1) ? 1 : $clog2(p_oa_s16_fifo_banks + 1)
) (
    input wire [p_reg_width-1:0] i_bias_base, // 偏置数组的字节基址。
    input wire i_cfg_16bits_ia, // 输入激活采用十六位元素。
    input wire i_cfg_16x8, // 选择十六位输入与八位权重的计算格式。
    input wire [p_reg_width-1:0] i_cfg_col_groups, // 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。
    input wire [p_reg_width-1:0] i_cfg_col_tail_tiles, // 最后一个驻留维度分组的有效分块数。
    input wire conv_im2col_pkg::conv_cfg_t i_cfg_conv, // 卷积的图像、卷积核及步长配置。
    input wire i_cfg_conv_enable, // 启用卷积窗口展开。
    input wire i_cfg_dataflow_mode, // 请求的数据流模式，置位选择输入驻留。
    input wire i_cfg_dataflow_mode_eff, // 经过能力配置筛选的数据流模式。
    input wire [p_reg_width-1:0] i_cfg_ia_reuse_num, // 流式操作数分块的复用数量。
    input wire i_cfg_rhs_tile_packed, // 右操作数采用分块打包存储。
    input wire [p_reg_width-1:0] i_cfg_row_groups, // 流式维度的分块组数，WS 对应输出行，IS 对应输出列。
    input wire [p_reg_width-1:0] i_cfg_row_tail_tiles, // 最后一个流式维度分组的有效分块数。
    input wire [31:0] i_cfg_shared_ia_banks, // 为输入激活分配的共享存储分组数。
    input wire i_cfg_start_event, // 本周期接收任务配置的事件。
    input wire [p_reg_width-1:0] i_cfg_w_reuse_num, // 驻留操作数分块的复用数量。
    input wire clk, // 模块工作时钟。
    input wire conv_im2col_pkg::conv_cfg_t i_conv_cfg_q, // 已保存的卷积配置。
    input wire rst_n, // 低有效复位输入。
    input wire i_ctrl_sa_ready, // 矩阵调度控制器允许接收任务。
    input wire [p_reg_width-1:0] i_dst_base, // 输出矩阵的字节基址。
    input wire [p_reg_width-1:0] i_dst_row_stride_b, // 输出矩阵相邻行的字节间隔。
    input wire i_frame_mode_q, // 当前任务采用帧调度方式。
    input wire i_frame_scheduler_ready, // 帧调度器允许接收新任务。
    input wire [p_reg_width-1:0] i_k, // 矩阵计算的输出行数。
    input wire [p_reg_width-1:0] i_lhs_base, // 左操作数矩阵的字节基址。
    input wire [p_reg_width-1:0] i_lhs_row_stride_b, // 左操作数相邻行的字节间隔。
    input wire signed [p_reg_width-1:0] i_lhs_zp, // 左操作数的量化零点。
    input wire [p_reg_width-1:0] i_m, // 矩阵计算的输出列数。
    input wire [p_reg_width-1:0] i_n, // 矩阵计算的归约长度。
    input wire [31:0] i_ps_control_q, // 已保存的部分和容量及格式控制字段。
    input wire signed [p_reg_width-1:0] i_q_mult_pt, // 逐张量量化乘数或逐通道乘数数组地址。
    input wire signed [p_reg_width-1:0] i_q_shift_pt, // 逐张量量化移位量或逐通道移位数组地址。
    input wire [p_reg_width-1:0] i_rhs_base, // 右操作数矩阵的字节基址。
    input wire [p_reg_width-1:0] i_rhs_col_stride_b, // 右操作数相邻列的字节间隔。
    input wire signed [p_reg_width-1:0] i_rhs_zp, // 右操作数的量化零点。
    input wire i_run_conv, // 当前已接收任务采用卷积模式。
    input wire i_run_lhs_tile_packed, // 当前任务的左操作数采用分块打包存储。
    input wire i_run_rhs_tile_packed, // 当前任务的右操作数采用分块打包存储。
    input wire i_use_per_channel, // 请求使用逐通道量化参数。
    input wire i_use_per_channel_eff, // 经过能力配置筛选的逐通道量化使能。
    input wire i_vector_start_fire, // 本周期开始向量任务的事件。
    output wire [31:0] o_active_ia_cache_blocks, // 当前配置可使用的输入激活缓存块数。
    output wire [31:0] o_active_ps_bank_count, // 当前配置可使用的部分和存储分组数。
    output wire [31:0] o_active_ps_bank_depth, // 每个部分和存储分组的可用深度。
    output wire [p_reg_width-1:0] o_cfg_ia_reuse, // 当前配置阶段的流式操作数分块复用数量。
    output wire [p_reg_width-1:0] o_cfg_n, // 当前配置阶段的归约长度。
    output wire o_cfg_stage2_fire, // 配置准备的第三阶段完成事件。
    output wire [p_reg_width-1:0] o_cfg_stream_k, // 当前配置阶段的流式维度长度，WS 为输出行数，IS 为输出列数。
    output wire [p_reg_width-1:0] o_cfg_stream_m, // 当前配置阶段的驻留维度长度，WS 为输出列数，IS 为输出行数。
    output wire [2:0] o_cfg_valid_q, // 三个配置准备阶段的有效标志。
    output wire [p_reg_width-1:0] o_cfg_w_reuse, // 当前配置阶段的驻留分块复用数量。
    output wire o_single_group_bypass, // 单分组直通判定标志（供操作数读取缓存桥使用）。
    output wire [31:0] o_conv_range_base [4], // 权重、偏置、乘数和移位数组的四个读取起始地址。
    output wire [32:0] o_conv_range_end [4], // 四个允许读取区间的右端地址，不包含该地址。
    output wire o_direct_output_cfg, // 当前配置允许将最终结果直接送入输出处理。
    output wire [1:0] o_frame_config_error, // 帧调度所需的配置或容量检查失败。
    output wire [31:0] o_frame_slice_tiles_s2, // 已保存的单条帧命令沿流式维度处理的分块数。
    output wire [p_reg_width-1:0] o_ia_reuse_num_eff, // 当前容量允许的流式操作数分块复用数量。
    output wire [p_ps_row_count_width-1:0] o_ps_admission_rows, // 单帧在部分和存储中需要预留的行数。
    output wire o_run_16x8, // 当前任务采用十六位乘八位格式。
    output wire o_run_compact, // 当前任务使用紧凑的八位输入存储。
    output wire signed [p_reg_width-1:0] o_run_compact_offset, // 紧凑输入存储采用的数值偏移。
    output wire o_run_is_mode, // 当前任务采用输入驻留数据流。
    output wire [p_reg_width-1:0] o_run_k, // 已保存的矩阵输出行数。
    output wire [p_reg_width-1:0] o_run_m, // 已保存的矩阵输出列数。
    output wire [p_reg_width-1:0] o_run_n, // 已保存的矩阵归约长度。
    output wire o_run_use_16bits, // 当前任务的输入元素为十六位。
    output wire o_shared_allocation_invalid, // 输入激活与部分和的共享容量分配无效。
    output wire [31:0] o_shared_ia_banks_q, // 当前任务分配给输入激活的共享存储分组数。
    output wire [p_reg_width-1:0] o_stream_k, // 运行时流式维度长度，WS 为输出行数，IS 为输出列数。
    output wire [p_reg_width-1:0] o_stream_m, // 运行时驻留维度长度，WS 为输出列数，IS 为输出行数。
    output wire o_tiling_invalid, // 任务的分块数量或边界配置无效。
    output wire o_use_frame_commands_s2, // 配置第三阶段选择帧命令调度。
    output wire [p_reg_width-1:0] o_w_reuse_num_eff // 当前容量允许的驻留分块复用数量。
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic [2:0] o_cfg_valid_q_int;
    assign o_cfg_valid_q = o_cfg_valid_q_int;
    logic [32:0] o_conv_range_end_int [4];
    assign o_conv_range_end = o_conv_range_end_int;
    logic o_direct_output_cfg_int;
    assign o_direct_output_cfg = o_direct_output_cfg_int;
    logic [1:0] o_frame_config_error_int;
    assign o_frame_config_error = o_frame_config_error_int;
    logic [31:0] o_frame_slice_tiles_s2_int;
    assign o_frame_slice_tiles_s2 = o_frame_slice_tiles_s2_int;
    logic [p_reg_width-1:0] o_ia_reuse_num_eff_int;
    assign o_ia_reuse_num_eff = o_ia_reuse_num_eff_int;
    logic [p_ps_row_count_width-1:0] o_ps_admission_rows_int;
    assign o_ps_admission_rows = o_ps_admission_rows_int;
    logic o_run_16x8_int;
    assign o_run_16x8 = o_run_16x8_int;
    logic o_run_compact_int;
    assign o_run_compact = o_run_compact_int;
    logic signed [p_reg_width-1:0] o_run_compact_offset_int;
    assign o_run_compact_offset = o_run_compact_offset_int;
    logic o_run_is_mode_int;
    assign o_run_is_mode = o_run_is_mode_int;
    logic [p_reg_width-1:0] o_run_k_int;
    assign o_run_k = o_run_k_int;
    logic [p_reg_width-1:0] o_run_m_int;
    assign o_run_m = o_run_m_int;
    logic [p_reg_width-1:0] o_run_n_int;
    assign o_run_n = o_run_n_int;
    logic o_run_use_16bits_int;
    assign o_run_use_16bits = o_run_use_16bits_int;
    logic [31:0] o_shared_ia_banks_q_int;
    assign o_shared_ia_banks_q = o_shared_ia_banks_q_int;
    logic [p_reg_width-1:0] o_stream_k_int;
    assign o_stream_k = o_stream_k_int;
    logic [p_reg_width-1:0] o_stream_m_int;
    assign o_stream_m = o_stream_m_int;
    logic o_tiling_invalid_int;
    assign o_tiling_invalid = o_tiling_invalid_int;
    logic o_use_frame_commands_s2_int;
    assign o_use_frame_commands_s2 = o_use_frame_commands_s2_int;
    logic [p_reg_width-1:0] o_w_reuse_num_eff_int;
    assign o_w_reuse_num_eff = o_w_reuse_num_eff_int;


    localparam int CAP_ROWS_W = $clog2(p_ia_reuse_num_max * p_size + 1);
    localparam int CAP_FRAMES_W = $clog2(p_w_reuse_num_max + 1);
    localparam int CAP_WORDS_W = $clog2(4 * p_ia_reuse_num_max * p_size + 1);
    localparam bit CONV_CORE_SUPPORTED = p_int8_profile ? 1'b0 :
        (p_data_width >= 16 && (p_bus_width == 32 || p_bus_width == 64) && p_reg_width == 32 && p_enable_per_channel != 0);
    localparam int unsigned IA_SHAPE_REQUIRED_WIDTH = p_ia_reuse_w > 5 ? p_ia_reuse_w : 5;
    localparam int unsigned IA_SHAPE_WIDTH =
    IA_SHAPE_REQUIRED_WIDTH < p_reg_width ? IA_SHAPE_REQUIRED_WIDTH : p_reg_width;
    localparam bit PS_REQUIRE_RAW_CAPACITY = 1'b1;
    // 固定 4 通道模式下最终输出直接原地覆写已读完的部分和行，无需预留顶部空间；旋转 bank 模式仅预留 64 字。
    localparam int unsigned p_ps_ring_reserve_words = p_fixed_ps_channels ? 32'd0 : 32'd64;
    // 矩阵输出先经过阵列结果寄存，再经过偏置求和寄存，输出银行预留覆盖这两个周期。
    localparam int unsigned p_compute_output_stages = 2;
    localparam int unsigned DIRECT_OUTPUT_EXTRA_BANKS =
    (p_size - 1 + p_compute_output_stages + requant_pkg::REQUANT_LATENCY + p_size - 1) / p_size;
    localparam int OA_DIRECT_AVAILABLE_BANKS=p_oa_fifo_banks>DIRECT_OUTPUT_EXTRA_BANKS ?
    p_oa_fifo_banks-DIRECT_OUTPUT_EXTRA_BANKS : 0;

    logic [p_shared_physical_banks_width-1:0] active_ps_bank_count_q;
    logic [31:0] active_ps_pool_bytes;
    logic cfg_16bits_ia_eff;
    logic [2:0] cfg_capacity_phase;
    // 配置接收仅允许在三个准备阶段均空闲时发生，全部阶段共用一份任务字段。
    // 阶段有效位标记运算进度，跨周期的计算结果由各阶段独立寄存。
    typedef struct packed {
        logic is_mode;
        logic use16;
        logic mode_16x8;
        logic compact;
        logic signed [p_reg_width-1:0] compact_offset;
        logic [p_reg_width-1:0] k;
        logic [p_reg_width-1:0] m;
        logic [p_reg_width-1:0] n;
        logic [p_reg_width-1:0] stream_k;
        logic [p_reg_width-1:0] stream_m;
        logic [p_reg_width-1:0] ia_reuse;
        logic [p_reg_width-1:0] w_reuse;
    } configuration_t;
    configuration_t configuration;
    logic [p_reg_width-1:0] cfg_ps_col_tiles_s0;
    logic [p_ps_frame_count_width-1:0] cfg_ps_frames_s1;
    logic [p_reg_width-1:0] cfg_ps_r_s0;
    logic [p_ps_required_width-1:0] cfg_ps_required_s2;
    logic [p_reg_width-1:0] cfg_ps_row_tiles_s0;
    logic [p_ps_row_count_width-1:0] cfg_ps_rows_s1;
    logic [p_reg_width-1:0] cfg_ps_w_s0;
    logic cfg_stream_compact;
    logic cfg_stream_is_mode;
    logic signed [p_reg_width-1:0] cfg_stream_offset;
    logic cfg_stream_source_s8;
    logic [32:0] column_sum_i_a;
    logic [32:0] column_sum_i_b;
    logic [8:0] conv_bias_end_high;
    logic [24:0] conv_bias_end_low;
    logic conv_config_invalid;
    logic conv_dimension_invalid;
    logic conv_group_within_input;
    logic [31:0] conv_input_area;
    logic [47:0] conv_input_bytes;
    logic conv_input_end_carry;
    logic [8:0] conv_input_end_high;
    logic [24:0] conv_input_end_low;
    logic [31:0] conv_input_high;
    logic [15:0] conv_input_high_merged;
    logic [31:0] conv_input_low;
    logic [16:0] conv_input_middle_q;
    logic [16:0] conv_input_middle_sum;
    logic conv_input_range_invalid;
    logic [31:0] conv_kernel_area;
    logic [47:0] conv_kernel_elements;
    logic [31:0] conv_kernel_high;
    logic [15:0] conv_kernel_high_merged;
    logic [31:0] conv_kernel_low;
    logic [16:0] conv_kernel_middle_q;
    logic [16:0] conv_kernel_middle_sum;
    logic [8:0] conv_mult_end_high;
    logic [24:0] conv_mult_end_low;
    logic [31:0] conv_output_area;
    logic [31:0] conv_parameter_bytes_low;
    logic conv_parameter_range_invalid;
    logic [3:0] conv_range_end_carry;
    logic [8:0] conv_rhs_end_high;
    logic [24:0] conv_rhs_end_low;
    logic conv_rhs_range_invalid;
    logic [8:0] conv_shift_end_high;
    logic [24:0] conv_shift_end_low;
    logic conv_syntax_invalid;
    logic conv_validation_invalid;
    logic [p_reg_width-1:0] ext_ia_capacity;
    logic ext_ia_capacity_equal;
    logic ext_ia_capacity_less;
    logic ext_r_legal;
    logic [p_ia_reuse_w-1:0] ext_r_small;
    logic ext_w_legal;
    logic [p_w_reuse_w-1:0] ext_w_small;
    logic [1:0] frame_config_error_calc;
    logic [31:0] frame_slice_tiles_calc;
    logic [p_reg_width-1:0] ia_reuse_shape_i_value;
    logic ia_reuse_shape_o_valid;
    logic legacy_window_shape_s2;
    logic ps_admission_bank_capacity_fits;
    logic [63:0] ps_admission_rows_calc;
    logic ps_capacity_config_invalid;
    logic ps_capacity_config_invalid_calc;
    logic [63:0] ps_capacity_required_bytes;
    logic [32:0] ps_column_sum;
    logic ps_column_sum_overflow;
    logic ps_config_force_raw;
    logic [2:0] ps_config_word_cap;
    logic ps_cross_k_required;
    logic [CAP_FRAMES_W-1:0] ps_frames_bounded;
    logic [CAP_FRAMES_W-1:0] ps_frames_bounded_calc;
    logic [5:0] ps_lhs_exp_s2;
    logic signed [p_reg_width-1:0] ps_lhs_offset_s2;
    logic ps_lhs_source_s16_s2;
    logic ps_long_bank_capacity_fits;
    logic ps_long_capacity_fits;
    logic ps_long_capacity_fits_calc;
    logic ps_long_capacity_fits_q;
    logic [63:0] ps_max_frame_rows;
    logic [63:0] ps_output_column_tiles;
    logic [5:0] ps_product_exp_s2;
    logic ps_raw_bank_capacity_fits;
    logic ps_raw_capacity_fits;
    logic ps_raw_capacity_fits_calc;
    logic ps_raw_capacity_fits_q;
    logic [31:0] ps_retained_k_s2;
    logic [5:0] ps_rhs_exp_s2;
    logic [CAP_ROWS_W-1:0] ps_rows_bounded;
    logic [CAP_ROWS_W-1:0] ps_rows_bounded_calc;
    logic [CAP_ROWS_W+CAP_FRAMES_W-1:0] ps_rows_frames;
    logic ps_s24_bound_s2;
    logic ps_stream_rows_equal;
    logic ps_stream_rows_less;
    logic [31:0] ps_unchecked_group_rows;
    logic [CAP_ROWS_W-1:0] ps_unchecked_rows;
    logic requested_allocation_invalid;
    logic [31:0] requested_ps_bank_count;
    logic [31:0] requested_shared_ia_banks;
    logic [63:0] rhs_allocation_bytes;
    logic [31:0] rhs_extent_m;
    logic [31:0] rhs_extent_n;
    logic [31:0] rhs_extent_n_next, rhs_extent_m_next;
    logic [47:0] rhs_product_upper;
    logic [63:0] rhs_product_diagonal_next;
    logic [32:0] rhs_product_cross_next;
    logic [32:0] rhs_product_cross;
    logic [63:0] rhs_product_diagonal;
    logic [31:0] rhs_product_hh;
    logic [23:0] rhs_product_high_merged;
    logic [23:0] rhs_product_high_q;
    logic [23:0] rhs_product_high_sum;
    logic [31:0] rhs_product_hl;
    logic [31:0] rhs_product_lh;
    logic [31:0] rhs_product_ll;
    logic [24:0] rhs_product_low_sum;
    logic [24:0] rhs_product_middle_q;
    logic shared_allocation_invalid_q;
    logic tiling_invalid_calc;
    logic unused_column_sum_carry;
    logic use_frame_commands_calc;
    logic [p_reg_width-1:0] w_reuse_shape_i_value;
    logic w_reuse_shape_o_valid;

    assign o_conv_range_base[0] = 32'(i_rhs_base);
    assign o_conv_range_base[1] = 32'(i_bias_base);
    assign o_conv_range_base[2] = i_use_per_channel ? 32'(i_q_mult_pt) : 32'd0;
    assign o_conv_range_base[3] = i_use_per_channel ? 32'(i_q_shift_pt) : 32'd0;
    // 各段算术保留原有宽度，准备相位只选择对应的完整结果。
    // 四个部分积在同一使能边沿归并，低半字保留独立来源。
    assign rhs_product_upper = {rhs_product_hh, rhs_product_ll[31:16]} +
        {16'd0, rhs_product_lh} + {16'd0, rhs_product_hl};
    always_comb begin
        rhs_product_diagonal_next = {rhs_product_hh, rhs_product_ll};
        rhs_product_cross_next = {1'b0, rhs_product_lh} + {1'b0, rhs_product_hl};
        // 未知部分积使用分段算术，保存各位的四态传播。
        case (^{rhs_product_hh, rhs_product_ll, rhs_product_lh, rhs_product_hl})
            1'b0, 1'b1: begin
                rhs_product_diagonal_next = {rhs_product_upper, rhs_product_ll[15:0]};
                rhs_product_cross_next = '0;
            end
            default: ;
        endcase
    end
    assign rhs_product_high_sum = rhs_product_diagonal[63:40] +
        24'(rhs_product_cross[32:24]);
    assign rhs_product_high_merged = rhs_product_high_q + 24'(rhs_product_middle_q[24]);
    assign conv_input_high_merged = conv_input_high[31:16] + 16'(conv_input_middle_q[16]);
    assign conv_kernel_high_merged = conv_kernel_high[31:16] + 16'(conv_kernel_middle_q[16]);
    assign rhs_product_low_sum = {1'b0, rhs_product_diagonal[39:16]} +
        {1'b0, rhs_product_cross[23:0]};
    assign conv_input_middle_sum = {1'b0, conv_input_low[31:16]} +
        {1'b0, conv_input_high[15:0]};
    assign conv_kernel_middle_sum = {1'b0, conv_kernel_low[31:16]} +
        {1'b0, conv_kernel_high[15:0]};
assign conv_parameter_bytes_low = {30'(i_m), 2'b00};
    assign conv_rhs_end_low = {1'b0, 24'(i_rhs_base)} + {1'b0, rhs_allocation_bytes[23:0]};
    assign conv_input_end_low = {1'b0, i_conv_cfg_q.input_base[23:0]} + {1'b0, conv_input_bytes[23:0]};
    assign conv_bias_end_low = {1'b0, 24'(i_bias_base)} + {1'b0, conv_parameter_bytes_low[23:0]};
    assign conv_mult_end_low = {1'b0, 24'(i_q_mult_pt)} + {1'b0, conv_parameter_bytes_low[23:0]};
    assign conv_shift_end_low = {1'b0, 24'(i_q_shift_pt)} + {1'b0, conv_parameter_bytes_low[23:0]};
    assign conv_rhs_end_high = {1'b0, 8'(i_rhs_base >> 24)} +
        {1'b0, rhs_allocation_bytes[31:24]} + 9'(conv_range_end_carry[0]);
    assign conv_input_end_high = {1'b0, i_conv_cfg_q.input_base[31:24]} +
        {1'b0, conv_input_bytes[31:24]} + 9'(conv_input_end_carry);
    assign conv_bias_end_high = {1'b0, 8'(i_bias_base >> 24)} +
        {1'b0, conv_parameter_bytes_low[31:24]} + 9'(conv_range_end_carry[1]);
    assign conv_mult_end_high = {1'b0, 8'(i_q_mult_pt >> 24)} +
        {1'b0, conv_parameter_bytes_low[31:24]} + 9'(conv_range_end_carry[2]);
    assign conv_shift_end_high = {1'b0, 8'(i_q_shift_pt >> 24)} +
        {1'b0, conv_parameter_bytes_low[31:24]} + 9'(conv_range_end_carry[3]);
    // 完整通道和值直接参与上限检查，各组进位并行归并。
    unsigned_sum_le #(.p_width(16)) u_conv_group_range (
        .i_a(i_conv_cfg_q.group_offset), .i_b(i_conv_cfg_q.group_c),
        .i_limit(i_conv_cfg_q.input_c), .o_within(conv_group_within_input)
    );
assign conv_syntax_invalid = (!CONV_CORE_SUPPORTED ||
         (i_cfg_dataflow_mode && (p_enable_is_mode == 0 || p_kernel_data_width < 16)) ||
         !i_cfg_16bits_ia || i_cfg_16x8 || i_conv_cfg_q.input_s16 || i_run_lhs_tile_packed ||
         (i_lhs_zp != 0) || (i_rhs_zp != 0) ||
         i_conv_cfg_q.input_h == 0 || i_conv_cfg_q.input_w == 0 || i_conv_cfg_q.input_c == 0 ||
         i_conv_cfg_q.kernel_h == 0 || i_conv_cfg_q.kernel_w == 0 || i_conv_cfg_q.group_c == 0 ||
         i_conv_cfg_q.output_h == 0 || i_conv_cfg_q.output_w == 0 ||
         i_conv_cfg_q.stride_h == 0 || i_conv_cfg_q.stride_w == 0 ||
         i_conv_cfg_q.dilation_h == 0 || i_conv_cfg_q.dilation_w == 0 ||
         !conv_group_within_input ||
         $signed(i_conv_cfg_q.input_offset) < -127 || $signed(i_conv_cfg_q.input_offset) > 128);
assign conv_config_invalid = i_run_conv && conv_validation_invalid;
assign requested_shared_ia_banks = i_cfg_shared_ia_banks == 0 ?
        (p_shared_ram_enabled && !cfg_stream_compact ? 32'd2 : 32'd1) : i_cfg_shared_ia_banks;
assign requested_ps_bank_count = p_shared_ram_enabled ?
        (requested_shared_ia_banks < p_shared_physical_banks ?
         32'(p_shared_physical_banks) - requested_shared_ia_banks : 32'd1) : 32'd4;
assign requested_allocation_invalid = p_shared_ram_enabled &&
        (requested_shared_ia_banks == 0 || requested_shared_ia_banks > p_shared_physical_banks - 4 ||
         (requested_shared_ia_banks != 1 && requested_shared_ia_banks != 2 && requested_shared_ia_banks != 4));
assign o_active_ia_cache_blocks = p_shared_ram_enabled ?
        o_shared_ia_banks_q_int * (p_shared_bank_bytes / 512) : 32'(p_ia_cache_blocks);
assign active_ps_pool_bytes = p_shared_ram_enabled ?
        32'(p_shared_total_bytes) - o_shared_ia_banks_q_int * 32'(p_shared_bank_bytes) : 32'(p_ps_pool_bytes);
assign o_active_ps_bank_count = p_shared_ram_enabled ? 32'(active_ps_bank_count_q) : 32'd4;
// 为统一输出池（ps_result_ring_bridge，64 行）预留 Shared PS SRAM 顶部空间，避免与 ps_frame_store 重叠。
assign o_active_ps_bank_depth = p_shared_ram_enabled ?
        32'(p_shared_bank_bytes / 16 - p_ps_ring_reserve_words) : active_ps_pool_bytes >> 6;
assign o_shared_allocation_invalid = shared_allocation_invalid_q;
assign cfg_16bits_ia_eff = (p_ia_data_width > 8) ? i_cfg_16bits_ia : 1'b0;
assign cfg_stream_is_mode = i_cfg_16x8 ? 1'b0 : i_cfg_dataflow_mode_eff;
assign cfg_stream_source_s8 = cfg_stream_is_mode ||
            (i_cfg_conv_enable ? !i_cfg_conv.input_s16 : !(cfg_16bits_ia_eff || i_cfg_16x8));
assign cfg_stream_offset = cfg_stream_is_mode ? i_rhs_zp :
            (i_cfg_conv_enable ? p_reg_width'($signed(i_cfg_conv.input_offset)) : i_lhs_zp);
        assign cfg_stream_compact = (p_ia_compact_enable != 0) && (p_ia_data_width == 16) &&
            cfg_stream_source_s8 && ($signed(cfg_stream_offset) >= -127) &&
            ($signed(cfg_stream_offset) <= 128);
assign cfg_ps_row_tiles_s0 = (configuration.stream_k >> p_size_shift) +
            p_reg_width'((configuration.stream_k & p_reg_width'(p_size-1)) != 0);
assign cfg_ps_col_tiles_s0 = (configuration.stream_m >> p_size_shift) +
            p_reg_width'((configuration.stream_m & p_reg_width'(p_size-1)) != 0);
assign cfg_ps_r_s0 = configuration.ia_reuse < cfg_ps_row_tiles_s0 ?
            configuration.ia_reuse : cfg_ps_row_tiles_s0;
assign cfg_ps_w_s0 = configuration.w_reuse < cfg_ps_col_tiles_s0 ?
            configuration.w_reuse : cfg_ps_col_tiles_s0;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                o_shared_ia_banks_q_int <= 32'd1;
                active_ps_bank_count_q <= p_shared_physical_banks_width'(
                    p_shared_ram_enabled ? p_shared_physical_banks-1 : 4);
                shared_allocation_invalid_q <= 1'b0;
            end else if (i_vector_start_fire && p_shared_ram_enabled) begin
                o_shared_ia_banks_q_int <= 32'(p_vector_shared_ia_banks);
                active_ps_bank_count_q <= p_shared_physical_banks_width'(
                    p_shared_physical_banks - p_vector_shared_ia_banks);
                shared_allocation_invalid_q <= 1'b0;
            end else if (i_cfg_start_event) begin
                // 配置接收时并行保存分配结果，后续容量检查直接使用寄存结果。
                o_shared_ia_banks_q_int <= requested_shared_ia_banks;
                active_ps_bank_count_q <= p_shared_physical_banks_width'(requested_ps_bank_count);
                shared_allocation_invalid_q <= requested_allocation_invalid;
            end
        end
        assign o_cfg_stage2_fire = o_cfg_valid_q_int[2] && cfg_capacity_phase==3'd7 &&
                                 i_ctrl_sa_ready && i_frame_scheduler_ready;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) cfg_capacity_phase <= 0;
            else if (!o_cfg_valid_q_int[2] || o_cfg_stage2_fire) cfg_capacity_phase <= 0;
            else if (cfg_capacity_phase != 3'd7) cfg_capacity_phase <= cfg_capacity_phase + 1'b1;
        end
        // 两个维度在配置接收前独立取整，分组进位限制输入到乘法寄存器的路径。
        npu_packed_extent #(.p_dimension_width(p_reg_width), .p_size(p_size),
            .p_size_shift(p_size_shift)) u_rhs_extent_n (
            .i_dimension(i_n), .i_packed(i_cfg_rhs_tile_packed), .o_extent(rhs_extent_n_next)
        );
        npu_packed_extent #(.p_dimension_width(p_reg_width), .p_size(p_size),
            .p_size_shift(p_size_shift)) u_rhs_extent_m (
            .i_dimension(i_m), .i_packed(i_cfg_rhs_tile_packed), .o_extent(rhs_extent_m_next)
        );
        // 配置阶段用独立的 16 位部分乘积计算张量范围，随后分段归并进位。
        always_ff @(posedge clk) begin
            if (i_cfg_start_event) begin
                rhs_extent_n <= rhs_extent_n_next;
                rhs_extent_m <= rhs_extent_m_next;
            end
            if (o_cfg_valid_q_int[0]) begin
                rhs_product_ll <= rhs_extent_n[15:0] * rhs_extent_m[15:0];
                rhs_product_lh <= rhs_extent_n[15:0] * rhs_extent_m[31:16];
                rhs_product_hl <= rhs_extent_n[31:16] * rhs_extent_m[15:0];
                rhs_product_hh <= rhs_extent_n[31:16] * rhs_extent_m[31:16];
                conv_input_area <= i_conv_cfg_q.input_h * i_conv_cfg_q.input_w;
                conv_kernel_area <= i_conv_cfg_q.kernel_h * i_conv_cfg_q.kernel_w;
                conv_output_area <= i_conv_cfg_q.output_h * i_conv_cfg_q.output_w;
            end
            if (o_cfg_valid_q_int[1]) begin
                rhs_product_diagonal <= rhs_product_diagonal_next;
                rhs_product_cross <= rhs_product_cross_next;
                conv_input_low <= conv_input_area[15:0] * i_conv_cfg_q.input_c;
                conv_input_high <= conv_input_area[31:16] * i_conv_cfg_q.input_c;
                conv_kernel_low <= conv_kernel_area[15:0] * i_conv_cfg_q.group_c;
                conv_kernel_high <= conv_kernel_area[31:16] * i_conv_cfg_q.group_c;
            end
            if (o_cfg_valid_q_int[2]) begin
                case (cfg_capacity_phase)
                    3'd0: begin
                        // 独立寄存器保存各段和，下一相位只归并已保存的进位。
                        rhs_product_high_q <= rhs_product_high_sum;
                        rhs_product_middle_q <= rhs_product_low_sum;
                        conv_input_middle_q <= conv_input_middle_sum;
                        conv_kernel_middle_q <= conv_kernel_middle_sum;
                    end
                    3'd1: begin
                        rhs_allocation_bytes <= {
                            rhs_product_high_merged,
                            rhs_product_middle_q[23:0], rhs_product_diagonal[15:0]} <<
                            (i_run_rhs_tile_packed ? (2 * p_size_shift) : 0);
                        conv_input_bytes <= {
                            conv_input_high_merged,
                            conv_input_middle_q[15:0], conv_input_low[15:0]};
                        conv_kernel_elements <= {
                            conv_kernel_high_merged,
                            conv_kernel_middle_q[15:0], conv_kernel_low[15:0]};
                    end
                    3'd2: begin
                        // 范围寄存器按位段分别使能，进位独立保存供下一相位使用。
                        o_conv_range_end_int[0][23:0] <= conv_rhs_end_low[23:0];
                        o_conv_range_end_int[1][23:0] <= conv_bias_end_low[23:0];
                        o_conv_range_end_int[2][23:0] <= conv_mult_end_low[23:0];
                        o_conv_range_end_int[3][23:0] <= conv_shift_end_low[23:0];
                        conv_range_end_carry <= {conv_shift_end_low[24], conv_mult_end_low[24],
                            conv_bias_end_low[24], conv_rhs_end_low[24]};
                        conv_input_end_carry <= conv_input_end_low[24];
                        conv_dimension_invalid <= 64'(conv_output_area) != 64'(i_k) ||
                            64'(conv_kernel_elements) != 64'(i_n);
                    end
                    3'd3: begin
                        o_conv_range_end_int[0][32:24] <= conv_rhs_end_high ^ {rhs_allocation_bytes[32], 8'd0};
                        o_conv_range_end_int[1][32:24] <= conv_bias_end_high ^ {i_m[30], 8'd0};
                        o_conv_range_end_int[2][32:24] <= conv_mult_end_high ^ {i_m[30], 8'd0};
                        o_conv_range_end_int[3][32:24] <= conv_shift_end_high ^ {i_m[30], 8'd0};
                        conv_input_range_invalid <= (|conv_input_bytes[47:32]) ||
                            conv_input_end_high[8];
                        conv_rhs_range_invalid <= (|rhs_allocation_bytes[63:32]) ||
                            conv_rhs_end_high[8];
                        conv_parameter_range_invalid <= (|(32'(i_m) >> 30)) ||
                            conv_bias_end_high[8] ||
                            (i_use_per_channel && (conv_mult_end_high[8] || conv_shift_end_high[8]));
                    end
                    3'd4: conv_validation_invalid <= conv_syntax_invalid ||
                        conv_input_range_invalid || conv_rhs_range_invalid ||
                        conv_parameter_range_invalid || conv_dimension_invalid;
                    default: begin end
                endcase
            end
        end
        // 相同配置值共用幂次检查，供容量与输出合并逻辑使用。
        // 容量检查限制有效复用数，输出合并最多使用16行，幂次判断仅需覆盖相应低位。

        assign ia_reuse_shape_i_value = configuration.ia_reuse;
        onehot_check #(.p_width(IA_SHAPE_WIDTH), .p_allow_zero(1'b1)) u_ia_reuse_shape (
          .i_value(IA_SHAPE_WIDTH'(ia_reuse_shape_i_value)),
          .o_valid(ia_reuse_shape_o_valid)
        );
        assign w_reuse_shape_i_value = configuration.w_reuse;
        onehot_check #(.p_width(p_reg_width), .p_allow_zero(1'b1)) u_w_reuse_shape (
          .i_value(w_reuse_shape_i_value),
          .o_valid(w_reuse_shape_o_valid)
        );
        assign legacy_window_shape_s2 = w_reuse_shape_o_valid;
assign use_frame_commands_calc = p_frame_exec_enabled &&
            (!ps_long_capacity_fits || !legacy_window_shape_s2 || i_ps_control_q[1]);
        // 容量结果在相位一保存，帧调度资格在相位二保存，供后续配置阶段共同使用。
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n)
                o_use_frame_commands_s2_int <= 1'b0;
            else if (o_cfg_valid_q_int[2] && cfg_capacity_phase == 3'd2)
                o_use_frame_commands_s2_int <= use_frame_commands_calc;
        end
assign frame_slice_tiles_calc = i_ps_control_q[3:2] == 2'd3 ? configuration.ia_reuse :
            i_ps_control_q[3:2] == 2'd2 ? ((configuration.ia_reuse < 2) ? configuration.ia_reuse : 32'd2) :
            i_ps_control_q[3:2] == 2'd1 ? 32'd1 :
            ps_raw_capacity_fits ? configuration.ia_reuse : 32'd1;
        // 容量比较完成后保存分片大小，后续目录行数计算从该寄存级开始。
        always_ff @(posedge clk) begin
            if (o_cfg_valid_q_int[2] && cfg_capacity_phase==2)
                o_frame_slice_tiles_s2_int <= frame_slice_tiles_calc;
        end
        // 空闲状态、后台请求和故障状态共同限定新配置的接收。
        // ABI 2 由软件提供有效的输入复用数与权重窗口大小。
assign ext_r_small = configuration.ia_reuse[p_ia_reuse_w-1:0];
assign ext_w_small = configuration.w_reuse[p_w_reuse_w-1:0];
        assign ext_ia_capacity = configuration.compact ? o_active_ia_cache_blocks : o_active_ia_cache_blocks >> 1;
        unsigned_compare #(.p_width(p_reg_width)) u_external_ia_capacity (
            .i_a(ext_ia_capacity), .i_b(configuration.ia_reuse),
            .o_less(ext_ia_capacity_less), .o_equal(ext_ia_capacity_equal)
        );
localparam bit p_allow_ia_reuse_25 = (p_ia_reuse_num_max >= 25);
localparam bit p_allow_w_reuse_25  = (p_w_reuse_num_max >= 25);
assign ext_r_legal = (configuration.ia_reuse >> p_ia_reuse_w)==0 && ext_r_small!=0 &&
            !ext_ia_capacity_less &&
            (ia_reuse_shape_o_valid || (p_allow_ia_reuse_25 && (ext_r_small == p_ia_reuse_w'(25))));
assign ext_w_legal = (configuration.w_reuse >> p_w_reuse_w)==0 && ext_w_small!=0 &&
            ext_w_small<=p_w_reuse_w'(p_w_reuse_num_max) &&
            (p_frame_exec_enabled || w_reuse_shape_o_valid || (p_allow_w_reuse_25 && (ext_w_small == p_w_reuse_w'(25))));
    generate if (p_ps_compress_enable) begin : g_ps_compress

        assign ps_unchecked_rows = CAP_ROWS_W'(ext_r_small) << p_size_shift;
        assign ps_unchecked_group_rows = 32'(ps_unchecked_rows);
        unsigned_compare #(.p_width(32)) u_ps_stream_row_bound (
            .i_a(configuration.stream_k), .i_b(ps_unchecked_group_rows),
            .o_less(ps_stream_rows_less), .o_equal(ps_stream_rows_equal)
        );
        // 行数比较与容量资格并行完成，非法配置在最终选择处生成零行数。
assign ps_rows_bounded_calc = !ext_r_legal ? '0 : ps_stream_rows_less ?
            CAP_ROWS_W'(configuration.stream_k) : CAP_ROWS_W'(ps_unchecked_group_rows);
        always_ff @(posedge clk) begin
            if (o_cfg_valid_q_int[2] && cfg_capacity_phase==0) begin
                ps_rows_bounded <= ps_rows_bounded_calc;
                ps_frames_bounded <= ps_frames_bounded_calc;
            end
        end
assign ps_max_frame_rows = 64'(ps_rows_bounded);
assign ps_output_column_tiles = 64'(ps_column_sum >> p_size_shift);
        // 三十三位保存完整取整结果，分组加法限制配置到调度器的进位深度。
        assign column_sum_i_a = {1'b0, configuration.stream_m};
        assign column_sum_i_b = 33'(p_size - 1);
        parallel_prefix_add #(.p_width(33)) u_column_sum (
            .i_a(column_sum_i_a), .i_b(column_sum_i_b), .i_carry(1'b0),
            .o_sum(ps_column_sum), .o_carry(unused_column_sum_carry)
        );
assign ps_column_sum_overflow = 64'(configuration.stream_m) > (64'hffffffffffffffff - 64'(p_size - 1));
        // 先比较未取整的列数与窗口上界，取整结果只保留容量计数需要的低位。
        assign ps_frames_bounded_calc = (!ext_w_legal || ps_column_sum_overflow) ? '0 :
            (64'(configuration.stream_m) >= (64'(ext_w_small) << p_size_shift) ?
             CAP_FRAMES_W'(ext_w_small) : CAP_FRAMES_W'(ps_output_column_tiles));
assign ps_rows_frames = ps_rows_bounded * ps_frames_bounded;
assign ps_capacity_required_bytes = 64'(ps_rows_frames) << 6;
assign ps_cross_k_required = 64'(configuration.n) > 64'(p_size);
assign ps_raw_capacity_fits_calc = !ps_cross_k_required ||
            (ps_capacity_required_bytes <= 64'(active_ps_pool_bytes) &&
             ps_raw_bank_capacity_fits);
assign ps_config_force_raw = PS_REQUIRE_RAW_CAPACITY || i_ps_control_q[0];
        // 偏置在末尾 K 分块后加入。按操作数格式和部分归约长度计算保留和的范围，
        // 使用二次幂比较完成容量检查。
assign ps_lhs_source_s16_s2 = i_run_conv ? i_conv_cfg_q.input_s16 : configuration.use16;
assign ps_lhs_offset_s2 = i_run_conv ?
            p_reg_width'($signed(i_conv_cfg_q.input_offset)) : i_lhs_zp;
assign ps_lhs_exp_s2 = ps_lhs_source_s16_s2 ? 6'd15 :
            ps_lhs_offset_s2 == 0 ? 6'd7 :
            ($signed(ps_lhs_offset_s2) >= -32'sd128 && $signed(ps_lhs_offset_s2) <= 32'sd128) ? 6'd8 : 6'd15;
assign ps_rhs_exp_s2 = i_rhs_zp == 0 ? 6'd7 :
            ($signed(i_rhs_zp) >= -32'sd128 && $signed(i_rhs_zp) <= 32'sd128) ? 6'd8 : 6'd15;
assign ps_product_exp_s2 = ps_lhs_exp_s2 + ps_rhs_exp_s2;
assign ps_retained_k_s2 = (configuration.n - 32'd1) & ~32'(p_size - 1);
assign ps_s24_bound_s2 = ps_product_exp_s2 < 6'd23 &&
            ps_retained_k_s2 < (32'd1 << (6'd23 - ps_product_exp_s2));
        // 软件可根据固定层权重提供更小的范围；存储模块逐条检查编码记录的预留空间。
assign ps_config_word_cap = ps_config_force_raw ? 3'd4 :
            i_ps_control_q[5:4] == 2'd1 ? 3'd2 :
            (i_ps_control_q[5:4] == 2'd2 || ps_s24_bound_s2) ? 3'd3 : 3'd4;
        // 每帧的数据轮流写入已分配的物理存储银行，各活动帧分别预留银行内的最大用量。
assign ps_long_capacity_fits_calc = !ps_cross_k_required ||
            (32'(ps_config_word_cap) <= o_active_ps_bank_count &&
             ps_long_bank_capacity_fits &&
             (!p_shared_ram_enabled || 64'(ps_rows_frames) <= 64'(p_shared_ps_directory_rows)));
        always_ff @(posedge clk) begin
            if (o_cfg_valid_q_int[2] && cfg_capacity_phase==1) begin
                ps_raw_capacity_fits_q <= ps_raw_capacity_fits_calc;
                ps_long_capacity_fits_q <= ps_long_capacity_fits_calc;
            end
        end
        assign ps_raw_capacity_fits = ps_raw_capacity_fits_q;
        assign ps_long_capacity_fits = ps_long_capacity_fits_q;
assign ps_admission_rows_calc = o_use_frame_commands_s2_int ?
            ((ps_max_frame_rows < (64'(o_frame_slice_tiles_s2_int) << p_size_shift)) ?
                ps_max_frame_rows : (64'(o_frame_slice_tiles_s2_int) << p_size_shift)) : ps_max_frame_rows;
        // 目录步长与分片选择分拍保存，配置提交后保持至下一项任务。
        always_ff @(posedge clk) begin
            if (o_cfg_valid_q_int[2] && cfg_capacity_phase==3)
                o_ps_admission_rows_int <= p_ps_row_count_width'(ps_admission_rows_calc);
        end
        // 原始定宽部分和使用固定物理容量表，分组容量与配置检查分阶段寄存。
        // 总字节数与目录行数检查独立保留，存储块容量只比较对应的行数上限。
        if (p_shared_ram_enabled && PS_REQUIRE_RAW_CAPACITY) begin : g_ps_capacity_limits
            logic [CAP_ROWS_W-1:0] capacity_i_frame_rows;
            logic [CAP_FRAMES_W-1:0] capacity_i_frames;
            logic [31:0] capacity_i_bank_count;
            logic [31:0] capacity_i_frame_slice_tiles;
            logic capacity_i_use_frame_commands;
            logic capacity_o_frames_fit;
            logic capacity_o_admission_fit;
            assign capacity_i_frame_rows = ps_rows_bounded;
            assign capacity_i_frames = ps_frames_bounded;
            assign capacity_i_bank_count = o_active_ps_bank_count;
            assign capacity_i_frame_slice_tiles = o_frame_slice_tiles_s2_int;
            assign capacity_i_use_frame_commands = o_use_frame_commands_s2_int;
            ps_capacity_limits #(
                .p_max_rows(p_ia_reuse_num_max * p_size),
                .p_rows_width(CAP_ROWS_W),
                .p_frames_width(CAP_FRAMES_W),
                .p_total_banks(p_shared_physical_banks),
                .p_bank_bytes(p_shared_bank_bytes),
                .p_reserved_bank_words(int'(p_ps_ring_reserve_words)),
                .p_tile_shift(p_size_shift)
            ) u_capacity_limits (
                .i_frame_rows(capacity_i_frame_rows),
                .i_frames(capacity_i_frames),
                .i_bank_count(capacity_i_bank_count),
                .i_frame_slice_tiles(capacity_i_frame_slice_tiles),
                .i_use_frame_commands(capacity_i_use_frame_commands),
                .o_frames_fit(capacity_o_frames_fit),
                .o_admission_fit(capacity_o_admission_fit)
            );
            assign ps_raw_bank_capacity_fits = capacity_o_frames_fit;
            assign ps_long_bank_capacity_fits = capacity_o_frames_fit;
            assign ps_admission_bank_capacity_fits = capacity_o_admission_fit;
        end else begin : g_ps_capacity_arithmetic
            logic [63:0] ps_admission_bank_words;
            logic [63:0] ps_admission_words;
            logic [CAP_WORDS_W+CAP_FRAMES_W-1:0] ps_long_bank_total;
            logic [63:0] ps_long_frame_bank_words;
            logic [63:0] ps_long_frame_words;
            logic [CAP_WORDS_W+CAP_FRAMES_W-1:0] ps_raw_bank_total;
            logic [63:0] ps_raw_frame_bank_words;
            assign ps_long_frame_words = ps_config_word_cap == 3'd2 ?
            (ps_max_frame_rows << 1) : ps_config_word_cap == 3'd3 ?
            (ps_max_frame_rows << 1) + ps_max_frame_rows : (ps_max_frame_rows << 2);
            assign ps_admission_words = ps_config_word_cap == 3'd2 ?
                (64'(o_ps_admission_rows_int) << 1) : ps_config_word_cap == 3'd3 ?
                (64'(o_ps_admission_rows_int) << 1) + 64'(o_ps_admission_rows_int) : (64'(o_ps_admission_rows_int) << 2);
            if (p_shared_ram_enabled) begin : g_ps_bank_reservation
            wire [63:0] raw_bank_words [0:p_shared_physical_banks-1];
            wire [63:0] long_bank_words [0:p_shared_physical_banks-1];
            wire [63:0] admission_bank_words [0:p_shared_physical_banks-1];
            assign raw_bank_words[0] = '0;
            assign long_bank_words[0] = '0;
            assign admission_bank_words[0] = '0;
            localparam int RESERVATION_WORDS_MAX=4*p_ia_reuse_num_max*p_size;
            localparam int RESERVATION_BITS=$clog2(RESERVATION_WORDS_MAX+p_shared_physical_banks);
            for (genvar count=1;count<p_shared_physical_banks;count++) begin : g_count
                if(count==p_shared_physical_banks-1 || count==p_shared_physical_banks-2 ||
                   count==p_shared_physical_banks-4) begin : g_legal
                    wire [RESERVATION_BITS-1:0] raw_words=RESERVATION_BITS'(ps_max_frame_rows<<2);
                    wire [RESERVATION_BITS-1:0] long_words=RESERVATION_BITS'(ps_long_frame_words);
                    wire [RESERVATION_BITS-1:0] admission_words=RESERVATION_BITS'(ps_admission_words);
                    wire [RESERVATION_BITS-1:0] raw_rounded = raw_words + RESERVATION_BITS'(count-1);
                    wire [RESERVATION_BITS-1:0] long_rounded = long_words + RESERVATION_BITS'(count-1);
                    wire [RESERVATION_BITS-1:0] admission_rounded = admission_words + RESERVATION_BITS'(count-1);
                    wire [RESERVATION_BITS-1:0] raw_bank_word_count = raw_rounded / RESERVATION_BITS'(count);
                    wire [RESERVATION_BITS-1:0] long_bank_word_count = long_rounded / RESERVATION_BITS'(count);
                    wire [RESERVATION_BITS-1:0] admission_bank_word_count = admission_rounded / RESERVATION_BITS'(count);
                    assign raw_bank_words[count]=ps_max_frame_rows>64'(p_ia_reuse_num_max*p_size) ?
                        {64{1'b1}} : 64'(raw_bank_word_count);
                    assign long_bank_words[count]=ps_long_frame_words>64'(RESERVATION_WORDS_MAX) ?
                        {64{1'b1}} : 64'(long_bank_word_count);
                    assign admission_bank_words[count]=ps_admission_words>64'(RESERVATION_WORDS_MAX) ?
                        {64{1'b1}} : 64'(admission_bank_word_count);
                end else begin : g_unused
                    assign raw_bank_words[count]={64{1'b1}};
                    assign long_bank_words[count]={64{1'b1}};
                    assign admission_bank_words[count]={64{1'b1}};
                end
            end
            assign ps_raw_frame_bank_words = raw_bank_words[o_active_ps_bank_count];
            assign ps_long_frame_bank_words = long_bank_words[o_active_ps_bank_count];
            assign ps_admission_bank_words = admission_bank_words[o_active_ps_bank_count];
            assign ps_raw_bank_total = CAP_WORDS_W'(ps_raw_frame_bank_words) * ps_frames_bounded;
            assign ps_long_bank_total = CAP_WORDS_W'(ps_long_frame_bank_words) * ps_frames_bounded;
        end else begin : g_ps_fixed_reservation
            assign ps_raw_frame_bank_words = ps_max_frame_rows;
            assign ps_long_frame_bank_words = (ps_long_frame_words + 64'd3) >> 2;
            assign ps_admission_bank_words = (ps_admission_words + 64'd3) >> 2;
            assign ps_raw_bank_total = CAP_WORDS_W'(ps_raw_frame_bank_words) * ps_frames_bounded;
            assign ps_long_bank_total = CAP_WORDS_W'(ps_long_frame_bank_words) * ps_frames_bounded;
        end

            assign ps_raw_bank_capacity_fits = ps_frames_bounded == '0 ||
                (ps_raw_frame_bank_words <= 64'(4 * p_ia_reuse_num_max * p_size) &&
                 64'(ps_raw_bank_total) <= 64'(o_active_ps_bank_depth));
            assign ps_long_bank_capacity_fits = ps_frames_bounded == '0 ||
                (ps_long_frame_bank_words <= 64'(4 * p_ia_reuse_num_max * p_size) &&
                 64'(ps_long_bank_total) <= 64'(o_active_ps_bank_depth));
            assign ps_admission_bank_capacity_fits =
                ps_admission_bank_words <= 64'(o_active_ps_bank_depth);
        end
assign ps_capacity_config_invalid_calc = (p_size == 16) &&
            (o_shared_allocation_invalid || active_ps_pool_bytes < 64 ||
             ((active_ps_pool_bytes % 64) != 0) ||
             (p_shared_ram_enabled && !configuration.compact && o_shared_ia_banks_q_int < 2) ||
             (ps_cross_k_required && (!ps_admission_bank_capacity_fits ||
                                      32'(ps_config_word_cap) > o_active_ps_bank_count)) ||
             (!o_use_frame_commands_s2_int && !ps_long_capacity_fits));
    end else begin : g_ps_raw
        wire ps_configuration_invalid = p_ps_storage_rows != 0 &&
            configuration.n > p_reg_width'(p_size) && 32'(cfg_ps_required_s2) > p_ps_storage_rows;
        assign ps_raw_capacity_fits = 1'b1;
        assign ps_long_capacity_fits = 1'b1;
        assign ps_capacity_config_invalid_calc = ps_configuration_invalid;
        assign ps_config_force_raw = 1'b1;
        assign ps_config_word_cap = 3'd4;
        assign o_ps_admission_rows_int = '0;
    end endgenerate
        always_ff @(posedge clk) begin
            if (o_cfg_valid_q_int[2] && cfg_capacity_phase==4)
                ps_capacity_config_invalid <= ps_capacity_config_invalid_calc;
        end
        // 字段视图共用配置寄存器，使用方在对应有效阶段读取这些字段。
        assign o_cfg_n        = configuration.n;
        assign o_cfg_stream_k = configuration.stream_k;
        assign o_cfg_stream_m = configuration.stream_m;
        assign o_cfg_ia_reuse = configuration.ia_reuse;
        assign o_cfg_w_reuse  = configuration.w_reuse;
        assign o_single_group_bypass = !configuration.use16 && !configuration.mode_16x8 &&
            configuration.stream_k != 0 && configuration.stream_m != 0 &&
            configuration.stream_k <= (configuration.ia_reuse << p_size_shift) &&
            configuration.stream_m <= (configuration.w_reuse << p_size_shift);
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                configuration <= '0;
                configuration.ia_reuse <= p_reg_width'(1);
                configuration.w_reuse <= p_reg_width'(1);
            end else if (i_cfg_start_event) begin
                configuration.is_mode <= cfg_stream_is_mode;
                configuration.use16 <= cfg_16bits_ia_eff | i_cfg_16x8;
                configuration.mode_16x8 <= i_cfg_16x8;
                configuration.compact <= cfg_stream_compact;
                configuration.compact_offset <= cfg_stream_offset;
                configuration.k <= i_k;
                configuration.m <= i_m;
                configuration.n <= i_n;
                configuration.stream_k <= cfg_stream_is_mode ? i_m : i_k;
                configuration.stream_m <= cfg_stream_is_mode ? i_k : i_m;
                configuration.ia_reuse <= i_cfg_ia_reuse_num;
                configuration.w_reuse <= i_cfg_w_reuse_num;
            end
        end
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                o_cfg_valid_q_int <= '0;
                cfg_ps_rows_s1 <= '0;
                cfg_ps_frames_s1 <= '0;
                cfg_ps_required_s2 <= '0;
            end else begin
                if (o_cfg_stage2_fire) begin
                    o_cfg_valid_q_int[2] <= 1'b0;
                end
                if (o_cfg_valid_q_int[1] && !o_cfg_valid_q_int[2]) begin
                    o_cfg_valid_q_int[2] <= 1'b1;
                    o_cfg_valid_q_int[1] <= 1'b0;
                    cfg_ps_required_s2 <= p_ps_required_width'(cfg_ps_rows_s1) *
                        p_ps_required_width'(cfg_ps_frames_s1);
                end
                if (o_cfg_valid_q_int[0] && !o_cfg_valid_q_int[1]) begin
                    o_cfg_valid_q_int[1] <= 1'b1;
                    o_cfg_valid_q_int[0] <= 1'b0;
                    cfg_ps_rows_s1 <= p_ps_row_count_width'(((cfg_ps_r_s0 + 1) << p_size_shift) - 1);
                    cfg_ps_frames_s1 <= p_ps_frame_count_width'(cfg_ps_w_s0 + 1);
                end
                if (i_cfg_start_event) begin
                    o_cfg_valid_q_int[0] <= 1'b1;
                end
            end
        end
        // 使用已保存的任务配置计算物理槽号，帧命令接收时保存计算结果。
        // 输出预留覆盖阵列尾部、计算输出寄存和量化流水。

        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                o_run_is_mode_int <= 1'b0;
                o_run_use_16bits_int <= 1'b0;
                o_run_16x8_int <= 1'b0;
                o_run_compact_int <= 1'b0;
                o_run_compact_offset_int <= '0;
                o_run_k_int <= '0;
                o_run_m_int <= '0;
                o_run_n_int <= '0;
                o_stream_k_int <= '0;
                o_stream_m_int <= '0;
                o_ia_reuse_num_eff_int <= p_reg_width'(1);
                o_w_reuse_num_eff_int <= p_reg_width'(1);
            end else if (o_cfg_stage2_fire) begin
                o_run_is_mode_int <= configuration.is_mode;
                o_run_use_16bits_int <= configuration.use16;
                o_run_16x8_int <= configuration.mode_16x8;
                o_run_compact_int <= configuration.compact;
                o_run_compact_offset_int <= configuration.compact_offset;
                o_run_k_int <= configuration.k;
                o_run_m_int <= configuration.m;
                o_run_n_int <= configuration.n;
                o_stream_k_int <= configuration.stream_k;
                o_stream_m_int <= configuration.stream_m;
                o_ia_reuse_num_eff_int <= configuration.ia_reuse;
                o_w_reuse_num_eff_int <= configuration.w_reuse;
            end
        end
assign tiling_invalid_calc = conv_config_invalid || ps_capacity_config_invalid || !ext_r_legal || !ext_w_legal ||
            ((p_oa_fifo_banks < p_ia_reuse_num_max) && !configuration.mode_16x8 &&
             configuration.ia_reuse > p_oa_fifo_banks) ||
            (configuration.mode_16x8 && configuration.ia_reuse > p_oa_s16_fifo_banks) ||
            (i_ps_control_q[31:6] != 0) || (i_ps_control_q[5:4] == 2'd3) ||
            (!p_frame_exec_enabled && i_ps_control_q != 0) ||
            i_cfg_row_groups == 0 || i_cfg_col_groups == 0 || i_cfg_row_tail_tiles == 0 || i_cfg_col_tail_tiles == 0 ||
            i_cfg_row_tail_tiles > configuration.ia_reuse || i_cfg_col_tail_tiles > configuration.w_reuse ||
            (i_cfg_row_groups >> p_dim_count_width) != 0 || (i_cfg_col_groups >> p_dim_count_width) != 0;
assign frame_config_error_calc = (i_lhs_base == 0 || i_rhs_base == 0 || i_dst_base == 0) ? 2'b10 :
            ((o_tiling_invalid_int || i_lhs_row_stride_b == 0 || i_rhs_col_stride_b == 0 || i_dst_row_stride_b == 0 ||
              (i_use_per_channel_eff && i_q_mult_pt == 0 && i_q_shift_pt == 0)) ? 2'b01 : 2'b00);
        always_ff @(posedge clk) begin
            if (o_cfg_valid_q_int[2] && cfg_capacity_phase==5)
                o_tiling_invalid_int <= tiling_invalid_calc;
            if (o_cfg_valid_q_int[2] && cfg_capacity_phase==6)
                o_frame_config_error_int <= frame_config_error_calc;
        end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            o_direct_output_cfg_int <= 1'b0;
        end else if (o_cfg_valid_q_int[2] && cfg_capacity_phase == 3'd3) begin
            o_direct_output_cfg_int <= !configuration.is_mode && !configuration.mode_16x8 &&
                !i_use_per_channel_eff && i_bias_base == '0 &&
                configuration.n <= p_reg_width'(p_size) && configuration.n != 0 &&
                configuration.ia_reuse <= p_reg_width'(OA_DIRECT_AVAILABLE_BANKS);
        end
    end

endmodule

// ---- Folded from rtl/npu/top/npu_packed_extent.sv ----
// 计算右操作数的分块维度，在配置接收前并行求出定宽取整结果。
// 采用六十四位模加和右移，输出保留三十二位，适配矩阵配置的范围乘法。
module npu_packed_extent #(
    parameter int unsigned p_dimension_width = 32,
    parameter int unsigned p_size = 16,
    parameter int unsigned p_size_shift = 4
) (
    input wire [p_dimension_width-1:0] i_dimension, // 原始矩阵维度
    input wire i_packed, // 选择分块存储的维度换算
    output wire [31:0] o_extent // 换算后用于范围乘法的维度
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic [31:0] o_extent_int;
    assign o_extent = o_extent_int;

    logic [31:0] packed_extent;
    if (p_size_shift > 0 && p_size_shift < 32 &&
        p_size == (32'd1 << p_size_shift)) begin : g_power_of_two
        logic [31:0] complete_blocks;
        logic partial_block;
        localparam int unsigned p_groups = (32+5)/6;
        logic [p_groups-1:0] group_all;
        // 完整块数与尾部非零标志并行形成，进位只经过输出需要的高位。
        assign complete_blocks = 32'(64'(i_dimension) >> p_size_shift);
        assign partial_block = (64'(i_dimension) & (64'(p_size)-64'd1)) != 0;
        for (genvar group = 0; group < p_groups; group++) begin : g_increment
            localparam int unsigned p_first = 6*group;
            localparam int unsigned p_bits = 32-p_first < 6 ? 32-p_first : 6;
            (* keep = group < p_groups-1 *) logic all_bits;
            logic carry_in, unused_carry;
            assign all_bits = &complete_blocks[p_first+:p_bits];
            assign group_all[group] = all_bits;
            if (group == 0) begin : g_first
                assign carry_in = partial_block;
            end else begin : g_later
                assign carry_in = partial_block && (&group_all[group-1:0]);
            end
            assign {unused_carry, packed_extent[p_first+:p_bits]} =
                {1'b0, complete_blocks[p_first+:p_bits]}+(p_bits+1)'(carry_in);
        end
    end else begin : g_general_rounding
        logic [63:0] rounded_dimension;
        logic unused_round_carry;
        parallel_prefix_add #(
            .p_width(64), .p_group_width(4), .p_preserve_groups(1'b1)
        ) u_round (
            .i_a(64'(i_dimension)), .i_b(64'(p_size)-64'd1), .i_carry(1'b0),
            .o_sum(rounded_dimension), .o_carry(unused_round_carry)
        );
        assign packed_extent = 32'(rounded_dimension >> p_size_shift);
    end

    // 完整算术表达式保持未知输入的四态传播；确定输入按分组进位计算。
    always_comb begin
        case (^{i_dimension, i_packed})
            1'b0, 1'b1: o_extent_int = i_packed ? packed_extent : 32'(i_dimension);
            default: o_extent_int = i_packed ?
                32'((64'(i_dimension)+64'(p_size)-64'd1) >> p_size_shift) : 32'(i_dimension);
        endcase
    end
endmodule

// ---- Folded from rtl/npu/control/ps_capacity_limits.sv ----
// 根据固定物理容量选择行数上限，在当前周期完成部分和存储容量检查。
module ps_capacity_limits #(
    parameter int p_max_rows = 1024,
    parameter int p_rows_width = $clog2(p_max_rows + 1),
    parameter int p_frames_width = 5,
    parameter int p_total_banks = 7,
    parameter int p_bank_bytes = 2048,
    parameter int p_reserved_bank_words = 0,
    parameter int p_tile_shift = 4
) (
    input wire [p_rows_width-1:0]   i_frame_rows /* 一个待保留部分和帧的有效行数 */,
    input wire [p_frames_width-1:0] i_frames /* 同时保留的部分和帧数 */,
    input wire [31:0]               i_bank_count /* 当前分配给部分和的物理存储块数 */,
    input wire [31:0]               i_frame_slice_tiles /* 单条帧命令沿流式行方向处理的矩阵块数 */,
    input wire                      i_use_frame_commands /* 采用显式帧命令进行部分和调度 */,
    output wire                      o_frames_fit /* 全部活动帧满足当前物理存储容量 */,
    output wire                      o_admission_fit /* 单条待接收帧命令满足容量及切片限制 */
);
    //! 0. 常量与选择信号
    //! -----------------

    localparam int p_frame_codes = 1 << p_frames_width;
    localparam int p_bank_words = (p_bank_bytes / 16 > p_reserved_bank_words) ? (p_bank_bytes / 16 - p_reserved_bank_words) : 0;
    localparam int p_bank_count0 = p_total_banks - 1;
    localparam int p_bank_count1 = p_total_banks - 2;
    localparam int p_bank_count2 = p_total_banks - 4;

    logic [2:0] bank_select;
    logic bank_valid;
    logic [p_rows_width-1:0] row_limit_table [0:p_frame_codes-1];
    logic [p_rows_width-1:0] frame_row_limit;
    logic [p_rows_width-1:0] admission_row_limit;
    logic [31:0] admission_tile_limit;

    assign bank_select[0] = (i_bank_count == 32'(p_bank_count0));
    assign bank_select[1] = (i_bank_count == 32'(p_bank_count1));
    assign bank_select[2] = (i_bank_count == 32'(p_bank_count2));
    assign bank_valid = |bank_select;

    //! 1. 每个帧数对应的常量行数上限
    //! -----------------------------

    // 每行占用四个 128 位存储字，物理存储块轮流接收连续的数据字。
    // ceil(4*rows/banks)*frames <= depth 等价于
    // rows <= floor(banks*floor(depth/frames)/4)，除法均在参数展开时求值。
    assign row_limit_table[0] = '0;
    for (genvar frame_count = 1; frame_count < p_frame_codes; frame_count++) begin : g_frame_limit
        localparam int p_limit0 = (p_bank_count0 * (p_bank_words / frame_count)) / 4;
        localparam int p_limit1 = (p_bank_count1 * (p_bank_words / frame_count)) / 4;
        localparam int p_limit2 = (p_bank_count2 * (p_bank_words / frame_count)) / 4;
        localparam int p_rows0 = (p_limit0 < p_max_rows) ? p_limit0 : p_max_rows;
        localparam int p_rows1 = (p_limit1 < p_max_rows) ? p_limit1 : p_max_rows;
        localparam int p_rows2 = (p_limit2 < p_max_rows) ? p_limit2 : p_max_rows;

        assign row_limit_table[frame_count] =
            ({p_rows_width{bank_select[0]}} & p_rows_width'(p_rows0)) |
            ({p_rows_width{bank_select[1]}} & p_rows_width'(p_rows1)) |
            ({p_rows_width{bank_select[2]}} & p_rows_width'(p_rows2));
    end
    assign frame_row_limit = row_limit_table[i_frames];
    // 零个活动帧及索引零的空存储项沿用配置检查中的空集合结果。
    assign o_frames_fit = (i_frames == '0) || (i_bank_count == 32'd0) ||
        (bank_valid && (i_frame_rows <= frame_row_limit));

    //! 2. 单个命令的存储容量
    //! ---------------------

    assign admission_row_limit = row_limit_table[p_frames_width'(1)];
    assign admission_tile_limit = 32'(admission_row_limit) >> p_tile_shift;
    // 分帧命令使用 min(rows, slice_tiles*SIZE)，直接比较两个候选值的上限。
    assign o_admission_fit = (i_bank_count == 32'd0) ||
        (bank_valid && ((i_frame_rows <= admission_row_limit) ||
         (i_use_frame_commands && (i_frame_slice_tiles <= admission_tile_limit))));
endmodule

`default_nettype wire
