// -----------------------------------------------------------------------------
// 模块文件: npu_top.sv
// 功能说明: NPU 核心顶层（集成矩阵引擎、向量子系统、共享 64 KiB SRAM 与 DMA）
// -----------------------------------------------------------------------------
`default_nettype none

// NPU 顶层模块：矩阵/卷积算子的分块计算、量化和写回数据通路
module npu_top #(
    parameter int unsigned WEIGHT_WIDTH = 16,  // 权重数据宽度；WS 下 s8 符号扩展，IS+s16 下使用 16bit LHS
    parameter int unsigned DATA_WIDTH = 16,  // IA数据宽度
    parameter int unsigned SIZE = 16,  // 阵列大小
    parameter int unsigned BUS_WIDTH = 32,  // 总线宽度
    parameter int unsigned REG_WIDTH = 32,  // 寄存器宽度
    parameter int unsigned ADDR_WIDTH = 19,  // AXI 地址宽度
    parameter int unsigned IA_CACHE_BLOCKS = 4,  // 16 位输入分块的物理缓存容量。
    parameter int unsigned IA_COMPACT_ENABLE = 0,
    parameter int unsigned SHARED_IA_PS_ENABLE = 1,
    parameter bit p_fixed_ps_channels =
`ifdef ASIC_SYNTHESIS
        1'b0,
`elsif ASIC_SRAM
        1'b0,
`else
        1'b1,
`endif
    parameter bit PS_COMPRESS_ENABLE = 1'b0,
    parameter int unsigned PS_POOL_BYTES = 12288,
    parameter bit INT8_PROFILE = 1'b0,
    parameter int unsigned SHARED_BANK_BYTES = 2048,
    parameter int unsigned SHARED_BANK_COUNT = 0,
    parameter int unsigned SHARED_TOTAL_BYTES = SHARED_BANK_COUNT != 0 ?
        SHARED_BANK_COUNT * SHARED_BANK_BYTES :
        IA_CACHE_BLOCKS * SIZE * SIZE * DATA_WIDTH / 8 + PS_POOL_BYTES,
    parameter bit FRAME_PREFETCH_ENABLE = 1'b1,
    parameter int unsigned IM2COL_CACHE_BYTES = 8192,
    parameter int unsigned CONV_CACHE_WAYS = 2,
    parameter int unsigned CONV_LINE_BYTES = 128,
    parameter int unsigned CONV_CACHE_SETS = IM2COL_CACHE_BYTES / (CONV_CACHE_WAYS * CONV_LINE_BYTES),
    parameter int unsigned ENABLE_VECTOR_ENGINE = 1,
    parameter int unsigned VECTOR_PE_COUNT = (SIZE < 16) ? SIZE : 16,
    parameter bit ENABLE_VECTOR_S16_SPATIAL = 1'b1, // 按目标配置启用十六位空间运算。
    parameter bit S16_WINDOW_COALESCE = 1'b0, // 合并十六位窗口的分段响应。
    parameter int unsigned WINDOW_LANES = VECTOR_PE_COUNT >= 16 ? 16 : BUS_WIDTH / 8,
    parameter int unsigned DW_MAX_TAPS = 49,
    parameter int unsigned POOL_MAX_TAPS = 256,
    parameter int unsigned PS_FRAME_COUNT = SIZE,  // PS buffer 可保留的输出列 tile 数
    parameter int unsigned PS_STORAGE_ROWS = ((3*SIZE)-1)*(PS_FRAME_COUNT+1),
    parameter int unsigned OA_S16_FIFO_BANKS_MAX = 4,
    parameter int unsigned OPERAND_STREAM_BYTES = (PS_FRAME_COUNT >= 16) ? 65536 : 262144,
    parameter int unsigned DMA_MAX_BYTES = 256*(BUS_WIDTH/8),
    parameter int unsigned AXI_READ_OUTSTANDING = 4,  // AXI 读通道最多提前排队的 burst 数
    parameter int unsigned AXI_WRITE_OUTSTANDING = AXI_READ_OUTSTANDING,  // AXI 写通道最多提前排队的 burst 数
    parameter int unsigned WINDOW_OUTSTANDING = 4,
    parameter int unsigned ENABLE_IS_MODE = 1,  // 置 0 时综合裁剪 IS 转置/分组 bias 支持
    parameter int unsigned ENABLE_PER_CHANNEL = 1,  // 置 0 时综合裁剪 per-channel 量化装载路径
    parameter int unsigned OA_FIFO_BANKS_MAX = 0  // 0 表示按最大输入分组选择容量。
) (
    //==== 时钟与复位 ====
    input wire clk,   // 系统时钟
    input wire rst_n, // 异步复位，低有效

    //==== 外部控制接口 ====
    input wire cfg_operand_fetch64, // 0：16 字节扇区；1：64 字节读取范围。
    input wire cfg_lhs_tile_packed = 1'b0, // 左操作数采用分块打包存储。
    input wire cfg_rhs_tile_packed = 1'b0, // 右操作数采用分块打包存储。
    input wire cfg_conv_enable = 1'b0, // 启用卷积窗口展开。
    input wire conv_im2col_pkg::conv_cfg_t cfg_conv = '0, // 卷积的图像、卷积核及步长配置。
    input wire cfg_vector_enable = 1'b0, // 启用向量计算任务。
    input wire vector_engine_pkg::vector_engine_cfg_t cfg_vector = '0, // 向量运算及其地址配置。
    input wire calc_start,  // 计算开始信号
    input wire cfg_16bits_ia,  // 使用16位IA数据
    input wire cfg_16x8,  // TFLM 16 位激活、8 位权重、32 位偏置和 16 位输出。
    input wire cfg_dataflow_mode,  // 0: WS, 1: IS 请求的数据流模式，置位选择输入驻留。
    input wire [REG_WIDTH-1:0] cfg_ia_reuse_num,  // IA L1 组复用深度，ABI 2: 外部写入最终生效值，0 非法
    input wire [REG_WIDTH-1:0] cfg_w_reuse_num,   // W 侧复用窗口，ABI 2: 外部写入最终生效值，0 非法
    input wire [REG_WIDTH-1:0] cfg_row_groups, // 流式维度的分块组数，WS 对应输出行，IS 对应输出列。
    input wire [REG_WIDTH-1:0] cfg_row_tail_tiles, // 最后一个流式维度分组的有效分块数。
    input wire [REG_WIDTH-1:0] cfg_col_groups, // 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。
    input wire [REG_WIDTH-1:0] cfg_col_tail_tiles, // 最后一个驻留维度分组的有效分块数。
    input wire [31:0] cfg_ps_control = 32'd0, // 部分和容量及存储格式控制字段。
    input wire [31:0] cfg_shared_ia_banks = 32'd0, // 为输入激活分配的共享存储分组数。
    input wire [31:0] cfg_shared_scratch_banks = 32'd0, // 分配给跨层 Scratchpad 的顶部物理存储块数。
    input wire        i_sp_rd_en = 1'b0, // 统一 Scratchpad 128 位同步读使能。
    input wire [15:0] i_sp_rd_addr = 16'd0, // 统一 Scratchpad 128 位字读地址。
    output wire [127:0] o_sp_rd_data, // 统一 Scratchpad 同步返回的 128 位读数据。
    input wire        i_sp_wr_en = 1'b0, // 统一 Scratchpad 128 位写使能。
    input wire [15:0] i_sp_wr_addr = 16'd0, // 统一 Scratchpad 128 位字写地址。
    input wire [127:0] i_sp_wr_data = 128'd0, // 统一 Scratchpad 128 位写数据。
    input wire [15:0] i_sp_wr_mask = 16'd0, // 统一 Scratchpad 16 位逐字节写掩码。
    output wire       o_sp_wr_stall, // 统一 Scratchpad 写通道反压信号（与 PS 共享写总线冲突时拉高）。
    input wire        cfg_zo_perturb_en = 1'b0,
    input wire [1:0]  cfg_zo_vpu_mode = 2'b00,
    input wire        zo_seed_load_pulse = 1'b0,
    input wire        cfg_zo_rwh_en = 1'b0,
    input wire        cfg_zo_sr_en = 1'b0,
    input wire        cfg_zo_ema_nodecay = 1'b0,
    input wire        cfg_zo_cls_en = 1'b0,
    input wire [3:0]  cfg_zo_target_cls = 4'd0,
    input wire [3:0]  cfg_zo_num_classes = 4'd0,
    input wire [5:0]  cfg_zo_h_idx = 6'd0,
    input wire        cfg_zo_coord_en = 1'b0,
    input wire        cfg_zo_mu_sel = 1'b0,
    input wire [31:0] cfg_zo_seed = 32'h2468_ACE1,
    input wire signed [7:0]  cfg_zo_diff_i8 = 8'sd0,
    input wire signed [15:0] cfg_zo_neg_lr_q8 = 16'sd0,
    input wire        i_lbist_en = 1'b0,
    input wire        cfg_fuse_add_en = 1'b0,
    input wire [31:0] cfg_fuse_rhs_base = 32'd0,
    input wire signed [8:0]  cfg_fuse_in1_zp = 9'sd0,
    input wire signed [8:0]  cfg_fuse_in2_zp = 9'sd0,
    input wire signed [7:0]  cfg_fuse_out_zp = 8'sd0,
    input wire signed [7:0]  cfg_fuse_act_min = -8'sd128,
    input wire signed [7:0]  cfg_fuse_act_max = 8'sd127,
    input wire signed [31:0] cfg_fuse_in1_mult = 32'sd0,
    input wire signed [31:0] cfg_fuse_in2_mult = 32'sd0,
    input wire signed [31:0] cfg_fuse_out_mult = 32'sd0,
    input wire [5:0]  cfg_fuse_s0_shift = 6'd0,
    input wire [5:0]  cfg_fuse_s1_shift = 6'd0,
    input wire [5:0]  cfg_fuse_s2_shift = 6'd0,
    output wire [4:0]      zo_clz_k_out,
    output wire [31:0]     zo_l1_abs_acc,
    output wire [31:0]     o_zo_lfsr_state,
    output wire sa_ready,  // 系统就绪信号

    //==== 完成握手接口 ====
    output wire       done_valid,  // 任务完成有效信号
    input wire       done_ready,  // 任务完成接收就绪信号
    output wire [1:0] err_code,  // 完成状态码
    input wire i_s16_start_ready, // 状态寄存器允许开始新任务。
    input wire i_s16_status_valid, // 当前十六位任务的排空状态已发布。
    output wire o_s16_task_active, // 当前任务使用十六位空间运算。
    output wire o_s16_terminal, // 当前任务已结束或中止完成。
    output wire o_s16_range_event, // 当前任务发生数值范围错误。
    output wire o_s16_bus_event, // 当前任务发生总线或存储错误。
    output wire o_s16_abort_event, // 当前任务正在中止。
    output wire o_s16_dma_idle, // 共享DMA及输入缓存均已排空。
    output wire o_s16_bridge_idle, // 偏置加载与结果写回均已排空。
    output wire o_s16_internal_idle, // 共享存储、桥接器及量化流水均已排空。
    output wire o_s16_core_reset_active, // 核心局部复位有效。

    // 张量起始地址
    input wire [REG_WIDTH-1:0] lhs_base,  // A 起始地址（MULT_LHS_PTR）
    input wire [REG_WIDTH-1:0] rhs_base,  // B 起始地址（MULT_RHS_PTR），8 位数据按 N × K 行优先存储。
    input wire [REG_WIDTH-1:0] dst_base,  // C 起始地址（MULT_DST_PTR）
    input wire [REG_WIDTH-1:0] bias_base, // 32 位偏置起始地址，0 表示不使用偏置（MULT_BIAS_PTR）。

    // 量化参数和零点
    input wire signed [REG_WIDTH-1:0] lhs_zp,          // A 零点（MULT_LHS_OFFSET）
    input wire signed [REG_WIDTH-1:0] rhs_zp,          // B 零点（MULT_RHS_OFFSET）
    input wire signed [REG_WIDTH-1:0] dst_zp,          // C 零点（MULT_DST_OFFSET）
    input wire signed [REG_WIDTH-1:0] q_mult_pt,       // 逐张量量化乘数（MULT_DST_MULT）
    input wire signed [REG_WIDTH-1:0] q_shift_pt,      // 逐张量量化移位量
    // MULT_DST_SHIFT：正值表示右移位数。
    input wire                        use_per_channel, // 1：逐通道量化；0：逐张量量化。

    // 矩阵尺寸
    input wire [REG_WIDTH-1:0] k,  // IA矩阵行数
    input wire [REG_WIDTH-1:0] n,  // IA矩阵列数 = W矩阵行数
    input wire [REG_WIDTH-1:0] m,  // W矩阵列数

    // 行列步长，单位均为字节。
    input wire [REG_WIDTH-1:0] lhs_row_stride_b,  // A 行步长（MULT_LHS_COLS_OFFSET）
    input wire [REG_WIDTH-1:0] dst_row_stride_b,  // C 行步长（MULT_ROW_ADDR_OFFSET）
    input wire [REG_WIDTH-1:0] rhs_col_stride_b,  // 转置后 B 的列步长（MULT_RHS_ROW_STRIDE）

    // 激活范围
    input wire signed [REG_WIDTH-1:0] act_min,  // (MULT_ACT_MIN) 输出激活值的下限。
    input wire signed [REG_WIDTH-1:0] act_max,  // (MULT_ACT_MAX) 输出激活值的上限。

    //==== AXI4 master 接口 ====
    output wire                   m_axi_arvalid, // AXI 主接口：读地址请求有效。
    input wire                   m_axi_arready, // AXI 主接口：能够接收读地址请求。
    output wire [  REG_WIDTH-1:0] m_axi_araddr, // AXI 主接口：读事务起始字节地址。
    output wire [            7:0] m_axi_arlen, // AXI 主接口：读突发的传输拍数减一。
    output wire [            2:0] m_axi_arsize, // AXI 主接口：每拍读取字节数的二进制对数。
    output wire [            1:0] m_axi_arburst, // AXI 主接口：读事务的突发类型。
    input wire                   m_axi_rvalid, // AXI 主接口：返回的读取数据有效。
    output wire                   m_axi_rready, // AXI 主接口：能够接收读取响应。
    input wire [  BUS_WIDTH-1:0] m_axi_rdata, // AXI 主接口：读取响应的数据。
    input wire [            1:0] m_axi_rresp, // AXI 主接口：读取响应的状态编码。
    input wire                   m_axi_rlast, // AXI 主接口：当前读突发的最后一拍。

    output wire                   m_axi_awvalid, // AXI 主接口：写地址请求有效。
    input wire                   m_axi_awready, // AXI 主接口：能够接收写地址请求。
    output wire [  REG_WIDTH-1:0] m_axi_awaddr, // AXI 主接口：写事务起始字节地址。
    output wire [            7:0] m_axi_awlen, // AXI 主接口：写突发的传输拍数减一。
    output wire [            2:0] m_axi_awsize, // AXI 主接口：每拍写入字节数的二进制对数。
    output wire [            1:0] m_axi_awburst, // AXI 主接口：写事务的突发类型。
    output wire                   m_axi_wvalid, // AXI 主接口：写入数据有效。
    input wire                   m_axi_wready, // AXI 主接口：能够接收写入数据。
    output wire [  BUS_WIDTH-1:0] m_axi_wdata, // AXI 主接口：写入的数据。
    output wire [BUS_WIDTH/8-1:0] m_axi_wstrb, // AXI 主接口：各字节的写入使能。
    output wire                   m_axi_wlast, // AXI 主接口：当前写突发的最后一拍。
    input wire                   m_axi_bvalid, // AXI 主接口：写事务的完成响应有效。
    output wire                   m_axi_bready, // AXI 主接口：能够接收写完成响应。
    input wire [            1:0] m_axi_bresp // AXI 主接口：写事务完成状态编码。
);

    localparam int unsigned IA_DATA_WIDTH = INT8_PROFILE ? DATA_WIDTH :
    ((DATA_WIDTH < 16) ? 16 : DATA_WIDTH);
    localparam int unsigned KERNEL_DATA_WIDTH = INT8_PROFILE ? WEIGHT_WIDTH :
    ((WEIGHT_WIDTH < 16) ? 16 : WEIGHT_WIDTH);
    localparam bit VECTOR_ENGINE_CAPABLE = INT8_PROFILE ? 1'b0 :
    (ENABLE_VECTOR_ENGINE != 0 && (BUS_WIDTH == 32 || BUS_WIDTH == 64) && REG_WIDTH == 32 &&
    SIZE >= 2 && SIZE <= 64 && ((SIZE & (SIZE-1)) == 0) &&
    DW_MAX_TAPS >= 1 && DW_MAX_TAPS <= 255 &&
    POOL_MAX_TAPS >= 1 && POOL_MAX_TAPS <= 65535 && VECTOR_PE_COUNT >= 1 &&
    VECTOR_PE_COUNT <= SIZE && ((VECTOR_PE_COUNT & (VECTOR_PE_COUNT-1)) == 0));
    localparam int unsigned SIZE_SHIFT = $clog2(SIZE);
    localparam int unsigned BIAS_DMA_SIZE = SIZE * 4;
    localparam int unsigned SHARED_DMA_SIZE =
    (BIAS_DMA_SIZE > SIZE) ? BIAS_DMA_SIZE : SIZE;
    localparam int unsigned MATRIX_INPUT_LANES =
    WINDOW_LANES > BUS_WIDTH/8 ? WINDOW_LANES : BUS_WIDTH/8;
    localparam bit SHARED_RAM_ENABLED = PS_COMPRESS_ENABLE && SHARED_IA_PS_ENABLE != 0 &&
    SIZE == 16 && DATA_WIDTH == 16 && (BUS_WIDTH == 32 || BUS_WIDTH == 64) &&
    (SHARED_BANK_BYTES == 2048 || SHARED_BANK_BYTES == 4096 || SHARED_BANK_BYTES == 8192) &&
    SHARED_TOTAL_BYTES >= 6 * SHARED_BANK_BYTES &&
    SHARED_TOTAL_BYTES <= 9 * SHARED_BANK_BYTES &&
    SHARED_TOTAL_BYTES % SHARED_BANK_BYTES == 0;
    localparam int unsigned SHARED_PHYSICAL_BANKS = SHARED_TOTAL_BYTES / SHARED_BANK_BYTES;
    // 共享重量化并行通道数：主动 Fetch 模式下对齐 Shared PS SRAM 128-bit（4 × 32-bit）读位宽，彻底解耦 SIZE 与并行通道数
    localparam int unsigned REQUANT_COMPUTE_LANES =
    (SIZE >= 4 && (SIZE % 4) == 0) ? 4 : SIZE;
    localparam int unsigned SHARED_PHYSICAL_BANKS_WIDTH =
    ($clog2(SHARED_PHYSICAL_BANKS+1) > 0) ? $clog2(SHARED_PHYSICAL_BANKS+1) : 1;
    localparam int unsigned SHARED_MAX_IA_BANKS =
    SHARED_PHYSICAL_BANKS >= 8 ? 4 : 2;
    localparam int unsigned IA_MAX_CACHE_BLOCKS = SHARED_RAM_ENABLED ?
    SHARED_MAX_IA_BANKS * SHARED_BANK_BYTES / (SIZE * SIZE * IA_DATA_WIDTH / 8) : IA_CACHE_BLOCKS;
    localparam int unsigned SHARED_IA_ADDR_WIDTH =
    ($clog2(SHARED_TOTAL_BYTES / 16) > 0) ? $clog2(SHARED_TOTAL_BYTES / 16) : 1;
    localparam int unsigned SHARED_PS_ADDR_WIDTH =
    SHARED_RAM_ENABLED ? SHARED_IA_ADDR_WIDTH :
    (($clog2(PS_POOL_BYTES / 64) > 0) ? $clog2(PS_POOL_BYTES / 64) : 1);
    localparam int unsigned SHARED_PS_DIRECTORY_ROWS = 1024;
    localparam int unsigned VECTOR_SHARED_IA_BANKS =
    DW_MAX_TAPS * SIZE <= SHARED_BANK_BYTES ? 1 :
    DW_MAX_TAPS * SIZE <= 2 * SHARED_BANK_BYTES ? 2 : 4;
    localparam bit FRAME_EXEC_ENABLED = PS_COMPRESS_ENABLE && (SIZE == 16);
    localparam int unsigned PS_FRAME_ID_W = (PS_FRAME_COUNT > 1) ? $clog2(PS_FRAME_COUNT) : 1;
    localparam int unsigned IA_SLOT_BLOCKS =
    ((IA_COMPACT_ENABLE != 0) && (IA_DATA_WIDTH == 16))
    ? 2 * IA_MAX_CACHE_BLOCKS : IA_MAX_CACHE_BLOCKS;
    localparam int unsigned IA_CACHE_SLOT_W = (IA_SLOT_BLOCKS <= 1) ? 1 : $clog2(IA_SLOT_BLOCKS);

    // 矩阵引擎与输出流水线共享的缓冲容量参数
    localparam int unsigned IA_REUSE_NUM_MAX =
    (IA_SLOT_BLOCKS < 2) ? 1 : (IA_SLOT_BLOCKS / 2);
    localparam int unsigned DIM_COUNT_WIDTH =
    (ADDR_WIDTH <= SIZE_SHIFT) ? 1 :
    (((ADDR_WIDTH - SIZE_SHIFT + 1) > REG_WIDTH) ? REG_WIDTH :
    (ADDR_WIDTH - SIZE_SHIFT + 1));
    localparam int unsigned OA_INITIAL_IA_REUSE =
    (IA_CACHE_BLOCKS < 2) ? 1 : (IA_CACHE_BLOCKS / 2);
    localparam int unsigned OA_LEGACY_BANKS_RAW = PS_FRAME_COUNT * OA_INITIAL_IA_REUSE;
    localparam int unsigned OA_LEGACY_BANK_LIMIT =
    (ENABLE_IS_MODE == 0 && ENABLE_PER_CHANNEL == 0) ? 16 : 32;
    localparam int unsigned OA_REQUIRED_BANKS = SHARED_RAM_ENABLED ? IA_REUSE_NUM_MAX : 1;
    localparam int unsigned OA_FIFO_BANKS_RAW =
    (OA_LEGACY_BANKS_RAW < OA_REQUIRED_BANKS) ? OA_REQUIRED_BANKS : OA_LEGACY_BANKS_RAW;
    localparam int unsigned OA_AUTO_BANK_LIMIT =
    (OA_LEGACY_BANK_LIMIT < OA_REQUIRED_BANKS) ? OA_REQUIRED_BANKS : OA_LEGACY_BANK_LIMIT;
    localparam int unsigned OA_BANK_LIMIT =
    (OA_FIFO_BANKS_MAX == 0) ? OA_AUTO_BANK_LIMIT : OA_FIFO_BANKS_MAX;
    localparam int unsigned OUT_RING_MAX_PS_ROWS = (p_fixed_ps_channels && SHARED_RAM_ENABLED) ?
    ((SHARED_BANK_BYTES >= 8192) ? (SHARED_BANK_BYTES / 64) : (4 * (SHARED_BANK_BYTES / 64))) : 64;
    localparam int unsigned OUT_RING_TARGET_ROWS = IA_REUSE_NUM_MAX * SIZE;
    localparam int unsigned OUT_RING_ROWS = (p_fixed_ps_channels && SHARED_RAM_ENABLED) ?
    ((OUT_RING_TARGET_ROWS <= OUT_RING_MAX_PS_ROWS) ?
        ((OUT_RING_TARGET_ROWS >= 64) ? OUT_RING_TARGET_ROWS : 64) :
        OUT_RING_MAX_PS_ROWS) : 64;
    localparam int unsigned OUT_RING_BANKS = (OUT_RING_ROWS / SIZE > 0) ? (OUT_RING_ROWS / SIZE) : 1;
    localparam int unsigned OA_FIFO_BANKS_UNCAPPED =
    (OA_FIFO_BANKS_RAW <= OA_BANK_LIMIT) ? OA_FIFO_BANKS_RAW : OA_BANK_LIMIT;
    localparam int unsigned OA_FIFO_BANKS =
    (OA_FIFO_BANKS_UNCAPPED <= OUT_RING_BANKS) ? OA_FIFO_BANKS_UNCAPPED : OUT_RING_BANKS;
    localparam int unsigned OA_S16_FIFO_BANKS =
    (OA_S16_FIFO_BANKS_MAX == 0 || OA_FIFO_BANKS <= OA_S16_FIFO_BANKS_MAX) ?
    OA_FIFO_BANKS : OA_S16_FIFO_BANKS_MAX;
    localparam int unsigned OA_S8_RESERVE_WIDTH = $clog2(OA_FIFO_BANKS + 1);
    localparam int unsigned OA_S16_RESERVE_WIDTH = $clog2(OA_S16_FIFO_BANKS + 1);

    typedef enum logic [1:0] {AB_IDLE, AB_DRAIN, AB_RESET, AB_DONE} abort_t;
    abort_t abort_state;

    // 中止资格与状态转换同时保存，按四大功能域复制 4 个独立触发器以降低全局布线扇出（周期严格等价）。
    logic abort_pending_ram_q;
    logic abort_pending_out_q;
    logic abort_pending_mat_q;
    logic abort_pending_dma_q;
    logic core_rst_n;
    logic [1:0] abort_error_code;
    logic [31:0] conv_range_base [4];
    logic [32:0] conv_range_end [4];
    logic task_fault;
    logic load_ia_granted;
    logic task_accept_ready;
    logic task_accept_conditions;

    // 任务接收后保持卷积配置；AXI-Lite 接口在任务执行期间禁止修改配置。
    logic run_conv;
    logic run_vector;
    logic vector_rejected;
    logic run_lhs_tile_packed;
    logic run_rhs_tile_packed;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin run_lhs_tile_packed <= 0; run_rhs_tile_packed <= 0; end
        else if (calc_start && sa_ready) begin
            run_lhs_tile_packed <= cfg_lhs_tile_packed;
            run_rhs_tile_packed <= cfg_rhs_tile_packed;
        end
    end
    logic [31:0] ps_control_q;
    logic vector_engine_ready;
    logic vector_engine_done;
    logic vector_start_fire;
    logic vector_start_raw, task_accept_ready_raw;
    logic s16_spatial_request, s16_spatial_allowed, s16_drain_busy, s16_any;
    logic vector_shared_store_o_idle;
    logic vce_oa_flush;
    logic vce_oa_idle;
    assign vce_oa_flush = run_vector && vector_engine_done;
    logic vector_shared_store_o_ps_idle;
    logic vector_shared_store_o_error;
    logic [1:0] vector_engine_error;
    logic normal_done_valid;
    logic task_completion_pending;
    logic task_completion_accept;
    logic [1:0] normal_err_code;
    logic vector_dma_cfg_valid;
    logic vector_dma_conv_enable;
    logic vector_dma_range_enable;
    assign s16_spatial_request = (cfg_zo_vpu_mode == 2'b00) && cfg_vector.vector_s16 &&
        (cfg_vector.op == vector_engine_pkg::DW_S8 || cfg_vector.op == vector_engine_pkg::AVGPOOL_S8 ||
         cfg_vector.op == vector_engine_pkg::MAXPOOL_S8);
    logic [31:0] zo_lfsr_state;
    logic zo_lfsr_step_kernel, zo_lfsr_step_vpu;
    zo_lfsr u_zo_lfsr (
        .clk          (clk),
        .rst_n        (rst_n),
        .i_lbist_en   (i_lbist_en),
        .i_zo_lfsr_en (zo_lfsr_step_kernel | zo_lfsr_step_vpu),
        .i_seed_load  (zo_seed_load_pulse),
        .i_seed_in    (cfg_zo_seed),
        .o_lfsr       (zo_lfsr_state)
    );
    assign o_zo_lfsr_state = zo_lfsr_state;
    localparam bit S16_SPATIAL_ALLOWED = ENABLE_VECTOR_S16_SPATIAL && VECTOR_ENGINE_CAPABLE &&
        SHARED_RAM_ENABLED && (SIZE == 16) && (VECTOR_PE_COUNT == 8) &&
        (BUS_WIDTH == 64) && (WINDOW_LANES == 8) &&
        (SHARED_PHYSICAL_BANKS >= 6) && (SHARED_PHYSICAL_BANKS <= 9);
    s16_spatial_qualification #(.p_enabled(ENABLE_VECTOR_S16_SPATIAL), .p_vector_capable(VECTOR_ENGINE_CAPABLE),
        .p_shared_capable(SHARED_RAM_ENABLED), .p_tile(SIZE), .p_pe_count(VECTOR_PE_COUNT),
        .p_bus_width(BUS_WIDTH), .p_window_lanes(WINDOW_LANES), .p_shared_banks(SHARED_PHYSICAL_BANKS))
        u_s16_spatial_qualification (.o_allowed(s16_spatial_allowed));
    assign sa_ready = task_accept_ready_raw && i_s16_start_ready;
    assign vector_start_fire = vector_start_raw && i_s16_start_ready && (!s16_spatial_request || s16_spatial_allowed);

`ifdef NPU_SIM_ASSERT
    initial begin : check_im2col_capacity
        if (IM2COL_CACHE_BYTES < 512 || IM2COL_CACHE_BYTES > 65536 ||
            (IM2COL_CACHE_BYTES & (IM2COL_CACHE_BYTES - 1)) != 0)
            $fatal(1, "IM2COL_CACHE_BYTES must be a power of two from 512 to 65536");
    end
`endif

    conv_im2col_pkg::conv_cfg_t vector_dma_conv_cfg;

    logic [31:0] vector_dma_range_base [4];
    logic [31:0] selected_range_base [4];
    logic [32:0] vector_dma_range_end [4];
    logic [32:0] selected_range_end [4];

    // 后台通道全部空闲后保存接收资格，接收新任务的边沿立即清除该状态。
    // 当前故障和中止状态继续直接禁止接收，任务字段仅在公开握手时保存。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            task_accept_ready <= 1'b0;
        end else if ((calc_start && sa_ready) || abort_state != AB_IDLE) begin
            task_accept_ready <= 1'b0;
        end else begin
            task_accept_ready <= task_accept_conditions;
        end
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            run_vector <= 1'b0;
            vector_rejected <= 1'b0;
        end else begin
            if (calc_start && sa_ready) begin
                run_vector <= cfg_vector_enable;
                vector_rejected <= cfg_vector_enable && (!VECTOR_ENGINE_CAPABLE || cfg_conv_enable ||
                    (s16_spatial_request && !s16_spatial_allowed));
            end else if (run_vector && done_valid && done_ready) begin
                run_vector <= 1'b0;
                vector_rejected <= 1'b0;
            end
        end
    end
    // 排空判断完成后保存一次完成事件，外部背压期间保持，接收后清除。
    // 子模块的完成握手与公开握手使用同一个寄存事件。
    always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
            task_completion_pending <= 1'b0;
        end else if (abort_state != AB_IDLE || task_fault || (calc_start && sa_ready)) begin
            task_completion_pending <= 1'b0;
        end else if (task_completion_pending) begin
            if (done_valid && done_ready) task_completion_pending <= 1'b0;
        end else begin
            task_completion_pending <= run_vector ?
                (vector_rejected || (vector_engine_done && vector_shared_store_o_idle && vce_oa_idle)) : normal_done_valid;
        end
    end
    assign done_valid = ((abort_state == AB_DONE) ||
                        ((abort_state == AB_IDLE) && !task_fault && task_completion_pending)) &&
                        (!s16_any || i_s16_status_valid);
    assign task_completion_accept = task_completion_pending && done_ready &&
        (abort_state == AB_IDLE) && !task_fault && (!s16_any || i_s16_status_valid);
    assign err_code = (abort_state == AB_DONE) ? abort_error_code :
                      run_vector ? (vector_rejected ? 2'b01 : vector_engine_error) : normal_err_code;
    for (genvar r = 0; r < 4; r++) begin : g_dma_ranges
        assign selected_range_base[r] = run_vector ? vector_dma_range_base[r] : conv_range_base[r];
        assign selected_range_end[r] = run_vector ? vector_dma_range_end[r] : conv_range_end[r];
    end
    conv_im2col_pkg::conv_cfg_t conv_cfg_q;

    logic conv_error;
    logic conv_busy;
    logic dma_bus_error;
    logic dma_idle;
    logic conv_cfg_ready;
    logic operand_cache_idle;
    logic ia_prefetch_idle;
    logic kernel_prefetch_idle;
    logic frame_prefetch_idle;

    assign frame_prefetch_idle = ia_prefetch_idle && kernel_prefetch_idle;

    // 图像描述符可在预取期间完成，整层完成和下一任务接收仍等待实际读取结束。
    logic conv_task_idle;

    assign conv_task_idle = !run_conv || (dma_idle && !conv_busy);

    logic arbiter_ia_granted;
    logic legacy_axi_arvalid;
    logic legacy_axi_arready;
    logic legacy_axi_rvalid;
    logic legacy_axi_rready;
    logic legacy_axi_rlast;
    logic [REG_WIDTH-1:0] legacy_axi_araddr;
    logic [BUS_WIDTH-1:0] legacy_axi_rdata;
    logic [7:0] legacy_axi_arlen;
    logic [2:0] legacy_axi_arsize;
    logic [1:0] legacy_axi_arburst;
    logic [1:0] legacy_axi_rresp;
    logic abort_pending;

    assign abort_pending = abort_pending_out_q;

    assign core_rst_n = rst_n && (abort_state != AB_RESET);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            run_conv <= 1'b0; conv_cfg_q <= '0; abort_state <= AB_IDLE;
            abort_pending_ram_q <= 1'b0;
            abort_pending_out_q <= 1'b0;
            abort_pending_mat_q <= 1'b0;
            abort_pending_dma_q <= 1'b0;
            ps_control_q <= '0;
            abort_error_code <= 2'b11;

        end else begin
            if (calc_start && sa_ready) begin
                run_conv <= cfg_conv_enable && !cfg_vector_enable;
                conv_cfg_q <= cfg_conv;
                ps_control_q <= cfg_ps_control;

            end
            case (abort_state)
                AB_IDLE: if (task_fault) begin
                    abort_state <= AB_DRAIN;
                    abort_pending_ram_q <= 1'b1;
                    abort_pending_out_q <= 1'b1;
                    abort_pending_mat_q <= 1'b1;
                    abort_pending_dma_q <= 1'b1;
                    abort_error_code <= (dma_bus_error || ((run_conv || run_vector) && conv_error))
                                        ? 2'b11 : 2'b10;
                end
                AB_DRAIN: begin
                    if (dma_bus_error) abort_error_code <= 2'b11;
                    if (dma_idle && !conv_busy && operand_cache_idle && !s16_drain_busy &&
                        (!run_vector || vector_shared_store_o_idle)) abort_state <= AB_RESET;
                end
                AB_RESET: abort_state <= AB_DONE;
                AB_DONE: if (done_valid && done_ready) begin
                    abort_state <= AB_IDLE;
                    abort_pending_ram_q <= 1'b0;
                    abort_pending_out_q <= 1'b0;
                    abort_pending_mat_q <= 1'b0;
                    abort_pending_dma_q <= 1'b0;
                    run_conv <= 1'b0;
                end
                default: begin
                    abort_state <= AB_IDLE;
                    abort_pending_ram_q <= 1'b0;
                    abort_pending_out_q <= 1'b0;
                    abort_pending_mat_q <= 1'b0;
                    abort_pending_dma_q <= 1'b0;
                end
            endcase
        end
    end
    // 两个操作数加载器共用矩阵分块 DMA，其读取端管理 im2col、图像缓存和读取仲裁。
    assign load_ia_granted = arbiter_ia_granted;
    assign m_axi_arvalid = legacy_axi_arvalid;
    assign legacy_axi_arready = m_axi_arready;
    assign m_axi_araddr = legacy_axi_araddr;
    assign m_axi_arlen = legacy_axi_arlen;
    assign m_axi_arsize = legacy_axi_arsize;
    assign m_axi_arburst = legacy_axi_arburst;
    assign legacy_axi_rvalid = m_axi_rvalid;
    assign m_axi_rready = legacy_axi_rready;
    assign legacy_axi_rdata = m_axi_rdata;
    assign legacy_axi_rresp = m_axi_rresp;
    assign legacy_axi_rlast = m_axi_rlast;

    // 配置数据按阶段保存；有效位决定各阶段的接收与提交。
    logic [2:0] cfg_valid_q;
    logic cfg_commit;
    logic single_group_bypass;
    logic cfg_dataflow_mode_eff;

    assign cfg_dataflow_mode_eff = (ENABLE_IS_MODE != 0 && !cfg_16x8)
                              ? cfg_dataflow_mode : 1'b0;

    logic cache_axi_arvalid;
    logic cache_axi_arready;
    logic cache_axi_rvalid;
    logic cache_axi_rready;
    logic cache_axi_rlast;
    logic [REG_WIDTH-1:0] cache_axi_araddr;
    logic [7:0] cache_axi_arlen;
    logic [2:0] cache_axi_arsize;
    logic [1:0] cache_axi_arburst;
    logic [1:0] cache_axi_rresp;
    logic [BUS_WIDTH-1:0] cache_axi_rdata;

    //========================================
    // 内部信号定义
    //========================================

    // 权重按最大卷积核尺寸分配 IA 存储块，剩余空间至少保留四个 PS 端口。
    logic engine_o_weight_read_en;
    logic engine_o_weight_write_en;
    logic [SHARED_IA_ADDR_WIDTH-1:0] engine_o_weight_read_addr;
    logic [SHARED_IA_ADDR_WIDTH-1:0] engine_o_weight_write_addr;
    logic [127:0] engine_o_weight_write_data;
    logic [127:0] engine_i_weight_read_data;
    logic [15:0] engine_o_weight_write_mask;
    logic engine_i_weight_read_valid;
    logic engine_o_ps_read_en;
    logic engine_o_ps_write_en;
    logic [SHARED_IA_ADDR_WIDTH-1:0] engine_o_ps_read_addr;
    logic [SHARED_IA_ADDR_WIDTH-1:0] engine_o_ps_write_addr;
    logic [511:0] engine_o_ps_write_data;
    logic [511:0] engine_i_ps_read_data;
    logic engine_i_ps_read_valid;
    logic engine_i_done_ready;
    logic shared_ram_capacity_fault;

    assign engine_i_done_ready = task_completion_accept && run_vector;
    logic s16_ps_ram_active;
    logic s16_shared_req_valid, s16_shared_req_ready, s16_shared_rsp_valid, s16_shared_rsp_ready;
    logic s16_shared_rsp_error, s16_shared_flush, s16_shared_idle;
    logic [4:0] s16_shared_req_tag, s16_shared_rsp_tag;
    logic signed [63:0] s16_shared_req_acc;
    logic signed [31:0] s16_shared_req_multiplier;
    logic signed [6:0] s16_shared_req_shift;
    logic signed [15:0] s16_shared_req_min, s16_shared_req_max, s16_shared_rsp_data;
    logic s16_raw_storage_error;
    assign s16_raw_storage_error = vector_shared_store_o_error || shared_ram_capacity_fault;
`ifdef NPU_SIM_ASSERT
    // 已接收的十六位任务在共享量化流水排空前保持向量任务标志。
    assert property (@(posedge clk) disable iff (!rst_n)
        (s16_any && !s16_shared_idle) |-> run_vector);
`endif
    assign o_s16_task_active = s16_any;
    s16_status_qualification u_s16_status_qualification (
        .i_task_active(s16_any), .i_abort_idle(abort_state==AB_IDLE), .i_abort_done(abort_state==AB_DONE),
        .i_task_fault(task_fault), .i_engine_done(vector_engine_done), .i_dma_idle(dma_idle),
        .i_conv_busy(conv_busy), .i_operand_cache_idle(operand_cache_idle),
        .o_terminal(o_s16_terminal), .o_dma_idle(o_s16_dma_idle));
    assign o_s16_abort_event = s16_any && abort_pending_out_q;
    assign o_s16_internal_idle = vector_shared_store_o_idle && o_s16_bridge_idle && s16_shared_idle;
    assign o_s16_core_reset_active = !core_rst_n;

    logic [31:0] shared_ia_banks_q;
    logic shared_allocation_invalid;
    logic [1:0] ia_ram_write_en;
    logic [1:0] ia_ram_read_en;
    logic [SHARED_IA_ADDR_WIDTH-1:0] ia_ram_write_addr [0:1];
    logic [SHARED_IA_ADDR_WIDTH-1:0] ia_ram_read_addr [0:1];
    logic [127:0] ia_ram_write_data [0:1];
    logic [127:0] ia_ram_read_data [0:1];
    logic [127:0] ia_ram_shared_write_data;
    logic [15:0] ia_ram_write_mask [0:1];
    logic [3:0] ps_ram_write_en;
    logic [3:0] ps_ram_read_en;
    logic [SHARED_PS_ADDR_WIDTH-1:0] ps_ram_write_addr [0:3];
    logic [SHARED_PS_ADDR_WIDTH-1:0] ps_ram_read_addr [0:3];
    logic [127:0] ps_ram_write_data [0:3];
    logic [127:0] ps_ram_read_data [0:3];

    // 输入加载器接口
    logic load_ia_req;

    logic frame_mode_q;
    logic frame_scheduler_ready;
    logic inner_done_valid;
    logic [1:0] inner_err_code;

    // 权重加载器接口
    logic load_weight_req;
    logic load_weight_granted;

    // 偏置加载器接口
    logic load_bias_req;
    logic load_bias_granted;

    // 矩阵引擎 <-> 输出流水线直连信号
    logic signed [31:0] acc_data_out [SIZE];
    logic acc_data_valid;
    logic tile_calc_over;
    logic oa_calc_over;
    logic quant_params_valid;
    logic requant_group_ready;
    logic [31:0] exec_dst_base;
    logic exec_init_oa;
    logic exec_init_requant;
    logic [31:0] exec_k;
    logic [31:0] exec_m;
    logic signed [31:0] exec_q_mult;
    logic signed [31:0] exec_q_shift;
    logic [31:0] exec_stream_k;
    logic [31:0] exec_stream_m;
    logic [31:0] requant_group_rows;
    logic run_16x8;
    logic use_per_channel_eff;

    // 量化接口
    logic load_quant_req;
    logic load_quant_granted;

    // 输出写回接口
    logic write_oa_req;
    logic write_oa_granted;

    // 共享 DMA 客户端接口
    logic ia_dma_start;
    logic ia_dma_im2col;
    logic [REG_WIDTH-1:0] ia_dma_p0;
    logic [REG_WIDTH-1:0] ia_dma_q0;
    logic [REG_WIDTH-1:0] ia_dma_group;
    logic [REG_WIDTH-1:0] ia_dma_base_addr;
    logic [REG_WIDTH-1:0] ia_dma_row_stride;
    logic [REG_WIDTH-1:0] ia_dma_rows_to_read;
    logic [7:0] ia_dma_burst_len_m1;
    logic [IA_CACHE_SLOT_W-1:0] ia_dma_slot_id;
    logic ia_dma_use_16bits;
    logic signed [REG_WIDTH-1:0] ia_dma_lhs_zp;
    logic ia_dma_busy;
    logic ia_dma_done;
    logic [IA_CACHE_SLOT_W-1:0] ia_dma_wr_slot;
    logic [$clog2(SIZE)-1:0] ia_dma_wr_row;
    logic [$clog2(SIZE)-1:0] ia_dma_wr_col_base;
    logic signed [IA_DATA_WIDTH-1:0] ia_dma_wr_data [MATRIX_INPUT_LANES];
    logic ia_dma_wr_valid [MATRIX_INPUT_LANES];

    logic kernel_dma_start;
    logic kernel_dma_im2col;
    logic [REG_WIDTH-1:0] kernel_dma_p0;
    logic [REG_WIDTH-1:0] kernel_dma_q0;
    logic [REG_WIDTH-1:0] kernel_dma_group;
    logic [REG_WIDTH-1:0] kernel_dma_base_addr;
    logic [REG_WIDTH-1:0] kernel_dma_row_stride;
    logic [REG_WIDTH-1:0] kernel_dma_rows_to_read;
    logic [7:0] kernel_dma_burst_len_m1;
    logic kernel_dma_slot_id;
    logic kernel_dma_use_16bits;
    logic signed [REG_WIDTH-1:0] kernel_dma_lhs_zp;
    logic kernel_dma_busy;
    logic kernel_dma_done;
    logic kernel_dma_wr_slot;
    logic [$clog2(SIZE)-1:0] kernel_dma_wr_row;
    logic [$clog2(SIZE)-1:0] kernel_dma_wr_col_base;
    logic signed [KERNEL_DATA_WIDTH-1:0] kernel_dma_wr_data [MATRIX_INPUT_LANES];
    logic kernel_dma_wr_valid [MATRIX_INPUT_LANES];

    logic bias_dma_start;
    logic [REG_WIDTH-1:0] bias_dma_base_addr;
    logic [REG_WIDTH-1:0] bias_dma_rows_to_read;
    logic [7:0] bias_dma_burst_len_m1;
    logic bias_dma_done;
    logic [$clog2(BIAS_DMA_SIZE)-1:0] bias_dma_wr_row;
    logic [$clog2(BIAS_DMA_SIZE)-1:0] bias_dma_wr_col_base;
    logic signed [7:0] bias_dma_wr_data [BUS_WIDTH/8];
    logic bias_dma_wr_valid [BUS_WIDTH/8];

    logic quant_dma_start;
    logic [REG_WIDTH-1:0] quant_dma_base_addr;
    logic [7:0] quant_dma_burst_len_m1;
    logic [BUS_WIDTH-1:0] quant_dma_raw_data;
    logic quant_dma_raw_valid;

    logic oa_dma_start;
    logic [REG_WIDTH-1:0] oa_dma_base_addr;
    logic [REG_WIDTH-1:0] oa_dma_row_stride;
    logic [REG_WIDTH-1:0] oa_dma_rows_to_write;
    logic [7:0] oa_dma_burst_len_m1;
    logic [BUS_WIDTH-1:0] oa_dma_src_wdata;
    logic [BUS_WIDTH/8-1:0] oa_dma_src_wmask;
    logic oa_dma_src_wvalid;
    logic oa_dma_src_wready;
    logic oa_dma_busy;
    logic oa_dma_done;

    logic win_req_valid;
    logic win_req_ready;
    logic win_rsp_valid;
    logic win_rsp_ready;
    logic [31:0] win_req_p0;
    logic [31:0] win_req_q0;
    logic [$clog2(SIZE+1)-1:0] win_req_cols;
    logic [$clog2(SIZE)-1:0] win_rsp_col;
    logic [1:0] win_req_tag;
    logic [1:0] win_rsp_tag;
    logic signed [15:0] win_rsp_data [WINDOW_LANES];
    logic [WINDOW_LANES-1:0] win_rsp_mask;
    logic win_rsp_last;
    logic win_rsp_error;
    logic win_busy;

    logic dw_rd_req;
    logic dw_rd_granted;
    logic dw_rd_start;
    logic dw_rd_use_16bits;
    logic [31:0] dw_rd_base_addr;
    logic [31:0] dw_rd_row_stride;
    logic [31:0] dw_rd_rows_to_read;
    logic [31:0] dw_rd_valid_cols;
    logic [7:0] dw_rd_burst_len_m1;
    logic dw_rd_busy;
    logic dw_rd_done;
    logic dw_rd_error;
    logic signed [IA_DATA_WIDTH-1:0] vector_dma_data [BUS_WIDTH/8];
    logic dw_rd_valid [BUS_WIDTH/8];
    logic [$clog2(SHARED_DMA_SIZE)-1:0] dw_rd_col_base;
    logic [BUS_WIDTH-1:0] dw_rd_raw_data;
    logic dw_rd_raw_valid;
    logic        fuse_dw_rd_req;
    logic        fuse_dw_rd_start;
    logic [31:0] fuse_dw_rd_base_addr;
    logic [31:0] fuse_dw_rd_row_stride;
    logic [31:0] fuse_dw_rd_rows_to_read;
    logic [31:0] fuse_dw_rd_valid_cols;
    logic [7:0]  fuse_dw_rd_burst_len_m1;

    logic dw_wr_req;
    logic dw_wr_granted;
    logic dw_wr_start;
    logic [31:0] dw_wr_base_addr;
    logic [31:0] dw_wr_rows_to_write;
    logic [7:0] dw_wr_burst_len_m1;
    logic [BUS_WIDTH-1:0] dw_src_wdata;
    logic [BUS_WIDTH/8-1:0] dw_src_wmask;
    logic dw_src_wvalid;
    logic dw_src_wready;
    logic dw_wr_busy;
    logic dw_wr_done;
    logic dw_wr_error;

    logic dw_quant_req_valid;
    logic dw_quant_req_ready;
    logic dw_quant_req_tag;
    logic signed [31:0] dw_quant_accumulator [SIZE];
    logic signed [31:0] dw_quant_multiplier [SIZE];
    logic [5:0] dw_quant_right [SIZE];
    logic [SIZE-1:0] dw_quant_mask;
    logic signed [31:0] dw_quant_offset;
    logic signed [31:0] dw_quant_minimum;
    logic signed [31:0] dw_quant_maximum;
    logic [31:0] dw_quant_req_address;
    logic [4:0] dw_quant_req_count;
    logic dw_quant_rsp_valid;
    logic dw_quant_rsp_tag;

    // 输出流水线统一结果池 Shared PS SRAM 仲裁信号
    logic [SHARED_PS_ADDR_WIDTH-1:0] out_ring_base_addr;
    logic acc_inplace_valid;
    logic [SHARED_PS_ADDR_WIDTH-1:0] acc_inplace_addr;
    logic out_inplace_busy;
    logic out_ps_ram_rd_busy;
    logic out_ps_ram_wr_busy;
    logic [3:0] out_ps_ram_wr_en;
    logic [SHARED_PS_ADDR_WIDTH-1:0] out_ps_ram_wr_addr [0:3];
    logic [127:0] out_ps_ram_wr_data [0:3];
    logic [3:0] out_ps_ram_rd_en;
    logic [SHARED_PS_ADDR_WIDTH-1:0] out_ps_ram_rd_addr [0:3];
    logic [127:0] out_ps_ram_rd_data [0:3];
    logic               vec_scalar_en;
    logic               vec_scalar_shift_only;
    logic signed [31:0] vec_scalar_value;
    logic signed [31:0] vec_scalar_multiplier;
    logic [5:0]         vec_scalar_shift;
    logic               vec_scalar_sr_en;
    logic [7:0]         vec_scalar_sr_rand8;
    logic signed [31:0] vec_scalar_offset;
    logic signed [31:0] vec_scalar_min;
    logic signed [31:0] vec_scalar_max;
    logic signed [63:0] vec_scalar_product;
    logic signed [7:0]  vec_scalar_floor_s8;
    logic signed [7:0]  vec_scalar_shift_rounded_s8;
    logic signed [7:0]  vec_scalar_clamped_s8;
    logic               vec_add_en;
    logic               vec_add_valid;
    logic               vec_add_s16;
    logic signed [31:0] vec_add_value [REQUANT_COMPUTE_LANES];
    logic signed [31:0] vec_add_multiplier;
    logic [5:0]         vec_add_shift;
    logic signed [31:0] vec_add_offset;
    logic signed [31:0] vec_add_min;
    logic signed [31:0] vec_add_max;
    logic signed [31:0] vec_add_rounded [REQUANT_COMPUTE_LANES];
    logic signed [7:0]  vec_add_s8      [REQUANT_COMPUTE_LANES];
    logic signed [15:0] vec_add_s16_out [REQUANT_COMPUTE_LANES];

    vector_subsystem #(
        .p_vector_capable(VECTOR_ENGINE_CAPABLE),
        .p_tile(SIZE),
        .p_bus_width(BUS_WIDTH),
        .p_dma_size(SHARED_DMA_SIZE),
        .p_ia_data_width(IA_DATA_WIDTH),
        .p_pe_count(VECTOR_PE_COUNT),
        .p_add_lanes(REQUANT_COMPUTE_LANES),
        .p_window_lanes(WINDOW_LANES),
        .p_shared_storage_enable(SHARED_RAM_ENABLED),
        .p_shared_storage_addr_width(SHARED_IA_ADDR_WIDTH),
        .p_max_taps(DW_MAX_TAPS),
        .p_pool_max_taps(POOL_MAX_TAPS),
        .p_enable_s16_spatial(S16_SPATIAL_ALLOWED),
        .p_use_external_scalar_requant(1'b1)
    ) u_vector_subsystem (
        .clk(clk),
        .rst_n(rst_n),
        .core_rst_n(core_rst_n),
        .i_start(vector_start_fire),
        .i_cfg(cfg_vector),
        .i_done_ready(engine_i_done_ready),
        .i_task_done_fire(done_valid && done_ready),
        .i_s16_spatial_allowed(s16_spatial_allowed),
        .i_run_vector(run_vector),
        .i_abort_pending(abort_pending_out_q),
        .i_dma_idle(dma_idle),
        .i_dma_bus_error(dma_bus_error),
        .i_raw_storage_error(s16_raw_storage_error),
        .i_ps_store_idle(vector_shared_store_o_ps_idle),
        .i_ps_ram_active(s16_ps_ram_active),
        .o_ready(vector_engine_ready),
        .o_done_valid(vector_engine_done),
        .o_error(vector_engine_error),
        .o_s16_any(s16_any),
        .o_s16_drain_busy(s16_drain_busy),
        .o_s16_range_event(o_s16_range_event),
        .o_s16_bus_event(o_s16_bus_event),
        .o_s16_bridge_idle(o_s16_bridge_idle),
        .o_s16_quant_req_valid(s16_shared_req_valid),
        .i_s16_quant_req_ready(s16_shared_req_ready),
        .o_s16_quant_req_tag(s16_shared_req_tag),
        .o_s16_quant_req_acc(s16_shared_req_acc),
        .o_s16_quant_req_multiplier(s16_shared_req_multiplier),
        .o_s16_quant_req_shift(s16_shared_req_shift),
        .o_s16_quant_req_min(s16_shared_req_min),
        .o_s16_quant_req_max(s16_shared_req_max),
        .i_s16_quant_rsp_valid(s16_shared_rsp_valid),
        .o_s16_quant_rsp_ready(s16_shared_rsp_ready),
        .i_s16_quant_rsp_tag(s16_shared_rsp_tag),
        .i_s16_quant_rsp_data(s16_shared_rsp_data),
        .i_s16_quant_rsp_error(s16_shared_rsp_error),
        .o_s16_quant_flush(s16_shared_flush),
        .i_s16_quant_idle(s16_shared_idle),
        .o_dw_quant_req_valid(dw_quant_req_valid),
        .i_dw_quant_req_ready(dw_quant_req_ready),
        .o_dw_quant_req_tag(dw_quant_req_tag),
        .o_dw_quant_req_accumulator(dw_quant_accumulator),
        .o_dw_quant_req_multiplier(dw_quant_multiplier),
        .o_dw_quant_req_right(dw_quant_right),
        .o_dw_quant_req_mask(dw_quant_mask),
        .o_dw_quant_req_offset(dw_quant_offset),
        .o_dw_quant_req_minimum(dw_quant_minimum),
        .o_dw_quant_req_maximum(dw_quant_maximum),
        .o_dw_quant_req_address(dw_quant_req_address),
        .o_dw_quant_req_count(dw_quant_req_count),
        .i_dw_quant_rsp_valid(dw_quant_rsp_valid),
        .i_dw_quant_rsp_tag(dw_quant_rsp_tag),
        .o_weight_read_en(engine_o_weight_read_en),
        .o_weight_read_addr(engine_o_weight_read_addr),
        .i_weight_read_valid(engine_i_weight_read_valid),
        .i_weight_read_data(engine_i_weight_read_data),
        .o_weight_write_en(engine_o_weight_write_en),
        .o_weight_write_addr(engine_o_weight_write_addr),
        .o_weight_write_data(engine_o_weight_write_data),
        .o_weight_write_mask(engine_o_weight_write_mask),
        .o_ps_read_en(engine_o_ps_read_en),
        .o_ps_read_addr(engine_o_ps_read_addr),
        .i_ps_read_valid(engine_i_ps_read_valid),
        .i_ps_read_data(engine_i_ps_read_data),
        .o_ps_write_en(engine_o_ps_write_en),
        .o_ps_write_addr(engine_o_ps_write_addr),
        .o_ps_write_data(engine_o_ps_write_data),
        .o_dma_cfg_valid(vector_dma_cfg_valid),
        .i_dma_cfg_ready(conv_cfg_ready && run_vector),
        .o_dma_conv_enable(vector_dma_conv_enable),
        .o_dma_range_enable(vector_dma_range_enable),
        .o_dma_conv_cfg(vector_dma_conv_cfg),
        .o_dma_range_base(vector_dma_range_base),
        .o_dma_range_end(vector_dma_range_end),
        .o_win_req_valid(win_req_valid),
        .i_win_req_ready(win_req_ready),
        .o_win_req_p0(win_req_p0),
        .o_win_req_q0(win_req_q0),
        .o_win_req_cols(win_req_cols),
        .o_win_req_tag(win_req_tag),
        .i_win_rsp_valid(win_rsp_valid),
        .o_win_rsp_ready(win_rsp_ready),
        .i_win_rsp_tag(win_rsp_tag),
        .i_win_rsp_col(win_rsp_col),
        .i_win_rsp_data(win_rsp_data),
        .i_win_rsp_mask(win_rsp_mask),
        .i_win_rsp_last(win_rsp_last),
        .i_win_rsp_error(win_rsp_error),
        .i_win_busy(win_busy),
        .o_dw_rd_req(dw_rd_req),
        .o_dw_rd_start(dw_rd_start),
        .i_dw_rd_granted(dw_rd_granted),
        .o_dw_rd_base_addr(dw_rd_base_addr),
        .o_dw_rd_row_stride(dw_rd_row_stride),
        .o_dw_rd_rows_to_read(dw_rd_rows_to_read),
        .o_dw_rd_valid_cols(dw_rd_valid_cols),
        .o_dw_rd_burst_len_m1(dw_rd_burst_len_m1),
        .o_dw_rd_use_16bits(dw_rd_use_16bits),
        .i_dw_rd_busy(dw_rd_busy),
        .i_dw_rd_done(dw_rd_done),
        .i_dw_rd_error(dw_rd_error),
        .i_dw_rd_data(vector_dma_data),
        .i_dw_rd_valid(dw_rd_valid),
        .i_dw_rd_col_base(dw_rd_col_base),
        .i_dw_rd_raw_data(dw_rd_raw_data),
        .i_dw_rd_raw_valid(dw_rd_raw_valid),
        .o_dw_wr_req(dw_wr_req),
        .o_dw_wr_start(dw_wr_start),
        .i_dw_wr_granted(dw_wr_granted),
        .o_dw_wr_base_addr(dw_wr_base_addr),
        .o_dw_wr_rows_to_write(dw_wr_rows_to_write),
        .o_dw_wr_burst_len_m1(dw_wr_burst_len_m1),
        .o_dw_src_wdata(dw_src_wdata),
        .o_dw_src_wmask(dw_src_wmask),
        .o_dw_src_wvalid(dw_src_wvalid),
        .i_dw_src_wready(dw_src_wready),
        .i_dw_wr_busy(dw_wr_busy),
        .i_dw_wr_done(dw_wr_done),
        .i_dw_wr_error(dw_wr_error),
        .i_zo_vpu_mode(cfg_zo_vpu_mode),
        .i_zo_seed_load(zo_seed_load_pulse),
        .i_zo_rwh_en(cfg_zo_rwh_en),
        .i_zo_sr_en(cfg_zo_sr_en),
        .i_zo_ema_nodecay(cfg_zo_ema_nodecay),
        .i_zo_cls_en(cfg_zo_cls_en),
        .i_zo_target_cls(cfg_zo_target_cls),
        .i_zo_num_classes(cfg_zo_num_classes),
        .i_zo_h_idx(cfg_zo_h_idx),
        .i_zo_diff_i8(cfg_zo_diff_i8),
        .i_zo_neg_lr_q8(cfg_zo_neg_lr_q8),
        .i_zo_lfsr_z(zo_lfsr_state[SIZE-1:0]),
        .i_zo_sr_rand8(zo_lfsr_state[7:0]),
        .o_zo_lfsr_step(zo_lfsr_step_vpu),
        .o_zo_clz_k(zo_clz_k_out),
        .o_zo_l1_abs_acc(zo_l1_abs_acc),
        .o_vec_scalar_en(vec_scalar_en),
        .o_vec_scalar_shift_only(vec_scalar_shift_only),
        .o_vec_scalar_value(vec_scalar_value),
        .o_vec_scalar_multiplier(vec_scalar_multiplier),
        .o_vec_scalar_shift(vec_scalar_shift),
        .o_vec_scalar_sr_en(vec_scalar_sr_en),
        .o_vec_scalar_sr_rand8(vec_scalar_sr_rand8),
        .o_vec_scalar_offset(vec_scalar_offset),
        .o_vec_scalar_min(vec_scalar_min),
        .o_vec_scalar_max(vec_scalar_max),
        .i_vec_scalar_product(vec_scalar_product),
        .i_vec_scalar_floor_s8(vec_scalar_floor_s8),
        .i_vec_scalar_shift_rounded_s8(vec_scalar_shift_rounded_s8),
        .i_vec_scalar_clamped_s8(vec_scalar_clamped_s8),
        .o_vec_add_en(vec_add_en),
        .o_vec_add_valid(vec_add_valid),
        .o_vec_add_s16(vec_add_s16),
        .o_vec_add_value(vec_add_value),
        .o_vec_add_multiplier(vec_add_multiplier),
        .o_vec_add_shift(vec_add_shift),
        .o_vec_add_offset(vec_add_offset),
        .o_vec_add_min(vec_add_min),
        .o_vec_add_max(vec_add_max),
        .i_vec_add_rounded(vec_add_rounded),
        .i_vec_add_s8(vec_add_s8),
        .i_vec_add_s16(vec_add_s16_out)
    );

    logic ps_capacity_fault;
    logic block_dma_arbiter_i_abort;

    npu_task_accept_qualify #(.p_vector_capable(VECTOR_ENGINE_CAPABLE)) u_task_accept (
        .i_accept_ready(task_accept_ready), .i_abort_idle(abort_state == AB_IDLE),
        .i_run_conv(run_conv), .i_run_vector(run_vector), .i_conv_error(conv_error),
        .i_fault({ps_capacity_fault, shared_ram_capacity_fault, vector_shared_store_o_error, dma_bus_error,
            frame_mode_q && inner_done_valid && (inner_err_code != 2'b00)}),
        .i_calc_start(calc_start), .i_vector_enable(cfg_vector_enable), .i_conv_enable(cfg_conv_enable),
        .o_ready(task_accept_ready_raw), .o_vector_start(vector_start_raw), .o_fault(task_fault)
    );
    // 全局中止由已保存的任务状态驱动；总线错误仍由 DMA 本地同周期阻止接收。
    assign block_dma_arbiter_i_abort = abort_pending_dma_q;
    logic controller_done_valid;
    logic [1:0] controller_err_code;
    logic operand_completion_seen;

    // 控制器保持完成状态直到接收，公开接口为每个普通任务报告一次完成。
    // 状态清除覆盖接收后的寄存尾拍，也适用于后台预取排空及外部背压。
    always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) operand_completion_seen<=1'b0;
        else if (!controller_done_valid) operand_completion_seen<=1'b0;
        else if (abort_state==AB_IDLE && done_valid && done_ready)
            operand_completion_seen<=1'b1;
    end
    logic profile_input_invalid;
    logic profile_error;
    generate
        if (INT8_PROFILE) begin : g_int8_profile_check
            assign profile_input_invalid = cfg_16bits_ia || cfg_16x8 || lhs_zp != 0 || rhs_zp != 0;
            always_ff @(posedge clk or negedge core_rst_n) begin
                if (!core_rst_n) profile_error <= 1'b0;
                else if (calc_start && !cfg_vector_enable && profile_input_invalid) profile_error <= 1'b1;
            end
        end else begin : g_no_int8_profile_check
            assign profile_input_invalid = 1'b0;
            assign profile_error = 1'b0;
        end
    endgenerate
    assign normal_done_valid = operand_cache_idle && frame_prefetch_idle && conv_task_idle &&
        ((controller_done_valid && !operand_completion_seen) || profile_error);
    assign normal_err_code = profile_error ? 2'b01 : controller_err_code;

    logic ctrl_sa_ready;

    assign task_accept_conditions = !run_vector && !vector_rejected && vector_engine_ready &&
        ctrl_sa_ready && frame_scheduler_ready && !cfg_valid_q[0] && !cfg_valid_q[1] &&
        !cfg_valid_q[2] && (abort_state == AB_IDLE) && !task_fault && operand_cache_idle &&
        frame_prefetch_idle && conv_task_idle;

    logic run_compact;
    logic block_dma_arbiter_i_ia_wide_im2col;
    logic [REG_WIDTH-1:0] ia_reuse_num_eff;
    logic is_mode;
    logic exec_dma_job_init;
    logic coord_hint_valid, coord_hint_ready, coord_final_valid, coord_final_ready;
    logic coord_hint_ready_early;
    logic coord_cancel_valid, coord_cancel_all;
    logic [15:0] coord_hint_id, coord_hint_config, coord_final_id, coord_final_config;
    logic [15:0] coord_cancel_id, coord_cancel_config;
    logic [31:0] coord_hint_p0, coord_hint_q0;
    logic [191:0] coord_final_fields;

    // Im2Col 128-bit Local-SRAM 直通读通道（外部路由端口享严格优先权）
    wire [31:0]  fe_sp_fast_bytes;
    wire         fe_sp_fast_rd_en;
    wire [15:0]  fe_sp_fast_rd_addr;
    wire         fe_sp_fast_rd_gnt;
    wire [127:0] fe_sp_fast_rd_data;

    // Raw rows use adjacent words in separate banks; each bank selects its own write data.
    assign block_dma_arbiter_i_ia_wide_im2col = run_compact ||
        (SHARED_RAM_ENABLED && SHARED_MAX_IA_BANKS >= 4 && shared_ia_banks_q >= 32'd2);

    axi_block_dma_arbiter #(
        .DMA_MAX_BYTES(DMA_MAX_BYTES),
        .DATA_WIDTH  (IA_DATA_WIDTH),
        .KERNEL_WIDTH(KERNEL_DATA_WIDTH),
        .SIZE        (SIZE),
        .DMA_SIZE    (SHARED_DMA_SIZE),
        .BUS_WIDTH   (BUS_WIDTH),
        .REG_WIDTH   (REG_WIDTH),
        .CACHE_BLOCKS(IA_SLOT_BLOCKS),
        .ENABLE_QUANT_CLIENT(ENABLE_PER_CHANNEL),
        .READ_OUTSTANDING(AXI_READ_OUTSTANDING),
        .WRITE_OUTSTANDING(AXI_WRITE_OUTSTANDING),
        .WINDOW_OUTSTANDING(WINDOW_OUTSTANDING),
        .WINDOW_LANES(WINDOW_LANES),
        .DATA_LANES(MATRIX_INPUT_LANES),
        .CONV_CACHE_SETS(CONV_CACHE_SETS),
        .CONV_CACHE_WAYS(CONV_CACHE_WAYS),
        .CONV_LINE_BYTES(CONV_LINE_BYTES),
        .p_s16_window_coalesce(S16_WINDOW_COALESCE && ENABLE_VECTOR_S16_SPATIAL &&
            VECTOR_ENGINE_CAPABLE && SHARED_RAM_ENABLED && SIZE == 16 && VECTOR_PE_COUNT == 8 &&
            BUS_WIDTH == 64 && WINDOW_LANES == 8 && SHARED_PHYSICAL_BANKS == 7),
        .p_register_bus_error(1'b1)
    ) u_block_dma_arbiter (
        .clk                     (clk),
        .rst_n                   (core_rst_n),
        .abort                   (block_dma_arbiter_i_abort),
        // 每个任务均更新 DMA 配置，矩阵与卷积使用各自的地址范围。
        .conv_cfg_valid          (run_vector ? vector_dma_cfg_valid : exec_dma_job_init),
        .conv_cfg_ready          (conv_cfg_ready),
        .conv_enable             (run_vector ? vector_dma_conv_enable : run_conv),
        .dma_range_enable        (run_vector && vector_dma_range_enable),
        .conv_cfg                (run_vector ? vector_dma_conv_cfg : conv_cfg_q),
        .conv_sched_r            (run_vector ? 32'd0 : 32'(ia_reuse_num_eff)),
        .conv_sched_groups       ((run_vector || is_mode || frame_mode_q) ? 32'd0 : 32'(cfg_col_groups)),
        .coord_hint_valid(coord_hint_valid && run_conv && !run_vector),
        .coord_hint_ready(coord_hint_ready), .coord_hint_ready_early(coord_hint_ready_early),
        .coord_hint_id(coord_hint_id), .coord_hint_config(coord_hint_config),
        .coord_hint_p0(coord_hint_p0), .coord_hint_q0(coord_hint_q0),
        .coord_final_valid(coord_final_valid && run_conv && !run_vector),
        .coord_final_ready(coord_final_ready), .coord_final_id(coord_final_id), .coord_final_config(coord_final_config),
        .coord_final_fields(coord_final_fields), .coord_cancel_valid(coord_cancel_valid),
        .coord_cancel_id(coord_cancel_id), .coord_cancel_config(coord_cancel_config), .coord_cancel_all(coord_cancel_all),
        .conv_range_base         (selected_range_base),
        .conv_range_end          (selected_range_end),
        .conv_error              (conv_error),
        .conv_busy               (conv_busy),
        .i_sp_fast_bytes         (fe_sp_fast_bytes),
        .o_sp_fast_rd_en         (fe_sp_fast_rd_en),
        .o_sp_fast_rd_addr       (fe_sp_fast_rd_addr),
        .i_sp_fast_rd_gnt        (fe_sp_fast_rd_gnt),
        .i_sp_fast_rd_data       (fe_sp_fast_rd_data),
        .win_req_valid,.win_req_ready,.win_req_p0,.win_req_q0,.win_req_cols,.win_req_tag,
        .win_rsp_valid,.win_rsp_ready,.win_rsp_tag,.win_rsp_col,.win_rsp_data,.win_rsp_mask,
        .win_rsp_last,.win_rsp_error,.win_busy,
        .dw_req((run_vector ? dw_rd_req : fuse_dw_rd_req) && !abort_pending_dma_q),
        .dw_granted(dw_rd_granted),
        .dw_start(run_vector ? dw_rd_start : fuse_dw_rd_start),
        .dw_base_addr(run_vector ? dw_rd_base_addr : fuse_dw_rd_base_addr),
        .dw_row_stride(run_vector ? dw_rd_row_stride : fuse_dw_rd_row_stride),
        .dw_rows_to_read(run_vector ? dw_rd_rows_to_read : fuse_dw_rd_rows_to_read),
        .dw_valid_cols(run_vector ? dw_rd_valid_cols : fuse_dw_rd_valid_cols),
        .dw_burst_len_m1(run_vector ? dw_rd_burst_len_m1 : fuse_dw_rd_burst_len_m1),
        .dw_use_16bits(run_vector ? dw_rd_use_16bits : 1'b0),
        .dw_busy(dw_rd_busy), .dw_done(dw_rd_done), .dw_error(dw_rd_error),
        .dw_data(vector_dma_data), .dw_valid(dw_rd_valid), .dw_col_base(dw_rd_col_base),
        .dw_raw_data(dw_rd_raw_data), .dw_raw_valid(dw_rd_raw_valid),
        .dw_wr_req(dw_wr_req && !abort_pending_dma_q), .dw_wr_granted(dw_wr_granted), .dw_wr_start(dw_wr_start),
        .dw_wr_base_addr(dw_wr_base_addr),
        .dw_wr_rows_to_write(dw_wr_rows_to_write), .dw_wr_burst_len_m1(dw_wr_burst_len_m1),
        .dw_src_wdata(dw_src_wdata), .dw_src_wmask(dw_src_wmask),
        .dw_src_wvalid(dw_src_wvalid), .dw_src_wready(dw_src_wready),
        .dw_wr_busy(dw_wr_busy), .dw_wr_done(dw_wr_done), .dw_wr_error(dw_wr_error),
        .ia_req                  (load_ia_req && !abort_pending_dma_q),
        .ia_granted              (arbiter_ia_granted),
        .ia_start                (ia_dma_start),
        .ia_im2col               (ia_dma_im2col),
        .ia_p0                   (ia_dma_p0),
        .ia_q0                   (ia_dma_q0),
        .ia_group                (ia_dma_group),
        .ia_base_addr            (ia_dma_base_addr),
        .ia_row_stride           (ia_dma_row_stride),
        .ia_rows_to_read         (ia_dma_rows_to_read),
        .ia_burst_len_m1         (ia_dma_burst_len_m1),
        .ia_slot_id              (ia_dma_slot_id),
        .ia_use_16bits           (ia_dma_use_16bits),
        .ia_lhs_zp               (ia_dma_lhs_zp[IA_DATA_WIDTH-1:0]),
        .ia_busy                 (ia_dma_busy),
        .ia_done                 (ia_dma_done),
        .ia_wr_slot              (ia_dma_wr_slot),
        .ia_wr_row               (ia_dma_wr_row),
        .ia_wr_col_base          (ia_dma_wr_col_base),
        .ia_wr_data              (ia_dma_wr_data),
        .ia_wr_valid             (ia_dma_wr_valid),
        .ia_wide_im2col          (block_dma_arbiter_i_ia_wide_im2col),
        .kernel_req              (load_weight_req && !abort_pending_dma_q),
        .kernel_granted          (load_weight_granted),
        .o_kernel_eligible       (),
        .kernel_start            (kernel_dma_start),
        .kernel_im2col           (kernel_dma_im2col),
        .kernel_p0               (kernel_dma_p0),
        .kernel_q0               (kernel_dma_q0),
        .kernel_group            (kernel_dma_group),
        .kernel_base_addr        (kernel_dma_base_addr),
        .kernel_row_stride       (kernel_dma_row_stride),
        .kernel_rows_to_read     (kernel_dma_rows_to_read),
        .kernel_burst_len_m1     (kernel_dma_burst_len_m1),
        .kernel_slot_id          (kernel_dma_slot_id),
        .kernel_use_16bits       (kernel_dma_use_16bits),
        .kernel_lhs_zp           (kernel_dma_lhs_zp[KERNEL_DATA_WIDTH-1:0]),
        .kernel_busy             (kernel_dma_busy),
        .kernel_done             (kernel_dma_done),
        .kernel_wr_slot          (kernel_dma_wr_slot),
        .kernel_wr_row           (kernel_dma_wr_row),
        .kernel_wr_col_base      (kernel_dma_wr_col_base),
        .kernel_wr_data          (kernel_dma_wr_data),
        .kernel_wr_valid         (kernel_dma_wr_valid),
        .bias_req                (load_bias_req && !abort_pending_dma_q),
        .bias_granted            (load_bias_granted),
        .bias_start              (bias_dma_start),
        .bias_base_addr          (bias_dma_base_addr),
        .bias_rows_to_read       (bias_dma_rows_to_read),
        .bias_burst_len_m1       (bias_dma_burst_len_m1),
        .bias_done               (bias_dma_done),
        .bias_wr_row             (bias_dma_wr_row),
        .bias_wr_col_base        (bias_dma_wr_col_base),
        .bias_wr_data            (bias_dma_wr_data),
        .bias_wr_valid           (bias_dma_wr_valid),
        .quant_req               (load_quant_req && !abort_pending_dma_q),
        .quant_granted           (load_quant_granted),
        .quant_start             (quant_dma_start),
        .quant_base_addr         (quant_dma_base_addr),
        .quant_burst_len_m1      (quant_dma_burst_len_m1),
        .quant_busy              (),
        .quant_done              (),
        .quant_raw_data          (quant_dma_raw_data),
        .quant_raw_valid         (quant_dma_raw_valid),
        .oa_req                  (write_oa_req && !abort_pending_dma_q),
        .oa_granted              (write_oa_granted),
        .oa_start                (oa_dma_start),
        .oa_base_addr            (oa_dma_base_addr),
        .oa_row_stride           (oa_dma_row_stride),
        .oa_rows_to_write        (oa_dma_rows_to_write),
        .oa_burst_len_m1         (oa_dma_burst_len_m1),
        // 排空期间完成已接收的写事务，并用字节掩码保护其余输出。
        .oa_src_wdata            (abort_pending_dma_q ? '0 : oa_dma_src_wdata),
        .oa_src_wmask            (abort_pending_dma_q ? '0 : oa_dma_src_wmask),
        .oa_src_wvalid           (abort_pending_dma_q || oa_dma_src_wvalid),
        .oa_src_wready           (oa_dma_src_wready),
        .oa_busy                 (oa_dma_busy),
        .oa_done                 (oa_dma_done),
        .m_axi_arvalid           (cache_axi_arvalid),
        .m_axi_arready           (cache_axi_arready),
        .m_axi_araddr            (cache_axi_araddr),
        .m_axi_arlen             (cache_axi_arlen),
        .m_axi_arsize            (cache_axi_arsize),
        .m_axi_arburst           (cache_axi_arburst),
        .m_axi_rvalid            (cache_axi_rvalid),
        .m_axi_rready            (cache_axi_rready),
        .m_axi_rdata             (cache_axi_rdata),
        .m_axi_rresp             (cache_axi_rresp),
        .m_axi_rlast             (cache_axi_rlast),
        .m_axi_awvalid           (m_axi_awvalid),
        .m_axi_awready           (m_axi_awready),
        .m_axi_awaddr            (m_axi_awaddr),
        .m_axi_awlen             (m_axi_awlen),
        .m_axi_awsize            (m_axi_awsize),
        .m_axi_awburst           (m_axi_awburst),
        .m_axi_wvalid            (m_axi_wvalid),
        .m_axi_wready            (m_axi_wready),
        .m_axi_wdata             (m_axi_wdata),
        .m_axi_wstrb             (m_axi_wstrb),
        .m_axi_wlast             (m_axi_wlast),
        .m_axi_bvalid            (m_axi_bvalid),
        .m_axi_bready            (m_axi_bready),
        .m_axi_bresp             (m_axi_bresp),
        .idle(dma_idle), .bus_error(dma_bus_error)
    );

`ifdef NPU_SIM_ASSERT
    initial forever @(posedge clk) if (core_rst_n && exec_dma_job_init) begin
        assert(conv_cfg_ready);
        assert(!ia_dma_start && !kernel_dma_start);
    end
`endif

    //========================================
    // 共享存储模块实例化
    //========================================

    generate if (SHARED_RAM_ENABLED) begin : g_shared_ia_ps
        logic ram_i_cfg_valid, ram_config_request, ram_access_en, ram_request_enable;
        logic [SHARED_PHYSICAL_BANKS_WIDTH-1:0] ram_i_cfg_ia_banks;
        logic ram_o_capacity_fault;
        logic [1:0] ram_i_ia_read_en, ram_i_ia_write_en;
        logic [SHARED_IA_ADDR_WIDTH-1:0] ram_i_ia_read_addr [2], ram_i_ia_write_addr [2];
        logic [127:0] ram_o_ia_read_data [2], ram_i_ia_write_data [2];
        logic [127:0] ram_i_ia_shared_write_data;
        logic [15:0] ram_i_ia_write_mask [2];
        logic [3:0] ram_i_ps_read_en, ram_i_ps_write_en;
        logic [SHARED_PS_ADDR_WIDTH-1:0] ram_i_ps_read_addr [4], ram_i_ps_write_addr [4];
        logic [127:0] ram_o_ps_read_data [4], ram_i_ps_write_data [4];
        logic vector_shared_store_i_cfg_valid, vector_shared_store_i_enable, vector_shared_store_i_flush;
        logic [SHARED_PHYSICAL_BANKS_WIDTH-1:0] vector_shared_store_i_cfg_ia_banks;
        logic vector_shared_store_i_weight_read_en, vector_shared_store_i_weight_write_en;
        logic [SHARED_IA_ADDR_WIDTH-1:0] vector_shared_store_i_weight_read_addr, vector_shared_store_i_weight_write_addr;
        logic [127:0] vector_shared_store_i_weight_write_data, vector_shared_store_o_weight_read_data;
        logic [15:0] vector_shared_store_i_weight_write_mask;
        logic vector_shared_store_o_weight_read_valid;
        logic vector_shared_store_i_ps_read_en, vector_shared_store_i_ps_write_en;
        logic [SHARED_IA_ADDR_WIDTH-1:0] vector_shared_store_i_ps_read_addr, vector_shared_store_i_ps_write_addr;
        logic [511:0] vector_shared_store_i_ps_write_data, vector_shared_store_o_ps_read_data;
        logic vector_shared_store_o_ps_read_valid;
        logic vector_shared_store_o_ia_read_en, vector_shared_store_o_ia_write_en;
        logic [SHARED_IA_ADDR_WIDTH-1:0] vector_shared_store_o_ia_read_addr, vector_shared_store_o_ia_write_addr;
        logic [127:0] vector_shared_store_i_ia_read_data, vector_shared_store_o_ia_write_data;
        logic [15:0] vector_shared_store_o_ia_write_mask;
        logic [3:0] vector_shared_store_o_ps_read_en, vector_shared_store_o_ps_write_en;
        logic [SHARED_IA_ADDR_WIDTH-1:0] vector_shared_store_o_ps_read_addr [4], vector_shared_store_o_ps_write_addr [4];
        logic [127:0] vector_shared_store_i_ps_read_data [4], vector_shared_store_o_ps_write_data [4];

        // 保存任务分配后配置共享存储，接收拍和配置拍均禁止物理访问。
        assign ram_config_request = core_rst_n &&
            (vector_start_fire || (cfg_commit && !shared_allocation_invalid));
        always_ff @(posedge clk or negedge core_rst_n) begin
            if (!core_rst_n) begin
                ram_i_cfg_valid <= 1'b0;
                ram_i_cfg_ia_banks <= SHARED_PHYSICAL_BANKS_WIDTH'(1);
            end else begin
                ram_i_cfg_valid <= ram_config_request;
                if (ram_config_request) begin
                    ram_i_cfg_ia_banks <= vector_start_fire ?
                        SHARED_PHYSICAL_BANKS_WIDTH'(VECTOR_SHARED_IA_BANKS) :
                        SHARED_PHYSICAL_BANKS_WIDTH'(shared_ia_banks_q);
                end
            end
        end
        // 仅依赖已寄存配置有效拍与中止状态，切断 cfg_commit -> ia_ps_channel_ram -> ps_result_ring_bridge 跨核组合路径
        assign ram_access_en = core_rst_n && !ram_i_cfg_valid && !abort_pending_ram_q;
        // 固定通道在存储器内部最后合并访问资格，通用布局保持端口输入屏蔽。
        assign ram_request_enable = p_fixed_ps_channels || ram_access_en;
        assign shared_ram_capacity_fault = ram_o_capacity_fault;

        assign vector_shared_store_i_cfg_valid = ram_i_cfg_valid;
        assign vector_shared_store_i_cfg_ia_banks = ram_i_cfg_ia_banks;
        assign vector_shared_store_i_enable = run_vector;
        assign vector_shared_store_i_flush = abort_pending_ram_q;
        assign vector_shared_store_i_weight_read_en = engine_o_weight_read_en;
        assign vector_shared_store_i_weight_read_addr = engine_o_weight_read_addr;
        assign vector_shared_store_i_weight_write_en = engine_o_weight_write_en;
        assign vector_shared_store_i_weight_write_addr = engine_o_weight_write_addr;
        assign vector_shared_store_i_weight_write_data = engine_o_weight_write_data;
        assign vector_shared_store_i_weight_write_mask = engine_o_weight_write_mask;
        assign engine_i_weight_read_valid = vector_shared_store_o_weight_read_valid;
        assign engine_i_weight_read_data = vector_shared_store_o_weight_read_data;
        assign vector_shared_store_i_ps_read_en = engine_o_ps_read_en;
        assign vector_shared_store_i_ps_read_addr = engine_o_ps_read_addr;
        assign vector_shared_store_i_ps_write_en = engine_o_ps_write_en;
        assign vector_shared_store_i_ps_write_addr = engine_o_ps_write_addr;
        assign vector_shared_store_i_ps_write_data = engine_o_ps_write_data;
        assign engine_i_ps_read_valid = vector_shared_store_o_ps_read_valid;
        assign engine_i_ps_read_data = vector_shared_store_o_ps_read_data;
        assign vector_shared_store_i_ia_read_data = ram_o_ia_read_data[0];
        assign vector_shared_store_i_ps_read_data = ram_o_ps_read_data;

        // 矩阵与向量任务互斥，整个任务持有端口；任务结束前等待所有同步读取返回。
        assign ram_i_ia_read_en = !ram_request_enable ? 2'b00 :
            run_vector ? {1'b0, vector_shared_store_o_ia_read_en} : ia_ram_read_en;
        assign ram_i_ia_write_en = !ram_request_enable ? 2'b00 :
            run_vector ? {1'b0, vector_shared_store_o_ia_write_en} : ia_ram_write_en;
        assign ram_i_ia_read_addr[0] = run_vector ? vector_shared_store_o_ia_read_addr : ia_ram_read_addr[0];
        assign ram_i_ia_read_addr[1] = run_vector ? '0 : ia_ram_read_addr[1];
        assign ram_i_ia_write_addr[0] = run_vector ? vector_shared_store_o_ia_write_addr : ia_ram_write_addr[0];
        assign ram_i_ia_write_addr[1] = run_vector ? '0 : ia_ram_write_addr[1];
        assign ram_i_ia_write_data[0] = run_vector ? vector_shared_store_o_ia_write_data : ia_ram_write_data[0];
        assign ram_i_ia_write_data[1] = ia_ram_write_data[1];
        assign ram_i_ia_write_mask[0] = run_vector ? vector_shared_store_o_ia_write_mask : ia_ram_write_mask[0];
        assign ram_i_ia_write_mask[1] = ia_ram_write_mask[1];
        assign ram_i_ia_shared_write_data = (VECTOR_SHARED_IA_BANKS == 1) ?
            ia_ram_shared_write_data :
            (run_vector ? vector_shared_store_o_ia_write_data : ia_ram_shared_write_data);
        // 顶部 64 行作为统一结果池（ps_result_ring_bridge），上游 ps_buffer / vector_shared_store 享有 1-bit 严格优先仲裁。
        localparam int unsigned PS_ROWS_PER_BANK_SHIFT = $clog2(SHARED_BANK_BYTES / 64);
        wire [SHARED_PHYSICAL_BANKS_WIDTH-1:0] cfg_scratch_banks_eff =
            cfg_shared_scratch_banks[SHARED_PHYSICAL_BANKS_WIDTH-1:0];
        wire [SHARED_PHYSICAL_BANKS_WIDTH-1:0] active_ps_banks_live =
            SHARED_PHYSICAL_BANKS_WIDTH'(SHARED_PHYSICAL_BANKS) - cfg_scratch_banks_eff - ram_i_cfg_ia_banks;
        // 固定 4 通道模式下多 K 最终拍原地覆写 PS 行、单 K / VCE 独占 PS SRAM 从 0 地址起循环使用，无需顶部预留。
        // 寄存 out_ring_base_addr 以切断配置寄存器至 ps_result_ring_bridge -> ia_ps_channel_ram -> router 长组合路径。
        logic [SHARED_PS_ADDR_WIDTH-1:0] out_ring_base_addr_q;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                out_ring_base_addr_q <= '0;
            end else begin
                out_ring_base_addr_q <= (p_fixed_ps_channels && !run_vector) ? '0 :
                    ((SHARED_PS_ADDR_WIDTH'(active_ps_banks_live) << PS_ROWS_PER_BANK_SHIFT) -
                     SHARED_PS_ADDR_WIDTH'(OUT_RING_ROWS));
            end
        end
        assign out_ring_base_addr = out_ring_base_addr_q;

        wire [3:0] up_ps_read_en  = run_vector ? vector_shared_store_o_ps_read_en  : ps_ram_read_en;
        wire [3:0] up_ps_write_en = run_vector ? vector_shared_store_o_ps_write_en : ps_ram_write_en;
        // 分解 4-bit 归约与 run_vector 选择，缩短 ps_ram_read_en/write_en 到仲裁判断的组合深度
        wire vec_ps_rd_any = |vector_shared_store_o_ps_read_en;
        wire mat_ps_rd_any = |ps_ram_read_en;
        wire up_ps_rd_any  = run_vector ? vec_ps_rd_any : mat_ps_rd_any;
        wire vec_ps_wr_any = |vector_shared_store_o_ps_write_en;
        wire mat_ps_wr_any = |ps_ram_write_en;
        wire up_ps_wr_any  = run_vector ? vec_ps_wr_any : mat_ps_wr_any;

        assign out_ps_ram_rd_busy = !ram_request_enable || up_ps_rd_any;
        assign out_ps_ram_wr_busy = !ram_request_enable || up_ps_wr_any;

        // 直接展开使能仲裁并用 ram_request_enable 并行门控，避免 up_ps_*_any 再经过串联 mux
        assign ram_i_ps_read_en = {4{ram_request_enable}} &
            (up_ps_read_en | ({4{!up_ps_rd_any}} & out_ps_ram_rd_en));
        assign ram_i_ps_write_en = {4{ram_request_enable}} &
            (up_ps_write_en | ({4{!up_ps_wr_any}} & out_ps_ram_wr_en));
        wire [1:0] ps_wr_src_sel = up_ps_wr_any ? (run_vector ? 2'b11 : 2'b10) : 2'b01;
        wire [511:0] ps_wr_src0_flat = {
            vector_shared_store_o_ps_write_data[3], vector_shared_store_o_ps_write_data[2],
            vector_shared_store_o_ps_write_data[1], vector_shared_store_o_ps_write_data[0]
        };
        wire [511:0] ps_wr_src1_flat = {
            ps_ram_write_data[3], ps_ram_write_data[2],
            ps_ram_write_data[1], ps_ram_write_data[0]
        };
        wire [511:0] ps_wr_src2_flat = {
            out_ps_ram_wr_data[3], out_ps_ram_wr_data[2],
            out_ps_ram_wr_data[1], out_ps_ram_wr_data[0]
        };
        for (genvar ps_b = 0; ps_b < 4; ps_b++) begin : g_ps_arb_mux
            assign ram_i_ps_read_addr[ps_b] = up_ps_rd_any ?
                (run_vector ? vector_shared_store_o_ps_read_addr[ps_b] : ps_ram_read_addr[ps_b]) :
                out_ps_ram_rd_addr[ps_b];
            assign ram_i_ps_write_addr[ps_b] = up_ps_wr_any ?
                (run_vector ? vector_shared_store_o_ps_write_addr[ps_b] : ps_ram_write_addr[ps_b]) :
                out_ps_ram_wr_addr[ps_b];
            if (p_fixed_ps_channels) begin : g_ps_wr_data_merged
                assign ram_i_ps_write_data[ps_b] = 128'd0;
            end else begin : g_ps_wr_data_legacy
                assign ram_i_ps_write_data[ps_b] = up_ps_wr_any ?
                    (run_vector ? vector_shared_store_o_ps_write_data[ps_b] : ps_ram_write_data[ps_b]) :
                    out_ps_ram_wr_data[ps_b];
            end
            assign out_ps_ram_rd_data[ps_b] = ram_o_ps_read_data[ps_b];
        end
        assign s16_ps_ram_active = (|ram_i_ps_read_en) || (|ram_i_ps_write_en);
        assign ia_ram_read_data = ram_o_ia_read_data;
        assign ps_ram_read_data = ram_o_ps_read_data;

        vector_shared_store #(
            .p_bank_bytes(SHARED_BANK_BYTES), .p_total_bytes(SHARED_TOTAL_BYTES),
            .p_addr_width(SHARED_IA_ADDR_WIDTH), .p_bank_count_width(SHARED_PHYSICAL_BANKS_WIDTH),
            .p_fixed_ps_channels(p_fixed_ps_channels)
        ) u_vector_shared_store (
            .clk(clk), .rst_n(core_rst_n),
            .i_cfg_valid(vector_shared_store_i_cfg_valid), .i_cfg_ia_banks(vector_shared_store_i_cfg_ia_banks),
            .i_cfg_scratch_banks(cfg_scratch_banks_eff),
            .i_enable(vector_shared_store_i_enable), .i_flush(vector_shared_store_i_flush),
            .o_idle(vector_shared_store_o_idle), .o_ps_idle(vector_shared_store_o_ps_idle), .o_error(vector_shared_store_o_error),
            .i_weight_read_en(vector_shared_store_i_weight_read_en),
            .i_weight_read_addr(vector_shared_store_i_weight_read_addr),
            .o_weight_read_valid(vector_shared_store_o_weight_read_valid),
            .o_weight_read_data(vector_shared_store_o_weight_read_data),
            .i_weight_write_en(vector_shared_store_i_weight_write_en),
            .i_weight_write_addr(vector_shared_store_i_weight_write_addr),
            .i_weight_write_data(vector_shared_store_i_weight_write_data),
            .i_weight_write_mask(vector_shared_store_i_weight_write_mask),
            .i_ps_read_en(vector_shared_store_i_ps_read_en), .i_ps_read_addr(vector_shared_store_i_ps_read_addr),
            .o_ps_read_valid(vector_shared_store_o_ps_read_valid), .o_ps_read_data(vector_shared_store_o_ps_read_data),
            .i_ps_write_en(vector_shared_store_i_ps_write_en), .i_ps_write_addr(vector_shared_store_i_ps_write_addr),
            .i_ps_write_data(vector_shared_store_i_ps_write_data),
            .o_ia_read_en(vector_shared_store_o_ia_read_en), .o_ia_read_addr(vector_shared_store_o_ia_read_addr),
            .i_ia_read_data(vector_shared_store_i_ia_read_data),
            .o_ia_write_en(vector_shared_store_o_ia_write_en), .o_ia_write_addr(vector_shared_store_o_ia_write_addr),
            .o_ia_write_data(vector_shared_store_o_ia_write_data), .o_ia_write_mask(vector_shared_store_o_ia_write_mask),
            .o_ps_read_en(vector_shared_store_o_ps_read_en), .o_ps_read_addr(vector_shared_store_o_ps_read_addr),
            .i_ps_read_data(vector_shared_store_i_ps_read_data),
            .o_ps_write_en(vector_shared_store_o_ps_write_en), .o_ps_write_addr(vector_shared_store_o_ps_write_addr),
            .o_ps_write_data(vector_shared_store_o_ps_write_data)
        );

        localparam int unsigned SP_BANK_SHIFT = $clog2(SHARED_BANK_BYTES);
        assign fe_sp_fast_bytes  = (cfg_shared_scratch_banks << SP_BANK_SHIFT);
        assign fe_sp_fast_rd_gnt = !i_sp_rd_en;
        wire        sp_rd_en_eff   = i_sp_rd_en || fe_sp_fast_rd_en;
        wire [15:0] sp_rd_addr_eff = i_sp_rd_en ? i_sp_rd_addr : fe_sp_fast_rd_addr;
        logic [127:0] u_ram_sp_rd_data;
        logic         sp_ext_r1_q;
        logic [127:0] sp_ext_hold_q;
        always_ff @(posedge clk or negedge core_rst_n) begin
            if (!core_rst_n) begin
                sp_ext_r1_q <= 1'b0;
            end else begin
                sp_ext_r1_q <= i_sp_rd_en;
            end
        end
        always_ff @(posedge clk) begin
            if (sp_ext_r1_q) begin
                sp_ext_hold_q <= u_ram_sp_rd_data;
            end
        end
        assign o_sp_rd_data       = sp_ext_r1_q ? u_ram_sp_rd_data : sp_ext_hold_q;
        assign fe_sp_fast_rd_data = u_ram_sp_rd_data;

        if (p_fixed_ps_channels) begin : g_channels
            ia_ps_channel_ram #(
                .p_bank_bytes(SHARED_BANK_BYTES), .p_total_bytes(SHARED_TOTAL_BYTES),
                .p_addr_width(SHARED_IA_ADDR_WIDTH), .p_bank_count_width(SHARED_PHYSICAL_BANKS_WIDTH),
                .p_shared_write_stage(1'b1),
                .p_ia_nonempty_writes(1'b1),
                .p_allow_inactive_return_updates(1'b1),
                .p_merged_ps_wr_mux(1'b1),
                .p_paired_ia_ports(SHARED_MAX_IA_BANKS == 2)
            ) u_ram (
                .clk(clk), .rst_n(core_rst_n),
                .i_access_enable(ram_access_en),
                .i_cfg_valid(ram_i_cfg_valid), .i_cfg_ia_banks(ram_i_cfg_ia_banks),
                .i_cfg_scratch_banks(cfg_scratch_banks_eff),
                .o_capacity_fault(ram_o_capacity_fault),
                .i_ia_read_en(ram_i_ia_read_en), .i_ia_read_addr(ram_i_ia_read_addr), .o_ia_read_data(ram_o_ia_read_data),
                .i_ia_write_en(ram_i_ia_write_en), .i_ia_write_addr(ram_i_ia_write_addr),
                .i_ia_write_data(ram_i_ia_write_data), .i_ia_write_mask(ram_i_ia_write_mask),
                .i_ia_shared_write_data(ram_i_ia_shared_write_data),
                .i_ps_read_en(ram_i_ps_read_en), .i_ps_read_addr(ram_i_ps_read_addr), .o_ps_read_data(ram_o_ps_read_data),
                .i_ps_write_en(ram_i_ps_write_en), .i_ps_write_addr(ram_i_ps_write_addr), .i_ps_write_data(ram_i_ps_write_data),
                .i_sp_rd_en(sp_rd_en_eff), .i_sp_rd_addr(sp_rd_addr_eff[SHARED_IA_ADDR_WIDTH-1:0]), .o_sp_rd_data(u_ram_sp_rd_data),
                .i_sp_wr_en(i_sp_wr_en), .i_sp_wr_addr(i_sp_wr_addr[SHARED_IA_ADDR_WIDTH-1:0]),
                .i_sp_wr_data(i_sp_wr_data), .i_sp_wr_mask(i_sp_wr_mask),
                .o_sp_wr_stall(o_sp_wr_stall),
                .i_ps_wr_src0(ps_wr_src0_flat), .i_ps_wr_src1(ps_wr_src1_flat),
                .i_ps_wr_src2(ps_wr_src2_flat), .i_ps_wr_src_sel(ps_wr_src_sel)
            );
        end else begin : g_rotating
            assign o_sp_wr_stall = 1'b0;
            ia_ps_shared_ram #(
                .BANK_BYTES(SHARED_BANK_BYTES), .TOTAL_BYTES(SHARED_TOTAL_BYTES),
                .IA_ADDR_BITS(SHARED_IA_ADDR_WIDTH), .PS_ADDR_BITS(SHARED_PS_ADDR_WIDTH)
            ) u_ram (
                .clk(clk), .rst_n(core_rst_n),
                .cfg_valid(ram_i_cfg_valid), .cfg_ia_banks(ram_i_cfg_ia_banks),
                .cfg_scratch_banks(cfg_scratch_banks_eff),
                .capacity_fault(ram_o_capacity_fault),
                .ia_read_en(ram_i_ia_read_en), .ia_read_addr(ram_i_ia_read_addr), .ia_read_data(ram_o_ia_read_data),
                .ia_write_en(ram_i_ia_write_en), .ia_write_addr(ram_i_ia_write_addr),
                .ia_write_data(ram_i_ia_write_data), .ia_write_mask(ram_i_ia_write_mask),
                .ps_read_en(ram_i_ps_read_en), .ps_read_addr(ram_i_ps_read_addr), .ps_read_data(ram_o_ps_read_data),
                .ps_write_en(ram_i_ps_write_en), .ps_write_addr(ram_i_ps_write_addr), .ps_write_data(ram_i_ps_write_data),
                .sp_rd_en(sp_rd_en_eff), .sp_rd_addr(sp_rd_addr_eff[SHARED_IA_ADDR_WIDTH-1:0]), .sp_rd_data(u_ram_sp_rd_data),
                .sp_wr_en(i_sp_wr_en), .sp_wr_addr(i_sp_wr_addr[SHARED_IA_ADDR_WIDTH-1:0]),
                .sp_wr_data(i_sp_wr_data), .sp_wr_mask(i_sp_wr_mask)
            );
        end
    end else begin : g_fixed_ia_ps
        assign shared_ram_capacity_fault = 1'b0;
        assign ia_ram_read_data = '{default:'0};
        assign ps_ram_read_data = '{default:'0};
        assign engine_i_weight_read_valid = 1'b0;
        assign engine_i_weight_read_data = '0;
        assign engine_i_ps_read_valid = 1'b0;
        assign engine_i_ps_read_data = '0;
        assign vector_shared_store_o_idle = 1'b1;
        assign vector_shared_store_o_ps_idle = 1'b1;
        assign s16_ps_ram_active = 1'b0;
        assign vector_shared_store_o_error = 1'b0;
        assign out_ring_base_addr = '0;
        assign out_ps_ram_rd_busy = 1'b0;
        assign out_ps_ram_wr_busy = 1'b0;
        assign out_ps_ram_rd_data = '{default: '0};
        assign o_sp_rd_data       = 128'd0;
        assign o_sp_wr_stall      = 1'b0;
        assign fe_sp_fast_bytes   = 32'd0;
        assign fe_sp_fast_rd_gnt  = 1'b0;
        assign fe_sp_fast_rd_data = 128'd0;
    end endgenerate

    //========================================
    // 矩阵计算引擎与独立输出流水线
    //========================================

    npu_matrix_engine #(
        .p_addr_width(ADDR_WIDTH),
        .p_bias_dma_size(BIAS_DMA_SIZE),
        .p_bus_width(BUS_WIDTH),
        .p_data_width(DATA_WIDTH),
        .p_enable_is_mode(ENABLE_IS_MODE),
        .p_enable_per_channel(ENABLE_PER_CHANNEL),
        .p_frame_exec_enabled(FRAME_EXEC_ENABLED),
        .p_frame_prefetch_enable(FRAME_PREFETCH_ENABLE),
        .p_ia_cache_blocks(IA_CACHE_BLOCKS),
        .p_ia_cache_slot_w(IA_CACHE_SLOT_W),
        .p_ia_compact_enable(IA_COMPACT_ENABLE),
        .p_ia_data_width(IA_DATA_WIDTH),
        .p_ia_max_cache_blocks(IA_MAX_CACHE_BLOCKS),
        .p_ia_slot_blocks(IA_SLOT_BLOCKS),
        .p_kernel_data_width(KERNEL_DATA_WIDTH),
        .p_matrix_input_lanes(MATRIX_INPUT_LANES),
        .p_oa_fifo_banks_max(OA_FIFO_BANKS_MAX),
        .p_oa_s16_fifo_banks_max(OA_S16_FIFO_BANKS_MAX),
        .p_ps_frame_count(PS_FRAME_COUNT),
        .p_ps_frame_id_w(PS_FRAME_ID_W),
        .p_ps_storage_rows(PS_STORAGE_ROWS),
        .p_reg_width(REG_WIDTH),
        .p_s16_reserve_width(OA_S16_RESERVE_WIDTH),
        .p_s8_reserve_width(OA_S8_RESERVE_WIDTH),
        .p_shared_bank_bytes(SHARED_BANK_BYTES),
        .p_shared_ia_addr_width(SHARED_IA_ADDR_WIDTH),
        .p_shared_physical_banks(SHARED_PHYSICAL_BANKS),
        .p_shared_physical_banks_width(SHARED_PHYSICAL_BANKS_WIDTH),
        .p_shared_ps_addr_width(SHARED_PS_ADDR_WIDTH),
        .p_shared_ps_directory_rows(SHARED_PS_DIRECTORY_ROWS),
        .p_shared_ram_enabled(SHARED_RAM_ENABLED),
        .p_shared_total_bytes(SHARED_TOTAL_BYTES),
        .p_size(SIZE),
        .p_size_shift(SIZE_SHIFT),
        .p_vector_shared_ia_banks(VECTOR_SHARED_IA_BANKS),
        .p_fixed_ps_channels(p_fixed_ps_channels),
        .p_ps_compress_enable(PS_COMPRESS_ENABLE),
        .p_ps_pool_bytes(PS_POOL_BYTES),
        .p_int8_profile(INT8_PROFILE)
    ) u_matrix_engine (
        .o_coord_hint_valid(coord_hint_valid), .o_coord_hint_p0(coord_hint_p0),
        .i_coord_hint_ready(coord_hint_ready && run_conv && !run_vector),
        .i_coord_hint_ready_early(coord_hint_ready_early && run_conv && !run_vector),
        .o_coord_hint_id(coord_hint_id), .o_coord_hint_config(coord_hint_config),
        .o_coord_hint_q0(coord_hint_q0), .o_coord_final_valid(coord_final_valid),
        .i_coord_final_ready(coord_final_ready && run_conv && !run_vector), .o_coord_final_id(coord_final_id), .o_coord_final_config(coord_final_config),
        .o_coord_final_fields(coord_final_fields), .o_coord_cancel_valid(coord_cancel_valid),
        .o_coord_cancel_id(coord_cancel_id), .o_coord_cancel_config(coord_cancel_config), .o_coord_cancel_all(coord_cancel_all),
        .i_abort_pending(abort_pending_mat_q),
        .i_bias_base(bias_base),
        .i_bias_dma_done(bias_dma_done),
        .i_bias_dma_wr_col_base(bias_dma_wr_col_base),
        .i_bias_dma_wr_data(bias_dma_wr_data),
        .i_bias_dma_wr_row(bias_dma_wr_row),
        .i_bias_dma_wr_valid(bias_dma_wr_valid),
        .i_calc_start(calc_start),
        .i_cfg_16bits_ia(cfg_16bits_ia),
        .i_cfg_16x8(cfg_16x8),
        .i_cfg_col_groups(cfg_col_groups),
        .i_cfg_col_tail_tiles(cfg_col_tail_tiles),
        .i_cfg_conv(cfg_conv),
        .i_cfg_conv_enable(cfg_conv_enable),
        .i_cfg_dataflow_mode(cfg_dataflow_mode),
        .i_cfg_dataflow_mode_eff(cfg_dataflow_mode_eff),
        .i_cfg_ia_reuse_num(cfg_ia_reuse_num),
        .i_cfg_rhs_tile_packed(cfg_rhs_tile_packed),
        .i_cfg_row_groups(cfg_row_groups),
        .i_cfg_row_tail_tiles(cfg_row_tail_tiles),
        .i_cfg_shared_ia_banks(cfg_shared_ia_banks),
        .i_cfg_scratch_banks(cfg_shared_scratch_banks[SHARED_PHYSICAL_BANKS_WIDTH-1:0]),
        .i_cfg_vector_enable(cfg_vector_enable),
        .i_cfg_w_reuse_num(cfg_w_reuse_num),
        .clk(clk),
        .i_conv_cfg_q(conv_cfg_q),
        .rst_n(core_rst_n),
        .i_dst_base(dst_base),
        .i_dst_row_stride_b(dst_row_stride_b),
        .i_ia_dma_busy(ia_dma_busy),
        .i_ia_dma_done(ia_dma_done),
        .i_ia_dma_wr_col_base(ia_dma_wr_col_base),
        .i_ia_dma_wr_data(ia_dma_wr_data),
        .i_ia_dma_wr_row(ia_dma_wr_row),
        .i_ia_dma_wr_slot(ia_dma_wr_slot),
        .i_ia_dma_wr_valid(ia_dma_wr_valid),
        .i_ia_ram_read_data(ia_ram_read_data),
        .i_k(k),
        .i_kernel_dma_busy(kernel_dma_busy),
        .i_kernel_dma_done(kernel_dma_done),
        .i_kernel_dma_wr_col_base(kernel_dma_wr_col_base),
        .i_kernel_dma_wr_data(kernel_dma_wr_data),
        .i_kernel_dma_wr_row(kernel_dma_wr_row),
        .i_kernel_dma_wr_slot(kernel_dma_wr_slot),
        .i_kernel_dma_wr_valid(kernel_dma_wr_valid),
        .i_lhs_base(lhs_base),
        .i_lhs_row_stride_b(lhs_row_stride_b),
        .i_lhs_zp(lhs_zp),
        .i_load_bias_granted(load_bias_granted),
        .i_load_ia_granted(load_ia_granted),
        .i_load_weight_granted(load_weight_granted),
        .i_m(m),
        .i_n(n),
        .i_oa_calc_over(oa_calc_over),
        .i_ps_control_q(ps_control_q),
        .i_ps_ram_read_data(ps_ram_read_data),
        .i_q_mult_pt(q_mult_pt),
        .i_q_shift_pt(q_shift_pt),
        .i_quant_params_valid(quant_params_valid),
        .i_requant_group_ready(requant_group_ready),
        .i_rhs_base(rhs_base),
        .i_rhs_col_stride_b(rhs_col_stride_b),
        .i_rhs_zp(rhs_zp),
        .i_run_conv(run_conv),
        .i_run_lhs_tile_packed(run_lhs_tile_packed),
        .i_run_rhs_tile_packed(run_rhs_tile_packed),
        .i_run_vector(run_vector),
        .i_sa_ready(sa_ready),
        .i_task_completion_accept(task_completion_accept),
        .i_use_per_channel(use_per_channel),
        .i_vector_start_fire(vector_start_fire),
        .o_acc_data_out(acc_data_out),
        .o_acc_data_valid(acc_data_valid),
        .i_out_inplace_busy(out_inplace_busy),
        .o_acc_inplace_valid(acc_inplace_valid),
        .o_acc_inplace_addr(acc_inplace_addr),
        .o_bias_dma_base_addr(bias_dma_base_addr),
        .o_bias_dma_burst_len_m1(bias_dma_burst_len_m1),
        .o_bias_dma_rows_to_read(bias_dma_rows_to_read),
        .o_bias_dma_start(bias_dma_start),
        .o_cfg_commit(cfg_commit),
        .o_cfg_valid_q(cfg_valid_q),
        .o_single_group_bypass(single_group_bypass),
        .o_controller_done_valid(controller_done_valid),
        .o_controller_err_code(controller_err_code),
        .o_conv_range_base(conv_range_base),
        .o_conv_range_end(conv_range_end),
        .o_ctrl_sa_ready(ctrl_sa_ready),
        .o_exec_dma_job_init(exec_dma_job_init),
        .o_exec_dst_base(exec_dst_base),
        .o_exec_init_oa(exec_init_oa),
        .o_exec_init_requant(exec_init_requant),
        .o_exec_k(exec_k),
        .o_exec_m(exec_m),
        .o_exec_q_mult(exec_q_mult),
        .o_exec_q_shift(exec_q_shift),
        .o_exec_stream_k(exec_stream_k),
        .o_exec_stream_m(exec_stream_m),
        .o_frame_mode_q(frame_mode_q),
        .o_frame_scheduler_ready(frame_scheduler_ready),
        .o_ia_dma_base_addr(ia_dma_base_addr),
        .o_ia_dma_burst_len_m1(ia_dma_burst_len_m1),
        .o_ia_dma_group(ia_dma_group),
        .o_ia_dma_im2col(ia_dma_im2col),
        .o_ia_dma_lhs_zp(ia_dma_lhs_zp),
        .o_ia_dma_p0(ia_dma_p0),
        .o_ia_dma_q0(ia_dma_q0),
        .o_ia_dma_row_stride(ia_dma_row_stride),
        .o_ia_dma_rows_to_read(ia_dma_rows_to_read),
        .o_ia_dma_slot_id(ia_dma_slot_id),
        .o_ia_dma_start(ia_dma_start),
        .o_ia_dma_use_16bits(ia_dma_use_16bits),
        .o_ia_prefetch_idle(ia_prefetch_idle),
        .o_ia_ram_read_addr(ia_ram_read_addr),
        .o_ia_ram_read_en(ia_ram_read_en),
        .o_ia_ram_shared_write_data(ia_ram_shared_write_data),
        .o_ia_ram_write_addr(ia_ram_write_addr),
        .o_ia_ram_write_data(ia_ram_write_data),
        .o_ia_ram_write_en(ia_ram_write_en),
        .o_ia_ram_write_mask(ia_ram_write_mask),
        .o_ia_reuse_num_eff(ia_reuse_num_eff),
        .o_inner_done_valid(inner_done_valid),
        .o_inner_err_code(inner_err_code),
        .o_is_mode(is_mode),
        .o_kernel_dma_base_addr(kernel_dma_base_addr),
        .o_kernel_dma_burst_len_m1(kernel_dma_burst_len_m1),
        .o_kernel_dma_group(kernel_dma_group),
        .o_kernel_dma_im2col(kernel_dma_im2col),
        .o_kernel_dma_lhs_zp(kernel_dma_lhs_zp),
        .o_kernel_dma_p0(kernel_dma_p0),
        .o_kernel_dma_q0(kernel_dma_q0),
        .o_kernel_dma_row_stride(kernel_dma_row_stride),
        .o_kernel_dma_rows_to_read(kernel_dma_rows_to_read),
        .o_kernel_dma_slot_id(kernel_dma_slot_id),
        .o_kernel_dma_start(kernel_dma_start),
        .o_kernel_dma_use_16bits(kernel_dma_use_16bits),
        .o_kernel_prefetch_idle(kernel_prefetch_idle),
        .o_load_bias_req(load_bias_req),
        .o_load_ia_req(load_ia_req),
        .o_load_weight_req(load_weight_req),
        .o_ps_capacity_fault(ps_capacity_fault),
        .o_ps_ram_read_addr(ps_ram_read_addr),
        .o_ps_ram_read_en(ps_ram_read_en),
        .o_ps_ram_write_addr(ps_ram_write_addr),
        .o_ps_ram_write_data(ps_ram_write_data),
        .o_ps_ram_write_en(ps_ram_write_en),
        .o_requant_group_rows(requant_group_rows),
        .o_run_16x8(run_16x8),
        .o_run_compact(run_compact),
        .o_shared_allocation_invalid(shared_allocation_invalid),
        .o_shared_ia_banks_q(shared_ia_banks_q),
        .o_tile_calc_over(tile_calc_over),
        .o_use_per_channel_eff(use_per_channel_eff),
        .i_zo_perturb_en(cfg_zo_perturb_en),
        .i_zo_seed_load(zo_seed_load_pulse),
        .i_zo_rwh_en(cfg_zo_rwh_en),
        .i_zo_num_classes(cfg_zo_num_classes),
        .i_zo_h_idx(cfg_zo_h_idx),
        .i_zo_coord_en(cfg_zo_coord_en),
        .i_zo_mu_sel(cfg_zo_mu_sel),
        .i_zo_lfsr_z(zo_lfsr_state[SIZE-1:0]),
        .o_zo_lfsr_step(zo_lfsr_step_kernel)
    );

    npu_output_pipeline #(
        .p_bus_width(BUS_WIDTH),
        .p_dim_count_width(DIM_COUNT_WIDTH),
        .p_enable_is_mode(ENABLE_IS_MODE),
        .p_enable_per_channel(ENABLE_PER_CHANNEL),
        .p_reg_width(REG_WIDTH),
        .p_requant_max_ia_reuse(IA_REUSE_NUM_MAX),
        .p_size(SIZE),
        .p_requant_compute_lanes(REQUANT_COMPUTE_LANES),
        .p_shared_ram_enabled(SHARED_RAM_ENABLED),
        .p_ps_addr_width(SHARED_PS_ADDR_WIDTH),
        .p_ring_rows(OUT_RING_ROWS),
        .p_enable_s16(S16_SPATIAL_ALLOWED || !INT8_PROFILE)
    ) u_output_pipeline (
        .clk(clk),
        .rst_n(core_rst_n),
        .i_acc_data_out(acc_data_out),
        .i_acc_data_valid(acc_data_valid),
        .i_acc_inplace_valid(acc_inplace_valid),
        .i_acc_inplace_addr(acc_inplace_addr),
        .o_inplace_busy(out_inplace_busy),
        .i_tile_calc_over(tile_calc_over),
        .i_ps_capacity_fault(ps_capacity_fault),
        .i_ring_base_addr(out_ring_base_addr),
        .i_ps_ram_rd_busy(out_ps_ram_rd_busy),
        .i_ps_ram_wr_busy(out_ps_ram_wr_busy),
        .o_ps_ram_wr_en(out_ps_ram_wr_en),
        .o_ps_ram_wr_addr(out_ps_ram_wr_addr),
        .o_ps_ram_wr_data(out_ps_ram_wr_data),
        .o_ps_ram_rd_en(out_ps_ram_rd_en),
        .o_ps_ram_rd_addr(out_ps_ram_rd_addr),
        .i_ps_ram_rd_data(out_ps_ram_rd_data),
        .i_act_max(act_max),
        .i_act_min(act_min),
        .i_cfg_dataflow_mode_eff(cfg_dataflow_mode_eff),
        .i_dst_row_stride_b(dst_row_stride_b),
        .i_dst_zp(dst_zp),
        .i_exec_dst_base(exec_dst_base),
        .i_exec_init_oa(exec_init_oa),
        .i_exec_init_requant(exec_init_requant),
        .i_exec_k(exec_k),
        .i_exec_m(exec_m),
        .i_exec_q_mult(exec_q_mult),
        .i_exec_q_shift(exec_q_shift),
        .i_exec_stream_k(exec_stream_k),
        .i_exec_stream_m(exec_stream_m),
        .i_ia_reuse_num_eff(ia_reuse_num_eff),
        .i_is_mode(is_mode),
        .i_run_16x8(run_16x8),
        .i_run_vector(run_vector),
        .i_use_per_channel_eff(use_per_channel_eff),
        .i_requant_group_rows(requant_group_rows),
        .i_dw_quant_req_valid(dw_quant_req_valid),
        .o_dw_quant_req_ready(dw_quant_req_ready),
        .i_dw_quant_req_tag(dw_quant_req_tag),
        .i_dw_quant_accumulator(dw_quant_accumulator),
        .i_dw_quant_multiplier(dw_quant_multiplier),
        .i_dw_quant_right(dw_quant_right),
        .i_dw_quant_mask(dw_quant_mask),
        .i_dw_quant_offset(dw_quant_offset),
        .i_dw_quant_minimum(dw_quant_minimum),
        .i_dw_quant_maximum(dw_quant_maximum),
        .i_dw_quant_req_address(dw_quant_req_address),
        .i_dw_quant_req_count(dw_quant_req_count),
        .o_dw_quant_rsp_valid(dw_quant_rsp_valid),
        .o_dw_quant_rsp_tag(dw_quant_rsp_tag),
        .i_vce_flush(vce_oa_flush),
        .o_vce_idle(vce_oa_idle),
        .i_s16_quant_valid(s16_shared_req_valid),
        .o_s16_quant_ready(s16_shared_req_ready),
        .i_s16_quant_tag(s16_shared_req_tag),
        .i_s16_quant_acc(s16_shared_req_acc),
        .i_s16_quant_multiplier(s16_shared_req_multiplier),
        .i_s16_quant_shift(s16_shared_req_shift),
        .i_s16_quant_min(s16_shared_req_min),
        .i_s16_quant_max(s16_shared_req_max),
        .o_s16_quant_valid(s16_shared_rsp_valid),
        .i_s16_quant_ready(s16_shared_rsp_ready),
        .o_s16_quant_tag(s16_shared_rsp_tag),
        .o_s16_quant_data(s16_shared_rsp_data),
        .o_s16_quant_error(s16_shared_rsp_error),
        .i_s16_quant_flush(s16_shared_flush),
        .o_s16_quant_idle(s16_shared_idle),
        .i_vec_scalar_en(vec_scalar_en),
        .i_vec_scalar_shift_only(vec_scalar_shift_only),
        .i_vec_scalar_value(vec_scalar_value),
        .i_vec_scalar_multiplier(vec_scalar_multiplier),
        .i_vec_scalar_shift(vec_scalar_shift),
        .i_vec_scalar_sr_en(vec_scalar_sr_en),
        .i_vec_scalar_sr_rand8(vec_scalar_sr_rand8),
        .i_vec_scalar_offset(vec_scalar_offset),
        .i_vec_scalar_min(vec_scalar_min),
        .i_vec_scalar_max(vec_scalar_max),
        .o_vec_scalar_product(vec_scalar_product),
        .o_vec_scalar_floor_s8(vec_scalar_floor_s8),
        .o_vec_scalar_shift_rounded_s8(vec_scalar_shift_rounded_s8),
        .o_vec_scalar_clamped_s8(vec_scalar_clamped_s8),
        .i_vec_add_en(vec_add_en),
        .i_vec_add_valid(vec_add_valid),
        .i_vec_add_s16(vec_add_s16),
        .i_vec_add_value(vec_add_value),
        .i_vec_add_multiplier(vec_add_multiplier),
        .i_vec_add_shift(vec_add_shift),
        .i_vec_add_offset(vec_add_offset),
        .i_vec_add_min(vec_add_min),
        .i_vec_add_max(vec_add_max),
        .o_vec_add_rounded(vec_add_rounded),
        .o_vec_add_s8(vec_add_s8),
        .o_vec_add_s16(vec_add_s16_out),
        .o_load_quant_req(load_quant_req),
        .i_load_quant_granted(load_quant_granted),
        .o_quant_params_valid(quant_params_valid),
        .o_quant_dma_start(quant_dma_start),
        .o_quant_dma_base_addr(quant_dma_base_addr),
        .o_quant_dma_burst_len_m1(quant_dma_burst_len_m1),
        .i_quant_dma_raw_data(quant_dma_raw_data),
        .i_quant_dma_raw_valid(quant_dma_raw_valid),
        .o_requant_group_ready(requant_group_ready),
        .o_oa_calc_over(oa_calc_over),
        .o_write_oa_req(write_oa_req),
        .i_write_oa_granted(write_oa_granted),
        .o_oa_dma_start(oa_dma_start),
        .o_oa_dma_base_addr(oa_dma_base_addr),
        .o_oa_dma_row_stride(oa_dma_row_stride),
        .o_oa_dma_rows_to_write(oa_dma_rows_to_write),
        .o_oa_dma_burst_len_m1(oa_dma_burst_len_m1),
        .o_oa_dma_src_wdata(oa_dma_src_wdata),
        .o_oa_dma_src_wmask(oa_dma_src_wmask),
        .o_oa_dma_src_wvalid(oa_dma_src_wvalid),
        .i_oa_dma_src_wready(oa_dma_src_wready),
        .i_oa_dma_busy(oa_dma_busy),
        .i_oa_dma_done(oa_dma_done),
        .i_fuse_add_en(cfg_fuse_add_en),
        .i_fuse_rhs_base(cfg_fuse_rhs_base),
        .i_fuse_in1_zp(cfg_fuse_in1_zp),
        .i_fuse_in2_zp(cfg_fuse_in2_zp),
        .i_fuse_out_zp(cfg_fuse_out_zp),
        .i_fuse_act_min(cfg_fuse_act_min),
        .i_fuse_act_max(cfg_fuse_act_max),
        .i_fuse_in1_mult(cfg_fuse_in1_mult),
        .i_fuse_in2_mult(cfg_fuse_in2_mult),
        .i_fuse_out_mult(cfg_fuse_out_mult),
        .i_fuse_s0_shift(cfg_fuse_s0_shift),
        .i_fuse_s1_shift(cfg_fuse_s1_shift),
        .i_fuse_s2_shift(cfg_fuse_s2_shift),
        .o_fuse_dw_rd_req(fuse_dw_rd_req),
        .o_fuse_dw_rd_start(fuse_dw_rd_start),
        .i_fuse_dw_rd_granted(dw_rd_granted && !run_vector),
        .o_fuse_dw_rd_base_addr(fuse_dw_rd_base_addr),
        .o_fuse_dw_rd_row_stride(fuse_dw_rd_row_stride),
        .o_fuse_dw_rd_rows_to_read(fuse_dw_rd_rows_to_read),
        .o_fuse_dw_rd_valid_cols(fuse_dw_rd_valid_cols),
        .o_fuse_dw_rd_burst_len_m1(fuse_dw_rd_burst_len_m1),
        .i_fuse_dw_rd_done(dw_rd_done && !run_vector),
        .i_fuse_dw_rd_error(dw_rd_error && !run_vector),
        .i_fuse_dw_rd_raw_data(dw_rd_raw_data),
        .i_fuse_dw_rd_raw_valid(dw_rd_raw_valid && !run_vector)
    );

    npu_operand_cache_bridge #(
        .p_bus_width(BUS_WIDTH),
        .p_operand_stream_bytes(OPERAND_STREAM_BYTES),
        .p_reg_width(REG_WIDTH)
    ) u_operand_cache_bridge (
        .i_cache_axi_araddr(cache_axi_araddr),
        .i_cache_axi_arburst(cache_axi_arburst),
        .i_cache_axi_arlen(cache_axi_arlen),
        .i_cache_axi_arsize(cache_axi_arsize),
        .i_cache_axi_arvalid(cache_axi_arvalid),
        .i_cache_axi_rready(cache_axi_rready),
        .i_calc_start(calc_start),
        .i_cfg_conv_enable(cfg_conv_enable),
        .i_cfg_dataflow_mode_eff(cfg_dataflow_mode_eff),
        .i_cfg_lhs_tile_packed(cfg_lhs_tile_packed),
        .i_cfg_operand_fetch64(cfg_operand_fetch64),
        .i_cfg_rhs_tile_packed(cfg_rhs_tile_packed),
        .i_cfg_stage2_fire(cfg_commit),
        .i_cfg_vector_enable(cfg_vector_enable),
        .i_single_group_bypass(single_group_bypass),
        .clk(clk),
        .rst_n(core_rst_n),
        .i_k(k),
        .i_legacy_axi_arready(legacy_axi_arready),
        .i_legacy_axi_rdata(legacy_axi_rdata),
        .i_legacy_axi_rlast(legacy_axi_rlast),
        .i_legacy_axi_rresp(legacy_axi_rresp),
        .i_legacy_axi_rvalid(legacy_axi_rvalid),
        .i_lhs_base(lhs_base),
        .i_lhs_row_stride_b(lhs_row_stride_b),
        .i_m(m),
        .i_rhs_base(rhs_base),
        .i_rhs_col_stride_b(rhs_col_stride_b),
        .i_run_conv(run_conv),
        .i_run_lhs_tile_packed(run_lhs_tile_packed),
        .i_run_rhs_tile_packed(run_rhs_tile_packed),
        .i_sa_ready(sa_ready),
        .o_cache_axi_arready(cache_axi_arready),
        .o_cache_axi_rdata(cache_axi_rdata),
        .o_cache_axi_rlast(cache_axi_rlast),
        .o_cache_axi_rresp(cache_axi_rresp),
        .o_cache_axi_rvalid(cache_axi_rvalid),
        .o_legacy_axi_araddr(legacy_axi_araddr),
        .o_legacy_axi_arburst(legacy_axi_arburst),
        .o_legacy_axi_arlen(legacy_axi_arlen),
        .o_legacy_axi_arsize(legacy_axi_arsize),
        .o_legacy_axi_arvalid(legacy_axi_arvalid),
        .o_legacy_axi_rready(legacy_axi_rready),
        .o_operand_cache_idle(operand_cache_idle)
    );
endmodule


// --- s16_status_qualification.sv ---
// 将向量终止与全局DMA排空条件提供给系统状态寄存器。
module s16_status_qualification (
  input wire i_task_active, i_abort_idle, i_abort_done, i_task_fault, i_engine_done,
  input wire i_dma_idle, i_conv_busy, i_operand_cache_idle,
  output wire o_terminal, o_dma_idle
);
  assign o_terminal=i_task_active && ((i_abort_idle && !i_task_fault && i_engine_done) || i_abort_done);
  assign o_dma_idle=i_dma_idle && !i_conv_busy && i_operand_cache_idle;
endmodule

// ---- Folded from rtl/npu/top/s16_spatial_qualification.sv ----
// 根据实际计算、窗口与共享存储参数确定十六位空间运算是否可用。
module s16_spatial_qualification #(
  parameter bit p_enabled=1'b0,
  parameter bit p_vector_capable=1'b0,
  parameter bit p_shared_capable=1'b0,
  parameter int p_tile=16,
  parameter int p_pe_count=8,
  parameter int p_bus_width=64,
  parameter int p_window_lanes=8,
  parameter int p_shared_banks=7
) (
  output wire o_allowed // 当前完整参数组合允许十六位空间运算。
);
  assign o_allowed=p_enabled && p_vector_capable && p_shared_capable && p_tile==16 && p_pe_count==8 &&
      p_bus_width==64 && p_window_lanes==8 && (p_shared_banks>=6 && p_shared_banks<=9);
endmodule

// ---- Folded from rtl/npu/top/npu_task_accept_qualify.sv ----
// 汇总当前任务故障并形成新任务接收及向量启动资格，全部输出保持组合周期。
// 默认处理全部输入组合；专用模式用于向量运行状态与接收资格互斥的控制器。
module npu_task_accept_qualify #(
    parameter bit p_vector_capable = 1'b1 // 当前硬件配置具有向量执行能力
) (
    input wire i_accept_ready, // 已保存的后台空闲及任务接收资格
    input wire i_abort_idle, // 当前中止控制器处于空闲状态
    input wire i_run_conv, // 当前运行任务使用卷积窗口读取
    input wire i_run_vector, // 当前运行任务使用向量引擎
    input wire i_conv_error, // 卷积窗口读取模块报告错误
    input wire [4:0] i_fault, // 容量、共享存储、总线及矩阵完成错误
    input wire i_calc_start, // 调用方提交新任务
    input wire i_vector_enable, // 待提交任务选择向量引擎
    input wire i_conv_enable, // 待提交任务选择矩阵卷积模式
    output wire o_ready, // 当前周期允许接收新任务
    output wire o_vector_start, // 当前周期正式提交向量任务
    output wire o_fault // 当前运行任务的完整故障状态
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic o_ready_int;
    assign o_ready = o_ready_int;

    logic other_fault;
    logic reference_ready;
    assign other_fault = |i_fault;
    assign o_fault = other_fault || ((i_run_conv || i_run_vector) && i_conv_error);
    assign reference_ready = i_accept_ready && i_abort_idle && !o_fault;

    // 接收边沿清除保存资格，向量任务结束前不会重新置位该资格；移除 case(^...) 影子路径。
    wire unused_reference_ready = reference_ready;
    assign o_ready_int = i_accept_ready && i_abort_idle &&
        !(other_fault || (i_run_conv && i_conv_error));
    assign o_vector_start = p_vector_capable && i_calc_start && o_ready_int &&
        i_vector_enable && !i_conv_enable;
endmodule

`default_nettype wire
