// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// ============================================================================
// 模块名称: conv_im2col_cache
// 功能概述: conv_im2col_frontend 专用时序优化输入缓存引擎（基于 conv_windowed_cache）。
//           - 1-bit PLRU 2-way 组相联（支持 WAYS=1 退化为 Direct-Mapped）。
//           - 0 周期开销时序与面积压缩：
//             1) req_accept_blocked 代数化简，彻底切除 fill_line_addr_q 比较与 fill_retire_direct；
//             2) 3-bit 分组平衡 Tag 比较，避免综合工具级联深层 MUXF7/MUXF8；
//             3) 解耦 valid_q / plru_q 读地址与写使能（独立 meta_rd_set），消除 22 级深路径；
//             4) 并行计算 demand/prefetch 裁剪边界并在末端 2:1 选择，消除 19 级 fill_req_bytes 路径；
//             5) cfg 阶段预计算 end_m_1line_q / end_m_2line_q，消除预取越界加后比路径；
//             6) 控制/有效位与数据/配置/PLRU 寄存器分离，切除数据通路与 PLRU 异步复位，
//                同时按行地址位宽裁剪预取/填充行地址并复用 fill_line_q 派生 set/tag。
// 时钟复位: 单时钟域 clk，异步低有效复位 rst_n。
// 综合说明: 100% ASIC-First 可综合 SystemVerilog，全部端口显式声明 wire。
// ============================================================================
module conv_im2col_cache #(
  parameter int SETS                = 128,
  parameter int WAYS                = 2,
  parameter int LINE_BYTES          = 16,
  parameter int BUS_WIDTH           = 32,
  parameter int READ_WIDTH          = BUS_WIDTH,
  parameter int DMA_MAX_BYTES       = 256 * (BUS_WIDTH / 8),
  parameter int RESPONSE_DEPTH      = 2,
  parameter bit ENABLE_NEXT_USE_OPT = 1'b0,
  parameter bit ENABLE_REFILL_MERGE = 1'b1
) (
  input  wire                   clk,
  input  wire                   rst_n,
  input  wire                   cfg_valid,
  output wire                   cfg_ready,
  input  wire [31:0]            cfg_base,
  input  wire [31:0]            cfg_bytes,
  input  wire                   cfg_bypass,
  input  wire                   cfg_prefetch,
  input  wire                   req_valid,
  output wire                   req_ready,
  input  wire [31:0]            req_addr,
  input  wire [31:0]            req_window_index,
  input  wire                   req_hint_valid,
  input  wire [15:0]            req_hint_key,
  output wire                   rsp_valid,
  input  wire                   rsp_ready,
  output wire [READ_WIDTH-1:0]  rsp_data,
  output wire                   rsp_error,
  output wire                   idle,
  output wire                   arvalid,
  input  wire                   arready,
  output wire [31:0]            araddr,
  output wire [7:0]             arlen,
  output wire [2:0]             arsize,
  output wire [1:0]             arburst,
  input  wire                   rvalid,
  output wire                   rready,
  input  wire [BUS_WIDTH-1:0]   rdata,
  input  wire [1:0]             rresp,
  input  wire                   rlast
);
  // --------------------------------------------------------------------------
  // 1. 局部参数
  // --------------------------------------------------------------------------
  localparam int BUS_BYTES      = BUS_WIDTH / 8;
  localparam int READ_BYTES     = READ_WIDTH / 8;
  localparam int LB             = (LINE_BYTES <= 1) ? 1 : $clog2(LINE_BYTES);
  localparam int LINE_W         = 32 - LB;
  localparam int SW             = (SETS <= 1) ? 1 : $clog2(SETS);
  localparam int TAG_W          = (32 - LB - ((SETS <= 1) ? 0 : SW));
  localparam int WAY_W          = (WAYS <= 1) ? 1 : $clog2(WAYS);
  localparam int WORDS_PER_LINE = LINE_BYTES / 4;
  localparam int WORD_IN_LINE_W = (WORDS_PER_LINE <= 1) ? 1 : $clog2(WORDS_PER_LINE);
  localparam int RAM_DEPTH      = SETS * WORDS_PER_LINE;
  localparam int RAM_AW         = (RAM_DEPTH <= 1) ? 1 : $clog2(RAM_DEPTH);
  localparam int READ_SHIFT     = (READ_BYTES <= 1) ? 0 : $clog2(READ_BYTES);
  localparam int SPAN_OFF_W     = $clog2(LINE_BYTES) + 1;

  wire _unused_compat = (&{1'b0, req_window_index, req_hint_valid, req_hint_key}) &
                        (RESPONSE_DEPTH[0] | ENABLE_NEXT_USE_OPT | ENABLE_REFILL_MERGE);

  // --------------------------------------------------------------------------
  // 2. 配置寄存器与元数据（valid + 1-bit PLRU）
  // --------------------------------------------------------------------------
  logic [31:0] base_q;
  logic [31:0] end_q;
  logic [31:0] end_m_1line_q;
  logic [31:0] end_m_2line_q;
  logic        end_ge_1line_q;
  logic        end_ge_2line_q;
  logic        bypass_q;
  logic        prefetch_q;

  logic [SETS-1:0][WAYS-1:0] valid_q;
  logic [SETS-1:0]           plru_q;

  // --------------------------------------------------------------------------
  // 3. 流水 L1 查表级、解耦出口寄存器与 2 项顺序预取状态
  // --------------------------------------------------------------------------
  logic                  l1_valid_q;
  logic [31:0]           l1_addr_q;
  logic                  l1_in_range_q;
  logic                  l1_pf_next1_ok_q;
  logic                  l1_pf_next2_ok_q;
  logic [WAYS-1:0]       l1_valid_ways_q;
  logic                  l1_plru_q;

  logic                  rsp_valid_q;
  logic [READ_WIDTH-1:0] rsp_data_q;
  logic                  rsp_error_q;

  logic [1:0]              pf_valid_q;
  logic [1:0][LINE_W-1:0]  pf_addr_q;
  logic                    pf_probe_q;
  logic [LINE_W-1:0]       pf_probe_addr_q;
  logic [WAYS-1:0]         pf_probe_valid_ways_q;
  logic                    pf_probe_plru_q;
  logic [LINE_W-1:0]       pf_last_line_q;
  logic                    pf_last_line_valid_q;

  // --------------------------------------------------------------------------
  // 4. 填充引擎状态
  // --------------------------------------------------------------------------
  typedef enum logic [1:0] {
    FILL_IDLE = 2'd0,
    FILL_REQ  = 2'd1,
    FILL_DATA = 2'd2
  } fill_st_t;

  fill_st_t                fill_st_q;
  logic                    fill_for_demand_q;
  logic                    fill_started_demand_q;
  logic                    fill_replay_rd_q;
  logic                    fill_bypass_q;
  logic [LINE_W-1:0]       fill_line_q;
  logic [31:0]             fill_req_addr_q;
  logic [SPAN_OFF_W-1:0]   fill_req_bytes_q;
  logic [WAY_W-1:0]        fill_way_q;
  logic                    fill_err_q;
  logic [READ_WIDTH-1:0]   fill_demand_word_q;

  // 由 fill_line_q 直接切片派生 set 与 tag，省去 28-bit 重复寄存器
  wire [SW-1:0]    fill_set_q = (SETS <= 1) ? SW'(0) : fill_line_q[0 +: SW];
  wire [TAG_W-1:0] fill_tag_q = fill_line_q[LINE_W-1 -: TAG_W];

  logic                  span_req_valid;
  logic                  span_req_ready;
  logic                  span_rsp_valid;
  logic                  span_rsp_ready;
  logic [31:0]           span_rsp_word_addr;
  logic [BUS_WIDTH-1:0]  span_rsp_data;
  logic [BUS_BYTES-1:0]  span_rsp_strb;
  logic                  span_rsp_last;
  logic                  span_rsp_error;

  // --------------------------------------------------------------------------
  // 5. 地址解码与解耦元数据读端口
  // --------------------------------------------------------------------------
  logic [SW-1:0]     req_set;
  logic [RAM_AW-1:0] req_ram_addr;
  logic [SW-1:0]     l1_set;
  logic [TAG_W-1:0]  l1_tag;
  logic [LINE_W-1:0] l1_line_hi;
  logic [31:0]       l1_line_addr;
  logic [SW-1:0]     pf0_set;
  logic [SW-1:0]     pf_probe_set;
  logic [TAG_W-1:0]  pf_probe_tag;
  logic [31:0]       pf_probe_line_addr;

  assign req_set = (SETS <= 1) ? SW'(0) : req_addr[LB +: SW];
  if (WORDS_PER_LINE <= 1) begin : g_req_ram_1w
    assign req_ram_addr = RAM_AW'(req_set);
  end else begin : g_req_ram_mw
    logic [WORD_IN_LINE_W-1:0] req_word_idx;
    if (READ_SHIFT <= 2) begin : g_r32
      assign req_word_idx = req_addr[LB-1:2];
    end else if (LB <= READ_SHIFT) begin : g_r1w
      assign req_word_idx = '0;
    end else begin : g_rwide
      assign req_word_idx = {req_addr[LB-1:READ_SHIFT], {(READ_SHIFT-2){1'b0}}};
    end
    assign req_ram_addr = (SETS <= 1) ? RAM_AW'(req_word_idx) : {req_set, req_word_idx};
  end

  assign l1_set       = (SETS <= 1) ? SW'(0) : l1_addr_q[LB +: SW];
  assign l1_tag       = l1_addr_q[31 -: TAG_W];
  assign l1_line_hi   = l1_addr_q[31:LB];
  assign l1_line_addr = {l1_line_hi, {LB{1'b0}}};

  logic [RAM_AW-1:0] l1_ram_addr;
  if (WORDS_PER_LINE <= 1) begin : g_l1_ram_1w
    assign l1_ram_addr = RAM_AW'(l1_set);
  end else begin : g_l1_ram_mw
    logic [WORD_IN_LINE_W-1:0] l1_word_idx;
    if (READ_SHIFT <= 2) begin : g_l1_r32
      assign l1_word_idx = l1_addr_q[LB-1:2];
    end else if (LB <= READ_SHIFT) begin : g_l1_r1w
      assign l1_word_idx = '0;
    end else begin : g_l1_rwide
      assign l1_word_idx = {l1_addr_q[LB-1:READ_SHIFT], {(READ_SHIFT-2){1'b0}}};
    end
    assign l1_ram_addr = (SETS <= 1) ? RAM_AW'(l1_word_idx) : {l1_set, l1_word_idx};
  end

  assign pf0_set            = (SETS <= 1) ? SW'(0) : pf_addr_q[0][0 +: SW];
  assign pf_probe_set       = (SETS <= 1) ? SW'(0) : pf_probe_addr_q[0 +: SW];
  assign pf_probe_tag       = pf_probe_addr_q[LINE_W-1 -: TAG_W];
  assign pf_probe_line_addr = {pf_probe_addr_q, {LB{1'b0}}};

  // 解耦 L1 元数据读地址：仅依赖 fill_replay_rd_q（寄存器）与 req_set，彻底隔离 tag_rdata -> ram_rd_en_demand
  wire [SW-1:0]   meta_rd_set   = fill_replay_rd_q ? l1_set : req_set;
  wire [WAYS-1:0] meta_valid_rd = valid_q[meta_rd_set];
  wire            meta_plru_rd  = plru_q[meta_rd_set];
  wire [WAYS-1:0] pf_valid_rd   = valid_q[pf0_set];
  wire            pf_plru_rd    = plru_q[pf0_set];

  // Tag RAM 与 Data RAM 接口信号
  logic [WAYS-1:0][TAG_W-1:0]      tag_rdata;
  logic [WAYS-1:0][READ_WIDTH-1:0] data_rdata;
  logic                            ram_rd_en_demand;
  logic                            tag_rd_en_pf;
  logic                            ram_wr_en_any;
  logic [RAM_AW-1:0]               ram_wr_addr;

  // L1 命中与未命中信号
  logic [WAYS-1:0]        l1_way_hit;
  logic                   l1_hit;
  logic [WAY_W-1:0]       l1_hit_way;
  logic [READ_WIDTH-1:0]  l1_hit_data;
  logic                   l1_oob;
  logic                   l1_miss;
  logic                   l1_can_retire_hit;
  logic                   l1_matches_pf_fill;
  logic                   l1_promote_pf;
  logic                   l1_launch_miss;
  logic                   l1_resolved;

  // 预取探针命中信号
  logic [WAYS-1:0]        pf_way_hit;
  logic                   pf_hit;
  logic                   pf_launch;

  // 填充完成写回信号
  logic                  fill_busy;
  logic                  fill_serves_demand;
  logic                  fill_beat_fire;
  logic                  fill_complete;
  logic                  fill_any_err;
  logic                  fill_retire_direct;
  logic                  fill_need_replay;
  logic                  fill_beat_matches_demand;
  logic [READ_WIDTH-1:0] fill_demand_word_nxt;
  logic [READ_WIDTH-1:0] fill_rsp_word;

  assign fill_busy = (fill_st_q != FILL_IDLE);

  // 平衡分组 Tag 比较（每组 <= 3-bit，显式两级 4-input 规约，压缩 l1_addr_q -> req_ready 级数）
  localparam int TAG_GROUPS = (TAG_W + 2) / 3;
  localparam int TAG_HALF   = (TAG_GROUPS + 1) / 2;
  (* keep = "true" *) wire [WAYS-1:0] l1_eq_lo;
  (* keep = "true" *) wire [WAYS-1:0] l1_eq_hi;
  for (genvar w = 0; w < WAYS; w++) begin : g_hit_cmp
    (* keep = "true" *) wire [TAG_GROUPS-1:0] l1_eq_grp;
    logic [TAG_GROUPS-1:0] pf_eq_grp;
    for (genvar g = 0; g < TAG_GROUPS; g++) begin : g_tag_grp
      localparam int LO = g * 3;
      localparam int HI = ((g * 3 + 2) < TAG_W) ? (g * 3 + 2) : (TAG_W - 1);
      assign l1_eq_grp[g] = (tag_rdata[w][HI:LO] == l1_tag[HI:LO]);
      assign pf_eq_grp[g] = (tag_rdata[w][HI:LO] == pf_probe_tag[HI:LO]);
    end
    assign l1_eq_lo[w]   = &l1_eq_grp[TAG_HALF-1:0];
    assign l1_eq_hi[w]   = l1_valid_ways_q[w] && (&l1_eq_grp[TAG_GROUPS-1:TAG_HALF]);
    assign l1_way_hit[w] = l1_eq_lo[w] && l1_eq_hi[w];
    assign pf_way_hit[w] = pf_probe_valid_ways_q[w] && (&pf_eq_grp);
  end

  wire l1_any_way_hit = (WAYS == 1) ? (l1_eq_lo[0] && l1_eq_hi[0]) :
                                      ((l1_eq_lo[0] && l1_eq_hi[0]) || (l1_eq_lo[1] && l1_eq_hi[1]));
  assign l1_oob  = l1_valid_q && !fill_replay_rd_q && !l1_in_range_q;
  assign l1_hit  = l1_valid_q && !fill_replay_rd_q && l1_in_range_q && !bypass_q && l1_any_way_hit;
  assign l1_miss = l1_valid_q && !fill_replay_rd_q && l1_in_range_q && (bypass_q || !l1_any_way_hit);
  assign pf_hit  = |pf_way_hit;

  if (WAYS == 1) begin : g_hit_1w
    assign l1_hit_way  = 1'b0;
    assign l1_hit_data = data_rdata[0];
  end else begin : g_hit_2w
    assign l1_hit_way  = l1_way_hit[1];
    assign l1_hit_data = l1_way_hit[1] ? data_rdata[1] : data_rdata[0];
  end

  // 平衡的 LINE_W 位行地址比较（按 4-bit 分组规约，省去低 LB 位恒零比较）
  localparam int LINE_NIBS     = (LINE_W + 3) / 4;
  localparam int LINE_NIB_HALF = (LINE_NIBS + 1) / 2;
  logic [LINE_NIBS-1:0] line_eq_nib;
  for (genvar nb = 0; nb < LINE_NIBS; nb++) begin : g_line_eq_nib
    localparam int NLO = nb * 4;
    localparam int NHI = ((nb * 4 + 3) < LINE_W) ? (nb * 4 + 3) : (LINE_W - 1);
    assign line_eq_nib[nb] = (fill_line_q[NHI:NLO] == l1_line_hi[NHI:NLO]);
  end
  wire fill_line_eq_l1 = (&line_eq_nib[LINE_NIBS-1:LINE_NIB_HALF]) && (&line_eq_nib[LINE_NIB_HALF-1:0]);

  assign l1_can_retire_hit  = (l1_hit || l1_oob) && (!rsp_valid_q || rsp_ready);
  assign l1_matches_pf_fill = l1_miss && !bypass_q && fill_busy && !fill_for_demand_q && fill_line_eq_l1;
  assign fill_serves_demand = fill_for_demand_q || l1_matches_pf_fill;
  assign l1_promote_pf      = l1_matches_pf_fill && !fill_complete;
  assign l1_launch_miss     = l1_miss && !fill_busy;

  assign span_req_valid = (fill_st_q == FILL_REQ);
  assign span_rsp_ready = (fill_st_q == FILL_DATA) &&
                          !(span_rsp_last && rsp_valid_q && !rsp_ready);
  assign fill_beat_fire = (fill_st_q == FILL_DATA) && span_rsp_valid && span_rsp_ready;
  assign fill_complete  = fill_beat_fire && span_rsp_last;
  assign fill_any_err   = fill_err_q || span_rsp_error;

  assign fill_retire_direct = fill_complete && fill_serves_demand && (fill_started_demand_q || fill_any_err);
  assign fill_need_replay   = fill_complete && fill_serves_demand && !fill_started_demand_q && !fill_any_err;
  assign l1_resolved        = l1_can_retire_hit || fill_retire_direct;

  assign fill_beat_matches_demand = fill_started_demand_q &&
                                    (fill_bypass_q || (span_rsp_word_addr[31:READ_SHIFT] == l1_addr_q[31:READ_SHIFT]));

  always_comb begin
    fill_demand_word_nxt = fill_demand_word_q;
    if (fill_beat_fire && fill_beat_matches_demand) begin
      if (READ_WIDTH <= BUS_WIDTH) begin
        for (int b = 0; b < BUS_BYTES; b++) begin
          if (span_rsp_strb[b]) begin
            fill_demand_word_nxt[b*8 +: 8] = span_rsp_data[b*8 +: 8];
          end
        end
      end else begin
        for (int b = 0; b < BUS_BYTES; b++) begin
          if (span_rsp_strb[b]) begin
            fill_demand_word_nxt[({{(32-READ_SHIFT){1'b0}}, span_rsp_word_addr[READ_SHIFT-1:0]} + b) * 8 +: 8] =
              span_rsp_data[b*8 +: 8];
          end
        end
      end
    end
  end

  assign fill_rsp_word = fill_demand_word_nxt;

  // 代数等价化简的请求接收阻塞条件：
  // fill_retire_direct 仅在 fill_st_q==FILL_DATA && span_rsp_valid 时成立（该项已恒阻塞），
  // 且 l1_matches_pf_fill 成立时 l1_valid_q && !l1_can_retire_hit 已恒阻塞，
  // 因此 req_ready 彻底不依赖 fill_line_eq_l1 / fill_retire_direct / span_rsp_last。
  wire req_ready_base = !fill_replay_rd_q &&
                        !(fill_busy && fill_for_demand_q) &&
                        !((fill_st_q == FILL_DATA) && span_rsp_valid);
  wire l1_retire_or_idle = !l1_valid_q ||
                           ((!rsp_valid_q || rsp_ready) && (!l1_in_range_q || (!bypass_q && l1_any_way_hit)));
  assign req_ready       = req_ready_base && l1_retire_or_idle;
  assign ram_rd_en_demand = req_valid && req_ready;

  wire pf_probe_fire = !fill_busy && !fill_replay_rd_q && !l1_valid_q && !req_valid && !pf_probe_q &&
                       prefetch_q && !bypass_q && pf_valid_q[0];
  assign tag_rd_en_pf = pf_probe_fire;
  assign pf_launch    = pf_probe_q && !pf_hit && !fill_busy && !l1_valid_q;

  assign ram_wr_en_any = fill_beat_fire && !fill_bypass_q && !span_rsp_error;
  if (WORDS_PER_LINE <= 1) begin : g_wr_ram_1w
    assign ram_wr_addr = RAM_AW'(fill_set_q);
  end else begin : g_wr_ram_mw
    assign ram_wr_addr = (SETS <= 1) ? RAM_AW'(span_rsp_word_addr[LB-1:2]) :
                                       {fill_set_q, span_rsp_word_addr[LB-1:2]};
  end

  // --------------------------------------------------------------------------
  // 6. Tag RAM 与 Data RAM 例化
  // --------------------------------------------------------------------------
  wire tag_wr_en_all = fill_complete && !fill_bypass_q && !fill_any_err;

  for (genvar w = 0; w < WAYS; w++) begin : g_way_mem
    logic                  tag_i_wr_en;
    logic                  tag_i_rd_en;
    logic [SW-1:0]         tag_i_rd_addr;
    logic [0:0][TAG_W-1:0] tag_o_rd_data;

    assign tag_i_wr_en   = tag_wr_en_all && (fill_way_q == WAY_W'(w));
    assign tag_i_rd_en   = fill_replay_rd_q || ram_rd_en_demand || tag_rd_en_pf;
    assign tag_i_rd_addr = fill_replay_rd_q ? l1_set : (req_valid ? req_set : pf0_set);
    assign tag_rdata[w]  = tag_o_rd_data[0];

    regfile #(
      .p_data_width (TAG_W),
      .p_depth      (SETS),
      .p_addr_width (SW),
      .p_write_unit (TAG_W),
      .p_read_ports (1),
      .p_sync_read  (1'b1)
    ) u_tag_ram (
      .clk       (clk),
      .i_wr_en   (tag_i_wr_en),
      .i_wr_addr (fill_set_q),
      .i_wr_data (fill_tag_q),
      .i_wr_mask (1'b1),
      .i_rd_en   (tag_i_rd_en),
      .i_rd_addr (tag_i_rd_addr),
      .o_rd_data (tag_o_rd_data)
    );

    logic data_i_wr_en;
    assign data_i_wr_en = ram_wr_en_any && (fill_way_q == WAY_W'(w));

    conv_sdp_ram #(
      .DEPTH       (RAM_DEPTH),
      .AW          (RAM_AW),
      .WRITE_WIDTH (BUS_WIDTH),
      .READ_WIDTH  (READ_WIDTH)
    ) u_data_ram (
      .clk     (clk),
      .rd_en   (fill_replay_rd_q || ram_rd_en_demand),
      .rd_addr (fill_replay_rd_q ? l1_ram_addr : req_ram_addr),
      .rd_data (data_rdata[w]),
      .wr_en   (data_i_wr_en),
      .wr_addr (ram_wr_addr),
      .wr_data (span_rsp_data),
      .wr_strb (span_rsp_strb)
    );
  end

  // --------------------------------------------------------------------------
  // 7. AXI 区间读引擎例化
  // --------------------------------------------------------------------------
  conv_axi_span_reader #(
    .BUS_WIDTH         (BUS_WIDTH),
    .DMA_MAX_BYTES     (DMA_MAX_BYTES),
    .MAX_REQUEST_BYTES (LINE_BYTES)
  ) u_span (
    .clk           (clk),
    .rst_n         (rst_n),
    .req_valid     (span_req_valid),
    .req_ready     (span_req_ready),
    .req_addr      (fill_req_addr_q),
    .req_bytes     (16'(fill_req_bytes_q)),
    .rsp_valid     (span_rsp_valid),
    .rsp_ready     (span_rsp_ready),
    .rsp_word_addr (span_rsp_word_addr),
    .rsp_data      (span_rsp_data),
    .rsp_strb      (span_rsp_strb),
    .rsp_last      (span_rsp_last),
    .rsp_error     (span_rsp_error),
    .arvalid       (arvalid),
    .arready       (arready),
    .araddr        (araddr),
    .arlen         (arlen),
    .arsize        (arsize),
    .arburst       (arburst),
    .rvalid        (rvalid),
    .rready        (rready),
    .rdata         (rdata),
    .rresp         (rresp),
    .rlast         (rlast)
  );

  // --------------------------------------------------------------------------
  // 8. 填充裁剪地址与替换路选择（并行预计算 L1 与 PF 两路裁剪，末端 2:1 选择）
  // --------------------------------------------------------------------------
  logic [WAY_W-1:0]      demand_victim_way;
  logic [WAY_W-1:0]      pf_victim_way;
  logic [31:0]           l1_clip_start_c;
  logic [SPAN_OFF_W-1:0] l1_clip_bytes_c;
  logic [31:0]           pf_clip_start_c;
  logic [SPAN_OFF_W-1:0] pf_clip_bytes_c;
  logic [31:0]           launch_clipped_start;
  logic [SPAN_OFF_W-1:0] launch_clipped_bytes;

  always_comb begin
    logic [31:0]           l1_span_base;
    logic                  l1_clip_s, l1_clip_e;
    logic [SPAN_OFF_W-1:0] l1_s_off, l1_e_off;
    logic                  pf_clip_s, pf_clip_e;
    logic [SPAN_OFF_W-1:0] pf_s_off, pf_e_off;

    if (WAYS == 1) begin
      demand_victim_way = 1'b0;
      pf_victim_way     = 1'b0;
    end else begin
      if (!l1_valid_ways_q[0]) begin
        demand_victim_way = 1'b0;
      end else if (!l1_valid_ways_q[1]) begin
        demand_victim_way = 1'b1;
      end else begin
        demand_victim_way = l1_plru_q;
      end

      if (!pf_probe_valid_ways_q[0]) begin
        pf_victim_way = 1'b0;
      end else if (!pf_probe_valid_ways_q[1]) begin
        pf_victim_way = 1'b1;
      end else begin
        pf_victim_way = pf_probe_plru_q;
      end
    end

    // L1 路径裁剪（仅依赖寄存器 l1_addr_q / base_q / end_q / bypass_q，与 Tag 比较并行）
    l1_span_base = bypass_q ? {l1_addr_q[31:READ_SHIFT], {READ_SHIFT{1'b0}}} : l1_line_addr;
    l1_clip_s    = (l1_span_base < base_q);
    if (bypass_q) begin
      l1_clip_e = (l1_span_base[31:READ_SHIFT] >= end_q[31:READ_SHIFT]);
      l1_s_off  = l1_clip_s ? SPAN_OFF_W'(base_q[READ_SHIFT-1:0]) : '0;
      l1_e_off  = l1_clip_e ? SPAN_OFF_W'(end_q[READ_SHIFT-1:0])  : SPAN_OFF_W'(READ_BYTES);
    end else begin
      l1_clip_e = (l1_line_hi >= end_q[31:LB]);
      l1_s_off  = l1_clip_s ? SPAN_OFF_W'(base_q[LB-1:0]) : '0;
      l1_e_off  = l1_clip_e ? SPAN_OFF_W'(end_q[LB-1:0])  : SPAN_OFF_W'(LINE_BYTES);
    end
    l1_clip_start_c = l1_clip_s ? base_q : l1_span_base;
    l1_clip_bytes_c = l1_e_off - l1_s_off;

    // Prefetch 路径裁剪（仅依赖寄存器 pf_probe_addr_q / base_q / end_q，与 Tag 比较并行）
    pf_clip_s       = (pf_probe_line_addr < base_q);
    pf_clip_e       = (pf_probe_addr_q >= end_q[31:LB]);
    pf_s_off        = pf_clip_s ? SPAN_OFF_W'(base_q[LB-1:0]) : '0;
    pf_e_off        = pf_clip_e ? SPAN_OFF_W'(end_q[LB-1:0])  : SPAN_OFF_W'(LINE_BYTES);
    pf_clip_start_c = pf_clip_s ? base_q : pf_probe_line_addr;
    pf_clip_bytes_c = pf_e_off - pf_s_off;

    // 末端单级 2:1 选择
    launch_clipped_start = l1_launch_miss ? l1_clip_start_c : pf_clip_start_c;
    launch_clipped_bytes = l1_launch_miss ? l1_clip_bytes_c : pf_clip_bytes_c;
  end

  // --------------------------------------------------------------------------
  // 9. 时序状态更新（控制/有效位异步复位；数据/配置/PLRU 无复位压缩 FDCE 与控制集）
  // --------------------------------------------------------------------------
  wire [LINE_W-1:0] pf_next1_line = l1_line_hi + LINE_W'(1);
  wire [LINE_W-1:0] pf_next2_line = l1_line_hi + LINE_W'(2);
  wire              pf_next1_ok   = l1_pf_next1_ok_q;
  wire              pf_next2_ok   = l1_pf_next2_ok_q;
  wire [31:0]       cfg_end_c     = cfg_base + cfg_bytes;

  // 解耦元数据装载与写使能
  wire meta_ld_en      = fill_replay_rd_q || ram_rd_en_demand;
  wire fill_meta_wr_en = fill_complete && !fill_bypass_q && !fill_any_err;
  wire l1_plru_wr_en   = l1_can_retire_hit && l1_hit;

  // 仅对 FSM 状态、有效位、错误标志与缓存 valid_q 保留异步复位
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l1_valid_q            <= 1'b0;
      rsp_valid_q           <= 1'b0;
      rsp_error_q           <= 1'b0;
      pf_valid_q            <= 2'b00;
      pf_probe_q            <= 1'b0;
      pf_last_line_valid_q  <= 1'b0;
      fill_st_q             <= FILL_IDLE;
      fill_for_demand_q     <= 1'b0;
      fill_started_demand_q <= 1'b0;
      fill_replay_rd_q      <= 1'b0;
      fill_err_q            <= 1'b0;
      valid_q               <= '0;
    end else if (cfg_valid && cfg_ready) begin
      l1_valid_q            <= 1'b0;
      rsp_valid_q           <= 1'b0;
      rsp_error_q           <= 1'b0;
      pf_valid_q            <= 2'b00;
      pf_probe_q            <= 1'b0;
      pf_last_line_valid_q  <= 1'b0;
      fill_st_q             <= FILL_IDLE;
      fill_for_demand_q     <= 1'b0;
      fill_started_demand_q <= 1'b0;
      fill_replay_rd_q      <= 1'b0;
      valid_q               <= '0;
    end else begin
      if (rsp_valid_q && rsp_ready) begin
        rsp_valid_q <= 1'b0;
      end

      if (l1_can_retire_hit) begin
        rsp_valid_q <= 1'b1;
        rsp_error_q <= l1_oob;
        if (l1_hit && prefetch_q && pf_last_line_valid_q && (l1_line_hi == pf_last_line_q)) begin
          if (pf_next1_ok) begin
            pf_valid_q[0] <= 1'b1;
          end
        end
      end

      if (fill_replay_rd_q) begin
        fill_replay_rd_q <= 1'b0;
      end

      // 显式定值地址译码更新 valid_q（7-bit 定值比较，消除 CARRY4/MUXF8 链）
      for (int s = 0; s < SETS; s++) begin
        if (fill_meta_wr_en && (fill_set_q == SW'(s))) begin
          if (fill_way_q == '0) begin
            valid_q[s][0] <= 1'b1;
          end else if (WAYS > 1) begin
            valid_q[s][1] <= 1'b1;
          end
        end
      end

      if (fill_complete) begin
        fill_st_q             <= FILL_IDLE;
        fill_for_demand_q     <= 1'b0;
        fill_started_demand_q <= 1'b0;
        if (!fill_bypass_q && !fill_any_err) begin
          if (!fill_serves_demand) begin
            pf_last_line_valid_q <= 1'b1;
          end
        end
        if (fill_retire_direct) begin
          rsp_valid_q <= 1'b1;
          rsp_error_q <= fill_any_err;
        end else if (fill_need_replay) begin
          fill_replay_rd_q <= 1'b1;
        end
      end else if (fill_beat_fire) begin
        if (span_rsp_error) begin
          fill_err_q <= 1'b1;
        end
      end else if ((fill_st_q == FILL_REQ) && span_req_ready) begin
        fill_st_q <= FILL_DATA;
      end

      if (l1_promote_pf) begin
        fill_for_demand_q <= 1'b1;
      end

      if (l1_launch_miss) begin
        fill_st_q             <= FILL_REQ;
        fill_for_demand_q     <= 1'b1;
        fill_started_demand_q <= 1'b1;
        fill_err_q            <= 1'b0;
        if (prefetch_q && !bypass_q) begin
          pf_valid_q[0] <= pf_next1_ok;
          pf_valid_q[1] <= pf_next2_ok;
        end
      end else if (pf_launch) begin
        fill_st_q             <= FILL_REQ;
        fill_for_demand_q     <= 1'b0;
        fill_started_demand_q <= 1'b0;
        fill_err_q            <= 1'b0;
      end

      if (pf_probe_q) begin
        pf_probe_q <= 1'b0;
      end else if (pf_probe_fire) begin
        pf_probe_q    <= 1'b1;
        pf_valid_q[0] <= pf_valid_q[1];
        pf_valid_q[1] <= 1'b0;
      end

      if (ram_rd_en_demand) begin
        l1_valid_q <= 1'b1;
      end else if (l1_resolved) begin
        l1_valid_q <= 1'b0;
      end
    end
  end

  // 数据通路、配置载荷与 PLRU 寄存器（均先写后读，无异步复位，削减 FDCE 与全局复位扇出）
  always_ff @(posedge clk) begin
    if (cfg_valid && cfg_ready) begin
      base_q         <= cfg_base;
      end_q          <= cfg_end_c;
      end_ge_1line_q <= (cfg_end_c >= 32'(LINE_BYTES));
      end_ge_2line_q <= (cfg_end_c >= 32'(2 * LINE_BYTES));
      end_m_1line_q  <= cfg_end_c - 32'(LINE_BYTES);
      end_m_2line_q  <= cfg_end_c - 32'(2 * LINE_BYTES);
      bypass_q       <= cfg_bypass;
      prefetch_q     <= cfg_prefetch && !cfg_bypass;
    end else begin
      if (l1_can_retire_hit) begin
        rsp_data_q <= l1_oob ? '0 : l1_hit_data;
        if (l1_hit && prefetch_q && pf_last_line_valid_q && (l1_line_hi == pf_last_line_q)) begin
          if (pf_next1_ok) begin
            pf_addr_q[0] <= pf_next1_line;
          end
        end
      end

      if (meta_ld_en) begin
        l1_valid_ways_q <= meta_valid_rd;
        l1_plru_q       <= meta_plru_rd;
      end

      // PLRU 仅在双路均有效时参与替换决策，此前必已被填充写更新，无需复位或 cfg 清零
      if (WAYS > 1) begin
        for (int s = 0; s < SETS; s++) begin
          if (fill_meta_wr_en && (fill_set_q == SW'(s))) begin
            plru_q[s] <= ~fill_way_q[0];
          end else if (l1_plru_wr_en && (l1_set == SW'(s))) begin
            plru_q[s] <= ~l1_hit_way[0];
          end
        end
      end

      if (fill_complete) begin
        if (!fill_bypass_q && !fill_any_err) begin
          if (!fill_serves_demand) begin
            pf_last_line_q <= fill_line_q;
          end
        end
        if (fill_retire_direct) begin
          rsp_data_q <= fill_any_err ? '0 : fill_rsp_word;
        end
      end else if (fill_beat_fire) begin
        if (fill_beat_matches_demand) begin
          fill_demand_word_q <= fill_demand_word_nxt;
        end
      end

      if (l1_launch_miss) begin
        fill_bypass_q      <= bypass_q;
        fill_line_q        <= l1_line_hi;
        fill_req_addr_q    <= launch_clipped_start;
        fill_req_bytes_q   <= launch_clipped_bytes;
        fill_way_q         <= demand_victim_way;
        fill_demand_word_q <= '0;
        if (prefetch_q && !bypass_q) begin
          pf_addr_q[0] <= pf_next1_line;
          pf_addr_q[1] <= pf_next2_line;
        end
      end else if (pf_launch) begin
        fill_bypass_q    <= 1'b0;
        fill_line_q      <= pf_probe_addr_q;
        fill_req_addr_q  <= launch_clipped_start;
        fill_req_bytes_q <= launch_clipped_bytes;
        fill_way_q       <= pf_victim_way;
      end

      if (!pf_probe_q && pf_probe_fire) begin
        pf_probe_addr_q       <= pf_addr_q[0];
        pf_probe_valid_ways_q <= pf_valid_rd;
        pf_probe_plru_q       <= pf_plru_rd;
        pf_addr_q[0]          <= pf_addr_q[1];
      end

      if (ram_rd_en_demand) begin
        l1_addr_q        <= req_addr;
        l1_in_range_q    <= (req_addr >= {base_q[31:READ_SHIFT], {READ_SHIFT{1'b0}}}) && (req_addr < end_q);
        l1_pf_next1_ok_q <= end_ge_1line_q && ({req_addr[31:LB], {LB{1'b0}}} < end_m_1line_q);
        l1_pf_next2_ok_q <= end_ge_2line_q && ({req_addr[31:LB], {LB{1'b0}}} < end_m_2line_q);
      end
    end
  end

  assign idle      = !l1_valid_q && !rsp_valid_q && !fill_busy && !fill_replay_rd_q && !pf_probe_q;
  assign cfg_ready = idle;
  assign rsp_valid = rsp_valid_q;
  assign rsp_data  = rsp_data_q;
  assign rsp_error = rsp_error_q;
endmodule

`default_nettype wire
