/* 通过 AXI-Lite 保存任务配置、发起计算并返回执行状态和中断。 */
`default_nettype none

module npu_axil_reg_if #(
    parameter int unsigned AXIL_DATA_WIDTH = 32,
    parameter int unsigned AXIL_ADDR_WIDTH = 16,
    parameter int unsigned REG_WIDTH       = 32,
    parameter int unsigned AXI_DATA_BITS = 32,
    parameter int unsigned DMA_MAX_BYTES = 256 * (AXI_DATA_BITS / 8),
    parameter bit CONV_CAPABLE = 1'b1,
    parameter bit CONV_IS_CAPABLE = 1'b0,
    parameter bit VECTOR_ENGINE_CAPABLE = 1'b0,
    parameter int unsigned VECTOR_PE_COUNT = 8,
    parameter bit VECTOR_S16_SPATIAL_CAPABLE = 1'b0,
    parameter int unsigned DW_MAX_TAPS = 49,
    parameter int unsigned POOL_MAX_TAPS = 256,
    parameter int unsigned SOFTMAX_MAX_DEPTH = 16,
    parameter int unsigned MATRIX_SIZE = 16,
    parameter bit MATRIX_LAYOUT_CAPABLE = 1'b1,
    parameter bit MATRIX_IS_CAPABLE = 1'b1,
    parameter int unsigned MATRIX_IA_CACHE_BLOCKS = 4,
    parameter int unsigned MATRIX_PS_FRAMES = 16,
    parameter int unsigned MATRIX_PS_ROWS = 799,
    parameter int unsigned MATRIX_S8_BANKS = 32,
    parameter int unsigned MATRIX_S16_BANKS = 32,
    parameter logic [31:0] PS_CAPS = 0,
    parameter int unsigned PS_POOL_BYTES = 0,
    parameter int unsigned IA_CACHE_BYTES = 0,
    parameter int unsigned CONV_CACHE_BYTES = 4096,
    parameter int unsigned SHARED_TOTAL_BYTES = 0,
    parameter int unsigned SHARED_BANK_BYTES = 0,
    parameter int unsigned SHARED_MIN_PS_BANKS = 1,
    parameter int unsigned LOCAL_SRAM_DEFAULT_BANKS = 0,
    parameter logic [31:0] SHARED_IA_BANK_MASK = 0,
    parameter int unsigned PS_DIRECTORY_ROWS = 0
) (
    input  wire                         clk /* 模块工作时钟。 */,
    input  wire                         rst_n /* 低电平有效复位。 */,

    input  wire [AXIL_ADDR_WIDTH-1:0]   s_axil_awaddr /* AXI-Lite 从接口的写地址。 */,
    input  wire [2:0]                   s_axil_awprot /* AXI-Lite 从接口的写访问保护属性。 */,
    input  wire                         s_axil_awvalid /* AXI-Lite 从接口的写地址有效。 */,
    output wire                         s_axil_awready /* AXI-Lite 从接口的可接收写地址。 */,
    input  wire [AXIL_DATA_WIDTH-1:0]   s_axil_wdata /* AXI-Lite 从接口的写入数据。 */,
    input  wire [AXIL_DATA_WIDTH/8-1:0] s_axil_wstrb /* AXI-Lite 从接口的写入字节使能。 */,
    input  wire                         s_axil_wvalid /* AXI-Lite 从接口的写数据有效。 */,
    output wire                         s_axil_wready /* AXI-Lite 从接口的可接收写数据。 */,
    output wire [1:0]                   s_axil_bresp /* AXI-Lite 从接口的写响应状态。 */,
    output wire                         s_axil_bvalid /* AXI-Lite 从接口的写响应有效。 */,
    input  wire                         s_axil_bready /* AXI-Lite 从接口的可接收写响应。 */,
    input  wire [AXIL_ADDR_WIDTH-1:0]   s_axil_araddr /* AXI-Lite 从接口的读地址。 */,
    input  wire [2:0]                   s_axil_arprot /* AXI-Lite 从接口的读访问保护属性。 */,
    input  wire                         s_axil_arvalid /* AXI-Lite 从接口的读地址有效。 */,
    output wire                         s_axil_arready /* AXI-Lite 从接口的可接收读地址。 */,
    output wire [AXIL_DATA_WIDTH-1:0]   s_axil_rdata /* AXI-Lite 从接口的读取数据。 */,
    output wire [1:0]                   s_axil_rresp /* AXI-Lite 从接口的读响应状态。 */,
    output wire                         s_axil_rvalid /* AXI-Lite 从接口的读响应有效。 */,
    input  wire                         s_axil_rready /* AXI-Lite 从接口的可接收读响应。 */,

    output wire                        calc_start /* 启动已配置的 NPU 任务。 */,
    output wire                        cfg_conv_enable /* 启用卷积输入展开。 */,
    output wire                        cfg_vector_enable /* 选择向量计算任务。 */,
    output wire [3:0]                  cfg_vector_op /* 向量运算类型编码。 */,
    output wire                        cfg_vector_s16 /* 选择十六位向量数据格式。 */,
    output wire [31:0]                 cfg_vector_length /* 向量元素总数。 */,
    output wire signed [31:0]          cfg_add_input1_multiplier /* ADD 第一输入的量化乘数。 */,
    output wire signed [31:0]          cfg_add_input1_shift /* ADD 第一输入的量化移位量。 */,
    output wire signed [31:0]          cfg_add_input2_multiplier /* ADD 第二输入的量化乘数。 */,
    output wire signed [31:0]          cfg_add_input2_shift /* ADD 第二输入的量化移位量。 */,
    output wire signed [31:0]          cfg_add_left_shift /* ADD 输入共同使用的左移位数。 */,
    output wire conv_im2col_pkg::conv_cfg_t cfg_conv /* 卷积尺寸、填充、步长与地址配置。 */,
    output wire                        cfg_16bits_ia /* 输入激活采用十六位元素。 */,
    output wire                        cfg_16x8 /* 选择十六位输入与八位权重的计算格式。 */,
    output wire                        cfg_dataflow_mode /* 矩阵数据流模式，零为 WS，一为 IS。 */,
    output wire                        cfg_lhs_tile_packed /* 左操作数按矩阵分块连续存放。 */,
    output wire                        cfg_rhs_tile_packed /* 右操作数按矩阵分块连续存放。 */,
    output wire                        use_per_channel /* 启用逐通道量化参数。 */,
    output wire [REG_WIDTH-1:0]        cfg_ia_reuse_num /* 输入激活分块的复用数量。 */,
    output wire [REG_WIDTH-1:0]        cfg_w_reuse_num /* 权重分块的复用数量。 */,
    output wire [REG_WIDTH-1:0]        cfg_row_groups /* 流式维度的分块组数，WS 对应输出行，IS 对应输出列。 */,
    output wire [REG_WIDTH-1:0]        cfg_row_tail_tiles /* 最后一个流式维度分组的有效分块数。 */,
    output wire [REG_WIDTH-1:0]        cfg_col_groups /* 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。 */,
    output wire [REG_WIDTH-1:0]        cfg_col_tail_tiles /* 最后一个驻留维度分组的有效分块数。 */,
    output wire [31:0]                 cfg_ps_control /* 部分和帧调度控制字。 */,
    output wire [31:0]                 cfg_shared_ia_banks /* 分配给输入激活的共享存储块数量。 */,
    output wire [31:0]                 cfg_shared_scratch_banks /* 分配给跨层 Scratchpad 的顶部存储块数量。 */,
    output wire [31:0]                 cfg_shared_scratch_bytes /* 当前跨层 Scratchpad 有效字节容量。 */,

    output wire [REG_WIDTH-1:0]        lhs_base /* 左操作数起始字节地址。 */,
    output wire [REG_WIDTH-1:0]        rhs_base /* 右操作数起始字节地址。 */,
    output wire [REG_WIDTH-1:0]        dst_base /* 输出矩阵起始字节地址。 */,
    output wire [REG_WIDTH-1:0]        bias_base /* 偏置起始字节地址。 */,
    output wire signed [REG_WIDTH-1:0] lhs_zp /* 左操作数量化零点。 */,
    output wire signed [REG_WIDTH-1:0] rhs_zp /* 右操作数量化零点。 */,
    output wire signed [REG_WIDTH-1:0] dst_zp /* 输出量化零点。 */,
    output wire signed [REG_WIDTH-1:0] q_mult_pt /* 逐张量量化乘数。 */,
    output wire signed [REG_WIDTH-1:0] q_shift_pt /* 逐张量量化移位量。 */,
    output wire [REG_WIDTH-1:0]        k /* 输出矩阵行数。 */,
    output wire [REG_WIDTH-1:0]        n /* 矩阵乘法的归约长度。 */,
    output wire [REG_WIDTH-1:0]        m /* 输出矩阵列数。 */,
    output wire [REG_WIDTH-1:0]        lhs_row_stride_b /* 左操作数相邻行的字节步长。 */,
    output wire [REG_WIDTH-1:0]        rhs_col_stride_b /* 右操作数相邻列的字节步长。 */,
    output wire [REG_WIDTH-1:0]        dst_row_stride_b /* 输出矩阵相邻行的字节步长。 */,
    output wire signed [REG_WIDTH-1:0] act_min /* 输出激活裁剪下限。 */,
    output wire signed [REG_WIDTH-1:0] act_max /* 输出激活裁剪上限。 */,

    input  wire                         npu_sa_ready /* NPU 可接收新任务。 */,
    input  wire                         npu_done_valid /* 任务完成状态有效。 */,
    output wire                         npu_done_ready /* 可接收任务完成状态。 */,
    input  wire [1:0]                   npu_err_code /* 本次任务错误码。 */,
    input  wire [4:0]                   s16_task_status /* 最近一次十六位空间任务状态。 */,
    output wire                         cfg_zo_perturb_en /* LCV-QZO Phase 0 权重 ±1 扰动使能。 */,
    output wire [1:0]                   cfg_zo_vpu_mode /* LCV-QZO VPU 模式：00 正常，01 EMA，10 UPD。 */,
    output wire                         zo_seed_load_pulse /* LCV-QZO LFSR 种子装载与 L1 清零单拍脉冲。 */,
    output wire                         cfg_zo_rwh_en /* ORCA-QZO 随机化 Walsh-Hadamard 正交扰动使能。 */,
    output wire                         cfg_zo_sr_en /* ORCA-QZO 8 位 LFSR 硬件随机舍入使能。 */,
    output wire                         cfg_zo_ema_nodecay /* ORCA-QZO 交错微批无衰减累积使能。 */,
    output wire                         cfg_zo_cls_en /* ORCA-QZO 按类掩码更新使能。 */,
    output wire [3:0]                   cfg_zo_target_cls /* ORCA-QZO 目标类别索引。 */,
    output wire [3:0]                   cfg_zo_num_classes /* ORCA-QZO 类别总数（0 按 1 处理）。 */,
    output wire [5:0]                   cfg_zo_h_idx /* ORCA-QZO 64 维 Walsh-Hadamard 行索引。 */,
    output wire                         cfg_zo_coord_en /* ORCA-QZO v3.2 单列坐标扰动使能 (SC-BCGE+)。 */,
    output wire                         cfg_zo_mu_sel /* ORCA-QZO v3.2 扰动步长选择：0 为 mu=4，1 为 mu=2。 */,
    output wire [31:0]                  cfg_zo_seed /* LCV-QZO 32 位 LFSR 种子。 */,
    output wire signed [7:0]            cfg_zo_diff_i8 /* LCV-QZO 满量程 INT8 差分标量。 */,
    output wire signed [15:0]           cfg_zo_neg_lr_q8 /* LCV-QZO 负学习率 -eta_Q8。 */,
    input  wire [4:0]                   zo_clz_k_out /* LCV-QZO CLZ24 动态移位量。 */,
    input  wire [31:0]                  zo_l1_abs_acc /* LCV-QZO 32 位 L1 累加值。 */,

    input  wire                         i_cmd_wr_valid /* 命令流预取器内部寄存器写有效。 */,
    input  wire [6:0]                   i_cmd_wr_idx /* 命令流预取器内部寄存器字索引。 */,
    input  wire [31:0]                  i_cmd_wr_data /* 命令流预取器内部寄存器写数据。 */,
    input  wire                         i_cmd_busy /* 命令流预取器执行中。 */,
    input  wire                         i_cmd_done_pulse /* 命令流执行完成单拍脉冲。 */,
    input  wire [1:0]                   i_cmd_err /* 命令流执行错误码。 */,
    input  wire [15:0]                  i_cmd_rem /* 命令流剩余命令数。 */,
    output wire [31:0]                  o_cmd_base_addr /* 命令流基地址。 */,
    output wire [15:0]                  o_cmd_count /* 命令流命令条数。 */,
    output wire                         o_cmd_start_pulse /* 命令流启动单拍脉冲。 */,
    output wire [1:0]                   o_npu_last_err /* 最近一次 NPU 核心错误码。 */,
    output wire                         cfg_fuse_add_en,
    output wire [31:0]                  cfg_fuse_rhs_base,
    output wire signed [8:0]            cfg_fuse_in1_zp,
    output wire signed [8:0]            cfg_fuse_in2_zp,
    output wire signed [7:0]            cfg_fuse_out_zp,
    output wire signed [7:0]            cfg_fuse_act_min,
    output wire signed [7:0]            cfg_fuse_act_max,
    output wire signed [31:0]           cfg_fuse_out_mult,
    output wire [5:0]                   cfg_fuse_s0_shift,
    output wire [5:0]                   cfg_fuse_s1_shift,
    output wire [5:0]                   cfg_fuse_s2_shift,

    output wire                         irq /* NPU 中断请求。 */,
    output wire                         npu_busy /* NPU 正在执行任务。 */
);

    localparam int unsigned STRB_WIDTH = AXIL_DATA_WIDTH / 8;

    // 7 位字地址索引（对应 s_axil_addr[8:2]，要求高 5 位 addr[13:9] == 0）
    localparam logic [6:0] REG_CTRL               = 7'h00; // 0x000
    localparam logic [6:0] REG_STATUS             = 7'h01; // 0x004
    localparam logic [6:0] REG_WB_DATA            = 7'h02; // 0x008
    localparam logic [6:0] REG_LHS_BASE           = 7'h04; // 0x010
    localparam logic [6:0] REG_RHS_BASE           = 7'h05; // 0x014
    localparam logic [6:0] REG_DST_BASE           = 7'h06; // 0x018
    localparam logic [6:0] REG_BIAS_BASE          = 7'h07; // 0x01c
    localparam logic [6:0] REG_K                  = 7'h08; // 0x020
    localparam logic [6:0] REG_N                  = 7'h09; // 0x024
    localparam logic [6:0] REG_M                  = 7'h0a; // 0x028
    localparam logic [6:0] REG_LHS_STRIDE_B       = 7'h0b; // 0x02c
    localparam logic [6:0] REG_RHS_STRIDE_B       = 7'h0c; // 0x030
    localparam logic [6:0] REG_DST_STRIDE_B       = 7'h0d; // 0x034
    localparam logic [6:0] REG_LHS_ZP             = 7'h0e; // 0x038
    localparam logic [6:0] REG_RHS_ZP             = 7'h0f; // 0x03c
    localparam logic [6:0] REG_DST_ZP             = 7'h10; // 0x040
    localparam logic [6:0] REG_Q_MULT             = 7'h11; // 0x044
    localparam logic [6:0] REG_Q_SHIFT            = 7'h12; // 0x048
    localparam logic [6:0] REG_ACT_MIN            = 7'h13; // 0x04c
    localparam logic [6:0] REG_ACT_MAX            = 7'h14; // 0x050
    localparam logic [6:0] REG_IA_REUSE           = 7'h15; // 0x054
    localparam logic [6:0] REG_W_REUSE            = 7'h16; // 0x058
    localparam logic [6:0] REG_DATAFLOW           = 7'h17; // 0x05c
    localparam logic [6:0] REG_ROW_GROUPS         = 7'h18; // 0x060
    localparam logic [6:0] REG_ROW_TAIL_TILES     = 7'h19; // 0x064
    localparam logic [6:0] REG_COL_GROUPS         = 7'h1a; // 0x068
    localparam logic [6:0] REG_COL_TAIL_TILES     = 7'h1b; // 0x06c
    localparam logic [6:0] REG_CONFIG_ABI         = 7'h1c; // 0x070, read-only
    localparam logic [6:0] REG_CONV_INPUT_BASE    = 7'h1d; // 0x074
    localparam logic [6:0] REG_CONV_INPUT_HW      = 7'h1e; // 0x078
    localparam logic [6:0] REG_CONV_CHANNELS      = 7'h1f; // 0x07c
    localparam logic [6:0] REG_CONV_GROUP_OFFSET  = 7'h20; // 0x080
    localparam logic [6:0] REG_CONV_KERNEL_HW     = 7'h21; // 0x084
    localparam logic [6:0] REG_CONV_OUTPUT_HW     = 7'h22; // 0x088
    localparam logic [6:0] REG_CONV_STRIDE_HW     = 7'h23; // 0x08c
    localparam logic [6:0] REG_CONV_DILATION_HW   = 7'h24; // 0x090
    localparam logic [6:0] REG_CONV_PAD_TL        = 7'h25; // 0x094
    localparam logic [6:0] REG_CONV_INPUT_OFFSET  = 7'h26; // 0x098
    localparam logic [6:0] REG_CONV_CAPS          = 7'h27; // 0x09c, read-only
    localparam logic [6:0] REG_VECTOR_OP          = 7'h2c; // 0x0b0
    localparam logic [6:0] REG_VECTOR_LENGTH      = 7'h2d; // 0x0b4
    localparam logic [6:0] REG_VECTOR_CAPS        = 7'h2e; // 0x0b8, read-only
    localparam logic [6:0] REG_POOL_MAX_TAPS      = 7'h32; // 0x0c8, read-only
    localparam logic [6:0] REG_ADD_INPUT1_MULT    = 7'h33; // 0x0cc
    localparam logic [6:0] REG_ADD_INPUT1_SHIFT   = 7'h34; // 0x0d0
    localparam logic [6:0] REG_ADD_INPUT2_MULT    = 7'h35; // 0x0d4
    localparam logic [6:0] REG_ADD_INPUT2_SHIFT   = 7'h36; // 0x0d8
    localparam logic [6:0] REG_ADD_LEFT_SHIFT     = 7'h37; // 0x0dc
    localparam logic [6:0] REG_SOFTMAX_MAX_DEPTH  = 7'h38; // 0x0e0, read-only
    localparam logic [6:0] REG_MATRIX_CAPS        = 7'h39; // 0x0e4, read-only
    localparam logic [6:0] REG_MATRIX_PS_ROWS     = 7'h3a; // 0x0e8, read-only
    localparam logic [6:0] REG_MATRIX_OUTPUT_BANKS = 7'h3b; // 0x0ec, read-only
    localparam logic [6:0] REG_DMA_MAX_BYTES      = 7'h3c; // 0x0f0, read-only
    localparam logic [6:0] REG_AXI_DATA_BITS      = 7'h3d; // 0x0f4, read-only
    localparam logic [6:0] REG_VECTOR_S16_CAPS    = 7'h3e; // 0x0f8, read-only
    localparam logic [6:0] REG_ID                 = 7'h3f; // 0x0fc, read-only
    localparam logic [6:0] REG_SHARED_TOTAL_BYTES = 7'h40; // 0x100, read-only
    localparam logic [6:0] REG_SHARED_BANK_BYTES  = 7'h41; // 0x104, read-only
    localparam logic [6:0] REG_SHARED_IA_BANKS    = 7'h42; // 0x108
    localparam logic [6:0] REG_SHARED_IA_BANK_MASK = 7'h43; // 0x10c, read-only
    localparam logic [6:0] REG_PS_DIRECTORY_ROWS  = 7'h44; // 0x110, read-only
    localparam logic [6:0] REG_VECTOR_S16_STATUS    = 7'h45; // 0x114, read-only
    localparam logic [6:0] REG_SHARED_SCRATCH_BANKS = 7'h46; // 0x118, R/W (0..MAX_SCRATCH_BANKS)
    localparam logic [6:0] REG_SHARED_SCRATCH_BYTES = 7'h47; // 0x11c, read-only
    localparam logic [6:0] REG_PS_CONTROL         = 7'h48; // 0x120
    localparam logic [6:0] REG_PS_CAPS            = 7'h49; // 0x124, read-only
    localparam logic [6:0] REG_PS_POOL_BYTES      = 7'h4d; // 0x134, read-only
    localparam logic [6:0] REG_IA_CACHE_BYTES     = 7'h4e; // 0x138, read-only
    localparam logic [6:0] REG_IM2COL_CACHE_BYTES = 7'h4f; // 0x13c, read-only
    localparam logic [6:0] REG_ZO_CTRL            = 7'h50; // 0x140, R/W + W1P[3]
    localparam logic [6:0] REG_ZO_SEED            = 7'h51; // 0x144, R/W (reset=0x2468_ACE1)
    localparam logic [6:0] REG_ZO_SCALAR          = 7'h52; // 0x148, R/W
    localparam logic [6:0] REG_ZO_CLZ_STAT        = 7'h53; // 0x14c, read-only
    localparam logic [6:0] REG_CMD_BASE_ADDR      = 7'h54; // 0x150, R/W
    localparam logic [6:0] REG_CMD_CTRL           = 7'h55; // 0x154, R/W + W1P[0]
    localparam logic [6:0] REG_CMD_STATUS         = 7'h56; // 0x158, RO + W1C[2]
    localparam logic [6:0] REG_FUSE_CTRL          = 7'h57; // 0x15c, R/W
    localparam logic [6:0] REG_FUSE_RHS_BASE      = 7'h58; // 0x160, R/W
    localparam logic [6:0] REG_FUSE_ZP            = 7'h59; // 0x164, R/W
    localparam logic [6:0] REG_FUSE_OUT_MULT      = 7'h5a; // 0x168, R/W
    localparam logic [6:0] REG_FUSE_OUT_SHIFT     = 7'h5b; // 0x16c, R/W

    localparam logic [REG_WIDTH-1:0] NPU_ID          = 32'h4e50_5531;
    localparam logic [31:0]          ZO_SEED_RESET   = 32'h2468_ACE1;

    localparam bit SHARED_CAPABLE = PS_CAPS[4] &&
        (SHARED_BANK_BYTES == 2048 || SHARED_BANK_BYTES == 4096 || SHARED_BANK_BYTES == 8192) &&
        SHARED_TOTAL_BYTES >= 6 * SHARED_BANK_BYTES &&
        SHARED_TOTAL_BYTES <= 9 * SHARED_BANK_BYTES &&
        SHARED_TOTAL_BYTES % SHARED_BANK_BYTES == 0 && SHARED_IA_BANK_MASK[1];

    // 能力位图限定可保存的银行数量，位宽覆盖所有允许写入的数值。
    localparam int p_shared_count_width =
        (|SHARED_IA_BANK_MASK[31:16]) ? 5 :
        (|SHARED_IA_BANK_MASK[15:8])  ? 4 :
        (|SHARED_IA_BANK_MASK[7:4])   ? 3 :
        (|SHARED_IA_BANK_MASK[3:2])   ? 2 : 1;

    // 内部寄存器存储
    logic                              calc_start_int;
    logic                              cfg_conv_enable_int;
    logic                              cfg_vector_enable_int;
    logic [3:0]                        cfg_vector_op_int;
    logic                              cfg_vector_s16_int;
    logic [31:0]                       cfg_vector_length_int;
    logic signed [31:0]                cfg_add_input1_multiplier_int;
    logic signed [31:0]                cfg_add_input1_shift_int;
    logic signed [31:0]                cfg_add_input2_multiplier_int;
    logic signed [31:0]                cfg_add_input2_shift_int;
    logic signed [31:0]                cfg_add_left_shift_int;
    logic                              cfg_16bits_ia_int;
    logic                              cfg_16x8_int;
    logic                              cfg_dataflow_mode_int;
    logic                              cfg_lhs_tile_packed_int;
    logic                              cfg_rhs_tile_packed_int;
    logic                              use_per_channel_int;
    logic [REG_WIDTH-1:0]              cfg_ia_reuse_num_int;
    logic [REG_WIDTH-1:0]              cfg_w_reuse_num_int;
    logic [REG_WIDTH-1:0]              cfg_row_groups_int;
    logic [REG_WIDTH-1:0]              cfg_row_tail_tiles_int;
    logic [REG_WIDTH-1:0]              cfg_col_groups_int;
    logic [REG_WIDTH-1:0]              cfg_col_tail_tiles_int;
    logic [31:0]                       cfg_ps_control_int;
    localparam int unsigned SHARED_PHYSICAL_BANKS_REG = (SHARED_CAPABLE && SHARED_BANK_BYTES != 0) ?
        (SHARED_TOTAL_BYTES / SHARED_BANK_BYTES) : 0;
    localparam int unsigned LOCAL_SRAM_MAX_BANKS = (SHARED_PHYSICAL_BANKS_REG > (1 + SHARED_MIN_PS_BANKS)) ?
        (SHARED_PHYSICAL_BANKS_REG - 1 - SHARED_MIN_PS_BANKS) : 0;
    localparam int unsigned LOCAL_SRAM_RST_BANKS = (LOCAL_SRAM_DEFAULT_BANKS <= LOCAL_SRAM_MAX_BANKS) ?
        LOCAL_SRAM_DEFAULT_BANKS : LOCAL_SRAM_MAX_BANKS;
    logic [p_shared_count_width-1:0]   cfg_shared_ia_banks_q;
    logic [4:0]                        cfg_shared_scratch_banks_q;
    logic [REG_WIDTH-1:0]              lhs_base_int;
    logic [REG_WIDTH-1:0]              rhs_base_int;
    logic [REG_WIDTH-1:0]              dst_base_int;
    logic [REG_WIDTH-1:0]              bias_base_int;
    logic signed [REG_WIDTH-1:0]       lhs_zp_int;
    logic signed [REG_WIDTH-1:0]       rhs_zp_int;
    logic signed [REG_WIDTH-1:0]       dst_zp_int;
    logic signed [REG_WIDTH-1:0]       q_mult_pt_int;
    logic signed [REG_WIDTH-1:0]       q_shift_pt_int;
    logic [REG_WIDTH-1:0]              k_int;
    logic [REG_WIDTH-1:0]              n_int;
    logic [REG_WIDTH-1:0]              m_int;
    logic [REG_WIDTH-1:0]              lhs_row_stride_b_int;
    logic [REG_WIDTH-1:0]              rhs_col_stride_b_int;
    logic [REG_WIDTH-1:0]              dst_row_stride_b_int;
    logic signed [REG_WIDTH-1:0]       act_min_int;
    logic signed [REG_WIDTH-1:0]       act_max_int;
    logic                              cfg_zo_perturb_en_int;
    logic [1:0]                        cfg_zo_vpu_mode_int;
    logic                              zo_seed_load_pulse_int;
    logic                              cfg_zo_rwh_en_int;
    logic                              cfg_zo_sr_en_int;
    logic                              cfg_zo_ema_nodecay_int;
    logic                              cfg_zo_cls_en_int;
    logic [3:0]                        cfg_zo_target_cls_int;
    logic [3:0]                        cfg_zo_num_classes_int;
    logic [5:0]                        cfg_zo_h_idx_int;
    logic                              cfg_zo_coord_en_int;
    logic                              cfg_zo_mu_sel_int;
    logic [31:0]                       cfg_zo_seed_int;
    logic signed [7:0]                 cfg_zo_diff_i8_int;
    logic signed [15:0]                cfg_zo_neg_lr_q8_int;

    // 卷积配置可写字段寄存器（常量控制位 windowed/prefetch_enable/input_s16 直接固定输出，节省 3 FFs）
    logic [31:0]                       conv_input_base_q;
    logic [15:0]                       conv_input_h_q;
    logic [15:0]                       conv_input_w_q;
    logic [15:0]                       conv_input_c_q;
    logic [15:0]                       conv_group_c_q;
    logic [15:0]                       conv_group_offset_q;
    logic [15:0]                       conv_kernel_h_q;
    logic [15:0]                       conv_kernel_w_q;
    logic [15:0]                       conv_output_h_q;
    logic [15:0]                       conv_output_w_q;
    logic [15:0]                       conv_stride_h_q;
    logic [15:0]                       conv_stride_w_q;
    logic [15:0]                       conv_dilation_h_q;
    logic [15:0]                       conv_dilation_w_q;
    logic [15:0]                       conv_pad_top_q;
    logic [15:0]                       conv_pad_left_q;
    logic signed [15:0]                conv_input_offset_q;
    logic                              conv_bypass_cache_q;

    // AXI-Lite 通道锁存与状态寄存器
    logic [6:0]                        aw_idx_q;
    logic                              aw_in_range_q;
    logic                              awvalid_q;
    logic [AXIL_DATA_WIDTH-1:0]        wdata_q;
    logic [STRB_WIDTH-1:0]             wstrb_q;
    logic                              wvalid_q;
    logic                              bvalid_q;
    logic                              bresp_err_q;
    logic [AXIL_DATA_WIDTH-1:0]        rdata_q;
    logic                              rvalid_q;

    logic [1:0]                        last_done_data_q;
    logic                              irq_enable;
    logic                              done_sticky;
    logic                              npu_busy_q;
    logic [1:0]                        last_err_code;
    logic [31:0]                       cmd_base_addr_q;
    logic [15:0]                       cmd_count_q;
    logic                              cmd_irq_en_q;
    logic                              cmd_start_pulse_q;
    logic                              cmd_done_sticky_q;
    logic                              cfg_fuse_add_en_q;
    logic [31:0]                       cfg_fuse_rhs_base_q;
    logic signed [8:0]                 cfg_fuse_in1_zp_q;
    logic signed [8:0]                 cfg_fuse_in2_zp_q;
    logic signed [7:0]                 cfg_fuse_out_zp_q;
    logic signed [7:0]                 cfg_fuse_act_min_q;
    logic signed [7:0]                 cfg_fuse_act_max_q;
    logic signed [31:0]                cfg_fuse_out_mult_q;
    logic [5:0]                        cfg_fuse_s0_shift_q;
    logic [5:0]                        cfg_fuse_s1_shift_q;
    logic [5:0]                        cfg_fuse_s2_shift_q;

    // 输出端口显式连续赋值
    assign calc_start                = calc_start_int;
    assign cfg_fuse_add_en           = cfg_fuse_add_en_q;
    assign cfg_fuse_rhs_base         = cfg_fuse_rhs_base_q;
    assign cfg_fuse_in1_zp           = cfg_fuse_in1_zp_q;
    assign cfg_fuse_in2_zp           = cfg_fuse_in2_zp_q;
    assign cfg_fuse_out_zp           = cfg_fuse_out_zp_q;
    assign cfg_fuse_act_min          = cfg_fuse_act_min_q;
    assign cfg_fuse_act_max          = cfg_fuse_act_max_q;
    assign cfg_fuse_out_mult         = cfg_fuse_out_mult_q;
    assign cfg_fuse_s0_shift         = cfg_fuse_s0_shift_q;
    assign cfg_fuse_s1_shift         = cfg_fuse_s1_shift_q;
    assign cfg_fuse_s2_shift         = cfg_fuse_s2_shift_q;
    assign cfg_conv_enable           = cfg_conv_enable_int;
    assign cfg_vector_enable         = cfg_vector_enable_int;
    assign cfg_vector_op             = cfg_vector_op_int;
    assign cfg_vector_s16            = cfg_vector_s16_int;
    assign cfg_vector_length         = cfg_vector_length_int;
    assign cfg_add_input1_multiplier = cfg_add_input1_multiplier_int;
    assign cfg_add_input1_shift      = cfg_add_input1_shift_int;
    assign cfg_add_input2_multiplier = cfg_add_input2_multiplier_int;
    assign cfg_add_input2_shift      = cfg_add_input2_shift_int;
    assign cfg_add_left_shift        = cfg_add_left_shift_int;
    conv_im2col_pkg::conv_cfg_t cfg_conv_int;
    always_comb begin
        cfg_conv_int                 = '0;
        cfg_conv_int.input_base      = conv_input_base_q;
        cfg_conv_int.input_h         = conv_input_h_q;
        cfg_conv_int.input_w         = conv_input_w_q;
        cfg_conv_int.input_c         = conv_input_c_q;
        cfg_conv_int.group_c         = conv_group_c_q;
        cfg_conv_int.group_offset    = conv_group_offset_q;
        cfg_conv_int.kernel_h        = conv_kernel_h_q;
        cfg_conv_int.kernel_w        = conv_kernel_w_q;
        cfg_conv_int.output_h        = conv_output_h_q;
        cfg_conv_int.output_w        = conv_output_w_q;
        cfg_conv_int.stride_h        = conv_stride_h_q;
        cfg_conv_int.stride_w        = conv_stride_w_q;
        cfg_conv_int.dilation_h      = conv_dilation_h_q;
        cfg_conv_int.dilation_w      = conv_dilation_w_q;
        cfg_conv_int.pad_top         = conv_pad_top_q;
        cfg_conv_int.pad_left        = conv_pad_left_q;
        cfg_conv_int.input_offset    = conv_input_offset_q;
        cfg_conv_int.bypass_cache    = conv_bypass_cache_q;
        cfg_conv_int.input_s16       = 1'b0;
        cfg_conv_int.windowed        = 1'b1;
        cfg_conv_int.prefetch_enable = 1'b1;
    end
    assign cfg_conv = cfg_conv_int;
    assign cfg_16bits_ia             = cfg_16bits_ia_int;
    assign cfg_16x8                  = cfg_16x8_int;
    assign cfg_dataflow_mode         = cfg_dataflow_mode_int;
    assign cfg_lhs_tile_packed       = cfg_lhs_tile_packed_int;
    assign cfg_rhs_tile_packed       = cfg_rhs_tile_packed_int;
    assign use_per_channel           = use_per_channel_int;
    assign cfg_ia_reuse_num          = cfg_ia_reuse_num_int;
    assign cfg_w_reuse_num           = cfg_w_reuse_num_int;
    assign cfg_row_groups            = cfg_row_groups_int;
    assign cfg_row_tail_tiles        = cfg_row_tail_tiles_int;
    assign cfg_col_groups            = cfg_col_groups_int;
    assign cfg_col_tail_tiles        = cfg_col_tail_tiles_int;
    assign cfg_ps_control            = cfg_ps_control_int;
    assign cfg_shared_ia_banks       = 32'(cfg_shared_ia_banks_q);
    assign cfg_shared_scratch_banks  = SHARED_CAPABLE ? 32'(cfg_shared_scratch_banks_q) : 32'd0;
    assign cfg_shared_scratch_bytes  = SHARED_CAPABLE ? (32'(cfg_shared_scratch_banks_q) * 32'(SHARED_BANK_BYTES)) : 32'd0;
    assign lhs_base                  = lhs_base_int;
    assign rhs_base                  = rhs_base_int;
    assign dst_base                  = dst_base_int;
    assign bias_base                 = bias_base_int;
    assign lhs_zp                    = lhs_zp_int;
    assign rhs_zp                    = rhs_zp_int;
    assign dst_zp                    = dst_zp_int;
    assign q_mult_pt                 = q_mult_pt_int;
    assign q_shift_pt                = q_shift_pt_int;
    assign k                         = k_int;
    assign n                         = n_int;
    assign m                         = m_int;
    assign lhs_row_stride_b          = lhs_row_stride_b_int;
    assign rhs_col_stride_b          = rhs_col_stride_b_int;
    assign dst_row_stride_b          = dst_row_stride_b_int;
    assign act_min                   = act_min_int;
    assign act_max                   = act_max_int;
    assign cfg_zo_perturb_en         = cfg_zo_perturb_en_int;
    assign cfg_zo_vpu_mode           = cfg_zo_vpu_mode_int;
    assign zo_seed_load_pulse        = zo_seed_load_pulse_int;
    assign cfg_zo_rwh_en             = cfg_zo_rwh_en_int;
    assign cfg_zo_sr_en              = cfg_zo_sr_en_int;
    assign cfg_zo_ema_nodecay        = cfg_zo_ema_nodecay_int;
    assign cfg_zo_cls_en             = cfg_zo_cls_en_int;
    assign cfg_zo_target_cls         = cfg_zo_target_cls_int;
    assign cfg_zo_num_classes        = cfg_zo_num_classes_int;
    assign cfg_zo_h_idx              = cfg_zo_h_idx_int;
    assign cfg_zo_coord_en           = cfg_zo_coord_en_int;
    assign cfg_zo_mu_sel             = cfg_zo_mu_sel_int;
    assign cfg_zo_seed               = cfg_zo_seed_int;
    assign cfg_zo_diff_i8            = cfg_zo_diff_i8_int;
    assign cfg_zo_neg_lr_q8          = cfg_zo_neg_lr_q8_int;

    // 共享 AXI-Lite 握手与译码信号
    wire aw_accept = s_axil_awvalid && s_axil_awready;
    wire w_accept  = s_axil_wvalid  && s_axil_wready;
    wire ar_accept = s_axil_arvalid && s_axil_arready;

    wire [AXIL_DATA_WIDTH-1:0] axil_wr_data = wdata_q;
    wire [STRB_WIDTH-1:0]      axil_wr_strb = wstrb_q;
    wire write_commit = !bvalid_q && awvalid_q && wvalid_q;

    wire       axil_wr_in_range = aw_in_range_q;
    wire [6:0] axil_wr_idx      = aw_idx_q;
    wire       rd_in_range      = (s_axil_araddr[13:9] == 5'b0);
    wire [6:0] rd_idx           = s_axil_araddr[8:2];

    wire axil_wr_is_status     = axil_wr_in_range && (axil_wr_idx == REG_STATUS);
    wire axil_wr_is_cmd_status = axil_wr_in_range && (axil_wr_idx == REG_CMD_STATUS);
    wire axil_wr_is_cmd_ctrl   = axil_wr_in_range && (axil_wr_idx == REG_CMD_CTRL);
    wire axil_wr_is_cmd_base   = axil_wr_in_range && (axil_wr_idx == REG_CMD_BASE_ADDR);
    wire axil_cmd_start_reject = axil_wr_is_cmd_ctrl && axil_wr_strb[0] && axil_wr_data[0] &&
                                 (i_cmd_busy || npu_busy_q || !npu_sa_ready);

    /* 命令流内部写端口与 AXI-Lite 写端口复用配置寄存器写通路 */
    wire                       wr_in_range = i_cmd_wr_valid ? 1'b1          : axil_wr_in_range;
    wire [6:0]                 wr_idx      = i_cmd_wr_valid ? i_cmd_wr_idx  : axil_wr_idx;
    wire [AXIL_DATA_WIDTH-1:0] wr_data     = i_cmd_wr_valid ? i_cmd_wr_data : axil_wr_data;
    wire [STRB_WIDTH-1:0]      wr_strb     = i_cmd_wr_valid ? 4'b1111       : axil_wr_strb;

    wire wr_is_ctrl        = wr_in_range && (wr_idx == REG_CTRL);
    wire wr_ctrl_reject    = wr_is_ctrl && wr_strb[0] && wr_data[0] && !npu_sa_ready;
    wire wr_cfg_en         = !npu_busy_q && (i_cmd_wr_valid || (write_commit && !i_cmd_busy && axil_wr_in_range));
    wire ctrl_start_commit = wr_cfg_en && npu_sa_ready && wr_is_ctrl && wr_strb[0] && wr_data[0];

    assign o_cmd_base_addr   = cmd_base_addr_q;
    assign o_cmd_count       = cmd_count_q;
    assign o_cmd_start_pulse = cmd_start_pulse_q;
    assign o_npu_last_err    = last_err_code;

    // 精简共享银行配额合法性检查：直接基于低 5 位与高位非零字节判断，消除 32 位 apply_wstrb
    wire [4:0] shared_ia_banks_next_lo = wr_strb[0] ? wr_data[4:0] : 5'(cfg_shared_ia_banks_q);
    wire       shared_ia_upper_zero    = !(wr_strb[3] && (|wr_data[31:24])) &&
                                         !(wr_strb[2] && (|wr_data[23:16])) &&
                                         !(wr_strb[1] && (|wr_data[15:8]))  &&
                                         !(wr_strb[0] && (|wr_data[7:5]));
    wire shared_allocation_valid = SHARED_CAPABLE && shared_ia_upper_zero &&
                                   SHARED_IA_BANK_MASK[shared_ia_banks_next_lo] &&
                                   ((32'(shared_ia_banks_next_lo) + 32'(cfg_shared_scratch_banks_q) + 32'(SHARED_MIN_PS_BANKS)) <= 32'(SHARED_PHYSICAL_BANKS_REG));

    wire [4:0] scratch_banks_next_lo = wr_strb[0] ? wr_data[4:0] : cfg_shared_scratch_banks_q;
    wire       scratch_upper_zero    = !(wr_strb[3] && (|wr_data[31:24])) &&
                                       !(wr_strb[2] && (|wr_data[23:16])) &&
                                       !(wr_strb[1] && (|wr_data[15:8]))  &&
                                       !(wr_strb[0] && (|wr_data[7:5]));
    wire scratch_allocation_valid    = SHARED_CAPABLE && scratch_upper_zero &&
                                       (32'(scratch_banks_next_lo) <= 32'(LOCAL_SRAM_MAX_BANKS));

    assign s_axil_awready = !awvalid_q && !bvalid_q;
    assign s_axil_wready  = !wvalid_q && !bvalid_q;
    assign s_axil_bresp   = {bresp_err_q, 1'b0};
    assign s_axil_bvalid  = bvalid_q;

    assign s_axil_arready = !rvalid_q;
    assign s_axil_rdata   = rdata_q;
    assign s_axil_rresp   = 2'b00;
    assign s_axil_rvalid  = rvalid_q;

    assign npu_done_ready = 1'b1;
    assign npu_busy       = npu_busy_q;
    assign irq            = (done_sticky && irq_enable) || (cmd_done_sticky_q && cmd_irq_en_q);

    wire [7:0] status_bits = {2'b0, 1'b1, last_err_code, done_sticky, npu_busy_q, npu_sa_ready};

`ifndef ASIC_SYNTHESIS
    // -------------------------------------------------------------------------
    // 64x32 分布式影子存储，统一收敛全部 44 个纯 RW 配置寄存器读回（含 VECTOR_OP 与 ZO_CTRL/SEED/SCALAR）。
    // 利用空闲槽位 0x00..0x03 映射 0x50/0x51/0x52/0x48，零额外 RAM64M 开销；
    // 通过 shadow_written_q 精确保持复位初值（含 REG_ZO_SEED = 0x2468_ACE1）与字节写使能语义。
    // ASIC_SYNTHESIS 下关闭该路径以避免冗余 FF。
    // -------------------------------------------------------------------------
    logic [7:0]  shadow_ram_b0 [0:63];
    logic [7:0]  shadow_ram_b1 [0:63];
    logic [7:0]  shadow_ram_b2 [0:63];
    logic [7:0]  shadow_ram_b3 [0:63];
    logic [63:0] shadow_written_q;

    function automatic logic is_shadow_reg(input logic [6:0] idx);
        case (idx)
            REG_LHS_BASE, REG_RHS_BASE, REG_DST_BASE, REG_BIAS_BASE,
            REG_K, REG_N, REG_M, REG_LHS_STRIDE_B,
            REG_RHS_STRIDE_B, REG_DST_STRIDE_B, REG_LHS_ZP, REG_RHS_ZP,
            REG_DST_ZP, REG_Q_MULT, REG_Q_SHIFT, REG_ACT_MIN,
            REG_ACT_MAX, REG_IA_REUSE, REG_W_REUSE,
            REG_ROW_GROUPS, REG_ROW_TAIL_TILES, REG_COL_GROUPS, REG_COL_TAIL_TILES,
            REG_CONV_INPUT_BASE, REG_CONV_INPUT_HW, REG_CONV_CHANNELS, REG_CONV_GROUP_OFFSET,
            REG_CONV_KERNEL_HW, REG_CONV_OUTPUT_HW, REG_CONV_STRIDE_HW, REG_CONV_DILATION_HW,
            REG_CONV_PAD_TL, REG_CONV_INPUT_OFFSET,
            REG_VECTOR_OP, REG_VECTOR_LENGTH,
            REG_ADD_INPUT1_MULT, REG_ADD_INPUT1_SHIFT, REG_ADD_INPUT2_MULT,
            REG_ADD_INPUT2_SHIFT, REG_ADD_LEFT_SHIFT,
            REG_PS_CONTROL,
            REG_ZO_CTRL, REG_ZO_SEED, REG_ZO_SCALAR:
                is_shadow_reg = 1'b1;
            default:
                is_shadow_reg = 1'b0;
        endcase
    endfunction

    // 将高位寄存器地址（0x48, 0x50..0x52）折叠到空闲槽位 0x03, 0x00..0x02
    function automatic logic [5:0] shadow_slot(input logic [6:0] idx);
        case (idx)
            REG_ZO_CTRL:    shadow_slot = 6'h00;
            REG_ZO_SEED:    shadow_slot = 6'h01;
            REG_ZO_SCALAR:  shadow_slot = 6'h02;
            REG_PS_CONTROL: shadow_slot = 6'h03;
            default:        shadow_slot = idx[5:0];
        endcase
    endfunction

    wire       wr_shadow_hit   = wr_in_range && is_shadow_reg(wr_idx);
    wire [5:0] wr_shadow_idx   = shadow_slot(wr_idx);
    wire       shadow_wr_fire  = wr_cfg_en && wr_shadow_hit;
    wire       shadow_first_wr = !shadow_written_q[wr_shadow_idx];

    // 写侧预掩码：确保影子 RAM 存储精确读回位形，读侧无需针对稀疏/W1P 字段额外译码
    logic [31:0] shadow_wr_data;
    logic [31:0] shadow_rst_val;
    always_comb begin
        shadow_wr_data = wr_data;
        shadow_rst_val = 32'd0;
        case (wr_idx)
            REG_CONV_GROUP_OFFSET: shadow_wr_data = {16'd0, wr_data[15:0]};
            REG_VECTOR_OP:         shadow_wr_data = {23'd0, wr_data[8], 4'd0, wr_data[3:0]};
            REG_ZO_CTRL:           shadow_wr_data = {8'd0, wr_data[23:4], 1'b0, wr_data[2:0]};
            REG_ZO_SEED:           shadow_rst_val = ZO_SEED_RESET;
            REG_ZO_SCALAR:         shadow_wr_data = {8'd0, wr_data[23:0]};
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (shadow_wr_fire) begin
            if (wr_strb[0] || shadow_first_wr)
                shadow_ram_b0[wr_shadow_idx] <= wr_strb[0] ? shadow_wr_data[7:0]   : shadow_rst_val[7:0];
            if (wr_strb[1] || shadow_first_wr)
                shadow_ram_b1[wr_shadow_idx] <= wr_strb[1] ? shadow_wr_data[15:8]  : shadow_rst_val[15:8];
            if (wr_strb[2] || shadow_first_wr)
                shadow_ram_b2[wr_shadow_idx] <= wr_strb[2] ? shadow_wr_data[23:16] : shadow_rst_val[23:16];
            if (wr_strb[3] || shadow_first_wr)
                shadow_ram_b3[wr_shadow_idx] <= wr_strb[3] ? shadow_wr_data[31:24] : shadow_rst_val[31:24];
        end
    end

    wire        rd_shadow_hit     = rd_in_range && is_shadow_reg(rd_idx);
    wire [5:0]  rd_shadow_idx     = shadow_slot(rd_idx);
    wire        rd_shadow_valid   = rd_shadow_hit && shadow_written_q[rd_shadow_idx];
    wire [31:0] shadow_rd_raw     = {shadow_ram_b3[rd_shadow_idx], shadow_ram_b2[rd_shadow_idx],
                                     shadow_ram_b1[rd_shadow_idx], shadow_ram_b0[rd_shadow_idx]};
    wire [31:0] shadow_rd_default = (rd_idx == REG_ZO_SEED) ? ZO_SEED_RESET : 32'd0;
    wire [31:0] shadow_rd_word    = rd_shadow_valid ? shadow_rd_raw : shadow_rd_default;
`endif

    wire [31:0] shared_scratch_bytes = SHARED_CAPABLE ?
        (32'(cfg_shared_scratch_banks_q) * 32'(SHARED_BANK_BYTES)) : 32'd0;
    wire [31:0] effective_shared_banks = SHARED_CAPABLE ?
        (32'(SHARED_PHYSICAL_BANKS_REG) - 32'(cfg_shared_scratch_banks_q)) : 32'd0;
    wire [31:0] effective_shared_total_bytes = SHARED_CAPABLE ?
        (32'(SHARED_TOTAL_BYTES) - shared_scratch_bytes) : 32'd0;
    // 8 KiB 物理块下 1 块已提供 8 KiB IA（ia_reuse=8，匹配 128 行输出环上限）；限制广播掩码避免旧驱动调度超环深的 ia_reuse
    localparam bit SHARED_IA_MULTI_BANK_OK = (SHARED_BANK_BYTES < 8192);
    wire [31:0] effective_shared_ia_mask = SHARED_CAPABLE ? {
        27'd0,
        (SHARED_IA_MULTI_BANK_OK && SHARED_IA_BANK_MASK[4] && ((32'd4 + 32'(cfg_shared_scratch_banks_q) + 32'(SHARED_MIN_PS_BANKS)) <= 32'(SHARED_PHYSICAL_BANKS_REG))),
        1'b0,
        (SHARED_IA_MULTI_BANK_OK && SHARED_IA_BANK_MASK[2] && ((32'd2 + 32'(cfg_shared_scratch_banks_q) + 32'(SHARED_MIN_PS_BANKS)) <= 32'(SHARED_PHYSICAL_BANKS_REG))),
        (SHARED_IA_BANK_MASK[1] && ((32'd1 + 32'(cfg_shared_scratch_banks_q) + 32'(SHARED_MIN_PS_BANKS)) <= 32'(SHARED_PHYSICAL_BANKS_REG))),
        1'b0
    } : 32'd0;
    wire        effective_shared_mode_en = SHARED_CAPABLE && (SHARED_BANK_BYTES < 8192) && (effective_shared_banks >= 32'd6);
    wire [31:0] effective_ps_caps = {PS_CAPS[31:5], (PS_CAPS[4] && effective_shared_mode_en), PS_CAPS[3:0]};
    wire [31:0] shared_ia_bytes = SHARED_CAPABLE ?
        (32'(cfg_shared_ia_banks_q) * 32'(SHARED_BANK_BYTES)) : 32'(IA_CACHE_BYTES);
    wire [31:0] shared_ps_bytes = SHARED_CAPABLE ?
        (32'(SHARED_TOTAL_BYTES) - shared_scratch_bytes - shared_ia_bytes) : 32'(PS_POOL_BYTES);

    // AXI-Lite 读回多路复用（FPGA 模式下纯 RW 寄存器全部收敛至 shadow_ram，仅保留极小规模状态/只读能力字直读）
    logic [AXIL_DATA_WIDTH-1:0] read_data_next;
    always_comb begin
        read_data_next = '0;
`ifndef ASIC_SYNTHESIS
        if (rd_shadow_hit) begin
            if (rd_idx == REG_CONV_INPUT_OFFSET)
                read_data_next = {{16{shadow_rd_word[15]}}, shadow_rd_word[15:0]};
            else
                read_data_next = shadow_rd_word;
        end else
`endif
        if (rd_in_range) begin
            case (rd_idx)
`ifdef ASIC_SYNTHESIS
                REG_LHS_BASE:          read_data_next = lhs_base_int;
                REG_RHS_BASE:          read_data_next = rhs_base_int;
                REG_DST_BASE:          read_data_next = dst_base_int;
                REG_BIAS_BASE:         read_data_next = bias_base_int;
                REG_K:                 read_data_next = k_int;
                REG_N:                 read_data_next = n_int;
                REG_M:                 read_data_next = m_int;
                REG_LHS_STRIDE_B:      read_data_next = lhs_row_stride_b_int;
                REG_RHS_STRIDE_B:      read_data_next = rhs_col_stride_b_int;
                REG_DST_STRIDE_B:      read_data_next = dst_row_stride_b_int;
                REG_LHS_ZP:            read_data_next = lhs_zp_int;
                REG_RHS_ZP:            read_data_next = rhs_zp_int;
                REG_DST_ZP:            read_data_next = dst_zp_int;
                REG_Q_MULT:            read_data_next = q_mult_pt_int;
                REG_Q_SHIFT:           read_data_next = q_shift_pt_int;
                REG_ACT_MIN:           read_data_next = act_min_int;
                REG_ACT_MAX:           read_data_next = act_max_int;
                REG_IA_REUSE:          read_data_next = cfg_ia_reuse_num_int;
                REG_W_REUSE:           read_data_next = cfg_w_reuse_num_int;
                REG_ROW_GROUPS:        read_data_next = cfg_row_groups_int;
                REG_ROW_TAIL_TILES:    read_data_next = cfg_row_tail_tiles_int;
                REG_COL_GROUPS:        read_data_next = cfg_col_groups_int;
                REG_COL_TAIL_TILES:    read_data_next = cfg_col_tail_tiles_int;
                REG_CONV_INPUT_BASE:   read_data_next = conv_input_base_q;
                REG_CONV_INPUT_HW:     read_data_next = {conv_input_w_q, conv_input_h_q};
                REG_CONV_CHANNELS:     read_data_next = {conv_group_c_q, conv_input_c_q};
                REG_CONV_GROUP_OFFSET: read_data_next = {16'b0, conv_group_offset_q};
                REG_CONV_KERNEL_HW:    read_data_next = {conv_kernel_w_q, conv_kernel_h_q};
                REG_CONV_OUTPUT_HW:    read_data_next = {conv_output_w_q, conv_output_h_q};
                REG_CONV_STRIDE_HW:    read_data_next = {conv_stride_w_q, conv_stride_h_q};
                REG_CONV_DILATION_HW:  read_data_next = {conv_dilation_w_q, conv_dilation_h_q};
                REG_CONV_PAD_TL:       read_data_next = {conv_pad_left_q, conv_pad_top_q};
                REG_CONV_INPUT_OFFSET: read_data_next = {{16{conv_input_offset_q[15]}}, conv_input_offset_q};
                REG_VECTOR_OP:         read_data_next = {23'b0, cfg_vector_s16_int, 4'b0, cfg_vector_op_int};
                REG_VECTOR_LENGTH:     read_data_next = cfg_vector_length_int;
                REG_ADD_INPUT1_MULT:   read_data_next = cfg_add_input1_multiplier_int;
                REG_ADD_INPUT1_SHIFT:  read_data_next = cfg_add_input1_shift_int;
                REG_ADD_INPUT2_MULT:   read_data_next = cfg_add_input2_multiplier_int;
                REG_ADD_INPUT2_SHIFT:  read_data_next = cfg_add_input2_shift_int;
                REG_ADD_LEFT_SHIFT:    read_data_next = cfg_add_left_shift_int;
                REG_PS_CONTROL:        read_data_next = cfg_ps_control_int;
                REG_ZO_CTRL:           read_data_next = {8'd0, cfg_zo_mu_sel_int, cfg_zo_coord_en_int, cfg_zo_h_idx_int,
                                                         cfg_zo_num_classes_int, cfg_zo_target_cls_int,
                                                         cfg_zo_cls_en_int, cfg_zo_ema_nodecay_int, cfg_zo_sr_en_int, cfg_zo_rwh_en_int,
                                                         1'b0, cfg_zo_vpu_mode_int, cfg_zo_perturb_en_int};
                REG_ZO_SEED:           read_data_next = cfg_zo_seed_int;
                REG_ZO_SCALAR:         read_data_next = {8'd0, cfg_zo_neg_lr_q8_int, cfg_zo_diff_i8_int};
`endif
                REG_CTRL:              read_data_next = {21'b0, cfg_rhs_tile_packed_int, cfg_lhs_tile_packed_int,
                                                         cfg_vector_enable_int, conv_bypass_cache_q,
                                                         cfg_conv_enable_int, cfg_16x8_int, irq_enable,
                                                         cfg_dataflow_mode_int, use_per_channel_int, cfg_16bits_ia_int, 1'b0};
                REG_STATUS:            read_data_next = {24'b0, status_bits};
                REG_WB_DATA:           read_data_next = {30'b0, last_done_data_q};
                REG_DATAFLOW:          read_data_next = {31'b0, cfg_dataflow_mode_int};
                REG_CONFIG_ABI:        read_data_next = 32'd2;
                REG_CONV_CAPS:         read_data_next = CONV_CAPABLE ?
                                                        (32'h0001_0003 | (CONV_IS_CAPABLE ? 32'h0000_0004 : 32'b0)) : 32'b0;
                REG_VECTOR_CAPS:       read_data_next = VECTOR_ENGINE_CAPABLE ?
                                                        {8'd1, 8'(DW_MAX_TAPS), 8'(VECTOR_PE_COUNT), 8'hff} : 32'd0;
                REG_POOL_MAX_TAPS:     read_data_next = VECTOR_ENGINE_CAPABLE ? 32'(POOL_MAX_TAPS) : 32'd0;
                REG_SOFTMAX_MAX_DEPTH: read_data_next = VECTOR_ENGINE_CAPABLE ? 32'(SOFTMAX_MAX_DEPTH) : 32'd0;
                REG_MATRIX_CAPS:       read_data_next = {8'(MATRIX_SIZE), 8'(MATRIX_PS_FRAMES),
                                                         8'(MATRIX_IA_CACHE_BLOCKS),
                                                         8'((MATRIX_LAYOUT_CAPABLE ? 3 : 0) |
                                                            (MATRIX_IS_CAPABLE ? 4 : 0))};
                REG_MATRIX_PS_ROWS:    read_data_next = MATRIX_PS_ROWS;
                REG_MATRIX_OUTPUT_BANKS: read_data_next = {16'(MATRIX_S16_BANKS), 16'(MATRIX_S8_BANKS)};
                REG_DMA_MAX_BYTES:     read_data_next = DMA_MAX_BYTES;
                REG_AXI_DATA_BITS:     read_data_next = AXI_DATA_BITS;
                REG_VECTOR_S16_CAPS:   read_data_next = {30'd0, {2{VECTOR_S16_SPATIAL_CAPABLE}}};
                REG_ID:                read_data_next = NPU_ID;
                REG_SHARED_TOTAL_BYTES: read_data_next = effective_shared_total_bytes;
                REG_SHARED_BANK_BYTES: read_data_next = SHARED_CAPABLE ? 32'(SHARED_BANK_BYTES) : 32'd0;
                REG_SHARED_IA_BANKS:   read_data_next = 32'(cfg_shared_ia_banks_q);
                REG_SHARED_IA_BANK_MASK: read_data_next = effective_shared_ia_mask;
                REG_PS_DIRECTORY_ROWS: read_data_next = SHARED_CAPABLE ? 32'(PS_DIRECTORY_ROWS) : 32'd0;
                REG_VECTOR_S16_STATUS:    read_data_next = {27'd0, s16_task_status};
                REG_SHARED_SCRATCH_BANKS: read_data_next = SHARED_CAPABLE ? 32'(cfg_shared_scratch_banks_q) : 32'd0;
                REG_SHARED_SCRATCH_BYTES: read_data_next = shared_scratch_bytes;
                REG_PS_CAPS:           read_data_next = effective_ps_caps;
                REG_PS_POOL_BYTES:     read_data_next = shared_ps_bytes;
                REG_IA_CACHE_BYTES:    read_data_next = shared_ia_bytes;
                REG_IM2COL_CACHE_BYTES: read_data_next = CONV_CAPABLE ? 32'(CONV_CACHE_BYTES) : 32'd0;
                // Bits [31:5] carry upper 27 bits of L1 abs acc; bits [4:0] carry CLZ24 k_int.
                REG_ZO_CLZ_STAT:       read_data_next = {zo_l1_abs_acc[31:5], zo_clz_k_out};
                REG_CMD_BASE_ADDR:     read_data_next = cmd_base_addr_q;
                REG_CMD_CTRL:          read_data_next = {cmd_count_q, 14'd0, cmd_irq_en_q, 1'b0};
                REG_FUSE_CTRL:         read_data_next = {cfg_fuse_act_max_q, cfg_fuse_act_min_q, cfg_fuse_out_zp_q, 7'd0, cfg_fuse_add_en_q};
                REG_FUSE_RHS_BASE:     read_data_next = cfg_fuse_rhs_base_q;
                REG_FUSE_ZP:           read_data_next = {7'd0, cfg_fuse_in2_zp_q, 7'd0, cfg_fuse_in1_zp_q};
                REG_FUSE_OUT_MULT:     read_data_next = cfg_fuse_out_mult_q;
                REG_FUSE_OUT_SHIFT:    read_data_next = {10'd0, cfg_fuse_s2_shift_q, 2'd0, cfg_fuse_s1_shift_q, 2'd0, cfg_fuse_s0_shift_q};
                REG_CMD_STATUS:        read_data_next = {i_cmd_rem, 10'd0, 1'b1, i_cmd_err, cmd_done_sticky_q,
                                                         i_cmd_busy, (!i_cmd_busy && !npu_busy_q && npu_sa_ready)};
                default:               read_data_next = '0;
            endcase
        end
    end

    // 时序写通路：统一采用按字节 wr_strb[b] 使能写风格，直接映射至 FF 时钟使能端（CE），消除全部 43 处 apply_wstrb 32 位反馈 MUX
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_idx_q                      <= 7'd0;
            aw_in_range_q                 <= 1'b0;
            awvalid_q                     <= 1'b0;
            wdata_q                       <= '0;
            wstrb_q                       <= '0;
            wvalid_q                      <= 1'b0;
            bvalid_q                      <= 1'b0;
            bresp_err_q                   <= 1'b0;
            rdata_q                       <= '0;
            rvalid_q                      <= 1'b0;
`ifndef ASIC_SYNTHESIS
            shadow_written_q              <= 64'd0;
`endif
            lhs_base_int                  <= '0;
            rhs_base_int                  <= '0;
            dst_base_int                  <= '0;
            bias_base_int                 <= '0;
            k_int                         <= '0;
            n_int                         <= '0;
            m_int                         <= '0;
            lhs_row_stride_b_int          <= '0;
            rhs_col_stride_b_int          <= '0;
            dst_row_stride_b_int          <= '0;
            lhs_zp_int                    <= '0;
            rhs_zp_int                    <= '0;
            dst_zp_int                    <= '0;
            q_mult_pt_int                 <= '0;
            q_shift_pt_int                <= '0;
            act_min_int                   <= '0;
            act_max_int                   <= '0;
            cfg_16bits_ia_int             <= 1'b0;
            cfg_conv_enable_int           <= 1'b0;
            cfg_vector_enable_int         <= 1'b0;
            cfg_vector_op_int             <= '0;
            cfg_vector_s16_int            <= 1'b0;
            cfg_vector_length_int         <= '0;
            cfg_add_input1_multiplier_int <= '0;
            cfg_add_input1_shift_int      <= '0;
            cfg_add_input2_multiplier_int <= '0;
            cfg_add_input2_shift_int      <= '0;
            cfg_add_left_shift_int        <= '0;
            conv_input_base_q             <= 32'd0;
            conv_input_h_q                <= 16'd0;
            conv_input_w_q                <= 16'd0;
            conv_input_c_q                <= 16'd0;
            conv_group_c_q                <= 16'd0;
            conv_group_offset_q           <= 16'd0;
            conv_kernel_h_q               <= 16'd0;
            conv_kernel_w_q               <= 16'd0;
            conv_output_h_q               <= 16'd0;
            conv_output_w_q               <= 16'd0;
            conv_stride_h_q               <= 16'd0;
            conv_stride_w_q               <= 16'd0;
            conv_dilation_h_q             <= 16'd0;
            conv_dilation_w_q             <= 16'd0;
            conv_pad_top_q                <= 16'd0;
            conv_pad_left_q               <= 16'd0;
            conv_input_offset_q           <= 16'sd0;
            conv_bypass_cache_q           <= 1'b0;
            last_err_code                 <= 2'b00;
            cfg_16x8_int                  <= 1'b0;
            cfg_dataflow_mode_int         <= 1'b0;
            cfg_lhs_tile_packed_int       <= 1'b0;
            cfg_rhs_tile_packed_int       <= 1'b0;
            use_per_channel_int           <= 1'b0;
            irq_enable                    <= 1'b0;
            cfg_ia_reuse_num_int          <= '0;
            cfg_w_reuse_num_int           <= '0;
            cfg_row_groups_int            <= '0;
            cfg_row_tail_tiles_int        <= '0;
            cfg_col_groups_int            <= '0;
            cfg_col_tail_tiles_int        <= '0;
            cfg_ps_control_int            <= 32'd0;
            cfg_shared_ia_banks_q         <= SHARED_CAPABLE ? p_shared_count_width'(1) : '0;
            cfg_shared_scratch_banks_q    <= SHARED_CAPABLE ? 5'(LOCAL_SRAM_RST_BANKS) : 5'd0;
            calc_start_int                <= 1'b0;
            cfg_zo_perturb_en_int         <= 1'b0;
            cfg_zo_vpu_mode_int           <= 2'b00;
            zo_seed_load_pulse_int        <= 1'b0;
            cfg_zo_rwh_en_int             <= 1'b0;
            cfg_zo_sr_en_int              <= 1'b0;
            cfg_zo_ema_nodecay_int        <= 1'b0;
            cfg_zo_cls_en_int             <= 1'b0;
            cfg_zo_target_cls_int         <= 4'd0;
            cfg_zo_num_classes_int        <= 4'd0;
            cfg_zo_h_idx_int              <= 6'd0;
            cfg_zo_coord_en_int           <= 1'b0;
            cfg_zo_mu_sel_int             <= 1'b0;
            cfg_zo_seed_int               <= ZO_SEED_RESET;
            cfg_zo_diff_i8_int            <= 8'sd0;
            cfg_zo_neg_lr_q8_int          <= 16'sd0;
            npu_busy_q                    <= 1'b0;
            done_sticky                   <= 1'b0;
            last_done_data_q              <= 2'b00;
            cmd_base_addr_q               <= 32'd0;
            cmd_count_q                   <= 16'd0;
            cmd_irq_en_q                  <= 1'b0;
            cmd_start_pulse_q             <= 1'b0;
            cmd_done_sticky_q             <= 1'b0;
            cfg_fuse_add_en_q             <= 1'b0;
            cfg_fuse_rhs_base_q           <= 32'd0;
            cfg_fuse_in1_zp_q             <= 9'sd0;
            cfg_fuse_in2_zp_q             <= 9'sd0;
            cfg_fuse_out_zp_q             <= 8'sd0;
            cfg_fuse_act_min_q            <= -8'sd128;
            cfg_fuse_act_max_q            <= 8'sd127;
            cfg_fuse_out_mult_q           <= 32'sd0;
            cfg_fuse_s0_shift_q           <= 6'd0;
            cfg_fuse_s1_shift_q           <= 6'd0;
            cfg_fuse_s2_shift_q           <= 6'd0;
        end else begin
            calc_start_int         <= 1'b0;
            zo_seed_load_pulse_int <= 1'b0;
            cmd_start_pulse_q      <= 1'b0;

            if (s_axil_bready && bvalid_q) begin
                bvalid_q <= 1'b0;
            end

            if (aw_accept) begin
                aw_idx_q      <= s_axil_awaddr[8:2];
                aw_in_range_q <= (s_axil_awaddr[13:9] == 5'b0);
                awvalid_q     <= 1'b1;
            end

            if (w_accept) begin
                wdata_q  <= s_axil_wdata;
                wstrb_q  <= s_axil_wstrb;
                wvalid_q <= 1'b1;
            end

`ifndef ASIC_SYNTHESIS
            if (shadow_wr_fire) begin
                for (int s = 0; s < 64; s++) begin
                    if (wr_shadow_idx == 6'(s)) begin
                        shadow_written_q[s] <= 1'b1;
                    end
                end
            end
`endif

            if (write_commit) begin
                awvalid_q <= 1'b0;
                wvalid_q  <= 1'b0;
                bvalid_q  <= 1'b1;

                // 仅在忙时写非 STATUS/CMD_STATUS、空闲时非法启动或共享银行配额非法时返回 SLVERR (2'b10)
                bresp_err_q <= ((npu_busy_q || i_cmd_busy) && !axil_wr_is_status && !axil_wr_is_cmd_status) ||
                               (!npu_busy_q && !i_cmd_busy && axil_wr_in_range && (axil_wr_idx == REG_CTRL) && axil_wr_strb[0] && axil_wr_data[0] && !npu_sa_ready) ||
                               axil_cmd_start_reject ||
                               (!npu_busy_q && !i_cmd_busy && axil_wr_in_range && (axil_wr_idx == REG_SHARED_IA_BANKS) && !shared_allocation_valid) ||
                               (!npu_busy_q && !i_cmd_busy && axil_wr_in_range && (axil_wr_idx == REG_SHARED_SCRATCH_BANKS) && !scratch_allocation_valid);

                // STATUS / CMD_STATUS W1C 在任务执行期间保持可用
                if (axil_wr_is_status && axil_wr_strb[0] && axil_wr_data[2]) begin
                    done_sticky <= 1'b0;
                end
                if (axil_wr_is_cmd_status && axil_wr_strb[0] && axil_wr_data[2]) begin
                    cmd_done_sticky_q <= 1'b0;
                end

                if (!npu_busy_q && !i_cmd_busy) begin
                    if (axil_wr_is_cmd_base) begin
                        if (axil_wr_strb[0]) cmd_base_addr_q[7:0]   <= axil_wr_data[7:0];
                        if (axil_wr_strb[1]) cmd_base_addr_q[15:8]  <= axil_wr_data[15:8];
                        if (axil_wr_strb[2]) cmd_base_addr_q[23:16] <= axil_wr_data[23:16];
                        if (axil_wr_strb[3]) cmd_base_addr_q[31:24] <= axil_wr_data[31:24];
                    end else if (axil_wr_is_cmd_ctrl && !axil_cmd_start_reject) begin
                        if (axil_wr_strb[0]) cmd_irq_en_q <= axil_wr_data[1];
                        if (axil_wr_strb[2]) cmd_count_q[7:0]  <= axil_wr_data[23:16];
                        if (axil_wr_strb[3]) cmd_count_q[15:8] <= axil_wr_data[31:24];
                        if (axil_wr_strb[0] && axil_wr_data[0]) begin
                            cmd_start_pulse_q <= 1'b1;
                            cmd_done_sticky_q <= 1'b0;
                        end
                    end
                end
            end

            if (i_cmd_done_pulse) begin
                cmd_done_sticky_q <= 1'b1;
            end

            if (wr_cfg_en) begin
                case (wr_idx)
                    REG_CTRL: begin
                        if (!wr_ctrl_reject) begin
                            if (wr_strb[1]) begin
                                cfg_vector_enable_int   <= wr_data[8];
                                cfg_lhs_tile_packed_int <= wr_data[9];
                                cfg_rhs_tile_packed_int <= wr_data[10];
                            end
                            if (wr_strb[0]) begin
                                cfg_16bits_ia_int     <= wr_data[1];
                                use_per_channel_int   <= wr_data[2];
                                cfg_dataflow_mode_int <= wr_data[3];
                                irq_enable            <= wr_data[4];
                                cfg_16x8_int          <= wr_data[5];
                                cfg_conv_enable_int   <= wr_data[6];
                                conv_bypass_cache_q   <= wr_data[7];
                                if (wr_data[0]) begin
                                    calc_start_int <= 1'b1;
                                    npu_busy_q     <= 1'b1;
                                    done_sticky    <= 1'b0;
                                    last_err_code  <= 2'b00;
                                end
                            end
                        end
                    end
                    REG_LHS_BASE: begin
                        if (wr_strb[0]) lhs_base_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) lhs_base_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) lhs_base_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) lhs_base_int[31:24] <= wr_data[31:24];
                    end
                    REG_RHS_BASE: begin
                        if (wr_strb[0]) rhs_base_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) rhs_base_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) rhs_base_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) rhs_base_int[31:24] <= wr_data[31:24];
                    end
                    REG_DST_BASE: begin
                        if (wr_strb[0]) dst_base_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) dst_base_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) dst_base_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) dst_base_int[31:24] <= wr_data[31:24];
                    end
                    REG_BIAS_BASE: begin
                        if (wr_strb[0]) bias_base_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) bias_base_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) bias_base_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) bias_base_int[31:24] <= wr_data[31:24];
                    end
                    REG_K: begin
                        if (wr_strb[0]) k_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) k_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) k_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) k_int[31:24] <= wr_data[31:24];
                    end
                    REG_N: begin
                        if (wr_strb[0]) n_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) n_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) n_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) n_int[31:24] <= wr_data[31:24];
                    end
                    REG_M: begin
                        if (wr_strb[0]) m_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) m_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) m_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) m_int[31:24] <= wr_data[31:24];
                    end
                    REG_LHS_STRIDE_B: begin
                        if (wr_strb[0]) lhs_row_stride_b_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) lhs_row_stride_b_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) lhs_row_stride_b_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) lhs_row_stride_b_int[31:24] <= wr_data[31:24];
                    end
                    REG_RHS_STRIDE_B: begin
                        if (wr_strb[0]) rhs_col_stride_b_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) rhs_col_stride_b_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) rhs_col_stride_b_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) rhs_col_stride_b_int[31:24] <= wr_data[31:24];
                    end
                    REG_DST_STRIDE_B: begin
                        if (wr_strb[0]) dst_row_stride_b_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) dst_row_stride_b_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) dst_row_stride_b_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) dst_row_stride_b_int[31:24] <= wr_data[31:24];
                    end
                    REG_LHS_ZP: begin
                        if (wr_strb[0]) lhs_zp_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) lhs_zp_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) lhs_zp_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) lhs_zp_int[31:24] <= wr_data[31:24];
                    end
                    REG_RHS_ZP: begin
                        if (wr_strb[0]) rhs_zp_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) rhs_zp_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) rhs_zp_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) rhs_zp_int[31:24] <= wr_data[31:24];
                    end
                    REG_DST_ZP: begin
                        if (wr_strb[0]) dst_zp_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) dst_zp_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) dst_zp_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) dst_zp_int[31:24] <= wr_data[31:24];
                    end
                    REG_Q_MULT: begin
                        if (wr_strb[0]) q_mult_pt_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) q_mult_pt_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) q_mult_pt_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) q_mult_pt_int[31:24] <= wr_data[31:24];
                    end
                    REG_Q_SHIFT: begin
                        if (wr_strb[0]) q_shift_pt_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) q_shift_pt_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) q_shift_pt_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) q_shift_pt_int[31:24] <= wr_data[31:24];
                    end
                    REG_ACT_MIN: begin
                        if (wr_strb[0]) act_min_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) act_min_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) act_min_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) act_min_int[31:24] <= wr_data[31:24];
                    end
                    REG_ACT_MAX: begin
                        if (wr_strb[0]) act_max_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) act_max_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) act_max_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) act_max_int[31:24] <= wr_data[31:24];
                    end
                    REG_IA_REUSE: begin
                        if (wr_strb[0]) cfg_ia_reuse_num_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_ia_reuse_num_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_ia_reuse_num_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_ia_reuse_num_int[31:24] <= wr_data[31:24];
                    end
                    REG_W_REUSE: begin
                        if (wr_strb[0]) cfg_w_reuse_num_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_w_reuse_num_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_w_reuse_num_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_w_reuse_num_int[31:24] <= wr_data[31:24];
                    end
                    REG_DATAFLOW: begin
                        if (wr_strb[0]) cfg_dataflow_mode_int <= wr_data[0];
                    end
                    REG_ROW_GROUPS: begin
                        if (wr_strb[0]) cfg_row_groups_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_row_groups_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_row_groups_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_row_groups_int[31:24] <= wr_data[31:24];
                    end
                    REG_ROW_TAIL_TILES: begin
                        if (wr_strb[0]) cfg_row_tail_tiles_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_row_tail_tiles_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_row_tail_tiles_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_row_tail_tiles_int[31:24] <= wr_data[31:24];
                    end
                    REG_COL_GROUPS: begin
                        if (wr_strb[0]) cfg_col_groups_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_col_groups_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_col_groups_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_col_groups_int[31:24] <= wr_data[31:24];
                    end
                    REG_COL_TAIL_TILES: begin
                        if (wr_strb[0]) cfg_col_tail_tiles_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_col_tail_tiles_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_col_tail_tiles_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_col_tail_tiles_int[31:24] <= wr_data[31:24];
                    end
                    REG_CONV_INPUT_BASE: begin
                        if (wr_strb[0]) conv_input_base_q[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) conv_input_base_q[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) conv_input_base_q[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) conv_input_base_q[31:24] <= wr_data[31:24];
                    end
                    REG_CONV_INPUT_HW: begin
                        if (wr_strb[0]) conv_input_h_q[7:0]  <= wr_data[7:0];
                        if (wr_strb[1]) conv_input_h_q[15:8] <= wr_data[15:8];
                        if (wr_strb[2]) conv_input_w_q[7:0]  <= wr_data[23:16];
                        if (wr_strb[3]) conv_input_w_q[15:8] <= wr_data[31:24];
                    end
                    REG_CONV_CHANNELS: begin
                        if (wr_strb[0]) conv_input_c_q[7:0]  <= wr_data[7:0];
                        if (wr_strb[1]) conv_input_c_q[15:8] <= wr_data[15:8];
                        if (wr_strb[2]) conv_group_c_q[7:0]  <= wr_data[23:16];
                        if (wr_strb[3]) conv_group_c_q[15:8] <= wr_data[31:24];
                    end
                    REG_CONV_GROUP_OFFSET: begin
                        if (wr_strb[0]) conv_group_offset_q[7:0]  <= wr_data[7:0];
                        if (wr_strb[1]) conv_group_offset_q[15:8] <= wr_data[15:8];
                    end
                    REG_CONV_KERNEL_HW: begin
                        if (wr_strb[0]) conv_kernel_h_q[7:0]  <= wr_data[7:0];
                        if (wr_strb[1]) conv_kernel_h_q[15:8] <= wr_data[15:8];
                        if (wr_strb[2]) conv_kernel_w_q[7:0]  <= wr_data[23:16];
                        if (wr_strb[3]) conv_kernel_w_q[15:8] <= wr_data[31:24];
                    end
                    REG_CONV_OUTPUT_HW: begin
                        if (wr_strb[0]) conv_output_h_q[7:0]  <= wr_data[7:0];
                        if (wr_strb[1]) conv_output_h_q[15:8] <= wr_data[15:8];
                        if (wr_strb[2]) conv_output_w_q[7:0]  <= wr_data[23:16];
                        if (wr_strb[3]) conv_output_w_q[15:8] <= wr_data[31:24];
                    end
                    REG_CONV_STRIDE_HW: begin
                        if (wr_strb[0]) conv_stride_h_q[7:0]  <= wr_data[7:0];
                        if (wr_strb[1]) conv_stride_h_q[15:8] <= wr_data[15:8];
                        if (wr_strb[2]) conv_stride_w_q[7:0]  <= wr_data[23:16];
                        if (wr_strb[3]) conv_stride_w_q[15:8] <= wr_data[31:24];
                    end
                    REG_CONV_DILATION_HW: begin
                        if (wr_strb[0]) conv_dilation_h_q[7:0]  <= wr_data[7:0];
                        if (wr_strb[1]) conv_dilation_h_q[15:8] <= wr_data[15:8];
                        if (wr_strb[2]) conv_dilation_w_q[7:0]  <= wr_data[23:16];
                        if (wr_strb[3]) conv_dilation_w_q[15:8] <= wr_data[31:24];
                    end
                    REG_CONV_PAD_TL: begin
                        if (wr_strb[0]) conv_pad_top_q[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) conv_pad_top_q[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) conv_pad_left_q[7:0]  <= wr_data[23:16];
                        if (wr_strb[3]) conv_pad_left_q[15:8] <= wr_data[31:24];
                    end
                    REG_CONV_INPUT_OFFSET: begin
                        if (wr_strb[0]) conv_input_offset_q[7:0]  <= wr_data[7:0];
                        if (wr_strb[1]) conv_input_offset_q[15:8] <= wr_data[15:8];
                    end
                    REG_VECTOR_OP: begin
                        if (wr_strb[0]) cfg_vector_op_int  <= wr_data[3:0];
                        if (wr_strb[1]) cfg_vector_s16_int <= wr_data[8];
                    end
                    REG_VECTOR_LENGTH: begin
                        if (wr_strb[0]) cfg_vector_length_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_vector_length_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_vector_length_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_vector_length_int[31:24] <= wr_data[31:24];
                    end
                    REG_ADD_INPUT1_MULT: begin
                        if (wr_strb[0]) cfg_add_input1_multiplier_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_add_input1_multiplier_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_add_input1_multiplier_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_add_input1_multiplier_int[31:24] <= wr_data[31:24];
                    end
                    REG_ADD_INPUT1_SHIFT: begin
                        if (wr_strb[0]) cfg_add_input1_shift_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_add_input1_shift_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_add_input1_shift_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_add_input1_shift_int[31:24] <= wr_data[31:24];
                    end
                    REG_ADD_INPUT2_MULT: begin
                        if (wr_strb[0]) cfg_add_input2_multiplier_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_add_input2_multiplier_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_add_input2_multiplier_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_add_input2_multiplier_int[31:24] <= wr_data[31:24];
                    end
                    REG_ADD_INPUT2_SHIFT: begin
                        if (wr_strb[0]) cfg_add_input2_shift_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_add_input2_shift_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_add_input2_shift_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_add_input2_shift_int[31:24] <= wr_data[31:24];
                    end
                    REG_ADD_LEFT_SHIFT: begin
                        if (wr_strb[0]) cfg_add_left_shift_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_add_left_shift_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_add_left_shift_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_add_left_shift_int[31:24] <= wr_data[31:24];
                    end
                    REG_SHARED_IA_BANKS: begin
                        if (shared_allocation_valid) begin
                            cfg_shared_ia_banks_q <= shared_ia_banks_next_lo[p_shared_count_width-1:0];
                        end
                    end
                    REG_SHARED_SCRATCH_BANKS: begin
                        if (scratch_allocation_valid) begin
                            cfg_shared_scratch_banks_q <= scratch_banks_next_lo;
                            if ((32'(cfg_shared_ia_banks_q) + 32'(scratch_banks_next_lo) + 32'(SHARED_MIN_PS_BANKS)) > 32'(SHARED_PHYSICAL_BANKS_REG)) begin
                                cfg_shared_ia_banks_q <= p_shared_count_width'(1);
                            end
                        end
                    end
                    REG_PS_CONTROL: begin
                        if (wr_strb[0]) cfg_ps_control_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_ps_control_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_ps_control_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_ps_control_int[31:24] <= wr_data[31:24];
                    end
                    REG_ZO_CTRL: begin
                        if (wr_strb[0]) begin
                            cfg_zo_perturb_en_int  <= wr_data[0];
                            cfg_zo_vpu_mode_int    <= wr_data[2:1];
                            if (wr_data[3]) zo_seed_load_pulse_int <= 1'b1;
                            cfg_zo_rwh_en_int      <= wr_data[4];
                            cfg_zo_sr_en_int       <= wr_data[5];
                            cfg_zo_ema_nodecay_int <= wr_data[6];
                            cfg_zo_cls_en_int      <= wr_data[7];
                        end
                        if (wr_strb[1]) begin
                            cfg_zo_target_cls_int  <= wr_data[11:8];
                            cfg_zo_num_classes_int <= wr_data[15:12];
                        end
                        if (wr_strb[2]) begin
                            cfg_zo_h_idx_int       <= wr_data[21:16];
                            cfg_zo_coord_en_int    <= wr_data[22];
                            cfg_zo_mu_sel_int      <= wr_data[23];
                        end
                    end
                    REG_ZO_SEED: begin
                        if (wr_strb[0]) cfg_zo_seed_int[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_zo_seed_int[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_zo_seed_int[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_zo_seed_int[31:24] <= wr_data[31:24];
                    end
                    REG_FUSE_CTRL: begin
                        if (wr_strb[0]) cfg_fuse_add_en_q  <= wr_data[0];
                        if (wr_strb[1]) cfg_fuse_out_zp_q  <= $signed(wr_data[15:8]);
                        if (wr_strb[2]) cfg_fuse_act_min_q <= $signed(wr_data[23:16]);
                        if (wr_strb[3]) cfg_fuse_act_max_q <= $signed(wr_data[31:24]);
                    end
                    REG_FUSE_RHS_BASE: begin
                        if (wr_strb[0]) cfg_fuse_rhs_base_q[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_fuse_rhs_base_q[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_fuse_rhs_base_q[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_fuse_rhs_base_q[31:24] <= wr_data[31:24];
                    end
                    REG_FUSE_ZP: begin
                        if (wr_strb[0]) cfg_fuse_in1_zp_q[7:0] <= wr_data[7:0];
                        if (wr_strb[1]) cfg_fuse_in1_zp_q[8]   <= wr_data[8];
                        if (wr_strb[2]) cfg_fuse_in2_zp_q[7:0] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_fuse_in2_zp_q[8]   <= wr_data[24];
                    end
                    REG_FUSE_OUT_MULT: begin
                        if (wr_strb[0]) cfg_fuse_out_mult_q[7:0]   <= wr_data[7:0];
                        if (wr_strb[1]) cfg_fuse_out_mult_q[15:8]  <= wr_data[15:8];
                        if (wr_strb[2]) cfg_fuse_out_mult_q[23:16] <= wr_data[23:16];
                        if (wr_strb[3]) cfg_fuse_out_mult_q[31:24] <= wr_data[31:24];
                    end
                    REG_FUSE_OUT_SHIFT: begin
                        if (wr_strb[0]) cfg_fuse_s0_shift_q <= wr_data[5:0];
                        if (wr_strb[1]) cfg_fuse_s1_shift_q <= wr_data[13:8];
                        if (wr_strb[2]) cfg_fuse_s2_shift_q <= wr_data[21:16];
                    end
                    REG_ZO_SCALAR: begin
                        if (wr_strb[0]) cfg_zo_diff_i8_int        <= wr_data[7:0];
                        if (wr_strb[1]) cfg_zo_neg_lr_q8_int[7:0] <= wr_data[15:8];
                        if (wr_strb[2]) cfg_zo_neg_lr_q8_int[15:8] <= wr_data[23:16];
                    end
                    default: ;
                endcase
            end

            if (rvalid_q && s_axil_rready) begin
                rvalid_q <= 1'b0;
            end

            if (ar_accept) begin
                rdata_q  <= read_data_next;
                rvalid_q <= 1'b1;
            end

            if (calc_start_int) begin
                npu_busy_q <= 1'b1;
            end

            if (npu_done_valid && npu_done_ready && !ctrl_start_commit) begin
                npu_busy_q       <= 1'b0;
                done_sticky      <= 1'b1;
                last_done_data_q <= npu_err_code;
                last_err_code    <= npu_err_code;
            end
        end
    end

    wire unused_axil_prot = ^{s_axil_awprot, s_axil_arprot,
                              s_axil_awaddr[AXIL_ADDR_WIDTH-1:14], s_axil_awaddr[1:0],
                              s_axil_araddr[AXIL_ADDR_WIDTH-1:14], s_axil_araddr[1:0],
                              zo_l1_abs_acc[4:0]};

endmodule

`default_nettype wire
