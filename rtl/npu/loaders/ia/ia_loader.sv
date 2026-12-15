/*
 * IA tile loading, grouped reuse and complete-row array input.
 * CACHE_BLOCKS specifies physical DATA_WIDTH-bit tile storage. For 16-bit
 * storage, compact S8 uses two independent byte banks and twice as many slots.
 * Active slots must hold two groups of ia_reuse_num tiles. A preserved slot is
 * reusable only after its complete DMA request has finished successfully.
 */
`default_nettype none

/* 装载输入矩阵块，管理分组复用和缓存槽，并连续向阵列发送完整输入行。 */
module ia_loader #(
    parameter int unsigned DATA_WIDTH   = 16,
    parameter int unsigned SIZE         = 16,
    parameter int unsigned BUS_WIDTH    = 32,
    parameter int unsigned DMA_LANES    = BUS_WIDTH / 8,
    parameter int unsigned REG_WIDTH    = 32,
    parameter int unsigned COUNT_WIDTH  = REG_WIDTH,
    parameter int unsigned CACHE_BLOCKS = 4,
    parameter int unsigned COMPACT_S8 = 1,
    // Job configuration is fixed until cache_flush; tile origins are SIZE aligned.
    parameter bit ORDERED_JOB = 1'b0,
    parameter int unsigned RAM_WORD_ADDR_WIDTH = 10,
    localparam int unsigned SLOT_BLOCKS =
        ((COMPACT_S8 != 0) && (DATA_WIDTH == 16)) ? 2 * CACHE_BLOCKS : CACHE_BLOCKS,
    parameter int unsigned PS_FRAME_COUNT = SIZE,
    // 使用生产 DMA 的 S8 列排列和 S16 有效通道范围。
    parameter bit p_dma_source_layout = 1'b0,
    // 共享块写数据与原写命令在同一寄存级产生。
    parameter bit p_shared_write_stage = 1'b0,
    // 普通十六位元素布局是否保持未写入字节的零值；紧凑格式保持原有数据表示。
    parameter bit p_zero_masked_write_data = 1'b1,
    // DMA 仲裁预留经过寄存级，控制器只使用当前预留对应的外部授予。
    parameter bit p_register_dma_request = 1'b0
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,

    // ---- 配置与控制 ----
    input wire init_cfg /* 接收任务参数并初始化当前模块 */,
    // Select a matrix-block request generated from the original image by DMA.
    // This loader does not own image geometry, an input cache or an AXI path.
    input wire cfg_im2col /* 由共享 DMA 从原图像生成输入矩阵块 */,
    input wire cfg_tile_packed /* 输入矩阵使用连续分块布局 */,
    input wire cfg_compact /* 在输入存储中紧凑保存8 位元素 */,
    input wire signed [REG_WIDTH-1:0] cfg_compact_offset /* 紧凑8 位数据恢复为阵列元素时加入的有符号偏移 */,
    input wire [31:0] cfg_cache_blocks /* 当前任务可使用的物理输入缓存块数 */,
    input wire cfg_preserve_cache /* 保留可供当前配置复用的已完成缓存内容 */,
    input wire cache_flush /* 清除已保存输入块的有效状态 */,
    input wire [REG_WIDTH-1:0] cfg_p0_base /* 当前帧在完整逻辑矩阵中的起始行坐标 */,
    input wire [REG_WIDTH-1:0] cfg_q0_base /* 当前帧在完整归约维度中的起始坐标 */,
    input wire [REG_WIDTH-1:0] cfg_cache_slot_base /* 当前帧对应的物理输入缓存起始槽号 */,
    input wire cfg_prefetch_enable /* 允许提前装载下一输入分组 */,
    input wire [REG_WIDTH-1:0] cfg_global_reduction /* 完整任务的归约长度，用于分块地址和末段限制 */,
    output wire prefetch_idle /* 输入预取状态已空闲，可接收后续任务配置 */,
    output wire o_coord_hint_valid /* 候选坐标有效，未经接收不得改变任务 */,
    input wire i_coord_hint_ready /* 坐标准备模块能够接收候选 */,
    input wire i_coord_hint_ready_early /* 不含全体取消条件的提前接收资格 */,
    input wire i_coord_final_ready /* 坐标准备模块能够接收完整描述 */,
    input wire i_coord_abort /* 任务中止时清除候选 */,
    output wire [15:0] o_coord_hint_id /* 候选坐标的事务编号 */,
    output wire [15:0] o_coord_hint_config /* 候选坐标对应的配置编号 */,
    output wire [31:0] o_coord_hint_p0 /* 候选行坐标，未经接收不得改变任务 */,
    output wire [31:0] o_coord_hint_q0 /* 候选归约坐标，未经接收不得改变任务 */,
    output wire o_coord_final_valid /* 请求字段候选有效，未经接收不得改变任务 */,
    output wire [15:0] o_coord_final_id /* 完整描述对应的事务编号 */,
    output wire [15:0] o_coord_final_config /* 完整描述对应的配置编号 */,
    output wire [191:0] o_coord_final_fields /* 请求字段候选，依次为 p0、q0、rows、SIZE、group、slot，未经接收不得改变任务 */,
    output wire o_coord_cancel_valid /* 指定候选需要撤销 */,
    output wire [15:0] o_coord_cancel_id /* 被撤销候选的事务编号 */,
    output wire [15:0] o_coord_cancel_config /* 被撤销候选的配置编号 */,
    output wire o_coord_cancel_all /* 清除全部候选及其准备结果 */,
    output wire load_ia_req /* 请求输入块 DMA 装载 */,
    input wire load_ia_granted /* 输入块 DMA 装载请求已获授予 */,
    input wire send_ia_trigger /* 启动已就绪输入分组的行输出 */,

    // ---- 矩阵尺寸（init_cfg 高时须稳定）----
    input wire        [REG_WIDTH-1:0] k /* 流式维度长度，WS 对应输出行数，IS 对应输出列数。 */,
    input wire        [REG_WIDTH-1:0] n /* 矩阵乘法的归约长度 */,
    input wire        [REG_WIDTH-1:0] m /* 驻留维度长度，WS 对应输出列数，IS 对应输出行数。 */,
    input wire        [REG_WIDTH-1:0] lhs_base /* 左操作数矩阵的首字节地址 */,
    input wire        [REG_WIDTH-1:0] lhs_row_stride_b /* 左操作数相邻行的字节步长 */,
    input wire signed [REG_WIDTH-1:0] lhs_zp /* 左操作数的有符号量化零点 */,
    input wire                        use_16bits /* 左操作数采用16 位有符号格式 */,
    input wire                        bias_by_row_mode /* 偏置按当前流式矩阵的行号选择 */,

    // ---- 复用控制（init_cfg 高时须稳定）----
    input wire [REG_WIDTH-1:0] ia_reuse_num /* 一个流式操作数复用组包含的分块数。 */,  // R
    input wire [REG_WIDTH-1:0] w_reuse_num /* 一个驻留操作数复用组包含的分块数。 */,   // W
    input wire [REG_WIDTH-1:0] row_groups /* 流式维度的分块组数，WS 对应输出行，IS 对应输出列。 */,
    input wire [REG_WIDTH-1:0] row_tail_tiles /* 最后一个流式维度分组的有效分块数。 */,
    input wire [REG_WIDTH-1:0] col_groups /* 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。 */,
    input wire [REG_WIDTH-1:0] col_tail_tiles /* 最后一个驻留维度分组的有效分块数。 */,

    // ---- 共享 AXI block_dma 客户端接口 ----
    output wire                                   ext_dma_start /* 共享 DMA 接口：启动本次块传输 */,
    output wire                                   ext_dma_im2col /* 共享 DMA 接口：选择图像展开读取 */,
    output wire        [           REG_WIDTH-1:0] ext_dma_p0 /* 共享 DMA 接口：逻辑矩阵块的起始行坐标 */,
    output wire        [           REG_WIDTH-1:0] ext_dma_q0 /* 共享 DMA 接口：逻辑矩阵块的归约起点 */,
    output wire        [           REG_WIDTH-1:0] ext_dma_group /* 当前 DMA 分块所属的流式维度复用组编号。 */,
    output wire        [           REG_WIDTH-1:0] ext_dma_base_addr /* 共享 DMA 接口：本次传输的首字节地址 */,
    output wire        [           REG_WIDTH-1:0] ext_dma_row_stride /* 共享 DMA 接口：相邻传输行的字节步长 */,
    output wire        [           REG_WIDTH-1:0] ext_dma_rows_to_read /* 共享 DMA 接口：本次块传输的行数 */,
    output wire        [                     7:0] ext_dma_burst_len_m1 /* 共享 DMA 接口：每行突发传输拍数减一 */,
    output wire        [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] ext_dma_slot_id /* 共享 DMA 接口：读取结果写入的缓存槽号 */,
    output wire                                   ext_dma_use_16bits /* 共享 DMA 接口：输入元素采用16 位格式 */,
    output wire signed [           REG_WIDTH-1:0] ext_dma_lhs_zp /* 共享 DMA 接口：输入元素的有符号零点 */,
    input wire                                   ext_dma_busy /* 共享 DMA 接口：块传输正在执行 */,
    input wire                                   ext_dma_done /* 共享 DMA 接口：本次块传输完成 */,
    input wire        [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] ext_dma_wr_slot /* 共享 DMA 接口：返回数据所属的缓存槽号 */,
    input wire        [        $clog2(SIZE)-1:0] ext_dma_wr_row /* 共享 DMA 接口：返回数据在矩阵块内的行号 */,
    input wire        [        $clog2(SIZE)-1:0] ext_dma_wr_col_base /* 共享 DMA 接口：返回数据首通道在矩阵块内的列号 */,
    input wire signed [          DATA_WIDTH-1:0] ext_dma_wr_data         [DMA_LANES] /* 共享 DMA 接口：写入缓存的解包元素数组 */,
    input wire                                   ext_dma_wr_valid        [DMA_LANES] /* 共享 DMA 接口：解包元素各通道的写入有效标记 */,

    output wire [1:0] ram_port_wr_en /* 两个输入存储端口的写使能 */,
    output wire [RAM_WORD_ADDR_WIDTH-1:0] ram_port_wr_addr [0:1] /* 两个输入存储端口的写字地址 */,
    output wire [127:0] ram_port_wr_data [0:1] /* 两个输入存储端口的各128 位写数据 */,
    output wire [15:0] ram_port_wr_mask [0:1] /* 两个输入存储端口的逐字节写使能 */,
    output wire [127:0] ram_shared_wr_data /* 共享物理存储块预选的128 位写数据 */,
    output wire [1:0] ram_port_rd_en /* 两个输入存储端口的读使能 */,
    output wire [RAM_WORD_ADDR_WIDTH-1:0] ram_port_rd_addr [0:1] /* 两个输入存储端口的读字地址 */,
    input wire [127:0] ram_port_rd_data [0:1] /* 两个输入存储端口同步返回的128 位数据 */,

    // ---- 输出到脉动阵列（SIZE 维数据 + 最后一列指示信号）----
    output wire signed [DATA_WIDTH-1:0] ia_out         [SIZE] /* 发送到脉动阵列的完整输入行 */,
    output wire                         ia_row_valid /* 当前完整输入行有效 */,           // Complete input row is valid.
    output wire                         ia_is_init_data,        // 当前有效行属于部分和初始化阶段
    output wire                         ia_calc_done,           // 当前有效行完成最终归约累加
    output wire                         ia_tile_start,          // 提前两个周期指示单 tile 首行
    output wire                         ia_sending_done /* 当前输入分组的全部行发送完成 */,
    output wire                         ia_data_valid /* 当前输入分组已经就绪，可启动发送 */,
    output wire [31:0]                 ps_frame_rows /* 当前部分和帧的有效行数 */,
    output wire [31:0]                 ps_frame_id /* 当前部分和帧的槽号 */,
    output wire                        ps_frame_init /* 当前帧处于首次归约，初始化部分和 */,
    output wire                        ps_frame_final /* 当前帧处于最终归约，生成输出 */,
    output wire                         ia_output_pending /* 输入行发送或其读出流水仍有待完成数据 */,
    output wire                         bias_sleep /* 当前输入组无需读取初始化偏置 */,
    output wire                         bias_switch /* 切换当前偏置分组 */,
    output wire                         bias_last_loop /* 当前偏置分组进入最后一次复用 */
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic load_ia_req_int;
    assign load_ia_req = load_ia_req_int;

    // =======================================================================
    // 局部参数
    // =======================================================================
    localparam int BYTE_PER_BEAT = BUS_WIDTH / 8;
    localparam int LOG2_SIZE = $clog2(SIZE);
    localparam int LOG2_BYTE_PER_BEAT = $clog2(BYTE_PER_BEAT);
    localparam int ROW_CNT_W = $clog2(SIZE + 1);
    localparam int unsigned CACHE_SLOT_W = (SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS);
    localparam int p_frame_count_width = COUNT_WIDTH > 0 ? COUNT_WIDTH : 1;
    localparam bit p_parallel_prefetch_tail =
        (SIZE > 1) && ((SIZE & (SIZE - 1)) == 0) && (REG_WIDTH > LOG2_SIZE);

    // =======================================================================
    // 状态机
    // =======================================================================
    typedef enum logic [1:0] {
        IDLE = 2'b00,
        INIT = 2'b11,
        RUN  = 2'b01
    } state_t;

    (* fsm_encoding = "sequential" *) state_t state;
    state_t state_nxt;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) state <= IDLE;
        else state <= state_nxt;
    end

    // ctrl 完成信号
    logic ctrl_all_done;
    logic cfg_valid;  // 参数已就绪

    always_comb begin
        state_nxt = state;
        case (state)
            IDLE: if (init_cfg) state_nxt = INIT;
            INIT: if (cfg_valid) state_nxt = RUN;
            RUN: if (ctrl_all_done) state_nxt = IDLE;
            default: state_nxt = IDLE;
        endcase
    end

    // =======================================================================
    // 配置寄存器（init_cfg 锁存）
    // =======================================================================
    logic [REG_WIDTH-1:0] cfg_k, cfg_n;
    logic signed [REG_WIDTH-1:0] cfg_lhs_zp;
    logic [REG_WIDTH-1:0] cfg_lhs_row_stride_b, cfg_lhs_base;
    logic                 cfg_use_16bits;
    logic                 tile_packed_q;
    logic cfg_compact_q;
    logic signed [DATA_WIDTH-1:0] compact_offset_q;
    logic preserve_cache_q;
    logic prefetch_enable_q;
    logic [REG_WIDTH-1:0] global_reduction_q;
    logic global_reduction_nonzero_q;
    logic [REG_WIDTH-1:0] packed_k_tiles_q;
    logic [REG_WIDTH-1:0] packed_reduction_nxt;
    logic [REG_WIDTH-1:0] packed_k_tiles_nxt;
    logic [REG_WIDTH:0] packed_tiles_parallel_sum;
    logic packed_tiles_round_up;
    logic unused_packed_tiles_carry;
    logic [REG_WIDTH-1:0] p0_base_q, q0_base_q;
    logic [REG_WIDTH-1:0] next_cols;
    logic [REG_WIDTH-1:0] next_cols_comb;
    logic [REG_WIDTH-1:0] next_remaining_cols;
    logic [CACHE_SLOT_W-1:0] cache_slot_base_q;
    logic [31:0] cache_blocks_q;
    wire [31:0] incoming_cache_blocks = cfg_cache_blocks == 0 ? 32'(CACHE_BLOCKS) : cfg_cache_blocks;
    logic [CACHE_SLOT_W-1:0] cache_slot_mask;
    logic compact_offset_valid;
    if (REG_WIDTH >= 9) begin : g_compact_offset_range
        logic nonnegative_range, negative_range;
        // 符号扩展部分与低字节分别检查，完整覆盖负127至128。
        assign nonnegative_range = !(|cfg_compact_offset[REG_WIDTH-1:8]) &&
            (!cfg_compact_offset[7] || !(|cfg_compact_offset[6:0]));
        assign negative_range = (&cfg_compact_offset[REG_WIDTH-1:8]) &&
            cfg_compact_offset[7] && (|cfg_compact_offset[6:0]);
        assign compact_offset_valid = nonnegative_range || negative_range;
    end else begin : g_narrow_compact_offset_range
        assign compact_offset_valid = ($signed(cfg_compact_offset) >= -127) &&
            ($signed(cfg_compact_offset) <= 128);
    end
    wire compact_config_valid = (COMPACT_S8 != 0) && (DATA_WIDTH == 16) &&
        cfg_compact && compact_offset_valid;
    // 普通存储格式没有恢复偏移，编译关闭时相关状态保持常量零。
    wire signed [DATA_WIDTH-1:0] compact_config_offset =
        compact_config_valid ? DATA_WIDTH'(cfg_compact_offset) : '0;
    logic [REG_WIDTH-1:0] regular_prefetch_capacity, compact_prefetch_capacity;
    logic regular_reuse_fits, compact_reuse_fits, prefetch_reuse_fits;
    // 两种存储格式独立比较复用数量，格式有效条件只选择一位范围结果。
    assign regular_prefetch_capacity = REG_WIDTH'(incoming_cache_blocks) / 2;
    assign compact_prefetch_capacity = REG_WIDTH'(incoming_cache_blocks << 1) / 2;
    assign regular_reuse_fits = ia_reuse_num <= regular_prefetch_capacity;
    assign compact_reuse_fits = ia_reuse_num <= compact_prefetch_capacity;
    assign prefetch_reuse_fits = compact_config_valid ? compact_reuse_fits : regular_reuse_fits;
    wire [CACHE_SLOT_W-1:0] regular_slot_mask = CACHE_SLOT_W'(incoming_cache_blocks - 32'd1);
    wire [CACHE_SLOT_W-1:0] compact_slot_mask = CACHE_SLOT_W'((incoming_cache_blocks << 1) - 32'd1);
    wire [CACHE_SLOT_W-1:0] incoming_slot_mask =
        compact_config_valid ? compact_slot_mask : regular_slot_mask;
    logic                 cfg_bias_by_row_mode;
    logic [REG_WIDTH-1:0] cfg_ia_reuse_num;
    logic [REG_WIDTH-1:0] cfg_w_reuse_num;

    // 分块数与 reduction 在同一配置边沿保存；忙碌期间重新配置时，n 保持原值。
    // 取整在配置接收前完成，控制器随后只计算字节步长与复用组步长。
    logic packed_global_zero;
    assign packed_reduction_nxt = !packed_global_zero ? cfg_global_reduction :
        ((state == IDLE) ? n : cfg_n);
    assign packed_global_zero = (cfg_global_reduction == '0);
    assign packed_tiles_round_up = (packed_reduction_nxt & REG_WIDTH'(SIZE - 1)) != '0;
    assign packed_tiles_parallel_sum = '0;
    assign unused_packed_tiles_carry = 1'b0;
    assign packed_k_tiles_nxt = (packed_reduction_nxt >> LOG2_SIZE) + REG_WIDTH'(packed_tiles_round_up);

    logic [REG_WIDTH-1:0] next_rem_q;
    assign next_remaining_cols = global_reduction_q - q0_base_q - REG_WIDTH'(SIZE);
    assign next_cols_comb = (|next_rem_q[REG_WIDTH-1:LOG2_SIZE]) ?
        REG_WIDTH'(SIZE) : { {(REG_WIDTH-LOG2_SIZE){1'b0}}, next_rem_q[LOG2_SIZE-1:0] };

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cfg_compact_q <= 1'b0;
            compact_offset_q <= '0;
            preserve_cache_q <= 1'b0;
            prefetch_enable_q <= 1'b0;
            global_reduction_q <= '0;
            global_reduction_nonzero_q <= 1'b0;
            packed_k_tiles_q <= '0;
            p0_base_q <= '0;
            q0_base_q <= '0;
            next_rem_q <= REG_WIDTH'(0) - REG_WIDTH'(SIZE);
            next_cols <= ((REG_WIDTH'(0) - REG_WIDTH'(SIZE)) >= REG_WIDTH'(SIZE)) ?
                REG_WIDTH'(SIZE) : (REG_WIDTH'(0) - REG_WIDTH'(SIZE));
            cache_slot_base_q <= '0;
            cache_slot_mask <= CACHE_SLOT_W'(CACHE_BLOCKS - 1);
            cache_blocks_q <= 32'(CACHE_BLOCKS);
        end else if (init_cfg) begin
            cfg_compact_q <= compact_config_valid;
            compact_offset_q <= compact_config_offset;
            cache_blocks_q <= incoming_cache_blocks;
            cache_slot_mask <= incoming_slot_mask;
            preserve_cache_q <= cfg_preserve_cache;
            prefetch_enable_q <= cfg_prefetch_enable && cfg_preserve_cache &&
                (n != 0) && (n <= SIZE) && (k != 0) &&
                (row_groups == 1) && (col_groups == 1) && (w_reuse_num == 1) &&
                (ia_reuse_num != 0) &&
                prefetch_reuse_fits &&
                (k <= (ia_reuse_num << LOG2_SIZE));
            global_reduction_q <= cfg_global_reduction;
            global_reduction_nonzero_q <= |cfg_global_reduction;
            packed_k_tiles_q <= packed_k_tiles_nxt;
            p0_base_q <= cfg_p0_base;
            q0_base_q <= cfg_q0_base;
            cache_slot_base_q <= CACHE_SLOT_W'(cfg_cache_slot_base) & incoming_slot_mask;
        end else begin
            next_rem_q <= next_remaining_cols;
            next_cols <= next_cols_comb;
        end
    end

    // =======================================================================
    // 派生参数
    // =======================================================================
    logic [REG_WIDTH-1:0] horizontal_tile_num;
    logic [REG_WIDTH-1:0] vertical_tile_num;
    logic [REG_WIDTH-1:0] l2_group_num;
    logic [REG_WIDTH-1:0] l1_per_l2;
    logic [REG_WIDTH-1:0] ia_reuse_num_act;
    logic [REG_WIDTH-1:0] output_col_tile_num;
    logic [REG_WIDTH-1:0] w_groups_total;
    logic [REG_WIDTH-1:0] w_group_last_width;
    logic [REG_WIDTH-1:0] rsp_beats_per_row_normal;
    logic [REG_WIDTH-1:0] rsp_beats_per_row_last;
    logic [REG_WIDTH-1:0] rsp_rows_last_tile;
    logic [31:0] frame_last_rows_q;
    logic [31:0] frame_last_rows_next;
    logic [p_frame_count_width-1:0] frame_last_tiles;

    // =======================================================================
    // 派生参数计算通路（使用连续赋值）
    // =======================================================================
    logic [REG_WIDTH-1:0] ia_reuse_num_safe;
    logic [REG_WIDTH-1:0] w_reuse_num_safe;
    logic [REG_WIDTH-1:0] ia_reuse_num_act_comb;
    logic [REG_WIDTH-1:0] l2_group_num_comb;
    logic [REG_WIDTH-1:0] output_col_tile_num_comb;
    logic [REG_WIDTH-1:0] w_groups_total_comb;
    logic [REG_WIDTH-1:0] w_group_last_width_comb;

    logic [REG_WIDTH-1:0] last_cols_comb;
    logic [REG_WIDTH-1:0] rsp_beats_per_row_last_comb;

    logic [REG_WIDTH-1:0] rsp_rows_last_tile_comb;

    // 基于输入参数计算派生值
    assign ia_reuse_num_safe = (ia_reuse_num == 0) ? REG_WIDTH'(1) : ia_reuse_num;
    assign w_reuse_num_safe = (w_reuse_num == 0) ? REG_WIDTH'(1) : w_reuse_num;
    assign ia_reuse_num_act_comb = row_tail_tiles;
    assign l2_group_num_comb = row_groups;
    assign output_col_tile_num_comb = (m == 0) ? REG_WIDTH'(1) : ((m + SIZE - 1) >> LOG2_SIZE);
    assign w_groups_total_comb = col_groups;
    assign w_group_last_width_comb = col_tail_tiles;

    if ((SIZE > 1) && ((SIZE & (SIZE - 1)) == 0)) begin : g_power_two_tail
        // 分块尺寸为二的幂时，低位余数直接给出尾部行列数，零余数表示完整分块。
        // 位宽扩展发生在余数选择之后，配置寄存器保持原有接收边沿。
        assign last_cols_comb = (n[LOG2_SIZE-1:0] == '0) ?
            REG_WIDTH'(SIZE) : REG_WIDTH'(n[LOG2_SIZE-1:0]);
        assign rsp_rows_last_tile_comb = (k[LOG2_SIZE-1:0] == '0) ?
            REG_WIDTH'(SIZE) : REG_WIDTH'(k[LOG2_SIZE-1:0]);
    end else begin : g_general_tail
        logic [REG_WIDTH-1:0] tmp_col_rem;
        assign tmp_col_rem = (((k + SIZE - 1) >> LOG2_SIZE) << LOG2_SIZE) - k;
        assign last_cols_comb = SIZE - ((((n + SIZE - 1) >> LOG2_SIZE) << LOG2_SIZE) - n);
        assign rsp_rows_last_tile_comb = SIZE - tmp_col_rem;
    end
    assign rsp_beats_per_row_last_comb = ((last_cols_comb << (use_16bits ? 1 : 0)) + BYTE_PER_BEAT - 1) >> LOG2_BYTE_PER_BEAT;


    // 尾组行数与原始配置在同一边沿保存，完整保留计数位宽和三十二位回绕。
    assign frame_last_tiles = p_frame_count_width'(ia_reuse_num_act_comb);
    if ((SIZE > 1) && ((SIZE & (SIZE - 1)) == 0) && (LOG2_SIZE < 32)) begin : g_frame_rows_power_two
        localparam int p_high_width = 32 - LOG2_SIZE;
        logic [p_high_width-1:0] last_high;

        logic [p_high_width-1:0] tiles_high;
        logic decrement;
        assign tiles_high = p_high_width'(frame_last_tiles);
        assign decrement = |k[LOG2_SIZE-1:0];
        assign last_high = tiles_high - p_high_width'(decrement);
        assign frame_last_rows_next = {last_high, k[LOG2_SIZE-1:0]};
    end else begin : g_frame_rows_general
        assign frame_last_rows_next = (32'(frame_last_tiles) << LOG2_SIZE) -
            (32'(SIZE) - 32'(rsp_rows_last_tile_comb));
    end

    // =======================================================================
    // 配置参数锁存与派生参数计算（IDLE -> INIT）
    // =======================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cfg_k                    <= '0;
            cfg_n                    <= '0;
            cfg_lhs_zp               <= '0;
            cfg_lhs_row_stride_b     <= '0;
            cfg_lhs_base             <= '0;
            cfg_use_16bits           <= '0;
            tile_packed_q            <= 1'b0;
            cfg_bias_by_row_mode     <= 1'b0;
            cfg_ia_reuse_num         <= '0;
            cfg_w_reuse_num          <= '0;

            horizontal_tile_num      <= '0;
            vertical_tile_num        <= '0;

            l2_group_num             <= '0;
            l1_per_l2                <= '0;
            ia_reuse_num_act         <= '0;
            output_col_tile_num      <= '0;
            w_groups_total           <= '0;
            w_group_last_width       <= '0;

            rsp_beats_per_row_normal <= '0;
            rsp_beats_per_row_last   <= '0;
            rsp_rows_last_tile       <= '0;
            frame_last_rows_q        <= 32'd0 - 32'(SIZE);

            cfg_valid                <= 1'b0;
        end else if (state == IDLE && init_cfg) begin
            cfg_k <= k;
            cfg_n <= n;
            cfg_lhs_zp <= lhs_zp;
            cfg_lhs_row_stride_b <= lhs_row_stride_b;
            cfg_lhs_base <= lhs_base;
            cfg_use_16bits <= use_16bits;
            tile_packed_q <= cfg_tile_packed;
            cfg_bias_by_row_mode <= bias_by_row_mode;
            cfg_ia_reuse_num <= ia_reuse_num_safe;
            cfg_w_reuse_num <= w_reuse_num_safe;

            horizontal_tile_num <= (n + SIZE - 1) >> LOG2_SIZE;
            vertical_tile_num <= (k + SIZE - 1) >> LOG2_SIZE;

            l1_per_l2 <= (n + SIZE - 1) >> LOG2_SIZE;
            output_col_tile_num <= output_col_tile_num_comb;
            rsp_beats_per_row_normal <= ((SIZE << (use_16bits ? 1 : 0)) + BYTE_PER_BEAT - 1) >> LOG2_BYTE_PER_BEAT;
            rsp_beats_per_row_last <= rsp_beats_per_row_last_comb;
            rsp_rows_last_tile <= rsp_rows_last_tile_comb;
            frame_last_rows_q <= frame_last_rows_next;

            l2_group_num <= l2_group_num_comb;
            ia_reuse_num_act <= ia_reuse_num_act_comb;
            w_groups_total <= w_groups_total_comb;
            w_group_last_width <= w_group_last_width_comb;
            cfg_valid <= 1'b1;
        end else if (state == INIT) begin
            cfg_valid <= 1'b0;
        end
    end

    // =======================================================================
    // 子模块间连线
    // =======================================================================

    // ---- ctrl ↔ block_dma ----
    logic                                   tl_start;
    logic [REG_WIDTH-1:0]                    unused_tl_p0, unused_tl_q0;
    logic [REG_WIDTH-1:0]                    tl_group;
    logic        [           REG_WIDTH-1:0] tl_base_addr;
    logic        [           REG_WIDTH-1:0] tl_row_stride;
    logic        [           REG_WIDTH-1:0] tl_rows_to_read;
    logic        [           REG_WIDTH-1:0] tl_valid_cols;
    logic        [                     7:0] tl_burst_len_m1;
    logic                                   tl_use_16bits;
    logic signed [           REG_WIDTH-1:0] tl_lhs_zp;
    logic                                   tl_busy;
    logic                                   tl_tile_done;

    // ---- ctrl ↔ cache_mgr （L1组级接口）----
    logic                                   cache_l1_start;
        logic        [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] cache_l1_slot_start;
        logic        [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] cache_l1_slot_end;
    logic                                   cache_l1_is_init;
    logic                                   cache_l1_calc_done;
    logic        [           ROW_CNT_W-1:0] cache_slot_rows     [ SLOT_BLOCKS];
    logic [CACHE_SLOT_W-1:0] cache_row_index [3];
    logic [ROW_CNT_W-1:0] cache_row_value [3];
    logic                                   cache_tile_done;
    logic                                   cache_l1_done;
    logic                                   cache_l1_start_q;
    logic        [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] cache_l1_slot_start_q;
    logic        [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] cache_l1_slot_end_q;
    logic                                   cache_l1_is_init_q;
    logic                                   cache_l1_calc_done_q;

    // ---- tile_loader ↔ cache_mgr（写端口）----
        logic        [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] tl_wr_slot;
    logic        [        $clog2(SIZE)-1:0] tl_wr_row;
    logic        [        $clog2(SIZE)-1:0] tl_wr_col_base;
    logic signed [          DATA_WIDTH-1:0] tl_wr_data          [DMA_LANES];
    logic        [                     7:0] tl_wr_raw_byte      [DMA_LANES];
    logic                                   tl_wr_elem_valid    [DMA_LANES];
    logic                                   tl_wr_valid         [DMA_LANES];

    // ctrl init_start 信号
    logic                                   ctrl_init_start;
    logic [REG_WIDTH-1:0]                    ctrl_i_packed_k_tiles;
    assign ctrl_init_start          = cfg_valid;
    assign ctrl_i_packed_k_tiles     = packed_k_tiles_q;

    logic im2col_q;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) im2col_q <= 1'b0;
        else if (init_cfg) im2col_q <= cfg_im2col;
    end

    // 标签覆盖缓存中的全部数据及 K 维尾部补零，图像参数在当前任务内保持。
    // cache_flush 统一清除有效位，数据阵列保持原有内容。
    localparam int unsigned ORDERED_TAG_W = 2 * (REG_WIDTH - LOG2_SIZE) + $clog2(SIZE + 1);
    localparam int unsigned CACHE_TAG_W = ORDERED_JOB ? ORDERED_TAG_W :
        8 * REG_WIDTH + DATA_WIDTH + 12;
    typedef struct packed {
        logic [REG_WIDTH-1:0] base_addr, row_stride;
        logic [ROW_CNT_W-1:0] rows;
        logic [REG_WIDTH-1:0] cols, zp;
        logic [REG_WIDTH-1:0] p0, q0, group;
        logic [DATA_WIDTH-1:0] offset;
        logic [7:0] burst;
        logic use16, im2col, compact, tile_packed;
        logic [CACHE_SLOT_W-1:0] slot;
    } dma_descriptor_t;

    function automatic logic [CACHE_TAG_W-1:0] descriptor_tag(input dma_descriptor_t d);
        if (ORDERED_JOB)
            return CACHE_TAG_W'({d.p0[REG_WIDTH-1:LOG2_SIZE], d.q0[REG_WIDTH-1:LOG2_SIZE],
                                 d.rows});
        return CACHE_TAG_W'({d.base_addr, d.row_stride, REG_WIDTH'(d.rows), d.cols, d.zp,
                d.p0, d.q0, d.group, d.offset, d.burst, d.use16, d.im2col, d.compact, d.tile_packed});
    endfunction

    logic ctrl_load_req, ctrl_load_granted, ctrl_request_valid;
    logic [REG_WIDTH-1:0] coord_next_group_p0, coord_next_l1;
    logic request_offer, request_permission;
    logic [REG_WIDTH-1:0] request_base_addr, request_p0, request_q0;
    logic ctrl_request_unchanged;
    logic [REG_WIDTH-1:0] demand_p0_q, demand_q0_q;
    logic [CACHE_SLOT_W-1:0] demand_slot_q, demand_slot_next;
    logic [CACHE_SLOT_W-1:0] demand_slot_base_next, demand_slot_mask_next;
     logic [REG_WIDTH-1:0] demand_p0_nxt, demand_q0_nxt;
     logic [REG_WIDTH-1:0] request_p0_absolute, request_q0_absolute;
    logic [REG_WIDTH-1:0] request_group, request_rows, request_cols;
    logic [7:0] request_burst_len_m1;
    logic [CACHE_SLOT_W-1:0] request_slot;
    // 预取描述符仅寄存动态变化字段（base_addr/rows/cols/p0/q0/burst/slot），静态配置字段复用 cfg_*，省去 ~232 FF 重复寄存。
    typedef struct packed {
        logic [REG_WIDTH-1:0]    base_addr;
        logic [ROW_CNT_W-1:0]    rows;
        logic [REG_WIDTH-1:0]    cols, p0, q0;
        logic [7:0]              burst;
        logic [CACHE_SLOT_W-1:0] slot;
    } prefetch_dyn_descriptor_t;

    dma_descriptor_t demand_descriptor, request_descriptor, dma_descriptor;
    dma_descriptor_t prefetch_descriptor, prefetch_dma_descriptor;
    prefetch_dyn_descriptor_t prefetch_descriptor_q, prefetch_dma_descriptor_q;
    logic [CACHE_TAG_W-1:0] cache_tags [SLOT_BLOCKS];

    always_comb begin
        prefetch_descriptor              = '0;
        prefetch_descriptor.base_addr    = prefetch_descriptor_q.base_addr;
        prefetch_descriptor.row_stride   = tile_packed_q ?
            (REG_WIDTH'(SIZE) << cfg_use_16bits) : cfg_lhs_row_stride_b;
        prefetch_descriptor.rows         = prefetch_descriptor_q.rows;
        prefetch_descriptor.cols         = prefetch_descriptor_q.cols;
        prefetch_descriptor.zp           = cfg_lhs_zp;
        prefetch_descriptor.p0           = prefetch_descriptor_q.p0;
        prefetch_descriptor.q0           = prefetch_descriptor_q.q0;
        prefetch_descriptor.group        = '0;
        prefetch_descriptor.offset       = compact_offset_q;
        prefetch_descriptor.burst        = prefetch_descriptor_q.burst;
        prefetch_descriptor.use16        = cfg_use_16bits;
        prefetch_descriptor.im2col       = im2col_q;
        prefetch_descriptor.compact      = cfg_compact_q;
        prefetch_descriptor.tile_packed  = tile_packed_q;
        prefetch_descriptor.slot         = prefetch_descriptor_q.slot;

        prefetch_dma_descriptor             = '0;
        prefetch_dma_descriptor.base_addr   = prefetch_dma_descriptor_q.base_addr;
        prefetch_dma_descriptor.row_stride  = tile_packed_q ?
            (REG_WIDTH'(SIZE) << cfg_use_16bits) : cfg_lhs_row_stride_b;
        prefetch_dma_descriptor.rows        = prefetch_dma_descriptor_q.rows;
        prefetch_dma_descriptor.cols        = prefetch_dma_descriptor_q.cols;
        prefetch_dma_descriptor.zp          = cfg_lhs_zp;
        prefetch_dma_descriptor.p0          = prefetch_dma_descriptor_q.p0;
        prefetch_dma_descriptor.q0          = prefetch_dma_descriptor_q.q0;
        prefetch_dma_descriptor.group       = '0;
        prefetch_dma_descriptor.offset      = compact_offset_q;
        prefetch_dma_descriptor.burst       = prefetch_dma_descriptor_q.burst;
        prefetch_dma_descriptor.use16       = cfg_use_16bits;
        prefetch_dma_descriptor.im2col      = im2col_q;
        prefetch_dma_descriptor.compact     = cfg_compact_q;
        prefetch_dma_descriptor.tile_packed = tile_packed_q;
        prefetch_dma_descriptor.slot        = prefetch_dma_descriptor_q.slot;
    end
    logic [SLOT_BLOCKS-1:0] cache_tags_valid;
    logic [CACHE_TAG_W-1:0] fill_tag;
    logic [CACHE_SLOT_W-1:0] fill_slot;
    logic fill_pending, fill_is_prefetch, cache_hit_done;
    logic [CACHE_TAG_W-1:0] request_tag_q, prefetch_tag_q;
    logic [CACHE_TAG_W-1:0] request_lookup_q, prefetch_lookup_q;
    logic [CACHE_SLOT_W-1:0] request_lookup_slot_q, prefetch_lookup_slot_q;
    logic request_lookup_valid, prefetch_lookup_valid;
    logic request_q0_matches;
    logic request_rows_matches;
    logic request_lookup_ready;
    logic request_tag_match;

    localparam int unsigned TAG_GROUP_LO = DATA_WIDTH + 12;
    localparam int unsigned TAG_Q0_LO    = TAG_GROUP_LO + REG_WIDTH;
    localparam int unsigned TAG_P0_LO    = TAG_Q0_LO + REG_WIDTH;
    localparam int unsigned TAG_MID_LO   = TAG_P0_LO + REG_WIDTH;
    localparam int unsigned TAG_BASE_LO  = TAG_MID_LO + 4 * REG_WIDTH;

    logic [CACHE_TAG_W-1:0] req_slot_tag_comb, pf_slot_tag_comb;
    logic [CACHE_TAG_W-1:0] req_desc_tag_comb, pf_desc_tag_comb;
    assign req_slot_tag_comb = cache_tags[request_descriptor.slot];
    assign pf_slot_tag_comb  = cache_tags[prefetch_descriptor.slot];
    assign req_desc_tag_comb = descriptor_tag(request_descriptor);
    assign pf_desc_tag_comb  = descriptor_tag(prefetch_descriptor);

    logic request_tag_s0_match_q, request_tag_s1_match_q, request_tag_s2_match_q;
    logic request_tag_base_lo_match_q, request_tag_pq_lo_match_q;
    logic prefetch_tag_s0_match_q, prefetch_tag_s1_match_q, prefetch_tag_s2_match_q;
    logic prefetch_tag_base_match_q, prefetch_tag_p0_match_q, prefetch_tag_q0_match_q;
    logic init_cfg_prev_q;
    logic prefetch_desc_unchanged_q;

    always_ff @(posedge clk) begin
        request_tag_q <= req_slot_tag_comb;
        prefetch_tag_q <= pf_slot_tag_comb;
        request_lookup_q <= req_desc_tag_comb;
        prefetch_lookup_q <= pf_desc_tag_comb;
        request_lookup_slot_q <= request_descriptor.slot;
        prefetch_lookup_slot_q <= prefetch_descriptor.slot;
        init_cfg_prev_q <= init_cfg;
        prefetch_desc_unchanged_q <= !init_cfg && !prefetch_advance &&
            !(prefetch_prepare_pending && prefetch_prepare_in_range && !cache_flush);
        if (!ORDERED_JOB) begin
            request_tag_s0_match_q <=
                (req_slot_tag_comb[TAG_Q0_LO-1:0] == req_desc_tag_comb[TAG_Q0_LO-1:0]);
            request_tag_s1_match_q <=
                (req_slot_tag_comb[TAG_MID_LO +: 2*REG_WIDTH] == req_desc_tag_comb[TAG_MID_LO +: 2*REG_WIDTH]);
            request_tag_s2_match_q <=
                (req_slot_tag_comb[TAG_MID_LO + 2*REG_WIDTH +: 2*REG_WIDTH] == req_desc_tag_comb[TAG_MID_LO + 2*REG_WIDTH +: 2*REG_WIDTH]);
            request_tag_base_lo_match_q <=
                (req_slot_tag_comb[TAG_BASE_LO +: 16] == req_desc_tag_comb[TAG_BASE_LO +: 16]);
            request_tag_pq_lo_match_q <=
                (req_slot_tag_comb[TAG_P0_LO +: 16] == req_desc_tag_comb[TAG_P0_LO +: 16]) &&
                (req_slot_tag_comb[TAG_Q0_LO +: 16] == req_desc_tag_comb[TAG_Q0_LO +: 16]);
            prefetch_tag_s0_match_q <=
                (pf_slot_tag_comb[TAG_Q0_LO-1:0] == pf_desc_tag_comb[TAG_Q0_LO-1:0]);
            prefetch_tag_s1_match_q <=
                (pf_slot_tag_comb[TAG_MID_LO +: 2*REG_WIDTH] == pf_desc_tag_comb[TAG_MID_LO +: 2*REG_WIDTH]);
            prefetch_tag_s2_match_q <=
                (pf_slot_tag_comb[TAG_MID_LO + 2*REG_WIDTH +: 2*REG_WIDTH] == pf_desc_tag_comb[TAG_MID_LO + 2*REG_WIDTH +: 2*REG_WIDTH]);
            prefetch_tag_base_match_q <=
                (pf_slot_tag_comb[TAG_BASE_LO +: REG_WIDTH] == pf_desc_tag_comb[TAG_BASE_LO +: REG_WIDTH]);
            prefetch_tag_p0_match_q <=
                (pf_slot_tag_comb[TAG_P0_LO +: REG_WIDTH] == pf_desc_tag_comb[TAG_P0_LO +: REG_WIDTH]);
            prefetch_tag_q0_match_q <=
                (pf_slot_tag_comb[TAG_Q0_LO +: REG_WIDTH] == pf_desc_tag_comb[TAG_Q0_LO +: REG_WIDTH]);
        end else begin
            request_tag_s0_match_q <= 1'b1;
            request_tag_s1_match_q <= 1'b1;
            request_tag_s2_match_q <= 1'b1;
            request_tag_base_lo_match_q <= 1'b1;
            request_tag_pq_lo_match_q <= 1'b1;
            prefetch_tag_s0_match_q <= 1'b1;
            prefetch_tag_s1_match_q <= 1'b1;
            prefetch_tag_s2_match_q <= 1'b1;
            prefetch_tag_base_match_q <= 1'b1;
            prefetch_tag_p0_match_q <= 1'b1;
            prefetch_tag_q0_match_q <= 1'b1;
        end
        if (rst_n && !cache_flush && !(init_cfg &&
            (!cfg_preserve_cache || (compact_config_valid != cfg_compact_q)))) begin
            request_lookup_valid <= !(ext_dma_done && fill_pending &&
                                      fill_slot == request_descriptor.slot);
            prefetch_lookup_valid <= !(ext_dma_done && fill_pending &&
                                       fill_slot == prefetch_descriptor.slot);
        end else begin
            request_lookup_valid <= 1'b0;
            prefetch_lookup_valid <= 1'b0;
        end
    end
    logic prefetch_pending, prefetch_cfg_mismatch_q, prefetch_start;
    wire prefetch_pending_eff = prefetch_pending && !prefetch_cfg_mismatch_q;
    logic prefetch_prepare_pending, prefetch_prepare_in_range;
    logic [REG_WIDTH-1:0] prefetch_rows_left;
    logic [REG_WIDTH-1:0] prefetch_group_p0, prefetch_group_rows;
    logic [REG_WIDTH-1:0] prefetch_group_base, prefetch_group_r;
    logic [CACHE_SLOT_W-1:0] prefetch_group_slot;
    logic [REG_WIDTH-1:0] prefetch_previous_q0;
    logic [REG_WIDTH-1:0] prefetch_previous_base;

    // 在控制器保存分块请求的同一边沿保存绝对坐标，供后续命中判断与 DMA 使用。
    // 配置同拍更新时使用新基址，保持配置切换和未使能周期的坐标值一致。
    ia_address_add #(.p_width(REG_WIDTH)) u_demand_p0 (
        .i_base(request_p0), .i_step(init_cfg ? cfg_p0_base : p0_base_q),
        .o_address(demand_p0_nxt)
    );
    ia_address_add #(.p_width(REG_WIDTH)) u_demand_q0 (
        .i_base(request_q0), .i_step(init_cfg ? cfg_q0_base : q0_base_q),
        .o_address(demand_q0_nxt)
    );

    // 物理槽号与控制器的分块槽号共用接收边沿，配置同拍更新时使用新映射。
    always_comb begin
        demand_slot_mask_next = cache_slot_mask;
        demand_slot_base_next = cache_slot_base_q;
        if (init_cfg) begin
            demand_slot_mask_next = incoming_slot_mask;
            demand_slot_base_next = CACHE_SLOT_W'(cfg_cache_slot_base) & incoming_slot_mask;
        end
    end
    assign demand_slot_next = (request_slot + demand_slot_base_next) & demand_slot_mask_next;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) demand_slot_q <= '0;
        else demand_slot_q <= demand_slot_next;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            demand_p0_q <= '0;
            demand_q0_q <= '0;
        end else begin
            demand_p0_q <= demand_p0_nxt;
            demand_q0_q <= demand_q0_nxt;
        end
    end

     logic [CACHE_SLOT_W-1:0] request_slot_sum;

    // 完整槽号模加独立完成，后续掩码与查询比较共用同一结果。
    assign request_slot_sum = request_slot + cache_slot_base_q;
    ia_address_add #(.p_width(REG_WIDTH)) u_request_p0 (
        .i_base(request_p0), .i_step(p0_base_q), .o_address(request_p0_absolute)
    );
    ia_address_add #(.p_width(REG_WIDTH)) u_request_q0 (
        .i_base(request_q0), .i_step(q0_base_q), .o_address(request_q0_absolute)
    );

    always_comb begin
        demand_descriptor.base_addr = tl_base_addr;
        demand_descriptor.row_stride = tl_row_stride;
        demand_descriptor.rows = tl_rows_to_read[ROW_CNT_W-1:0];
        demand_descriptor.cols = tl_valid_cols;
        demand_descriptor.zp = tl_lhs_zp;
        demand_descriptor.p0 = demand_p0_q;
        demand_descriptor.q0 = demand_q0_q;
        demand_descriptor.group = tl_group;
        demand_descriptor.offset = compact_offset_q;
        demand_descriptor.burst = tl_burst_len_m1;
        demand_descriptor.use16 = tl_use_16bits;
        demand_descriptor.im2col = im2col_q;
        demand_descriptor.compact = cfg_compact_q;
        demand_descriptor.tile_packed = tile_packed_q;
        demand_descriptor.slot = demand_slot_q;
        request_descriptor = demand_descriptor;
        request_descriptor.base_addr = request_base_addr;
        request_descriptor.row_stride = tile_packed_q ?
            (REG_WIDTH'(SIZE) << cfg_use_16bits) : cfg_lhs_row_stride_b;
        request_descriptor.rows = request_rows[ROW_CNT_W-1:0];
        request_descriptor.cols = request_cols;
        request_descriptor.zp = cfg_lhs_zp;
        request_descriptor.p0 = request_p0_absolute;
        request_descriptor.q0 = request_q0_absolute;
        request_descriptor.group = request_group;
        request_descriptor.burst = request_burst_len_m1;
        request_descriptor.use16 = cfg_use_16bits;
        request_descriptor.slot = request_slot_sum & cache_slot_mask;
        dma_descriptor = prefetch_start ? prefetch_dma_descriptor : demand_descriptor;
    end

    logic ordered_p_match;
    logic [1:0] ordered_update_match;
    if (ORDERED_JOB) begin : g_ordered_coordinate
        ia_ordered_coordinate #(.p_width(REG_WIDTH), .p_low_width(LOG2_SIZE)) u_coordinate (
            .i_update(init_cfg), .i_p_base(p0_base_q), .i_q_base(q0_base_q),
            .i_p_next_base(cfg_p0_base), .i_q_next_base(cfg_q0_base),
            .i_p_offset(request_p0), .i_q_offset(request_q0),
            .i_p_target(request_lookup_q[CACHE_TAG_W-1 -: (REG_WIDTH-LOG2_SIZE)]),
            .o_p_match(ordered_p_match), .o_update_match(ordered_update_match)
        );
    end

    // 有序任务并行比较坐标高位与行数，低位进位和首个高位等式共同完成。
    if (ORDERED_JOB) begin : g_ordered_request_match
        logic request_p0_equal_o_equal;
        logic request_q0_equal_o_equal;

        assign request_p0_equal_o_equal = ordered_p_match;
        assign request_q0_equal_o_equal = request_q0_matches;
        logic request_rows_match;
        logic request_slot_match;
        logic request_filter_ready;

        // 行数与槽位先完成比较，坐标等式在末级合并。
        assign request_rows_match = request_rows_matches;
        assign request_slot_match = (request_lookup_slot_q == request_descriptor.slot);
        assign request_filter_ready = request_lookup_valid && request_rows_match && request_slot_match;
        assign request_lookup_ready = request_filter_ready && request_p0_equal_o_equal && request_q0_equal_o_equal;
    end else begin : g_generic_request_match
        // 控制器未更新任何请求状态且上一拍无 init_cfg 时，当前描述符与上一拍锁存的标签完全一致。
        assign request_lookup_ready = request_lookup_valid && !init_cfg_prev_q && ctrl_request_unchanged;
    end

    logic prefetch_tag_match;
    if (ORDERED_JOB) begin : g_ordered_tag_match
        assign request_tag_match  = (request_tag_q == request_lookup_q);
        assign prefetch_tag_match = (prefetch_tag_q == prefetch_lookup_q);
    end else begin : g_split_tag_match
        // 静态字段在寄存边沿前完成预比较，边沿后仅比较 base_addr/p0/q0 三个 32 位动态字段。
        assign request_tag_match = request_tag_s0_match_q &&
            request_tag_s1_match_q && request_tag_s2_match_q &&
            request_tag_base_lo_match_q && request_tag_pq_lo_match_q &&
            (request_tag_q[TAG_BASE_LO + 16 +: (REG_WIDTH-16)] == request_lookup_q[TAG_BASE_LO + 16 +: (REG_WIDTH-16)]) &&
            (request_tag_q[TAG_P0_LO + 16 +: (REG_WIDTH-16)]   == request_lookup_q[TAG_P0_LO + 16 +: (REG_WIDTH-16)]) &&
            (request_tag_q[TAG_Q0_LO + 16 +: (REG_WIDTH-16)]   == request_lookup_q[TAG_Q0_LO + 16 +: (REG_WIDTH-16)]);
        assign prefetch_tag_match = prefetch_tag_s0_match_q &&
            prefetch_tag_s1_match_q && prefetch_tag_s2_match_q &&
            prefetch_tag_base_match_q && prefetch_tag_p0_match_q && prefetch_tag_q0_match_q;
    end
    wire prefetch_lookup_ready = prefetch_lookup_valid &&
        (prefetch_lookup_slot_q == prefetch_descriptor.slot) &&
        prefetch_desc_unchanged_q;
    logic request_cache_eligible;
    assign request_cache_eligible = preserve_cache_q &&
        cache_tags_valid[request_descriptor.slot] && request_tag_match;
    logic demand_lookup_match;
    if (ORDERED_JOB) begin : g_saved_demand_lookup
        logic demand_lookup_match_q;
        logic [1:0] demand_coordinate_same;
        // 两组坐标共用请求偏移量，配置接收仅选择最终分块匹配结果。
        assign demand_coordinate_same = ordered_update_match;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) demand_lookup_match_q <= 1'b0;
            else demand_lookup_match_q <=
                (request_descriptor.slot == demand_slot_next) && (&demand_coordinate_same);
        end
        assign demand_lookup_match = demand_lookup_match_q;
    end else begin : g_current_demand_lookup
        // demand_descriptor 在同一时钟沿无条件锁存 request_descriptor，仅在 init_cfg 同拍需核对新配置。
        logic demand_lookup_match_q;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) demand_lookup_match_q <= 1'b0;
            else demand_lookup_match_q <= !init_cfg || (
                (request_descriptor.slot == demand_slot_next) &&
                (cfg_p0_base == p0_base_q) && (cfg_q0_base == q0_base_q) &&
                (compact_config_offset == compact_offset_q) &&
                (cfg_im2col == im2col_q) &&
                (compact_config_valid == cfg_compact_q) &&
                (cfg_tile_packed == tile_packed_q));
        end
        assign demand_lookup_match = demand_lookup_match_q;
    end
    logic demand_hit_allowed;
    // 请求启动资格与标记比较并行计算，命中结果只归并已经完成的条件。
    assign demand_hit_allowed = tl_start && preserve_cache_q && request_lookup_valid &&
        demand_lookup_match && !cache_flush && !init_cfg;
    wire cache_hit_event = demand_hit_allowed &&
        cache_tags_valid[request_lookup_slot_q] && request_tag_match;
    logic coord_next_in_group, coord_next_group_valid, coord_context_change;
    logic [15:0] coord_config_generation;
    logic [31:0] coord_final_p0, coord_final_q0, coord_final_rows, coord_final_cols, coord_final_group;
    logic [CACHE_SLOT_W-1:0] coord_final_slot;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) coord_config_generation <= '0;
        else if (init_cfg || cache_flush) coord_config_generation <= coord_config_generation + 1'b1;
    end
    // 提前准备同组下一块或下一组首块；正式描述仍须核对坐标与配置。
    ia_candidate_hint #(.p_size(SIZE), .p_slot_width(CACHE_SLOT_W)) u_coord_candidate (
        .clk(clk), .rst_n(rst_n),
        .i_cancel(init_cfg || cache_flush || cache_hit_event || i_coord_abort),
        .i_context_change(coord_context_change),
        .i_offer(ext_dma_start && !prefetch_start), .i_next_in_group(coord_next_in_group),
        .i_next_group_valid(coord_next_group_valid),
        .i_next_group_p0(32'(coord_next_group_p0 + p0_base_q)),
        .i_next_group_q0(32'((coord_next_l1 << LOG2_SIZE) + q0_base_q)),
        .i_im2col(ext_dma_im2col), .i_config_id(coord_config_generation),
        .i_current_p0(32'(dma_descriptor.p0)), .i_current_q0(32'(dma_descriptor.q0)),
        .o_hint_valid(o_coord_hint_valid), .i_hint_ready(i_coord_hint_ready),
        .i_hint_ready_early(i_coord_hint_ready_early),
        .o_hint_id(o_coord_hint_id), .o_hint_config_id(o_coord_hint_config),
        .o_hint_p0(o_coord_hint_p0), .o_hint_q0(o_coord_hint_q0),
        .i_actual_valid(tl_start && !cache_hit_event), .i_actual_im2col(demand_descriptor.im2col),
        .i_actual_config_id(coord_config_generation), .i_actual_p0(32'(demand_descriptor.p0)),
        .i_actual_q0(32'(demand_descriptor.q0)), .i_actual_rows(32'(demand_descriptor.rows)),
        .i_actual_cols(32'(SIZE)), .i_actual_group(32'(demand_descriptor.group)),
        .i_actual_slot(demand_descriptor.slot), .o_final_valid(o_coord_final_valid),
        .i_final_ready(i_coord_final_ready), .o_final_id(o_coord_final_id),
        .o_final_config_id(o_coord_final_config), .o_final_p0(coord_final_p0),
        .o_final_q0(coord_final_q0), .o_final_rows(coord_final_rows), .o_final_cols(coord_final_cols),
        .o_final_group(coord_final_group), .o_final_slot(coord_final_slot),
        .o_cancel_all(o_coord_cancel_all), .o_cancel_valid(o_coord_cancel_valid),
        .o_cancel_id(o_coord_cancel_id), .o_cancel_config_id(o_coord_cancel_config)
    );
    assign o_coord_final_fields = {coord_final_p0, coord_final_q0, coord_final_rows,
        coord_final_cols, coord_final_group, 32'(coord_final_slot)};
    wire prefetch_cached = prefetch_lookup_ready && cache_tags_valid[prefetch_descriptor.slot] &&
        prefetch_tag_match;
    wire prefetch_inflight = (fill_pending && fill_is_prefetch) || prefetch_start;
    wire prefetch_done = ext_dma_done && fill_pending && fill_is_prefetch;
    wire dma_available = !fill_pending && !ext_dma_busy && !tl_start && !prefetch_start;
    wire prefetch_request = prefetch_pending_eff && prefetch_lookup_ready && !prefetch_cached && dma_available &&
        !ctrl_load_req && !cache_hit_done && !init_cfg && !cache_flush;
    wire prefetch_issue = prefetch_request && request_permission;
    wire prefetch_advance = prefetch_pending_eff &&
        (prefetch_done || (!prefetch_inflight && prefetch_cached && !init_cfg && !cache_flush));

    // 缓存资格和请求条件先独立计算，查询就绪仅进入请求与授予的末级组合。
    logic request_without_lookup, request_with_lookup;
    logic grant_without_lookup, grant_with_lookup;
    logic prefetch_grant_enabled;
    assign request_without_lookup = prefetch_enable_q ?
        prefetch_request :
        ((ctrl_load_req && !ctrl_request_valid) || prefetch_start);
    assign request_with_lookup = prefetch_enable_q ?
        (ctrl_request_valid && !request_cache_eligible && dma_available && !init_cfg && !cache_flush) :
        ctrl_load_req;
    assign prefetch_grant_enabled = ctrl_load_req && !tl_busy && !init_cfg && !cache_flush;
    assign grant_without_lookup = !ctrl_request_valid &&
        (prefetch_enable_q ? prefetch_grant_enabled : request_permission);
    assign grant_with_lookup = prefetch_enable_q ?
        (prefetch_grant_enabled && (request_cache_eligible || (dma_available && request_permission))) :
        request_permission;
    assign request_offer = request_without_lookup || (request_lookup_ready && request_with_lookup) ||
        (prefetch_enable_q && ext_dma_start);
    if (p_register_dma_request) begin : g_registered_dma_request
        // 预留有效位跨越仲裁边界；配置切换和缓存清除撤销尚未提交的预留。
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) load_ia_req_int <= 1'b0;
            else if (init_cfg || cache_flush) load_ia_req_int <= 1'b0;
            else load_ia_req_int <= request_offer;
        end
        assign request_permission = load_ia_granted && load_ia_req_int;
    end else begin : g_direct_dma_request
        assign load_ia_req_int = request_offer;
        assign request_permission = load_ia_granted;
    end
    assign ctrl_load_granted = grant_without_lookup || (request_lookup_ready && grant_with_lookup);
    assign prefetch_idle = !prefetch_prepare_pending && !prefetch_pending_eff && !prefetch_inflight;

    // A following command may consume the prefetched K group or reuse its
    // predecessor. Any other source/slot mapping cancels unissued requests.
    // Issued reads finish with their captured descriptor before job reconfiguration.
    logic [4:0][REG_WIDTH-1:0] context_left, context_right;
    logic [4:0] context_equal;
    assign context_left = {cfg_p0_base, k, ia_reuse_num, cfg_q0_base, cfg_q0_base};
    assign context_right = {prefetch_group_p0, prefetch_group_rows, prefetch_group_r,
        prefetch_descriptor.q0, prefetch_previous_q0};
    for (genvar value = 0; value < 5; value++) begin : g_prefetch_context
        assign context_equal[value] = (context_left[value] == context_right[value]);
    end
    logic [CACHE_SLOT_W-1:0] context_current_slot, context_advanced_slot;
    logic context_current_slot_match, context_advanced_slot_match;
    // 保留当前组和进入下一组分别形成完整物理槽号，坐标关系最后选择比较结果。
    assign context_current_slot = CACHE_SLOT_W'(cfg_cache_slot_base) & incoming_slot_mask;
    assign context_advanced_slot = (CACHE_SLOT_W'(cfg_cache_slot_base) +
        CACHE_SLOT_W'(ia_reuse_num)) & incoming_slot_mask;
    assign context_current_slot_match = context_current_slot == prefetch_group_slot;
    assign context_advanced_slot_match = context_advanced_slot == prefetch_group_slot;
    wire prefetch_cur_base_match = (lhs_base == prefetch_group_base);
    wire prefetch_prev_base_match = (lhs_base == prefetch_previous_base);
    wire prefetch_q0_branch_match =
        (context_equal[1] && context_current_slot_match && (ORDERED_JOB || prefetch_cur_base_match)) ||
        (context_equal[0] && context_advanced_slot_match && (ORDERED_JOB || prefetch_prev_base_match));
    wire prefetch_core_matches = cfg_prefetch_enable && cfg_preserve_cache &&
        (&context_equal[4:2]) && prefetch_q0_branch_match;
    wire prefetch_extra_cfg_match =
        ((cfg_tile_packed ? (REG_WIDTH'(SIZE) << use_16bits) : lhs_row_stride_b) ==
         prefetch_descriptor.row_stride) &&
        (cfg_tile_packed == prefetch_descriptor.tile_packed) &&
        (lhs_zp == prefetch_descriptor.zp) &&
        (use_16bits == prefetch_descriptor.use16) &&
        (cfg_im2col == prefetch_descriptor.im2col) &&
        (compact_config_valid == prefetch_descriptor.compact) &&
        (compact_config_offset == prefetch_descriptor.offset) &&
        (incoming_cache_blocks == cache_blocks_q) &&
        (cfg_global_reduction == global_reduction_q);
    logic [REG_WIDTH-1:0] next_q0;
    assign next_q0 = q0_base_q + REG_WIDTH'(SIZE);
    logic prefetch_next_in_range;
    assign prefetch_next_in_range = (next_q0 > q0_base_q) && (next_q0 < global_reduction_q);
    wire [REG_WIDTH-1:0] next_beats =
        (((tile_packed_q ? REG_WIDTH'(SIZE) : next_cols) << cfg_use_16bits) +
         REG_WIDTH'(BYTE_PER_BEAT - 1)) >> LOG2_BYTE_PER_BEAT;
    // 全局归约数为零时保持零步长，其余配置复用已经保存的分块数量。
    wire [REG_WIDTH-1:0] packed_prefetch_k_tiles =
        global_reduction_nonzero_q ? packed_k_tiles_q : '0;
    wire [REG_WIDTH-1:0] prefetch_next_k_bytes = REG_WIDTH'(SIZE) <<
        ((tile_packed_q ? LOG2_SIZE : 0) + (cfg_use_16bits ? 1 : 0));

    logic [REG_WIDTH-1:0] prefetch_advanced_base, prefetch_first_base;
    logic [REG_WIDTH-1:0] prefetch_row_step;
    assign prefetch_row_step = prefetch_descriptor.tile_packed ?
         (packed_prefetch_k_tiles << (2*LOG2_SIZE + (prefetch_descriptor.use16 ? 1 : 0))) :
         (prefetch_descriptor.row_stride << LOG2_SIZE);
    ia_address_add #(.p_width(REG_WIDTH)) u_prefetch_base_advance (
        .i_base(prefetch_descriptor.base_addr), .i_step(prefetch_row_step),
        .o_address(prefetch_advanced_base)
    );
    ia_address_add #(.p_width(REG_WIDTH)) u_prefetch_first_base (
        .i_base(cfg_lhs_base), .i_step(prefetch_next_k_bytes), .o_address(prefetch_first_base)
    );

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prefetch_pending <= 1'b0;
            prefetch_cfg_mismatch_q <= 1'b0;
            prefetch_prepare_pending <= 1'b0;
            prefetch_prepare_in_range <= 1'b0;
            prefetch_start <= 1'b0;
            prefetch_descriptor_q <= '0;
            prefetch_dma_descriptor_q <= '0;
            prefetch_rows_left <= '0;
            prefetch_group_p0 <= '0;
            prefetch_group_rows <= '0;
            prefetch_group_base <= '0;
            prefetch_group_r <= '0;
            prefetch_group_slot <= '0;
            prefetch_previous_q0 <= REG_WIDTH'(0) - REG_WIDTH'(SIZE);
            prefetch_previous_base <= '0;
        end else begin
            // 启动事件先保存为准备状态，地址和描述符在下一拍统一接收。
            prefetch_prepare_pending <= cache_l1_start && prefetch_enable_q &&
                !prefetch_pending_eff && !prefetch_inflight && !prefetch_prepare_pending;
            prefetch_prepare_in_range <= prefetch_next_in_range;
            prefetch_start <= prefetch_issue;
            if (prefetch_issue) prefetch_dma_descriptor_q <= prefetch_descriptor_q;
            if (prefetch_advance) begin
                if (prefetch_rows_left <= REG_WIDTH'(SIZE)) prefetch_pending <= 1'b0;
                else begin
                    prefetch_rows_left <= prefetch_rows_left - REG_WIDTH'(SIZE);
                    prefetch_descriptor_q.base_addr <= prefetch_advanced_base;
                    prefetch_descriptor_q.p0 <= prefetch_descriptor_q.p0 + REG_WIDTH'(SIZE);
                    prefetch_descriptor_q.rows <= (prefetch_rows_left >= REG_WIDTH'(2 * SIZE)) ?
                        ROW_CNT_W'(SIZE) : ROW_CNT_W'(prefetch_rows_left - REG_WIDTH'(SIZE));
                    prefetch_descriptor_q.slot <= (prefetch_descriptor_q.slot + CACHE_SLOT_W'(1)) & cache_slot_mask;
                end
            end
            if (prefetch_prepare_pending && prefetch_prepare_in_range && !init_cfg && !cache_flush) begin
                prefetch_pending <= 1'b1;
                prefetch_rows_left <= cfg_k;
                prefetch_group_p0 <= p0_base_q;
                prefetch_group_rows <= cfg_k;
                prefetch_group_base <= prefetch_first_base;
                prefetch_group_r <= cfg_ia_reuse_num;
                prefetch_group_slot <= (cache_slot_base_q + CACHE_SLOT_W'(cfg_ia_reuse_num)) & cache_slot_mask;
                prefetch_descriptor_q.base_addr <= prefetch_first_base;
                prefetch_descriptor_q.rows <= cfg_k >= REG_WIDTH'(SIZE) ? ROW_CNT_W'(SIZE) : cfg_k[ROW_CNT_W-1:0];
                prefetch_descriptor_q.cols <= next_cols;
                prefetch_descriptor_q.p0 <= p0_base_q;
                prefetch_descriptor_q.q0 <= next_q0;
                // 同一边沿保存当前列坐标及其前一分块坐标，重配置时直接比较。
                prefetch_previous_q0 <= q0_base_q;
                prefetch_previous_base <= cfg_lhs_base;
                prefetch_descriptor_q.burst <= 8'(next_beats - REG_WIDTH'(1));
                prefetch_descriptor_q.slot <= (cache_slot_base_q + CACHE_SLOT_W'(cfg_ia_reuse_num)) & cache_slot_mask;
            end
            if (init_cfg || cache_flush) begin
                prefetch_prepare_pending <= 1'b0;
                prefetch_prepare_in_range <= 1'b0;
            end
            if (prefetch_cfg_mismatch_q) begin
                prefetch_pending <= 1'b0;
                prefetch_cfg_mismatch_q <= 1'b0;
            end
            if (cache_flush || (init_cfg && !prefetch_core_matches)) begin
                prefetch_pending <= 1'b0;
                prefetch_cfg_mismatch_q <= 1'b0;
            end else if (init_cfg && !ORDERED_JOB) begin
                prefetch_cfg_mismatch_q <= !prefetch_extra_cfg_match;
            end
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fill_tag <= '0;
            fill_slot <= '0;
            fill_pending <= 1'b0;
            fill_is_prefetch <= 1'b0;
            cache_hit_done <= 1'b0;
        end else begin
            cache_hit_done <= cache_hit_event;
            if (cache_flush || (init_cfg &&
                (!cfg_preserve_cache || (compact_config_valid != cfg_compact_q)))) begin
                fill_pending <= 1'b0;
                cache_hit_done <= 1'b0;
            end else begin
                if (ext_dma_done && fill_pending) begin
                    fill_pending <= 1'b0;
                end
                if (ext_dma_start) begin
                    fill_tag <= descriptor_tag(dma_descriptor);
                    fill_slot <= dma_descriptor.slot;
                    fill_pending <= 1'b1;
                    fill_is_prefetch <= prefetch_start;
                end
            end
        end
    end

    for (genvar slot_index = 0; slot_index < SLOT_BLOCKS; slot_index++) begin : g_cache_valid
        logic demand_slot_selected, prefetch_slot_selected;
        logic invalidate_slot;
        // 两个已保存槽号先独立解码，启动条件只参与当前槽的最终写使能。
        assign demand_slot_selected = demand_descriptor.slot == CACHE_SLOT_W'(slot_index);
        assign prefetch_slot_selected = prefetch_dma_descriptor.slot == CACHE_SLOT_W'(slot_index);
        assign invalidate_slot = prefetch_start ? prefetch_slot_selected :
            (tl_start && !cache_hit_event && demand_slot_selected);
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n)
                cache_tags_valid[slot_index] <= 1'b0;
            else if (cache_flush || (init_cfg &&
                     (!cfg_preserve_cache || (compact_config_valid != cfg_compact_q))))
                cache_tags_valid[slot_index] <= 1'b0;
            else begin
                if (ext_dma_done && fill_pending && fill_slot == CACHE_SLOT_W'(slot_index))
                    cache_tags_valid[slot_index] <= 1'b1;
                if (invalidate_slot)
                    cache_tags_valid[slot_index] <= 1'b0;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst_n && !cache_flush &&
            !(init_cfg && (!cfg_preserve_cache || (compact_config_valid != cfg_compact_q))) &&
            ext_dma_done && fill_pending)
            cache_tags[fill_slot] <= fill_tag;
    end

    assign ext_dma_start            = (tl_start && !cache_hit_event) || prefetch_start;
    assign ext_dma_im2col           = dma_descriptor.im2col;
    assign ext_dma_p0               = dma_descriptor.p0;
    assign ext_dma_q0               = dma_descriptor.q0;
    assign ext_dma_group            = dma_descriptor.group;
    assign ext_dma_base_addr        = dma_descriptor.base_addr;
    assign ext_dma_row_stride       = dma_descriptor.row_stride;
    assign ext_dma_rows_to_read     = REG_WIDTH'(dma_descriptor.rows);
    assign ext_dma_burst_len_m1      = dma_descriptor.burst;
    assign ext_dma_slot_id          = dma_descriptor.slot;
    assign ext_dma_use_16bits       = dma_descriptor.use16;
    assign ext_dma_lhs_zp           = dma_descriptor.zp;

`ifdef NPU_SIM_ASSERT
    initial forever @(posedge clk) if (rst_n) begin
        if (ext_dma_start)
            assert (!fill_pending && !ext_dma_busy)
                else $fatal(1, "IA DMA descriptors overlap");
        if (prefetch_inflight && init_cfg)
            assert (cfg_preserve_cache && (compact_config_valid == cfg_compact_q) &&
                    (compact_config_offset == compact_offset_q))
                else $fatal(1, "IA job reconfiguration must wait for prefetch_idle");
        if (cache_flush)
            assert (prefetch_idle) else $fatal(1, "IA flush must wait for prefetch_idle");
    end
`endif

    // =======================================================================
    // ia_loader_ctrl 例化
    // =======================================================================
    ia_loader_ctrl #(
        .DATA_WIDTH  (DATA_WIDTH),
        .SIZE        (SIZE),
        .BUS_WIDTH   (BUS_WIDTH),
        .REG_WIDTH   (REG_WIDTH),
        .COUNT_WIDTH (COUNT_WIDTH),
        .CACHE_BLOCKS(CACHE_BLOCKS),
        .COMPACT_S8(COMPACT_S8),
        .PS_FRAME_COUNT(PS_FRAME_COUNT),
        .p_precomputed_packed_tiles(1'b1),
        .p_precomputed_frame_rows(1'b1),
        .p_precomputed_slot_mask(1'b1),
        .p_indexed_slot_rows(1'b1),
        .p_parallel_request_match(ORDERED_JOB)
    ) u_ctrl (
        .clk  (clk),
        .rst_n(rst_n),

        .cfg_valid           (ctrl_init_start),
        .cfg_compact         (cfg_compact_q),
        .cfg_cache_blocks    (cache_blocks_q),
        .cfg_slot_mask(cache_slot_mask),
        .cfg_k               (cfg_k),
        .cfg_n               (cfg_n),
        .cfg_use_16bits      (cfg_use_16bits),
        .cfg_tile_packed     (tile_packed_q),
        .cfg_packed_reduction(global_reduction_q),
        .cfg_packed_k_tiles  (ctrl_i_packed_k_tiles),
        .cfg_bias_by_row_mode(cfg_bias_by_row_mode),
        .cfg_lhs_base        (cfg_lhs_base),
        .cfg_lhs_row_stride_b(cfg_lhs_row_stride_b),
        .cfg_lhs_zp          (cfg_lhs_zp),
        .cfg_ia_reuse_num    (cfg_ia_reuse_num),
        .cfg_w_reuse_num     (cfg_w_reuse_num),

        .horizontal_tile_num     (horizontal_tile_num),
        .vertical_tile_num       (vertical_tile_num),
        .l2_group_num            (l2_group_num),
        .l1_per_l2               (l1_per_l2),
        .ia_reuse_num_act        (ia_reuse_num_act),
        .output_col_tile_num     (output_col_tile_num),
        .w_groups_total          (w_groups_total),
        .w_group_last_width      (w_group_last_width),
        .rsp_beats_per_row_normal(rsp_beats_per_row_normal),
        .rsp_beats_per_row_last  (rsp_beats_per_row_last),
        .rsp_rows_last_tile      (rsp_rows_last_tile),
        .cfg_frame_rows_last      (frame_last_rows_q),

        .init_start     (ctrl_init_start),
        .load_ia_req    (ctrl_load_req),
        .load_ia_granted(ctrl_load_granted),
        .send_ia_trigger(send_ia_trigger),
        .ia_data_valid  (ia_data_valid),
        .ps_frame_rows  (ps_frame_rows),
        .ps_frame_id    (ps_frame_id),
        .ps_frame_init  (ps_frame_init),
        .ps_frame_final (ps_frame_final),
        .ia_sending_done(ia_sending_done),
        .bias_sleep     (bias_sleep),
        .bias_switch    (bias_switch),
        .bias_last_loop (bias_last_loop),
        .all_done       (ctrl_all_done),

        .tl_start       (tl_start),
        .tl_base_addr   (tl_base_addr),
        .tl_p0          (unused_tl_p0),
        .tl_q0          (unused_tl_q0),
        .tl_group       (tl_group),
        .tl_row_stride  (tl_row_stride),
        .tl_rows_to_read(tl_rows_to_read),
        .tl_valid_cols  (tl_valid_cols),
        .tl_burst_len_m1(tl_burst_len_m1),
        .tl_slot_id     (),
        .tl_use_16bits  (tl_use_16bits),
        .tl_lhs_zp      (tl_lhs_zp),
        .tl_busy        (tl_busy),
        .tl_tile_done   (tl_tile_done),
        .request_valid(ctrl_request_valid),
        .o_coord_next_group_p0(coord_next_group_p0), .o_coord_next_l1(coord_next_l1),
        .request_base_addr(request_base_addr),
        .request_unchanged(ctrl_request_unchanged),
        .request_p0(request_p0), .request_q0(request_q0), .request_group(request_group),
        .request_q0_base(q0_base_q[REG_WIDTH-1:LOG2_SIZE]),
        .request_q0_target(request_lookup_q[$clog2(SIZE + 1) +: REG_WIDTH-LOG2_SIZE]),
        .request_q0_matches(request_q0_matches),
        .request_rows_target(request_lookup_q[$clog2(SIZE+1)-1:0]),
        .request_rows_matches(request_rows_matches),
        .request_rows(request_rows), .request_cols(request_cols),
        .request_burst_len_m1(request_burst_len_m1), .request_slot(request_slot),
        .coord_next_in_group(coord_next_in_group), .coord_next_group_valid(coord_next_group_valid),
        .coord_context_change(coord_context_change),

        .cache_l1_start     (cache_l1_start),
        .cache_l1_slot_start(cache_l1_slot_start),
        .cache_l1_slot_end  (cache_l1_slot_end),
        .cache_l1_is_init   (cache_l1_is_init),
        .cache_l1_calc_done (cache_l1_calc_done),
        .cache_slot_rows    (cache_slot_rows),
        .cache_row_index(cache_row_index), .cache_row_value(cache_row_value),
        .cache_tile_done    (cache_tile_done),
        .cache_l1_done      (cache_l1_done)
    );

    assign ia_output_pending = cache_l1_calc_done;

    // Stage the L1 launch command between ctrl and cache_mgr.  The command is
    // not throughput-critical (one pulse per L1 group), and this breaks a long
    // blk_valid/send_ready -> diagonalizer start path at high cache counts.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cache_l1_start_q      <= 1'b0;
            cache_l1_slot_start_q <= '0;
            cache_l1_slot_end_q   <= '0;
            cache_l1_is_init_q    <= 1'b0;
            cache_l1_calc_done_q  <= 1'b0;
        end else begin
            cache_l1_start_q <= cache_l1_start;
            if (cache_l1_start) begin
                cache_l1_slot_start_q <= (cache_l1_slot_start + cache_slot_base_q) & cache_slot_mask;
                cache_l1_slot_end_q   <= (cache_l1_slot_end + cache_slot_base_q) & cache_slot_mask;
                cache_l1_is_init_q    <= cache_l1_is_init;
                cache_l1_calc_done_q  <= cache_l1_calc_done;
            end
        end
    end

    // =======================================================================
    // DMA 接入：通过 npu_top 的共享 AXI block_dma 写入本地 cache
    // =======================================================================
    localparam int p_column_values = 1 << LOG2_SIZE;
    localparam int p_valid_mask_width = p_column_values + DMA_LANES - 1;
    localparam int p_element_width = $clog2(p_valid_mask_width);
    logic [p_valid_mask_width-1:0] active_column_mask;


    if (REG_WIDTH >= p_element_width) begin : g_column_mask
        // 描述符接收时保存所有可到达列的有效位，写入周期直接选择对应列。
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                for (int col = 0; col < p_valid_mask_width; col++)
                    active_column_mask[col] <= REG_WIDTH'(col) < REG_WIDTH'(SIZE);
            end else if (ext_dma_start) begin
                for (int col = 0; col < p_valid_mask_width; col++)
                    active_column_mask[col] <= dma_descriptor.cols == '0 ?
                        REG_WIDTH'(col) < REG_WIDTH'(SIZE) : REG_WIDTH'(col) < dma_descriptor.cols;
            end
        end
    end else begin : g_narrow_column_mask
        logic [REG_WIDTH-1:0] active_valid_cols;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                active_valid_cols <= REG_WIDTH'(SIZE);
            end else if (ext_dma_start) begin
                active_valid_cols <= (dma_descriptor.cols == '0) ? REG_WIDTH'(SIZE) : dma_descriptor.cols;
            end
        end
        assign active_column_mask = '0;
    end

    // Every read, including im2col, returns through the ordinary shared DMA
    // matrix-block interface. DMA owns input fetching, padding and correction.
    assign tl_busy = tl_start || cache_hit_done ||
        (prefetch_enable_q ? (fill_pending && !fill_is_prefetch) :
                            (ext_dma_busy || fill_pending || prefetch_start));
    assign tl_tile_done = (ext_dma_done && !fill_is_prefetch) || cache_hit_done;
    assign tl_wr_slot       = ext_dma_wr_slot;
    assign tl_wr_row        = ext_dma_wr_row;
    assign tl_wr_col_base   = ext_dma_wr_col_base;

    generate
        for (genvar dma_i = 0; dma_i < DMA_LANES; dma_i++) begin : gen_ext_wr
            localparam int unsigned DMA_I = dma_i;
            logic elem_in_tile, elem_valid;
            if (REG_WIDTH >= p_element_width) begin : g_direct_column
                logic [p_column_values-1:0] lane_valid_columns;

                // 通道偏移选择固定的位区间，动态索引只包含原始写入列。
                assign lane_valid_columns = active_column_mask[DMA_I+:p_column_values];
                assign elem_valid = lane_valid_columns[ext_dma_wr_col_base];
                if (DMA_I < SIZE) begin : g_in_tile
                    assign elem_in_tile = REG_WIDTH'(ext_dma_wr_col_base) < REG_WIDTH'(SIZE-DMA_I);
                end else begin : g_outside_tile
                    assign elem_in_tile = 1'b0;
                end
            end else begin : g_wrapped_column
                wire [REG_WIDTH-1:0] elem_col =
                    REG_WIDTH'(ext_dma_wr_col_base) + REG_WIDTH'(DMA_I);
                assign elem_in_tile = elem_col < REG_WIDTH'(SIZE);
                assign elem_valid = elem_col < g_narrow_column_mask.active_valid_cols;
            end
            assign tl_wr_data[dma_i] = elem_valid ? ext_dma_wr_data[dma_i] : '0;
            assign tl_wr_raw_byte[dma_i] = ext_dma_wr_data[dma_i][7:0];
            assign tl_wr_elem_valid[dma_i] = elem_valid;
            assign tl_wr_valid[dma_i] = ext_dma_wr_valid[dma_i] && elem_in_tile;
        end
    endgenerate

    // =======================================================================
    // 缓存管理子模块例化
    // 紧凑模式仅接受 -127 到 128 的偏移，读出重建使用九位有符号偏移。
    // =======================================================================
    ia_loader_cache_mgr #(
        .DATA_WIDTH  (DATA_WIDTH),
        .SIZE        (SIZE),
        .BUS_WIDTH   (BUS_WIDTH),
        .DMA_LANES   (DMA_LANES),
        .REG_WIDTH   (REG_WIDTH),
        .CACHE_BLOCKS(CACHE_BLOCKS),
        .COMPACT_S8(COMPACT_S8),
        .RAM_WORD_ADDR_WIDTH(RAM_WORD_ADDR_WIDTH),
        .p_compact_offset_width((DATA_WIDTH == 16) ? 9 : DATA_WIDTH),
        .p_dma_source_layout(p_dma_source_layout),
        .p_shared_write_stage(p_shared_write_stage),
        .p_zero_masked_write_data(p_zero_masked_write_data),
        .p_precomputed_slot_mask(1'b1),
        .p_indexed_slot_rows(1'b1)
    ) u_cache_mgr (
        .clk  (clk),
        .rst_n(rst_n),

        .compact_mode (cfg_compact_q),
        .compact_offset(compact_offset_q),
        .cfg_cache_blocks(cache_blocks_q),
        .cfg_slot_mask(cache_slot_mask),
        .slot_base(cache_slot_base_q),
        .ram_port_wr_en, .ram_port_wr_addr, .ram_port_wr_data, .ram_port_wr_mask,
        .ram_shared_wr_data,
        .ram_port_rd_en, .ram_port_rd_addr, .ram_port_rd_data,

        // ---- 写入端（来自 tile_loader）----
        .wr_slot      (tl_wr_slot),
        .wr_row       (tl_wr_row),
        .wr_col_base  (tl_wr_col_base),
        .wr_data      (tl_wr_data),
        .wr_valid     (tl_wr_valid),

        // ---- L1组发送控制（来自 ctrl）----
        .l1_start     (cache_l1_start_q),
        .l1_slot_start(cache_l1_slot_start_q),
        .l1_slot_end  (cache_l1_slot_end_q),
        .l1_is_init   (cache_l1_is_init_q),
        .l1_calc_done (cache_l1_calc_done_q),
        .slot_rows    (cache_slot_rows),
        .row_table_index(cache_row_index), .row_table_value(cache_row_value),
        .tile_done    (cache_tile_done),
        .l1_done      (cache_l1_done),
        .ia_tile_start(ia_tile_start),

        // ---- 输出到脉动阵列 ----
        .ia_out         (ia_out),
        .ia_row_valid   (ia_row_valid),
        .ia_is_init_data(ia_is_init_data),
        .ia_calc_done   (ia_calc_done)
    );

endmodule

// ---- Folded from rtl/npu/loaders/ia/ia_loader_helpers.sv ----
// Consolidated single-caller domain helper modules (8 modules).

// --- ia_ordered_coordinate_equal.sv ---
// 比较坐标加法结果的高位，结果保留 p_width 位。
module ia_ordered_coordinate_equal #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4
) (
    input wire [p_width-1:0] i_a /* 待比较坐标加法的第一个操作数 */,
    input wire [p_width-1:0] i_b /* 待比较坐标加法的第二个操作数 */,
    input wire [p_width-p_low_width-1:0] i_target /* 坐标和去掉低位后的目标值 */,
    output wire o_equal /* 坐标和的高位与目标值相同 */
);
    logic [p_width-1:0] coord_sum;
    assign coord_sum = i_a + i_b;
    assign o_equal = (coord_sum[p_width-1:p_low_width] == i_target);
endmodule

// --- ia_ordered_coordinate_same.sv ---
// 比较两个共用偏移量的坐标和去掉低位后是否相同。
module ia_ordered_coordinate_same #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4,
    parameter bit p_preserve_increment_groups = 1'b1 // 保留参数接口兼容
) (
    input wire [p_width-1:0] i_base_a /* 第一组坐标的基值 */,
    input wire [p_width-1:0] i_base_b /* 第二组坐标的基值 */,
    input wire [p_width-1:0] i_offset /* 两组坐标共用的偏移量 */,
    output wire o_equal /* 两个坐标和去掉低位后相同 */
);
    logic [p_width-1:0] sum_a, sum_b;
    assign sum_a = i_base_a + i_offset;
    assign sum_b = i_base_b + i_offset;
    assign o_equal = (sum_a[p_width-1:p_low_width] == sum_b[p_width-1:p_low_width]);
endmodule

// --- ia_ordered_coordinate_update.sv ---
// 比较配置接收前后的分块坐标。
module ia_ordered_coordinate_update #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4,
    parameter bit p_preserve_increment_groups = 1'b1 // 保留参数接口兼容
) (
    input wire i_update, // 本周期接收新的坐标基值。
    input wire [p_width-1:0] i_base, // 当前保存的坐标基值。
    input wire [p_width-1:0] i_next_base, // 配置提供的新坐标基值。
    input wire [p_width-1:0] i_offset, // 两个坐标共同使用的请求偏移量。
    output wire o_equal // 接收配置前后的坐标属于同一个分块。
);
    logic update_equal;

    ia_ordered_coordinate_same #(
        .p_width(p_width), .p_low_width(p_low_width),
        .p_preserve_increment_groups(p_preserve_increment_groups)
    ) u_updated_coordinate (
        .i_base_a(i_base), .i_base_b(i_next_base), .i_offset(i_offset),
        .o_equal(update_equal)
    );

    assign o_equal = !i_update || update_equal;
endmodule

// --- ia_burst_decrement.sv ---
// 将矩阵块每行拍数转换为八位突发长度减一字段。
module ia_burst_decrement #(
    parameter int unsigned p_width = 32
) (
    input wire [p_width-1:0] i_beats, // 当前行需要传输的数据拍数。
    output wire [7:0] o_length // 八位突发拍数减一字段。
);
    assign o_length = 8'(i_beats - p_width'(1));
endmodule

// --- ia_data_ready_select.sv ---
// 并行合并控制状态与发送活动，输出当周期可接受分组就绪条件的发送许可。
module ia_data_ready_select (
    input wire i_eligible, // 下一控制状态允许输入分组发送
    input wire i_clear_output, // 空闲或初始化状态清除输入发送状态
    input wire i_output_active, // 当前输入分组正在输出
    input wire i_send_trigger, // 本周期启动输入分组发送
    input wire i_current_valid, // 当前保存的输入数据有效标志
    input wire i_output_done, // 当前输入分组输出完成
    output wire o_data_valid // 下一周期控制状态及输出活动允许提供输入数据
);
    logic output_active_after;

    always_comb begin
        output_active_after = i_output_active;
        if (i_clear_output) begin
            output_active_after = 1'b0;
        end else if (i_send_trigger && i_current_valid) begin
            output_active_after = 1'b1;
        end else if (i_output_done) begin
            output_active_after = 1'b0;
        end
    end
    assign o_data_valid = i_eligible && !output_active_after;
endmodule

// --- ia_completion_select.sv ---
// 根据当周期装载完成和分组退休事件选择已并行计算的发送资格。
module ia_completion_select (
    input wire [1:0] i_events, // 高位为当前分组退休事件，低位为矩阵块装载完成事件
    input wire [3:0][1:0] i_ready, // 四种事件组合下的数据有效和分组发送就绪条件
    output wire [1:0] o_ready // 选定的数据有效标志和分组发送就绪标志
);
    assign o_ready = i_ready[i_events];
endmodule

// --- ia_ordered_coordinate.sv ---
module ia_ordered_coordinate #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4
) (
    input wire i_update,
    input wire [p_width-1:0] i_p_base, i_q_base,
    input wire [p_width-1:0] i_p_next_base, i_q_next_base,
    input wire [p_width-1:0] i_p_offset, i_q_offset,
    input wire [p_width-p_low_width-1:0] i_p_target,
    output wire o_p_match,
    output wire [1:0] o_update_match
);
    ia_ordered_coordinate_equal #(.p_width(p_width), .p_low_width(p_low_width)) u_p_match (
        .i_a(i_p_offset), .i_b(i_p_base), .i_target(i_p_target), .o_equal(o_p_match)
    );
    ia_ordered_coordinate_update #(.p_width(p_width), .p_low_width(p_low_width)) u_p_update (
        .i_update(i_update), .i_base(i_p_base), .i_next_base(i_p_next_base),
        .i_offset(i_p_offset), .o_equal(o_update_match[0])
    );
    ia_ordered_coordinate_update #(
        .p_width(p_width), .p_low_width(p_low_width), .p_preserve_increment_groups(1'b0)
    ) u_q_update (
        .i_update(i_update), .i_base(i_q_base), .i_next_base(i_q_next_base),
        .i_offset(i_q_offset), .o_equal(o_update_match[1])
    );
endmodule


// --- ia_address_add.sv ---
// 地址按定宽模加更新。
module ia_address_add #(
    parameter int unsigned p_width = 32
) (
    input wire [p_width-1:0] i_base /* 本次地址更新的基地址 */,
    input wire [p_width-1:0] i_step /* 本次地址更新的字节步长 */,
    output wire [p_width-1:0] o_address /* 基地址加步长后的定宽模地址 */
);
    assign o_address = i_base + i_step;
endmodule

// ---- Folded from rtl/npu/loaders/ia/ia_candidate_hint.sv ----
// 为同组下一输入块提供坐标提示，并绑定正式接收的完整描述。
module ia_candidate_hint #(
    parameter integer p_size = 16,
    parameter integer p_slot_width = 5,
    parameter integer p_id_width = 16,
    parameter integer p_config_width = 16
) (
    input wire clk, // 模块工作时钟。
    input wire rst_n, // 低有效异步复位。
    input wire i_cancel, // 配置切换或中止时撤销提示。
    input wire i_context_change, // 当前加载组正在切换。
    input wire i_offer, // 当前块已启动，可为下一块提供提示。
    input wire i_next_in_group, // 当前加载组仍有下一个输入块。
    input wire i_next_group_valid, // 当前块结束后存在下一组候选。
    input wire [31:0] i_next_group_p0, // 下一组候选绝对行起点。
    input wire [31:0] i_next_group_q0, // 下一组候选绝对列起点。
    input wire i_im2col, // 当前输入块使用矩阵卷积展开路径。
    input wire [p_config_width-1:0] i_config_id, // 当前配置编号。
    input wire [31:0] i_current_p0, // 当前块绝对行起点。
    input wire [31:0] i_current_q0, // 当前块绝对列起点。
    output wire o_hint_valid, // 下一块坐标提示有效。
    input wire i_hint_ready, // 下游能够接收坐标提示。
    input wire i_hint_ready_early, // 不含全体取消条件的提前接收资格，仅用于本周期匹配。
    output wire [p_id_width-1:0] o_hint_id, // 坐标提示事务编号。
    output wire [p_config_width-1:0] o_hint_config_id, // 坐标提示配置编号。
    output wire [31:0] o_hint_p0, // 推测的下一块绝对行起点。
    output wire [31:0] o_hint_q0, // 推测的下一块绝对列起点。
    input wire i_actual_valid, // 正式描述已接收且未命中缓存。
    input wire i_actual_im2col, // 正式描述采用矩阵卷积展开路径。
    input wire [p_config_width-1:0] i_actual_config_id, // 正式描述配置编号。
    input wire [31:0] i_actual_p0, // 正式描述绝对行起点。
    input wire [31:0] i_actual_q0, // 正式描述绝对列起点。
    input wire [31:0] i_actual_rows, // 正式描述有效行数。
    input wire [31:0] i_actual_cols, // 正式描述有效列数。
    input wire [31:0] i_actual_group, // 正式描述复用组编号。
    input wire [p_slot_width-1:0] i_actual_slot, // 正式描述物理槽号。
    output wire o_final_valid, // 完整描述及其提示编号有效。
    input wire i_final_ready, // 下游能够接收完整描述。
    output wire [p_id_width-1:0] o_final_id, // 完整描述对应的提示编号。
    output wire [p_config_width-1:0] o_final_config_id, // 完整描述配置编号。
    output wire [31:0] o_final_p0, // 正式接收的行起点。
    output wire [31:0] o_final_q0, // 正式接收的列起点。
    output wire [31:0] o_final_rows, // 正式接收的有效行数。
    output wire [31:0] o_final_cols, // 正式接收的有效列数。
    output wire [31:0] o_final_group, // 正式接收的复用组编号。
    output wire [p_slot_width-1:0] o_final_slot, // 正式接收的物理槽号。
    output wire o_cancel_all, // 清除下游全部尚未使用的提示。
    output wire o_cancel_valid, // 提示被撤销或与正式描述不匹配。
    output wire [p_id_width-1:0] o_cancel_id, // 被撤销提示的事务编号。
    output wire [p_config_width-1:0] o_cancel_config_id // 被撤销提示的配置编号。
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic o_hint_valid_int;
    assign o_hint_valid = o_hint_valid_int;
    logic [p_id_width-1:0] o_hint_id_int;
    assign o_hint_id = o_hint_id_int;
    logic [p_config_width-1:0] o_hint_config_id_int;
    assign o_hint_config_id = o_hint_config_id_int;
    logic [31:0] o_hint_p0_int;
    assign o_hint_p0 = o_hint_p0_int;
    logic [31:0] o_hint_q0_int;
    assign o_hint_q0 = o_hint_q0_int;
    logic o_final_valid_int;
    assign o_final_valid = o_final_valid_int;
    logic [p_id_width-1:0] o_final_id_int;
    assign o_final_id = o_final_id_int;
    logic [p_config_width-1:0] o_final_config_id_int;
    assign o_final_config_id = o_final_config_id_int;
    logic [31:0] o_final_p0_int;
    assign o_final_p0 = o_final_p0_int;
    logic [31:0] o_final_q0_int;
    assign o_final_q0 = o_final_q0_int;
    logic [31:0] o_final_rows_int;
    assign o_final_rows = o_final_rows_int;
    logic [31:0] o_final_cols_int;
    assign o_final_cols = o_final_cols_int;
    logic [31:0] o_final_group_int;
    assign o_final_group = o_final_group_int;
    logic [p_slot_width-1:0] o_final_slot_int;
    assign o_final_slot = o_final_slot_int;
    logic o_cancel_valid_int;
    assign o_cancel_valid = o_cancel_valid_int;
    logic [p_id_width-1:0] o_cancel_id_int;
    assign o_cancel_id = o_cancel_id_int;
    logic [p_config_width-1:0] o_cancel_config_id_int;
    assign o_cancel_config_id = o_cancel_config_id_int;

    logic [p_id_width-1:0] next_id;
    logic active, group_candidate, accepted_hint, retire_actual, final_space, candidate_matches;
    logic effective_cancel, same_group_offer, next_group_offer;
    // 全体取消优先于终结；未知状态下使用实际握手信号。
    always_comb begin
        case (effective_cancel)
            1'b0, 1'b1: accepted_hint = active || (o_hint_valid_int && i_hint_ready_early);
            default: accepted_hint = active || (o_hint_valid_int && i_hint_ready);
        endcase
    end
    assign effective_cancel = i_cancel || (i_context_change && !(group_candidate && (active || o_hint_valid_int)));
    assign o_cancel_all = effective_cancel;
    assign same_group_offer = i_next_in_group && i_current_p0 <= 32'hffff_ffff - 32'(p_size);
    assign next_group_offer = !i_next_in_group && i_next_group_valid;
    assign final_space = !o_final_valid_int || i_final_ready;
    assign retire_actual = i_actual_valid && (active || o_hint_valid_int);
    assign candidate_matches = accepted_hint && i_actual_im2col && i_actual_config_id == o_hint_config_id_int &&
        i_actual_p0 == o_hint_p0_int && i_actual_q0 == o_hint_q0_int;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            next_id <= '0; active <= 1'b0; group_candidate <= 1'b0; o_hint_valid_int <= 1'b0;
            o_hint_id_int <= '0; o_hint_config_id_int <= '0; o_hint_p0_int <= '0; o_hint_q0_int <= '0;
            o_final_valid_int <= 1'b0; o_final_id_int <= '0; o_final_config_id_int <= '0;
            o_final_p0_int <= '0; o_final_q0_int <= '0; o_final_rows_int <= '0; o_final_cols_int <= '0;
            o_final_group_int <= '0; o_final_slot_int <= '0; o_cancel_valid_int <= 1'b0;
            o_cancel_id_int <= '0; o_cancel_config_id_int <= '0;
        end else begin
            o_cancel_valid_int <= 1'b0;
            // 持续保存当前提示标识，撤销时只需更新有效位。
            o_cancel_id_int <= o_hint_id_int;
            o_cancel_config_id_int <= o_hint_config_id_int;
            if (o_final_valid_int && i_final_ready) o_final_valid_int <= 1'b0;
            if (o_hint_valid_int && i_hint_ready) begin
                o_hint_valid_int <= 1'b0;
                active <= 1'b1;
            end
            if (effective_cancel) begin
                if (active || o_hint_valid_int) begin
                    o_cancel_valid_int <= 1'b1;
                end
                active <= 1'b0; o_hint_valid_int <= 1'b0; o_final_valid_int <= 1'b0;
            end else begin
                if (retire_actual) begin
                    active <= 1'b0; o_hint_valid_int <= 1'b0;
                    if (candidate_matches && final_space) begin
                        o_final_valid_int <= 1'b1; o_final_id_int <= o_hint_id_int;
                        o_final_config_id_int <= i_actual_config_id; o_final_p0_int <= i_actual_p0;
                        o_final_q0_int <= i_actual_q0; o_final_rows_int <= i_actual_rows;
                        o_final_cols_int <= i_actual_cols; o_final_group_int <= i_actual_group;
                        o_final_slot_int <= i_actual_slot;
                    end else begin
                        o_cancel_valid_int <= 1'b1;
                    end
                end
                // 新请求和旧提示完成同拍时可接替，满队列时放弃提示。
                if (i_offer && i_im2col && (same_group_offer || next_group_offer) &&
                    (!active && !o_hint_valid_int || retire_actual) &&
                    (!o_final_valid_int || i_final_ready)) begin
                    o_hint_valid_int <= 1'b1; active <= 1'b0; o_hint_id_int <= next_id;
                    next_id <= next_id + 1'b1; o_hint_config_id_int <= i_config_id;
                    group_candidate <= next_group_offer;
                    o_hint_p0_int <= next_group_offer ? i_next_group_p0 : i_current_p0 + 32'(p_size);
                    o_hint_q0_int <= next_group_offer ? i_next_group_q0 : i_current_q0;
                end
            end
        end
    end
endmodule

`default_nettype wire
