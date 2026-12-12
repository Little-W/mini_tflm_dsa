// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 仲裁两个 AXI 主设备的访问，并按地址分发至共享存储器与三个 AXI-Lite 外设。
module soc_axi_interconnect #(
    parameter int unsigned ADDR_WIDTH = 32,
    parameter int unsigned DATA_WIDTH = 32,
    parameter int unsigned CPU_MEM_DP = 524288,
    parameter int unsigned READ_OUTSTANDING = 4,
    parameter int unsigned WRITE_OUTSTANDING = READ_OUTSTANDING,
    // 关闭时，CPU 读响应释放事务后再发出下一条地址。
    parameter bit p_cpu_read_overlap = 1'b1,
    // 关闭时，CPU RAM 写数据使用已接收并保存的地址。
    parameter bit p_cpu_ram_write_overlap = 1'b1,
    parameter bit p_cpu_aw_predecoded = 1'b0, // 写地址缓存已经保存目的端口译码。
    parameter logic [31:0] CPU_RAM_BASE  = 32'h0000_0000,
    parameter logic [31:0] NPU_AXIL_BASE = 32'h1000_0000,
    parameter logic [31:0] UART_BASE     = 32'h0200_0000,
    parameter logic [31:0] SOC_CTRL_BASE = 32'h2000_0000
) (
    input wire                         clk /* 模块工作时钟。 */,
    input wire                         rst_n /* 低电平有效复位。 */,
    input wire                         npu_bus_lock /* NPU 事务对共享存储端口的独占请求。 */,
    input wire                         npu_priority /* NPU 忙碌时的共享存储严格优先仲裁请求。 */,

    input wire                         s0_axi_arvalid /* 第零个 AXI 输入接口的读地址有效。 */,
    output wire                        s0_axi_arready /* 第零个 AXI 输入接口的可接收读地址。 */,
    input wire [ADDR_WIDTH-1:0]        s0_axi_araddr /* 第零个 AXI 输入接口的读地址。 */,
    input wire [3:0]                   s0_axi_arcache /* 第零个 AXI 输入接口的读事务缓存属性。 */,
    input wire [2:0]                   s0_axi_arprot /* 第零个 AXI 输入接口的读访问保护属性。 */,
    input wire [1:0]                   s0_axi_arlock /* 第零个 AXI 输入接口的读事务锁定属性。 */,
    input wire [1:0]                   s0_axi_arburst /* 第零个 AXI 输入接口的读突发地址模式。 */,
    input wire [7:0]                   s0_axi_arlen /* 第零个 AXI 输入接口的读突发拍数减一。 */,
    input wire [2:0]                   s0_axi_arsize /* 第零个 AXI 输入接口的读取每拍字节数的以二为底对数。 */,
    output wire                        s0_axi_rvalid /* 第零个 AXI 输入接口的读响应有效。 */,
    input wire                         s0_axi_rready /* 第零个 AXI 输入接口的可接收读响应。 */,
    output wire [31:0]                 s0_axi_rdata /* 第零个 AXI 输入接口的读取数据。 */,
    output wire [1:0]                  s0_axi_rresp /* 第零个 AXI 输入接口的读响应状态。 */,
    output wire                        s0_axi_rlast /* 第零个 AXI 输入接口的读突发的最后一拍。 */,
    input wire                         s0_axi_awvalid /* 第零个 AXI 输入接口的写地址有效。 */,
    output wire                        s0_axi_awready /* 第零个 AXI 输入接口的可接收写地址。 */,
    input wire [ADDR_WIDTH-1:0]        s0_axi_awaddr /* 第零个 AXI 输入接口的写地址。 */,
    input wire [4:0] i_cpu_aw_dest_flags = 5'b0 /* 已与第零个写地址同步保存的目的端口标志。 */,
    input wire [3:0]                   s0_axi_awcache /* 第零个 AXI 输入接口的写事务缓存属性。 */,
    input wire [2:0]                   s0_axi_awprot /* 第零个 AXI 输入接口的写访问保护属性。 */,
    input wire [1:0]                   s0_axi_awlock /* 第零个 AXI 输入接口的写事务锁定属性。 */,
    input wire [1:0]                   s0_axi_awburst /* 第零个 AXI 输入接口的写突发地址模式。 */,
    input wire [7:0]                   s0_axi_awlen /* 第零个 AXI 输入接口的写突发拍数减一。 */,
    input wire [2:0]                   s0_axi_awsize /* 第零个 AXI 输入接口的写入每拍字节数的以二为底对数。 */,
    input wire                         s0_axi_wvalid /* 第零个 AXI 输入接口的写数据有效。 */,
    output wire                        s0_axi_wready /* 第零个 AXI 输入接口的可接收写数据。 */,
    input wire [31:0]                  s0_axi_wdata /* 第零个 AXI 输入接口的写入数据。 */,
    input wire [3:0]                   s0_axi_wstrb /* 第零个 AXI 输入接口的写入字节使能。 */,
    input wire                         s0_axi_wlast /* 第零个 AXI 输入接口的写突发的最后一拍。 */,
    output wire                        s0_axi_bvalid /* 第零个 AXI 输入接口的写响应有效。 */,
    input wire                         s0_axi_bready /* 第零个 AXI 输入接口的可接收写响应。 */,
    output wire [1:0]                  s0_axi_bresp /* 第零个 AXI 输入接口的写响应状态。 */,

    input wire                         s1_axi_arvalid /* 第一个 AXI 输入接口的读地址有效。 */,
    output wire                        s1_axi_arready /* 第一个 AXI 输入接口的可接收读地址。 */,
    input wire [ADDR_WIDTH-1:0]        s1_axi_araddr /* 第一个 AXI 输入接口的读地址。 */,
    input wire [3:0]                   s1_axi_arcache /* 第一个 AXI 输入接口的读事务缓存属性。 */,
    input wire [2:0]                   s1_axi_arprot /* 第一个 AXI 输入接口的读访问保护属性。 */,
    input wire [1:0]                   s1_axi_arlock /* 第一个 AXI 输入接口的读事务锁定属性。 */,
    input wire [1:0]                   s1_axi_arburst /* 第一个 AXI 输入接口的读突发地址模式。 */,
    input wire [7:0]                   s1_axi_arlen /* 第一个 AXI 输入接口的读突发拍数减一。 */,
    input wire [2:0]                   s1_axi_arsize /* 第一个 AXI 输入接口的读取每拍字节数的以二为底对数。 */,
    output wire                        s1_axi_rvalid /* 第一个 AXI 输入接口的读响应有效。 */,
    input wire                         s1_axi_rready /* 第一个 AXI 输入接口的可接收读响应。 */,
    output wire [DATA_WIDTH-1:0]       s1_axi_rdata /* 第一个 AXI 输入接口的读取数据。 */,
    output wire [1:0]                  s1_axi_rresp /* 第一个 AXI 输入接口的读响应状态。 */,
    output wire                        s1_axi_rlast /* 第一个 AXI 输入接口的读突发的最后一拍。 */,
    input wire                         s1_axi_awvalid /* 第一个 AXI 输入接口的写地址有效。 */,
    output wire                        s1_axi_awready /* 第一个 AXI 输入接口的可接收写地址。 */,
    input wire [ADDR_WIDTH-1:0]        s1_axi_awaddr /* 第一个 AXI 输入接口的写地址。 */,
    input wire [3:0]                   s1_axi_awcache /* 第一个 AXI 输入接口的写事务缓存属性。 */,
    input wire [2:0]                   s1_axi_awprot /* 第一个 AXI 输入接口的写访问保护属性。 */,
    input wire [1:0]                   s1_axi_awlock /* 第一个 AXI 输入接口的写事务锁定属性。 */,
    input wire [1:0]                   s1_axi_awburst /* 第一个 AXI 输入接口的写突发地址模式。 */,
    input wire [7:0]                   s1_axi_awlen /* 第一个 AXI 输入接口的写突发拍数减一。 */,
    input wire [2:0]                   s1_axi_awsize /* 第一个 AXI 输入接口的写入每拍字节数的以二为底对数。 */,
    input wire                         s1_axi_wvalid /* 第一个 AXI 输入接口的写数据有效。 */,
    output wire                        s1_axi_wready /* 第一个 AXI 输入接口的可接收写数据。 */,
    input wire [DATA_WIDTH-1:0]        s1_axi_wdata /* 第一个 AXI 输入接口的写入数据。 */,
    input wire [DATA_WIDTH/8-1:0]      s1_axi_wstrb /* 第一个 AXI 输入接口的写入字节使能。 */,
    input wire                         s1_axi_wlast /* 第一个 AXI 输入接口的写突发的最后一拍。 */,
    output wire                        s1_axi_bvalid /* 第一个 AXI 输入接口的写响应有效。 */,
    input wire                         s1_axi_bready /* 第一个 AXI 输入接口的可接收写响应。 */,
    output wire [1:0]                  s1_axi_bresp /* 第一个 AXI 输入接口的写响应状态。 */,

    output wire                        m_ram_arvalid /* 共享存储器 AXI 接口的读地址有效。 */,
    input wire                         m_ram_arready /* 共享存储器 AXI 接口的可接收读地址。 */,
    output wire [ADDR_WIDTH-1:0]       m_ram_araddr /* 共享存储器 AXI 接口的读地址。 */,
    output wire [3:0]                  m_ram_arcache /* 共享存储器 AXI 接口的读事务缓存属性。 */,
    output wire [2:0]                  m_ram_arprot /* 共享存储器 AXI 接口的读访问保护属性。 */,
    output wire [1:0]                  m_ram_arlock /* 共享存储器 AXI 接口的读事务锁定属性。 */,
    output wire [1:0]                  m_ram_arburst /* 共享存储器 AXI 接口的读突发地址模式。 */,
    output wire [7:0]                  m_ram_arlen /* 共享存储器 AXI 接口的读突发拍数减一。 */,
    output wire [2:0]                  m_ram_arsize /* 共享存储器 AXI 接口的读取每拍字节数的以二为底对数。 */,
    input wire                         m_ram_rvalid /* 共享存储器 AXI 接口的读响应有效。 */,
    output wire                        m_ram_rready /* 共享存储器 AXI 接口的可接收读响应。 */,
    input wire [DATA_WIDTH-1:0]        m_ram_rdata /* 共享存储器 AXI 接口的读取数据。 */,
    input wire [1:0]                   m_ram_rresp /* 共享存储器 AXI 接口的读响应状态。 */,
    input wire                         m_ram_rlast /* 共享存储器 AXI 接口的读突发的最后一拍。 */,
    output wire                        m_ram_awvalid /* 共享存储器 AXI 接口的写地址有效。 */,
    input wire                         m_ram_awready /* 共享存储器 AXI 接口的可接收写地址。 */,
    output wire [ADDR_WIDTH-1:0]       m_ram_awaddr /* 共享存储器 AXI 接口的写地址。 */,
    output wire [3:0]                  m_ram_awcache /* 共享存储器 AXI 接口的写事务缓存属性。 */,
    output wire [2:0]                  m_ram_awprot /* 共享存储器 AXI 接口的写访问保护属性。 */,
    output wire [1:0]                  m_ram_awlock /* 共享存储器 AXI 接口的写事务锁定属性。 */,
    output wire [1:0]                  m_ram_awburst /* 共享存储器 AXI 接口的写突发地址模式。 */,
    output wire [7:0]                  m_ram_awlen /* 共享存储器 AXI 接口的写突发拍数减一。 */,
    output wire [2:0]                  m_ram_awsize /* 共享存储器 AXI 接口的写入每拍字节数的以二为底对数。 */,
    output wire                        m_ram_wvalid /* 共享存储器 AXI 接口的写数据有效。 */,
    input wire                         m_ram_wready /* 共享存储器 AXI 接口的可接收写数据。 */,
    output wire [DATA_WIDTH-1:0]       m_ram_wdata /* 共享存储器 AXI 接口的写入数据。 */,
    output wire [DATA_WIDTH/8-1:0]     m_ram_wstrb /* 共享存储器 AXI 接口的写入字节使能。 */,
    output wire                        m_ram_wlast /* 共享存储器 AXI 接口的写突发的最后一拍。 */,
    input wire                         m_ram_bvalid /* 共享存储器 AXI 接口的写响应有效。 */,
    output wire                        m_ram_bready /* 共享存储器 AXI 接口的可接收写响应。 */,
    input wire [1:0]                   m_ram_bresp /* 共享存储器 AXI 接口的写响应状态。 */,

    output wire [15:0]                  m_npu_awaddr /* NPU 控制寄存器 AXI-Lite 接口的写地址。 */,
    output wire [2:0]                   m_npu_awprot /* NPU 控制寄存器 AXI-Lite 接口的写访问保护属性。 */,
    output wire                         m_npu_awvalid /* NPU 控制寄存器 AXI-Lite 接口的写地址有效。 */,
    input wire                         m_npu_awready /* NPU 控制寄存器 AXI-Lite 接口的可接收写地址。 */,
    output wire [31:0]                  m_npu_wdata /* NPU 控制寄存器 AXI-Lite 接口的写入数据。 */,
    output wire [3:0]                   m_npu_wstrb /* NPU 控制寄存器 AXI-Lite 接口的写入字节使能。 */,
    output wire                         m_npu_wvalid /* NPU 控制寄存器 AXI-Lite 接口的写数据有效。 */,
    input wire                         m_npu_wready /* NPU 控制寄存器 AXI-Lite 接口的可接收写数据。 */,
    input wire [1:0]                   m_npu_bresp /* NPU 控制寄存器 AXI-Lite 接口的写响应状态。 */,
    input wire                         m_npu_bvalid /* NPU 控制寄存器 AXI-Lite 接口的写响应有效。 */,
    output wire                         m_npu_bready /* NPU 控制寄存器 AXI-Lite 接口的可接收写响应。 */,
    output wire [15:0]                  m_npu_araddr /* NPU 控制寄存器 AXI-Lite 接口的读地址。 */,
    output wire [2:0]                   m_npu_arprot /* NPU 控制寄存器 AXI-Lite 接口的读访问保护属性。 */,
    output wire                         m_npu_arvalid /* NPU 控制寄存器 AXI-Lite 接口的读地址有效。 */,
    input wire                         m_npu_arready /* NPU 控制寄存器 AXI-Lite 接口的可接收读地址。 */,
    input wire [31:0]                  m_npu_rdata /* NPU 控制寄存器 AXI-Lite 接口的读取数据。 */,
    input wire [1:0]                   m_npu_rresp /* NPU 控制寄存器 AXI-Lite 接口的读响应状态。 */,
    input wire                         m_npu_rvalid /* NPU 控制寄存器 AXI-Lite 接口的读响应有效。 */,
    output wire                         m_npu_rready /* NPU 控制寄存器 AXI-Lite 接口的可接收读响应。 */,

    output wire [31:0]                  m_uart_awaddr /* UART 寄存器 AXI-Lite 接口的写地址。 */,
    output wire [2:0]                   m_uart_awprot /* UART 寄存器 AXI-Lite 接口的写访问保护属性。 */,
    output wire                         m_uart_awvalid /* UART 寄存器 AXI-Lite 接口的写地址有效。 */,
    input wire                         m_uart_awready /* UART 寄存器 AXI-Lite 接口的可接收写地址。 */,
    output wire [31:0]                  m_uart_wdata /* UART 寄存器 AXI-Lite 接口的写入数据。 */,
    output wire [3:0]                   m_uart_wstrb /* UART 寄存器 AXI-Lite 接口的写入字节使能。 */,
    output wire                         m_uart_wvalid /* UART 寄存器 AXI-Lite 接口的写数据有效。 */,
    input wire                         m_uart_wready /* UART 寄存器 AXI-Lite 接口的可接收写数据。 */,
    input wire [1:0]                   m_uart_bresp /* UART 寄存器 AXI-Lite 接口的写响应状态。 */,
    input wire                         m_uart_bvalid /* UART 寄存器 AXI-Lite 接口的写响应有效。 */,
    output wire                         m_uart_bready /* UART 寄存器 AXI-Lite 接口的可接收写响应。 */,
    output wire [31:0]                  m_uart_araddr /* UART 寄存器 AXI-Lite 接口的读地址。 */,
    output wire [2:0]                   m_uart_arprot /* UART 寄存器 AXI-Lite 接口的读访问保护属性。 */,
    output wire                         m_uart_arvalid /* UART 寄存器 AXI-Lite 接口的读地址有效。 */,
    input wire                         m_uart_arready /* UART 寄存器 AXI-Lite 接口的可接收读地址。 */,
    input wire [31:0]                  m_uart_rdata /* UART 寄存器 AXI-Lite 接口的读取数据。 */,
    input wire [1:0]                   m_uart_rresp /* UART 寄存器 AXI-Lite 接口的读响应状态。 */,
    input wire                         m_uart_rvalid /* UART 寄存器 AXI-Lite 接口的读响应有效。 */,
    output wire                         m_uart_rready /* UART 寄存器 AXI-Lite 接口的可接收读响应。 */,

    output wire [31:0]                  m_ctrl_awaddr /* SoC 控制寄存器 AXI-Lite 接口的写地址。 */,
    output wire [2:0]                   m_ctrl_awprot /* SoC 控制寄存器 AXI-Lite 接口的写访问保护属性。 */,
    output wire                         m_ctrl_awvalid /* SoC 控制寄存器 AXI-Lite 接口的写地址有效。 */,
    input wire                         m_ctrl_awready /* SoC 控制寄存器 AXI-Lite 接口的可接收写地址。 */,
    output wire [31:0]                  m_ctrl_wdata /* SoC 控制寄存器 AXI-Lite 接口的写入数据。 */,
    output wire [3:0]                   m_ctrl_wstrb /* SoC 控制寄存器 AXI-Lite 接口的写入字节使能。 */,
    output wire                         m_ctrl_wvalid /* SoC 控制寄存器 AXI-Lite 接口的写数据有效。 */,
    input wire                         m_ctrl_wready /* SoC 控制寄存器 AXI-Lite 接口的可接收写数据。 */,
    input wire [1:0]                   m_ctrl_bresp /* SoC 控制寄存器 AXI-Lite 接口的写响应状态。 */,
    input wire                         m_ctrl_bvalid /* SoC 控制寄存器 AXI-Lite 接口的写响应有效。 */,
    output wire                         m_ctrl_bready /* SoC 控制寄存器 AXI-Lite 接口的可接收写响应。 */,
    output wire [31:0]                  m_ctrl_araddr /* SoC 控制寄存器 AXI-Lite 接口的读地址。 */,
    output wire [2:0]                   m_ctrl_arprot /* SoC 控制寄存器 AXI-Lite 接口的读访问保护属性。 */,
    output wire                         m_ctrl_arvalid /* SoC 控制寄存器 AXI-Lite 接口的读地址有效。 */,
    input wire                         m_ctrl_arready /* SoC 控制寄存器 AXI-Lite 接口的可接收读地址。 */,
    input wire [31:0]                  m_ctrl_rdata /* SoC 控制寄存器 AXI-Lite 接口的读取数据。 */,
    input wire [1:0]                   m_ctrl_rresp /* SoC 控制寄存器 AXI-Lite 接口的读响应状态。 */,
    input wire                         m_ctrl_rvalid /* SoC 控制寄存器 AXI-Lite 接口的读响应有效。 */,
    output wire                         m_ctrl_rready /* SoC 控制寄存器 AXI-Lite 接口的可接收读响应。 */
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic s0_axi_arready_int;
    assign s0_axi_arready = s0_axi_arready_int;
    logic s0_axi_rvalid_int;
    assign s0_axi_rvalid = s0_axi_rvalid_int;
    logic [31:0] s0_axi_rdata_int;
    assign s0_axi_rdata = s0_axi_rdata_int;
    logic [1:0] s0_axi_rresp_int;
    assign s0_axi_rresp = s0_axi_rresp_int;
    logic s0_axi_rlast_int;
    assign s0_axi_rlast = s0_axi_rlast_int;
    logic s0_axi_awready_int;
    assign s0_axi_awready = s0_axi_awready_int;
    logic s0_axi_wready_int;
    assign s0_axi_wready = s0_axi_wready_int;
    logic s0_axi_bvalid_int;
    assign s0_axi_bvalid = s0_axi_bvalid_int;
    logic [1:0] s0_axi_bresp_int;
    assign s0_axi_bresp = s0_axi_bresp_int;
    logic s1_axi_arready_int;
    assign s1_axi_arready = s1_axi_arready_int;
    logic s1_axi_rvalid_int;
    assign s1_axi_rvalid = s1_axi_rvalid_int;
    logic [DATA_WIDTH-1:0] s1_axi_rdata_int;
    assign s1_axi_rdata = s1_axi_rdata_int;
    logic [1:0] s1_axi_rresp_int;
    assign s1_axi_rresp = s1_axi_rresp_int;
    logic s1_axi_rlast_int;
    assign s1_axi_rlast = s1_axi_rlast_int;
    logic s1_axi_awready_int;
    assign s1_axi_awready = s1_axi_awready_int;
    logic s1_axi_wready_int;
    assign s1_axi_wready = s1_axi_wready_int;
    logic s1_axi_bvalid_int;
    assign s1_axi_bvalid = s1_axi_bvalid_int;
    logic [1:0] s1_axi_bresp_int;
    assign s1_axi_bresp = s1_axi_bresp_int;
    logic m_ram_arvalid_int;
    assign m_ram_arvalid = m_ram_arvalid_int;
    logic [ADDR_WIDTH-1:0] m_ram_araddr_int;
    assign m_ram_araddr = m_ram_araddr_int;
    logic [3:0] m_ram_arcache_int;
    assign m_ram_arcache = m_ram_arcache_int;
    logic [2:0] m_ram_arprot_int;
    assign m_ram_arprot = m_ram_arprot_int;
    logic [1:0] m_ram_arlock_int;
    assign m_ram_arlock = m_ram_arlock_int;
    logic [1:0] m_ram_arburst_int;
    assign m_ram_arburst = m_ram_arburst_int;
    logic [7:0] m_ram_arlen_int;
    assign m_ram_arlen = m_ram_arlen_int;
    logic [2:0] m_ram_arsize_int;
    assign m_ram_arsize = m_ram_arsize_int;
    logic m_ram_rready_int;
    assign m_ram_rready = m_ram_rready_int;
    logic m_ram_awvalid_int;
    assign m_ram_awvalid = m_ram_awvalid_int;
    logic [ADDR_WIDTH-1:0] m_ram_awaddr_int;
    assign m_ram_awaddr = m_ram_awaddr_int;
    logic [3:0] m_ram_awcache_int;
    assign m_ram_awcache = m_ram_awcache_int;
    logic [2:0] m_ram_awprot_int;
    assign m_ram_awprot = m_ram_awprot_int;
    logic [1:0] m_ram_awlock_int;
    assign m_ram_awlock = m_ram_awlock_int;
    logic [1:0] m_ram_awburst_int;
    assign m_ram_awburst = m_ram_awburst_int;
    logic [7:0] m_ram_awlen_int;
    assign m_ram_awlen = m_ram_awlen_int;
    logic [2:0] m_ram_awsize_int;
    assign m_ram_awsize = m_ram_awsize_int;
    logic m_ram_wvalid_int;
    assign m_ram_wvalid = m_ram_wvalid_int;
    logic [DATA_WIDTH-1:0] m_ram_wdata_int;
    assign m_ram_wdata = m_ram_wdata_int;
    logic [DATA_WIDTH/8-1:0] m_ram_wstrb_int;
    assign m_ram_wstrb = m_ram_wstrb_int;
    logic m_ram_wlast_int;
    assign m_ram_wlast = m_ram_wlast_int;
    logic m_ram_bready_int;
    assign m_ram_bready = m_ram_bready_int;


    typedef enum logic [2:0] {
        D_RAM  = 3'd0,
        D_NPU  = 3'd1,
        D_UART = 3'd2,
        D_CTRL = 3'd3,
        D_ERR  = 3'd7
    } dest_e;

    typedef enum logic {
        OWNER_CPU = 1'b0,
        OWNER_NPU = 1'b1
    } owner_e;

    localparam int unsigned CPU_ADDR_LSB = 2;
    localparam int unsigned CPU_ADDR_BITS = (CPU_MEM_DP <= 1) ? 1 : $clog2(CPU_MEM_DP);
    localparam int unsigned CPU_RANGE_BITS = CPU_ADDR_LSB + ((CPU_MEM_DP <= 1) ? 0 : $clog2(CPU_MEM_DP));
    localparam int unsigned RD_OUTS_DEPTH = (READ_OUTSTANDING < 1) ? 1 : READ_OUTSTANDING;
    localparam int unsigned WR_OUTS_DEPTH = (WRITE_OUTSTANDING < 1) ? 1 : WRITE_OUTSTANDING;
    localparam int unsigned RD_OUTS_W = (RD_OUTS_DEPTH < 2) ? 1 : $clog2(RD_OUTS_DEPTH + 1);
    localparam int unsigned WR_OUTS_W = (WR_OUTS_DEPTH < 2) ? 1 : $clog2(WR_OUTS_DEPTH + 1);

    owner_e ram_rd_owner_q;
    owner_e ram_wr_owner_q;
    logic ram_rd_active_q;
    logic ram_wr_active_q;
    logic ram_ar_hold_q;
    owner_e ram_ar_hold_owner_q;
    logic ram_aw_hold_q;
    owner_e ram_aw_hold_owner_q;
    logic [RD_OUTS_W-1:0] ram_rd_outs_q;
    logic [WR_OUTS_W-1:0] ram_wr_outs_q;
    dest_e cpu_rd_dest_q;
    dest_e cpu_wr_dest_q;
    logic cpu_rd_active_q;
    logic cpu_wr_active_q;
    logic err_rvalid_q;
    logic err_bvalid_q;
    logic [ADDR_WIDTH-1:0] cpu_arq_addr_q [2];
    logic [3:0]            cpu_arq_cache_q [2];
    logic [2:0]            cpu_arq_prot_q [2];
    logic [1:0]            cpu_arq_lock_q [2];
    logic [1:0]            cpu_arq_burst_q [2];
    logic [7:0]            cpu_arq_len_q [2];
    logic [2:0]            cpu_arq_size_q [2];
    dest_e                 cpu_arq_dest_q [2];
    logic [4:0]           cpu_arq_dest_flags_q [2];
    logic                  cpu_arq_rd_sel_q;
    logic                  cpu_arq_wr_sel_q;
    logic [1:0]            cpu_arq_count_q;
    logic cpu_arq_valid_q;
    logic ram_read_full_q, ram_write_full_q;

    // PicoRV32 and its instruction cache retain their 32-bit data path.
    // AXI narrow transfers select the corresponding lanes of the shared bus.
    logic [ADDR_WIDTH-1:0] cpu_ram_read_addr_q;
    logic [2:0] cpu_ram_read_size_q;
    logic [1:0] cpu_ram_read_burst_q;
    logic [ADDR_WIDTH-1:0] cpu_ram_write_addr_q;
    logic [2:0] cpu_ram_write_size_q;
    logic [1:0] cpu_ram_write_burst_q;
    wire [ADDR_WIDTH-1:0] cpu_write_beat_addr = (cpu_wr_active_q || !p_cpu_ram_write_overlap) ?
        cpu_ram_write_addr_q : s0_axi_awaddr;
    wire [31:0] cpu_read_lane = (32'(cpu_ram_read_addr_q) & (DATA_WIDTH/8-1)) & ~32'd3;
    wire [31:0] cpu_write_lane = (32'(cpu_write_beat_addr) & (DATA_WIDTH/8-1)) & ~32'd3;

    logic [ADDR_WIDTH-1:0] cpu_read_next_addr;
    logic [ADDR_WIDTH-1:0] cpu_write_next_addr;
    logic [ADDR_WIDTH-1:0] cpu_first_write_next_addr;

    // 当前地址与首拍地址分别准备下一拍地址，握手只选择保存哪个结果。
    soc_axi_step_address #(.p_width(ADDR_WIDTH)) u_read_step (
        .i_addr(cpu_ram_read_addr_q), .i_size(cpu_ram_read_size_q),
        .i_burst(cpu_ram_read_burst_q), .o_addr(cpu_read_next_addr)
    );
    soc_axi_step_address #(.p_width(ADDR_WIDTH)) u_write_step (
        .i_addr(cpu_ram_write_addr_q), .i_size(cpu_ram_write_size_q),
        .i_burst(cpu_ram_write_burst_q), .o_addr(cpu_write_next_addr)
    );
    if (p_cpu_ram_write_overlap) begin : g_first_write_step
        soc_axi_step_address #(.p_width(ADDR_WIDTH)) u_first_write_step (
            .i_addr(s0_axi_awaddr), .i_size(s0_axi_awsize),
            .i_burst(s0_axi_awburst), .o_addr(cpu_first_write_next_addr)
        );
    end else begin : g_registered_write_step
        assign cpu_first_write_next_addr = '0;
    end

`ifdef NPU_SIM_ASSERT
    initial begin
        assert(DATA_WIDTH == 32 || DATA_WIDTH == 64)
            else $fatal(1,"shared AXI data width must be 32 or 64 bits");
    end
`endif

    function automatic dest_e decode_cpu_addr(input logic [ADDR_WIDTH-1:0] addr);
        logic [31:0] offset;
        logic ram_selected;
        begin
            offset = addr[31:0] - CPU_RAM_BASE;
            // 二次幂容量且起点按容量排列时，直接比较地址高位。
            if (CPU_MEM_DP > 0 && (CPU_MEM_DP & (CPU_MEM_DP-1)) == 0 &&
                CPU_RANGE_BITS <= 32 &&
                (CPU_RAM_BASE & (32'(CPU_MEM_DP)*32'd4-32'd1)) == 32'd0) begin
                ram_selected = ((addr[31:0] ^ CPU_RAM_BASE) >>
                    CPU_RANGE_BITS) == 32'd0;
            end else begin
                ram_selected = ((CPU_RAM_BASE == 32'h0) || (addr[31:0] >= CPU_RAM_BASE)) &&
                    (32'(offset[31:CPU_ADDR_LSB]) < 32'(CPU_MEM_DP));
            end
            if (ram_selected) begin
                decode_cpu_addr = D_RAM;
            end else if (addr[31:28] == NPU_AXIL_BASE[31:28]) begin
                decode_cpu_addr = D_NPU;
            end else if (addr[31:12] == UART_BASE[31:12]) begin
                decode_cpu_addr = D_UART;
            end else if (addr[31:28] == SOC_CTRL_BASE[31:28]) begin
                decode_cpu_addr = D_CTRL;
            end else begin
                decode_cpu_addr = D_ERR;
            end
        end
    endfunction

    // 各目标保留独立选择位，写入资格直接使用地址窗口的比较结果。
    function automatic logic [4:0] decode_cpu_flags(input logic [ADDR_WIDTH-1:0] addr);
        logic [31:0] offset;
        logic ram_selected;
        begin
            offset = addr[31:0] - CPU_RAM_BASE;
            // 二次幂容量且起点按容量排列时，直接比较地址高位。
            if (CPU_MEM_DP > 0 && (CPU_MEM_DP & (CPU_MEM_DP-1)) == 0 &&
                CPU_RANGE_BITS <= 32 &&
                (CPU_RAM_BASE & (32'(CPU_MEM_DP)*32'd4-32'd1)) == 32'd0) begin
                ram_selected = ((addr[31:0] ^ CPU_RAM_BASE) >>
                    CPU_RANGE_BITS) == 32'd0;
            end else begin
                ram_selected = ((CPU_RAM_BASE == 32'h0) || (addr[31:0] >= CPU_RAM_BASE)) &&
                    (32'(offset[31:CPU_ADDR_LSB]) < 32'(CPU_MEM_DP));
            end
            if (ram_selected) begin
                decode_cpu_flags = 5'b00001;
            end else if (addr[31:28] == NPU_AXIL_BASE[31:28]) begin
                decode_cpu_flags = 5'b00010;
            end else if (addr[31:12] == UART_BASE[31:12]) begin
                decode_cpu_flags = 5'b00100;
            end else if (addr[31:28] == SOC_CTRL_BASE[31:28]) begin
                decode_cpu_flags = 5'b01000;
            end else begin
                decode_cpu_flags = 5'b10000;
            end
        end
    endfunction

    wire [31:0] s0_awaddr32 = s0_axi_awaddr[31:0];
    dest_e cpu_ar_dest;
    dest_e cpu_aw_dest;
    dest_e cpu_w_dest;
    (* keep = 1 *) logic [4:0] cpu_aw_dest_flags;
    logic [4:0] cpu_wr_dest_flags, cpu_w_dest_flags;
    assign cpu_aw_dest_flags = p_cpu_aw_predecoded ? i_cpu_aw_dest_flags : decode_cpu_flags(s0_axi_awaddr);
    assign cpu_wr_dest_flags = {cpu_wr_dest_q == D_ERR, cpu_wr_dest_q == D_CTRL,
        cpu_wr_dest_q == D_UART, cpu_wr_dest_q == D_NPU, cpu_wr_dest_q == D_RAM};
`ifdef SYNTHESIS
    assign cpu_w_dest_flags = cpu_wr_active_q ? cpu_wr_dest_flags : cpu_aw_dest_flags;
`else
    // 四态仿真在保存目标与新地址之间按完整编码合并，再生成各目标资格。
    assign cpu_w_dest_flags = {cpu_w_dest == D_ERR, cpu_w_dest == D_CTRL,
        cpu_w_dest == D_UART, cpu_w_dest == D_NPU, cpu_w_dest == D_RAM};
`endif


    always_comb begin
        cpu_ar_dest = decode_cpu_addr(s0_axi_araddr);
        cpu_aw_dest = decode_cpu_addr(s0_axi_awaddr);
        if (p_cpu_aw_predecoded) begin
            cpu_aw_dest = D_ERR;
            case (1'b1)
                cpu_aw_dest_flags[0]: cpu_aw_dest = D_RAM;
                cpu_aw_dest_flags[1]: cpu_aw_dest = D_NPU;
                cpu_aw_dest_flags[2]: cpu_aw_dest = D_UART;
                cpu_aw_dest_flags[3]: cpu_aw_dest = D_CTRL;
                default: begin end
            endcase
        end
        cpu_w_dest  = cpu_wr_active_q ? cpu_wr_dest_q : cpu_aw_dest;
    end

    wire cpu_block_new_req = npu_bus_lock;
    wire cpu_arq_full  = cpu_arq_count_q == 2'd2;
    wire cpu_arq_valid = cpu_arq_valid_q;
    wire cpu_arq_push  = s0_axi_arvalid && s0_axi_arready_int;
    wire [ADDR_WIDTH-1:0] cpu_arq_addr = cpu_arq_rd_sel_q ? cpu_arq_addr_q[1] :
                                                             cpu_arq_addr_q[0];
    wire [3:0] cpu_arq_cache = cpu_arq_rd_sel_q ? cpu_arq_cache_q[1] :
                                                   cpu_arq_cache_q[0];
    wire [2:0] cpu_arq_prot = cpu_arq_rd_sel_q ? cpu_arq_prot_q[1] :
                                                  cpu_arq_prot_q[0];
    wire [1:0] cpu_arq_lock = cpu_arq_rd_sel_q ? cpu_arq_lock_q[1] :
                                                  cpu_arq_lock_q[0];
    wire [1:0] cpu_arq_burst = cpu_arq_rd_sel_q ? cpu_arq_burst_q[1] :
                                                   cpu_arq_burst_q[0];
    wire [7:0] cpu_arq_len = cpu_arq_rd_sel_q ? cpu_arq_len_q[1] :
                                                cpu_arq_len_q[0];
    wire [2:0] cpu_arq_size = cpu_arq_rd_sel_q ? cpu_arq_size_q[1] :
                                                  cpu_arq_size_q[0];
    dest_e cpu_arq_dest;
    assign cpu_arq_dest = cpu_arq_rd_sel_q ? cpu_arq_dest_q[1] :
                                             cpu_arq_dest_q[0];
    wire [4:0] cpu_arq_dest_flags = cpu_arq_rd_sel_q ? cpu_arq_dest_flags_q[1] :
                                                                  cpu_arq_dest_flags_q[0];
    wire [31:0] cpu_arq_addr32 = cpu_arq_addr[31:0];

    wire cpu_r_last_hs = s0_axi_rvalid_int && s0_axi_rready && s0_axi_rlast_int;
    wire cpu_rd_issue_avail = !cpu_rd_active_q || (p_cpu_read_overlap && cpu_r_last_hs);
    wire cpu_issue_ar_allowed = !cpu_block_new_req ||
                                (ram_ar_hold_q && (ram_ar_hold_owner_q == OWNER_CPU));
    wire cpu_ram_ar_req = cpu_issue_ar_allowed && cpu_arq_valid && cpu_rd_issue_avail &&
                          cpu_arq_dest_flags[0];
    wire cpu_npu_ar_req = cpu_issue_ar_allowed && cpu_arq_valid && cpu_rd_issue_avail &&
                          cpu_arq_dest_flags[1];
    wire cpu_uart_ar_req = cpu_issue_ar_allowed && cpu_arq_valid && cpu_rd_issue_avail &&
                           cpu_arq_dest_flags[2];
    wire cpu_ctrl_ar_req = cpu_issue_ar_allowed && cpu_arq_valid && cpu_rd_issue_avail &&
                           cpu_arq_dest_flags[3];
    wire cpu_err_ar_req = cpu_issue_ar_allowed && cpu_arq_valid && cpu_rd_issue_avail &&
                          cpu_arq_dest_flags[4] &&
                          !err_rvalid_q;
    wire npu_ram_ar_req = s1_axi_arvalid;
    wire cpu_issue_aw_allowed = !cpu_block_new_req;
    wire cpu_issue_w_allowed = !cpu_block_new_req || cpu_wr_active_q;
    wire cpu_ram_aw_req = cpu_issue_aw_allowed && s0_axi_awvalid &&
                          (p_cpu_ram_write_overlap || !cpu_wr_active_q) &&
                          (cpu_aw_dest_flags[0]);
    wire npu_ram_aw_req = s1_axi_awvalid;

    wire ram_wr_owner_aw_valid = ram_wr_owner_q == OWNER_NPU ? npu_ram_aw_req :
                                                              cpu_ram_aw_req;
    wire ram_wr_other_waiting = ram_wr_active_q &&
                                (ram_wr_owner_q == OWNER_NPU ? cpu_ram_aw_req :
                                                               npu_ram_aw_req);
    wire ram_rd_select_cpu = !ram_rd_active_q &&
                             (ram_ar_hold_q ? (ram_ar_hold_owner_q == OWNER_CPU) :
                              (cpu_ram_ar_req &&
                               (!npu_ram_ar_req || (!npu_priority && (ram_rd_owner_q == OWNER_NPU)))));
    wire ram_rd_select_npu = !ram_rd_active_q &&
                             (ram_ar_hold_q ? (ram_ar_hold_owner_q == OWNER_NPU) :
                              (npu_ram_ar_req &&
                               (!cpu_ram_ar_req || npu_priority || (ram_rd_owner_q == OWNER_CPU))));
    wire ram_wr_select_cpu = !ram_wr_active_q &&
                             ((ram_aw_hold_q && !cpu_block_new_req) ? (ram_aw_hold_owner_q == OWNER_CPU) :
                              (cpu_ram_aw_req &&
                               (!npu_ram_aw_req || (!npu_priority && (ram_wr_owner_q == OWNER_NPU)))));
    wire ram_wr_select_npu = !ram_wr_active_q &&
                             ((ram_aw_hold_q && !cpu_block_new_req) ? (ram_aw_hold_owner_q == OWNER_NPU) :
                              (npu_ram_aw_req &&
                               (!cpu_ram_aw_req || npu_priority || (ram_wr_owner_q == OWNER_CPU))));

    wire ram_ar_from_npu = ram_rd_active_q ? (ram_rd_owner_q == OWNER_NPU) : ram_rd_select_npu;
    wire ram_ar_from_cpu = ram_rd_active_q ? (ram_rd_owner_q == OWNER_CPU) : ram_rd_select_cpu;
    wire ram_aw_from_npu = ram_wr_active_q ? (ram_wr_owner_q == OWNER_NPU) : ram_wr_select_npu;
    wire ram_aw_from_cpu = ram_wr_active_q ? (ram_wr_owner_q == OWNER_CPU) : ram_wr_select_cpu;
    wire ram_w_from_npu = (ram_wr_active_q && (ram_wr_owner_q == OWNER_NPU)) ||
                          (!ram_wr_active_q && ram_wr_select_npu);
    wire ram_w_from_cpu = (ram_wr_active_q && (ram_wr_owner_q == OWNER_CPU)) ||
                          (!ram_wr_active_q && ram_wr_select_cpu);
    logic cpu_mmio_last_valid;
    logic ram_rd_start_valid;
    wire cpu_ram_pending = cpu_issue_ar_allowed && cpu_arq_valid &&
        cpu_arq_dest_flags[0];
    wire cpu_ram_new_owner_req = cpu_ram_pending &&
        (!cpu_rd_active_q || (p_cpu_read_overlap && cpu_rd_active_q &&
                             s0_axi_rready && cpu_mmio_last_valid));
    wire ram_rd_start_cpu = ram_ar_hold_q ? (ram_ar_hold_owner_q == OWNER_CPU) :
        (cpu_ram_new_owner_req &&
         (!npu_ram_ar_req || (!npu_priority && (ram_rd_owner_q == OWNER_NPU))));
    wire ram_rd_start_npu = ram_ar_hold_q ? (ram_ar_hold_owner_q == OWNER_NPU) :
        (npu_ram_ar_req &&
         (!cpu_ram_new_owner_req || npu_priority || (ram_rd_owner_q == OWNER_CPU)));
    wire ram_rd_start_accept = ram_rd_start_valid && m_ram_arready;

    // 空闲仲裁和 NPU 持有期间，CPU 完成事件来自独立外设返回通道。
    always_comb begin
        cpu_mmio_last_valid = 1'b0;
        case (cpu_rd_dest_q)
            D_NPU: cpu_mmio_last_valid = m_npu_rvalid;
            D_UART: cpu_mmio_last_valid = m_uart_rvalid;
            D_CTRL: cpu_mmio_last_valid = m_ctrl_rvalid;
            D_ERR: cpu_mmio_last_valid = err_rvalid_q;
            default: begin end
        endcase
        ram_rd_start_valid = 1'b0;
        if (ram_rd_start_npu) begin
            ram_rd_start_valid = npu_ram_ar_req &&
                !ram_read_full_q;
        end else if (ram_rd_start_cpu) begin
            ram_rd_start_valid = cpu_ram_new_owner_req &&
                !ram_read_full_q;
        end
    end

    // 最后一笔响应已接收时，按当前所有者直接判断是否让出读通道。
    // CPU 在 NPU 等待时停止续发，NPU 则在当前周期未接收新地址时让出。
    wire ram_rd_owner_release = ram_rd_owner_q == OWNER_NPU ?
        (!npu_ram_ar_req || (cpu_ram_new_owner_req && !m_ram_arready)) :
        (!cpu_ram_pending || npu_ram_ar_req);
    // 最后一笔写响应接收时，直接按当前所有者的请求决定是否让出通道。
    wire ram_wr_owner_release = ram_wr_owner_q == OWNER_NPU ?
        (!npu_ram_aw_req || (cpu_ram_aw_req && !m_ram_awready)) :
        (!cpu_ram_aw_req || npu_ram_aw_req);
    wire ram_rd_yield = ram_rd_active_q && (ram_rd_owner_q == OWNER_CPU) && npu_ram_ar_req;
    wire ram_wr_yield = ram_wr_active_q && (ram_wr_owner_q == OWNER_CPU) && npu_ram_aw_req;

    wire ram_ar_hs = m_ram_arvalid_int && m_ram_arready;
    wire ram_r_last_hs = m_ram_rvalid && m_ram_rready_int && m_ram_rlast;
    wire ram_aw_hs = m_ram_awvalid_int && m_ram_awready;
    wire ram_b_hs = m_ram_bvalid && m_ram_bready_int;
    wire ram_rd_slot_avail = !ram_read_full_q || ram_r_last_hs;
    wire ram_wr_slot_avail = !ram_write_full_q || ram_b_hs;
    wire cpu_ram_ar_hs = ram_ar_hs && ram_ar_from_cpu;
    wire cpu_npu_ar_hs = cpu_npu_ar_req && m_npu_arready;
    wire cpu_uart_ar_hs = cpu_uart_ar_req && m_uart_arready;
    wire cpu_ctrl_ar_hs = cpu_ctrl_ar_req && m_ctrl_arready;
    wire cpu_err_ar_hs = cpu_err_ar_req;
    wire cpu_ar_hs = cpu_ram_ar_hs || cpu_npu_ar_hs || cpu_uart_ar_hs ||
                     cpu_ctrl_ar_hs || cpu_err_ar_hs;
    wire cpu_arq_pop = cpu_ar_hs;
    logic cpu_w_ready_four_state;
    logic cpu_w_ready_parallel;

    // 外设选择分别与对应接收信号组合，最后统一归并各目标的接收条件。
    if (p_cpu_ram_write_overlap) begin : g_parallel_overlap_ready
        logic mmio_ready, mmio_selected, ram_ready;
        assign mmio_ready =
            (cpu_w_dest_flags[1] && m_npu_wready) ||
            (cpu_w_dest_flags[2] && m_uart_wready) ||
            (cpu_w_dest_flags[3] && m_ctrl_wready) ||
            (cpu_w_dest_flags[4] && !err_bvalid_q);
        assign mmio_selected = cpu_issue_w_allowed && (|cpu_w_dest_flags[4:1]);
        assign ram_ready = !ram_w_from_npu && ram_w_from_cpu && m_ram_wready;
        assign cpu_w_ready_parallel =
            (cpu_issue_w_allowed && mmio_ready) || (!mmio_selected && ram_ready);
    end else begin : g_parallel_saved_ready
        logic saved_mmio_ready, incoming_mmio_ready;
        logic saved_ready, incoming_ready;
        assign saved_mmio_ready =
            (cpu_wr_dest_flags[1] && m_npu_wready) ||
            (cpu_wr_dest_flags[2] && m_uart_wready) ||
            (cpu_wr_dest_flags[3] && m_ctrl_wready) ||
            (cpu_wr_dest_flags[4] && !err_bvalid_q);
        assign incoming_mmio_ready =
            (cpu_aw_dest_flags[1] && m_npu_wready) ||
            (cpu_aw_dest_flags[2] && m_uart_wready) ||
            (cpu_aw_dest_flags[3] && m_ctrl_wready) ||
            (cpu_aw_dest_flags[4] && !err_bvalid_q);
        assign saved_ready = saved_mmio_ready ||
            (!(|cpu_wr_dest_flags[4:1]) && ram_wr_active_q &&
             (ram_wr_owner_q == OWNER_CPU) && m_ram_wready);
        assign incoming_ready = !cpu_block_new_req && incoming_mmio_ready;
        // 当前写地址与已保存写目标分别完成接收条件，事务状态仅控制最终选择。
        assign cpu_w_ready_parallel = cpu_wr_active_q ? saved_ready : incoming_ready;
    end
    always_comb begin
        case (^{cpu_wr_active_q, cpu_wr_dest_q, ram_wr_active_q, ram_wr_owner_q,
                npu_bus_lock, npu_priority, ram_aw_hold_q, ram_aw_hold_owner_q,
                s0_axi_awvalid, s1_axi_awvalid, cpu_aw_dest_flags,
                m_ram_wready, m_npu_wready, m_uart_wready, m_ctrl_wready, err_bvalid_q})
            1'b0, 1'b1: s0_axi_wready_int = cpu_w_ready_parallel;
            default: s0_axi_wready_int = cpu_w_ready_four_state;
        endcase
    end

    wire cpu_aw_hs = s0_axi_awvalid && s0_axi_awready_int;
    wire cpu_w_hs = s0_axi_wvalid && s0_axi_wready_int;
    wire cpu_b_hs = s0_axi_bvalid_int && s0_axi_bready;
    logic cpu_err_write_hs;
    // 错误地址同时接收地址与数据，直接使用本地响应容量计算接收条件。
    assign cpu_err_write_hs = cpu_issue_aw_allowed && s0_axi_awvalid &&
        s0_axi_wvalid && !err_bvalid_q && (cpu_aw_dest_flags[4]) &&
        (!cpu_wr_active_q || (cpu_wr_dest_q == D_ERR));

    always_comb begin
        s0_axi_arready_int = !cpu_block_new_req && !cpu_arq_full;
        s1_axi_arready_int = 1'b0;
        s0_axi_rvalid_int  = 1'b0;
        s0_axi_rdata_int   = '0;
        s0_axi_rresp_int   = 2'b00;
        s0_axi_rlast_int   = 1'b0;
        s1_axi_rvalid_int  = 1'b0;
        s1_axi_rdata_int   = '0;
        s1_axi_rresp_int   = 2'b00;
        s1_axi_rlast_int   = 1'b0;
        m_ram_arvalid_int  = 1'b0;
        m_ram_araddr_int   = '0;
        m_ram_arcache_int  = 4'b0;
        m_ram_arprot_int   = 3'b0;
        m_ram_arlock_int   = 2'b0;
        m_ram_arburst_int  = 2'b01;
        m_ram_arlen_int    = 8'd0;
        m_ram_arsize_int   = 3'd2;
        m_ram_rready_int   = 1'b0;

        if (ram_ar_from_npu) begin
            m_ram_arvalid_int = npu_ram_ar_req && ram_rd_slot_avail && !ram_rd_yield;
            m_ram_araddr_int  = s1_axi_araddr;
            m_ram_arcache_int = s1_axi_arcache;
            m_ram_arprot_int  = s1_axi_arprot;
            m_ram_arlock_int  = s1_axi_arlock;
            m_ram_arburst_int = s1_axi_arburst;
            m_ram_arlen_int   = s1_axi_arlen;
            m_ram_arsize_int  = s1_axi_arsize;
            s1_axi_arready_int = m_ram_arready && ram_rd_slot_avail && !ram_rd_yield;
        end else if (ram_ar_from_cpu) begin
            m_ram_arvalid_int = cpu_ram_ar_req && ram_rd_slot_avail && !ram_rd_yield;
            m_ram_araddr_int  = cpu_arq_addr;
            m_ram_arcache_int = cpu_arq_cache;
            m_ram_arprot_int  = cpu_arq_prot;
            m_ram_arlock_int  = cpu_arq_lock;
            m_ram_arburst_int = cpu_arq_burst;
            m_ram_arlen_int   = cpu_arq_len;
            m_ram_arsize_int  = cpu_arq_size;
        end

        if (ram_rd_active_q && (ram_rd_owner_q == OWNER_NPU)) begin
            s1_axi_rvalid_int = m_ram_rvalid;
            s1_axi_rdata_int  = m_ram_rdata;
            s1_axi_rresp_int  = m_ram_rresp;
            s1_axi_rlast_int  = m_ram_rlast;
            m_ram_rready_int  = s1_axi_rready;
        end else if (ram_rd_active_q && (ram_rd_owner_q == OWNER_CPU) &&
                     (cpu_rd_dest_q == D_RAM)) begin
            s0_axi_rvalid_int = m_ram_rvalid;
            s0_axi_rdata_int  = 32'(m_ram_rdata >> (8*cpu_read_lane));
            s0_axi_rresp_int  = m_ram_rresp;
            s0_axi_rlast_int  = m_ram_rlast;
            m_ram_rready_int  = s0_axi_rready;
        end

        if (cpu_rd_active_q) begin
            unique case (cpu_rd_dest_q)
                D_NPU: begin
                    s0_axi_rvalid_int = m_npu_rvalid;
                    s0_axi_rdata_int  = m_npu_rdata;
                    s0_axi_rresp_int  = m_npu_rresp;
                    s0_axi_rlast_int  = 1'b1;
                end
                D_UART: begin
                    s0_axi_rvalid_int = m_uart_rvalid;
                    s0_axi_rdata_int  = m_uart_rdata;
                    s0_axi_rresp_int  = m_uart_rresp;
                    s0_axi_rlast_int  = 1'b1;
                end
                D_CTRL: begin
                    s0_axi_rvalid_int = m_ctrl_rvalid;
                    s0_axi_rdata_int  = m_ctrl_rdata;
                    s0_axi_rresp_int  = m_ctrl_rresp;
                    s0_axi_rlast_int  = 1'b1;
                end
                D_ERR: begin
                    s0_axi_rvalid_int = err_rvalid_q;
                    s0_axi_rdata_int  = 32'hDEAD_BEEF;
                    s0_axi_rresp_int  = 2'b11;
                    s0_axi_rlast_int  = 1'b1;
                end
                default: begin
                end
            endcase
        end
    end

    always_comb begin
        s0_axi_awready_int = 1'b0;
        cpu_w_ready_four_state  = 1'b0;
        s0_axi_bvalid_int  = 1'b0;
        s0_axi_bresp_int   = 2'b00;
        s1_axi_awready_int = 1'b0;
        s1_axi_wready_int  = 1'b0;
        s1_axi_bvalid_int  = 1'b0;
        s1_axi_bresp_int   = 2'b00;
        m_ram_awvalid_int  = 1'b0;
        m_ram_awaddr_int   = '0;
        m_ram_awcache_int  = 4'b0;
        m_ram_awprot_int   = 3'b0;
        m_ram_awlock_int   = 2'b0;
        m_ram_awburst_int  = 2'b01;
        m_ram_awlen_int    = 8'd0;
        m_ram_awsize_int   = 3'd2;
        m_ram_wvalid_int   = 1'b0;
        m_ram_wdata_int    = '0;
        m_ram_wstrb_int    = '0;
        m_ram_wlast_int    = 1'b0;
        m_ram_bready_int   = 1'b0;

        if (ram_aw_from_npu) begin
            m_ram_awvalid_int = npu_ram_aw_req && ram_wr_slot_avail && !ram_wr_yield;
            m_ram_awaddr_int  = s1_axi_awaddr;
            m_ram_awcache_int = s1_axi_awcache;
            m_ram_awprot_int  = s1_axi_awprot;
            m_ram_awlock_int  = s1_axi_awlock;
            m_ram_awburst_int = s1_axi_awburst;
            m_ram_awlen_int   = s1_axi_awlen;
            m_ram_awsize_int  = s1_axi_awsize;
            s1_axi_awready_int = m_ram_awready && ram_wr_slot_avail && !ram_wr_yield;
        end else if (ram_aw_from_cpu) begin
            m_ram_awvalid_int = cpu_ram_aw_req && ram_wr_slot_avail && !ram_wr_yield;
            m_ram_awaddr_int  = s0_axi_awaddr;
            m_ram_awcache_int = s0_axi_awcache;
            m_ram_awprot_int  = s0_axi_awprot;
            m_ram_awlock_int  = s0_axi_awlock;
            m_ram_awburst_int = s0_axi_awburst;
            m_ram_awlen_int   = s0_axi_awlen;
            m_ram_awsize_int  = s0_axi_awsize;
            s0_axi_awready_int = cpu_ram_aw_req && m_ram_awready &&
                              ram_wr_slot_avail && !ram_wr_yield;
        end

        if (ram_w_from_npu) begin
            m_ram_wvalid_int = s1_axi_wvalid;
            m_ram_wdata_int  = s1_axi_wdata;
            m_ram_wstrb_int  = s1_axi_wstrb;
            m_ram_wlast_int  = s1_axi_wlast;
            s1_axi_wready_int = m_ram_wready;
        end else if (ram_w_from_cpu && (p_cpu_ram_write_overlap || cpu_wr_active_q)) begin
            m_ram_wvalid_int = s0_axi_wvalid && (cpu_w_dest_flags[0]);
            m_ram_wdata_int  = DATA_WIDTH'(s0_axi_wdata) << (8*cpu_write_lane);
            m_ram_wstrb_int  = (DATA_WIDTH/8)'(s0_axi_wstrb) << cpu_write_lane;
            m_ram_wlast_int  = s0_axi_wlast;
            cpu_w_ready_four_state = m_ram_wready;
        end

        if (ram_wr_active_q && (ram_wr_owner_q == OWNER_NPU)) begin
            s1_axi_bvalid_int = m_ram_bvalid;
            s1_axi_bresp_int  = m_ram_bresp;
            m_ram_bready_int  = s1_axi_bready;
        end else if (ram_wr_active_q && (ram_wr_owner_q == OWNER_CPU) &&
                     (cpu_wr_dest_q == D_RAM)) begin
            s0_axi_bvalid_int = m_ram_bvalid;
            s0_axi_bresp_int  = m_ram_bresp;
            m_ram_bready_int  = s0_axi_bready;
        end

        if (cpu_issue_aw_allowed) begin
            if (cpu_aw_dest_flags[1]) s0_axi_awready_int = m_npu_awready;
            else if (cpu_aw_dest_flags[2]) s0_axi_awready_int = m_uart_awready;
            else if (cpu_aw_dest_flags[3]) s0_axi_awready_int = m_ctrl_awready;
            else if (cpu_aw_dest_flags[4]) s0_axi_awready_int = !err_bvalid_q;
        end

        if (cpu_issue_w_allowed) begin
            unique case (1'b1)
                cpu_w_dest_flags[1]:  cpu_w_ready_four_state = m_npu_wready;
                cpu_w_dest_flags[2]: cpu_w_ready_four_state = m_uart_wready;
                cpu_w_dest_flags[3]: cpu_w_ready_four_state = m_ctrl_wready;
                cpu_w_dest_flags[4]:  cpu_w_ready_four_state = !err_bvalid_q;
                default: begin
                end
            endcase
        end

        if (cpu_wr_active_q) begin
            unique case (cpu_wr_dest_q)
                D_NPU: begin
                    s0_axi_bvalid_int = m_npu_bvalid;
                    s0_axi_bresp_int  = m_npu_bresp;
                end
                D_UART: begin
                    s0_axi_bvalid_int = m_uart_bvalid;
                    s0_axi_bresp_int  = m_uart_bresp;
                end
                D_CTRL: begin
                    s0_axi_bvalid_int = m_ctrl_bvalid;
                    s0_axi_bresp_int  = m_ctrl_bresp;
                end
                D_ERR: begin
                    s0_axi_bvalid_int = err_bvalid_q;
                    s0_axi_bresp_int  = 2'b11;
                end
                default: begin
                end
            endcase
        end
    end

    assign m_npu_awaddr  = s0_awaddr32[15:0];
    assign m_npu_awprot  = s0_axi_awprot;
    assign m_npu_awvalid = cpu_issue_aw_allowed && s0_axi_awvalid && (cpu_aw_dest_flags[1]);
    assign m_npu_wdata   = s0_axi_wdata[31:0];
    assign m_npu_wstrb   = s0_axi_wstrb[3:0];
    assign m_npu_wvalid  = cpu_issue_w_allowed && s0_axi_wvalid && (cpu_w_dest_flags[1]);
    assign m_npu_bready  = s0_axi_bready && cpu_wr_active_q && (cpu_wr_dest_q == D_NPU);
    assign m_npu_araddr  = cpu_arq_addr32[15:0];
    assign m_npu_arprot  = cpu_arq_prot;
    assign m_npu_arvalid = cpu_npu_ar_req;
    assign m_npu_rready  = s0_axi_rready && cpu_rd_active_q && (cpu_rd_dest_q == D_NPU);

    assign m_uart_awaddr  = s0_awaddr32;
    assign m_uart_awprot  = s0_axi_awprot;
    assign m_uart_awvalid = cpu_issue_aw_allowed && s0_axi_awvalid && (cpu_aw_dest_flags[2]);
    assign m_uart_wdata   = s0_axi_wdata[31:0];
    assign m_uart_wstrb   = s0_axi_wstrb[3:0];
    assign m_uart_wvalid  = cpu_issue_w_allowed && s0_axi_wvalid && (cpu_w_dest_flags[2]);
    assign m_uart_bready  = s0_axi_bready && cpu_wr_active_q && (cpu_wr_dest_q == D_UART);
    assign m_uart_araddr  = cpu_arq_addr32;
    assign m_uart_arprot  = cpu_arq_prot;
    assign m_uart_arvalid = cpu_uart_ar_req;
    assign m_uart_rready  = s0_axi_rready && cpu_rd_active_q && (cpu_rd_dest_q == D_UART);

    assign m_ctrl_awaddr  = s0_awaddr32;
    assign m_ctrl_awprot  = s0_axi_awprot;
    assign m_ctrl_awvalid = cpu_issue_aw_allowed && s0_axi_awvalid && (cpu_aw_dest_flags[3]);
    assign m_ctrl_wdata   = s0_axi_wdata[31:0];
    assign m_ctrl_wstrb   = s0_axi_wstrb[3:0];
    assign m_ctrl_wvalid  = cpu_issue_w_allowed && s0_axi_wvalid && (cpu_w_dest_flags[3]);
    assign m_ctrl_bready  = s0_axi_bready && cpu_wr_active_q && (cpu_wr_dest_q == D_CTRL);
    assign m_ctrl_araddr  = cpu_arq_addr32;
    assign m_ctrl_arprot  = cpu_arq_prot;
    assign m_ctrl_arvalid = cpu_ctrl_ar_req;
    assign m_ctrl_rready  = s0_axi_rready && cpu_rd_active_q && (cpu_rd_dest_q == D_CTRL);



    // 容量标志随计数更新，仲裁直接读取标志；加减回绕仍按原计数宽度处理。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cpu_arq_valid_q <= 1'b0;
            ram_read_full_q <= 1'b0;
            ram_write_full_q <= 1'b0;
            for (int entry = 0; entry < 2; entry++) cpu_arq_dest_flags_q[entry] <= 5'b10000;
        end else begin
            // 地址进入队列时保存目的端口译码，发送时只选择队首标志。
            if (cpu_arq_push) begin
                cpu_arq_dest_flags_q[cpu_arq_wr_sel_q] <= {
                    cpu_ar_dest == D_ERR, cpu_ar_dest == D_CTRL, cpu_ar_dest == D_UART,
                    cpu_ar_dest == D_NPU, cpu_ar_dest == D_RAM};
            end
            case ({cpu_arq_push, cpu_arq_pop})
                2'b10: cpu_arq_valid_q <= cpu_arq_count_q != 2'd3;
                2'b01: cpu_arq_valid_q <= cpu_arq_count_q != 2'd1;
                default: begin end
            endcase
            case ({ram_ar_hs, ram_r_last_hs})
                2'b10: ram_read_full_q <= ram_rd_outs_q == RD_OUTS_W'(RD_OUTS_DEPTH-1);
                2'b01: ram_read_full_q <= ram_rd_outs_q == RD_OUTS_W'(RD_OUTS_DEPTH+1);
                default: begin end
            endcase
            case ({ram_aw_hs, ram_b_hs})
                2'b10: ram_write_full_q <= ram_wr_outs_q == WR_OUTS_W'(WR_OUTS_DEPTH-1);
                2'b01: ram_write_full_q <= ram_wr_outs_q == WR_OUTS_W'(WR_OUTS_DEPTH+1);
                default: begin end
            endcase
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ram_rd_active_q     <= 1'b0;
            ram_rd_owner_q      <= OWNER_CPU;
            ram_rd_outs_q       <= '0;
            ram_wr_active_q     <= 1'b0;
            ram_wr_owner_q      <= OWNER_CPU;
            ram_wr_outs_q       <= '0;
            ram_ar_hold_q       <= 1'b0;
            ram_ar_hold_owner_q <= OWNER_CPU;
            ram_aw_hold_q       <= 1'b0;
            ram_aw_hold_owner_q <= OWNER_CPU;
            cpu_rd_dest_q   <= D_ERR;
            cpu_wr_dest_q   <= D_ERR;
            cpu_rd_active_q <= 1'b0;
            cpu_wr_active_q <= 1'b0;
            err_rvalid_q    <= 1'b0;
            err_bvalid_q    <= 1'b0;
            cpu_arq_rd_sel_q <= 1'b0;
            cpu_arq_wr_sel_q <= 1'b0;
            cpu_arq_count_q  <= 2'd0;
            cpu_ram_read_addr_q <= '0;
            cpu_ram_read_size_q <= 3'd2;
            cpu_ram_read_burst_q <= 2'b01;
            cpu_ram_write_addr_q <= '0;
            cpu_ram_write_size_q <= 3'd2;
            cpu_ram_write_burst_q <= 2'b01;
            for (int i = 0; i < 2; i++) begin
                cpu_arq_addr_q[i]  <= '0;
                cpu_arq_cache_q[i] <= '0;
                cpu_arq_prot_q[i]  <= '0;
                cpu_arq_lock_q[i]  <= '0;
                cpu_arq_burst_q[i] <= '0;
                cpu_arq_len_q[i]   <= '0;
                cpu_arq_size_q[i]  <= '0;
                cpu_arq_dest_q[i]  <= D_ERR;
            end
        end else begin
            if (cpu_ram_ar_hs) begin
                cpu_ram_read_addr_q <= cpu_arq_addr;
                cpu_ram_read_size_q <= cpu_arq_size;
                cpu_ram_read_burst_q <= cpu_arq_burst;
            end else if (s0_axi_rvalid_int && s0_axi_rready && cpu_rd_dest_q == D_RAM) begin
                cpu_ram_read_addr_q <= cpu_read_next_addr;
            end
            if (cpu_aw_hs && cpu_aw_dest_flags[0]) begin
                cpu_ram_write_addr_q <= (p_cpu_ram_write_overlap && cpu_w_hs) ?
                    cpu_first_write_next_addr : s0_axi_awaddr;
                cpu_ram_write_size_q <= s0_axi_awsize;
                cpu_ram_write_burst_q <= s0_axi_awburst;
            end else if (cpu_w_hs && cpu_w_dest_flags[0]) begin
                cpu_ram_write_addr_q <= cpu_write_next_addr;
            end
            if (cpu_arq_push) begin
                cpu_arq_addr_q[cpu_arq_wr_sel_q]  <= s0_axi_araddr;
                cpu_arq_cache_q[cpu_arq_wr_sel_q] <= s0_axi_arcache;
                cpu_arq_prot_q[cpu_arq_wr_sel_q]  <= s0_axi_arprot;
                cpu_arq_lock_q[cpu_arq_wr_sel_q]  <= s0_axi_arlock;
                cpu_arq_burst_q[cpu_arq_wr_sel_q] <= s0_axi_arburst;
                cpu_arq_len_q[cpu_arq_wr_sel_q]   <= s0_axi_arlen;
                cpu_arq_size_q[cpu_arq_wr_sel_q]  <= s0_axi_arsize;
                cpu_arq_dest_q[cpu_arq_wr_sel_q]  <= cpu_ar_dest;
                cpu_arq_wr_sel_q <= ~cpu_arq_wr_sel_q;
            end
            if (cpu_arq_pop) begin
                cpu_arq_rd_sel_q <= ~cpu_arq_rd_sel_q;
            end
            unique case ({cpu_arq_push, cpu_arq_pop})
                2'b10: cpu_arq_count_q <= cpu_arq_count_q + 2'd1;
                2'b01: cpu_arq_count_q <= cpu_arq_count_q - 2'd1;
                default: cpu_arq_count_q <= cpu_arq_count_q;
            endcase

            if (ram_ar_hs || ram_rd_active_q) begin
                ram_ar_hold_q <= 1'b0;
            end else if (m_ram_arvalid_int && !m_ram_arready) begin
                ram_ar_hold_q       <= 1'b1;
                ram_ar_hold_owner_q <= ram_ar_from_npu ? OWNER_NPU : OWNER_CPU;
            end

            if (ram_aw_hs || ram_wr_active_q || cpu_block_new_req) begin
                ram_aw_hold_q <= 1'b0;
            end else if (m_ram_awvalid_int && !m_ram_awready) begin
                ram_aw_hold_q       <= 1'b1;
                ram_aw_hold_owner_q <= ram_aw_from_npu ? OWNER_NPU : OWNER_CPU;
            end

            if (!ram_rd_active_q) begin
                if (ram_rd_start_accept) begin
                    ram_rd_active_q <= 1'b1;
                    ram_rd_owner_q  <= ram_rd_start_npu ? OWNER_NPU : OWNER_CPU;
                end
            end else if ((ram_rd_outs_q == RD_OUTS_W'(1)) && ram_r_last_hs &&
                         ram_rd_owner_release) begin
                ram_rd_active_q <= 1'b0;
            end

            unique case ({ram_ar_hs, ram_r_last_hs})
                2'b10: ram_rd_outs_q <= ram_rd_outs_q + 1'b1;
                2'b01: ram_rd_outs_q <= ram_rd_outs_q - 1'b1;
                default: ram_rd_outs_q <= ram_rd_outs_q;
            endcase

            if (!ram_wr_active_q) begin
                if (ram_aw_hs) begin
                    ram_wr_active_q <= 1'b1;
                    ram_wr_owner_q  <= ram_aw_from_npu ? OWNER_NPU : OWNER_CPU;
                end
            end else if ((ram_wr_outs_q == WR_OUTS_W'(1)) && ram_b_hs &&
                         ram_wr_owner_release) begin
                ram_wr_active_q <= 1'b0;
            end

            unique case ({ram_aw_hs, ram_b_hs})
                2'b10: ram_wr_outs_q <= ram_wr_outs_q + 1'b1;
                2'b01: ram_wr_outs_q <= ram_wr_outs_q - 1'b1;
                default: ram_wr_outs_q <= ram_wr_outs_q;
            endcase

            if (cpu_r_last_hs && (cpu_rd_dest_q == D_ERR)) begin
                err_rvalid_q <= 1'b0;
            end
            if (cpu_ar_hs) begin
                cpu_rd_dest_q <= cpu_arq_dest;
                if (cpu_arq_dest == D_ERR) err_rvalid_q <= 1'b1;
            end

            unique case ({cpu_ar_hs, cpu_r_last_hs})
                2'b10: cpu_rd_active_q <= 1'b1;
                2'b01: cpu_rd_active_q <= 1'b0;
                2'b11: cpu_rd_active_q <= 1'b1;
                default: cpu_rd_active_q <= cpu_rd_active_q;
            endcase

            if (cpu_b_hs && (cpu_wr_dest_q == D_ERR)) begin
                err_bvalid_q <= 1'b0;
            end
            if (cpu_aw_hs) begin
                cpu_wr_dest_q <= cpu_aw_dest;
            end
            if (cpu_err_write_hs) begin
                err_bvalid_q <= 1'b1;
            end

            unique case ({cpu_aw_hs, cpu_b_hs})
                2'b10: cpu_wr_active_q <= 1'b1;
                2'b01: cpu_wr_active_q <= 1'b0;
                2'b11: cpu_wr_active_q <= 1'b1;
                default: cpu_wr_active_q <= cpu_wr_active_q;
            endcase
        end
    end

endmodule

// ---- Folded from rtl/soc/interconnect/soc_axi_step_address.sv ----
// 按 AXI 每拍字节数和突发模式计算下一拍地址，固定地址突发保持当前地址。
module soc_axi_step_address #(
    parameter int unsigned p_width = 32
) (
    input wire [p_width-1:0] i_addr /* 当前传输字节地址。 */,
    input wire [2:0] i_size /* 单拍字节数的以二为底对数。 */,
    input wire [1:0] i_burst /* AXI 突发地址模式。 */,
    output wire [p_width-1:0] o_addr /* 按突发模式计算的下一拍字节地址。 */
);
    logic [p_width-1:0] step;
    logic [p_width-1:0] aligned_addr;
    logic [p_width-1:0] incremented_addr;

    assign step = p_width'(1) << i_size;
    assign aligned_addr = i_addr & ({p_width{1'b1}} << i_size);
    assign incremented_addr = aligned_addr + step;
    assign o_addr = i_burst == 2'b00 ? i_addr : incremented_addr;
endmodule

// ---- Folded from rtl/soc/interconnect/soc_cpu_write_address_metadata.sv ----
// 在 CPU 写地址进入两项缓冲时保存目的端口，发送阶段直接选择对应的译码结果。
// 接收与发送事件来自同一写地址缓冲，保存位置和读取位置与地址数据同时推进。
module soc_cpu_write_address_metadata #(
    parameter int unsigned ADDR_WIDTH = 32,
    parameter int unsigned CPU_MEM_DP = 65536,
    parameter logic [31:0] CPU_RAM_BASE = 32'h0000_0000,
    parameter logic [31:0] NPU_AXIL_BASE = 32'h1000_0000,
    parameter logic [31:0] UART_BASE = 32'h0200_0000,
    parameter logic [31:0] SOC_CTRL_BASE = 32'h2000_0000
) (
    input wire clk, // 写地址缓冲的工作时钟。
    input wire rst_n, // 同步低有效复位，与写地址数据使用相同复位。
    input wire i_push, // 写地址缓冲在本周期接收一个地址。
    input wire i_pop, // 写地址缓冲在本周期发送一个地址。
    input wire [ADDR_WIDTH-1:0] i_addr, // 当前待接收的完整 CPU 字节地址。
    output wire [4:0] o_input_dest_flags, // 当前输入地址的 RAM、NPU、UART、控制和错误目的标志。
    output wire [4:0] o_dest_flags // 缓冲区当前发送地址的目的标志，顺序与地址数据一致。
);
    localparam int unsigned CPU_ADDR_LSB = 2;
    localparam int unsigned CPU_RANGE_BITS = CPU_ADDR_LSB + ((CPU_MEM_DP <= 1) ? 0 : $clog2(CPU_MEM_DP));
    logic [4:0] first_flags_q, second_flags_q;
    logic write_select_q, read_select_q;
    function automatic logic [4:0] decode_cpu_flags(input logic [ADDR_WIDTH-1:0] addr);
        logic [31:0] offset;
        logic ram_selected;
        begin
            offset = addr[31:0] - CPU_RAM_BASE;
            // 二次幂容量且起点按容量排列时，直接比较地址高位。
            if (CPU_MEM_DP > 0 && (CPU_MEM_DP & (CPU_MEM_DP-1)) == 0 &&
                CPU_RANGE_BITS <= 32 &&
                (CPU_RAM_BASE & (32'(CPU_MEM_DP)*32'd4-32'd1)) == 32'd0) begin
                ram_selected = ((addr[31:0] ^ CPU_RAM_BASE) >>
                    CPU_RANGE_BITS) == 32'd0;
            end else begin
                ram_selected = ((CPU_RAM_BASE == 32'h0) || (addr[31:0] >= CPU_RAM_BASE)) &&
                    (32'(offset[31:CPU_ADDR_LSB]) < 32'(CPU_MEM_DP));
            end
            if (ram_selected) begin
                decode_cpu_flags = 5'b00001;
            end else if (addr[31:28] == NPU_AXIL_BASE[31:28]) begin
                decode_cpu_flags = 5'b00010;
            end else if (addr[31:12] == UART_BASE[31:12]) begin
                decode_cpu_flags = 5'b00100;
            end else if (addr[31:28] == SOC_CTRL_BASE[31:28]) begin
                decode_cpu_flags = 5'b01000;
            end else begin
                decode_cpu_flags = 5'b10000;
            end
        end
    endfunction

    assign o_input_dest_flags = decode_cpu_flags(i_addr);
    assign o_dest_flags = read_select_q ? second_flags_q : first_flags_q;

    // 地址数据复位为零，因此目的标志复位为零地址的完整译码值。
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            first_flags_q <= decode_cpu_flags('0);
            second_flags_q <= decode_cpu_flags('0);
            write_select_q <= 1'b0;
            read_select_q <= 1'b0;
        end else begin
            if (i_push) begin
                if (write_select_q) second_flags_q <= o_input_dest_flags;
                else first_flags_q <= o_input_dest_flags;
                write_select_q <= !write_select_q;
            end
            if (i_pop) read_select_q <= !read_select_q;
        end
    end
endmodule

`default_nettype wire
