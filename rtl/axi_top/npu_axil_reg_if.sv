/* 通过 AXI-Lite 保存任务配置、发起计算并返回执行状态和中断。 */ module npu_axil_reg_if #(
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
    output conv_im2col_pkg::conv_cfg_t    cfg_conv /* 卷积尺寸、填充、步长与地址配置。 */,
    output wire                        cfg_16bits_ia /* 输入激活采用十六位元素。 */,
    output wire                        cfg_16x8 /* 选择十六位输入与八位权重的计算格式。 */,
    output wire                        cfg_dataflow_mode /* 矩阵数据流模式，零为 WS，一为 IS。 */,
    output wire                        cfg_lhs_tile_packed /* 左操作数按矩阵分块连续存放。 */,
    output wire                        cfg_rhs_tile_packed /* 右操作数按矩阵分块连续存放。 */,
    output wire                        use_per_channel /* 启用逐通道量化参数。 */,
    output wire [REG_WIDTH-1:0]        cfg_ia_reuse_num /* 输入激活分块的复用数量。 */,
    output wire [REG_WIDTH-1:0]        cfg_w_reuse_num /* 权重分块的复用数量。 */,
    output wire [REG_WIDTH-1:0] cfg_row_groups /* 流式维度的分块组数，WS 对应输出行，IS 对应输出列。 */,
    output wire [REG_WIDTH-1:0] cfg_row_tail_tiles /* 最后一个流式维度分组的有效分块数。 */,
    output wire [REG_WIDTH-1:0] cfg_col_groups /* 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。 */,
    output wire [REG_WIDTH-1:0] cfg_col_tail_tiles /* 最后一个驻留维度分组的有效分块数。 */,
    output wire [31:0] cfg_ps_control /* 部分和帧调度控制字。 */,
    output wire [31:0] cfg_shared_ia_banks /* 分配给输入激活的共享存储块数量。 */,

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
    output wire                        cfg_zo_perturb_en /* LCV-QZO Phase 0 权重 ±1 扰动使能。 */,
    output wire [1:0]                  cfg_zo_vpu_mode /* LCV-QZO VPU 模式：00 正常，01 EMA，10 UPD。 */,
    output wire                        zo_seed_load_pulse /* LCV-QZO LFSR 种子装载与 L1 清零单拍脉冲。 */,
    output wire                        cfg_zo_rwh_en /* ORCA-QZO 随机化 Walsh-Hadamard 正交扰动使能。 */,
    output wire                        cfg_zo_sr_en /* ORCA-QZO 8 位 LFSR 硬件随机舍入使能。 */,
    output wire                        cfg_zo_ema_nodecay /* ORCA-QZO 交错微批无衰减累积使能。 */,
    output wire                        cfg_zo_cls_en /* ORCA-QZO 按类掩码更新使能。 */,
    output wire [3:0]                  cfg_zo_target_cls /* ORCA-QZO 目标类别索引。 */,
    output wire [3:0]                  cfg_zo_num_classes /* ORCA-QZO 类别总数（0 按 1 处理）。 */,
    output wire [5:0]                  cfg_zo_h_idx /* ORCA-QZO 64 维 Walsh-Hadamard 行索引。 */,
    output wire                        cfg_zo_coord_en /* ORCA-QZO v3.2 单列坐标扰动使能 (SC-BCGE+)。 */,
    output wire                        cfg_zo_mu_sel /* ORCA-QZO v3.2 扰动步长选择：0 为 mu=4，1 为 mu=2。 */,
    output wire [31:0]                 cfg_zo_seed /* LCV-QZO 32 位 LFSR 种子。 */,
    output wire signed [7:0]           cfg_zo_diff_i8 /* LCV-QZO 满量程 INT8 差分标量。 */,
    output wire signed [15:0]          cfg_zo_neg_lr_q8 /* LCV-QZO 负学习率 -eta_Q8。 */,
    input  wire [4:0]                   zo_clz_k_out /* LCV-QZO CLZ24 动态移位量。 */,
    input  wire [31:0]                  zo_l1_abs_acc /* LCV-QZO 32 位 L1 累加值。 */,

    output wire                         irq /* NPU 中断请求。 */,
    output wire                         npu_busy /* NPU 正在执行任务。 */
);
  logic calc_start_int;
  logic cfg_conv_enable_int;
  logic cfg_vector_enable_int;
  logic [3:0] cfg_vector_op_int;
  logic cfg_vector_s16_int;
  logic [31:0] cfg_vector_length_int;
  logic signed [31:0] cfg_add_input1_multiplier_int;
  logic signed [31:0] cfg_add_input1_shift_int;
  logic signed [31:0] cfg_add_input2_multiplier_int;
  logic signed [31:0] cfg_add_input2_shift_int;
  logic signed [31:0] cfg_add_left_shift_int;
  logic cfg_16bits_ia_int;
  logic cfg_16x8_int;
  logic cfg_dataflow_mode_int;
  logic cfg_lhs_tile_packed_int;
  logic cfg_rhs_tile_packed_int;
  logic use_per_channel_int;
  logic [REG_WIDTH-1:0] cfg_ia_reuse_num_int;
  logic [REG_WIDTH-1:0] cfg_w_reuse_num_int;
  logic [REG_WIDTH-1:0] cfg_row_groups_int;
  logic [REG_WIDTH-1:0] cfg_row_tail_tiles_int;
  logic [REG_WIDTH-1:0] cfg_col_groups_int;
  logic [REG_WIDTH-1:0] cfg_col_tail_tiles_int;
  logic [31:0] cfg_ps_control_int;
  logic [31:0] cfg_shared_ia_banks_int;
  logic [REG_WIDTH-1:0] lhs_base_int;
  logic [REG_WIDTH-1:0] rhs_base_int;
  logic [REG_WIDTH-1:0] dst_base_int;
  logic [REG_WIDTH-1:0] bias_base_int;
  logic signed [REG_WIDTH-1:0] lhs_zp_int;
  logic signed [REG_WIDTH-1:0] rhs_zp_int;
  logic signed [REG_WIDTH-1:0] dst_zp_int;
  logic signed [REG_WIDTH-1:0] q_mult_pt_int;
  logic signed [REG_WIDTH-1:0] q_shift_pt_int;
  logic [REG_WIDTH-1:0] k_int;
  logic [REG_WIDTH-1:0] n_int;
  logic [REG_WIDTH-1:0] m_int;
  logic [REG_WIDTH-1:0] lhs_row_stride_b_int;
  logic [REG_WIDTH-1:0] rhs_col_stride_b_int;
  logic [REG_WIDTH-1:0] dst_row_stride_b_int;
  logic signed [REG_WIDTH-1:0] act_min_int;
  logic signed [REG_WIDTH-1:0] act_max_int;
  logic cfg_zo_perturb_en_int;
  logic [1:0] cfg_zo_vpu_mode_int;
  logic zo_seed_load_pulse_int;
  logic cfg_zo_rwh_en_int;
  logic cfg_zo_sr_en_int;
  logic cfg_zo_ema_nodecay_int;
  logic cfg_zo_cls_en_int;
  logic [3:0] cfg_zo_target_cls_int;
  logic [3:0] cfg_zo_num_classes_int;
  logic [5:0] cfg_zo_h_idx_int;
  logic cfg_zo_coord_en_int;
  logic cfg_zo_mu_sel_int;
  logic [31:0] cfg_zo_seed_int;
  logic signed [7:0] cfg_zo_diff_i8_int;
  logic signed [15:0] cfg_zo_neg_lr_q8_int;
  assign calc_start = calc_start_int;
  assign cfg_conv_enable = cfg_conv_enable_int;
  assign cfg_vector_enable = cfg_vector_enable_int;
  assign cfg_vector_op = cfg_vector_op_int;
  assign cfg_vector_s16 = cfg_vector_s16_int;
  assign cfg_vector_length = cfg_vector_length_int;
  assign cfg_add_input1_multiplier = cfg_add_input1_multiplier_int;
  assign cfg_add_input1_shift = cfg_add_input1_shift_int;
  assign cfg_add_input2_multiplier = cfg_add_input2_multiplier_int;
  assign cfg_add_input2_shift = cfg_add_input2_shift_int;
  assign cfg_add_left_shift = cfg_add_left_shift_int;
  assign cfg_16bits_ia = cfg_16bits_ia_int;
  assign cfg_16x8 = cfg_16x8_int;
  assign cfg_dataflow_mode = cfg_dataflow_mode_int;
  assign cfg_lhs_tile_packed = cfg_lhs_tile_packed_int;
  assign cfg_rhs_tile_packed = cfg_rhs_tile_packed_int;
  assign use_per_channel = use_per_channel_int;
  assign cfg_ia_reuse_num = cfg_ia_reuse_num_int;
  assign cfg_w_reuse_num = cfg_w_reuse_num_int;
  assign cfg_row_groups = cfg_row_groups_int;
  assign cfg_row_tail_tiles = cfg_row_tail_tiles_int;
  assign cfg_col_groups = cfg_col_groups_int;
  assign cfg_col_tail_tiles = cfg_col_tail_tiles_int;
  assign cfg_ps_control = cfg_ps_control_int;
  assign cfg_shared_ia_banks = cfg_shared_ia_banks_int;
  assign lhs_base = lhs_base_int;
  assign rhs_base = rhs_base_int;
  assign dst_base = dst_base_int;
  assign bias_base = bias_base_int;
  assign lhs_zp = lhs_zp_int;
  assign rhs_zp = rhs_zp_int;
  assign dst_zp = dst_zp_int;
  assign q_mult_pt = q_mult_pt_int;
  assign q_shift_pt = q_shift_pt_int;
  assign k = k_int;
  assign n = n_int;
  assign m = m_int;
  assign lhs_row_stride_b = lhs_row_stride_b_int;
  assign rhs_col_stride_b = rhs_col_stride_b_int;
  assign dst_row_stride_b = dst_row_stride_b_int;
  assign act_min = act_min_int;
  assign act_max = act_max_int;
  assign cfg_zo_perturb_en = cfg_zo_perturb_en_int;
  assign cfg_zo_vpu_mode = cfg_zo_vpu_mode_int;
  assign zo_seed_load_pulse = zo_seed_load_pulse_int;
  assign cfg_zo_rwh_en = cfg_zo_rwh_en_int;
  assign cfg_zo_sr_en = cfg_zo_sr_en_int;
  assign cfg_zo_ema_nodecay = cfg_zo_ema_nodecay_int;
  assign cfg_zo_cls_en = cfg_zo_cls_en_int;
  assign cfg_zo_target_cls = cfg_zo_target_cls_int;
  assign cfg_zo_num_classes = cfg_zo_num_classes_int;
  assign cfg_zo_h_idx = cfg_zo_h_idx_int;
  assign cfg_zo_coord_en = cfg_zo_coord_en_int;
  assign cfg_zo_mu_sel = cfg_zo_mu_sel_int;
  assign cfg_zo_seed = cfg_zo_seed_int;
  assign cfg_zo_diff_i8 = cfg_zo_diff_i8_int;
  assign cfg_zo_neg_lr_q8 = cfg_zo_neg_lr_q8_int;


    localparam int unsigned STRB_WIDTH = AXIL_DATA_WIDTH / 8;

    localparam logic [11:0] REG_CTRL         = 12'h000; // 0x000
    localparam logic [11:0] REG_STATUS       = 12'h001; // 0x004
    localparam logic [11:0] REG_WB_DATA      = 12'h002; // 0x008
    localparam logic [11:0] REG_LHS_BASE     = 12'h004; // 0x010
    localparam logic [11:0] REG_RHS_BASE     = 12'h005; // 0x014
    localparam logic [11:0] REG_DST_BASE     = 12'h006; // 0x018
    localparam logic [11:0] REG_BIAS_BASE    = 12'h007; // 0x01c
    localparam logic [11:0] REG_K            = 12'h008; // 0x020
    localparam logic [11:0] REG_N            = 12'h009; // 0x024
    localparam logic [11:0] REG_M            = 12'h00a; // 0x028
    localparam logic [11:0] REG_LHS_STRIDE_B = 12'h00b; // 0x02c
    localparam logic [11:0] REG_RHS_STRIDE_B = 12'h00c; // 0x030
    localparam logic [11:0] REG_DST_STRIDE_B = 12'h00d; // 0x034
    localparam logic [11:0] REG_LHS_ZP       = 12'h00e; // 0x038
    localparam logic [11:0] REG_RHS_ZP       = 12'h00f; // 0x03c
    localparam logic [11:0] REG_DST_ZP       = 12'h010; // 0x040
    localparam logic [11:0] REG_Q_MULT       = 12'h011; // 0x044
    localparam logic [11:0] REG_Q_SHIFT      = 12'h012; // 0x048
    localparam logic [11:0] REG_ACT_MIN      = 12'h013; // 0x04c
    localparam logic [11:0] REG_ACT_MAX      = 12'h014; // 0x050
    localparam logic [11:0] REG_IA_REUSE     = 12'h015; // 0x054
    localparam logic [11:0] REG_W_REUSE      = 12'h016; // 0x058
    localparam logic [11:0] REG_DATAFLOW     = 12'h017; // 0x05c
    localparam logic [11:0] REG_ROW_GROUPS = 12'h018; // 0x060
    localparam logic [11:0] REG_ROW_TAIL_TILES = 12'h019; // 0x064
    localparam logic [11:0] REG_COL_GROUPS = 12'h01a; // 0x068
    localparam logic [11:0] REG_COL_TAIL_TILES = 12'h01b; // 0x06c
    localparam logic [11:0] REG_CONFIG_ABI = 12'h01c; // 0x070, read-only
    localparam logic [11:0] REG_VECTOR_OP = 12'h02c;
    localparam logic [11:0] REG_VECTOR_LENGTH = 12'h02d;
    localparam logic [11:0] REG_VECTOR_CAPS = 12'h02e;
    localparam logic [11:0] REG_VECTOR_CYCLES = 12'h02f;
    localparam logic [11:0] REG_VECTOR_COMPUTE = 12'h030;
    localparam logic [11:0] REG_VECTOR_DMA_WAIT = 12'h031;
    localparam logic [11:0] REG_POOL_MAX_TAPS = 12'h032; // 0x0c8, read-only
    localparam logic [11:0] REG_ADD_INPUT1_MULT = 12'h033; // 0x0cc
    localparam logic [11:0] REG_ADD_INPUT1_SHIFT = 12'h034; // 0x0d0
    localparam logic [11:0] REG_ADD_INPUT2_MULT = 12'h035; // 0x0d4
    localparam logic [11:0] REG_ADD_INPUT2_SHIFT = 12'h036; // 0x0d8
    localparam logic [11:0] REG_ADD_LEFT_SHIFT = 12'h037; // 0x0dc
    localparam logic [11:0] REG_SOFTMAX_MAX_DEPTH = 12'h038; // 0x0e0, read-only
    localparam logic [11:0] REG_MATRIX_CAPS = 12'h039; // 0x0e4, read-only
    localparam logic [11:0] REG_MATRIX_PS_ROWS = 12'h03a; // 0x0e8, read-only
    localparam logic [11:0] REG_MATRIX_OUTPUT_BANKS = 12'h03b; // 0x0ec, read-only
    localparam logic [11:0] REG_DMA_MAX_BYTES = 12'h03c; // 0x0f0, read-only
    localparam logic [11:0] REG_AXI_DATA_BITS = 12'h03d; // 0x0f4, read-only
    localparam logic [11:0] REG_VECTOR_S16_CAPS = 12'h03e; // 0x0f8, read-only
    localparam logic [11:0] REG_PS_CONTROL = 12'h048;
    localparam logic [11:0] REG_PS_CAPS = 12'h049;
    localparam logic [11:0] REG_PS_COMMANDS = 12'h04a;
    localparam logic [11:0] REG_PS_PRESSURE = 12'h04b;
    localparam logic [11:0] REG_PS_EARLY_FINISH = 12'h04c;
    localparam logic [11:0] REG_PS_POOL_BYTES = 12'h04d;
    localparam logic [11:0] REG_IA_CACHE_BYTES = 12'h04e;
    localparam logic [11:0] REG_IM2COL_CACHE_BYTES = 12'h04f; // 0x13c, read-only
    localparam logic [11:0] REG_ID           = 12'h03f; // 0x0fc
    localparam logic [11:0] REG_SHARED_TOTAL_BYTES = 12'h040;
    localparam logic [11:0] REG_SHARED_BANK_BYTES = 12'h041;
    localparam logic [11:0] REG_SHARED_IA_BANKS = 12'h042;
    localparam logic [11:0] REG_SHARED_IA_BANK_MASK = 12'h043;
    localparam logic [11:0] REG_PS_DIRECTORY_ROWS = 12'h044;
    localparam logic [11:0] REG_VECTOR_S16_STATUS = 12'h045; // 0x114, read-only
    localparam logic [11:0] REG_ZO_CTRL           = 12'h050; // 0x140, R/W + W1P[3]
    localparam logic [11:0] REG_ZO_SEED           = 12'h051; // 0x144, R/W
    localparam logic [11:0] REG_ZO_SCALAR         = 12'h052; // 0x148, R/W
    localparam logic [11:0] REG_ZO_CLZ_STAT       = 12'h053; // 0x14c, read-only
    localparam logic [REG_WIDTH-1:0] NPU_ID  = 32'h4e50_5531;
    localparam bit SHARED_CAPABLE = PS_CAPS[4] &&
        (SHARED_BANK_BYTES == 2048 || SHARED_BANK_BYTES == 4096 || SHARED_BANK_BYTES == 8192) &&
        SHARED_TOTAL_BYTES >= 6 * SHARED_BANK_BYTES &&
        SHARED_TOTAL_BYTES <= 9 * SHARED_BANK_BYTES &&
        SHARED_TOTAL_BYTES % SHARED_BANK_BYTES == 0 && SHARED_IA_BANK_MASK[1];

    // 能力位图限定可保存的银行数量，位宽覆盖所有允许写入的数值。
    localparam int p_shared_count_width =
        (|SHARED_IA_BANK_MASK[31:16]) ? 5 :
        (|SHARED_IA_BANK_MASK[15:8]) ? 4 :
        (|SHARED_IA_BANK_MASK[7:4]) ? 3 :
        (|SHARED_IA_BANK_MASK[3:2]) ? 2 : 1;

    logic [11:0]                aw_word_addr_q;
    logic                       awvalid_q;
    logic [AXIL_DATA_WIDTH-1:0] wdata_q;
    logic [STRB_WIDTH-1:0]      wstrb_q;
    logic                       wvalid_q;
    logic                       bvalid_q;
    logic [1:0]                 bresp_q;
    logic [AXIL_DATA_WIDTH-1:0] rdata_q;
    logic                       rvalid_q;

    logic [1:0]                 last_done_data_q;
    logic                       irq_enable;
    logic                       done_sticky;
    logic                       npu_busy_q;
    logic [1:0] last_err_code;
    logic [31:0] status_bits;

    wire aw_accept = s_axil_awvalid && s_axil_awready;
    wire w_accept  = s_axil_wvalid  && s_axil_wready;
    wire ar_accept = s_axil_arvalid && s_axil_arready;

    wire [AXIL_DATA_WIDTH-1:0] wr_data = wdata_q;
    wire [STRB_WIDTH-1:0]      wr_strb = wstrb_q;
    wire write_commit = !bvalid_q && awvalid_q && wvalid_q;

    wire [11:0] wr_word_addr = aw_word_addr_q;
    wire [11:0] rd_word_addr = s_axil_araddr[13:2];
    wire        wr_in_range  = (wr_word_addr[11:7] == 5'b0);
    wire        rd_in_range  = (rd_word_addr[11:7] == 5'b0);
    wire [6:0]  wr_idx       = wr_word_addr[6:0];
    wire [6:0]  rd_idx       = rd_word_addr[6:0];
    wire ctrl_start_commit = write_commit && !npu_busy_q && npu_sa_ready && (wr_word_addr == REG_CTRL) && wr_strb[0] && wr_data[0];

    wire [31:0] shared_ia_banks_next = apply_wstrb(cfg_shared_ia_banks_int, wr_data, wr_strb);
    wire shared_allocation_valid = SHARED_CAPABLE && shared_ia_banks_next < 32 &&
        SHARED_IA_BANK_MASK[shared_ia_banks_next[4:0]];

    assign s_axil_awready = !awvalid_q && !bvalid_q;
    assign s_axil_wready  = !wvalid_q && !bvalid_q;
    assign s_axil_bresp   = bresp_q;
    assign s_axil_bvalid  = bvalid_q;

    assign s_axil_arready = !rvalid_q;
    assign s_axil_rdata   = rdata_q;
    assign s_axil_rresp   = 2'b00;
    assign s_axil_rvalid  = rvalid_q;

    assign npu_done_ready = 1'b1;
    assign npu_busy = npu_busy_q;
    assign irq = done_sticky && irq_enable;
    assign status_bits = {26'b0, 1'b1, last_err_code,
                          done_sticky, npu_busy_q, npu_sa_ready};

    function automatic [REG_WIDTH-1:0] apply_wstrb(
        input [REG_WIDTH-1:0] old_data,
        input [AXIL_DATA_WIDTH-1:0] new_data,
        input [STRB_WIDTH-1:0] strb
    );
        integer byte_idx;
        begin
            apply_wstrb = old_data;
            for (byte_idx = 0; byte_idx < (REG_WIDTH / 8); byte_idx = byte_idx + 1) begin
                if (strb[byte_idx]) begin
                    apply_wstrb[byte_idx*8 +: 8] = new_data[byte_idx*8 +: 8];
                end
            end
        end
    endfunction

`ifndef ASIC_SYNTHESIS
    // -------------------------------------------------------------------------
    // 64x32 distributed shadow RAM for zero-reset pure-RW register readback.
    // Replaces the 40-way x 32-bit readback mux with 4 byte-wide RAM64M banks
    // while keeping reset/wstrb semantics 100% cycle- and bit-exact via
    // shadow_written_q. Gated off under ASIC_SYNTHESIS to save 2112 FFs.
    // -------------------------------------------------------------------------
    (* ram_style = "distributed" *) logic [7:0] shadow_ram_b0 [0:63];
    (* ram_style = "distributed" *) logic [7:0] shadow_ram_b1 [0:63];
    (* ram_style = "distributed" *) logic [7:0] shadow_ram_b2 [0:63];
    (* ram_style = "distributed" *) logic [7:0] shadow_ram_b3 [0:63];
    logic [63:0] shadow_written_q;

    function automatic logic is_shadow_reg(input logic [6:0] idx);
        case (idx)
            7'h04, 7'h05, 7'h06, 7'h07,
            7'h08, 7'h09, 7'h0a, 7'h0b,
            7'h0c, 7'h0d, 7'h0e, 7'h0f,
            7'h10, 7'h11, 7'h12, 7'h13,
            7'h14, 7'h15, 7'h16,
            7'h18, 7'h19, 7'h1a, 7'h1b,
            7'h1d, 7'h1e, 7'h1f, 7'h20,
            7'h21, 7'h22, 7'h23, 7'h24,
            7'h25, 7'h26,
            7'h2d,
            7'h33, 7'h34, 7'h35, 7'h36, 7'h37,
            7'h48:
                is_shadow_reg = 1'b1;
            default:
                is_shadow_reg = 1'b0;
        endcase
    endfunction

    function automatic logic [5:0] shadow_slot(input logic [6:0] idx);
        shadow_slot = (idx == 7'h48) ? 6'h03 : idx[5:0];
    endfunction

    wire       wr_shadow_hit   = wr_in_range && is_shadow_reg(wr_idx);
    wire [5:0] wr_shadow_idx   = shadow_slot(wr_idx);
    wire       shadow_wr_fire  = write_commit && !npu_busy_q && wr_shadow_hit;
    wire       shadow_first_wr = !shadow_written_q[wr_shadow_idx];

    always_ff @(posedge clk) begin
        if (shadow_wr_fire) begin
            if (wr_strb[0] || shadow_first_wr)
                shadow_ram_b0[wr_shadow_idx] <= wr_strb[0] ? wr_data[7:0]   : 8'h00;
            if (wr_strb[1] || shadow_first_wr)
                shadow_ram_b1[wr_shadow_idx] <= wr_strb[1] ? wr_data[15:8]  : 8'h00;
            if (wr_strb[2] || shadow_first_wr)
                shadow_ram_b2[wr_shadow_idx] <= wr_strb[2] ? wr_data[23:16] : 8'h00;
            if (wr_strb[3] || shadow_first_wr)
                shadow_ram_b3[wr_shadow_idx] <= wr_strb[3] ? wr_data[31:24] : 8'h00;
        end
    end

    wire       rd_shadow_hit   = rd_in_range && is_shadow_reg(rd_idx);
    wire [5:0] rd_shadow_idx   = shadow_slot(rd_idx);
    wire       rd_shadow_valid = rd_shadow_hit && shadow_written_q[rd_shadow_idx];
    wire [31:0] shadow_rd_raw  = {shadow_ram_b3[rd_shadow_idx], shadow_ram_b2[rd_shadow_idx],
                                  shadow_ram_b1[rd_shadow_idx], shadow_ram_b0[rd_shadow_idx]};
    wire [31:0] shadow_rd_word = rd_shadow_valid ? shadow_rd_raw : 32'd0;
`endif

    wire [31:0] shared_ia_bytes = SHARED_CAPABLE ?
        (32'(cfg_shared_ia_banks_int[p_shared_count_width-1:0]) * 32'(SHARED_BANK_BYTES)) : 32'(IA_CACHE_BYTES);
    wire [31:0] shared_ps_bytes = SHARED_CAPABLE ?
        (32'(SHARED_TOTAL_BYTES) - shared_ia_bytes) : 32'(PS_POOL_BYTES);

    logic [AXIL_DATA_WIDTH-1:0] read_data_next;
    always_comb begin
        read_data_next = '0;
`ifndef ASIC_SYNTHESIS
        if (rd_shadow_hit) begin
            if (rd_idx == 7'h20)
                read_data_next = {16'b0, shadow_rd_word[15:0]};
            else if (rd_idx == 7'h26)
                read_data_next = {{16{shadow_rd_word[15]}}, shadow_rd_word[15:0]};
            else
                read_data_next = shadow_rd_word;
        end else
`endif
        if (rd_in_range) begin
            case (rd_idx)
`ifdef ASIC_SYNTHESIS
                7'h04: read_data_next = lhs_base_int;
                7'h05: read_data_next = rhs_base_int;
                7'h06: read_data_next = dst_base_int;
                7'h07: read_data_next = bias_base_int;
                7'h08: read_data_next = k_int;
                7'h09: read_data_next = n_int;
                7'h0a: read_data_next = m_int;
                7'h0b: read_data_next = lhs_row_stride_b_int;
                7'h0c: read_data_next = rhs_col_stride_b_int;
                7'h0d: read_data_next = dst_row_stride_b_int;
                7'h0e: read_data_next = lhs_zp_int;
                7'h0f: read_data_next = rhs_zp_int;
                7'h10: read_data_next = dst_zp_int;
                7'h11: read_data_next = q_mult_pt_int;
                7'h12: read_data_next = q_shift_pt_int;
                7'h13: read_data_next = act_min_int;
                7'h14: read_data_next = act_max_int;
                7'h15: read_data_next = cfg_ia_reuse_num_int;
                7'h16: read_data_next = cfg_w_reuse_num_int;
                7'h18: read_data_next = cfg_row_groups_int;
                7'h19: read_data_next = cfg_row_tail_tiles_int;
                7'h1a: read_data_next = cfg_col_groups_int;
                7'h1b: read_data_next = cfg_col_tail_tiles_int;
                7'h1d: read_data_next = cfg_conv.input_base;
                7'h1e: read_data_next = {cfg_conv.input_w, cfg_conv.input_h};
                7'h1f: read_data_next = {cfg_conv.group_c, cfg_conv.input_c};
                7'h20: read_data_next = {16'b0, cfg_conv.group_offset};
                7'h21: read_data_next = {cfg_conv.kernel_w, cfg_conv.kernel_h};
                7'h22: read_data_next = {cfg_conv.output_w, cfg_conv.output_h};
                7'h23: read_data_next = {cfg_conv.stride_w, cfg_conv.stride_h};
                7'h24: read_data_next = {cfg_conv.dilation_w, cfg_conv.dilation_h};
                7'h25: read_data_next = {cfg_conv.pad_left, cfg_conv.pad_top};
                7'h26: read_data_next = {{16{cfg_conv.input_offset[15]}}, cfg_conv.input_offset};
                7'h2d: read_data_next = cfg_vector_length_int;
                7'h33: read_data_next = cfg_add_input1_multiplier_int;
                7'h34: read_data_next = cfg_add_input1_shift_int;
                7'h35: read_data_next = cfg_add_input2_multiplier_int;
                7'h36: read_data_next = cfg_add_input2_shift_int;
                7'h37: read_data_next = cfg_add_left_shift_int;
                7'h48: read_data_next = cfg_ps_control_int;
`endif
                7'h00: read_data_next = {21'b0, cfg_rhs_tile_packed_int, cfg_lhs_tile_packed_int,
                                         cfg_vector_enable_int, cfg_conv.bypass_cache,
                                         cfg_conv_enable_int, cfg_16x8_int, irq_enable,
                                         cfg_dataflow_mode_int, use_per_channel_int, cfg_16bits_ia_int, 1'b0};
                7'h01: read_data_next = {24'b0, status_bits[7:0]};
                7'h02: read_data_next = {30'b0, last_done_data_q};
                7'h17: read_data_next = {31'b0, cfg_dataflow_mode_int};
                7'h1c: read_data_next = 32'd2;
                7'h27: read_data_next = CONV_CAPABLE ?
                                        (32'h0001_0003 | (CONV_IS_CAPABLE ? 32'h0000_0004 : 32'b0)) : 32'b0;
                7'h2c: read_data_next = {23'b0, cfg_vector_s16_int, 4'b0, cfg_vector_op_int};
                7'h2e: read_data_next = VECTOR_ENGINE_CAPABLE ?
                                        {8'd1, 8'(DW_MAX_TAPS), 8'(VECTOR_PE_COUNT), 8'hff} : 32'd0;
                7'h32: read_data_next = VECTOR_ENGINE_CAPABLE ? 32'(POOL_MAX_TAPS) : 32'd0;
                7'h38: read_data_next = VECTOR_ENGINE_CAPABLE ? 32'(SOFTMAX_MAX_DEPTH) : 32'd0;
                7'h39: read_data_next = {8'(MATRIX_SIZE), 8'(MATRIX_PS_FRAMES),
                                         8'(MATRIX_IA_CACHE_BLOCKS),
                                         8'((MATRIX_LAYOUT_CAPABLE ? 3 : 0) |
                                            (MATRIX_IS_CAPABLE ? 4 : 0))};
                7'h3a: read_data_next = MATRIX_PS_ROWS;
                7'h3b: read_data_next = {16'(MATRIX_S16_BANKS), 16'(MATRIX_S8_BANKS)};
                7'h3c: read_data_next = DMA_MAX_BYTES;
                7'h3d: read_data_next = AXI_DATA_BITS;
                7'h3e: read_data_next = {30'd0, {2{VECTOR_S16_SPATIAL_CAPABLE}}};
                7'h3f: read_data_next = NPU_ID;
                7'h40: read_data_next = SHARED_CAPABLE ? 32'(SHARED_TOTAL_BYTES) : 32'd0;
                7'h41: read_data_next = SHARED_CAPABLE ? 32'(SHARED_BANK_BYTES) : 32'd0;
                7'h42: read_data_next = cfg_shared_ia_banks_int;
                7'h43: read_data_next = SHARED_CAPABLE ? SHARED_IA_BANK_MASK : 32'd0;
                7'h44: read_data_next = SHARED_CAPABLE ? 32'(PS_DIRECTORY_ROWS) : 32'd0;
                7'h45: read_data_next = {27'd0, s16_task_status};
                7'h49: read_data_next = PS_CAPS;
                7'h4d: read_data_next = shared_ps_bytes;
                7'h4e: read_data_next = shared_ia_bytes;
                7'h4f: read_data_next = CONV_CAPABLE ? 32'(CONV_CACHE_BYTES) : 32'd0;
                7'h50: read_data_next = {8'd0, cfg_zo_mu_sel_int, cfg_zo_coord_en_int, cfg_zo_h_idx_int,
                                         cfg_zo_num_classes_int, cfg_zo_target_cls_int,
                                         cfg_zo_cls_en_int, cfg_zo_ema_nodecay_int, cfg_zo_sr_en_int, cfg_zo_rwh_en_int,
                                         1'b0, cfg_zo_vpu_mode_int, cfg_zo_perturb_en_int};
                7'h51: read_data_next = cfg_zo_seed_int;
                7'h52: read_data_next = {8'd0, cfg_zo_neg_lr_q8_int, cfg_zo_diff_i8_int};
                // Bits [31:5] carry upper 27 bits of L1 abs acc; bits [4:0] carry CLZ24 k_int.
                7'h53: read_data_next = {zo_l1_abs_acc[31:5], zo_clz_k_out};
                default: read_data_next = '0;
            endcase
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_word_addr_q      <= '0;
            awvalid_q           <= 1'b0;
            wdata_q             <= '0;
            wstrb_q             <= '0;
            wvalid_q            <= 1'b0;
            bvalid_q            <= 1'b0;
            bresp_q             <= 2'b00;
            rdata_q             <= '0;
            rvalid_q            <= 1'b0;
`ifndef ASIC_SYNTHESIS
            shadow_written_q    <= 64'd0;
`endif
            lhs_base_int            <= '0;
            rhs_base_int            <= '0;
            dst_base_int            <= '0;
            bias_base_int           <= '0;
            k_int                   <= '0;
            n_int                   <= '0;
            m_int                   <= '0;
            lhs_row_stride_b_int    <= '0;
            rhs_col_stride_b_int    <= '0;
            dst_row_stride_b_int    <= '0;
            lhs_zp_int              <= '0;
            rhs_zp_int              <= '0;
            dst_zp_int              <= '0;
            q_mult_pt_int           <= '0;
            q_shift_pt_int          <= '0;
            act_min_int             <= '0;
            act_max_int             <= '0;
            cfg_16bits_ia_int       <= 1'b0;
            cfg_conv_enable_int     <= 1'b0;
            cfg_vector_enable_int   <= 1'b0;
            cfg_vector_op_int       <= '0;
            cfg_vector_s16_int      <= 1'b0;
            cfg_vector_length_int   <= '0;
            cfg_add_input1_multiplier_int <= '0;
            cfg_add_input1_shift_int <= '0;
            cfg_add_input2_multiplier_int <= '0;
            cfg_add_input2_shift_int <= '0;
            cfg_add_left_shift_int  <= '0;
            cfg_conv            <= '0;
            cfg_conv.windowed   <= 1'b1;
            cfg_conv.prefetch_enable <= 1'b1;
            last_err_code       <= '0;
            cfg_16x8_int            <= 1'b0;
            cfg_dataflow_mode_int   <= 1'b0;
            cfg_lhs_tile_packed_int <= 1'b0;
            cfg_rhs_tile_packed_int <= 1'b0;
            use_per_channel_int     <= 1'b0;
            irq_enable          <= 1'b0;
            cfg_ia_reuse_num_int    <= '0;
            cfg_w_reuse_num_int     <= '0;
            cfg_row_groups_int      <= '0;
            cfg_row_tail_tiles_int  <= '0;
            cfg_col_groups_int      <= '0;
            cfg_col_tail_tiles_int  <= '0;
            cfg_ps_control_int      <= '0;
            cfg_shared_ia_banks_int <= SHARED_CAPABLE ? 32'd1 : 32'd0;
            calc_start_int          <= 1'b0;
            cfg_zo_perturb_en_int   <= 1'b0;
            cfg_zo_vpu_mode_int     <= 2'b00;
            zo_seed_load_pulse_int  <= 1'b0;
            cfg_zo_rwh_en_int       <= 1'b0;
            cfg_zo_sr_en_int        <= 1'b0;
            cfg_zo_ema_nodecay_int  <= 1'b0;
            cfg_zo_cls_en_int       <= 1'b0;
            cfg_zo_target_cls_int   <= 4'd0;
            cfg_zo_num_classes_int  <= 4'd0;
            cfg_zo_h_idx_int        <= 6'd0;
            cfg_zo_coord_en_int     <= 1'b0;
            cfg_zo_mu_sel_int       <= 1'b0;
            cfg_zo_seed_int         <= 32'h2468_ACE1;
            cfg_zo_diff_i8_int      <= 8'sd0;
            cfg_zo_neg_lr_q8_int    <= 16'sd0;
            npu_busy_q          <= 1'b0;
            done_sticky         <= 1'b0;
            last_done_data_q    <= 2'b00;
        end else begin
            calc_start_int <= 1'b0;
            zo_seed_load_pulse_int <= 1'b0;

            if (s_axil_bready && bvalid_q) begin
                bvalid_q <= 1'b0;
            end

            if (aw_accept) begin
                aw_word_addr_q <= s_axil_awaddr[13:2];
                awvalid_q      <= 1'b1;
            end

            if (w_accept) begin
                wdata_q  <= s_axil_wdata;
                wstrb_q  <= s_axil_wstrb;
                wvalid_q <= 1'b1;
            end

`ifndef ASIC_SYNTHESIS
            if (shadow_wr_fire) begin
                shadow_written_q[wr_shadow_idx] <= 1'b1;
            end
`endif

            if (write_commit) begin
                awvalid_q <= 1'b0;
                wvalid_q  <= 1'b0;
                bvalid_q  <= 1'b1;

                // Reject configuration changes and duplicate starts while a
                // task is active. STATUS W1C remains available during execution.
                bresp_q <= 2'b00;
                if (npu_busy_q && wr_word_addr != REG_STATUS) begin
                    bresp_q <= 2'b10;
                end else if (wr_word_addr == REG_CTRL && wr_strb[0] && wr_data[0] && !npu_sa_ready) begin
                    bresp_q <= 2'b10;
                end else if (wr_in_range) begin
                    case (wr_idx)
                        7'h00: begin // REG_CTRL
                            if (wr_strb[1]) begin
                                cfg_vector_enable_int   <= wr_data[8];
                                cfg_lhs_tile_packed_int <= wr_data[9];
                                cfg_rhs_tile_packed_int <= wr_data[10];
                            end
                            if (wr_strb[0]) begin
                                cfg_16bits_ia_int         <= wr_data[1];
                                use_per_channel_int       <= wr_data[2];
                                cfg_dataflow_mode_int     <= wr_data[3];
                                irq_enable            <= wr_data[4];
                                cfg_16x8_int              <= wr_data[5];
                                cfg_conv_enable_int       <= wr_data[6];
                                cfg_conv.bypass_cache <= wr_data[7];
                                if (wr_data[0]) begin
                                    calc_start_int    <= 1'b1;
                                    npu_busy_q    <= 1'b1;
                                    done_sticky   <= 1'b0;
                                    last_err_code <= 2'b00;
                                end
                            end
                        end
                        7'h2c: begin // REG_VECTOR_OP
                            if (wr_strb[0]) cfg_vector_op_int <= wr_data[3:0];
                            if (wr_strb[1]) cfg_vector_s16_int <= wr_data[8];
                        end
                        7'h2d: cfg_vector_length_int <= apply_wstrb(cfg_vector_length_int, wr_data, wr_strb);
                        7'h33: cfg_add_input1_multiplier_int <= apply_wstrb(cfg_add_input1_multiplier_int, wr_data, wr_strb);
                        7'h34: cfg_add_input1_shift_int <= apply_wstrb(cfg_add_input1_shift_int, wr_data, wr_strb);
                        7'h35: cfg_add_input2_multiplier_int <= apply_wstrb(cfg_add_input2_multiplier_int, wr_data, wr_strb);
                        7'h36: cfg_add_input2_shift_int <= apply_wstrb(cfg_add_input2_shift_int, wr_data, wr_strb);
                        7'h37: cfg_add_left_shift_int <= apply_wstrb(cfg_add_left_shift_int, wr_data, wr_strb);
                        7'h01: begin // REG_STATUS
                            if (wr_strb[0]) begin
                                if (wr_data[2]) begin
                                    done_sticky <= 1'b0;
                                end
                            end
                        end
                        7'h04: lhs_base_int <= apply_wstrb(lhs_base_int, wr_data, wr_strb);
                        7'h05: rhs_base_int <= apply_wstrb(rhs_base_int, wr_data, wr_strb);
                        7'h06: dst_base_int <= apply_wstrb(dst_base_int, wr_data, wr_strb);
                        7'h07: bias_base_int <= apply_wstrb(bias_base_int, wr_data, wr_strb);
                        7'h08: k_int <= apply_wstrb(k_int, wr_data, wr_strb);
                        7'h09: n_int <= apply_wstrb(n_int, wr_data, wr_strb);
                        7'h0a: m_int <= apply_wstrb(m_int, wr_data, wr_strb);
                        7'h0b: lhs_row_stride_b_int <= apply_wstrb(lhs_row_stride_b_int, wr_data, wr_strb);
                        7'h0c: rhs_col_stride_b_int <= apply_wstrb(rhs_col_stride_b_int, wr_data, wr_strb);
                        7'h0d: dst_row_stride_b_int <= apply_wstrb(dst_row_stride_b_int, wr_data, wr_strb);
                        7'h0e: lhs_zp_int <= apply_wstrb(lhs_zp_int, wr_data, wr_strb);
                        7'h0f: rhs_zp_int <= apply_wstrb(rhs_zp_int, wr_data, wr_strb);
                        7'h10: dst_zp_int <= apply_wstrb(dst_zp_int, wr_data, wr_strb);
                        7'h11: q_mult_pt_int <= apply_wstrb(q_mult_pt_int, wr_data, wr_strb);
                        7'h12: q_shift_pt_int <= apply_wstrb(q_shift_pt_int, wr_data, wr_strb);
                        7'h13: act_min_int <= apply_wstrb(act_min_int, wr_data, wr_strb);
                        7'h14: act_max_int <= apply_wstrb(act_max_int, wr_data, wr_strb);
                        7'h15: cfg_ia_reuse_num_int <= apply_wstrb(cfg_ia_reuse_num_int, wr_data, wr_strb);
                        7'h16: cfg_w_reuse_num_int <= apply_wstrb(cfg_w_reuse_num_int, wr_data, wr_strb);
                        7'h18: cfg_row_groups_int <= apply_wstrb(cfg_row_groups_int, wr_data, wr_strb);
                        7'h19: cfg_row_tail_tiles_int <= apply_wstrb(cfg_row_tail_tiles_int, wr_data, wr_strb);
                        7'h1a: cfg_col_groups_int <= apply_wstrb(cfg_col_groups_int, wr_data, wr_strb);
                        7'h1b: cfg_col_tail_tiles_int <= apply_wstrb(cfg_col_tail_tiles_int, wr_data, wr_strb);
                        7'h48: cfg_ps_control_int <= apply_wstrb(cfg_ps_control_int, wr_data, wr_strb);
                        7'h42: begin // REG_SHARED_IA_BANKS
                            if (shared_allocation_valid) begin
                                cfg_shared_ia_banks_int <= 32'(shared_ia_banks_next[p_shared_count_width-1:0]);
                            end else begin
                                bresp_q <= 2'b10;
                            end
                        end
                        7'h1d: cfg_conv.input_base <= apply_wstrb(cfg_conv.input_base, wr_data, wr_strb);
                        7'h1e: {cfg_conv.input_w,cfg_conv.input_h} <= apply_wstrb({cfg_conv.input_w,cfg_conv.input_h}, wr_data, wr_strb);
                        7'h1f: {cfg_conv.group_c,cfg_conv.input_c} <= apply_wstrb({cfg_conv.group_c,cfg_conv.input_c}, wr_data, wr_strb);
                        7'h20: cfg_conv.group_offset <= 16'(apply_wstrb({16'b0,cfg_conv.group_offset}, wr_data, wr_strb));
                        7'h21: {cfg_conv.kernel_w,cfg_conv.kernel_h} <= apply_wstrb({cfg_conv.kernel_w,cfg_conv.kernel_h}, wr_data, wr_strb);
                        7'h22: {cfg_conv.output_w,cfg_conv.output_h} <= apply_wstrb({cfg_conv.output_w,cfg_conv.output_h}, wr_data, wr_strb);
                        7'h23: {cfg_conv.stride_w,cfg_conv.stride_h} <= apply_wstrb({cfg_conv.stride_w,cfg_conv.stride_h}, wr_data, wr_strb);
                        7'h24: {cfg_conv.dilation_w,cfg_conv.dilation_h} <= apply_wstrb({cfg_conv.dilation_w,cfg_conv.dilation_h}, wr_data, wr_strb);
                        7'h25: {cfg_conv.pad_left,cfg_conv.pad_top} <= apply_wstrb({cfg_conv.pad_left,cfg_conv.pad_top}, wr_data, wr_strb);
                        7'h26: cfg_conv.input_offset <= 16'(apply_wstrb({{16{cfg_conv.input_offset[15]}},cfg_conv.input_offset}, wr_data, wr_strb));
                        7'h17: begin // REG_DATAFLOW
                            if (wr_strb[0]) begin
                                cfg_dataflow_mode_int <= wr_data[0];
                            end
                        end
                        7'h50: begin // REG_ZO_CTRL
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
                        7'h51: cfg_zo_seed_int <= apply_wstrb(cfg_zo_seed_int, wr_data, wr_strb);
                        7'h52: begin // REG_ZO_SCALAR
                            if (wr_strb[0]) cfg_zo_diff_i8_int <= wr_data[7:0];
                            if (wr_strb[1]) cfg_zo_neg_lr_q8_int[7:0] <= wr_data[15:8];
                            if (wr_strb[2]) cfg_zo_neg_lr_q8_int[15:8] <= wr_data[23:16];
                        end
                        default: begin
                        end
                    endcase
                end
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
