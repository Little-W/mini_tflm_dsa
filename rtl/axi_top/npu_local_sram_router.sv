// SPDX-License-Identifier: Apache-2.0
`default_nettype none

/*
 * npu_local_sram_router -- P3 片上局部 Scratchpad SRAM 与 AXI4 本地路由器
 * =====================================================================
 * - 拦截命中 [LOCAL_BASE_ADDR, LOCAL_BASE_ADDR + LOCAL_SRAM_BYTES) 的 NPU AXI4 读写事务，
 *   以 1 周期读延迟、0 等待突发写本地同步双口 SRAM，绕过片外总线仲裁与首拍延迟。
 * - 写路径支持 WRITE_OUTSTANDING <= 8 流水线（本地/外部保序响应，同拍 AW+W 零气泡）。
 * - 读路径支持 READ_OUTSTANDING <= 8 混合（本地/外部）保序返回与突发间零气泡切换。
 * - 纯可综合 SystemVerilog（无 FPGA 原语/pragma，无异步复位 RAM），默认 64 KB。
 */
module npu_local_sram_router #(
    parameter int unsigned AXI_ADDR_WIDTH    = 32,
    parameter int unsigned BUS_WIDTH         = 64,
    parameter bit          ENABLE_LOCAL_SRAM = 1'b1,
    parameter int unsigned LOCAL_SRAM_BYTES  = 65536,
    parameter logic [31:0] LOCAL_BASE_ADDR   = 32'hF000_0000
) (
    input  wire                         clk,
    input  wire                         rst_n,

    // 来自 NPU 合并主接口的 AXI4 通道
    input  wire                         s_axi_arvalid,
    output wire                         s_axi_arready,
    input  wire [AXI_ADDR_WIDTH-1:0]    s_axi_araddr,
    input  wire [7:0]                   s_axi_arlen,
    input  wire [2:0]                   s_axi_arsize,
    input  wire [1:0]                   s_axi_arburst,

    output wire                         s_axi_rvalid,
    input  wire                         s_axi_rready,
    output wire [BUS_WIDTH-1:0]         s_axi_rdata,
    output wire [1:0]                   s_axi_rresp,
    output wire                         s_axi_rlast,

    input  wire                         s_axi_awvalid,
    output wire                         s_axi_awready,
    input  wire [AXI_ADDR_WIDTH-1:0]    s_axi_awaddr,
    input  wire [7:0]                   s_axi_awlen,
    input  wire [2:0]                   s_axi_awsize,
    input  wire [1:0]                   s_axi_awburst,

    input  wire                         s_axi_wvalid,
    output wire                         s_axi_wready,
    input  wire [BUS_WIDTH-1:0]         s_axi_wdata,
    input  wire [BUS_WIDTH/8-1:0]       s_axi_wstrb,
    input  wire                         s_axi_wlast,

    output wire                         s_axi_bvalid,
    input  wire                         s_axi_bready,
    output wire [1:0]                   s_axi_bresp,

    // 通往外部片外总线（soc_axi_interconnect / VIP）的 AXI4 通道
    output wire                         m_ext_axi_arvalid,
    input  wire                         m_ext_axi_arready,
    output wire [AXI_ADDR_WIDTH-1:0]    m_ext_axi_araddr,
    output wire [7:0]                   m_ext_axi_arlen,
    output wire [2:0]                   m_ext_axi_arsize,
    output wire [1:0]                   m_ext_axi_arburst,

    input  wire                         m_ext_axi_rvalid,
    output wire                         m_ext_axi_rready,
    input  wire [BUS_WIDTH-1:0]         m_ext_axi_rdata,
    input  wire [1:0]                   m_ext_axi_rresp,
    input  wire                         m_ext_axi_rlast,

    output wire                         m_ext_axi_awvalid,
    input  wire                         m_ext_axi_awready,
    output wire [AXI_ADDR_WIDTH-1:0]    m_ext_axi_awaddr,
    output wire [7:0]                   m_ext_axi_awlen,
    output wire [2:0]                   m_ext_axi_awsize,
    output wire [1:0]                   m_ext_axi_awburst,

    output wire                         m_ext_axi_wvalid,
    input  wire                         m_ext_axi_wready,
    output wire [BUS_WIDTH-1:0]         m_ext_axi_wdata,
    output wire [BUS_WIDTH/8-1:0]       m_ext_axi_wstrb,
    output wire                         m_ext_axi_wlast,

    input  wire                         m_ext_axi_bvalid,
    output wire                         m_ext_axi_bready,
    input  wire [1:0]                   m_ext_axi_bresp
);

    localparam int unsigned LANE_BYTES  = BUS_WIDTH / 8;
    localparam int unsigned BYTE_LSB    = $clog2(LANE_BYTES);
    localparam int unsigned SRAM_WORDS  = LOCAL_SRAM_BYTES / LANE_BYTES;
    localparam int unsigned WORD_ADDR_W = $clog2(SRAM_WORDS);
    localparam int unsigned REGION_LSB  = $clog2(LOCAL_SRAM_BYTES);

    generate
        if (!ENABLE_LOCAL_SRAM || (AXI_ADDR_WIDTH < 32)) begin : g_bypass
            assign m_ext_axi_arvalid = s_axi_arvalid;
            assign s_axi_arready     = m_ext_axi_arready;
            assign m_ext_axi_araddr  = s_axi_araddr;
            assign m_ext_axi_arlen   = s_axi_arlen;
            assign m_ext_axi_arsize  = s_axi_arsize;
            assign m_ext_axi_arburst = s_axi_arburst;

            assign s_axi_rvalid      = m_ext_axi_rvalid;
            assign m_ext_axi_rready  = s_axi_rready;
            assign s_axi_rdata       = m_ext_axi_rdata;
            assign s_axi_rresp       = m_ext_axi_rresp;
            assign s_axi_rlast       = m_ext_axi_rlast;

            assign m_ext_axi_awvalid = s_axi_awvalid;
            assign s_axi_awready     = m_ext_axi_awready;
            assign m_ext_axi_awaddr  = s_axi_awaddr;
            assign m_ext_axi_awlen   = s_axi_awlen;
            assign m_ext_axi_awsize  = s_axi_awsize;
            assign m_ext_axi_awburst = s_axi_awburst;

            assign m_ext_axi_wvalid  = s_axi_wvalid;
            assign s_axi_wready      = m_ext_axi_wready;
            assign m_ext_axi_wdata   = s_axi_wdata;
            assign m_ext_axi_wstrb   = s_axi_wstrb;
            assign m_ext_axi_wlast   = s_axi_wlast;

            assign s_axi_bvalid      = m_ext_axi_bvalid;
            assign m_ext_axi_bready  = s_axi_bready;
            assign s_axi_bresp       = m_ext_axi_bresp;
        end else begin : g_local_sram
            // 同步伪双口片上 Scratchpad SRAM（无异步复位以自然映射 BRAM/SRAM 宏）
            logic                   sram_we;
            logic [WORD_ADDR_W-1:0] sram_waddr;
            logic [BUS_WIDTH-1:0]   sram_wdata;
            logic [LANE_BYTES-1:0]  sram_wstrb;

            logic                   sram_re;
            logic [WORD_ADDR_W-1:0] sram_raddr;
            logic [BUS_WIDTH-1:0]   sram_rdata_q;

`ifndef SYNTH_BLACKBOX_SRAM
            logic [BUS_WIDTH-1:0] sram_mem [0:SRAM_WORDS-1];

            always_ff @(posedge clk) begin
                if (sram_we) begin
                    for (int b = 0; b < LANE_BYTES; b++) begin
                        if (sram_wstrb[b]) begin
                            sram_mem[sram_waddr][b*8 +: 8] <= sram_wdata[b*8 +: 8];
                        end
                    end
                end
                if (sram_re) begin
                    sram_rdata_q <= sram_mem[sram_raddr];
                end
            end
`else
            // 仅用于逻辑综合面积/深度快速评估：保留读/写端口寄存器与控制扇出
            always_ff @(posedge clk) begin
                if (sram_re) begin
                    sram_rdata_q <= {{(BUS_WIDTH-WORD_ADDR_W){1'b0}}, sram_raddr} ^
                                    (sram_we ? sram_wdata : '0);
                end
            end
`endif

            wire aw_is_local = (s_axi_awaddr[AXI_ADDR_WIDTH-1:REGION_LSB] ==
                                LOCAL_BASE_ADDR[31:REGION_LSB]);
            wire ar_is_local = (s_axi_araddr[AXI_ADDR_WIDTH-1:REGION_LSB] ==
                                LOCAL_BASE_ADDR[31:REGION_LSB]);

            // =================================================================
            // 写路径：WRITE_OUTSTANDING <= 8 流水线 + 保序 B 响应 + 同拍 AW/W 零气泡
            // =================================================================
            localparam int unsigned WR_Q_DEPTH = 8;
            localparam int unsigned WR_Q_PTR_W = $clog2(WR_Q_DEPTH);

            logic                   wr_aw_q_local [0:WR_Q_DEPTH-1];
            logic [WORD_ADDR_W-1:0] wr_aw_q_addr  [0:WR_Q_DEPTH-1];
            logic                   wr_aw_q_incr  [0:WR_Q_DEPTH-1];
            logic [WR_Q_PTR_W-1:0]  wr_aw_wr_ptr_q;
            logic [WR_Q_PTR_W-1:0]  wr_aw_rd_ptr_q;
            logic [WR_Q_PTR_W:0]    wr_aw_cnt_q;

            logic                   wr_resp_q_local [0:WR_Q_DEPTH-1];
            logic [WR_Q_PTR_W-1:0]  wr_resp_wr_ptr_q;
            logic [WR_Q_PTR_W-1:0]  wr_resp_rd_ptr_q;
            logic [WR_Q_PTR_W:0]    wr_resp_cnt_q;

            logic [WR_Q_PTR_W:0]    wr_inflight_cnt_q;

            wire wr_aw_empty      = (wr_aw_cnt_q == '0);
            wire wr_resp_empty    = (wr_resp_cnt_q == '0);
            wire wr_inflight_full = (wr_inflight_cnt_q == WR_Q_DEPTH[WR_Q_PTR_W:0]);

            wire wr_aw_accept_ext = !wr_inflight_full && s_axi_awvalid && !aw_is_local;
            wire wr_aw_hs         = !wr_inflight_full && s_axi_awvalid &&
                                    (aw_is_local ? 1'b1 : m_ext_axi_awready);

            assign m_ext_axi_awvalid = wr_aw_accept_ext;
            assign m_ext_axi_awaddr  = s_axi_awaddr;
            assign m_ext_axi_awlen   = s_axi_awlen;
            assign m_ext_axi_awsize  = s_axi_awsize;
            assign m_ext_axi_awburst = s_axi_awburst;
            assign s_axi_awready     = !wr_inflight_full &&
                                       (aw_is_local ? 1'b1 : m_ext_axi_awready);

            wire wr_cur_local = !wr_aw_empty ? wr_aw_q_local[wr_aw_rd_ptr_q] : aw_is_local;
            wire wr_w_active  = !wr_aw_empty || wr_aw_hs;

            assign s_axi_wready     = wr_w_active && (wr_cur_local ? 1'b1 : m_ext_axi_wready);
            assign m_ext_axi_wvalid = (!wr_aw_empty ? !wr_aw_q_local[wr_aw_rd_ptr_q]
                                                    : (!wr_inflight_full && s_axi_awvalid && !aw_is_local)) &&
                                      s_axi_wvalid;
            assign m_ext_axi_wdata  = s_axi_wdata;
            assign m_ext_axi_wstrb  = s_axi_wstrb;
            assign m_ext_axi_wlast  = s_axi_wlast;

            wire wr_w_hs       = s_axi_wvalid && s_axi_wready;
            wire wr_w_last_hs  = wr_w_hs && s_axi_wlast;

            assign sram_we    = wr_w_hs && wr_cur_local;
            assign sram_waddr = !wr_aw_empty ? wr_aw_q_addr[wr_aw_rd_ptr_q]
                                             : s_axi_awaddr[BYTE_LSB +: WORD_ADDR_W];
            assign sram_wdata = s_axi_wdata;
            assign sram_wstrb = s_axi_wstrb;

            wire wr_resp_head_local = wr_resp_q_local[wr_resp_rd_ptr_q];
            assign s_axi_bvalid     = !wr_resp_empty && (wr_resp_head_local ? 1'b1 : m_ext_axi_bvalid);
            assign s_axi_bresp      = (!wr_resp_empty && !wr_resp_head_local) ? m_ext_axi_bresp : 2'b00;
            assign m_ext_axi_bready = !wr_resp_empty && !wr_resp_head_local && s_axi_bready;

            wire wr_b_hs = s_axi_bvalid && s_axi_bready;

            // 同拍 AW+W 且单拍即 WLAST 时，直接跳过 wr_aw_q 进入 wr_resp_q
            wire wr_aw_bypass_to_resp = wr_aw_empty && wr_aw_hs && wr_w_last_hs;
            wire wr_aw_push           = wr_aw_hs && !wr_aw_bypass_to_resp;
            wire wr_aw_pop            = !wr_aw_empty && wr_w_last_hs;
            wire wr_resp_push         = wr_w_last_hs;
            wire wr_resp_pop          = wr_b_hs;

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    wr_aw_wr_ptr_q    <= '0;
                    wr_aw_rd_ptr_q    <= '0;
                    wr_aw_cnt_q       <= '0;
                    wr_resp_wr_ptr_q  <= '0;
                    wr_resp_rd_ptr_q  <= '0;
                    wr_resp_cnt_q     <= '0;
                    wr_inflight_cnt_q <= '0;
                    for (int i = 0; i < WR_Q_DEPTH; i++) begin
                        wr_aw_q_local[i]   <= 1'b0;
                        wr_aw_q_addr[i]    <= '0;
                        wr_aw_q_incr[i]    <= 1'b1;
                        wr_resp_q_local[i] <= 1'b0;
                    end
                end else begin
                    if (wr_aw_push) begin
                        wr_aw_q_local[wr_aw_wr_ptr_q] <= aw_is_local;
                        wr_aw_q_incr[wr_aw_wr_ptr_q]  <= (s_axi_awburst == 2'b01);
                        if (wr_aw_empty && wr_w_hs && (s_axi_awburst == 2'b01)) begin
                            wr_aw_q_addr[wr_aw_wr_ptr_q] <= s_axi_awaddr[BYTE_LSB +: WORD_ADDR_W] + WORD_ADDR_W'(1);
                        end else begin
                            wr_aw_q_addr[wr_aw_wr_ptr_q] <= s_axi_awaddr[BYTE_LSB +: WORD_ADDR_W];
                        end
                        wr_aw_wr_ptr_q <= wr_aw_wr_ptr_q + WR_Q_PTR_W'(1);
                    end

                    if (!wr_aw_empty && wr_w_hs && !s_axi_wlast && wr_aw_q_incr[wr_aw_rd_ptr_q]) begin
                        wr_aw_q_addr[wr_aw_rd_ptr_q] <= wr_aw_q_addr[wr_aw_rd_ptr_q] + WORD_ADDR_W'(1);
                    end
                    if (wr_aw_pop) begin
                        wr_aw_rd_ptr_q <= wr_aw_rd_ptr_q + WR_Q_PTR_W'(1);
                    end

                    case ({wr_aw_push, wr_aw_pop})
                        2'b10: wr_aw_cnt_q <= wr_aw_cnt_q + 1'b1;
                        2'b01: wr_aw_cnt_q <= wr_aw_cnt_q - 1'b1;
                        default: ;
                    endcase

                    if (wr_resp_push) begin
                        wr_resp_q_local[wr_resp_wr_ptr_q] <= wr_cur_local;
                        wr_resp_wr_ptr_q                  <= wr_resp_wr_ptr_q + WR_Q_PTR_W'(1);
                    end
                    if (wr_resp_pop) begin
                        wr_resp_rd_ptr_q <= wr_resp_rd_ptr_q + WR_Q_PTR_W'(1);
                    end
                    case ({wr_resp_push, wr_resp_pop})
                        2'b10: wr_resp_cnt_q <= wr_resp_cnt_q + 1'b1;
                        2'b01: wr_resp_cnt_q <= wr_resp_cnt_q - 1'b1;
                        default: ;
                    endcase

                    case ({wr_aw_hs, wr_b_hs})
                        2'b10: wr_inflight_cnt_q <= wr_inflight_cnt_q + 1'b1;
                        2'b01: wr_inflight_cnt_q <= wr_inflight_cnt_q - 1'b1;
                        default: ;
                    endcase
                end
            end

            // =================================================================
            // 读路径：支持 READ_OUTSTANDING <= 8 混合（本地/外部）保序返回与零气泡切换
            // =================================================================
            localparam int unsigned RD_Q_DEPTH = 8;
            localparam int unsigned RD_Q_PTR_W = $clog2(RD_Q_DEPTH);

            logic                   order_q_local [0:RD_Q_DEPTH-1];
            logic [WORD_ADDR_W-1:0] order_q_addr  [0:RD_Q_DEPTH-1];
            logic [7:0]             order_q_len   [0:RD_Q_DEPTH-1];
            logic                   order_q_incr  [0:RD_Q_DEPTH-1];
            logic [RD_Q_PTR_W-1:0]  order_wr_ptr_q;
            logic [RD_Q_PTR_W-1:0]  order_rd_ptr_q;
            logic [RD_Q_PTR_W:0]    order_cnt_q;

            wire order_empty = (order_cnt_q == '0);
            wire order_full  = (order_cnt_q == RD_Q_DEPTH[RD_Q_PTR_W:0]);

            wire ar_accept_ext = !order_full && s_axi_arvalid && !ar_is_local;
            wire ar_push_local = !order_full && s_axi_arvalid && ar_is_local;
            wire ar_push_ext   = ar_accept_ext && m_ext_axi_arready;
            wire ar_push       = ar_push_local || ar_push_ext;

            assign m_ext_axi_arvalid = ar_accept_ext;
            assign m_ext_axi_araddr  = s_axi_araddr;
            assign m_ext_axi_arlen   = s_axi_arlen;
            assign m_ext_axi_arsize  = s_axi_arsize;
            assign m_ext_axi_arburst = s_axi_arburst;

            assign s_axi_arready = !order_full && (ar_is_local ? 1'b1 : m_ext_axi_arready);

            typedef enum logic [1:0] {
                RD_IDLE       = 2'd0,
                RD_LOCAL_BEAT = 2'd1,
                RD_EXT_WAIT   = 2'd2
            } rd_state_t;

            rd_state_t              rd_state_q;
            logic [WORD_ADDR_W-1:0] rd_addr_q;
            logic [7:0]             rd_rem_q;
            logic                   rd_incr_q;
            logic                   rd_data_valid_q;

            wire rd_local_pop_last = (rd_state_q == RD_LOCAL_BEAT) && rd_data_valid_q && s_axi_rready && (rd_rem_q == 8'd0);
            wire rd_ext_pop_last   = (rd_state_q == RD_EXT_WAIT) && m_ext_axi_rvalid && s_axi_rready && m_ext_axi_rlast;
            wire order_pop         = rd_local_pop_last || rd_ext_pop_last;

            wire [RD_Q_PTR_W-1:0] next_order_ptr   = order_rd_ptr_q + RD_Q_PTR_W'(1);
            wire                  has_queued_next  = (order_cnt_q > {{RD_Q_PTR_W{1'b0}}, 1'b1});
            wire                  next_from_queue  = has_queued_next;
            wire                  next_from_ar     = !has_queued_next && ar_push;
            wire                  next_burst_avail = next_from_queue || next_from_ar;
            wire                  next_burst_local = next_from_queue ? order_q_local[next_order_ptr] : ar_push_local;
            wire [WORD_ADDR_W-1:0] next_burst_addr = next_from_queue ? order_q_addr[next_order_ptr]  : s_axi_araddr[BYTE_LSB +: WORD_ADDR_W];
            wire [7:0]            next_burst_len   = next_from_queue ? order_q_len[next_order_ptr]   : s_axi_arlen;
            wire                  next_burst_incr  = next_from_queue ? order_q_incr[next_order_ptr]  : (s_axi_arburst == 2'b01);

            wire rd_idle_has_req   = !order_empty || ar_push;
            wire rd_idle_local     = !order_empty ? order_q_local[order_rd_ptr_q] : ar_push_local;
            wire [WORD_ADDR_W-1:0] rd_idle_addr = !order_empty ? order_q_addr[order_rd_ptr_q] : s_axi_araddr[BYTE_LSB +: WORD_ADDR_W];
            wire [7:0]           rd_idle_len    = !order_empty ? order_q_len[order_rd_ptr_q]  : s_axi_arlen;
            wire                 rd_idle_incr   = !order_empty ? order_q_incr[order_rd_ptr_q] : (s_axi_arburst == 2'b01);

            wire rd_local_start_idle = (rd_state_q == RD_IDLE) && rd_idle_has_req && rd_idle_local;
            wire rd_local_advance    = (rd_state_q == RD_LOCAL_BEAT) && rd_data_valid_q && s_axi_rready && (rd_rem_q != 8'd0);
            wire rd_local_chain      = order_pop && next_burst_avail && next_burst_local;

            assign sram_re    = rd_local_start_idle || rd_local_advance || rd_local_chain;
            assign sram_raddr = rd_local_start_idle ? rd_idle_addr :
                                rd_local_chain      ? next_burst_addr :
                                (rd_incr_q ? (rd_addr_q + WORD_ADDR_W'(1)) : rd_addr_q);

            assign s_axi_rvalid     = (rd_state_q == RD_LOCAL_BEAT) ? rd_data_valid_q :
                                      (rd_state_q == RD_EXT_WAIT)   ? m_ext_axi_rvalid : 1'b0;
            assign s_axi_rdata      = (rd_state_q == RD_LOCAL_BEAT) ? sram_rdata_q : m_ext_axi_rdata;
            assign s_axi_rresp      = (rd_state_q == RD_LOCAL_BEAT) ? 2'b00 : m_ext_axi_rresp;
            assign s_axi_rlast      = (rd_state_q == RD_LOCAL_BEAT) ? (rd_rem_q == 8'd0) : m_ext_axi_rlast;
            assign m_ext_axi_rready = (rd_state_q == RD_EXT_WAIT)   ? s_axi_rready : 1'b0;

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    order_wr_ptr_q  <= '0;
                    order_rd_ptr_q  <= '0;
                    order_cnt_q     <= '0;
                    rd_state_q      <= RD_IDLE;
                    rd_addr_q       <= '0;
                    rd_rem_q        <= '0;
                    rd_incr_q       <= 1'b1;
                    rd_data_valid_q <= 1'b0;
                    for (int i = 0; i < RD_Q_DEPTH; i++) begin
                        order_q_local[i] <= 1'b0;
                        order_q_addr[i]  <= '0;
                        order_q_len[i]   <= '0;
                        order_q_incr[i]  <= 1'b1;
                    end
                end else begin
                    if (ar_push) begin
                        order_q_local[order_wr_ptr_q] <= ar_push_local;
                        order_q_addr[order_wr_ptr_q]  <= s_axi_araddr[BYTE_LSB +: WORD_ADDR_W];
                        order_q_len[order_wr_ptr_q]   <= s_axi_arlen;
                        order_q_incr[order_wr_ptr_q]  <= (s_axi_arburst == 2'b01);
                        order_wr_ptr_q                <= order_wr_ptr_q + RD_Q_PTR_W'(1);
                    end
                    if (order_pop) begin
                        order_rd_ptr_q <= order_rd_ptr_q + RD_Q_PTR_W'(1);
                    end
                    case ({ar_push, order_pop})
                        2'b10: order_cnt_q <= order_cnt_q + 1'b1;
                        2'b01: order_cnt_q <= order_cnt_q - 1'b1;
                        default: ;
                    endcase

                    case (rd_state_q)
                        RD_IDLE: begin
                            if (rd_idle_has_req) begin
                                if (rd_idle_local) begin
                                    rd_addr_q       <= rd_idle_addr;
                                    rd_rem_q        <= rd_idle_len;
                                    rd_incr_q       <= rd_idle_incr;
                                    rd_data_valid_q <= 1'b1;
                                    rd_state_q      <= RD_LOCAL_BEAT;
                                end else begin
                                    rd_state_q      <= RD_EXT_WAIT;
                                end
                            end
                        end
                        RD_LOCAL_BEAT: begin
                            if (rd_data_valid_q && s_axi_rready) begin
                                if (rd_rem_q == 8'd0) begin
                                    if (next_burst_avail) begin
                                        if (next_burst_local) begin
                                            rd_addr_q       <= next_burst_addr;
                                            rd_rem_q        <= next_burst_len;
                                            rd_incr_q       <= next_burst_incr;
                                            rd_data_valid_q <= 1'b1;
                                            rd_state_q      <= RD_LOCAL_BEAT;
                                        end else begin
                                            rd_data_valid_q <= 1'b0;
                                            rd_state_q      <= RD_EXT_WAIT;
                                        end
                                    end else begin
                                        rd_data_valid_q <= 1'b0;
                                        rd_state_q      <= RD_IDLE;
                                    end
                                end else begin
                                    rd_rem_q <= rd_rem_q - 8'd1;
                                    if (rd_incr_q) begin
                                        rd_addr_q <= rd_addr_q + WORD_ADDR_W'(1);
                                    end
                                end
                            end
                        end
                        RD_EXT_WAIT: begin
                            if (m_ext_axi_rvalid && s_axi_rready && m_ext_axi_rlast) begin
                                if (next_burst_avail) begin
                                    if (next_burst_local) begin
                                        rd_addr_q       <= next_burst_addr;
                                        rd_rem_q        <= next_burst_len;
                                        rd_incr_q       <= next_burst_incr;
                                        rd_data_valid_q <= 1'b1;
                                        rd_state_q      <= RD_LOCAL_BEAT;
                                    end else begin
                                        rd_state_q      <= RD_EXT_WAIT;
                                    end
                                end else begin
                                    rd_state_q <= RD_IDLE;
                                end
                            end
                        end
                        default: rd_state_q <= RD_IDLE;
                    endcase
                end
            end
        end
    endgenerate

endmodule

`default_nettype wire
