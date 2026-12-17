/* 连接 AXI-Lite 配置接口与 NPU 计算顶层，输出数据搬运请求和任务状态。 */ module npu_axil_top #(
`default_nettype none

    parameter int unsigned AXIL_DATA_WIDTH = 32,
    parameter int unsigned AXIL_ADDR_WIDTH = 16,
    parameter int unsigned WEIGHT_WIDTH    = 16,
    parameter int unsigned DATA_WIDTH      = 16,
    parameter int unsigned SIZE            = 16,
    parameter int unsigned BUS_WIDTH       = 32,
    parameter int unsigned REG_WIDTH       = 32,
    parameter int unsigned AXI_ADDR_WIDTH  = 32,
    parameter int unsigned NPU_ADDR_WIDTH  = AXI_ADDR_WIDTH,
    parameter int unsigned IA_CACHE_BLOCKS = 4,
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
    parameter int unsigned SHARED_TOTAL_BYTES = SHARED_BANK_COUNT != 0 ? SHARED_BANK_COUNT * SHARED_BANK_BYTES :
        IA_CACHE_BLOCKS * SIZE * SIZE * DATA_WIDTH / 8 + PS_POOL_BYTES,
    parameter bit FRAME_PREFETCH_ENABLE = 1'b1,
    parameter int unsigned IM2COL_CACHE_BYTES = 8192,
    parameter int unsigned CONV_CACHE_WAYS = 2,
    parameter int unsigned CONV_LINE_BYTES = 128,
    parameter int unsigned CONV_CACHE_SETS = IM2COL_CACHE_BYTES / (CONV_CACHE_WAYS * CONV_LINE_BYTES),
    parameter int unsigned ENABLE_VECTOR_ENGINE = 1,
    parameter int unsigned VECTOR_PE_COUNT = (SIZE < 16) ? SIZE : 16,
    parameter bit ENABLE_VECTOR_S16_SPATIAL = 1'b1,
    parameter bit ENABLE_VECTOR_S16_CAPABILITY = 1'b1, // 向软件公布十六位空间运算能力。
    parameter bit S16_WINDOW_COALESCE = 1'b1, // 合并十六位窗口的分段响应。
    parameter int unsigned DW_MAX_TAPS = 49,
    parameter int unsigned POOL_MAX_TAPS = 256,
    parameter int unsigned PS_FRAME_COUNT  = SIZE,
    parameter int unsigned PS_STORAGE_ROWS = ((3*SIZE)-1)*(PS_FRAME_COUNT+1),
    parameter int unsigned OA_S16_FIFO_BANKS_MAX = 4,
    parameter int unsigned DMA_MAX_BYTES = 256 * (BUS_WIDTH / 8),
    parameter int unsigned AXI_READ_OUTSTANDING = 4,
    parameter int unsigned AXI_WRITE_OUTSTANDING = AXI_READ_OUTSTANDING,
    parameter int unsigned ENABLE_IS_MODE = 1,
    parameter int unsigned ENABLE_PER_CHANNEL = 1,
    parameter int unsigned OA_FIFO_BANKS_MAX = 0,
    parameter int unsigned ENABLE_CLOCK_GATING = 1
) (
    input  wire clk /* 模块工作时钟。 */,
    input  wire rst_n /* 低电平有效复位。 */,

    input  wire [AXIL_ADDR_WIDTH-1:0] s_axil_awaddr /* AXI-Lite 从接口的写地址。 */,
    input  wire [2:0]                 s_axil_awprot /* AXI-Lite 从接口的写访问保护属性。 */,
    input  wire                       s_axil_awvalid /* AXI-Lite 从接口的写地址有效。 */,
    output wire                       s_axil_awready /* AXI-Lite 从接口的可接收写地址。 */,
    input  wire [AXIL_DATA_WIDTH-1:0] s_axil_wdata /* AXI-Lite 从接口的写入数据。 */,
    input  wire [AXIL_DATA_WIDTH/8-1:0] s_axil_wstrb /* AXI-Lite 从接口的写入字节使能。 */,
    input  wire                       s_axil_wvalid /* AXI-Lite 从接口的写数据有效。 */,
    output wire                       s_axil_wready /* AXI-Lite 从接口的可接收写数据。 */,
    output wire [1:0]                 s_axil_bresp /* AXI-Lite 从接口的写响应状态。 */,
    output wire                       s_axil_bvalid /* AXI-Lite 从接口的写响应有效。 */,
    input  wire                       s_axil_bready /* AXI-Lite 从接口的可接收写响应。 */,
    input  wire [AXIL_ADDR_WIDTH-1:0] s_axil_araddr /* AXI-Lite 从接口的读地址。 */,
    input  wire [2:0]                 s_axil_arprot /* AXI-Lite 从接口的读访问保护属性。 */,
    input  wire                       s_axil_arvalid /* AXI-Lite 从接口的读地址有效。 */,
    output wire                       s_axil_arready /* AXI-Lite 从接口的可接收读地址。 */,
    output wire [AXIL_DATA_WIDTH-1:0] s_axil_rdata /* AXI-Lite 从接口的读取数据。 */,
    output wire [1:0]                 s_axil_rresp /* AXI-Lite 从接口的读响应状态。 */,
    output wire                       s_axil_rvalid /* AXI-Lite 从接口的读响应有效。 */,
    input  wire                       s_axil_rready /* AXI-Lite 从接口的可接收读响应。 */,

    output wire                         m_axi_arvalid /* AXI 主接口的读地址有效。 */,
    input  wire                         m_axi_arready /* AXI 主接口的可接收读地址。 */,
    output wire [AXI_ADDR_WIDTH-1:0]    m_axi_araddr /* AXI 主接口的读地址。 */,
    output wire [3:0]                   m_axi_arcache /* AXI 主接口的读事务缓存属性。 */,
    output wire [2:0]                   m_axi_arprot /* AXI 主接口的读访问保护属性。 */,
    output wire [1:0]                   m_axi_arlock /* AXI 主接口的读事务锁定属性。 */,
    output wire [1:0]                   m_axi_arburst /* AXI 主接口的读突发地址模式。 */,
    output wire [7:0]                   m_axi_arlen /* AXI 主接口的读突发拍数减一。 */,
    output wire [2:0]                   m_axi_arsize /* AXI 主接口的读取每拍字节数的以二为底对数。 */,

    output wire                         m_axi_awvalid /* AXI 主接口的写地址有效。 */,
    input  wire                         m_axi_awready /* AXI 主接口的可接收写地址。 */,
    output wire [AXI_ADDR_WIDTH-1:0]    m_axi_awaddr /* AXI 主接口的写地址。 */,
    output wire [3:0]                   m_axi_awcache /* AXI 主接口的写事务缓存属性。 */,
    output wire [2:0]                   m_axi_awprot /* AXI 主接口的写访问保护属性。 */,
    output wire [1:0]                   m_axi_awlock /* AXI 主接口的写事务锁定属性。 */,
    output wire [1:0]                   m_axi_awburst /* AXI 主接口的写突发地址模式。 */,
    output wire [7:0]                   m_axi_awlen /* AXI 主接口的写突发拍数减一。 */,
    output wire [2:0]                   m_axi_awsize /* AXI 主接口的写入每拍字节数的以二为底对数。 */,

    input  wire                         m_axi_rvalid /* AXI 主接口的读响应有效。 */,
    output wire                         m_axi_rready /* AXI 主接口的可接收读响应。 */,
    input  wire [BUS_WIDTH-1:0]         m_axi_rdata /* AXI 主接口的读取数据。 */,
    input  wire [1:0]                   m_axi_rresp /* AXI 主接口的读响应状态。 */,
    input  wire                         m_axi_rlast /* AXI 主接口的读突发的最后一拍。 */,

    output wire                         m_axi_wvalid /* AXI 主接口的写数据有效。 */,
    input  wire                         m_axi_wready /* AXI 主接口的可接收写数据。 */,
    output wire [BUS_WIDTH-1:0]         m_axi_wdata /* AXI 主接口的写入数据。 */,
    output wire [BUS_WIDTH/8-1:0]       m_axi_wstrb /* AXI 主接口的写入字节使能。 */,
    output wire                         m_axi_wlast /* AXI 主接口的写突发的最后一拍。 */,

    input  wire                         m_axi_bvalid /* AXI 主接口的写响应有效。 */,
    output wire                         m_axi_bready /* AXI 主接口的可接收写响应。 */,
    input  wire [1:0]                   m_axi_bresp /* AXI 主接口的写响应状态。 */,

    output wire                         irq /* NPU 中断请求。 */,
    output wire                         npu_busy /* NPU 正在执行任务。 */,
    input  wire                         i_lbist_en = 1'b0 /* DfT/LBIST 共享 LFSR 测试模式使能。 */,
    output wire [31:0]                  o_zo_lfsr_state /* 共享 32 位 LFSR 状态输出（供 DfT/验证观测）。 */
);

    wire [REG_WIDTH-1:0] lhs_base_reg;
    wire [REG_WIDTH-1:0] rhs_base_reg;
    wire [REG_WIDTH-1:0] dst_base_reg;
    wire [REG_WIDTH-1:0] bias_base_reg;
    wire [REG_WIDTH-1:0] k_reg;
    wire [REG_WIDTH-1:0] n_reg;
    wire [REG_WIDTH-1:0] m_reg;
    wire [REG_WIDTH-1:0] lhs_row_stride_b_reg;
    wire [REG_WIDTH-1:0] rhs_col_stride_b_reg;
    wire [REG_WIDTH-1:0] dst_row_stride_b_reg;
    wire signed [REG_WIDTH-1:0] lhs_zp_reg;
    wire signed [REG_WIDTH-1:0] rhs_zp_reg;
    wire signed [REG_WIDTH-1:0] dst_zp_reg;
    wire signed [REG_WIDTH-1:0] q_mult_pt_reg;
    wire signed [REG_WIDTH-1:0] q_shift_pt_reg;
    wire signed [REG_WIDTH-1:0] act_min_reg;
    wire signed [REG_WIDTH-1:0] act_max_reg;
    wire cfg_conv_enable_reg;
    wire cfg_vector_enable_reg, cfg_vector_s16_reg;
    wire [3:0] cfg_vector_op_reg;
    wire [31:0] cfg_vector_length_reg;
    wire signed [31:0] cfg_add_input1_multiplier_reg, cfg_add_input1_shift_reg;
    wire signed [31:0] cfg_add_input2_multiplier_reg, cfg_add_input2_shift_reg;
    wire signed [31:0] cfg_add_left_shift_reg;

    vector_engine_pkg::vector_engine_cfg_t cfg_vector_reg;
    conv_im2col_pkg::conv_cfg_t cfg_conv_reg;
    always_comb begin
        cfg_vector_reg = '0;
        cfg_vector_reg.op = cfg_vector_op_reg;
        cfg_vector_reg.vector_s16 = cfg_vector_s16_reg;
        cfg_vector_reg.length = cfg_vector_length_reg;
        cfg_vector_reg.input_base = lhs_base_reg;
        cfg_vector_reg.rhs_base = rhs_base_reg;
        cfg_vector_reg.output_base = dst_base_reg;
        cfg_vector_reg.bias_base = bias_base_reg;
        cfg_vector_reg.multiplier_base = q_mult_pt_reg;
        cfg_vector_reg.shift_base = q_shift_pt_reg;
        cfg_vector_reg.output_offset = dst_zp_reg;
        cfg_vector_reg.activation_min = act_min_reg;
        cfg_vector_reg.activation_max = act_max_reg;
        cfg_vector_reg.image = cfg_conv_reg;
        cfg_vector_reg.add.input1_offset = lhs_zp_reg;
        cfg_vector_reg.add.input2_offset = rhs_zp_reg;
        cfg_vector_reg.add.input1_multiplier = cfg_add_input1_multiplier_reg;
        cfg_vector_reg.add.input1_shift = cfg_add_input1_shift_reg;
        cfg_vector_reg.add.input2_multiplier = cfg_add_input2_multiplier_reg;
        cfg_vector_reg.add.input2_shift = cfg_add_input2_shift_reg;
        cfg_vector_reg.add.left_shift = cfg_add_left_shift_reg;
        cfg_vector_reg.add.output_multiplier = q_mult_pt_reg;
        cfg_vector_reg.add.output_shift = q_shift_pt_reg;
    end

    localparam bit VECTOR_ENGINE_CAPABLE = INT8_PROFILE ? 1'b0 :
        (ENABLE_VECTOR_ENGINE != 0 && (BUS_WIDTH == 32 || BUS_WIDTH == 64) && REG_WIDTH == 32 &&
        SIZE >= 2 && SIZE <= 64 && ((SIZE & (SIZE-1)) == 0) &&
        DW_MAX_TAPS >= 1 && DW_MAX_TAPS <= 255 &&
        POOL_MAX_TAPS >= 1 && POOL_MAX_TAPS <= 65535 && VECTOR_PE_COUNT >= 1 &&
        VECTOR_PE_COUNT <= SIZE && ((VECTOR_PE_COUNT & (VECTOR_PE_COUNT-1)) == 0));
    localparam bit CONV_CAPABLE = INT8_PROFILE ? 1'b0 :
        (DATA_WIDTH >= 16 && (BUS_WIDTH == 32 || BUS_WIDTH == 64) && REG_WIDTH == 32 && ENABLE_PER_CHANNEL != 0);
    // The normal core promotes KERNEL_DATA_WIDTH to at least 16 even when the
    // external weight parameter is 8. Profiles without that promotion already
    // have CONV_CAPABLE=0 above; advertise the capability of the actual datapath.
    localparam bit CONV_IS_CAPABLE = CONV_CAPABLE && ENABLE_IS_MODE != 0;
    localparam bit MATRIX_LAYOUT_CAPABLE = 1'b1;
    localparam int MATRIX_R_MAX = IA_CACHE_BLOCKS < 2 ? 1 : IA_CACHE_BLOCKS/2;
    wire cfg_16bits_ia_reg;
    wire cfg_16x8_reg;
    wire cfg_dataflow_mode_reg;
    wire cfg_lhs_tile_packed_reg, cfg_rhs_tile_packed_reg;
    wire use_per_channel_reg;
    wire [REG_WIDTH-1:0] cfg_ia_reuse_num_reg;
    wire [REG_WIDTH-1:0] cfg_w_reuse_num_reg;
    wire [REG_WIDTH-1:0] cfg_row_groups_reg;
    wire [REG_WIDTH-1:0] cfg_row_tail_tiles_reg;
    wire [REG_WIDTH-1:0] cfg_col_groups_reg;
    wire [REG_WIDTH-1:0] cfg_col_tail_tiles_reg;
    wire [31:0] cfg_ps_control_reg;
    wire [31:0] cfg_shared_ia_banks_reg;
    wire [31:0] cfg_shared_scratch_banks_reg;
    wire [31:0] cfg_shared_scratch_bytes_reg;
    wire        cfg_zo_perturb_en_reg;
    wire [1:0]  cfg_zo_vpu_mode_reg;
    wire        zo_seed_load_pulse_reg;
    wire        cfg_zo_rwh_en_reg;
    wire        cfg_zo_sr_en_reg;
    wire        cfg_zo_ema_nodecay_reg;
    wire        cfg_zo_cls_en_reg;
    wire [3:0]  cfg_zo_target_cls_reg;
    wire [3:0]  cfg_zo_num_classes_reg;
    wire [5:0]  cfg_zo_h_idx_reg;
    wire        cfg_zo_coord_en_reg;
    wire        cfg_zo_mu_sel_reg;
    wire [31:0] cfg_zo_seed_reg;
    wire signed [7:0]  cfg_zo_diff_i8_reg;
    wire signed [15:0] cfg_zo_neg_lr_q8_reg;
    wire [4:0]  zo_clz_k_out_w;
    wire [31:0] zo_l1_abs_acc_w;

    localparam bit SHARED_CAPABLE = PS_COMPRESS_ENABLE && SHARED_IA_PS_ENABLE != 0 && SIZE == 16 && DATA_WIDTH == 16 && (BUS_WIDTH == 32 || BUS_WIDTH == 64) &&
        (SHARED_BANK_BYTES == 2048 || SHARED_BANK_BYTES == 4096 || SHARED_BANK_BYTES == 8192) &&
        SHARED_TOTAL_BYTES >= 6 * SHARED_BANK_BYTES &&
        SHARED_TOTAL_BYTES <= 9 * SHARED_BANK_BYTES &&
        SHARED_TOTAL_BYTES % SHARED_BANK_BYTES == 0;
    localparam bit PS_RAW_ONLY = 1'b1;
    localparam logic [31:0] PS_CAPS = (PS_COMPRESS_ENABLE && SIZE == 16) ?
        {8'd1, 8'(PS_FRAME_COUNT), 10'd0, 1'b0, SHARED_CAPABLE, PS_RAW_ONLY,
         1'(IA_COMPACT_ENABLE != 0 && DATA_WIDTH == 16), 2'b11} : 32'd0;
    localparam int unsigned PS_POOL_BYTES_CAP = (PS_COMPRESS_ENABLE && SIZE == 16) ? PS_POOL_BYTES : 0;
    localparam int SHARED_MAX_IA_BANKS =
        SHARED_TOTAL_BYTES / SHARED_BANK_BYTES >= 8 ? 4 : 2;
    localparam int MATRIX_SHARED_R_MAX = SHARED_CAPABLE ?
        (SHARED_MAX_IA_BANKS * SHARED_BANK_BYTES / (SIZE * SIZE * DATA_WIDTH / 8)) /
        (IA_COMPACT_ENABLE != 0 ? 1 : 2) : 1;
    localparam int MATRIX_LEGACY_OUTPUT_LIMIT =
        (ENABLE_IS_MODE == 0 && ENABLE_PER_CHANNEL == 0) ? 16 : 32;
    localparam int MATRIX_OUTPUT_LIMIT = MATRIX_LEGACY_OUTPUT_LIMIT < MATRIX_SHARED_R_MAX ?
        MATRIX_SHARED_R_MAX : MATRIX_LEGACY_OUTPUT_LIMIT;
    localparam int MATRIX_OUTPUT_BANKS_RAW = PS_FRAME_COUNT*MATRIX_R_MAX < MATRIX_SHARED_R_MAX ?
        MATRIX_SHARED_R_MAX : PS_FRAME_COUNT*MATRIX_R_MAX;
    localparam int OUT_RING_MAX_PS_ROWS = (p_fixed_ps_channels && SHARED_CAPABLE) ?
        ((SHARED_BANK_BYTES >= 8192) ? (SHARED_BANK_BYTES / 64) : (4 * (SHARED_BANK_BYTES / 64))) : 64;
    localparam int OUT_RING_TARGET_ROWS = MATRIX_SHARED_R_MAX * SIZE;
    localparam int OUT_RING_ROWS = (p_fixed_ps_channels && SHARED_CAPABLE) ?
        ((OUT_RING_TARGET_ROWS <= OUT_RING_MAX_PS_ROWS) ?
            ((OUT_RING_TARGET_ROWS >= 64) ? OUT_RING_TARGET_ROWS : 64) :
            OUT_RING_MAX_PS_ROWS) : 64;
    localparam int OUT_RING_BANKS = (OUT_RING_ROWS / SIZE > 0) ? (OUT_RING_ROWS / SIZE) : 1;
    localparam int MATRIX_S8_BANKS_UNCAPPED = MATRIX_OUTPUT_BANKS_RAW < MATRIX_OUTPUT_LIMIT ?
        MATRIX_OUTPUT_BANKS_RAW : MATRIX_OUTPUT_LIMIT;
    localparam int MATRIX_S8_BANKS = MATRIX_S8_BANKS_UNCAPPED < OUT_RING_BANKS ?
        MATRIX_S8_BANKS_UNCAPPED : OUT_RING_BANKS;
    localparam int MATRIX_S16_BANKS = OA_S16_FIFO_BANKS_MAX == 0 || MATRIX_S8_BANKS <= OA_S16_FIFO_BANKS_MAX ?
        MATRIX_S8_BANKS : OA_S16_FIFO_BANKS_MAX;
    localparam logic [31:0] SHARED_IA_BANK_MASK = SHARED_CAPABLE ?
        (32'h0000_0002 |
         ((SHARED_TOTAL_BYTES / SHARED_BANK_BYTES > 2) ? 32'h0000_0004 : 32'd0) |
         ((SHARED_TOTAL_BYTES / SHARED_BANK_BYTES >= 8 && OUT_RING_BANKS >= 8) ? 32'h0000_0010 : 32'd0)) : 32'd0;
    wire calc_start_pulse;
    wire npu_sa_ready;
    wire npu_done_valid;
    wire npu_done_ready;
    wire [1:0] npu_err_code;
    wire [REG_WIDTH-1:0] npu_top_m_axi_araddr;
    wire [REG_WIDTH-1:0] npu_top_m_axi_awaddr;
    wire [NPU_ADDR_WIDTH-1:0] npu_m_axi_araddr;
    wire [NPU_ADDR_WIDTH-1:0] npu_m_axi_awaddr;

    /* 核心与命令流预取器共享只读 AXI 通道 */
    wire                      core_m_axi_arvalid;
    wire                      core_m_axi_arready;
    wire [AXI_ADDR_WIDTH-1:0] core_m_axi_araddr;
    wire [7:0]                core_m_axi_arlen;
    wire [2:0]                core_m_axi_arsize;
    wire [1:0]                core_m_axi_arburst;
    wire                      core_m_axi_rvalid;
    wire                      core_m_axi_rready;

    wire                      cmd_axi_active;
    wire                      cmd_m_axi_arvalid;
    wire                      cmd_m_axi_arready;
    wire [AXI_ADDR_WIDTH-1:0] cmd_m_axi_araddr;
    wire [7:0]                cmd_m_axi_arlen;
    wire [2:0]                cmd_m_axi_arsize;
    wire [1:0]                cmd_m_axi_arburst;
    wire                      cmd_m_axi_rvalid;
    wire                      cmd_m_axi_rready;

    wire                      int_m_axi_arvalid;
    wire                      int_m_axi_arready;
    wire [AXI_ADDR_WIDTH-1:0] int_m_axi_araddr;
    wire [7:0]                int_m_axi_arlen;
    wire [2:0]                int_m_axi_arsize;
    wire [1:0]                int_m_axi_arburst;
    wire                      int_m_axi_rvalid;
    wire                      int_m_axi_rready;
    wire [BUS_WIDTH-1:0]      int_m_axi_rdata;
    wire [1:0]                int_m_axi_rresp;
    wire                      int_m_axi_rlast;

    wire                      int_m_axi_awvalid;
    wire                      int_m_axi_awready;
    wire [AXI_ADDR_WIDTH-1:0] int_m_axi_awaddr;
    wire [7:0]                int_m_axi_awlen;
    wire [2:0]                int_m_axi_awsize;
    wire [1:0]                int_m_axi_awburst;
    wire                      int_m_axi_wvalid;
    wire                      int_m_axi_wready;
    wire [BUS_WIDTH-1:0]      int_m_axi_wdata;
    wire [BUS_WIDTH/8-1:0]    int_m_axi_wstrb;
    wire                      int_m_axi_wlast;
    wire                      int_m_axi_bvalid;
    wire                      int_m_axi_bready;
    wire [1:0]                int_m_axi_bresp;

    wire                      cmd_wr_valid;
    wire [6:0]                cmd_wr_idx;
    wire [31:0]               cmd_wr_data;
    wire                      cmd_busy;
    wire                      cmd_done_pulse;
    wire [1:0]                cmd_err;
    wire [15:0]               cmd_rem;
    wire [31:0]               cmd_base_addr;
    wire [15:0]               cmd_count;
    wire                      cmd_start_pulse;
    wire [1:0]                npu_last_err;
    wire                      cfg_fuse_add_en_reg;
    wire [31:0]               cfg_fuse_rhs_base_reg;
    wire signed [8:0]         cfg_fuse_in1_zp_reg;
    wire signed [8:0]         cfg_fuse_in2_zp_reg;
    wire signed [7:0]         cfg_fuse_out_zp_reg;
    wire signed [7:0]         cfg_fuse_act_min_reg;
    wire signed [7:0]         cfg_fuse_act_max_reg;
    wire signed [31:0]        cfg_fuse_out_mult_reg;
    wire [5:0]                cfg_fuse_s0_shift_reg;
    wire [5:0]                cfg_fuse_s1_shift_reg;
    wire [5:0]                cfg_fuse_s2_shift_reg;
    wire npu_core_clk;
    logic [1:0] npu_clk_reset_warmup_q;
    logic npu_clk_req_q;
    logic npu_start_pending_q;
    logic npu_start_warmup_q;
    logic npu_done_seen_q;
    wire npu_clk_gate_en;
    wire npu_core_calc_start;
    wire npu_done_fire;
    wire npu_axi_idle;
    localparam int SP_BRIDGE_ADDR_W = (SHARED_TOTAL_BYTES > 16) ? $clog2(SHARED_TOTAL_BYTES / 16) : 1;
    wire                        sp_sram_rd_en;
    wire [SP_BRIDGE_ADDR_W-1:0] sp_sram_rd_addr;
    wire [127:0]                sp_sram_rd_data;
    wire                        sp_sram_wr_en;
    wire [SP_BRIDGE_ADDR_W-1:0] sp_sram_wr_addr;
    wire [127:0]                sp_sram_wr_data;
    wire [15:0]                 sp_sram_wr_mask;
    wire                        sp_sram_wr_stall;
    wire s16_start_ready, s16_terminal, s16_dma_idle, s16_bridge_idle, s16_internal_idle, s16_core_reset;
    wire s16_range_event, s16_bus_event, s16_abort_event, s16_task_active;
    wire [4:0] s16_status;
    localparam bit S16_SPATIAL_ALLOWED = ENABLE_VECTOR_S16_SPATIAL && VECTOR_ENGINE_CAPABLE && SHARED_CAPABLE &&
        (SIZE == 16) && (VECTOR_PE_COUNT == 8) && (BUS_WIDTH == 64) &&
        ((VECTOR_PE_COUNT >= 16 ? 16 : BUS_WIDTH / 8) == 8) &&
        ((SHARED_TOTAL_BYTES / SHARED_BANK_BYTES) >= 6) &&
        ((SHARED_TOTAL_BYTES / SHARED_BANK_BYTES) <= 9);
    generate
        if (S16_SPATIAL_ALLOWED) begin : g_s16_status
            wire s16_track_start = cfg_vector_enable_reg && !cfg_conv_enable_reg && cfg_vector_s16_reg &&
                (cfg_zo_vpu_mode_reg == 2'b00) &&
                (cfg_vector_op_reg==vector_engine_pkg::DW_S8 || cfg_vector_op_reg==vector_engine_pkg::AVGPOOL_S8 ||
                 cfg_vector_op_reg==vector_engine_pkg::MAXPOOL_S8);
            s16_status_capture u_s16_status (
                .clk(clk), .rst_n(rst_n), .i_start_valid(npu_core_calc_start && npu_sa_ready),
                .i_start_track(s16_track_start), .o_start_ready(s16_start_ready),
                .i_completion_accepted(npu_done_fire), .i_terminal(s16_terminal),
                .i_task_match(s16_task_active),
                .i_range_error(s16_range_event), .i_bus_error(s16_bus_event), .i_abort(s16_abort_event),
                .i_dma_idle(s16_dma_idle), .i_axi_idle(npu_axi_idle), .i_bridge_idle(s16_bridge_idle),
                .i_internal_idle(s16_internal_idle), .i_core_reset_active(s16_core_reset), .o_status(s16_status));
        end else begin : g_no_s16_status
            assign s16_start_ready = !s16_terminal;
            assign s16_status = 5'd0;
            wire unused_s16_status_sigs = ^{s16_dma_idle, s16_bridge_idle, s16_internal_idle,
                s16_core_reset, s16_range_event, s16_bus_event, s16_abort_event, s16_task_active};
        end
    endgenerate

    assign npu_done_fire = npu_done_valid && npu_done_ready;
    assign npu_axi_idle = !core_m_axi_arvalid && !m_axi_awvalid && !m_axi_wvalid &&
                          !core_m_axi_rready && !m_axi_bready &&
                          !core_m_axi_rvalid && !m_axi_bvalid;

    generate
        if (ENABLE_CLOCK_GATING != 0) begin : g_npu_clock_gate
            // Strictly clk-domain registers/signals into BUFGCE/CE (zero npu_core_clk cross-domain path)
            assign npu_clk_gate_en = (|npu_clk_reset_warmup_q) ||
                                     npu_clk_req_q ||
                                     calc_start_pulse ||
                                     npu_start_pending_q ||
                                     npu_busy ||
                                     cmd_axi_active ||
                                     zo_seed_load_pulse_reg ||
                                     i_lbist_en;
`ifdef XILINX_FPGA
            BUFGCE #(
                .SIM_DEVICE("7SERIES")
            ) u_npu_clk_bufgce (
                .I (clk),
                .CE(npu_clk_gate_en),
                .O (npu_core_clk)
            );
`elsif XILINX_CLK_WIZ_IP
            BUFGCE #(
                .SIM_DEVICE("7SERIES")
            ) u_npu_clk_bufgce (
                .I (clk),
                .CE(npu_clk_gate_en),
                .O (npu_core_clk)
            );
`else
            logic npu_clk_gate_latch;

            // Reset requests clock via npu_clk_reset_warmup_q. Never
            // asynchronously modify the latch during the high phase: doing
            // so could create a partial pulse on npu_core_clk.
            always_latch begin
                if (!clk) begin
                    npu_clk_gate_latch <= npu_clk_gate_en;
                end
            end

            assign npu_core_clk = clk & npu_clk_gate_latch;
`endif
        end else begin : g_npu_clock_direct
            assign npu_clk_gate_en = 1'b1;
            assign npu_core_clk = clk;
        end
    endgenerate

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            npu_clk_reset_warmup_q <= 2'b11;
            npu_clk_req_q          <= 1'b0;
            npu_start_pending_q    <= 1'b0;
            npu_start_warmup_q     <= 1'b0;
            npu_done_seen_q        <= 1'b0;
        end else begin
            npu_clk_reset_warmup_q <= {npu_clk_reset_warmup_q[0], 1'b0};

            if (calc_start_pulse) begin
                npu_clk_req_q       <= 1'b1;
                npu_start_pending_q <= 1'b1;
                npu_start_warmup_q  <= (ENABLE_CLOCK_GATING != 0);
                npu_done_seen_q     <= 1'b0;
            end else begin
                if (npu_clk_req_q) begin
                    npu_start_warmup_q <= 1'b0;
                end
                if (npu_core_calc_start && npu_sa_ready) begin
                    npu_start_pending_q <= 1'b0;
                end
                if (npu_done_fire) begin
                    npu_done_seen_q <= 1'b1;
                end
                if (npu_done_seen_q && npu_sa_ready && !npu_done_valid && npu_axi_idle &&
                    !sp_sram_rd_en && !sp_sram_wr_en && !npu_busy && !cmd_axi_active) begin
                    npu_clk_req_q       <= 1'b0;
                    npu_start_pending_q <= 1'b0;
                    npu_start_warmup_q  <= 1'b0;
                    npu_done_seen_q     <= 1'b0;
                end
            end
        end
    end

    // 唤醒完成后保持启动请求，计算单元接收时清除待处理状态。
    assign npu_core_calc_start = (ENABLE_CLOCK_GATING != 0)
                               ? (npu_start_pending_q && !npu_start_warmup_q && (!INT8_PROFILE || npu_sa_ready))
                               : calc_start_pulse;

    generate
        if (NPU_ADDR_WIDTH > REG_WIDTH) begin : g_extend_top_addr
            assign npu_m_axi_araddr = {{(NPU_ADDR_WIDTH - REG_WIDTH){1'b0}}, npu_top_m_axi_araddr};
            assign npu_m_axi_awaddr = {{(NPU_ADDR_WIDTH - REG_WIDTH){1'b0}}, npu_top_m_axi_awaddr};
        end else if (NPU_ADDR_WIDTH == REG_WIDTH) begin : g_direct_top_addr
            assign npu_m_axi_araddr = npu_top_m_axi_araddr;
            assign npu_m_axi_awaddr = npu_top_m_axi_awaddr;
        end else begin : g_truncate_top_addr
            assign npu_m_axi_araddr = npu_top_m_axi_araddr[NPU_ADDR_WIDTH-1:0];
            assign npu_m_axi_awaddr = npu_top_m_axi_awaddr[NPU_ADDR_WIDTH-1:0];
        end
    endgenerate

    generate
        if (AXI_ADDR_WIDTH > NPU_ADDR_WIDTH) begin : g_extend_npu_addr
            assign core_m_axi_araddr = {{(AXI_ADDR_WIDTH - NPU_ADDR_WIDTH){1'b0}}, npu_m_axi_araddr};
            assign int_m_axi_awaddr  = {{(AXI_ADDR_WIDTH - NPU_ADDR_WIDTH){1'b0}}, npu_m_axi_awaddr};
        end else if (AXI_ADDR_WIDTH == NPU_ADDR_WIDTH) begin : g_direct_npu_addr
            assign core_m_axi_araddr = npu_m_axi_araddr;
            assign int_m_axi_awaddr  = npu_m_axi_awaddr;
        end else begin : g_truncate_npu_addr
            assign core_m_axi_araddr = npu_m_axi_araddr[AXI_ADDR_WIDTH-1:0];
            assign int_m_axi_awaddr  = npu_m_axi_awaddr[AXI_ADDR_WIDTH-1:0];
        end
    endgenerate

    assign int_m_axi_arvalid  = cmd_axi_active ? cmd_m_axi_arvalid : core_m_axi_arvalid;
    assign int_m_axi_araddr   = cmd_axi_active ? cmd_m_axi_araddr  : core_m_axi_araddr;
    assign int_m_axi_arlen    = cmd_axi_active ? cmd_m_axi_arlen   : core_m_axi_arlen;
    assign int_m_axi_arsize   = cmd_axi_active ? cmd_m_axi_arsize  : core_m_axi_arsize;
    assign int_m_axi_arburst  = cmd_axi_active ? cmd_m_axi_arburst : core_m_axi_arburst;
    assign core_m_axi_arready = cmd_axi_active ? 1'b0              : int_m_axi_arready;
    assign cmd_m_axi_arready  = cmd_axi_active ? int_m_axi_arready : 1'b0;

    assign int_m_axi_rready   = cmd_axi_active ? cmd_m_axi_rready  : core_m_axi_rready;
    assign core_m_axi_rvalid  = cmd_axi_active ? 1'b0              : int_m_axi_rvalid;
    assign cmd_m_axi_rvalid   = cmd_axi_active ? int_m_axi_rvalid  : 1'b0;

    npu_local_sram_router #(
        .AXI_ADDR_WIDTH(AXI_ADDR_WIDTH),
        .BUS_WIDTH(BUS_WIDTH),
        .ENABLE_LOCAL_SRAM(SHARED_CAPABLE),
        .LOCAL_SRAM_BYTES(SHARED_CAPABLE ? SHARED_TOTAL_BYTES : 0),
        .LOCAL_BASE_ADDR(32'hF000_0000),
        .SP_ADDR_WIDTH(SP_BRIDGE_ADDR_W)
    ) u_npu_local_sram_router (
        .clk(clk),
        .rst_n(rst_n),
        .i_local_sram_bytes(cfg_shared_scratch_bytes_reg),
        .o_sp_rd_en(sp_sram_rd_en),
        .o_sp_rd_addr(sp_sram_rd_addr),
        .i_sp_rd_data(sp_sram_rd_data),
        .o_sp_wr_en(sp_sram_wr_en),
        .o_sp_wr_addr(sp_sram_wr_addr),
        .o_sp_wr_data(sp_sram_wr_data),
        .o_sp_wr_mask(sp_sram_wr_mask),
        .i_sp_wr_stall(sp_sram_wr_stall),
        .s_axi_arvalid(int_m_axi_arvalid),
        .s_axi_arready(int_m_axi_arready),
        .s_axi_araddr(int_m_axi_araddr),
        .s_axi_arlen(int_m_axi_arlen),
        .s_axi_arsize(int_m_axi_arsize),
        .s_axi_arburst(int_m_axi_arburst),
        .s_axi_rvalid(int_m_axi_rvalid),
        .s_axi_rready(int_m_axi_rready),
        .s_axi_rdata(int_m_axi_rdata),
        .s_axi_rresp(int_m_axi_rresp),
        .s_axi_rlast(int_m_axi_rlast),
        .s_axi_awvalid(int_m_axi_awvalid),
        .s_axi_awready(int_m_axi_awready),
        .s_axi_awaddr(int_m_axi_awaddr),
        .s_axi_awlen(int_m_axi_awlen),
        .s_axi_awsize(int_m_axi_awsize),
        .s_axi_awburst(int_m_axi_awburst),
        .s_axi_wvalid(int_m_axi_wvalid),
        .s_axi_wready(int_m_axi_wready),
        .s_axi_wdata(int_m_axi_wdata),
        .s_axi_wstrb(int_m_axi_wstrb),
        .s_axi_wlast(int_m_axi_wlast),
        .s_axi_bvalid(int_m_axi_bvalid),
        .s_axi_bready(int_m_axi_bready),
        .s_axi_bresp(int_m_axi_bresp),
        .m_ext_axi_arvalid(m_axi_arvalid),
        .m_ext_axi_arready(m_axi_arready),
        .m_ext_axi_araddr(m_axi_araddr),
        .m_ext_axi_arlen(m_axi_arlen),
        .m_ext_axi_arsize(m_axi_arsize),
        .m_ext_axi_arburst(m_axi_arburst),
        .m_ext_axi_rvalid(m_axi_rvalid),
        .m_ext_axi_rready(m_axi_rready),
        .m_ext_axi_rdata(m_axi_rdata),
        .m_ext_axi_rresp(m_axi_rresp),
        .m_ext_axi_rlast(m_axi_rlast),
        .m_ext_axi_awvalid(m_axi_awvalid),
        .m_ext_axi_awready(m_axi_awready),
        .m_ext_axi_awaddr(m_axi_awaddr),
        .m_ext_axi_awlen(m_axi_awlen),
        .m_ext_axi_awsize(m_axi_awsize),
        .m_ext_axi_awburst(m_axi_awburst),
        .m_ext_axi_wvalid(m_axi_wvalid),
        .m_ext_axi_wready(m_axi_wready),
        .m_ext_axi_wdata(m_axi_wdata),
        .m_ext_axi_wstrb(m_axi_wstrb),
        .m_ext_axi_wlast(m_axi_wlast),
        .m_ext_axi_bvalid(m_axi_bvalid),
        .m_ext_axi_bready(m_axi_bready),
        .m_ext_axi_bresp(m_axi_bresp)
    );

    assign m_axi_arcache = 4'b0011;
    assign m_axi_arprot  = 3'b000;
    assign m_axi_arlock  = (npu_busy || cmd_axi_active) ? 2'b01 : 2'b00;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot  = 3'b000;
    assign m_axi_awlock  = npu_busy ? 2'b01 : 2'b00;

    npu_axil_reg_if #(
        .DMA_MAX_BYTES(DMA_MAX_BYTES),
        .AXI_DATA_BITS(BUS_WIDTH),
        .AXIL_DATA_WIDTH(AXIL_DATA_WIDTH),
        .AXIL_ADDR_WIDTH(AXIL_ADDR_WIDTH),
        .REG_WIDTH(REG_WIDTH), .CONV_CAPABLE(CONV_CAPABLE), .CONV_IS_CAPABLE(CONV_IS_CAPABLE),
        .VECTOR_ENGINE_CAPABLE(VECTOR_ENGINE_CAPABLE), .VECTOR_PE_COUNT(VECTOR_PE_COUNT), .DW_MAX_TAPS(DW_MAX_TAPS), .POOL_MAX_TAPS(POOL_MAX_TAPS), .SOFTMAX_MAX_DEPTH(SIZE),
        .MATRIX_SIZE(SIZE), .MATRIX_LAYOUT_CAPABLE(MATRIX_LAYOUT_CAPABLE),
        .MATRIX_IS_CAPABLE(ENABLE_IS_MODE != 0), .MATRIX_IA_CACHE_BLOCKS(IA_CACHE_BLOCKS),
        .MATRIX_PS_FRAMES(PS_FRAME_COUNT),
        .MATRIX_PS_ROWS(PS_STORAGE_ROWS != 0 ? PS_STORAGE_ROWS :
            ((((IA_CACHE_BLOCKS < 2 ? 1 : IA_CACHE_BLOCKS/2) + 1) * SIZE - 1) * (PS_FRAME_COUNT + 1))),
        .MATRIX_S8_BANKS(MATRIX_S8_BANKS), .MATRIX_S16_BANKS(MATRIX_S16_BANKS),
        .VECTOR_S16_SPATIAL_CAPABLE(ENABLE_VECTOR_S16_CAPABILITY && S16_SPATIAL_ALLOWED),
        .PS_CAPS(PS_CAPS), .PS_POOL_BYTES(PS_POOL_BYTES_CAP),
        .IA_CACHE_BYTES(IA_CACHE_BLOCKS * SIZE * SIZE * DATA_WIDTH / 8),
        .CONV_CACHE_BYTES(CONV_CACHE_SETS * CONV_CACHE_WAYS * CONV_LINE_BYTES),
        .SHARED_TOTAL_BYTES(SHARED_CAPABLE ? SHARED_TOTAL_BYTES : 0),
        .SHARED_BANK_BYTES(SHARED_CAPABLE ? SHARED_BANK_BYTES : 0),
        .SHARED_MIN_PS_BANKS(p_fixed_ps_channels ? 1 : 4),
        .LOCAL_SRAM_DEFAULT_BANKS((SHARED_CAPABLE && (SHARED_BANK_BYTES == 8192) && ((SHARED_TOTAL_BYTES / SHARED_BANK_BYTES) >= 8)) ? 6 : 0),
        .SHARED_IA_BANK_MASK(SHARED_IA_BANK_MASK),
        .PS_DIRECTORY_ROWS(SHARED_CAPABLE ? 1024 : 0)
    ) u_npu_axil_reg_if (
        .clk(clk),
        .rst_n(rst_n),
        .s_axil_awaddr(s_axil_awaddr),
        .s_axil_awprot(s_axil_awprot),
        .s_axil_awvalid(s_axil_awvalid),
        .s_axil_awready(s_axil_awready),
        .s_axil_wdata(s_axil_wdata),
        .s_axil_wstrb(s_axil_wstrb),
        .s_axil_wvalid(s_axil_wvalid),
        .s_axil_wready(s_axil_wready),
        .s_axil_bresp(s_axil_bresp),
        .s_axil_bvalid(s_axil_bvalid),
        .s_axil_bready(s_axil_bready),
        .s_axil_araddr(s_axil_araddr),
        .s_axil_arprot(s_axil_arprot),
        .s_axil_arvalid(s_axil_arvalid),
        .s_axil_arready(s_axil_arready),
        .s_axil_rdata(s_axil_rdata),
        .s_axil_rresp(s_axil_rresp),
        .s_axil_rvalid(s_axil_rvalid),
        .s_axil_rready(s_axil_rready),
        .calc_start(calc_start_pulse),
        .cfg_vector_enable(cfg_vector_enable_reg), .cfg_vector_op(cfg_vector_op_reg),
        .cfg_vector_s16(cfg_vector_s16_reg), .cfg_vector_length(cfg_vector_length_reg),
        .cfg_add_input1_multiplier(cfg_add_input1_multiplier_reg),
        .cfg_add_input1_shift(cfg_add_input1_shift_reg),
        .cfg_add_input2_multiplier(cfg_add_input2_multiplier_reg),
        .cfg_add_input2_shift(cfg_add_input2_shift_reg),
        .cfg_add_left_shift(cfg_add_left_shift_reg),
        .cfg_16bits_ia(cfg_16bits_ia_reg),
        .cfg_conv_enable(cfg_conv_enable_reg), .cfg_conv(cfg_conv_reg),
        .cfg_16x8(cfg_16x8_reg),
        .cfg_dataflow_mode(cfg_dataflow_mode_reg),
        .cfg_lhs_tile_packed(cfg_lhs_tile_packed_reg), .cfg_rhs_tile_packed(cfg_rhs_tile_packed_reg),
        .use_per_channel(use_per_channel_reg),
        .cfg_ia_reuse_num(cfg_ia_reuse_num_reg),
        .cfg_w_reuse_num(cfg_w_reuse_num_reg),
        .cfg_row_groups(cfg_row_groups_reg),
        .cfg_row_tail_tiles(cfg_row_tail_tiles_reg),
        .cfg_col_groups(cfg_col_groups_reg),
        .cfg_col_tail_tiles(cfg_col_tail_tiles_reg),
        .cfg_ps_control(cfg_ps_control_reg),
        .cfg_shared_ia_banks(cfg_shared_ia_banks_reg),
        .cfg_shared_scratch_banks(cfg_shared_scratch_banks_reg),
        .cfg_shared_scratch_bytes(cfg_shared_scratch_bytes_reg),
        .lhs_base(lhs_base_reg),
        .rhs_base(rhs_base_reg),
        .dst_base(dst_base_reg),
        .bias_base(bias_base_reg),
        .lhs_zp(lhs_zp_reg),
        .rhs_zp(rhs_zp_reg),
        .dst_zp(dst_zp_reg),
        .q_mult_pt(q_mult_pt_reg),
        .q_shift_pt(q_shift_pt_reg),
        .k(k_reg),
        .n(n_reg),
        .m(m_reg),
        .lhs_row_stride_b(lhs_row_stride_b_reg),
        .rhs_col_stride_b(rhs_col_stride_b_reg),
        .dst_row_stride_b(dst_row_stride_b_reg),
        .act_min(act_min_reg),
        .act_max(act_max_reg),
        .npu_sa_ready(npu_sa_ready),
        .npu_done_valid(npu_done_valid),
        .npu_done_ready(npu_done_ready),
        .npu_err_code(npu_err_code),
        .s16_task_status(s16_status),
        .cfg_zo_perturb_en(cfg_zo_perturb_en_reg),
        .cfg_zo_vpu_mode(cfg_zo_vpu_mode_reg),
        .zo_seed_load_pulse(zo_seed_load_pulse_reg),
        .cfg_zo_rwh_en(cfg_zo_rwh_en_reg),
        .cfg_zo_sr_en(cfg_zo_sr_en_reg),
        .cfg_zo_ema_nodecay(cfg_zo_ema_nodecay_reg),
        .cfg_zo_cls_en(cfg_zo_cls_en_reg),
        .cfg_zo_target_cls(cfg_zo_target_cls_reg),
        .cfg_zo_num_classes(cfg_zo_num_classes_reg),
        .cfg_zo_h_idx(cfg_zo_h_idx_reg),
        .cfg_zo_coord_en(cfg_zo_coord_en_reg),
        .cfg_zo_mu_sel(cfg_zo_mu_sel_reg),
        .cfg_zo_seed(cfg_zo_seed_reg),
        .cfg_zo_diff_i8(cfg_zo_diff_i8_reg),
        .cfg_zo_neg_lr_q8(cfg_zo_neg_lr_q8_reg),
        .zo_clz_k_out(zo_clz_k_out_w),
        .zo_l1_abs_acc(zo_l1_abs_acc_w),
        .i_cmd_wr_valid(cmd_wr_valid),
        .i_cmd_wr_idx(cmd_wr_idx),
        .i_cmd_wr_data(cmd_wr_data),
        .i_cmd_busy(cmd_busy),
        .i_cmd_done_pulse(cmd_done_pulse),
        .i_cmd_err(cmd_err),
        .i_cmd_rem(cmd_rem),
        .o_cmd_base_addr(cmd_base_addr),
        .o_cmd_count(cmd_count),
        .o_cmd_start_pulse(cmd_start_pulse),
        .o_npu_last_err(npu_last_err),
        .cfg_fuse_add_en(cfg_fuse_add_en_reg),
        .cfg_fuse_rhs_base(cfg_fuse_rhs_base_reg),
        .cfg_fuse_in1_zp(cfg_fuse_in1_zp_reg),
        .cfg_fuse_in2_zp(cfg_fuse_in2_zp_reg),
        .cfg_fuse_out_zp(cfg_fuse_out_zp_reg),
        .cfg_fuse_act_min(cfg_fuse_act_min_reg),
        .cfg_fuse_act_max(cfg_fuse_act_max_reg),
        .cfg_fuse_out_mult(cfg_fuse_out_mult_reg),
        .cfg_fuse_s0_shift(cfg_fuse_s0_shift_reg),
        .cfg_fuse_s1_shift(cfg_fuse_s1_shift_reg),
        .cfg_fuse_s2_shift(cfg_fuse_s2_shift_reg),
        .irq(irq),
        .npu_busy(npu_busy)
    );

    npu_cmd_fetcher #(
        .BUS_WIDTH(BUS_WIDTH),
        .AXI_ADDR_WIDTH(AXI_ADDR_WIDTH)
    ) u_npu_cmd_fetcher (
        .clk(clk),
        .rst_n(rst_n),
        .i_start_pulse(cmd_start_pulse),
        .i_base_addr(cmd_base_addr[AXI_ADDR_WIDTH-1:0]),
        .i_cmd_count(cmd_count),
        .i_npu_busy(npu_busy),
        .i_npu_sa_ready(npu_sa_ready),
        .i_core_axi_idle(npu_axi_idle),
        .i_npu_start_pending(npu_start_pending_q),
        .i_npu_last_err(npu_last_err),
        .o_cmd_busy(cmd_busy),
        .o_cmd_done_pulse(cmd_done_pulse),
        .o_cmd_err(cmd_err),
        .o_cmd_rem(cmd_rem),
        .o_reg_wr_valid(cmd_wr_valid),
        .o_reg_wr_idx(cmd_wr_idx),
        .o_reg_wr_data(cmd_wr_data),
        .o_axi_active(cmd_axi_active),
        .m_axi_arvalid(cmd_m_axi_arvalid),
        .m_axi_arready(cmd_m_axi_arready),
        .m_axi_araddr(cmd_m_axi_araddr),
        .m_axi_arlen(cmd_m_axi_arlen),
        .m_axi_arsize(cmd_m_axi_arsize),
        .m_axi_arburst(cmd_m_axi_arburst),
        .m_axi_rvalid(cmd_m_axi_rvalid),
        .m_axi_rready(cmd_m_axi_rready),
        .m_axi_rdata(m_axi_rdata),
        .m_axi_rresp(m_axi_rresp),
        .m_axi_rlast(m_axi_rlast)
    );

    npu_top #(
        .DMA_MAX_BYTES(DMA_MAX_BYTES),
        .SHARED_IA_PS_ENABLE(SHARED_IA_PS_ENABLE),
        .SHARED_BANK_BYTES(SHARED_BANK_BYTES),
        .SHARED_BANK_COUNT(SHARED_BANK_COUNT),
        .SHARED_TOTAL_BYTES(SHARED_TOTAL_BYTES),
        .WEIGHT_WIDTH(WEIGHT_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SIZE(SIZE),
        .BUS_WIDTH(BUS_WIDTH),
        .REG_WIDTH(REG_WIDTH),
        .ADDR_WIDTH(NPU_ADDR_WIDTH),
        .IA_CACHE_BLOCKS(IA_CACHE_BLOCKS),
        .IA_COMPACT_ENABLE(IA_COMPACT_ENABLE),
        .IM2COL_CACHE_BYTES(IM2COL_CACHE_BYTES),
        .CONV_CACHE_SETS(CONV_CACHE_SETS),
        .CONV_CACHE_WAYS(CONV_CACHE_WAYS),
        .CONV_LINE_BYTES(CONV_LINE_BYTES),
        .S16_WINDOW_COALESCE(S16_WINDOW_COALESCE),
        .ENABLE_VECTOR_S16_SPATIAL(ENABLE_VECTOR_S16_SPATIAL),
        .ENABLE_VECTOR_ENGINE(ENABLE_VECTOR_ENGINE), .VECTOR_PE_COUNT(VECTOR_PE_COUNT), .DW_MAX_TAPS(DW_MAX_TAPS), .POOL_MAX_TAPS(POOL_MAX_TAPS),
        .PS_COMPRESS_ENABLE(PS_COMPRESS_ENABLE),
        .PS_POOL_BYTES(PS_POOL_BYTES),
        .INT8_PROFILE(INT8_PROFILE),
        .PS_FRAME_COUNT(PS_FRAME_COUNT),
        .PS_STORAGE_ROWS(PS_STORAGE_ROWS),
        .OA_S16_FIFO_BANKS_MAX(OA_S16_FIFO_BANKS_MAX),
        .AXI_READ_OUTSTANDING(AXI_READ_OUTSTANDING),
        .AXI_WRITE_OUTSTANDING(AXI_WRITE_OUTSTANDING),
        .p_fixed_ps_channels(p_fixed_ps_channels),
        .FRAME_PREFETCH_ENABLE(FRAME_PREFETCH_ENABLE),
        .ENABLE_IS_MODE(ENABLE_IS_MODE),
        .ENABLE_PER_CHANNEL(ENABLE_PER_CHANNEL),
        .OA_FIFO_BANKS_MAX(OA_FIFO_BANKS_MAX)
    ) u_npu_top (
        .clk(npu_core_clk),
        .rst_n(rst_n),
        .cfg_operand_fetch64(1'b0),
        .cfg_lhs_tile_packed(cfg_lhs_tile_packed_reg), .cfg_rhs_tile_packed(cfg_rhs_tile_packed_reg),
        .calc_start(npu_core_calc_start),
        .cfg_vector_enable(cfg_vector_enable_reg), .cfg_vector(cfg_vector_reg),
        .cfg_fuse_add_en(cfg_fuse_add_en_reg),
        .cfg_fuse_rhs_base(cfg_fuse_rhs_base_reg),
        .cfg_fuse_in1_zp(cfg_fuse_in1_zp_reg),
        .cfg_fuse_in2_zp(cfg_fuse_in2_zp_reg),
        .cfg_fuse_out_zp(cfg_fuse_out_zp_reg),
        .cfg_fuse_act_min(cfg_fuse_act_min_reg),
        .cfg_fuse_act_max(cfg_fuse_act_max_reg),
        .cfg_fuse_in1_mult(cfg_add_input1_multiplier_reg),
        .cfg_fuse_in2_mult(cfg_add_input2_multiplier_reg),
        .cfg_fuse_out_mult(cfg_fuse_out_mult_reg),
        .cfg_fuse_s0_shift(cfg_fuse_s0_shift_reg),
        .cfg_fuse_s1_shift(cfg_fuse_s1_shift_reg),
        .cfg_fuse_s2_shift(cfg_fuse_s2_shift_reg),
        .cfg_16bits_ia(cfg_16bits_ia_reg),
        .cfg_conv_enable(cfg_conv_enable_reg), .cfg_conv(cfg_conv_reg),
        .cfg_16x8(cfg_16x8_reg),
        .cfg_dataflow_mode(cfg_dataflow_mode_reg),
        .cfg_ia_reuse_num(cfg_ia_reuse_num_reg),
        .cfg_w_reuse_num(cfg_w_reuse_num_reg),
        .cfg_row_groups(cfg_row_groups_reg),
        .cfg_row_tail_tiles(cfg_row_tail_tiles_reg),
        .cfg_col_groups(cfg_col_groups_reg),
        .cfg_col_tail_tiles(cfg_col_tail_tiles_reg),
        .cfg_ps_control(cfg_ps_control_reg),
        .cfg_shared_ia_banks(cfg_shared_ia_banks_reg),
        .cfg_shared_scratch_banks(cfg_shared_scratch_banks_reg),
        .i_sp_rd_en(sp_sram_rd_en),
        .i_sp_rd_addr(16'(sp_sram_rd_addr)),
        .o_sp_rd_data(sp_sram_rd_data),
        .i_sp_wr_en(sp_sram_wr_en),
        .i_sp_wr_addr(16'(sp_sram_wr_addr)),
        .i_sp_wr_data(sp_sram_wr_data),
        .i_sp_wr_mask(sp_sram_wr_mask),
        .o_sp_wr_stall(sp_sram_wr_stall),
        .cfg_zo_perturb_en(cfg_zo_perturb_en_reg),
        .cfg_zo_vpu_mode(cfg_zo_vpu_mode_reg),
        .zo_seed_load_pulse(zo_seed_load_pulse_reg),
        .cfg_zo_rwh_en(cfg_zo_rwh_en_reg),
        .cfg_zo_sr_en(cfg_zo_sr_en_reg),
        .cfg_zo_ema_nodecay(cfg_zo_ema_nodecay_reg),
        .cfg_zo_cls_en(cfg_zo_cls_en_reg),
        .cfg_zo_target_cls(cfg_zo_target_cls_reg),
        .cfg_zo_num_classes(cfg_zo_num_classes_reg),
        .cfg_zo_h_idx(cfg_zo_h_idx_reg),
        .cfg_zo_coord_en(cfg_zo_coord_en_reg),
        .cfg_zo_mu_sel(cfg_zo_mu_sel_reg),
        .cfg_zo_seed(cfg_zo_seed_reg),
        .cfg_zo_diff_i8(cfg_zo_diff_i8_reg),
        .cfg_zo_neg_lr_q8(cfg_zo_neg_lr_q8_reg),
        .i_lbist_en(i_lbist_en),
        .zo_clz_k_out(zo_clz_k_out_w),
        .zo_l1_abs_acc(zo_l1_abs_acc_w),
        .o_zo_lfsr_state(o_zo_lfsr_state),
        .sa_ready(npu_sa_ready),
        .done_valid(npu_done_valid),
        .done_ready(npu_done_ready),
        .err_code(npu_err_code),
        .i_s16_start_ready(s16_start_ready), .i_s16_status_valid(s16_status[3]),
        .o_s16_task_active(s16_task_active), .o_s16_terminal(s16_terminal),
        .o_s16_range_event(s16_range_event), .o_s16_bus_event(s16_bus_event), .o_s16_abort_event(s16_abort_event),
        .o_s16_dma_idle(s16_dma_idle), .o_s16_bridge_idle(s16_bridge_idle), .o_s16_internal_idle(s16_internal_idle),
        .o_s16_core_reset_active(s16_core_reset),
        .lhs_base(lhs_base_reg),
        .rhs_base(rhs_base_reg),
        .dst_base(dst_base_reg),
        .bias_base(bias_base_reg),
        .lhs_zp(lhs_zp_reg),
        .rhs_zp(rhs_zp_reg),
        .dst_zp(dst_zp_reg),
        .q_mult_pt(q_mult_pt_reg),
        .q_shift_pt(q_shift_pt_reg),
        .use_per_channel(use_per_channel_reg),
        .k(k_reg),
        .n(n_reg),
        .m(m_reg),
        .lhs_row_stride_b(lhs_row_stride_b_reg),
        .dst_row_stride_b(dst_row_stride_b_reg),
        .rhs_col_stride_b(rhs_col_stride_b_reg),
        .act_min(act_min_reg),
        .act_max(act_max_reg),
        .m_axi_arvalid(core_m_axi_arvalid),
        .m_axi_arready(core_m_axi_arready),
        .m_axi_araddr(npu_top_m_axi_araddr),
        .m_axi_arlen(core_m_axi_arlen),
        .m_axi_arsize(core_m_axi_arsize),
        .m_axi_arburst(core_m_axi_arburst),
        .m_axi_rvalid(core_m_axi_rvalid),
        .m_axi_rready(core_m_axi_rready),
        .m_axi_rdata(int_m_axi_rdata),
        .m_axi_rresp(int_m_axi_rresp),
        .m_axi_rlast(int_m_axi_rlast),
        .m_axi_awvalid(int_m_axi_awvalid),
        .m_axi_awready(int_m_axi_awready),
        .m_axi_awaddr(npu_top_m_axi_awaddr),
        .m_axi_awlen(int_m_axi_awlen),
        .m_axi_awsize(int_m_axi_awsize),
        .m_axi_awburst(int_m_axi_awburst),
        .m_axi_wvalid(int_m_axi_wvalid),
        .m_axi_wready(int_m_axi_wready),
        .m_axi_wdata(int_m_axi_wdata),
        .m_axi_wstrb(int_m_axi_wstrb),
        .m_axi_wlast(int_m_axi_wlast),
        .m_axi_bvalid(int_m_axi_bvalid),
        .m_axi_bready(int_m_axi_bready),
        .m_axi_bresp(int_m_axi_bresp)
    );

endmodule

// ---- Folded from rtl/axi_top/s16_status_capture.sv ----
// 保存任务故障，并在全部请求与响应排空后发布软件可读取的状态。
module s16_status_capture (
    input wire clk, rst_n,
    input wire i_start_valid, i_start_track,
    output wire o_start_ready,
    input wire i_completion_accepted, i_terminal,
    input wire i_task_match,
    input wire i_range_error, i_bus_error, i_abort,
    input wire i_dma_idle, i_axi_idle, i_bridge_idle, i_internal_idle, i_core_reset_active,
    output wire [4:0] o_status
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic [4:0] o_status_int;
    assign o_status = o_status_int;

    logic active, completion_retired, terminal_seen, range_seen, bus_seen, abort_seen;
    logic start_fire, drained, publish_fire;

    assign o_start_ready = !active && completion_retired && !i_terminal;
    assign start_fire = i_start_valid && o_start_ready;
    assign drained = i_dma_idle && i_axi_idle && i_bridge_idle && i_internal_idle && !i_core_reset_active;
    assign publish_fire = active && (terminal_seen || i_terminal) && drained;

    // 故障随任务保存在系统复位域，发布时合并同周期事件。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active <= 1'b0;
            completion_retired <= 1'b1;
            terminal_seen <= 1'b0;
            range_seen <= 1'b0;
            bus_seen <= 1'b0;
            abort_seen <= 1'b0;
            o_status_int <= '0;
        end else if (start_fire) begin
            active <= i_start_track;
            completion_retired <= !i_start_track;
            terminal_seen <= 1'b0;
            range_seen <= i_start_track && i_task_match && i_range_error;
            bus_seen <= i_start_track && i_task_match && i_bus_error;
            abort_seen <= i_start_track && i_task_match && i_abort;
            o_status_int <= '0;
        end else if (active) begin
            terminal_seen <= terminal_seen || i_terminal;
            range_seen <= range_seen || (i_task_match && i_range_error);
            bus_seen <= bus_seen || (i_task_match && i_bus_error);
            abort_seen <= abort_seen || (i_task_match && i_abort);
            if (publish_fire) begin
                active <= 1'b0;
                completion_retired <= i_completion_accepted;
                o_status_int <= {abort_seen || (i_task_match && i_abort), 1'b1,
                             bus_seen || (i_task_match && i_bus_error), 1'b1,
                             range_seen || (i_task_match && i_range_error)};
            end
        end else if (o_status_int[3] && i_completion_accepted) begin
            completion_retired <= 1'b1;
        end
    end
endmodule

`default_nettype wire
