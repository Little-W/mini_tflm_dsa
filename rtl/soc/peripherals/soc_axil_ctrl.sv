/* 提供程序完成、状态和进度寄存器，并通过 AXI-Lite 接收软件访问。 */ module soc_axil_ctrl #(
`default_nettype none

    parameter int unsigned AXIL_ADDR_WIDTH = 32,
    parameter int unsigned AXIL_DATA_WIDTH = 32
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
    output wire [1:0]                  s_axil_bresp /* AXI-Lite 从接口的写响应状态。 */,
    output wire                        s_axil_bvalid /* AXI-Lite 从接口的写响应有效。 */,
    input  wire                         s_axil_bready /* AXI-Lite 从接口的可接收写响应。 */,
    input  wire [AXIL_ADDR_WIDTH-1:0]   s_axil_araddr /* AXI-Lite 从接口的读地址。 */,
    input  wire [2:0]                   s_axil_arprot /* AXI-Lite 从接口的读访问保护属性。 */,
    input  wire                         s_axil_arvalid /* AXI-Lite 从接口的读地址有效。 */,
    output wire                         s_axil_arready /* AXI-Lite 从接口的可接收读地址。 */,
    output wire [AXIL_DATA_WIDTH-1:0]  s_axil_rdata /* AXI-Lite 从接口的读取数据。 */,
    output wire [1:0]                  s_axil_rresp /* AXI-Lite 从接口的读响应状态。 */,
    output wire                        s_axil_rvalid /* AXI-Lite 从接口的读响应有效。 */,
    input  wire                         s_axil_rready /* AXI-Lite 从接口的可接收读响应。 */,

    input  wire                         cpu_trap /* 处理器异常停止指示。 */,
    output wire                        soc_finish /* 程序完成状态。 */,
    output wire [31:0]                 soc_status /* 软件可读写的程序状态码。 */,
    output wire [31:0]                 soc_progress /* 软件可读写的程序进度值。 */
);
  logic [1:0] s_axil_bresp_int;
  logic s_axil_bvalid_int;
  logic [AXIL_DATA_WIDTH-1:0] s_axil_rdata_int;
  logic [1:0] s_axil_rresp_int;
  logic s_axil_rvalid_int;
  logic soc_finish_int;
  logic [31:0] soc_status_int;
  logic [31:0] soc_progress_int;
  assign s_axil_bresp = s_axil_bresp_int;
  assign s_axil_bvalid = s_axil_bvalid_int;
  assign s_axil_rdata = s_axil_rdata_int;
  assign s_axil_rresp = s_axil_rresp_int;
  assign s_axil_rvalid = s_axil_rvalid_int;
  assign soc_finish = soc_finish_int;
  assign soc_status = soc_status_int;
  assign soc_progress = soc_progress_int;


    logic [AXIL_ADDR_WIDTH-1:0] awaddr_q;
    logic [AXIL_DATA_WIDTH-1:0] wdata_q;
    logic [AXIL_DATA_WIDTH/8-1:0] wstrb_q;
    logic aw_seen_q;
    logic w_seen_q;

    wire aw_fire = s_axil_awvalid && s_axil_awready;
    wire w_fire  = s_axil_wvalid  && s_axil_wready;
    wire ar_fire = s_axil_arvalid && s_axil_arready;
    // 地址与写数据分别保存，收齐后更新寄存器并产生写响应。
    wire wr_ready = aw_seen_q && w_seen_q && !s_axil_bvalid_int;
    wire [AXIL_DATA_WIDTH-1:0] wr_data_eff = wdata_q;
    wire [AXIL_DATA_WIDTH/8-1:0] wr_strb_eff = wstrb_q;
    wire [31:0] wr_mask32 = {
        {8{wr_strb_eff[3]}},
        {8{wr_strb_eff[2]}},
        {8{wr_strb_eff[1]}},
        {8{wr_strb_eff[0]}}
    };
    wire [31:0] soc_status_next = (soc_status_int & ~wr_mask32) | (wr_data_eff[31:0] & wr_mask32);
    wire [31:0] soc_progress_next = (soc_progress_int & ~wr_mask32) | (wr_data_eff[31:0] & wr_mask32);


    assign s_axil_awready = !aw_seen_q && !s_axil_bvalid_int;
    assign s_axil_wready  = !w_seen_q && !s_axil_bvalid_int;
    assign s_axil_arready = !s_axil_rvalid_int;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            awaddr_q      <= '0;
            wdata_q       <= '0;
            wstrb_q       <= '0;
            aw_seen_q     <= 1'b0;
            w_seen_q      <= 1'b0;
            s_axil_bresp_int  <= 2'b00;
            s_axil_bvalid_int <= 1'b0;
            s_axil_rdata_int  <= '0;
            s_axil_rresp_int  <= 2'b00;
            s_axil_rvalid_int <= 1'b0;
            soc_finish_int    <= 1'b0;
            soc_status_int    <= 32'b0;
            soc_progress_int  <= 32'b0;
        end else begin

            if (aw_fire) begin
                awaddr_q  <= s_axil_awaddr;
                aw_seen_q <= 1'b1;
            end
            if (w_fire) begin
                wdata_q  <= s_axil_wdata;
                wstrb_q  <= s_axil_wstrb;
                w_seen_q <= 1'b1;
            end

            if (wr_ready) begin
                unique case (awaddr_q[3:2])
                    2'b00: begin
                        soc_finish_int <= 1'b1;
                        soc_status_int <= soc_status_next;
                    end
                    2'b11: begin
                        soc_progress_int <= soc_progress_next;
                    end
                    default: begin
                    end
                endcase
                aw_seen_q     <= 1'b0;
                w_seen_q      <= 1'b0;
                s_axil_bresp_int  <= 2'b00;
                s_axil_bvalid_int <= 1'b1;
            end

            if (s_axil_bvalid_int && s_axil_bready) begin
                s_axil_bvalid_int <= 1'b0;
            end

            if (ar_fire) begin
                unique case (s_axil_araddr[3:2])
                    2'b00: s_axil_rdata_int <= soc_status_int;
                    2'b01: s_axil_rdata_int <= {31'b0, soc_finish_int};
                    2'b10: s_axil_rdata_int <= {31'b0, cpu_trap};
                    2'b11: s_axil_rdata_int <= soc_progress_int;
                    default: s_axil_rdata_int <= '0;
                endcase
                s_axil_rresp_int  <= 2'b00;
                s_axil_rvalid_int <= 1'b1;
            end else if (s_axil_rvalid_int && s_axil_rready) begin
                s_axil_rvalid_int <= 1'b0;
            end
        end
    end

    wire _unused = |s_axil_awprot | |s_axil_arprot;

endmodule

`default_nettype wire
