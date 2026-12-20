// SPDX-License-Identifier: Apache-2.0
// =============================================================================
// 模块名称：npu_local_sram_router
// 功能说明：轻量级片上统一 Scratchpad AXI4 地址拦截与 64b↔128b 桥接器。
//           零独立物理 SRAM 存储阵列：所有命中 [LOCAL_BASE_ADDR, LOCAL_BASE_ADDR +
//           i_local_sram_bytes) 的 AXI4 读写均直接桥接至 npu_top 内部唯一 64 KiB
//           统一物理 SRAM 池的 128-bit Scratchpad 端口（同步读返回，流水突发写），
//           其余地址 0 气泡直通外部 AXI4 总线。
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
    input  wire                        i_sp_wr_stall,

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
            wire unused_sp_wr_stall  = i_sp_wr_stall;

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
            localparam int BEAT_BYTES       = BUS_WIDTH / 8;
            localparam int BEAT_SHIFT       = $clog2(BEAT_BYTES);
            localparam int SRAM_WORDS       = LOCAL_SRAM_BYTES / BEAT_BYTES;
            localparam int SRAM_ADDR_W      = $clog2(SRAM_WORDS);
            localparam bit FAST_64K_ALIGNED = (AXI_ADDR_WIDTH == 32) &&
                                              (LOCAL_BASE_ADDR[15:0] == 16'h0000) &&
                                              (LOCAL_SRAM_BYTES <= 65536);

            // 动态地址范围寄存器化（消除 i_local_sram_bytes 组合比较+32位加法链）
            wire [31:0] eff_sram_bytes =
                (i_local_sram_bytes > 32'(LOCAL_SRAM_BYTES)) ? 32'(LOCAL_SRAM_BYTES) : i_local_sram_bytes;

            logic                      local_en_q;
            logic                      local_full_64k_q;
            logic [15:0]               local_limit_bytes_q;
            logic [AXI_ADDR_WIDTH-1:0] local_end_addr_q;

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    local_en_q          <= 1'b0;
                    local_full_64k_q    <= 1'b0;
                    local_limit_bytes_q <= 16'd0;
                end else begin
                    local_en_q          <= (eff_sram_bytes != 32'd0);
                    local_full_64k_q    <= (eff_sram_bytes >= 32'd65536);
                    local_limit_bytes_q <= eff_sram_bytes[15:0];
                end
            end

            if (!FAST_64K_ALIGNED) begin : g_local_end_addr
                always_ff @(posedge clk or negedge rst_n) begin
                    if (!rst_n) begin
                        local_end_addr_q <= LOCAL_BASE_ADDR[AXI_ADDR_WIDTH-1:0];
                    end else begin
                        local_end_addr_q <= LOCAL_BASE_ADDR[AXI_ADDR_WIDTH-1:0] + eff_sram_bytes[AXI_ADDR_WIDTH-1:0];
                    end
                end
            end else begin : g_local_end_addr_unused
                assign local_end_addr_q = '0;
            end

            // 低逻辑级数地址命中判定：拆分高 16 位常量匹配与低 16 位边界比较，防止综合合并成 MUXF7/MUXF8 链
            function automatic logic is_local_base_match(
                input logic [AXI_ADDR_WIDTH-1:0] addr,
                input logic                      en
            );
                if (FAST_64K_ALIGNED) begin
                    is_local_base_match = en && (addr[31:16] == LOCAL_BASE_ADDR[31:16]);
                end else begin
                    is_local_base_match = en && (addr >= LOCAL_BASE_ADDR[AXI_ADDR_WIDTH-1:0]);
                end
            endfunction

            function automatic logic is_local_offset_ok(
                input logic [AXI_ADDR_WIDTH-1:0] addr,
                input logic                      full_64k,
                input logic [15:0]               lim16,
                input logic [AXI_ADDR_WIDTH-1:0] end_addr
            );
                logic hi_lt, hi_eq, lo_lt;
                if (FAST_64K_ALIGNED) begin
                    hi_lt = (addr[15:8] < lim16[15:8]);
                    hi_eq = (addr[15:8] == lim16[15:8]);
                    lo_lt = (addr[7:0]  < lim16[7:0]);
                    is_local_offset_ok = full_64k || hi_lt || (hi_eq && lo_lt);
                end else begin
                    is_local_offset_ok = (addr < end_addr);
                end
            endfunction

            // =================================================================
            // 1. Write Path (in-order AW/W/B queue, up to 8 outstanding writes)
            // =================================================================
            localparam int WR_Q_DEPTH = 8;
            localparam int WR_Q_BITS  = $clog2(WR_Q_DEPTH);

            logic [WR_Q_DEPTH-1:0]  wr_q_local_q;
            logic [SRAM_ADDR_W-1:0] wr_q_addr  [0:WR_Q_DEPTH-1];
            logic [WR_Q_BITS-1:0]   wr_aw_ptr_q;
            logic [WR_Q_BITS-1:0]   wr_w_ptr_q;
            logic [WR_Q_BITS-1:0]   wr_b_ptr_q;
            logic [WR_Q_BITS:0]     wr_w_cnt_q;
            logic [WR_Q_BITS:0]     wr_b_cnt_q;
            logic                   wr_q_not_full_q;
            logic [WR_Q_BITS:0]     wr_local_b_cnt_q;
            logic                     wr_w_in_burst_q;
            logic [SRAM_ADDR_W-1:0]   wr_w_cur_addr_q;
            logic                     sp_wr_en_q;
            logic                     sp_wr_last_q;
            logic [SP_ADDR_WIDTH-1:0] sp_wr_addr_q;
            logic [BUS_WIDTH-1:0]     sp_wr_data_q;
            logic [15:0]              sp_wr_mask_q;

            wire aw_base_ok   = is_local_base_match(s_axi_awaddr, local_en_q);
            wire aw_offset_ok = is_local_offset_ok(s_axi_awaddr, local_full_64k_q, local_limit_bytes_q, local_end_addr_q);
            wire aw_is_local = aw_base_ok && aw_offset_ok;
            assign m_ext_axi_awvalid = s_axi_awvalid && !(aw_base_ok && aw_offset_ok) && wr_q_not_full_q;
            assign m_ext_axi_awaddr  = s_axi_awaddr;
            assign m_ext_axi_awlen   = s_axi_awlen;
            assign m_ext_axi_awsize  = s_axi_awsize;
            assign m_ext_axi_awburst = s_axi_awburst;
            assign s_axi_awready     = wr_q_not_full_q && ((aw_base_ok && aw_offset_ok) ? 1'b1 : m_ext_axi_awready);

            wire aw_fire = s_axi_awvalid && s_axi_awready;

            // 切断 aw_fire -> W 通道 / o_sp_wr_* 组合旁路，仅由已寄存队列驱动 W 通道
            wire wr_w_has_entry = (wr_w_cnt_q != '0);
            wire wr_w_cur_local = wr_q_local_q[wr_w_ptr_q];
            wire [SRAM_ADDR_W-1:0] wr_w_head_addr = wr_q_addr[wr_w_ptr_q];
            wire [SRAM_ADDR_W-1:0] wr_w_beat_addr =
                wr_w_in_burst_q ? wr_w_cur_addr_q : wr_w_head_addr;

            // PS/SP 共享写总线反压：仅在已寄存写拍 sp_wr_en_q 被 PS 阻塞时保持该拍并拉低 s_axi_wready，
            // i_sp_wr_stall 仅依赖 i_ps_write_en 与寄存地址 sp_wr_addr_q，与 s_axi_wvalid/wready 零组合环。
            wire sp_wr_hold        = sp_wr_en_q && i_sp_wr_stall;

            assign m_ext_axi_wvalid = s_axi_wvalid && wr_w_has_entry && !wr_w_cur_local;
            assign m_ext_axi_wdata  = s_axi_wdata;
            assign m_ext_axi_wstrb  = s_axi_wstrb;
            assign m_ext_axi_wlast  = s_axi_wlast;
            assign s_axi_wready     = wr_w_has_entry && (wr_w_cur_local ? !sp_wr_hold : m_ext_axi_wready);

            wire w_fire            = s_axi_wvalid && s_axi_wready;
            wire w_local_fire      = w_fire && wr_w_cur_local;
            wire w_last_fire       = w_fire && s_axi_wlast;
            wire w_local_last      = w_local_fire && s_axi_wlast;
            wire sp_wr_commit_last = sp_wr_en_q && sp_wr_last_q && !i_sp_wr_stall;

            wire wr_b_has_entry = (wr_b_cnt_q != '0);
            wire wr_b_cur_local = wr_q_local_q[wr_b_ptr_q];
            wire wr_local_b_rdy = wr_b_has_entry && wr_b_cur_local && (wr_local_b_cnt_q != '0);

            assign s_axi_bvalid     = wr_b_has_entry && (wr_b_cur_local ? wr_local_b_rdy : m_ext_axi_bvalid);
            assign s_axi_bresp      = wr_b_cur_local ? 2'b00 : m_ext_axi_bresp;
            assign m_ext_axi_bready = wr_b_has_entry && !wr_b_cur_local && s_axi_bready;

            wire b_fire       = s_axi_bvalid && s_axi_bready;
            wire b_local_fire = b_fire && wr_b_cur_local;

            // 数据阵列独立无异步复位块，消除 Synth 8-7137 / Synth 8-4767
            always_ff @(posedge clk) begin
                if (aw_fire) begin
                    wr_q_addr[wr_aw_ptr_q]  <= s_axi_awaddr[BEAT_SHIFT +: SRAM_ADDR_W];
                end
            end

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    wr_q_local_q     <= '0;
                    wr_aw_ptr_q      <= '0;
                    wr_w_ptr_q       <= '0;
                    wr_b_ptr_q       <= '0;
                    wr_w_cnt_q       <= '0;
                    wr_b_cnt_q       <= '0;
                    wr_q_not_full_q  <= 1'b1;
                    wr_local_b_cnt_q <= '0;
                    wr_w_in_burst_q  <= 1'b0;
                    wr_w_cur_addr_q  <= '0;
                end else begin
                    if (aw_fire) begin
                        wr_q_local_q[wr_aw_ptr_q] <= aw_is_local;
                        wr_aw_ptr_q <= wr_aw_ptr_q + WR_Q_BITS'(1);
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
                        2'b10: begin
                            wr_b_cnt_q      <= wr_b_cnt_q + (WR_Q_BITS+1)'(1);
                            wr_q_not_full_q <= (wr_b_cnt_q != (WR_Q_BITS+1)'(WR_Q_DEPTH - 1));
                        end
                        2'b01: begin
                            wr_b_cnt_q      <= wr_b_cnt_q - (WR_Q_BITS+1)'(1);
                            wr_q_not_full_q <= 1'b1;
                        end
                        default: ;
                    endcase

                    case ({(i_sp_wr_stall ? sp_wr_commit_last : w_local_last), b_local_fire})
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

            logic [RD_Q_DEPTH-1:0]  rd_q_local_q;
            logic                   rd_head_valid_q;
            logic                   rd_head_local_q;
            logic [SRAM_ADDR_W-1:0] rd_q_addr  [0:RD_Q_DEPTH-1];
            logic [7:0]             rd_q_len   [0:RD_Q_DEPTH-1];
            logic [RD_Q_BITS-1:0]   rd_ar_ptr_q;
            logic [RD_Q_BITS-1:0]   rd_r_ptr_q;
            logic [RD_Q_BITS-1:0]   rd_r_next_ptr_q;
            logic [RD_Q_BITS:0]     rd_cnt_q;

            logic                   loc_r_active_q;
            logic [SRAM_ADDR_W-1:0] loc_r_addr_q;
            logic [7:0]             loc_r_rem_q;
            logic                   loc_r_rem_nz_q;
            logic                   loc_r_data_vld_q;
            logic                   loc_r_data_last_q;
            logic                   loc_r_lane_q;

            // 0-cycle AXI4 AR 后向寄存切片（Skid Buffer）：s_axi_arready 纯寄存器输出，彻底切断跨模块 AR 反压关键路径
            logic                      ar_skid_vld_q;
            logic [AXI_ADDR_WIDTH-1:0] ar_skid_addr_q;
            logic [7:0]                ar_skid_len_q;
            logic [2:0]                ar_skid_size_q;
            logic [1:0]                ar_skid_burst_q;

            assign s_axi_arready     = !ar_skid_vld_q;
            wire                       ar_eff_valid = ar_skid_vld_q || s_axi_arvalid;
            wire [AXI_ADDR_WIDTH-1:0]  ar_eff_addr  = ar_skid_vld_q ? ar_skid_addr_q  : s_axi_araddr;
            wire [7:0]                 ar_eff_len   = ar_skid_vld_q ? ar_skid_len_q   : s_axi_arlen;
            wire [2:0]                 ar_eff_size  = ar_skid_vld_q ? ar_skid_size_q  : s_axi_arsize;
            wire [1:0]                 ar_eff_burst = ar_skid_vld_q ? ar_skid_burst_q : s_axi_arburst;

            wire ar_base_ok   = is_local_base_match(ar_eff_addr, local_en_q);
            wire ar_offset_ok = is_local_offset_ok(ar_eff_addr, local_full_64k_q, local_limit_bytes_q, local_end_addr_q);
            wire ar_is_local = ar_base_ok && ar_offset_ok;
            wire rd_q_full   = rd_cnt_q[RD_Q_BITS];

            assign m_ext_axi_arvalid = ar_eff_valid && !(ar_base_ok && ar_offset_ok) && !rd_q_full;
            assign m_ext_axi_araddr  = ar_eff_addr;
            assign m_ext_axi_arlen   = ar_eff_len;
            assign m_ext_axi_arsize  = ar_eff_size;
            assign m_ext_axi_arburst = ar_eff_burst;

            wire ar_eff_ready = !rd_q_full && ((ar_base_ok && ar_offset_ok) ? 1'b1 : m_ext_axi_arready);
            wire ar_fire      = ar_eff_valid && ar_eff_ready;

            wire rd_head_valid = rd_head_valid_q;
            wire rd_head_local = rd_head_local_q;

            assign s_axi_rvalid     = rd_head_valid && (rd_head_local ? loc_r_data_vld_q : m_ext_axi_rvalid);
            assign s_axi_rdata      = rd_head_local ?
                (loc_r_lane_q ? i_sp_rd_data[127:64] : i_sp_rd_data[63:0]) :
                m_ext_axi_rdata;
            assign s_axi_rresp      = rd_head_local ? 2'b00 : m_ext_axi_rresp;
            assign s_axi_rlast      = rd_head_local ? loc_r_data_last_q : m_ext_axi_rlast;
            assign m_ext_axi_rready = rd_head_valid && !rd_head_local && s_axi_rready;

            wire r_fire       = s_axi_rvalid && s_axi_rready;
            wire r_last_fire  = r_fire && s_axi_rlast;
            wire loc_r_accept = loc_r_active_q && loc_r_data_vld_q && s_axi_rready;

            // 彻底切断 ar_fire -> rd_has_next / o_sp_rd_* 组合旁路，仅依赖已寄存队列状态
            wire                 rd_has_next      = (rd_cnt_q > (RD_Q_BITS+1)'(1));
            wire                 rd_next_is_local = rd_q_local_q[rd_r_next_ptr_q];
            wire [SRAM_ADDR_W-1:0] rd_next_addr   = rd_q_addr[rd_r_next_ptr_q];
            wire [7:0]           rd_next_len      = rd_q_len[rd_r_next_ptr_q];
            wire                 ext_r_last_fire  = rd_head_valid && !rd_head_local &&
                                                    m_ext_axi_rvalid && m_ext_axi_rlast && s_axi_rready;

            // 64b -> 128b 桥接控制信号（无独立 sram_mem，与 s_axi_ar* 零组合路径）
            wire sram_use_next = loc_r_active_q ?
                (loc_r_data_vld_q && loc_r_data_last_q && loc_r_accept && rd_has_next && rd_next_is_local) :
                (ext_r_last_fire && rd_has_next && rd_next_is_local);
            wire sram_use_cur  = loc_r_active_q && (!loc_r_data_vld_q || (loc_r_accept && !loc_r_data_last_q && loc_r_rem_nz_q));
            wire sram_use_head = !loc_r_active_q && rd_head_valid && rd_head_local;

            // 地址选择不依赖 rd_next_is_local，避免 rd_q_local -> rd_q_addr 串行两级 RAM32M
            wire sram_addr_pick_next = loc_r_active_q ?
                (loc_r_data_vld_q && loc_r_data_last_q && s_axi_rready) :
                (m_ext_axi_rvalid && m_ext_axi_rlast && s_axi_rready);
            wire [SRAM_ADDR_W-1:0] rd_q_sel_addr = sram_addr_pick_next ? rd_next_addr : rd_q_addr[rd_r_ptr_q];

            wire                   sram_re    = sram_use_next || sram_use_cur || sram_use_head;
            wire [SRAM_ADDR_W-1:0] sram_raddr = (loc_r_active_q && !sram_addr_pick_next) ? loc_r_addr_q : rd_q_sel_addr;

            // 64-bit <-> 128-bit 统一 SRAM 端口驱动
            assign o_sp_rd_en   = sram_re;
            assign o_sp_rd_addr = SP_ADDR_WIDTH'(sram_raddr[SRAM_ADDR_W-1:1]);

            // 本地 SRAM 写端口单拍寄存切分：切断 W 通道至 BRAM DIBDI 跨芯片长路径，并在 sp_wr_hold 时无损保持
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    sp_wr_en_q   <= 1'b0;
                    sp_wr_last_q <= 1'b0;
                end else if (!sp_wr_hold) begin
                    sp_wr_en_q   <= w_local_fire;
                    sp_wr_last_q <= w_local_last;
                end
            end

            always_ff @(posedge clk) begin
                if (!sp_wr_hold && w_local_fire) begin
                    sp_wr_addr_q <= SP_ADDR_WIDTH'(wr_w_beat_addr[SRAM_ADDR_W-1:1]);
                    sp_wr_data_q <= s_axi_wdata;
                    sp_wr_mask_q <= wr_w_beat_addr[0] ? {s_axi_wstrb, 8'h00} : {8'h00, s_axi_wstrb};
                end
            end

            assign o_sp_wr_en   = sp_wr_en_q;
            assign o_sp_wr_addr = sp_wr_addr_q;
            assign o_sp_wr_data = {sp_wr_data_q, sp_wr_data_q};
            assign o_sp_wr_mask = sp_wr_mask_q;

            // 读队列数据阵列独立无异步复位块，消除 Synth 8-7137 / Synth 8-4767
            always_ff @(posedge clk) begin
                if (!ar_skid_vld_q && s_axi_arvalid && !ar_eff_ready) begin
                    ar_skid_addr_q  <= s_axi_araddr;
                    ar_skid_len_q   <= s_axi_arlen;
                    ar_skid_size_q  <= s_axi_arsize;
                    ar_skid_burst_q <= s_axi_arburst;
                end
                if (ar_fire) begin
                    rd_q_addr[rd_ar_ptr_q]  <= ar_eff_addr[BEAT_SHIFT +: SRAM_ADDR_W];
                    rd_q_len[rd_ar_ptr_q]   <= ar_eff_len;
                end
            end

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    ar_skid_vld_q     <= 1'b0;
                    rd_q_local_q      <= '0;
                    rd_head_valid_q   <= 1'b0;
                    rd_head_local_q   <= 1'b0;
                    rd_ar_ptr_q       <= '0;
                    rd_r_ptr_q        <= '0;
                    rd_r_next_ptr_q   <= RD_Q_BITS'(1);
                    rd_cnt_q          <= '0;
                    loc_r_active_q    <= 1'b0;
                    loc_r_addr_q      <= '0;
                    loc_r_rem_q       <= 8'd0;
                    loc_r_rem_nz_q    <= 1'b0;
                    loc_r_data_vld_q  <= 1'b0;
                    loc_r_data_last_q <= 1'b0;
                    loc_r_lane_q      <= 1'b0;
                end else begin
                    if (!ar_skid_vld_q) begin
                        if (s_axi_arvalid && !ar_eff_ready) ar_skid_vld_q <= 1'b1;
                    end else if (ar_eff_ready) begin
                        ar_skid_vld_q <= 1'b0;
                    end

                    if (ar_fire) begin
                        rd_q_local_q[rd_ar_ptr_q] <= ar_is_local;
                        rd_ar_ptr_q <= rd_ar_ptr_q + RD_Q_BITS'(1);
                    end

                    if (r_last_fire) begin
                        rd_r_ptr_q      <= rd_r_next_ptr_q;
                        rd_r_next_ptr_q <= rd_r_next_ptr_q + RD_Q_BITS'(1);
                        if (rd_has_next) begin
                            rd_head_valid_q <= 1'b1;
                            rd_head_local_q <= rd_q_local_q[rd_r_next_ptr_q];
                        end else if (ar_fire) begin
                            rd_head_valid_q <= 1'b1;
                            rd_head_local_q <= ar_is_local;
                        end else begin
                            rd_head_valid_q <= 1'b0;
                        end
                    end else if (!rd_head_valid_q && ar_fire) begin
                        rd_head_valid_q <= 1'b1;
                        rd_head_local_q <= ar_is_local;
                    end

                    case ({ar_fire, r_last_fire})
                        2'b10:   rd_cnt_q <= rd_cnt_q + (RD_Q_BITS+1)'(1);
                        2'b01:   rd_cnt_q <= rd_cnt_q - (RD_Q_BITS+1)'(1);
                        default: ;
                    endcase

                    if (sram_re) begin
                        loc_r_lane_q <= sram_raddr[0];
                        loc_r_addr_q <= sram_raddr + SRAM_ADDR_W'(1);
                    end

                    if (loc_r_active_q) begin
                        if (loc_r_data_vld_q && loc_r_data_last_q && loc_r_accept) begin
                            if (rd_has_next && rd_next_is_local) begin
                                loc_r_active_q    <= 1'b1;
                                loc_r_rem_q       <= rd_next_len;
                                loc_r_rem_nz_q    <= (rd_next_len != 8'd0);
                                loc_r_data_vld_q  <= 1'b1;
                                loc_r_data_last_q <= (rd_next_len == 8'd0);
                            end else begin
                                loc_r_active_q    <= 1'b0;
                                loc_r_rem_nz_q    <= 1'b0;
                                loc_r_data_vld_q  <= 1'b0;
                                loc_r_data_last_q <= 1'b0;
                            end
                        end else if (!loc_r_data_vld_q || loc_r_accept) begin
                            if (loc_r_rem_nz_q) begin
                                loc_r_rem_q       <= loc_r_rem_q - 8'd1;
                                loc_r_rem_nz_q    <= (loc_r_rem_q != 8'd1);
                                loc_r_data_vld_q  <= 1'b1;
                                loc_r_data_last_q <= (loc_r_rem_q == 8'd1);
                            end
                        end
                    end else begin
                        if (rd_head_valid && rd_head_local) begin
                            loc_r_active_q    <= 1'b1;
                            loc_r_rem_q       <= rd_q_len[rd_r_ptr_q];
                            loc_r_rem_nz_q    <= (rd_q_len[rd_r_ptr_q] != 8'd0);
                            loc_r_data_vld_q  <= 1'b1;
                            loc_r_data_last_q <= (rd_q_len[rd_r_ptr_q] == 8'd0);
                        end else if (ext_r_last_fire && rd_has_next && rd_next_is_local) begin
                            loc_r_active_q    <= 1'b1;
                            loc_r_rem_q       <= rd_next_len;
                            loc_r_rem_nz_q    <= (rd_next_len != 8'd0);
                            loc_r_data_vld_q  <= 1'b1;
                            loc_r_data_last_q <= (rd_next_len == 8'd0);
                        end
                    end
                end
            end
        end
    endgenerate
endmodule

`default_nettype wire
