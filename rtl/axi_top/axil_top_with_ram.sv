/* 连接 NPU 控制寄存器与本地 AXI 存储器，提供独立的 AXI-Lite 任务接口。 */ module axil_top_with_ram #(
    parameter AXIL_DATA_WIDTH = 32,
    parameter AXIL_ADDR_WIDTH = 16,
    parameter WEIGHT_WIDTH    = 16,
    parameter DATA_WIDTH      = 16,
    parameter SIZE            = 16,
    parameter BUS_WIDTH       = 32,
    parameter REG_WIDTH       = 32,
    parameter AXI_ADDR_WIDTH  = 32,
    parameter IA_CACHE_BLOCKS = 8,
    parameter int unsigned IA_COMPACT_ENABLE = 0,
    parameter IM2COL_CACHE_BYTES = 4096,
    parameter bit PS_COMPRESS_ENABLE = 1'b0,
    parameter int unsigned PS_POOL_BYTES = 12288,
    parameter bit INT8_PROFILE = 1'b0,
    parameter SHARED_BANK_BYTES = 2048,
    parameter SHARED_BANK_COUNT = 0,
    parameter ENABLE_VECTOR_ENGINE = 1,
    parameter VECTOR_PE_COUNT = (SIZE < 8) ? SIZE : 8,
    parameter bit ENABLE_VECTOR_S16_SPATIAL = 1'b1,
    parameter bit ENABLE_VECTOR_S16_CAPABILITY = 1'b0, // 向软件公布十六位空间运算能力。
    parameter bit S16_WINDOW_COALESCE = 1'b1, // 合并十六位窗口的分段响应。
    parameter DW_MAX_TAPS = 49,
    parameter POOL_MAX_TAPS = 256,
    parameter PS_FRAME_COUNT  = SIZE,
    parameter PS_STORAGE_ROWS = ((3*SIZE)-1)*(PS_FRAME_COUNT+1),
    parameter OA_S16_FIFO_BANKS_MAX = 4,
    parameter int unsigned DMA_MAX_BYTES = 256 * (BUS_WIDTH / 8),
    parameter AXI_READ_OUTSTANDING = 4,
    parameter NPU_ENABLE_CLOCK_GATING = 1,
    parameter MEM_DP          = 512,
    parameter MEM_PATH        = "",
    parameter MEM_WORD_WIDTH  = 32,
    parameter MEM_INIT_EN     = 0
) (
    input  wire clk /* 模块工作时钟。 */,
    input  wire rst_n /* 低电平有效复位。 */,

    // AXI-Lite slave interface to configure NPU
    input  wire [AXIL_ADDR_WIDTH-1:0]     s_axil_awaddr /* AXI-Lite 从接口的写地址。 */,
    input  wire [2:0]                     s_axil_awprot /* AXI-Lite 从接口的写访问保护属性。 */,
    input  wire                           s_axil_awvalid /* AXI-Lite 从接口的写地址有效。 */,
    output wire                           s_axil_awready /* AXI-Lite 从接口的可接收写地址。 */,
    input  wire [AXIL_DATA_WIDTH-1:0]     s_axil_wdata /* AXI-Lite 从接口的写入数据。 */,
    input  wire [AXIL_DATA_WIDTH/8-1:0]   s_axil_wstrb /* AXI-Lite 从接口的写入字节使能。 */,
    input  wire                           s_axil_wvalid /* AXI-Lite 从接口的写数据有效。 */,
    output wire                           s_axil_wready /* AXI-Lite 从接口的可接收写数据。 */,
    output wire [1:0]                     s_axil_bresp /* AXI-Lite 从接口的写响应状态。 */,
    output wire                           s_axil_bvalid /* AXI-Lite 从接口的写响应有效。 */,
    input  wire                           s_axil_bready /* AXI-Lite 从接口的可接收写响应。 */,
    input  wire [AXIL_ADDR_WIDTH-1:0]     s_axil_araddr /* AXI-Lite 从接口的读地址。 */,
    input  wire [2:0]                     s_axil_arprot /* AXI-Lite 从接口的读访问保护属性。 */,
    input  wire                           s_axil_arvalid /* AXI-Lite 从接口的读地址有效。 */,
    output wire                           s_axil_arready /* AXI-Lite 从接口的可接收读地址。 */,
    output wire [AXIL_DATA_WIDTH-1:0]     s_axil_rdata /* AXI-Lite 从接口的读取数据。 */,
    output wire [1:0]                     s_axil_rresp /* AXI-Lite 从接口的读响应状态。 */,
    output wire                           s_axil_rvalid /* AXI-Lite 从接口的读响应有效。 */,
    input  wire                           s_axil_rready /* AXI-Lite 从接口的可接收读响应。 */,

    output wire                           irq /* NPU 中断请求。 */,

    input  wire                           mem_reload_req /* 仿真存储初始化数据的重载请求。 */,
    output wire                           npu_busy /* NPU 正在执行任务。 */
);

    // AXI master interconnect between npu_axil_top and axi_sim_ram
    wire                          m_axi_arvalid;
    wire                          m_axi_arready;
    wire [AXI_ADDR_WIDTH-1:0]     m_axi_araddr;
    wire [3:0]                    m_axi_arcache;
    wire [2:0]                    m_axi_arprot;
    wire [1:0]                    m_axi_arlock;
    wire [1:0]                    m_axi_arburst;
    wire [7:0]                    m_axi_arlen;
    wire [2:0]                    m_axi_arsize;

    wire                          m_axi_awvalid;
    wire                          m_axi_awready;
    wire [AXI_ADDR_WIDTH-1:0]     m_axi_awaddr;
    wire [3:0]                    m_axi_awcache;
    wire [2:0]                    m_axi_awprot;
    wire [1:0]                    m_axi_awlock;
    wire [1:0]                    m_axi_awburst;
    wire [7:0]                    m_axi_awlen;
    wire [2:0]                    m_axi_awsize;

    wire                          m_axi_rvalid;
    wire                          m_axi_rready;
    wire [BUS_WIDTH-1:0]          m_axi_rdata;
    wire [1:0]                    m_axi_rresp;
    wire                          m_axi_rlast;

    wire                          m_axi_wvalid;
    wire                          m_axi_wready;
    wire [BUS_WIDTH-1:0]          m_axi_wdata;
    wire [BUS_WIDTH/8-1:0]        m_axi_wstrb;
    wire                          m_axi_wlast;

    wire                          m_axi_bvalid;
    wire                          m_axi_bready;
    wire [1:0]                    m_axi_bresp;

    npu_axil_top #(
        .DMA_MAX_BYTES(DMA_MAX_BYTES),
        .AXIL_DATA_WIDTH(AXIL_DATA_WIDTH),
        .AXIL_ADDR_WIDTH(AXIL_ADDR_WIDTH),
        .WEIGHT_WIDTH(WEIGHT_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SIZE(SIZE),
        .BUS_WIDTH(BUS_WIDTH),
        .REG_WIDTH(REG_WIDTH),
        .AXI_ADDR_WIDTH(AXI_ADDR_WIDTH),
        .IA_CACHE_BLOCKS(IA_CACHE_BLOCKS),
        .IA_COMPACT_ENABLE(IA_COMPACT_ENABLE),
        .IM2COL_CACHE_BYTES(IM2COL_CACHE_BYTES),
        .S16_WINDOW_COALESCE(S16_WINDOW_COALESCE),
        .ENABLE_VECTOR_S16_SPATIAL(ENABLE_VECTOR_S16_SPATIAL),
        .ENABLE_VECTOR_S16_CAPABILITY(ENABLE_VECTOR_S16_CAPABILITY),
        .PS_COMPRESS_ENABLE(PS_COMPRESS_ENABLE),
        .PS_POOL_BYTES(PS_POOL_BYTES),
        .INT8_PROFILE(INT8_PROFILE),
        .SHARED_BANK_BYTES(SHARED_BANK_BYTES),
        .SHARED_BANK_COUNT(SHARED_BANK_COUNT),
        .ENABLE_VECTOR_ENGINE(ENABLE_VECTOR_ENGINE), .VECTOR_PE_COUNT(VECTOR_PE_COUNT), .DW_MAX_TAPS(DW_MAX_TAPS), .POOL_MAX_TAPS(POOL_MAX_TAPS),
        .PS_FRAME_COUNT(PS_FRAME_COUNT),
        .PS_STORAGE_ROWS(PS_STORAGE_ROWS),
        .OA_S16_FIFO_BANKS_MAX(OA_S16_FIFO_BANKS_MAX),
        .AXI_READ_OUTSTANDING(AXI_READ_OUTSTANDING),
        .ENABLE_CLOCK_GATING(NPU_ENABLE_CLOCK_GATING)
    ) u_npu_axil_top (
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

        .m_axi_arvalid(m_axi_arvalid),
        .m_axi_arready(m_axi_arready),
        .m_axi_araddr(m_axi_araddr),
        .m_axi_arcache(m_axi_arcache),
        .m_axi_arprot(m_axi_arprot),
        .m_axi_arlock(m_axi_arlock),
        .m_axi_arburst(m_axi_arburst),
        .m_axi_arlen(m_axi_arlen),
        .m_axi_arsize(m_axi_arsize),

        .m_axi_awvalid(m_axi_awvalid),
        .m_axi_awready(m_axi_awready),
        .m_axi_awaddr(m_axi_awaddr),
        .m_axi_awcache(m_axi_awcache),
        .m_axi_awprot(m_axi_awprot),
        .m_axi_awlock(m_axi_awlock),
        .m_axi_awburst(m_axi_awburst),
        .m_axi_awlen(m_axi_awlen),
        .m_axi_awsize(m_axi_awsize),

        .m_axi_rvalid(m_axi_rvalid),
        .m_axi_rready(m_axi_rready),
        .m_axi_rdata(m_axi_rdata),
        .m_axi_rresp(m_axi_rresp),
        .m_axi_rlast(m_axi_rlast),

        .m_axi_wvalid(m_axi_wvalid),
        .m_axi_wready(m_axi_wready),
        .m_axi_wdata(m_axi_wdata),
        .m_axi_wstrb(m_axi_wstrb),
        .m_axi_wlast(m_axi_wlast),

        .m_axi_bvalid(m_axi_bvalid),
        .m_axi_bready(m_axi_bready),
        .m_axi_bresp(m_axi_bresp),

        .irq(irq),

        .npu_busy(npu_busy),
        .i_lbist_en(1'b0),
        .o_zo_lfsr_state()
    );

    soc_axi_ram #(
        .DP(MEM_DP * 32 / BUS_WIDTH),
        .DW(BUS_WIDTH),
        .AW(AXI_ADDR_WIDTH),
        .MEM_PATH(MEM_PATH),
        .MEM_WORD_WIDTH(MEM_WORD_WIDTH),
        .INIT_EN(MEM_INIT_EN)
    ) u_axi_sim_ram (
        .clk(clk),
        .rst_n(rst_n),
        .s_axi_awvalid(m_axi_awvalid),
        .s_axi_awready(m_axi_awready),
        .s_axi_awaddr(m_axi_awaddr),
        .s_axi_awcache(m_axi_awcache),
        .s_axi_awprot(m_axi_awprot),
        .s_axi_awlock(m_axi_awlock),
        .s_axi_awburst(m_axi_awburst),
        .s_axi_awlen(m_axi_awlen),
        .s_axi_awsize(m_axi_awsize),
        .s_axi_wvalid(m_axi_wvalid),
        .s_axi_wready(m_axi_wready),
        .s_axi_wdata(m_axi_wdata),
        .s_axi_wstrb(m_axi_wstrb),
        .s_axi_wlast(m_axi_wlast),
        .s_axi_bvalid(m_axi_bvalid),
        .s_axi_bready(m_axi_bready),
        .s_axi_bresp(m_axi_bresp),
        .s_axi_arvalid(m_axi_arvalid),
        .s_axi_arready(m_axi_arready),
        .s_axi_araddr(m_axi_araddr),
        .s_axi_arcache(m_axi_arcache),
        .s_axi_arprot(m_axi_arprot),
        .s_axi_arlock(m_axi_arlock),
        .s_axi_arburst(m_axi_arburst),
        .s_axi_arlen(m_axi_arlen),
        .s_axi_arsize(m_axi_arsize),
        .s_axi_rvalid(m_axi_rvalid),
        .s_axi_rready(m_axi_rready),
        .s_axi_rdata(m_axi_rdata),
        .s_axi_rresp(m_axi_rresp),
        .s_axi_rlast(m_axi_rlast),
        .mem_reload_req(mem_reload_req)
    );

endmodule
