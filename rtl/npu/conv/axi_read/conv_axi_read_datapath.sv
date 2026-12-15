// -----------------------------------------------------------------------------
// 模块文件: conv_axi_read_datapath.sv
// 功能说明: 卷积 AXI 读通道数据解包与对齐数据通路
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/axi_read/conv_axi_read_mux.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// Shared, ordered AXI read port. GEMM retains its original pipelined path.
// Conv arbitrates one burst at a time between the legacy DMA and input cache.
// Holding the grant before ARREADY guarantees stable AR payload under stalls.
module conv_axi_read_mux #( // 共享两个请求来源的 AXI 读取端口，按突发保存响应归属及等待期间的地址。
    parameter int ADDR_W=32,
    parameter int DATA_W=32
) (
    input wire clk /* 模块工作时钟。 */, rst_n /* 低有效复位输入。 */, enable /* 启用两路按突发仲裁，关闭时直通 A 路。 */,
    input wire a_arvalid /* A 路 DMA 的 AXI 接口：读地址请求有效。 */, output wire a_arready /* A 路 DMA 的 AXI 接口：能够接收读地址请求。 */,
    input wire [ADDR_W-1:0] a_araddr, // A 路 DMA 的 AXI 接口：读事务起始字节地址。
    input wire [7:0] a_arlen, // A 路 DMA 的 AXI 接口：读突发的传输拍数减一。
    input wire [2:0] a_arsize, // A 路 DMA 的 AXI 接口：每拍读取字节数的二进制对数。
    input wire [1:0] a_arburst, // A 路 DMA 的 AXI 接口：读事务的突发类型。
    output wire a_rvalid /* A 路 DMA 的 AXI 接口：返回的读取数据有效。 */, input wire a_rready /* A 路 DMA 的 AXI 接口：能够接收读取响应。 */,
    output wire [DATA_W-1:0] a_rdata, // A 路 DMA 的 AXI 接口：读取响应的数据。
    output wire [1:0] a_rresp /* A 路 DMA 的 AXI 接口：读取响应的状态编码。 */, output wire a_rlast /* A 路 DMA 的 AXI 接口：当前读突发的最后一拍。 */,
    input wire b_arvalid /* B 路输入缓存的 AXI 接口：读地址请求有效。 */, output wire b_arready /* B 路输入缓存的 AXI 接口：能够接收读地址请求。 */,
    input wire [ADDR_W-1:0] b_araddr, // B 路输入缓存的 AXI 接口：读事务起始字节地址。
    input wire [7:0] b_arlen, // B 路输入缓存的 AXI 接口：读突发的传输拍数减一。
    input wire [2:0] b_arsize, // B 路输入缓存的 AXI 接口：每拍读取字节数的二进制对数。
    input wire [1:0] b_arburst, // B 路输入缓存的 AXI 接口：读事务的突发类型。
    output wire b_rvalid /* B 路输入缓存的 AXI 接口：返回的读取数据有效。 */, input wire b_rready /* B 路输入缓存的 AXI 接口：能够接收读取响应。 */,
    output wire [DATA_W-1:0] b_rdata, // B 路输入缓存的 AXI 接口：读取响应的数据。
    output wire [1:0] b_rresp /* B 路输入缓存的 AXI 接口：读取响应的状态编码。 */, output wire b_rlast /* B 路输入缓存的 AXI 接口：当前读突发的最后一拍。 */,
    output wire m_arvalid /* 外部 AXI 接口：读地址请求有效。 */, input wire m_arready /* 外部 AXI 接口：能够接收读地址请求。 */,
    output wire [ADDR_W-1:0] m_araddr, // 外部 AXI 接口：读事务起始字节地址。
    output wire [7:0] m_arlen, // 外部 AXI 接口：读突发的传输拍数减一。
    output wire [2:0] m_arsize, // 外部 AXI 接口：每拍读取字节数的二进制对数。
    output wire [1:0] m_arburst, // 外部 AXI 接口：读事务的突发类型。
    input wire m_rvalid /* 外部 AXI 接口：返回的读取数据有效。 */, output wire m_rready /* 外部 AXI 接口：能够接收读取响应。 */,
    input wire [DATA_W-1:0] m_rdata, // 外部 AXI 接口：读取响应的数据。
    input wire [1:0] m_rresp /* 外部 AXI 接口：读取响应的状态编码。 */, input wire m_rlast /* 外部 AXI 接口：当前读突发的最后一拍。 */,
    output wire idle // 当前没有在途突发或等待接收的已选地址。
);

  logic a_arready_int;
  logic [DATA_W-1:0] a_rdata_int;
  logic a_rlast_int;
  logic [1:0] a_rresp_int;
  logic a_rvalid_int;
  logic b_arready_int;
  logic [DATA_W-1:0] b_rdata_int;
  logic b_rlast_int;
  logic [1:0] b_rresp_int;
  logic b_rvalid_int;
  logic [ADDR_W-1:0] m_araddr_int;
  logic [1:0] m_arburst_int;
  logic [7:0] m_arlen_int;
  logic [2:0] m_arsize_int;
  logic m_arvalid_int;
    logic active, owner, hold_grant, held_owner, prefer_b;
    logic select_b, retire, address_slot;
    assign retire = active && m_rvalid && (owner ? b_rready : a_rready) && m_rlast;
    assign address_slot = !active || retire;
    assign select_b = hold_grant ? held_owner :
                      (b_arvalid && (!a_arvalid || prefer_b));
    // Clients report their pending work separately. This status describes the
    // transactions and stalled address grants retained inside the arbiter.
    assign idle = !active && !hold_grant;
    // 当前模式和响应来源决定返回通道，保持直通模式的就绪传播。
    assign m_rready = !enable ? a_rready : active && (owner ? b_rready : a_rready);
    always_comb begin
        a_arready_int = 1'b0; b_arready_int = 1'b0;
        a_rvalid_int = 1'b0; b_rvalid_int = 1'b0;
        a_rdata_int = m_rdata; b_rdata_int = m_rdata;
        a_rresp_int = m_rresp; b_rresp_int = m_rresp;
        a_rlast_int = m_rlast; b_rlast_int = m_rlast;
        m_arvalid_int = a_arvalid; m_araddr_int = a_araddr;
        m_arlen_int = a_arlen; m_arsize_int = a_arsize; m_arburst_int = a_arburst;
        if (!enable) begin
            a_arready_int = m_arready;
            a_rvalid_int = m_rvalid;
        end else begin
            m_arvalid_int = address_slot && (select_b ? b_arvalid : a_arvalid);
            m_araddr_int = select_b ? b_araddr : a_araddr;
            m_arlen_int = select_b ? b_arlen : a_arlen;
            m_arsize_int = select_b ? b_arsize : a_arsize;
            m_arburst_int = select_b ? b_arburst : a_arburst;
            a_arready_int = address_slot && !select_b && m_arready;
            b_arready_int = address_slot && select_b && m_arready;
            a_rvalid_int = active && !owner && m_rvalid;
            b_rvalid_int = active && owner && m_rvalid;
        end
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active <= 1'b0; owner <= 1'b0;
            hold_grant <= 1'b0; held_owner <= 1'b0; prefer_b <= 1'b0;
        end else if (!enable) begin
            active <= 1'b0; hold_grant <= 1'b0; prefer_b <= 1'b0;
        end else begin
            if (retire) active <= 1'b0;
            if (address_slot && m_arvalid_int) begin
                if (m_arready) begin
                    active <= 1'b1; owner <= select_b;
                    hold_grant <= 1'b0; prefer_b <= !select_b;
                end else begin
                    hold_grant <= 1'b1; held_owner <= select_b;
                end
            end
        end
    end

`ifdef NPU_SIM_ASSERT
    initial begin : check_m_arvalid_stability
        logic stalled;
        logic [$bits({m_araddr_int,m_arlen_int,m_arsize_int,m_arburst_int})-1:0] held_payload;
        stalled=1'b0;
        forever begin
            @(posedge clk);
            if (!rst_n) stalled=1'b0;
            else begin
                if (stalled) assert(m_arvalid_int && {m_araddr_int,m_arlen_int,m_arsize_int,m_arburst_int}==held_payload);
                stalled=m_arvalid_int && !m_arready;
                held_payload={m_araddr_int,m_arlen_int,m_arsize_int,m_arburst_int};
            end
        end
    end
`endif

  assign a_arready = a_arready_int;
  assign a_rdata = a_rdata_int;
  assign a_rlast = a_rlast_int;
  assign a_rresp = a_rresp_int;
  assign a_rvalid = a_rvalid_int;
  assign b_arready = b_arready_int;
  assign b_rdata = b_rdata_int;
  assign b_rlast = b_rlast_int;
  assign b_rresp = b_rresp_int;
  assign b_rvalid = b_rvalid_int;
  assign m_araddr = m_araddr_int;
  assign m_arburst = m_arburst_int;
  assign m_arlen = m_arlen_int;
  assign m_arsize = m_arsize_int;
  assign m_arvalid = m_arvalid_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/axi_read/conv_axi_span_reader.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// Read EXACTLY [req_addr, req_addr+req_bytes), never a surrounding allocation.
// Parameterized AXI4 read master, single outstanding burst, fixed response ID.
// Aligned middle: INCR bursts; unaligned prefix/suffix: byte-sized AXI reads.
// Slave MUST support ARSIZE=0 narrow reads. No unsupported unaligned full-word reads.
module conv_axi_span_reader #( // 读取指定的完整字节区间，将边界与中间数据分别组织为窄读取和递增突发。
  parameter int BUS_WIDTH=32,
  parameter int DMA_MAX_BYTES=256*(BUS_WIDTH/8),
  parameter int MAX_REQUEST_BYTES=65535
) (
  input wire clk /* 模块工作时钟。 */, rst_n /* 低有效复位输入。 */,
  input wire req_valid, // 字节范围读取请求有效。
  output wire req_ready, // 能够接收新的字节范围读取请求。
  input wire [31:0] req_addr, // 所需字节范围的起始地址。
  input wire [15:0] req_bytes, // 本次需要读取的精确字节数。
  output wire rsp_valid, // 本拍范围读取结果有效。
  input wire rsp_ready, // 调用方能够接收本拍结果。
  output wire [31:0] rsp_word_addr, // 返回数据所在总线字的字节地址。
  output wire [BUS_WIDTH-1:0] rsp_data, // 当前返回的总线字数据。
  output wire [BUS_WIDTH/8-1:0] rsp_strb, // 当前总线字中属于请求范围的字节掩码。
  output wire rsp_last /* 当前结果为本次字节范围的最后一拍。 */, rsp_error /* 当前字节范围读取发生协议或地址错误。 */,
  output wire arvalid, // AXI 读取接口：读地址请求有效。
  input wire arready, // AXI 读取接口：能够接收读地址请求。
  output wire [31:0] araddr, // AXI 读取接口：读事务起始字节地址。
  output wire [7:0] arlen, // AXI 读取接口：读突发的传输拍数减一。
  output wire [2:0] arsize, // AXI 读取接口：每拍读取字节数的二进制对数。
  output wire [1:0] arburst, // AXI 读取接口：读事务的突发类型。
  input wire rvalid, // AXI 读取接口：返回的读取数据有效。
  output wire rready, // AXI 读取接口：能够接收读取响应。
  input wire [BUS_WIDTH-1:0] rdata, // AXI 读取接口：读取响应的数据。
  input wire [1:0] rresp, // AXI 读取接口：读取响应的状态编码。
  input wire rlast // AXI 读取接口：当前读突发的最后一拍。
);
  localparam int BUS_BYTES=BUS_WIDTH/8;
  localparam int BUS_SHIFT=$clog2(BUS_BYTES);
  // Prefix and suffix transfers consume one byte at a time. The counter
  // represents the exact span and a full bus beat without adding padding.
  localparam int SPAN_W=$clog2(MAX_REQUEST_BYTES+1);
  localparam int COUNT_W=SPAN_W>BUS_SHIFT ? SPAN_W : BUS_SHIFT+1;
  localparam int WORD_W=COUNT_W-BUS_SHIFT;
  localparam int MAX_SPAN_BEATS=MAX_REQUEST_BYTES/BUS_BYTES;
  localparam int BURST_LIMIT=MAX_SPAN_BEATS<DMA_MAX_BYTES/BUS_BYTES ?
      MAX_SPAN_BEATS : DMA_MAX_BYTES/BUS_BYTES;
  localparam int BEAT_W=BURST_LIMIT<2 ? 1 : $clog2(BURST_LIMIT+1);
  localparam int p_page_low_width = BEAT_W + BUS_SHIFT < 12 ? BEAT_W + BUS_SHIFT : 12;
  `ifdef NPU_SIM_ASSERT
initial begin
    if (DMA_MAX_BYTES < BUS_BYTES || DMA_MAX_BYTES > 256*BUS_BYTES ||
        (DMA_MAX_BYTES & (DMA_MAX_BYTES - 1)) != 0)
      $fatal(1, "DMA_MAX_BYTES must contain a power-of-two count of 1 through 256 complete AXI beats");
    if (MAX_REQUEST_BYTES < 1 || MAX_REQUEST_BYTES > 65535)
      $fatal(1, "MAX_REQUEST_BYTES must be in [1,65535]");
  end
`endif

  typedef enum logic [1:0] {IDLE, PREP, AR, DATA} st_t;
  st_t state;
  logic [31:0] cursor;
  logic [COUNT_W-1:0] left_bytes;
  logic [BEAT_W-1:0] beats_left;
  logic [BUS_SHIFT:0] beat_bytes;
  logic [1:0][11:0] candidate_addr;
  logic [1:0][COUNT_W-1:0] candidate_bytes;
  logic [1:0][BEAT_W-1:0] candidate_beats;
  logic [1:0][7:0] candidate_arlen;
  logic finishing_span, forward_ar;
  logic [31:0] cursor_increment, cursor_advance;
  logic [16:0] cursor_low_sum, cursor_high_zero, cursor_high_one;
  logic [31:0] araddr_q;
  logic [7:0] arlen_q;
  logic [2:0] arsize_q;
  // 高半地址的两种进位结果并行计算，低半进位仅选择最终高半地址。
  assign cursor_increment = 32'(beat_bytes);
  assign cursor_low_sum = {1'b0, cursor[15:0]} + {1'b0, cursor_increment[15:0]};
  assign cursor_high_zero = {1'b0, cursor[31:16]} + {1'b0, cursor_increment[31:16]};
  assign cursor_high_one = {1'b0, cursor[31:16]} + {1'b0, cursor_increment[31:16]} + 17'd1;
  assign cursor_advance = {cursor_low_sum[16] ? cursor_high_one[15:0] : cursor_high_zero[15:0],
                           cursor_low_sum[15:0]};
  assign candidate_addr[0] = req_addr[11:0];
  assign candidate_addr[1] = cursor[11:0];
  assign candidate_bytes[0] = COUNT_W'(req_bytes);
  assign candidate_bytes[1] = left_bytes;
  // 新请求与当前区间分别计算页余量和突发长度，返回握手仅选择已计算的结果。
  for (genvar candidate = 0; candidate < 2; candidate++) begin : g_burst_candidate
    logic [WORD_W-1:0] nwords;
    logic [BEAT_W-1:0] burst_beats;
    logic [p_page_low_width:0] page_low_bytes;
    logic [BEAT_W:0] page_low_words;
    logic near_page_end;
    assign nwords = WORD_W'(candidate_bytes[candidate] >> BUS_SHIFT);
    // 低位减法保留扩展位，覆盖窄读取产生的非整字页余量。
    assign page_low_bytes = {1'b1, {p_page_low_width{1'b0}}} -
        {1'b0, candidate_addr[candidate][p_page_low_width-1:0]};
    assign page_low_words = (BEAT_W+1)'(page_low_bytes >> BUS_SHIFT);
    if (p_page_low_width < 12) begin : g_page_prefix
      assign near_page_end = &candidate_addr[candidate][11:p_page_low_width];
    end else begin : g_complete_page
      assign near_page_end = 1'b1;
    end
    if (BURST_LIMIT == (1<<WORD_W)-1) begin : g_full_word_range
      assign burst_beats = BEAT_W'(nwords);
    end else begin : g_limited_word_range
      assign burst_beats = nwords>WORD_W'(BURST_LIMIT) ? BEAT_W'(BURST_LIMIT) : BEAT_W'(nwords);
    end
    assign candidate_beats[candidate] = near_page_end && {1'b0, burst_beats} > page_low_words ?
        BEAT_W'(page_low_words) : burst_beats;
    logic [BEAT_W-1:0] page_word_complement;
    logic [7:0] page_arlen, burst_arlen;
    // 页末突发编码与请求突发编码并行准备，长度选择后直接保存编码。
    // 非整字起点的页余量向下取整，保留窄读取所需的边界行为。
    assign page_word_complement = BEAT_W'({~candidate_addr[candidate][p_page_low_width-1:BUS_SHIFT]});
    assign page_arlen = candidate_addr[candidate][BUS_SHIFT-1:0] == 0 ?
        8'(page_word_complement) : 8'((BEAT_W+1)'(page_word_complement) - 1'b1);
    assign burst_arlen = 8'(burst_beats - 1'b1);
    always_comb begin
      candidate_arlen[candidate] = near_page_end && {1'b0, burst_beats} > page_low_words ?
          page_arlen : burst_arlen;
`ifndef SYNTHESIS
      if ((^{candidate_addr[candidate], candidate_bytes[candidate]}) === 1'bx)
        candidate_arlen[candidate] = 8'(candidate_beats[candidate] - 1'b1);
`endif
    end
  end
  assign finishing_span = rsp_valid && rsp_ready && rsp_last;
  assign req_ready = state == IDLE || finishing_span;
  assign forward_ar = finishing_span && req_valid;
  assign arvalid = state == AR || forward_ar;
  assign araddr = forward_ar ? req_addr : araddr_q;
  assign arlen = forward_ar ?
    ((req_addr[BUS_SHIFT-1:0] != 0 || req_bytes < 16'(BUS_BYTES)) ? 8'd0 : candidate_arlen[0]) : arlen_q;
  assign arsize = forward_ar ?
    ((req_addr[BUS_SHIFT-1:0] != 0 || req_bytes < 16'(BUS_BYTES)) ? 3'd0 : 3'(BUS_SHIFT)) : arsize_q;
  assign arburst = 2'b01;
  assign rsp_valid = state == DATA && rvalid;
  assign rready = state == DATA && rsp_ready;
  assign rsp_word_addr = {cursor[31:BUS_SHIFT],{BUS_SHIFT{1'b0}}};
  assign rsp_data = rdata;
  assign rsp_strb = (beat_bytes == (BUS_SHIFT+1)'(BUS_BYTES)) ? {BUS_BYTES{1'b1}} : (BUS_BYTES'(1) << cursor[BUS_SHIFT-1:0]);
  assign rsp_last = (left_bytes == COUNT_W'(beat_bytes));
  assign rsp_error = (rresp != 2'b00) || (rlast != (beats_left == 1));
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= IDLE; cursor <= 0; left_bytes <= 0; beats_left <= 0;
      beat_bytes <= 0; araddr_q <= 0; arlen_q <= 0; arsize_q <= 0;
    end else begin
      if (req_valid && req_ready) begin
          cursor <= req_addr; left_bytes <= COUNT_W'(req_bytes); araddr_q <= req_addr;
          if (req_addr[BUS_SHIFT-1:0] != 0 || req_bytes < 16'(BUS_BYTES)) begin
            arsize_q <= 0; arlen_q <= 0; beats_left <= 1; beat_bytes <= 1;
          end else begin
            arsize_q <= 3'(BUS_SHIFT); arlen_q <= candidate_arlen[0];
            beats_left <= candidate_beats[0]; beat_bytes <= (BUS_SHIFT+1)'(BUS_BYTES);
          end
          state <= forward_ar && arready ? DATA : AR;
      end else case (state)
        IDLE: ;
        PREP: begin
          araddr_q <= cursor;
          if (cursor[BUS_SHIFT-1:0] != 0 || left_bytes < COUNT_W'(BUS_BYTES)) begin
            arsize_q <= 0; arlen_q <= 0; beats_left <= 1; beat_bytes <= 1;
          end else begin
            arsize_q <= 3'(BUS_SHIFT); arlen_q <= candidate_arlen[1];
            beats_left <= candidate_beats[1]; beat_bytes <= (BUS_SHIFT+1)'(BUS_BYTES);
          end
          state <= AR;
        end
        AR: if (arready) state <= DATA;
        DATA: if (rvalid && rready) begin
          cursor <= cursor_advance;
          left_bytes <= left_bytes - COUNT_W'(beat_bytes);
          beats_left <= beats_left - 1'b1;
          if (left_bytes == COUNT_W'(beat_bytes)) state <= IDLE;
          else if (beats_left == 1) state <= PREP;
        end
        default: state <= IDLE;
      endcase
    end
  end
`ifdef NPU_SIM_ASSERT
  initial forever @(posedge clk) if (rst_n) begin
    if (req_valid && req_ready) assert (req_bytes != 0);
    if (rvalid && rready) assert (rlast == (beats_left == 1));
    if (arvalid) assert ({1'b0,araddr[11:0]} + (({5'b0,arlen}+1) << arsize) <= 4096);
  end
  generate if (MAX_REQUEST_BYTES < 65535) begin : g_request_bounds
    initial forever @(posedge clk) if (rst_n && req_valid && req_ready)
      assert (req_bytes<=16'(MAX_REQUEST_BYTES));
  end endgenerate
`endif
endmodule

`default_nettype wire
