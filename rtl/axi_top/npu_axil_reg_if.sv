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

    output logic                        calc_start /* 启动已配置的 NPU 任务。 */,
    output logic                        cfg_conv_enable /* 启用卷积输入展开。 */,
    output logic                        cfg_vector_enable /* 选择向量计算任务。 */,
    output logic [3:0]                  cfg_vector_op /* 向量运算类型编码。 */,
    output logic                        cfg_vector_s16 /* 选择十六位向量数据格式。 */,
    output logic [31:0]                 cfg_vector_length /* 向量元素总数。 */,
    output logic signed [31:0]          cfg_add_input1_multiplier /* ADD 第一输入的量化乘数。 */,
    output logic signed [31:0]          cfg_add_input1_shift /* ADD 第一输入的量化移位量。 */,
    output logic signed [31:0]          cfg_add_input2_multiplier /* ADD 第二输入的量化乘数。 */,
    output logic signed [31:0]          cfg_add_input2_shift /* ADD 第二输入的量化移位量。 */,
    output logic signed [31:0]          cfg_add_left_shift /* ADD 输入共同使用的左移位数。 */,
    output conv_im2col_pkg::conv_cfg_t    cfg_conv /* 卷积尺寸、填充、步长与地址配置。 */,
    output logic                        cfg_16bits_ia /* 输入激活采用十六位元素。 */,
    output logic                        cfg_16x8 /* 选择十六位输入与八位权重的计算格式。 */,
    output logic                        cfg_dataflow_mode /* 矩阵数据流模式，零为 WS，一为 IS。 */,
    output logic                        cfg_lhs_tile_packed /* 左操作数按矩阵分块连续存放。 */,
    output logic                        cfg_rhs_tile_packed /* 右操作数按矩阵分块连续存放。 */,
    output logic                        use_per_channel /* 启用逐通道量化参数。 */,
    output logic [REG_WIDTH-1:0]        cfg_ia_reuse_num /* 输入激活分块的复用数量。 */,
    output logic [REG_WIDTH-1:0]        cfg_w_reuse_num /* 权重分块的复用数量。 */,
    output logic [REG_WIDTH-1:0] cfg_row_groups /* 流式维度的分块组数，WS 对应输出行，IS 对应输出列。 */,
    output logic [REG_WIDTH-1:0] cfg_row_tail_tiles /* 最后一个流式维度分组的有效分块数。 */,
    output logic [REG_WIDTH-1:0] cfg_col_groups /* 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。 */,
    output logic [REG_WIDTH-1:0] cfg_col_tail_tiles /* 最后一个驻留维度分组的有效分块数。 */,
    output logic [31:0] cfg_ps_control /* 部分和帧调度控制字。 */,
    output logic [31:0] cfg_shared_ia_banks /* 分配给输入激活的共享存储块数量。 */,

    output logic [REG_WIDTH-1:0]        lhs_base /* 左操作数起始字节地址。 */,
    output logic [REG_WIDTH-1:0]        rhs_base /* 右操作数起始字节地址。 */,
    output logic [REG_WIDTH-1:0]        dst_base /* 输出矩阵起始字节地址。 */,
    output logic [REG_WIDTH-1:0]        bias_base /* 偏置起始字节地址。 */,
    output logic signed [REG_WIDTH-1:0] lhs_zp /* 左操作数量化零点。 */,
    output logic signed [REG_WIDTH-1:0] rhs_zp /* 右操作数量化零点。 */,
    output logic signed [REG_WIDTH-1:0] dst_zp /* 输出量化零点。 */,
    output logic signed [REG_WIDTH-1:0] q_mult_pt /* 逐张量量化乘数。 */,
    output logic signed [REG_WIDTH-1:0] q_shift_pt /* 逐张量量化移位量。 */,
    output logic [REG_WIDTH-1:0]        k /* 输出矩阵行数。 */,
    output logic [REG_WIDTH-1:0]        n /* 矩阵乘法的归约长度。 */,
    output logic [REG_WIDTH-1:0]        m /* 输出矩阵列数。 */,
    output logic [REG_WIDTH-1:0]        lhs_row_stride_b /* 左操作数相邻行的字节步长。 */,
    output logic [REG_WIDTH-1:0]        rhs_col_stride_b /* 右操作数相邻列的字节步长。 */,
    output logic [REG_WIDTH-1:0]        dst_row_stride_b /* 输出矩阵相邻行的字节步长。 */,
    output logic signed [REG_WIDTH-1:0] act_min /* 输出激活裁剪下限。 */,
    output logic signed [REG_WIDTH-1:0] act_max /* 输出激活裁剪上限。 */,

    input  wire                         npu_sa_ready /* NPU 可接收新任务。 */,
    input  wire                         npu_done_valid /* 任务完成状态有效。 */,
    output wire                         npu_done_ready /* 可接收任务完成状态。 */,
    input  wire [1:0]                   npu_err_code /* 本次任务错误码。 */,
    input  wire [4:0]                   s16_task_status = 5'b0 /* 最近一次十六位空间任务状态。 */,
    output logic                        cfg_zo_perturb_en /* LCV-QZO Phase 0 权重 ±1 扰动使能。 */,
    output logic [1:0]                  cfg_zo_vpu_mode /* LCV-QZO VPU 模式：00 正常，01 EMA，10 UPD。 */,
    output logic                        zo_seed_load_pulse /* LCV-QZO LFSR 种子装载与 L1 清零单拍脉冲。 */,
    output logic                        cfg_zo_rwh_en /* ORCA-QZO 随机化 Walsh-Hadamard 正交扰动使能。 */,
    output logic                        cfg_zo_sr_en /* ORCA-QZO 8 位 LFSR 硬件随机舍入使能。 */,
    output logic                        cfg_zo_ema_nodecay /* ORCA-QZO 交错微批无衰减累积使能。 */,
    output logic                        cfg_zo_cls_en /* ORCA-QZO 按类掩码更新使能。 */,
    output logic [3:0]                  cfg_zo_target_cls /* ORCA-QZO 目标类别索引。 */,
    output logic [3:0]                  cfg_zo_num_classes /* ORCA-QZO 类别总数（0 按 1 处理）。 */,
    output logic [5:0]                  cfg_zo_h_idx /* ORCA-QZO 64 维 Walsh-Hadamard 行索引。 */,
    output logic [31:0]                 cfg_zo_seed /* LCV-QZO 32 位 LFSR 种子。 */,
    output logic signed [7:0]           cfg_zo_diff_i8 /* LCV-QZO 满量程 INT8 差分标量。 */,
    output logic signed [15:0]          cfg_zo_neg_lr_q8 /* LCV-QZO 负学习率 -eta_Q8。 */,
    input  wire [4:0]                   zo_clz_k_out = 5'd23 /* LCV-QZO CLZ24 动态移位量。 */,
    input  wire [31:0]                  zo_l1_abs_acc = 32'd0 /* LCV-QZO 32 位 L1 累加值。 */,

    output wire                         irq /* NPU 中断请求。 */,
    output wire                         npu_busy /* NPU 正在执行任务。 */,
    output wire [31:0]                  status_bits /* 汇总的任务与接口状态位。 */
);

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

    logic [AXIL_ADDR_WIDTH-1:0] awaddr_q;
    logic                       awvalid_q;
    logic [AXIL_DATA_WIDTH-1:0] wdata_q;
    logic [STRB_WIDTH-1:0]      wstrb_q;
    logic                       wvalid_q;
    logic                       bvalid_q;
    logic [1:0] bresp_q;
    logic [AXIL_DATA_WIDTH-1:0] rdata_q;
    logic                       rvalid_q;

    logic [REG_WIDTH-1:0]       last_done_data;
    logic                       irq_enable;
    logic                       done_sticky;
    logic                       npu_busy_q;
    logic [1:0] last_err_code;

    wire aw_accept = s_axil_awvalid && s_axil_awready;
    wire w_accept  = s_axil_wvalid  && s_axil_wready;
    wire ar_accept = s_axil_arvalid && s_axil_arready;

    wire [AXIL_ADDR_WIDTH-1:0] wr_addr = awaddr_q;
    wire [AXIL_DATA_WIDTH-1:0] wr_data = wdata_q;
    wire [STRB_WIDTH-1:0]      wr_strb = wstrb_q;
    wire write_commit = !bvalid_q && awvalid_q && wvalid_q;

    wire [11:0] wr_word_addr = wr_addr[13:2];
    wire [11:0] rd_word_addr = s_axil_araddr[13:2];
    wire ctrl_start_commit = write_commit && !npu_busy_q && npu_sa_ready && (wr_word_addr == REG_CTRL) && wr_strb[0] && wr_data[0];

    localparam int p_read_addr_width = $clog2(REG_ZO_CLZ_STAT + 1);
    localparam int p_read_group_bits = 4;
    localparam int p_read_group_count = 1 << (p_read_addr_width - p_read_group_bits);
    logic [AXIL_DATA_WIDTH-1:0] read_data_next;
    logic [AXIL_DATA_WIDTH-1:0] read_words [0:(1 << p_read_addr_width)-1];
    logic [AXIL_DATA_WIDTH-1:0] read_group_data [0:p_read_group_count-1];
    logic [AXIL_DATA_WIDTH-1:0] read_selected_data;
    wire [31:0] shared_ia_banks_next = apply_wstrb(cfg_shared_ia_banks, wr_data, wr_strb);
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

    // 读回字表保持各寄存器的位布局，未使用的地址返回零值。
    always_comb begin
        for (int word = 0; word < (1 << p_read_addr_width); word++) begin
            read_words[word] = '0;
        end
        read_words[p_read_addr_width'(REG_CTRL)][10:9] = {cfg_rhs_tile_packed, cfg_lhs_tile_packed};
        read_words[p_read_addr_width'(REG_CTRL)][8] = cfg_vector_enable;
        read_words[p_read_addr_width'(REG_CTRL)][7:1] = {cfg_conv.bypass_cache, cfg_conv_enable, cfg_16x8, irq_enable, cfg_dataflow_mode,
                                    use_per_channel, cfg_16bits_ia};
        read_words[p_read_addr_width'(REG_VECTOR_OP)] = {23'b0, cfg_vector_s16, 4'b0, cfg_vector_op};
        read_words[p_read_addr_width'(REG_MATRIX_CAPS)] = {8'(MATRIX_SIZE), 8'(MATRIX_PS_FRAMES),
                                      8'(MATRIX_IA_CACHE_BLOCKS),
                                      8'((MATRIX_LAYOUT_CAPABLE ? 3 : 0) |
                                         (MATRIX_IS_CAPABLE ? 4 : 0))};
        read_words[p_read_addr_width'(REG_MATRIX_PS_ROWS)] = MATRIX_PS_ROWS;
        read_words[p_read_addr_width'(REG_MATRIX_OUTPUT_BANKS)] = {16'(MATRIX_S16_BANKS), 16'(MATRIX_S8_BANKS)};
        read_words[p_read_addr_width'(REG_DMA_MAX_BYTES)] = DMA_MAX_BYTES;
        read_words[p_read_addr_width'(REG_AXI_DATA_BITS)] = AXI_DATA_BITS;
        read_words[p_read_addr_width'(REG_VECTOR_S16_CAPS)] = {30'd0, {2{VECTOR_S16_SPATIAL_CAPABLE}}};
        read_words[p_read_addr_width'(REG_VECTOR_S16_STATUS)] = {27'd0, s16_task_status};
        read_words[p_read_addr_width'(REG_VECTOR_LENGTH)] = cfg_vector_length;
        read_words[p_read_addr_width'(REG_VECTOR_CAPS)] = VECTOR_ENGINE_CAPABLE ?
            {8'd1, 8'(DW_MAX_TAPS), 8'(VECTOR_PE_COUNT), 8'hff} : 32'd0;
        read_words[p_read_addr_width'(REG_VECTOR_CYCLES)] = 32'd0;
        read_words[p_read_addr_width'(REG_VECTOR_COMPUTE)] = 32'd0;
        read_words[p_read_addr_width'(REG_VECTOR_DMA_WAIT)] = 32'd0;
        read_words[p_read_addr_width'(REG_SOFTMAX_MAX_DEPTH)] = VECTOR_ENGINE_CAPABLE ? 32'(SOFTMAX_MAX_DEPTH) : 32'd0;
        read_words[p_read_addr_width'(REG_POOL_MAX_TAPS)] = VECTOR_ENGINE_CAPABLE ? 32'(POOL_MAX_TAPS) : 32'd0;
        read_words[p_read_addr_width'(REG_ADD_INPUT1_MULT)] = cfg_add_input1_multiplier;
        read_words[p_read_addr_width'(REG_ADD_INPUT1_SHIFT)] = cfg_add_input1_shift;
        read_words[p_read_addr_width'(REG_ADD_INPUT2_MULT)] = cfg_add_input2_multiplier;
        read_words[p_read_addr_width'(REG_ADD_INPUT2_SHIFT)] = cfg_add_input2_shift;
        read_words[p_read_addr_width'(REG_ADD_LEFT_SHIFT)] = cfg_add_left_shift;
        read_words[p_read_addr_width'(REG_STATUS)][7:0] = status_bits[7:0];
        read_words[p_read_addr_width'(REG_WB_DATA)] = last_done_data;
        read_words[p_read_addr_width'(REG_LHS_BASE)] = lhs_base;
        read_words[p_read_addr_width'(REG_RHS_BASE)] = rhs_base;
        read_words[p_read_addr_width'(REG_DST_BASE)] = dst_base;
        read_words[p_read_addr_width'(REG_BIAS_BASE)] = bias_base;
        read_words[p_read_addr_width'(REG_K)] = k;
        read_words[p_read_addr_width'(REG_N)] = n;
        read_words[p_read_addr_width'(REG_M)] = m;
        read_words[p_read_addr_width'(REG_LHS_STRIDE_B)] = lhs_row_stride_b;
        read_words[p_read_addr_width'(REG_RHS_STRIDE_B)] = rhs_col_stride_b;
        read_words[p_read_addr_width'(REG_DST_STRIDE_B)] = dst_row_stride_b;
        read_words[p_read_addr_width'(REG_LHS_ZP)] = lhs_zp;
        read_words[p_read_addr_width'(REG_RHS_ZP)] = rhs_zp;
        read_words[p_read_addr_width'(REG_DST_ZP)] = dst_zp;
        read_words[p_read_addr_width'(REG_Q_MULT)] = q_mult_pt;
        read_words[p_read_addr_width'(REG_Q_SHIFT)] = q_shift_pt;
        read_words[p_read_addr_width'(REG_ACT_MIN)] = act_min;
        read_words[p_read_addr_width'(REG_ACT_MAX)] = act_max;
        read_words[p_read_addr_width'(REG_IA_REUSE)] = cfg_ia_reuse_num;
        read_words[p_read_addr_width'(REG_W_REUSE)] = cfg_w_reuse_num;
        read_words[p_read_addr_width'(REG_DATAFLOW)][0] = cfg_dataflow_mode;
        read_words[p_read_addr_width'(REG_ROW_GROUPS)] = cfg_row_groups;
        read_words[p_read_addr_width'(REG_ROW_TAIL_TILES)] = cfg_row_tail_tiles;
        read_words[p_read_addr_width'(REG_COL_GROUPS)] = cfg_col_groups;
        read_words[p_read_addr_width'(REG_COL_TAIL_TILES)] = cfg_col_tail_tiles;
        read_words[p_read_addr_width'(REG_CONFIG_ABI)] = 32'd2;
        read_words[p_read_addr_width'(REG_PS_CONTROL)] = cfg_ps_control;
        read_words[p_read_addr_width'(REG_PS_CAPS)] = PS_CAPS;
        read_words[p_read_addr_width'(REG_PS_COMMANDS)] = 32'd0;
        read_words[p_read_addr_width'(REG_PS_PRESSURE)] = 32'd0;
        read_words[p_read_addr_width'(REG_PS_EARLY_FINISH)] = 32'd0;
        read_words[p_read_addr_width'(REG_PS_POOL_BYTES)] = SHARED_CAPABLE ?
            32'(SHARED_TOTAL_BYTES) - cfg_shared_ia_banks * 32'(SHARED_BANK_BYTES) : 32'(PS_POOL_BYTES);
        read_words[p_read_addr_width'(REG_IA_CACHE_BYTES)] = SHARED_CAPABLE ?
            cfg_shared_ia_banks * 32'(SHARED_BANK_BYTES) : 32'(IA_CACHE_BYTES);
        read_words[p_read_addr_width'(REG_IM2COL_CACHE_BYTES)] = CONV_CAPABLE ? 32'(CONV_CACHE_BYTES) : 32'd0;
        read_words[p_read_addr_width'(REG_SHARED_TOTAL_BYTES)] = SHARED_CAPABLE ? 32'(SHARED_TOTAL_BYTES) : 32'd0;
        read_words[p_read_addr_width'(REG_SHARED_BANK_BYTES)] = SHARED_CAPABLE ? 32'(SHARED_BANK_BYTES) : 32'd0;
        read_words[p_read_addr_width'(REG_SHARED_IA_BANKS)] = cfg_shared_ia_banks;
        read_words[p_read_addr_width'(REG_SHARED_IA_BANK_MASK)] = SHARED_CAPABLE ? SHARED_IA_BANK_MASK : 32'd0;
        read_words[p_read_addr_width'(REG_PS_DIRECTORY_ROWS)] = SHARED_CAPABLE ? 32'(PS_DIRECTORY_ROWS) : 32'd0;
        read_words[p_read_addr_width'(12'h01d)] = cfg_conv.input_base;
        read_words[p_read_addr_width'(12'h01e)] = {cfg_conv.input_w, cfg_conv.input_h};
        read_words[p_read_addr_width'(12'h01f)] = {cfg_conv.group_c, cfg_conv.input_c};
        read_words[p_read_addr_width'(12'h020)] = {16'b0, cfg_conv.group_offset};
        read_words[p_read_addr_width'(12'h021)] = {cfg_conv.kernel_w, cfg_conv.kernel_h};
        read_words[p_read_addr_width'(12'h022)] = {cfg_conv.output_w, cfg_conv.output_h};
        read_words[p_read_addr_width'(12'h023)] = {cfg_conv.stride_w, cfg_conv.stride_h};
        read_words[p_read_addr_width'(12'h024)] = {cfg_conv.dilation_w, cfg_conv.dilation_h};
        read_words[p_read_addr_width'(12'h025)] = {cfg_conv.pad_left, cfg_conv.pad_top};
        read_words[p_read_addr_width'(12'h026)] = {{16{cfg_conv.input_offset[15]}}, cfg_conv.input_offset};
        read_words[p_read_addr_width'(12'h027)] = CONV_CAPABLE ?
            (32'h0001_0003 | (CONV_IS_CAPABLE ? 32'h0000_0004 : 32'b0)) : 32'b0;
        read_words[p_read_addr_width'(12'h028)] = 32'd0;
        read_words[p_read_addr_width'(12'h029)] = 32'd0;
        read_words[p_read_addr_width'(12'h02a)] = 32'd0;
        read_words[p_read_addr_width'(12'h02b)] = 32'd0;
        read_words[p_read_addr_width'(REG_ID)] = NPU_ID;
        read_words[p_read_addr_width'(REG_ZO_CTRL)] = {
            10'd0, cfg_zo_h_idx, cfg_zo_num_classes, cfg_zo_target_cls,
            cfg_zo_cls_en, cfg_zo_ema_nodecay, cfg_zo_sr_en, cfg_zo_rwh_en,
            1'b0, cfg_zo_vpu_mode, cfg_zo_perturb_en};
        read_words[p_read_addr_width'(REG_ZO_SEED)] = cfg_zo_seed;
        read_words[p_read_addr_width'(REG_ZO_SCALAR)] = {8'd0, cfg_zo_neg_lr_q8, cfg_zo_diff_i8};
        read_words[p_read_addr_width'(REG_ZO_CLZ_STAT)] = {zo_l1_abs_acc[31:5], zo_clz_k_out};
    end

    // 每组包含十六个读回字，组内由低位地址选择。
    for (genvar group_index = 0; group_index < p_read_group_count; group_index++) begin : g_read_group
        assign read_group_data[group_index] = read_words[
            {(p_read_addr_width-p_read_group_bits)'(group_index),
             rd_word_addr[p_read_group_bits-1:0]}];
    end

    // 高位地址的比较条件互斥，直接选择对应组的数据。
    always_comb begin
        read_selected_data = '0;
        for (int group_index = 0; group_index < p_read_group_count; group_index++) begin
            if (rd_word_addr[p_read_addr_width-1:p_read_group_bits] ==
                (p_read_addr_width-p_read_group_bits)'(group_index)) begin
                read_selected_data = read_group_data[group_index];
            end
        end
    end

    // 完整地址有效时才采用选择结果；越界地址及未知地址保持默认零值。
    always_comb begin
        read_data_next = '0;
        if (32'(rd_word_addr) < (32'd1 << p_read_addr_width)) begin
            read_data_next = read_selected_data;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            awaddr_q            <= '0;
            awvalid_q           <= 1'b0;
            wdata_q             <= '0;
            wstrb_q             <= '0;
            wvalid_q            <= 1'b0;
            bvalid_q            <= 1'b0;
            bresp_q             <= 2'b00;
            rdata_q             <= '0;
            rvalid_q            <= 1'b0;
            lhs_base            <= '0;
            rhs_base            <= '0;
            dst_base            <= '0;
            bias_base           <= '0;
            k                   <= '0;
            n                   <= '0;
            m                   <= '0;
            lhs_row_stride_b    <= '0;
            rhs_col_stride_b    <= '0;
            dst_row_stride_b    <= '0;
            lhs_zp              <= '0;
            rhs_zp              <= '0;
            dst_zp              <= '0;
            q_mult_pt           <= '0;
            q_shift_pt          <= '0;
            act_min             <= '0;
            act_max             <= '0;
            cfg_16bits_ia       <= 1'b0;
            cfg_conv_enable     <= 1'b0;
            cfg_vector_enable       <= 1'b0;
            cfg_vector_op           <= '0;
            cfg_vector_s16   <= 1'b0;
            cfg_vector_length       <= '0;
            cfg_add_input1_multiplier <= '0;
            cfg_add_input1_shift <= '0;
            cfg_add_input2_multiplier <= '0;
            cfg_add_input2_shift <= '0;
            cfg_add_left_shift <= '0;
            cfg_conv            <= '0;
            cfg_conv.windowed <= 1'b1;
            cfg_conv.prefetch_enable <= 1'b1;
            last_err_code       <= '0;
            cfg_16x8            <= 1'b0;
            cfg_dataflow_mode   <= 1'b0;
            cfg_lhs_tile_packed <= 1'b0;
            cfg_rhs_tile_packed <= 1'b0;
            use_per_channel     <= 1'b0;
            irq_enable          <= 1'b0;
            cfg_ia_reuse_num    <= '0;
            cfg_w_reuse_num     <= '0;
            cfg_row_groups <= '0;
            cfg_row_tail_tiles <= '0;
            cfg_col_groups <= '0;
            cfg_col_tail_tiles <= '0;
            cfg_ps_control <= '0;
            cfg_shared_ia_banks <= SHARED_CAPABLE ? 32'd1 : 32'd0;
            calc_start          <= 1'b0;
            cfg_zo_perturb_en   <= 1'b0;
            cfg_zo_vpu_mode     <= 2'b00;
            zo_seed_load_pulse  <= 1'b0;
            cfg_zo_rwh_en       <= 1'b0;
            cfg_zo_sr_en        <= 1'b0;
            cfg_zo_ema_nodecay  <= 1'b0;
            cfg_zo_cls_en       <= 1'b0;
            cfg_zo_target_cls   <= 4'd0;
            cfg_zo_num_classes  <= 4'd0;
            cfg_zo_h_idx        <= 6'd0;
            cfg_zo_seed         <= 32'h2468_ACE1;
            cfg_zo_diff_i8      <= 8'sd0;
            cfg_zo_neg_lr_q8    <= 16'sd0;
            npu_busy_q          <= 1'b0;
            done_sticky         <= 1'b0;
            last_done_data      <= '0;
        end else begin
            calc_start <= 1'b0;
            zo_seed_load_pulse <= 1'b0;

            if (s_axil_bready && bvalid_q) begin
                bvalid_q <= 1'b0;
            end

            if (aw_accept) begin
                awaddr_q  <= s_axil_awaddr;
                awvalid_q <= 1'b1;
            end

            if (w_accept) begin
                wdata_q  <= s_axil_wdata;
                wstrb_q  <= s_axil_wstrb;
                wvalid_q <= 1'b1;
            end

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
                end else case (wr_word_addr)
                    REG_CTRL: begin
                        if (wr_strb[1]) begin
                            cfg_vector_enable <= wr_data[8];
                            cfg_lhs_tile_packed <= wr_data[9];
                            cfg_rhs_tile_packed <= wr_data[10];
                        end
                        if (wr_strb[0]) begin
                            cfg_16bits_ia     <= wr_data[1];
                            use_per_channel   <= wr_data[2];
                            cfg_dataflow_mode <= wr_data[3];
                            irq_enable        <= wr_data[4];
                            cfg_16x8           <= wr_data[5];
                            cfg_conv_enable     <= wr_data[6];
                            cfg_conv.bypass_cache <= wr_data[7];
                            if (wr_data[0]) begin
                                calc_start    <= 1'b1;
                                npu_busy_q    <= 1'b1;
                                done_sticky   <= 1'b0;
                                last_err_code <= 2'b00;
                            end
                        end
                    end
                    REG_VECTOR_OP: begin
                        if (wr_strb[0]) cfg_vector_op <= wr_data[3:0];
                        if (wr_strb[1]) cfg_vector_s16 <= wr_data[8];
                    end
                    REG_VECTOR_LENGTH: cfg_vector_length <= apply_wstrb(cfg_vector_length, wr_data, wr_strb);
                    REG_ADD_INPUT1_MULT: cfg_add_input1_multiplier <= apply_wstrb(cfg_add_input1_multiplier, wr_data, wr_strb);
                    REG_ADD_INPUT1_SHIFT: cfg_add_input1_shift <= apply_wstrb(cfg_add_input1_shift, wr_data, wr_strb);
                    REG_ADD_INPUT2_MULT: cfg_add_input2_multiplier <= apply_wstrb(cfg_add_input2_multiplier, wr_data, wr_strb);
                    REG_ADD_INPUT2_SHIFT: cfg_add_input2_shift <= apply_wstrb(cfg_add_input2_shift, wr_data, wr_strb);
                    REG_ADD_LEFT_SHIFT: cfg_add_left_shift <= apply_wstrb(cfg_add_left_shift, wr_data, wr_strb);
                    REG_STATUS: begin
                        if (wr_strb[0]) begin
                            if (wr_data[2]) begin
                                done_sticky <= 1'b0;
                            end
                        end
                    end
                    REG_LHS_BASE:     lhs_base <= apply_wstrb(lhs_base, wr_data, wr_strb);
                    REG_RHS_BASE:     rhs_base <= apply_wstrb(rhs_base, wr_data, wr_strb);
                    REG_DST_BASE:     dst_base <= apply_wstrb(dst_base, wr_data, wr_strb);
                    REG_BIAS_BASE:    bias_base <= apply_wstrb(bias_base, wr_data, wr_strb);
                    REG_K:            k <= apply_wstrb(k, wr_data, wr_strb);
                    REG_N:            n <= apply_wstrb(n, wr_data, wr_strb);
                    REG_M:            m <= apply_wstrb(m, wr_data, wr_strb);
                    REG_LHS_STRIDE_B: lhs_row_stride_b <= apply_wstrb(lhs_row_stride_b, wr_data, wr_strb);
                    REG_RHS_STRIDE_B: rhs_col_stride_b <= apply_wstrb(rhs_col_stride_b, wr_data, wr_strb);
                    REG_DST_STRIDE_B: dst_row_stride_b <= apply_wstrb(dst_row_stride_b, wr_data, wr_strb);
                    REG_LHS_ZP:       lhs_zp <= apply_wstrb(lhs_zp, wr_data, wr_strb);
                    REG_RHS_ZP:       rhs_zp <= apply_wstrb(rhs_zp, wr_data, wr_strb);
                    REG_DST_ZP:       dst_zp <= apply_wstrb(dst_zp, wr_data, wr_strb);
                    REG_Q_MULT:       q_mult_pt <= apply_wstrb(q_mult_pt, wr_data, wr_strb);
                    REG_Q_SHIFT:      q_shift_pt <= apply_wstrb(q_shift_pt, wr_data, wr_strb);
                    REG_ACT_MIN:      act_min <= apply_wstrb(act_min, wr_data, wr_strb);
                    REG_ACT_MAX:      act_max <= apply_wstrb(act_max, wr_data, wr_strb);
                    REG_IA_REUSE:     cfg_ia_reuse_num <= apply_wstrb(cfg_ia_reuse_num, wr_data, wr_strb);
                    REG_W_REUSE:      cfg_w_reuse_num <= apply_wstrb(cfg_w_reuse_num, wr_data, wr_strb);
                    REG_ROW_GROUPS: cfg_row_groups <= apply_wstrb(cfg_row_groups, wr_data, wr_strb);
                    REG_ROW_TAIL_TILES: cfg_row_tail_tiles <= apply_wstrb(cfg_row_tail_tiles, wr_data, wr_strb);
                    REG_COL_GROUPS: cfg_col_groups <= apply_wstrb(cfg_col_groups, wr_data, wr_strb);
                    REG_COL_TAIL_TILES: cfg_col_tail_tiles <= apply_wstrb(cfg_col_tail_tiles, wr_data, wr_strb);
                    REG_PS_CONTROL: cfg_ps_control <= apply_wstrb(cfg_ps_control, wr_data, wr_strb);
                    REG_SHARED_IA_BANKS: begin
                        if (shared_allocation_valid) begin
                            cfg_shared_ia_banks <= 32'(shared_ia_banks_next[p_shared_count_width-1:0]);
                        end
                        else bresp_q <= 2'b10;
                    end
                    12'h01d: cfg_conv.input_base <= apply_wstrb(cfg_conv.input_base, wr_data, wr_strb);
                    12'h01e: {cfg_conv.input_w,cfg_conv.input_h} <= apply_wstrb({cfg_conv.input_w,cfg_conv.input_h}, wr_data, wr_strb);
                    12'h01f: {cfg_conv.group_c,cfg_conv.input_c} <= apply_wstrb({cfg_conv.group_c,cfg_conv.input_c}, wr_data, wr_strb);
                    12'h020: cfg_conv.group_offset <= 16'(apply_wstrb({16'b0,cfg_conv.group_offset}, wr_data, wr_strb));
                    12'h021: {cfg_conv.kernel_w,cfg_conv.kernel_h} <= apply_wstrb({cfg_conv.kernel_w,cfg_conv.kernel_h}, wr_data, wr_strb);
                    12'h022: {cfg_conv.output_w,cfg_conv.output_h} <= apply_wstrb({cfg_conv.output_w,cfg_conv.output_h}, wr_data, wr_strb);
                    12'h023: {cfg_conv.stride_w,cfg_conv.stride_h} <= apply_wstrb({cfg_conv.stride_w,cfg_conv.stride_h}, wr_data, wr_strb);
                    12'h024: {cfg_conv.dilation_w,cfg_conv.dilation_h} <= apply_wstrb({cfg_conv.dilation_w,cfg_conv.dilation_h}, wr_data, wr_strb);
                    12'h025: {cfg_conv.pad_left,cfg_conv.pad_top} <= apply_wstrb({cfg_conv.pad_left,cfg_conv.pad_top}, wr_data, wr_strb);
                    12'h026: cfg_conv.input_offset <= 16'(apply_wstrb({{16{cfg_conv.input_offset[15]}},cfg_conv.input_offset}, wr_data, wr_strb));
                    REG_DATAFLOW: begin
                        if (wr_strb[0]) begin
                            cfg_dataflow_mode <= wr_data[0];
                        end
                    end
                    REG_ZO_CTRL: begin
                        if (wr_strb[0]) begin
                            cfg_zo_perturb_en  <= wr_data[0];
                            cfg_zo_vpu_mode    <= wr_data[2:1];
                            if (wr_data[3]) zo_seed_load_pulse <= 1'b1;
                            cfg_zo_rwh_en      <= wr_data[4];
                            cfg_zo_sr_en       <= wr_data[5];
                            cfg_zo_ema_nodecay <= wr_data[6];
                            cfg_zo_cls_en      <= wr_data[7];
                        end
                        if (wr_strb[1]) begin
                            cfg_zo_target_cls  <= wr_data[11:8];
                            cfg_zo_num_classes <= wr_data[15:12];
                        end
                        if (wr_strb[2]) begin
                            cfg_zo_h_idx       <= wr_data[21:16];
                        end
                    end
                    REG_ZO_SEED: cfg_zo_seed <= apply_wstrb(cfg_zo_seed, wr_data, wr_strb);
                    REG_ZO_SCALAR: begin
                        if (wr_strb[0]) cfg_zo_diff_i8 <= wr_data[7:0];
                        if (wr_strb[1]) cfg_zo_neg_lr_q8[7:0] <= wr_data[15:8];
                        if (wr_strb[2]) cfg_zo_neg_lr_q8[15:8] <= wr_data[23:16];
                    end
                    default: begin
                    end
                endcase
            end

            if (rvalid_q && s_axil_rready) begin
                rvalid_q <= 1'b0;
            end

            if (ar_accept) begin
                rdata_q  <= read_data_next;
                rvalid_q <= 1'b1;
            end

            if (calc_start) begin
                npu_busy_q <= 1'b1;
            end

            if (npu_done_valid && npu_done_ready && !ctrl_start_commit) begin
                npu_busy_q    <= 1'b0;
                done_sticky   <= 1'b1;
                last_done_data <= {{(REG_WIDTH-2){1'b0}}, npu_err_code};
                last_err_code <= npu_err_code;
            end
        end
    end

    wire unused_axil_prot = ^{s_axil_awprot, s_axil_arprot};

endmodule
