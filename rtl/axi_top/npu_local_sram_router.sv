// SPDX-License-Identifier: Apache-2.0
// =============================================================================
// 模块名称：npu_local_sram_router
// 功能说明：轻量级片上统一 Scratchpad AXI4 地址拦截与 64b↔128b 桥接器。
//           零独立物理 SRAM 存储阵列：所有命中 [LOCAL_BASE_ADDR, LOCAL_BASE_ADDR +
//           i_local_sram_bytes) 的 AXI4 读写均直接桥接至 npu_top 内部唯一 64 KiB
//           统一物理 SRAM 池的 128-bit Scratchpad 端口（1 拍同步读返回，0 等待
//           突发写），其余地址 0 气泡直通外部 AXI4 总线。
// =============================================================================
`timescale 1ns/1ps
`default_nettype none

module npu_local_sram_router #(
    parameter int AXI_ADDR_WIDTH     = 32,
    parameter int BUS_WIDTH          = 64,
    parameter bit ENABLE_LOCAL_SRAM  = 1'b1,
    parameter int LOCAL_SRAM_BYTES   = 65536,
    parameter logic [31:0] LOCAL_BASE_ADDR = 32'hF000_0000,
    parameter int SP_ADDR_WIDTH      = (LOCAL_SRAM_BYTES > 16) ? $clog2(LOCAL_SRAM_BYTES / 16) : 1
) (
    input  wire                        clk,
    input  wire                        rst_n,

    // 动态 Scratchpad 有效字节容量（0 表示全容量归 IA/PS，关闭地址拦截）
    input  wire [31:0]                 i_local_sram_bytes,

    // 统一 128-bit Scratchpad 物理 SRAM 桥接端口（直连 npu_top 统一 SRAM 池）
    output wire                        o_sp_rd_en,
    output wire [SP_ADDR_WIDTH-1:0]    o_sp_rd_addr,
    input  wire [127:0]                i_sp_rd_data,
    output wire                        o_sp_wr_en,
    output wire [SP_ADDR_WIDTH-1:0]    o_sp_wr_addr,
    output wire [127:0]                o_sp_wr_data,
    output wire [15:0]                 o_sp_wr_mask,

    // Slave side (from NPU merged master)
    input  wire                        s_axi_arvalid,
    output wire                        s_axi_arready,
    input  wire [AXI_ADDR_WIDTH-1:0]   s_axi_araddr,
    input  wire [7:0]                  s_axi_arlen,
    input  wire [2:0]                  s_axi_arsize,
    input  wire [1:0]                  s_axi_arburst,
    output wire                        s_axi_rvalid,
    input  wire                        s_axi_rready,
    output wire [BUS_WIDTH-1:0]        s_axi_rdata,
    output wire [1:0]                  s_axi_rresp,
    output wire                        s_axi_rlast,

    input  wire                        s_axi_awvalid,
    output wire                        s_axi_awready,
    input  wire [AXI_ADDR_WIDTH-1:0]   s_axi_awaddr,
    input  wire [7:0]                  s_axi_awlen,
    input  wire [2:0]                  s_axi_awsize,
    input  wire [1:0]                  s_axi_awburst,
    input  wire                        s_axi_wvalid,
    output wire                        s_axi_wready,
    input  wire [BUS_WIDTH-1:0]        s_axi_wdata,
    input  wire [BUS_WIDTH/8-1:0]      s_axi_wstrb,
    input  wire                        s_axi_wlast,
    output wire                        s_axi_bvalid,
    input  wire                        s_axi_bready,
    output wire [1:0]                  s_axi_bresp,

    // Master side (to external AXI4 interconnect)
    output wire                        m_ext_axi_arvalid,
    input  wire                        m_ext_axi_arready,
    output wire [AXI_ADDR_WIDTH-1:0]   m_ext_axi_araddr,
    output wire [7:0]                  m_ext_axi_arlen,
    output wire [2:0]                  m_ext_axi_arsize,
    output wire [1:0]                  m_ext_axi_arburst,
    input  wire                        m_ext_axi_rvalid,
    output wire                        m_ext_axi_rready,
    input  wire [BUS_WIDTH-1:0]        m_ext_axi_rdata,
    input  wire [1:0]                  m_ext_axi_rresp,
    input  wire                        m_ext_axi_rlast,

    output wire                        m_ext_axi_awvalid,
    input  wire                        m_ext_axi_awready,
    output wire [AXI_ADDR_WIDTH-1:0]   m_ext_axi_awaddr,
    output wire [7:0]                  m_ext_axi_awlen,
    output wire [2:0]                  m_ext_axi_awsize,
    output wire [1:0]                  m_ext_axi_awburst,
    output wire                        m_ext_axi_wvalid,
    input  wire                        m_ext_axi_wready,
    output wire [BUS_WIDTH-1:0]        m_ext_axi_wdata,
    output wire [BUS_WIDTH/8-1:0]      m_ext_axi_wstrb,
    output wire                        m_ext_axi_wlast,
    input  wire                        m_ext_axi_bvalid,
    output wire                        m_ext_axi_bready,
    input  wire [1:0]                  m_ext_axi_bresp
);
    generate
        if (!ENABLE_LOCAL_SRAM || LOCAL_SRAM_BYTES == 0) begin : g_bypass
            assign o_sp_rd_en        = 1'b0;
            assign o_sp_rd_addr      = '0;
            assign o_sp_wr_en        = 1'b0;
            assign o_sp_wr_addr      = '0;
            assign o_sp_wr_data      = 128'd0;
            assign o_sp_wr_mask      = 16'd0;
            wire unused_sp_rd_data   = ^i_sp_rd_data;
            wire unused_local_bytes  = ^i_local_sram_bytes;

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
        end else begin : g_local_sram_bridge
            localparam int BEAT_BYTES  = BUS_WIDTH / 8;
            localparam int BEAT_SHIFT  = $clog2(BEAT_BYTES);
            localparam int SRAM_WORDS  = LOCAL_SRAM_BYTES / BEAT_BYTES;
            localparam int SRAM_ADDR_W = $clog2(SRAM_WORDS);

            // 动态地址范围命中判定（支持 0 KiB ~ 48/64 KiB 动态分区）
            wire [31:0] eff_sram_bytes =
                (i_local_sram_bytes > 32'(LOCAL_SRAM_BYTES)) ? 32'(LOCAL_SRAM_BYTES) : i_local_sram_bytes;
            wire [AXI_ADDR_WIDTH-1:0] local_end_addr = LOCAL_BASE_ADDR + eff_sram_bytes[AXI_ADDR_WIDTH-1:0];

            function automatic logic is_local_addr(
                input logic [AXI_ADDR_WIDTH-1:0] addr,
                input logic [31:0]               bytes_lim,
                input logic [AXI_ADDR_WIDTH-1:0] end_addr
            );
                is_local_addr = (bytes_lim != 32'd0) && (addr >= LOCAL_BASE_ADDR) && (addr < end_addr);
            endfunction

            // =================================================================
            // 1. Write Path (in-order AW/W/B queue, up to 8 outstanding writes)
            // =================================================================
            localparam int WR_Q_DEPTH = 8;
            localparam int WR_Q_BITS  = $clog2(WR_Q_DEPTH);

            logic                   wr_q_local [0:WR_Q_DEPTH-1];
            logic [SRAM_ADDR_W-1:0] wr_q_addr  [0:WR_Q_DEPTH-1];
            logic [WR_Q_BITS-1:0]   wr_aw_ptr_q;
            logic [WR_Q_BITS-1:0]   wr_w_ptr_q;
            logic [WR_Q_BITS-1:0]   wr_b_ptr_q;
            logic [WR_Q_BITS:0]     wr_w_cnt_q;
            logic [WR_Q_BITS:0]     wr_b_cnt_q;
            logic [WR_Q_BITS:0]     wr_local_b_cnt_q;
            logic                   wr_w_in_burst_q;
            logic [SRAM_ADDR_W-1:0] wr_w_cur_addr_q;

            wire aw_is_local = is_local_addr(s_axi_awaddr, eff_sram_bytes, local_end_addr);
            wire wr_q_full   = (wr_b_cnt_q == (WR_Q_BITS+1)'(WR_Q_DEPTH));

            assign m_ext_axi_awvalid = s_axi_awvalid && !aw_is_local && !wr_q_full;
            assign m_ext_axi_awaddr  = s_axi_awaddr;
            assign m_ext_axi_awlen   = s_axi_awlen;
            assign m_ext_axi_awsize  = s_axi_awsize;
            assign m_ext_axi_awburst = s_axi_awburst;
            assign s_axi_awready     = !wr_q_full && (aw_is_local ? 1'b1 : m_ext_axi_awready);

            wire aw_fire = s_axi_awvalid && s_axi_awready;

            wire wr_w_has_entry = (wr_w_cnt_q != '0) || aw_fire;
            wire wr_w_cur_local = (wr_w_cnt_q != '0) ? wr_q_local[wr_w_ptr_q] : aw_is_local;
            wire [SRAM_ADDR_W-1:0] wr_w_head_addr =
                (wr_w_cnt_q != '0) ? wr_q_addr[wr_w_ptr_q] :
                s_axi_awaddr[BEAT_SHIFT +: SRAM_ADDR_W];
            wire [SRAM_ADDR_W-1:0] wr_w_beat_addr =
                wr_w_in_burst_q ? wr_w_cur_addr_q : wr_w_head_addr;

            assign m_ext_axi_wvalid = s_axi_wvalid && wr_w_has_entry && !wr_w_cur_local;
            assign m_ext_axi_wdata  = s_axi_wdata;
            assign m_ext_axi_wstrb  = s_axi_wstrb;
            assign m_ext_axi_wlast  = s_axi_wlast;
            assign s_axi_wready     = wr_w_has_entry && (wr_w_cur_local ? 1'b1 : m_ext_axi_wready);

            wire w_fire       = s_axi_wvalid && s_axi_wready;
            wire w_local_fire = w_fire && wr_w_cur_local;
            wire w_last_fire  = w_fire && s_axi_wlast;
            wire w_local_last = w_local_fire && s_axi_wlast;

            wire wr_b_has_entry = (wr_b_cnt_q != '0);
            wire wr_b_cur_local = wr_q_local[wr_b_ptr_q];
            wire wr_local_b_rdy = wr_b_has_entry && wr_b_cur_local && (wr_local_b_cnt_q != '0);

            assign s_axi_bvalid     = wr_b_has_entry && (wr_b_cur_local ? wr_local_b_rdy : m_ext_axi_bvalid);
            assign s_axi_bresp      = wr_b_cur_local ? 2'b00 : m_ext_axi_bresp;
            assign m_ext_axi_bready = wr_b_has_entry && !wr_b_cur_local && s_axi_bready;

            wire b_fire       = s_axi_bvalid && s_axi_bready;
            wire b_local_fire = b_fire && wr_b_cur_local;

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    wr_aw_ptr_q      <= '0;
                    wr_w_ptr_q       <= '0;
                    wr_b_ptr_q       <= '0;
                    wr_w_cnt_q       <= '0;
                    wr_b_cnt_q       <= '0;
                    wr_local_b_cnt_q <= '0;
                    wr_w_in_burst_q  <= 1'b0;
                    wr_w_cur_addr_q  <= '0;
                end else begin
                    if (aw_fire) begin
                        wr_q_local[wr_aw_ptr_q] <= aw_is_local;
                        wr_q_addr[wr_aw_ptr_q]  <= s_axi_awaddr[BEAT_SHIFT +: SRAM_ADDR_W];
                        wr_aw_ptr_q             <= wr_aw_ptr_q + WR_Q_BITS'(1);
                    end

                    if (w_last_fire) begin
                        wr_w_ptr_q      <= wr_w_ptr_q + WR_Q_BITS'(1);
                        wr_w_in_burst_q <= 1'b0;
                    end else if (w_local_fire) begin
                        wr_w_in_burst_q <= 1'b1;
                        wr_w_cur_addr_q <= wr_w_beat_addr + SRAM_ADDR_W'(1);
                    end

                    if (b_fire) begin
                        wr_b_ptr_q <= wr_b_ptr_q + WR_Q_BITS'(1);
                    end

                    case ({aw_fire, w_last_fire})
                        2'b10:   wr_w_cnt_q <= wr_w_cnt_q + (WR_Q_BITS+1)'(1);
                        2'b01:   wr_w_cnt_q <= wr_w_cnt_q - (WR_Q_BITS+1)'(1);
                        default: ;
                    endcase

                    case ({aw_fire, b_fire})
                        2'b10:   wr_b_cnt_q <= wr_b_cnt_q + (WR_Q_BITS+1)'(1);
                        2'b01:   wr_b_cnt_q <= wr_b_cnt_q - (WR_Q_BITS+1)'(1);
                        default: ;
                    endcase

                    case ({w_local_last, b_local_fire})
                        2'b10:   wr_local_b_cnt_q <= wr_local_b_cnt_q + (WR_Q_BITS+1)'(1);
                        2'b01:   wr_local_b_cnt_q <= wr_local_b_cnt_q - (WR_Q_BITS+1)'(1);
                        default: ;
                    endcase
                end
            end

            // =================================================================
            // 2. Read Path (in-order AR/R queue, up to 8 outstanding reads)
            // =================================================================
            localparam int RD_Q_DEPTH = 8;
            localparam int RD_Q_BITS  = $clog2(RD_Q_DEPTH);

            logic                   rd_q_local [0:RD_Q_DEPTH-1];
            logic [SRAM_ADDR_W-1:0] rd_q_addr  [0:RD_Q_DEPTH-1];
            logic [7:0]             rd_q_len   [0:RD_Q_DEPTH-1];
            logic [RD_Q_BITS-1:0]   rd_ar_ptr_q;
            logic [RD_Q_BITS-1:0]   rd_r_ptr_q;
            logic [RD_Q_BITS:0]     rd_cnt_q;

            logic                   loc_r_active_q;
            logic [SRAM_ADDR_W-1:0] loc_r_addr_q;
            logic [7:0]             loc_r_rem_q;
            logic                   loc_r_data_vld_q;
            logic                   loc_r_data_last_q;
            logic                   loc_r_lane_q;

            wire ar_is_local = is_local_addr(s_axi_araddr, eff_sram_bytes, local_end_addr);
            wire rd_q_full   = (rd_cnt_q == (RD_Q_BITS+1)'(RD_Q_DEPTH));

            assign m_ext_axi_arvalid = s_axi_arvalid && !ar_is_local && !rd_q_full;
            assign m_ext_axi_araddr  = s_axi_araddr;
            assign m_ext_axi_arlen   = s_axi_arlen;
            assign m_ext_axi_arsize  = s_axi_arsize;
            assign m_ext_axi_arburst = s_axi_arburst;
            assign s_axi_arready     = !rd_q_full && (ar_is_local ? 1'b1 : m_ext_axi_arready);

            wire ar_fire = s_axi_arvalid && s_axi_arready;

            wire rd_head_valid = (rd_cnt_q != '0);
            wire rd_head_local = rd_q_local[rd_r_ptr_q];

            assign s_axi_rvalid     = rd_head_valid && (rd_head_local ? loc_r_data_vld_q : m_ext_axi_rvalid);
            assign s_axi_rdata      = rd_head_local ?
                (loc_r_lane_q ? i_sp_rd_data[127:64] : i_sp_rd_data[63:0]) :
                m_ext_axi_rdata;
            assign s_axi_rresp      = rd_head_local ? 2'b00 : m_ext_axi_rresp;
            assign s_axi_rlast      = rd_head_local ? loc_r_data_last_q : m_ext_axi_rlast;
            assign m_ext_axi_rready = rd_head_valid && !rd_head_local && s_axi_rready;

            wire r_fire       = s_axi_rvalid && s_axi_rready;
            wire r_last_fire  = r_fire && s_axi_rlast;
            wire loc_r_accept = rd_head_valid && rd_head_local && loc_r_data_vld_q && s_axi_rready;

            wire [RD_Q_BITS-1:0] rd_next_ptr = rd_r_ptr_q + RD_Q_BITS'(1);
            wire                 rd_has_next = (rd_cnt_q > (RD_Q_BITS+1)'(1)) ||
                                               ((rd_cnt_q == (RD_Q_BITS+1)'(1)) && ar_fire);
            wire                 rd_next_is_local = (rd_cnt_q > (RD_Q_BITS+1)'(1)) ?
                                                    rd_q_local[rd_next_ptr] : ar_is_local;
            wire [SRAM_ADDR_W-1:0] rd_next_addr   = (rd_cnt_q > (RD_Q_BITS+1)'(1)) ?
                                                    rd_q_addr[rd_next_ptr] :
                                                    s_axi_araddr[BEAT_SHIFT +: SRAM_ADDR_W];
            wire [7:0]           rd_next_len      = (rd_cnt_q > (RD_Q_BITS+1)'(1)) ?
                                                    rd_q_len[rd_next_ptr] : s_axi_arlen;

            // 64b -> 128b 桥接控制信号（无独立 sram_mem）
            logic                   sram_re;
            logic [SRAM_ADDR_W-1:0] sram_raddr;

            always_comb begin
                sram_re    = 1'b0;
                sram_raddr = '0;
                if (loc_r_active_q) begin
                    if (!loc_r_data_vld_q || loc_r_accept) begin
                        if (loc_r_data_vld_q && loc_r_data_last_q && loc_r_accept) begin
                            if (rd_has_next && rd_next_is_local) begin
                                sram_re    = 1'b1;
                                sram_raddr = rd_next_addr;
                            end
                        end else if (loc_r_rem_q != 8'd0 || !loc_r_data_vld_q) begin
                            sram_re    = 1'b1;
                            sram_raddr = loc_r_addr_q;
                        end
                    end
                end else if (rd_head_valid && rd_head_local && !r_last_fire) begin
                    sram_re    = 1'b1;
                    sram_raddr = rd_q_addr[rd_r_ptr_q];
                end else if (r_last_fire && rd_has_next && rd_next_is_local) begin
                    sram_re    = 1'b1;
                    sram_raddr = rd_next_addr;
                end else if (!rd_head_valid && ar_fire && ar_is_local) begin
                    sram_re    = 1'b1;
                    sram_raddr = s_axi_araddr[BEAT_SHIFT +: SRAM_ADDR_W];
                end
            end

            // 64-bit <-> 128-bit 统一 SRAM 端口驱动
            assign o_sp_rd_en   = sram_re;
            assign o_sp_rd_addr = SP_ADDR_WIDTH'(sram_raddr[SRAM_ADDR_W-1:1]);

            assign o_sp_wr_en   = w_local_fire;
            assign o_sp_wr_addr = SP_ADDR_WIDTH'(wr_w_beat_addr[SRAM_ADDR_W-1:1]);
            assign o_sp_wr_data = {s_axi_wdata, s_axi_wdata};
            assign o_sp_wr_mask = wr_w_beat_addr[0] ? {s_axi_wstrb, 8'h00} : {8'h00, s_axi_wstrb};

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    rd_ar_ptr_q       <= '0;
                    rd_r_ptr_q        <= '0;
                    rd_cnt_q          <= '0;
                    loc_r_active_q    <= 1'b0;
                    loc_r_addr_q      <= '0;
                    loc_r_rem_q       <= 8'd0;
                    loc_r_data_vld_q  <= 1'b0;
                    loc_r_data_last_q <= 1'b0;
                    loc_r_lane_q      <= 1'b0;
                end else begin
                    if (ar_fire) begin
                        rd_q_local[rd_ar_ptr_q] <= ar_is_local;
                        rd_q_addr[rd_ar_ptr_q]  <= s_axi_araddr[BEAT_SHIFT +: SRAM_ADDR_W];
                        rd_q_len[rd_ar_ptr_q]   <= s_axi_arlen;
                        rd_ar_ptr_q             <= rd_ar_ptr_q + RD_Q_BITS'(1);
                    end

                    if (r_last_fire) begin
                        rd_r_ptr_q <= rd_r_ptr_q + RD_Q_BITS'(1);
                    end

                    case ({ar_fire, r_last_fire})
                        2'b10:   rd_cnt_q <= rd_cnt_q + (RD_Q_BITS+1)'(1);
                        2'b01:   rd_cnt_q <= rd_cnt_q - (RD_Q_BITS+1)'(1);
                        default: ;
                    endcase

                    if (sram_re) begin
                        loc_r_lane_q <= sram_raddr[0];
                    end

                    if (loc_r_active_q) begin
                        if (loc_r_data_vld_q && loc_r_data_last_q && loc_r_accept) begin
                            if (rd_has_next && rd_next_is_local) begin
                                loc_r_active_q    <= 1'b1;
                                loc_r_addr_q      <= rd_next_addr + SRAM_ADDR_W'(1);
                                loc_r_rem_q       <= rd_next_len;
                                loc_r_data_vld_q  <= 1'b1;
                                loc_r_data_last_q <= (rd_next_len == 8'd0);
                            end else begin
                                loc_r_active_q    <= 1'b0;
                                loc_r_data_vld_q  <= 1'b0;
                                loc_r_data_last_q <= 1'b0;
                            end
                        end else if (!loc_r_data_vld_q || loc_r_accept) begin
                            if (loc_r_rem_q != 8'd0) begin
                                loc_r_addr_q      <= loc_r_addr_q + SRAM_ADDR_W'(1);
                                loc_r_rem_q       <= loc_r_rem_q - 8'd1;
                                loc_r_data_vld_q  <= 1'b1;
                                loc_r_data_last_q <= (loc_r_rem_q == 8'd1);
                            end
                        end
                    end else begin
                        if (rd_head_valid && rd_head_local && !r_last_fire) begin
                            loc_r_active_q    <= 1'b1;
                            loc_r_addr_q      <= rd_q_addr[rd_r_ptr_q] + SRAM_ADDR_W'(1);
                            loc_r_rem_q       <= rd_q_len[rd_r_ptr_q];
                            loc_r_data_vld_q  <= 1'b1;
                            loc_r_data_last_q <= (rd_q_len[rd_r_ptr_q] == 8'd0);
                        end else if (r_last_fire && rd_has_next && rd_next_is_local) begin
                            loc_r_active_q    <= 1'b1;
                            loc_r_addr_q      <= rd_next_addr + SRAM_ADDR_W'(1);
                            loc_r_rem_q       <= rd_next_len;
                            loc_r_data_vld_q  <= 1'b1;
                            loc_r_data_last_q <= (rd_next_len == 8'd0);
                        end else if (!rd_head_valid && ar_fire && ar_is_local) begin
                            loc_r_active_q    <= 1'b1;
                            loc_r_addr_q      <= s_axi_araddr[BEAT_SHIFT +: SRAM_ADDR_W] + SRAM_ADDR_W'(1);
                            loc_r_rem_q       <= s_axi_arlen;
                            loc_r_data_vld_q  <= 1'b1;
                            loc_r_data_last_q <= (s_axi_arlen == 8'd0);
                        end
                    end
                end
            end
        end
    endgenerate
endmodule

`default_nettype wire
