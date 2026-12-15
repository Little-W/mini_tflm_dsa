// -----------------------------------------------------------------------------
// 模块文件: axi_linear_block_dma.sv
// 功能说明: 线性突发 AXI 块 DMA 引擎
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/dma/block/axi_write_page_guard.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 页内突发保持 AW/W/B 直接传递。跨页突发等待先前响应完成后，
// 按页拆分物理突发，并向原始 DMA 命令返回一次合并响应。
module axi_write_page_guard #(
    parameter int ADDR_W=32, DATA_W=32, WRITE_OUTSTANDING=4
) (
    input wire clk /* 工作时钟 */, rst_n /* 低有效复位 */,
    input wire s_awvalid /* 客户端 AXI：写地址请求有效 */, output wire s_awready /* 客户端 AXI：可接收写地址请求 */,
    input wire [ADDR_W-1:0] s_awaddr /* 客户端 AXI：写突发首字节地址 */,
    input wire [7:0] s_awlen /* 客户端 AXI：写突发传输拍数减一 */,
    input wire [2:0] s_awsize /* 客户端 AXI：每个写数据拍字节数的二进制对数 */,
    input wire [1:0] s_awburst /* 客户端 AXI：写突发地址递增类型 */,
    input wire s_wvalid /* 客户端 AXI：写数据有效 */, output wire s_wready /* 客户端 AXI：可接收写数据 */,
    input wire [DATA_W-1:0] s_wdata /* 客户端 AXI：待写入的总线数据 */,
    input wire [DATA_W/8-1:0] s_wstrb /* 客户端 AXI：写数据逐字节使能 */,
    input wire s_wlast /* 客户端 AXI：当前写突发的最后一个数据拍 */,
    output wire s_bvalid /* 客户端 AXI：写响应有效 */, input wire s_bready /* 客户端 AXI：可接收写响应 */,
    output wire [1:0] s_bresp /* 客户端 AXI：写响应状态码 */,
    output wire m_awvalid /* 存储侧 AXI：写地址请求有效 */, input wire m_awready /* 存储侧 AXI：可接收写地址请求 */,
    output wire [ADDR_W-1:0] m_awaddr /* 存储侧 AXI：写突发首字节地址 */,
    output wire [7:0] m_awlen /* 存储侧 AXI：写突发传输拍数减一 */,
    output wire [2:0] m_awsize /* 存储侧 AXI：每个写数据拍字节数的二进制对数 */,
    output wire [1:0] m_awburst /* 存储侧 AXI：写突发地址递增类型 */,
    output wire m_wvalid /* 存储侧 AXI：写数据有效 */, input wire m_wready /* 存储侧 AXI：可接收写数据 */,
    output wire [DATA_W-1:0] m_wdata /* 存储侧 AXI：待写入的总线数据 */,
    output wire [DATA_W/8-1:0] m_wstrb /* 存储侧 AXI：写数据逐字节使能 */,
    output wire m_wlast /* 存储侧 AXI：当前写突发的最后一个数据拍 */,
    input wire m_bvalid /* 存储侧 AXI：写响应有效 */, output wire m_bready /* 存储侧 AXI：可接收写响应 */,
    input wire [1:0] m_bresp /* 存储侧 AXI：写响应状态码 */,
    output wire idle /* 当前没有待发送的拆分写请求或待接收写响应 */
);

  logic [ADDR_W-1:0] m_awaddr_int;
  logic [1:0] m_awburst_int;
  logic [7:0] m_awlen_int;
  logic [2:0] m_awsize_int;
  logic m_awvalid_int;
  logic m_bready_int;
  logic [DATA_W-1:0] m_wdata_int;
  logic m_wlast_int;
  logic [DATA_W/8-1:0] m_wstrb_int;
  logic m_wvalid_int;
  logic s_awready_int;
  logic [1:0] s_bresp_int;
  logic s_bvalid_int;
  logic s_wready_int;
    localparam int BYTES=DATA_W/8;
    localparam int SIZE=$clog2(BYTES);
    localparam int OUTS_W=WRITE_OUTSTANDING<2 ? 1 : $clog2(WRITE_OUTSTANDING+1);
    typedef enum logic [2:0] {DIRECT, ADDRESS, DATA, RESPONSE, COMPLETE} state_t;
    state_t state;
    logic [OUTS_W-1:0] direct_outstanding;
    logic [OUTS_W-1:0] direct_data_outstanding;
    logic [ADDR_W-1:0] address_q;
    logic [8:0] remaining_q, segment_left_q, segment_beats;
    logic [12:0] page_beats;
    logic [1:0] response_q;
    logic page_local;
    logic [ADDR_W-1:0] address_nxt;
    wire direct_aw = state == DIRECT && page_local && s_awvalid && m_awready;
    wire direct_b = state == DIRECT && m_bvalid && s_bready;
    wire direct_last = state == DIRECT && direct_data_outstanding != 0 &&
                       s_wvalid && m_wready && s_wlast;

    // 页内字序号与剩余拍数并行相加，越过页末时直接构造截短后的地址。
    // 非整字地址保留最低字节位，分页计算仍取完整总线拍数。
    if (SIZE < 12 && ADDR_W >= 12) begin : g_page_words
        localparam int p_word_bits = 12 - SIZE;
        localparam int p_sum_bits = p_word_bits > 9 ? p_word_bits + 1 : 10;
        logic [p_sum_bits-1:0] word_sum;
        logic [p_word_bits:0] word_space;
        logic unaligned, reaches_page;
        logic [11:0] offset_nxt;

        if (SIZE == 0) begin : g_byte_bus
            assign unaligned = 1'b0;
        end else begin : g_word_bus
            assign unaligned = |address_q[SIZE-1:0];
            assign offset_nxt[SIZE-1:0] = address_q[SIZE-1:0];
        end
        assign word_sum = p_sum_bits'(address_q[11:SIZE]) + p_sum_bits'(remaining_q);
        assign word_space = {1'b0, ~address_q[11:SIZE]} + (p_word_bits+1)'(!unaligned);
        assign reaches_page = (|word_sum[p_sum_bits-1:p_word_bits]) ||
            (unaligned && (&word_sum[p_word_bits-1:0]));
        assign page_beats = 13'(word_space);
        assign segment_beats = reaches_page ? 9'(word_space) : remaining_q;
        assign offset_nxt[11:SIZE] = reaches_page ?
            {p_word_bits{unaligned}} : word_sum[p_word_bits-1:0];
        if (ADDR_W > 12) begin : g_page_number
            logic [ADDR_W-13:0] page_nxt;
            logic unused_page_carry;
            assign {unused_page_carry, page_nxt} =
                {1'b0, address_q[ADDR_W-1:12]} + (ADDR_W-11)'(1);
            assign address_nxt = {
                (reaches_page && !unaligned) ? page_nxt : address_q[ADDR_W-1:12],
                offset_nxt
            };
        end else begin : g_page_only
            assign address_nxt = offset_nxt;
        end
    end else begin : g_wide_transfer
        assign page_beats = (13'd4096 - {1'b0,address_q[11:0]}) >> SIZE;
        assign segment_beats = 13'(remaining_q) < page_beats ? remaining_q : 9'(page_beats);
        assign address_nxt = address_q + (ADDR_W'(segment_beats) << SIZE);
    end

    // 长度字段与页内剩余字数并行比较，最高地址组独立判断是否保留整页余量。
    if (SIZE <= 4 && ADDR_W >= 12) begin : g_direct_page
        localparam int p_word_bits = 12 - SIZE;
        logic [p_word_bits:0] last_word;
        logic [7:0] remaining_words;
        logic unaligned, upper_full;
        logic [2:0] length_less, length_equal;
        logic lower_allowed;
        if (SIZE == 0) begin : g_byte_bus
            assign unaligned = 1'b0;
        end else begin : g_word_bus
            assign unaligned = |s_awaddr[SIZE-1:0];
        end
        if (SIZE < 4) begin : g_upper_words
            assign upper_full = &s_awaddr[11:SIZE+8];
        end else begin : g_full_length
            assign upper_full = 1'b1;
        end
        assign remaining_words = ~s_awaddr[SIZE+:8];
        for (genvar group_index = 0; group_index < 3; group_index++) begin : g_length
            localparam int p_low = group_index * 3;
            localparam int p_bits = group_index == 2 ? 2 : 3;
            assign length_less[group_index] =
                s_awlen[p_low+:p_bits] < remaining_words[p_low+:p_bits];
            assign length_equal[group_index] =
                s_awlen[p_low+:p_bits] == remaining_words[p_low+:p_bits];
        end
        assign lower_allowed = length_less[0] || (length_equal[0] && !unaligned);
        always_comb begin
            page_local = !upper_full || length_less[2] ||
                (length_equal[2] && length_less[1]) ||
                (length_equal[2] && length_equal[1] && lower_allowed);
`ifndef SYNTHESIS
            // 四态输入采用完整模加表达式，保留部分未知地址的传播结果。
            if ((^{s_awaddr[11:0], s_awlen}) === 1'bx)
                page_local = !(last_word[p_word_bits] ||
                    (unaligned && (&last_word[p_word_bits-1:0])));
`endif
        end
        assign last_word = (p_word_bits+1)'(s_awaddr[11:SIZE]) + (p_word_bits+1)'(s_awlen);
    end else begin : g_direct_wide_transfer
        assign page_local = ({1'b0,s_awaddr[11:0]} + ((13'(s_awlen)+13'd1)<<SIZE)) <= 13'd4096;
    end

    always_comb begin
        s_awready_int = page_local ? m_awready : direct_outstanding == 0;
        m_awvalid_int = s_awvalid && page_local;
        m_awaddr_int = s_awaddr; m_awlen_int = s_awlen;
        m_awsize_int = s_awsize; m_awburst_int = s_awburst;
        s_wready_int = m_wready && direct_data_outstanding != 0;
        m_wvalid_int = s_wvalid && direct_data_outstanding != 0;
        m_wdata_int = s_wdata; m_wstrb_int = s_wstrb; m_wlast_int = s_wlast;
        s_bvalid_int = m_bvalid; s_bresp_int = m_bresp; m_bready_int = s_bready;
        if (state != DIRECT) begin
            s_awready_int = 1'b0;
            m_awvalid_int = state == ADDRESS;
            m_awaddr_int = address_q; m_awlen_int = 8'(segment_beats-9'd1);
            m_awsize_int = 3'(SIZE); m_awburst_int = 2'b01;
            s_wready_int = state == DATA && m_wready;
            m_wvalid_int = state == DATA && s_wvalid;
            m_wlast_int = segment_left_q == 1;
            s_bvalid_int = state == COMPLETE; s_bresp_int = response_q;
            m_bready_int = state == RESPONSE;
        end
    end
    assign idle = state == DIRECT && direct_outstanding == 0;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= DIRECT; direct_outstanding <= '0; direct_data_outstanding <= '0; address_q <= '0;
            remaining_q <= '0; segment_left_q <= '0; response_q <= '0;
        end else begin
            case ({direct_aw,direct_b})
                2'b10: direct_outstanding <= direct_outstanding + 1'b1;
                2'b01: direct_outstanding <= direct_outstanding - 1'b1;
                default: ;
            endcase
            case ({direct_aw,direct_last})
                2'b10: direct_data_outstanding <= direct_data_outstanding + 1'b1;
                2'b01: direct_data_outstanding <= direct_data_outstanding - 1'b1;
                default: ;
            endcase
            case (state)
                DIRECT: if (s_awvalid && s_awready_int && !page_local) begin
                    address_q <= s_awaddr; remaining_q <= {1'b0,s_awlen}+9'd1;
                    response_q <= 2'b00; state <= ADDRESS;
                end
                ADDRESS: if (m_awready) begin
                    segment_left_q <= segment_beats;
                    address_q <= address_nxt;
                    state <= DATA;
                end
                DATA: if (s_wvalid && m_wready) begin
                    remaining_q <= remaining_q - 9'd1;
                    segment_left_q <= segment_left_q - 9'd1;
                    if (segment_left_q == 1) state <= RESPONSE;
                end
                RESPONSE: if (m_bvalid) begin
                    if (m_bresp != 0 && response_q == 0) response_q <= m_bresp;
                    state <= remaining_q == 0 ? COMPLETE : ADDRESS;
                end
                COMPLETE: if (s_bready) state <= DIRECT;
                default: state <= DIRECT;
            endcase
        end
    end

`ifdef NPU_SIM_ASSERT
    initial begin : check_m_awvalid_stability
        logic stalled;
        logic [$bits({m_awaddr_int,m_awlen_int,m_awsize_int,m_awburst_int})-1:0] held_payload;
        stalled=1'b0;
        forever begin
            @(posedge clk);
            if (!rst_n) stalled=1'b0;
            else begin
                if (stalled) assert(m_awvalid_int && {m_awaddr_int,m_awlen_int,m_awsize_int,m_awburst_int}==held_payload);
                stalled=m_awvalid_int && !m_awready;
                held_payload={m_awaddr_int,m_awlen_int,m_awsize_int,m_awburst_int};
            end
        end
    end
    initial begin : check_m_wvalid_stability
        logic stalled;
        logic [$bits({m_wdata_int,m_wstrb_int,m_wlast_int})-1:0] held_payload;
        stalled=1'b0;
        forever begin
            @(posedge clk);
            if (!rst_n) stalled=1'b0;
            else begin
                if (stalled) assert(m_wvalid_int && {m_wdata_int,m_wstrb_int,m_wlast_int}==held_payload);
                stalled=m_wvalid_int && !m_wready;
                held_payload={m_wdata_int,m_wstrb_int,m_wlast_int};
            end
        end
    end
    initial begin : check_s_bvalid_stability
        logic stalled;
        logic [$bits(s_bresp_int)-1:0] held_payload;
        stalled=1'b0;
        forever begin
            @(posedge clk);
            if (!rst_n) stalled=1'b0;
            else begin
                if (stalled) assert(s_bvalid_int && s_bresp_int==held_payload);
                stalled=s_bvalid_int && !s_bready;
                held_payload=s_bresp_int;
            end
        end
    end
    initial forever @(posedge clk) if (rst_n) begin
        assert(direct_outstanding <= OUTS_W'(WRITE_OUTSTANDING));
        assert(direct_data_outstanding <= direct_outstanding);
        if (direct_b) assert(direct_outstanding != 0 || direct_aw);
        if (state != DIRECT) assert(direct_outstanding == 0 && direct_data_outstanding == 0);
        if (s_awvalid && s_awready_int)
            assert(s_awsize == 3'(SIZE) && (s_awaddr & ADDR_W'(BYTES-1)) == 0 && s_awburst == 2'b01);
        if (state == DATA && s_wvalid && s_wready_int)
            assert(s_wlast == (remaining_q == 1));
        if (m_awvalid_int && m_awready)
            assert(({1'b0,m_awaddr_int[11:0]} + ((13'(m_awlen_int)+13'd1)<<SIZE)) <= 13'd4096);
    end
`endif

  assign m_awaddr = m_awaddr_int;
  assign m_awburst = m_awburst_int;
  assign m_awlen = m_awlen_int;
  assign m_awsize = m_awsize_int;
  assign m_awvalid = m_awvalid_int;
  assign m_bready = m_bready_int;
  assign m_wdata = m_wdata_int;
  assign m_wlast = m_wlast_int;
  assign m_wstrb = m_wstrb_int;
  assign m_wvalid = m_wvalid_int;
  assign s_awready = s_awready_int;
  assign s_bresp = s_bresp_int;
  assign s_bvalid = s_bvalid_int;
  assign s_wready = s_wready_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/block/axi_linear_block_dma.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 模块名称：axi_linear_block_dma
// 模块功能：AXI4 线性块传输 DMA 引擎，读通道与写通道独立并行工作。
//   - 读通道按序维护命令上下文队列，支持跨字对齐、行合并及 4 KiB 页边界拆分，
//     输出解包后的有符号张量元素流与原始总线数据流；
//   - 写通道接收上游数据流，处理非对齐字节移位、4 KiB 边界分段及中止后安全排空。
// 时钟与复位：单时钟域 `clk` 上升沿触发，同步低有效复位 `rst_n`。
// 关键时序优化：
//   1. 32 位地址更新路径采用 16+16 位进位选择加法结构，将进位链深度由 8 级压缩至 4 级；
//   2. 读命令末次 AR 判定（rd_issue_all_rows_q）与读响应前拍计数（rd_rsp_prev_beat_cnt）
//      寄存化，消除长控制锥与响应减一组合链；
//   3. 读规划 4 KiB 页边界检查改用低 8 位并行求和与低位补码计算；
//   4. 写命令/写数据通道直接寄存当前分段地址、页内偏移与剩余末拍数，消除实时地址加法与重复比较；
//   5. 多行连续合并节拍计算拆分为单拍快路径与两拍 8x8 部分积流水（`RD_ISSUE_MERGE_LO/HI`），
//      彻底消除 Vivado 150 MHz 实测关键路径（`rd_rows_to_read -> rd_merged_beats -> rd_plan_remaining_reg/D`）。
module axi_linear_block_dma #(
    parameter int unsigned DATA_WIDTH   = 16,
    parameter int unsigned SIZE         = 16,
    parameter int unsigned BUS_WIDTH    = 32,
    parameter int unsigned REG_WIDTH    = 32,
    parameter int unsigned CACHE_BLOCKS = 4,
    parameter int unsigned DMA_MAX_BYTES = 256 * (BUS_WIDTH / 8),
    parameter int unsigned READ_OUTSTANDING = 4,
    parameter int unsigned RD_CONTEXT_DEPTH = 4,
    parameter int unsigned RD_TAG_WIDTH = 3,
    parameter int unsigned WRITE_OUTSTANDING = READ_OUTSTANDING
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,
    input wire abort /* 中止当前传输并清空未完成命令状态 */,

    // 块读取命令
    input wire rd_start /* 块读取：启动本次块传输 */,
    output wire rd_start_ready /* 读命令队列可接收新命令 */,
    input wire [RD_TAG_WIDTH-1:0]                 rd_tag /* 读命令携带的客户端标签 */,
    output wire [RD_TAG_WIDTH-1:0]                 rd_response_tag /* 当前读取数据对应的客户端标签 */,
    output wire [RD_TAG_WIDTH-1:0]                 rd_finish_tag /* 当前完成事件对应的客户端标签 */,
    input wire [           REG_WIDTH-1:0] rd_base_addr /* 块读取：本次传输的首字节地址 */,
    input wire [           REG_WIDTH-1:0] rd_row_stride /* 块读取：相邻传输行的字节步长 */,
    input wire [           REG_WIDTH-1:0] rd_rows_to_read /* 块读取：本次块传输的行数 */,
    input wire [           REG_WIDTH-1:0] rd_valid_cols /* 块读取：每行实际有效的元素数 */,
    input wire [                     7:0] rd_burst_len_m1 /* 块读取：每行突发传输拍数减一 */,
    input wire [((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0] rd_slot_id /* 块读取：读取结果写入的缓存槽号 */,
    input wire rd_use_16bits /* 块读取：输入元素采用16 位格式 */,
    input wire rd_bypass_guard = 1'b0,
    input wire signed [          DATA_WIDTH-1:0] rd_lhs_zp /* 块读取：输入元素的有符号零点 */,
    output wire rd_busy /* 块读取：块传输正在执行 */,
    output wire rd_done /* 块读取：本次块传输完成 */,
    output wire rd_finish_beat /* 当前接收数据拍结束一个读命令 */,

    // 块写入命令
    input wire wr_start /* 块写入：启动本次块传输 */,
    input wire [           REG_WIDTH-1:0] wr_base_addr /* 块写入：本次传输的首字节地址 */,
    input wire [           REG_WIDTH-1:0] wr_row_stride /* 块写入：相邻传输行的字节步长 */,
    input wire [           REG_WIDTH-1:0] wr_rows_to_write /* 块写入：本次写入的行数 */,
    input wire [                     7:0] wr_burst_len_m1 /* 块写入：每行突发传输拍数减一 */,
    output wire wr_busy /* 块写入：块传输正在执行 */,
    output wire wr_done /* 块写入：本次块传输完成 */,

    // 写入数据流
    input wire [  BUS_WIDTH-1:0] src_wdata /* 来自写回客户端的总线数据 */,
    input wire [BUS_WIDTH/8-1:0] src_wmask /* 来自写回客户端的逐字节有效掩码 */,
    input wire src_wvalid /* 写回客户端提供有效数据拍 */,
    output wire src_wready /* 写引擎可接收当前数据拍 */,

    // AXI4 主设备读地址通道
    output wire m_axi_arvalid /* 存储侧 AXI：读地址请求有效 */,
    input wire m_axi_arready /* 存储侧 AXI：可接收读地址请求 */,
    output wire m_axi_ar_bypass_guard,
    output wire [  REG_WIDTH-1:0] m_axi_araddr /* 存储侧 AXI：读突发首字节地址 */,
    output wire [            7:0] m_axi_arlen /* 存储侧 AXI：读突发传输拍数减一 */,
    output wire [            2:0] m_axi_arsize /* 存储侧 AXI：每个读数据拍字节数的二进制对数 */,
    output wire [            1:0] m_axi_arburst /* 存储侧 AXI：读突发地址递增类型 */,

    // AXI4 主设备读数据通道
    input wire m_axi_rvalid /* 存储侧 AXI：读响应数据有效 */,
    output wire m_axi_rready /* 存储侧 AXI：可接收读响应数据 */,
    input wire [  BUS_WIDTH-1:0] m_axi_rdata /* 存储侧 AXI：读响应数据 */,
    input wire [            1:0] m_axi_rresp /* 存储侧 AXI：读响应状态码 */,
    input wire m_axi_rlast /* 存储侧 AXI：当前读突发的最后一个数据拍 */,

    // AXI4 主设备写地址通道
    output wire m_axi_awvalid /* 存储侧 AXI：写地址请求有效 */,
    input wire m_axi_awready /* 存储侧 AXI：可接收写地址请求 */,
    output wire [  REG_WIDTH-1:0] m_axi_awaddr /* 存储侧 AXI：写突发首字节地址 */,
    output wire [            7:0] m_axi_awlen /* 存储侧 AXI：写突发传输拍数减一 */,
    output wire [            2:0] m_axi_awsize /* 存储侧 AXI：每个写数据拍字节数的二进制对数 */,
    output wire [            1:0] m_axi_awburst /* 存储侧 AXI：写突发地址递增类型 */,

    // AXI4 主设备写数据通道
    output wire m_axi_wvalid /* 存储侧 AXI：写数据有效 */,
    input wire m_axi_wready /* 存储侧 AXI：可接收写数据 */,
    output wire [  BUS_WIDTH-1:0] m_axi_wdata /* 存储侧 AXI：待写入的总线数据 */,
    output wire [BUS_WIDTH/8-1:0] m_axi_wstrb /* 存储侧 AXI：写数据逐字节使能 */,
    output wire m_axi_wlast /* 存储侧 AXI：当前写突发的最后一个数据拍 */,

    // AXI4 主设备写响应通道
    input wire m_axi_bvalid /* 存储侧 AXI：写响应有效 */,
    output wire m_axi_bready /* 存储侧 AXI：可接收写响应 */,
    input wire [            1:0] m_axi_bresp /* 存储侧 AXI：写响应状态码 */,

    // 读取数据解包输出
    output wire [((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0] wr_slot /* 解包结果写入的缓存槽号 */,
    output wire [        $clog2(SIZE)-1:0] wr_row /* 解包结果在矩阵块内的行号 */,
    output wire [        $clog2(SIZE)-1:0] wr_col_base /* 解包结果首通道在矩阵块内的列号 */,
    output wire signed [          DATA_WIDTH-1:0] wr_data      [BUS_WIDTH/8] /* 解包后写入缓存的有符号元素数组 */,
    output wire wr_valid     [BUS_WIDTH/8] /* 解包结果各通道的写入有效标记 */,
    output wire wr_use_16bits /* 当前解包结果采用16 位格式 */,

    // 供量化参数和偏置使用的原始读取数据流
    output wire [   BUS_WIDTH-1:0] rd_raw_data /* 块读取：未经元素解包的总线读取数据 */,
    output wire rd_raw_valid /* 块读取：原始总线读取数据有效 */,

    output wire rd_error /* 块读取：本次块传输出现响应或范围错误 */,
    output wire wr_error /* 块写入：本次块传输出现响应或范围错误 */
);


  logic [ REG_WIDTH-1:0] m_axi_awaddr_int;
  logic [ 7:0] m_axi_awlen_int;
  logic m_axi_awvalid_int;
  logic [RD_TAG_WIDTH-1:0] rd_response_tag_int;
    localparam int unsigned BYTE_PER_BEAT = BUS_WIDTH / 8;
    localparam int unsigned MAX_BURST_BEATS = DMA_MAX_BYTES / BYTE_PER_BEAT;
`ifdef NPU_SIM_ASSERT
    initial begin
        if (DMA_MAX_BYTES < BYTE_PER_BEAT || DMA_MAX_BYTES > 256 * BYTE_PER_BEAT ||
            DMA_MAX_BYTES % BYTE_PER_BEAT != 0 ||
            (DMA_MAX_BYTES & (DMA_MAX_BYTES - 1)) != 0 || MAX_BURST_BEATS > 256)
            $fatal(1, "DMA_MAX_BYTES must contain a power-of-two count of 1 through 256 complete AXI beats");
    end
`endif

    localparam int unsigned ELEM_PER_BEAT_S8 = BYTE_PER_BEAT;
    localparam int unsigned ELEM_PER_BEAT_S16 = BYTE_PER_BEAT >> 1;
    localparam int unsigned ADDR_LSB = $clog2(BYTE_PER_BEAT);
    localparam int unsigned AXI_SIZE_VALUE = $clog2(BYTE_PER_BEAT);
    localparam int unsigned RD_OUTS_MAX =
        (READ_OUTSTANDING < 1) ? 1 : READ_OUTSTANDING;
    localparam int unsigned RD_OUTS_W =
        (RD_OUTS_MAX < 2) ? 1 : $clog2(RD_OUTS_MAX + 1);
    localparam int unsigned WR_OUTS_MAX =
        (WRITE_OUTSTANDING < 1) ? 1 : WRITE_OUTSTANDING;
    localparam int unsigned WR_OUTS_W =
        (WR_OUTS_MAX < 2) ? 1 : $clog2(WR_OUTS_MAX + 1);
    localparam int unsigned ROW_CNT_W = (SIZE <= 1) ? 1 : $clog2(SIZE + 1);
    localparam int unsigned BEAT_CNT_W = 9;
    localparam bit SUPPORT_16BIT = (DATA_WIDTH > 8);
    typedef logic [ROW_CNT_W-1:0] row_count_t;
    // 分段输出描述符最多覆盖 16 个行块，共 256 行。
    localparam int unsigned WR_ROW_CNT_W = (ROW_CNT_W > 9) ? ROW_CNT_W : 9;
    typedef logic [WR_ROW_CNT_W-1:0] write_row_count_t;
    typedef logic [BEAT_CNT_W-1:0] beat_count_t;

    logic rd_arvalid_int;
    logic rd_finish_beat_int;
    wire rd_ar_hs = rd_arvalid_int && m_axi_arready;
    logic rd_r_hs;
    wire rd_r_last_hs = rd_r_hs && m_axi_rlast;
    wire wr_aw_hs = m_axi_awvalid_int && m_axi_awready;
    wire wr_w_hs  = m_axi_wvalid && m_axi_wready;
    wire wr_b_hs  = m_axi_bvalid && m_axi_bready;

    // ---------------------------------------------------------------------
    // 读取命令发送与按接收顺序排列的响应上下文。
    // ---------------------------------------------------------------------
    localparam int unsigned RD_CTX_DEPTH = (RD_CONTEXT_DEPTH < 1) ? 1 : RD_CONTEXT_DEPTH;
    localparam int unsigned RD_CTX_PTR_W = (RD_CTX_DEPTH <= 1) ? 1 : $clog2(RD_CTX_DEPTH);
    localparam int unsigned RD_CTX_CNT_W = $clog2(RD_CTX_DEPTH + 1);
    localparam int unsigned RD_SLOT_W = (CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS);
    typedef logic [RD_CTX_PTR_W-1:0] context_ptr_t;
    typedef logic [RD_CTX_CNT_W-1:0] context_count_t;
    localparam int unsigned COL_W = (SIZE <= 1) ? 1 : $clog2(SIZE);
    typedef struct packed {
        logic valid_cols_high_zero;
        logic [COL_W-1:0] valid_cols_low;
        logic [RD_SLOT_W-1:0] slot;
        logic use_16bits;
        logic signed [DATA_WIDTH-1:0] zp;
        logic [RD_TAG_WIDTH-1:0] tag;
    } response_context_t;
    typedef struct packed {
        logic [REG_WIDTH-1:0] base_addr;
        response_context_t response;
    } read_context_t;

    localparam int unsigned p_context_data_width = $bits(response_context_t) - RD_TAG_WIDTH;
    logic [RD_TAG_WIDTH-1:0] rd_context_tag_q [RD_CTX_DEPTH];
    typedef struct packed {
        logic [ADDR_LSB-1:0] base_off;
        logic [ADDR_LSB-1:0] stride_off;
        row_count_t rows_m1;
        beat_count_t last_beat;
        logic [7:0] blen;
        logic beat_last;
        logic row_last;
    } next_ctrl_context_t;
    localparam int unsigned p_next_ctrl_width = $bits(next_ctrl_context_t);
    next_ctrl_context_t rd_incoming_ctrl, rd_nxt_ctx_ctrl;
    logic [0:0][RD_CTX_PTR_W-1:0] next_ctrl_i_rd_addr;
    logic [0:0][p_next_ctrl_width-1:0] next_ctrl_o_rd_data;
    logic context_storage_i_wr_en;
    logic [RD_CTX_PTR_W-1:0] context_storage_i_wr_addr;
    logic [p_context_data_width-1:0] context_storage_i_wr_data;
    logic [0:0] context_storage_i_wr_mask;
    logic [0:0] context_storage_i_rd_en;
    logic [0:0][RD_CTX_PTR_W-1:0] context_storage_i_rd_addr;
    logic [0:0][p_context_data_width-1:0] context_storage_o_rd_data;
    response_context_t rd_head;
    read_context_t rd_incoming;
    context_ptr_t rd_context_head, rd_context_tail;
    context_ptr_t rd_context_head_nxt, rd_context_tail_nxt;
    context_ptr_t rd_context_head_plus_one, rd_context_tail_plus_one;
    logic unused_context_head_carry, unused_context_tail_carry;
    context_count_t rd_context_count;
    context_count_t rd_context_increment, rd_context_decrement;
    logic rd_context_nonempty_q, rd_context_space_q;
    assign rd_r_hs = m_axi_rvalid && rd_context_nonempty_q;
    // 相邻计数并行计算，保存的资格与描述符计数在同一边沿更新。
    assign rd_context_increment = rd_context_count + context_count_t'(1);
    assign rd_context_decrement = rd_context_count - context_count_t'(1);
    logic rd_issue_active;
    logic rd_bypass_guard_q;
    logic [ADDR_LSB-1:0] rd_cfg_base_off;
    logic [REG_WIDTH-1:0] rd_cfg_row_stride;
    row_count_t rd_cfg_rows;
    logic [7:0] rd_cfg_burst_len_m1;
    row_count_t rd_cmd_row_cnt;
    logic [REG_WIDTH-1:0] rd_cmd_row_addr;
    logic rd_arvalid_r;
    logic [REG_WIDTH-1:0] rd_araddr_r;
    logic [7:0] rd_arlen_r;
    logic [REG_WIDTH-1:0] rd_follow_addr;
    beat_count_t rd_follow_beats;
    logic [RD_OUTS_W-1:0] rd_outstanding_cnt;
    logic rd_outs_has_space_q;

    row_count_t rd_rsp_row_cnt;
    logic [ADDR_LSB-1:0] rd_rsp_offset_q;
    logic [ADDR_LSB-1:0] rd_head_stride_off_q;
    logic rd_rsp_cross;
    logic [$clog2(SIZE)-1:0] rd_rsp_beat_cnt;
    logic [$clog2(SIZE)-1:0] rd_rsp_prev_beat_cnt;
    logic rd_rsp_first_beat_q;
    row_count_t rd_rsp_rows_rem;
    beat_count_t rd_rsp_beats_rem;
    logic [7:0] rd_head_blen_q;
    logic rd_rsp_row_last_q, rd_rsp_beat_last_q;
    logic [BUS_WIDTH-1:0] rd_rsp_prev_data, rd_rsp_data_r;
    row_count_t rd_rsp_row_r;
    logic [$clog2(SIZE)-1:0] rd_rsp_col_base_r;
    logic rd_rsp_valid_r;
    logic [RD_SLOT_W-1:0] rd_rsp_slot;
    logic rd_rsp_use_16bits;
    logic signed [DATA_WIDTH-1:0] rd_rsp_zp;
    logic [BYTE_PER_BEAT-1:0] rd_rsp_lane_in_data_r, rd_rsp_lane_in_data_comb;
    logic rd_done_r, rd_response_error, rd_completed_error;
    logic rd_rsp_done;
    wire rd_active = rd_context_nonempty_q;
    logic rd_issue_all_rows_q;
    logic rd_accept_issuer;
    wire rd_accept_start = rd_accept_issuer &&
        (rd_context_space_q || rd_finish_beat_int);
    wire rd_unaligned_mode = rd_cfg_base_off != '0 ||
                             rd_cfg_row_stride[ADDR_LSB-1:0] != '0;
    wire [ADDR_LSB-1:0] rd_rsp_offset = rd_rsp_offset_q;
    // 当前行的跨字状态随地址保存，完成判断直接读取寄存化的末拍与末行标志。
    wire rd_rsp_emit = !rd_rsp_cross || !rd_rsp_first_beat_q;
    assign rd_rsp_done = rd_r_hs && rd_rsp_beat_last_q;
    assign rd_finish_beat_int = rd_r_hs && rd_rsp_beat_last_q && rd_rsp_row_last_q;
    assign rd_finish_beat = rd_finish_beat_int;
    wire rd_issue_last_ar = rd_ar_hs && rd_issue_all_rows_q;
    assign rd_accept_issuer = rd_start && !abort && (!rd_issue_active || rd_issue_last_ar);

    assign {unused_context_head_carry, rd_context_head_plus_one} =
        {1'b0, rd_context_head} + (RD_CTX_PTR_W+1)'(1);
    assign {unused_context_tail_carry, rd_context_tail_plus_one} =
        {1'b0, rd_context_tail} + (RD_CTX_PTR_W+1)'(1);
    assign rd_context_head_nxt = rd_context_head == context_ptr_t'(RD_CTX_DEPTH-1) ?
        '0 : rd_context_head_plus_one;
    assign rd_context_tail_nxt = rd_context_tail == context_ptr_t'(RD_CTX_DEPTH-1) ?
        '0 : rd_context_tail_plus_one;

    // 描述符数据采用异步读取，命令标签独立复位，保持原有接收和响应周期。
    assign context_storage_i_wr_en = rst_n && rd_accept_start;
    assign context_storage_i_wr_addr = rd_context_tail;
    assign context_storage_i_wr_data = rd_incoming.response[$bits(response_context_t)-1:RD_TAG_WIDTH];
    assign context_storage_i_wr_mask = 1'b1;
    assign context_storage_i_rd_en = 1'b1;
    assign context_storage_i_rd_addr[0] = rd_context_head;
    assign rd_head = {context_storage_o_rd_data[0], rd_context_tag_q[rd_context_head]};


    wire rd_in_cross = rd_base_addr[ADDR_LSB-1:0] != '0;
    wire beat_count_t rd_in_row_last_beat =
        beat_count_t'(rd_burst_len_m1) +
        beat_count_t'(rd_in_cross);
    wire rd_in_beat_last = (rd_burst_len_m1 == 8'd0) && !rd_in_cross;
    wire rd_in_row_last = row_count_t'(rd_rows_to_read) == row_count_t'(1);
    wire row_count_t rd_in_rows_m1 = row_count_t'(rd_rows_to_read) - row_count_t'(1);

    assign rd_incoming_ctrl = '{
        base_off: rd_base_addr[ADDR_LSB-1:0],
        stride_off: rd_row_stride[ADDR_LSB-1:0],
        rows_m1: rd_in_rows_m1,
        last_beat: rd_in_row_last_beat,
        blen: rd_burst_len_m1,
        beat_last: rd_in_beat_last,
        row_last: rd_in_row_last
    };
    assign next_ctrl_i_rd_addr[0] = rd_context_head_nxt;
    assign rd_nxt_ctx_ctrl = next_ctrl_o_rd_data[0];

    regfile #(
        .p_data_width(p_context_data_width), .p_depth(RD_CTX_DEPTH),
        .p_addr_width(RD_CTX_PTR_W), .p_write_unit(p_context_data_width),
        .p_read_ports(1), .p_sync_read(1'b0)
    ) u_context_storage (
        .clk(clk), .i_wr_en(context_storage_i_wr_en), .i_wr_addr(context_storage_i_wr_addr),
        .i_wr_data(context_storage_i_wr_data), .i_wr_mask(context_storage_i_wr_mask),
        .i_rd_en(context_storage_i_rd_en), .i_rd_addr(context_storage_i_rd_addr),
        .o_rd_data(context_storage_o_rd_data)
    );

    regfile #(
        .p_data_width(p_next_ctrl_width), .p_depth(RD_CTX_DEPTH),
        .p_addr_width(RD_CTX_PTR_W), .p_write_unit(p_next_ctrl_width),
        .p_read_ports(1), .p_sync_read(1'b0)
    ) u_next_ctrl_storage (
        .clk(clk), .i_wr_en(context_storage_i_wr_en), .i_wr_addr(context_storage_i_wr_addr),
        .i_wr_data(rd_incoming_ctrl), .i_wr_mask(context_storage_i_wr_mask),
        .i_rd_en(context_storage_i_rd_en), .i_rd_addr(next_ctrl_i_rd_addr),
        .o_rd_data(next_ctrl_o_rd_data)
    );



    logic [REG_WIDTH-1:0] rd_valid_cols_eff;
    assign rd_valid_cols_eff = (rd_valid_cols == '0) ? REG_WIDTH'(SIZE) : rd_valid_cols;
    always_comb begin
        rd_incoming.base_addr = rd_base_addr;
        rd_incoming.response.valid_cols_high_zero = (REG_WIDTH > COL_W) ?
            (rd_valid_cols_eff[REG_WIDTH-1:COL_W] == '0) : 1'b1;
        rd_incoming.response.valid_cols_low = rd_valid_cols_eff[COL_W-1:0];
        rd_incoming.response.slot = rd_slot_id;
        rd_incoming.response.use_16bits = SUPPORT_16BIT && rd_use_16bits;
        rd_incoming.response.zp = rd_lhs_zp;
        rd_incoming.response.tag = rd_tag;
    end

    assign rd_finish_tag = rd_head.tag;
    assign rd_start_ready = (!rd_issue_active || rd_issue_last_ar) &&
                            (rd_context_space_q || rd_finish_beat_int);
    assign rd_busy = rd_active;
    assign rd_done = rd_done_r;
    assign rd_error = rd_done_r ? rd_completed_error : rd_response_error;
    assign m_axi_arsize = 3'(AXI_SIZE_VALUE);
    assign m_axi_arburst = 2'b01;
    assign rd_arvalid_int = rd_arvalid_r && rd_outs_has_space_q;
    assign m_axi_arvalid = rd_arvalid_int;
    assign m_axi_ar_bypass_guard = rd_bypass_guard_q;
    assign m_axi_araddr = rd_araddr_r;
    assign m_axi_arlen = rd_arlen_r;
    assign m_axi_rready = rd_active;
    assign wr_slot = rd_rsp_slot;
    assign wr_use_16bits = rd_rsp_use_16bits;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_context_head <= '0;
            rd_context_tail <= '0;
            rd_context_count <= '0;
            rd_context_nonempty_q <= 1'b0;
            rd_context_space_q <= 1'b1;
        end else begin
            if (rd_accept_start) begin
                rd_context_tail <= rd_context_tail_nxt;
            end
            if (rd_finish_beat_int) rd_context_head <= rd_context_head_nxt;
            unique case ({rd_accept_start,rd_finish_beat_int})
                2'b10: begin
                    rd_context_count <= rd_context_increment;
                    rd_context_nonempty_q <= rd_context_increment != '0;
                    rd_context_space_q <= rd_context_increment < context_count_t'(RD_CTX_DEPTH);
                end
                2'b01: begin
                    rd_context_count <= rd_context_decrement;
                    rd_context_nonempty_q <= rd_context_decrement != '0;
                    rd_context_space_q <= rd_context_decrement < context_count_t'(RD_CTX_DEPTH);
                end
                default: ;
            endcase
        end
    end

    // 标签复位不影响数据阵列，新的描述符在同一接收边沿写入数据与标签。
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            for (int i=0; i<RD_CTX_DEPTH; i++) rd_context_tag_q[i] <= '0;
        end else if (rd_accept_start) begin
            rd_context_tag_q[rd_context_tail] <= rd_incoming.response.tag;
        end
    end


    // AXI 未完成计数及空位标志同步更新，缩短 AR 握手到命令接收的组合链。
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_outstanding_cnt <= '0;
            rd_outs_has_space_q <= 1'b1;
        end else begin
            unique case ({rd_ar_hs, rd_r_last_hs})
                2'b10: begin
                    rd_outstanding_cnt <= rd_outstanding_cnt + 1'b1;
                    rd_outs_has_space_q <= (rd_outstanding_cnt + 1'b1) < RD_OUTS_W'(RD_OUTS_MAX);
                end
                2'b01: begin
                    rd_outstanding_cnt <= rd_outstanding_cnt - 1'b1;
                    rd_outs_has_space_q <= 1'b1;
                end
                default: ;
            endcase
        end
    end

    //! 读取命令准备
    //! ------------
    // 接收、页长度选择和地址更新分别保存在寄存器中，同一套算术处理所有突发。
    typedef enum logic [2:0] {
        RD_ISSUE_IDLE,
        RD_ISSUE_MERGE_LO,
        RD_ISSUE_MERGE_HI,
        RD_ISSUE_LIMIT,
        RD_ISSUE_COMMIT,
        RD_ISSUE_WAIT
    } read_issue_phase_t;
    read_issue_phase_t rd_issue_phase;
    logic [REG_WIDTH-1:0] rd_plan_addr;
    beat_count_t rd_plan_remaining, rd_plan_selected;
    logic rd_plan_has_rows;
    logic [12:0] rd_plan_page_beats;
    logic rd_plan_page_limited, rd_plan_burst_limited;
    beat_count_t rd_plan_limited;
    logic [REG_WIDTH:0] rd_plan_next_addr_sum;
    // 命令起始地址和后续行地址分别提前求和，接收条件仅选择已计算的结果。
    logic [REG_WIDTH:0] rd_cmd_start_addr_sum;
    logic [16:0] rd_cmd_next_lo_q;
    logic [REG_WIDTH-1:0] rd_cmd_next_addr;
    logic [REG_WIDTH-1:0] merge_i_stride_a, merge_i_stride_b, merge_i_stride_target;
    logic merge_i_carry, merge_o_stride_equal;
    // 多行合并节拍计算与起始接收解耦：单拍行直接判定，多拍行在寄存器边界后分两拍完成 8x8 乘加。
    logic rd_merge_base_ok, rd_merge_1beat, rd_merge_need_mul;
    logic [7:0] rd_cfg_rows_u8;
    logic [11:0] rd_merge_lo_q, rd_merge_hi_q;
    logic [15:0] rd_merge_total_comb;
    logic rd_merge_fits_256;
    beat_count_t rd_first_beats, rd_next_row_beats;

    assign merge_i_stride_a = REG_WIDTH'(rd_burst_len_m1) << ADDR_LSB;
    assign merge_i_stride_b = REG_WIDTH'(1) << ADDR_LSB;
    assign merge_i_stride_target = rd_row_stride;
    assign merge_i_carry = 1'b0;
    assign merge_o_stride_equal = ((merge_i_stride_a + merge_i_stride_b + REG_WIDTH'(merge_i_carry)) == merge_i_stride_target);

    assign rd_merge_base_ok = (rd_base_addr[ADDR_LSB-1:0] == '0) && merge_o_stride_equal &&
        (row_count_t'(rd_rows_to_read) > row_count_t'(1));
    assign rd_merge_1beat = rd_merge_base_ok &&
        (rd_burst_len_m1 == 8'd0) &&
        (REG_WIDTH'(row_count_t'(rd_rows_to_read)) <= REG_WIDTH'(256));
    assign rd_merge_need_mul = rd_merge_base_ok &&
        (rd_burst_len_m1 != 8'd0) && !rd_burst_len_m1[7] &&
        (REG_WIDTH'(row_count_t'(rd_rows_to_read)) <= REG_WIDTH'(128));
    assign rd_first_beats = beat_count_t'(1) +
        beat_count_t'(rd_burst_len_m1) +
        beat_count_t'(rd_base_addr[ADDR_LSB-1:0] != '0);
    assign rd_cfg_rows_u8 = 8'(rd_cfg_rows);
    // 第二拍仅对已寄存的低/高 4 位部分积求和并与 256 比较，消除同拍乘加长路径。
    assign rd_merge_total_comb = {4'd0, rd_merge_lo_q} + {rd_merge_hi_q, 4'd0};
    assign rd_merge_fits_256 = (rd_merge_total_comb[15:9] == 7'd0) &&
        (!rd_merge_total_comb[8] || (rd_merge_total_comb[7:0] == 8'd0));
    assign rd_next_row_beats = beat_count_t'(1) +
        beat_count_t'(rd_cfg_burst_len_m1) +
        beat_count_t'(rd_cmd_row_addr[ADDR_LSB-1:0] != '0);

    // 页限制与突发上限并行判定：当 4 KiB 页内拍数大于 256 且 MAX_BURST_BEATS <= 256 时，
    // 仅需检查页尾低 8 位偏移并行求和，避免 13 位减法与比较串行叠加。
    localparam int unsigned PAGE_BEAT_W = 12 - ADDR_LSB;
    if (PAGE_BEAT_W > 8 && MAX_BURST_BEATS <= 256) begin : g_rd_plan_fast_page
        logic [PAGE_BEAT_W-1:0] rd_page_offset;
        logic [8:0] rd_page_beats_low;
        logic [9:0] rd_page_sum_low;
        logic rd_page_near_end;
        logic rd_page_exceeds;

        assign rd_page_offset = rd_plan_addr[11:ADDR_LSB];
        assign rd_page_beats_low = 9'd256 - {1'b0, rd_page_offset[7:0]};
        assign rd_page_sum_low = {1'b0, rd_plan_remaining} + {2'b00, rd_page_offset[7:0]};
        assign rd_page_near_end = (&rd_page_offset[PAGE_BEAT_W-1:8]) &&
            (|rd_page_offset[7:0]) && (rd_page_beats_low < 9'(MAX_BURST_BEATS));
        assign rd_page_exceeds = rd_page_sum_low[9] ||
            (rd_page_sum_low[8] && (|rd_page_sum_low[7:0]));
        assign rd_plan_page_beats = {4'b0000, rd_page_beats_low};
        assign rd_plan_page_limited = rd_page_near_end && rd_page_exceeds;
    end else begin : g_rd_plan_gen_page
        assign rd_plan_page_beats = (13'd4096 - {1'b0, rd_plan_addr[11:0]}) >> ADDR_LSB;
        assign rd_plan_page_limited = rd_plan_page_beats < 13'(MAX_BURST_BEATS) &&
            13'(rd_plan_remaining) > rd_plan_page_beats;
    end
    assign rd_plan_burst_limited = rd_plan_remaining > beat_count_t'(MAX_BURST_BEATS);
    assign rd_plan_limited = rd_plan_page_limited ? beat_count_t'(rd_plan_page_beats) :
        (rd_plan_burst_limited ? beat_count_t'(MAX_BURST_BEATS) : rd_plan_remaining);

    // 32 位地址更新拆分：rd_plan 采用低段进位选择，rd_cmd 复用空闲周期两拍完成 16+16 加法。
    if (REG_WIDTH == 32) begin : g_rd_addr_csel
        logic [16:0] rd_plan_lo;
        logic [15:0] rd_plan_hi1;
        assign rd_plan_lo = {1'b0, rd_plan_addr[15:0]} +
            (17'(rd_plan_selected) << ADDR_LSB);
        assign rd_plan_hi1 = rd_plan_addr[31:16] + 16'd1;
        assign rd_plan_next_addr_sum = {1'b0, rd_plan_lo[16] ? rd_plan_hi1 : rd_plan_addr[31:16], rd_plan_lo[15:0]};

        assign rd_cmd_next_addr = {
            rd_cmd_row_addr[31:16] + rd_cfg_row_stride[31:16] + {15'd0, rd_cmd_next_lo_q[16]},
            rd_cmd_next_lo_q[15:0]
        };
    end else begin : g_rd_addr_plain
        assign rd_plan_next_addr_sum = {1'b0, rd_plan_addr} +
            ((REG_WIDTH+1)'(rd_plan_selected) << ADDR_LSB);
        assign rd_cmd_next_addr = rd_cmd_row_addr + rd_cfg_row_stride;
    end
    assign rd_cmd_start_addr_sum = {1'b0, rd_base_addr} + {1'b0, rd_row_stride};

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_issue_active <= 1'b0;
            rd_bypass_guard_q <= 1'b0;
            rd_issue_phase <= RD_ISSUE_IDLE;
            rd_arvalid_r <= 1'b0;
            rd_araddr_r <= '0;
            rd_arlen_r <= '0;
            rd_plan_addr <= '0;
            rd_plan_remaining <= '0;
            rd_plan_selected <= '0;
            rd_plan_has_rows <= 1'b0;
            rd_issue_all_rows_q <= 1'b0;
            rd_cmd_next_lo_q <= '0;
            rd_merge_lo_q <= '0;
            rd_merge_hi_q <= '0;
        end else if (rd_accept_start) begin
            rd_issue_active <= 1'b1;
            rd_bypass_guard_q <= rd_bypass_guard;
            rd_issue_phase <= rd_merge_need_mul ? RD_ISSUE_MERGE_LO : RD_ISSUE_LIMIT;
            rd_arvalid_r <= 1'b0;
            rd_issue_all_rows_q <= 1'b0;
            rd_cfg_base_off <= rd_base_addr[ADDR_LSB-1:0];
            rd_cfg_row_stride <= rd_row_stride;
            rd_cfg_rows <= row_count_t'(rd_rows_to_read);
            rd_cfg_burst_len_m1 <= rd_burst_len_m1;
            rd_plan_addr <= {rd_base_addr[REG_WIDTH-1:ADDR_LSB], {ADDR_LSB{1'b0}}};
            rd_plan_remaining <= rd_merge_1beat ? beat_count_t'(rd_rows_to_read) : rd_first_beats;
            rd_plan_has_rows <= row_count_t'(rd_rows_to_read) != '0;
            rd_cmd_row_cnt <= rd_merge_1beat ? row_count_t'(rd_rows_to_read) : row_count_t'(1);
            rd_cmd_row_addr <= rd_cmd_start_addr_sum[REG_WIDTH-1:0];
        end else if (rd_issue_active) begin
            case (rd_issue_phase)
                RD_ISSUE_MERGE_LO: begin
                    rd_merge_lo_q <=
                        (rd_cfg_rows_u8[0] ? {4'd0, rd_plan_remaining[7:0]}       : 12'd0) +
                        (rd_cfg_rows_u8[1] ? {3'd0, rd_plan_remaining[7:0], 1'd0} : 12'd0) +
                        (rd_cfg_rows_u8[2] ? {2'd0, rd_plan_remaining[7:0], 2'd0} : 12'd0) +
                        (rd_cfg_rows_u8[3] ? {1'd0, rd_plan_remaining[7:0], 3'd0} : 12'd0);
                    rd_merge_hi_q <=
                        (rd_cfg_rows_u8[4] ? {4'd0, rd_plan_remaining[7:0]}       : 12'd0) +
                        (rd_cfg_rows_u8[5] ? {3'd0, rd_plan_remaining[7:0], 1'd0} : 12'd0) +
                        (rd_cfg_rows_u8[6] ? {2'd0, rd_plan_remaining[7:0], 2'd0} : 12'd0) +
                        (rd_cfg_rows_u8[7] ? {1'd0, rd_plan_remaining[7:0], 3'd0} : 12'd0);
                    rd_issue_phase <= RD_ISSUE_MERGE_HI;
                end
                RD_ISSUE_MERGE_HI: begin
                    if (rd_merge_fits_256) begin
                        rd_plan_remaining <= beat_count_t'(rd_merge_total_comb[8:0]);
                        rd_cmd_row_cnt <= rd_cfg_rows;
                    end
                    rd_issue_phase <= RD_ISSUE_LIMIT;
                end
                RD_ISSUE_LIMIT: begin
                    rd_plan_selected <= rd_plan_limited;
                    rd_issue_phase <= RD_ISSUE_COMMIT;
                end
                RD_ISSUE_COMMIT: begin
                    rd_arvalid_r <= rd_plan_has_rows;
                    rd_araddr_r <= rd_plan_addr;
                    rd_arlen_r <= 8'(rd_plan_selected - beat_count_t'(1));
                    rd_follow_addr <= rd_plan_next_addr_sum[REG_WIDTH-1:0];
                    rd_follow_beats <= rd_plan_remaining - rd_plan_selected;
                    if (REG_WIDTH == 32) rd_cmd_next_lo_q <= {1'b0, rd_cmd_row_addr[15:0]} + {1'b0, rd_cfg_row_stride[15:0]};
                    rd_issue_all_rows_q <= (rd_plan_remaining == rd_plan_selected) &&
                        (rd_cmd_row_cnt == rd_cfg_rows);
                    rd_issue_phase <= RD_ISSUE_WAIT;
                end
                RD_ISSUE_WAIT: begin
                    if (rd_ar_hs) begin
                        rd_arvalid_r <= 1'b0;
                        rd_issue_all_rows_q <= 1'b0;
                        if (rd_issue_last_ar) begin
                            rd_issue_active <= 1'b0;
                            rd_issue_phase <= RD_ISSUE_IDLE;
                        end
                    end else if (!rd_arvalid_r && (!rd_unaligned_mode || rd_outstanding_cnt == '0) &&
                                 (rd_follow_beats != '0 || rd_cmd_row_cnt < rd_cfg_rows)) begin
                        rd_plan_addr <= rd_follow_beats != '0 ? rd_follow_addr :
                            {rd_cmd_row_addr[REG_WIDTH-1:ADDR_LSB], {ADDR_LSB{1'b0}}};
                        rd_plan_remaining <= rd_follow_beats != '0 ? rd_follow_beats : rd_next_row_beats;
                        rd_plan_has_rows <= 1'b1;
                        rd_issue_phase <= RD_ISSUE_LIMIT;
                        if (rd_follow_beats == '0) begin
                            rd_cmd_row_cnt <= rd_cmd_row_cnt + row_count_t'(1);
                            rd_cmd_row_addr <= rd_cmd_next_addr;
                        end
                    end
                end
                default: rd_issue_phase <= RD_ISSUE_IDLE;
            endcase
        end
    end

    // 逻辑行进度由响应队首推进，末拍与末行标志提前寄存以消除响应组合长链。
    wire [ADDR_LSB-1:0] rd_nxt_ctx_base_off = rd_nxt_ctx_ctrl.base_off;
    wire [ADDR_LSB-1:0] rd_nxt_ctx_stride_off = rd_nxt_ctx_ctrl.stride_off;
    wire rd_nxt_ctx_cross = rd_nxt_ctx_base_off != '0;
    wire [7:0] rd_nxt_ctx_blen = rd_nxt_ctx_ctrl.blen;

    wire [ADDR_LSB-1:0] rd_next_row_off = rd_rsp_offset_q + rd_head_stride_off_q;
    wire rd_next_row_cross = rd_next_row_off != '0;
    wire beat_count_t rd_cur_blen_ext = beat_count_t'(rd_head_blen_q);
    wire beat_count_t rd_cur_blen_p1 = rd_cur_blen_ext + beat_count_t'(1);

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_rsp_row_cnt <= '0; rd_rsp_offset_q <= '0; rd_head_stride_off_q <= '0;
            rd_rsp_cross <= 1'b0;
            rd_rsp_beat_cnt <= '0; rd_rsp_prev_beat_cnt <= '0; rd_rsp_first_beat_q <= 1'b1; rd_rsp_prev_data <= '0;
            rd_rsp_rows_rem <= '0; rd_rsp_beats_rem <= '0;
            rd_head_blen_q <= '0;
            rd_rsp_row_last_q <= 1'b0; rd_rsp_beat_last_q <= 1'b0;
            rd_done_r <= 1'b0; rd_response_error <= 1'b0; rd_completed_error <= 1'b0;
        end else begin
            rd_done_r <= rd_finish_beat_int;
            if (rd_finish_beat_int) begin
                rd_completed_error <= rd_response_error || m_axi_rresp[1];
                rd_response_error <= 1'b0;
                rd_rsp_row_cnt <= '0;
                rd_rsp_beat_cnt <= '0;
                rd_rsp_prev_beat_cnt <= '0;
                rd_rsp_first_beat_q <= 1'b1;
                rd_rsp_prev_data <= '0;
                if (rd_context_count <= context_count_t'(1)) begin
                    // 队列排空后下一次新命令会重新装载全部响应状态，此处无需由 rd_accept_issuer 门控清零。
                    rd_rsp_offset_q <= rd_base_addr[ADDR_LSB-1:0];
                    rd_head_stride_off_q <= rd_row_stride[ADDR_LSB-1:0];
                    rd_rsp_cross <= rd_in_cross;
                    rd_rsp_rows_rem <= rd_in_rows_m1;
                    rd_rsp_beats_rem <= rd_in_row_last_beat;
                    rd_head_blen_q <= rd_burst_len_m1;
                    rd_rsp_row_last_q <= rd_in_row_last;
                    rd_rsp_beat_last_q <= rd_in_beat_last;
                end else begin
                    rd_rsp_offset_q <= rd_nxt_ctx_base_off;
                    rd_head_stride_off_q <= rd_nxt_ctx_stride_off;
                    rd_rsp_cross <= rd_nxt_ctx_cross;
                    rd_rsp_rows_rem <= rd_nxt_ctx_ctrl.rows_m1;
                    rd_rsp_beats_rem <= rd_nxt_ctx_ctrl.last_beat;
                    rd_head_blen_q <= rd_nxt_ctx_blen;
                    rd_rsp_row_last_q <= rd_nxt_ctx_ctrl.row_last;
                    rd_rsp_beat_last_q <= rd_nxt_ctx_ctrl.beat_last;
                end
            end else if (!rd_active && rd_start && !abort) begin
                rd_rsp_row_cnt <= '0;
                rd_rsp_offset_q <= rd_base_addr[ADDR_LSB-1:0];
                rd_head_stride_off_q <= rd_row_stride[ADDR_LSB-1:0];
                rd_rsp_cross <= rd_in_cross;
                rd_rsp_beat_cnt <= '0; rd_rsp_prev_beat_cnt <= '0; rd_rsp_first_beat_q <= 1'b1; rd_rsp_prev_data <= '0;
                rd_rsp_rows_rem <= rd_in_rows_m1;
                rd_rsp_beats_rem <= rd_in_row_last_beat;
                rd_head_blen_q <= rd_burst_len_m1;
                rd_rsp_row_last_q <= rd_in_row_last;
                rd_rsp_beat_last_q <= rd_in_beat_last;
                rd_response_error <= 1'b0;
            end else if (rd_r_hs) begin
                if (m_axi_rresp[1]) rd_response_error <= 1'b1;
                rd_rsp_prev_data <= m_axi_rdata;
                if (rd_rsp_done) begin
                    rd_rsp_beat_cnt <= '0;
                    rd_rsp_prev_beat_cnt <= '0;
                    rd_rsp_first_beat_q <= 1'b1;
                    rd_rsp_row_cnt <= rd_rsp_row_cnt + row_count_t'(1);
                    rd_rsp_rows_rem <= rd_rsp_rows_rem - row_count_t'(1);
                    rd_rsp_row_last_q <= (rd_rsp_rows_rem == row_count_t'(1));
                    rd_rsp_offset_q <= rd_next_row_off;
                    rd_rsp_cross <= rd_next_row_cross;
                    rd_rsp_beats_rem <= rd_next_row_cross ? rd_cur_blen_p1 : rd_cur_blen_ext;
                    rd_rsp_beat_last_q <= (rd_head_blen_q == 8'd0) && !rd_next_row_cross;
                end else begin
                    rd_rsp_beat_cnt <= rd_rsp_beat_cnt + ($clog2(SIZE))'(1);
                    rd_rsp_prev_beat_cnt <= rd_rsp_beat_cnt;
                    rd_rsp_first_beat_q <= 1'b0;
                    rd_rsp_beats_rem <= rd_rsp_beats_rem - beat_count_t'(1);
                    rd_rsp_beat_last_q <= (rd_rsp_beats_rem == beat_count_t'(1));
                end
            end
        end
    end

    logic [COL_W-1:0] rd_rsp_logical_beat_comb;
    logic [COL_W-1:0] rd_rsp_col_base_comb;
    logic [BUS_WIDTH-1:0] rd_rsp_aligned_data_comb;
    logic [2*BUS_WIDTH-1:0] rd_rsp_joined_data;
    logic [2*BUS_WIDTH-1:0] rd_rsp_shifted_data;
    logic rd_rsp_columns_high_zero;

    // 有效列数高段判零在入队时预计算并随上下文保存。
    assign rd_rsp_columns_high_zero = rd_head.valid_cols_high_zero;

    // 跨字读取先连接相邻两个总线字，再按字节偏移选择连续数据。
    assign rd_rsp_joined_data = {m_axi_rdata, rd_rsp_prev_data};
    assign rd_rsp_shifted_data = rd_rsp_joined_data >> {rd_rsp_offset, 3'b000};
    always_comb begin
        rd_rsp_logical_beat_comb = rd_rsp_beat_cnt[COL_W-1:0];
        rd_rsp_aligned_data_comb = m_axi_rdata;
        if (rd_rsp_cross) begin
            rd_rsp_logical_beat_comb = rd_rsp_prev_beat_cnt[COL_W-1:0];
            rd_rsp_aligned_data_comb = rd_rsp_shifted_data[BUS_WIDTH-1:0];
        end
    end
    assign rd_rsp_col_base_comb = rd_head.use_16bits ?
        (rd_rsp_logical_beat_comb << $clog2(ELEM_PER_BEAT_S16)) :
        (rd_rsp_logical_beat_comb << $clog2(ELEM_PER_BEAT_S8));

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_rsp_data_r <= '0; rd_rsp_row_r <= '0; rd_rsp_col_base_r <= '0;
            rd_rsp_valid_r <= 1'b0; rd_rsp_slot <= '0; rd_rsp_use_16bits <= 1'b0;
            rd_rsp_zp <= '0; rd_response_tag_int <= '0;
            rd_rsp_lane_in_data_r <= '0;
        end else begin
            rd_rsp_valid_r <= rd_r_hs && rd_rsp_emit;
            if (rd_r_hs) begin
                rd_rsp_data_r <= rd_rsp_aligned_data_comb;
                rd_rsp_row_r <= rd_rsp_row_cnt;
                rd_rsp_col_base_r <= rd_rsp_col_base_comb;
                rd_rsp_slot <= rd_head.slot;
                rd_rsp_use_16bits <= rd_head.use_16bits;
                rd_rsp_zp <= rd_head.zp;
                rd_rsp_lane_in_data_r <= rd_rsp_lane_in_data_comb;
                rd_response_tag_int <= rd_head.tag;
            end
        end
    end

    assign wr_row = rd_rsp_row_r[$clog2(SIZE)-1:0];
    assign wr_col_base = rd_rsp_col_base_r;
    assign rd_raw_data = rd_rsp_data_r;
    assign rd_raw_valid = rd_rsp_valid_r;
    for (genvar lane = 0; lane < BYTE_PER_BEAT; lane++) begin : g_unpack_lane
        logic [15:0] lane_data;
        // 独立通道的短加法可由综合工具合并到 SIMD 算术单元。
        logic [DATA_WIDTH-1:0] adjusted_data;
        logic lane_enabled;
        logic lane_in_tile;
        logic lane_in_data;

        // 列范围与返回数据在同一边沿保存，输出通道直接读取对应资格位。
        assign lane_in_data = rd_rsp_lane_in_data_r[lane];

        // 输入格式先选择统一的十六位数值，各通道共用一次零点相加。
        if (lane < ELEM_PER_BEAT_S16) begin : g_s8_s16
            assign lane_data = rd_rsp_use_16bits ? rd_rsp_data_r[16*lane+:16] :
                {{8{rd_rsp_data_r[8*lane+7]}}, rd_rsp_data_r[8*lane+:8]};
            assign lane_enabled = 1'b1;
        end else begin : g_s8
            assign lane_data = {{8{rd_rsp_data_r[8*lane+7]}}, rd_rsp_data_r[8*lane+:8]};
            assign lane_enabled = !rd_rsp_use_16bits;
        end
        assign adjusted_data = DATA_WIDTH'(lane_data) + rd_rsp_zp;
        if (REG_WIDTH > $clog2(SIZE) && lane < (1 << $clog2(SIZE))) begin : g_column_range
            localparam int p_column_width = $clog2(SIZE);
            logic [p_column_width:0] limit_low_delta;
            logic limit_high_zero;

            // 固定通道偏移先作用于有效长度，列地址直接参与低段比较。
            assign limit_low_delta = {1'b0, rd_head.valid_cols_low} -
                (p_column_width+1)'(lane);
            assign limit_high_zero = rd_rsp_columns_high_zero;
            // 有效输出已限定在当前块内，长度高段非零时覆盖全部块内通道。
            assign rd_rsp_lane_in_data_comb[lane] = !limit_high_zero ||
                (!limit_low_delta[p_column_width] &&
                 rd_rsp_col_base_comb < limit_low_delta[p_column_width-1:0]);
            if (lane < SIZE) begin : g_inside_tile
                assign lane_in_tile = REG_WIDTH'(rd_rsp_col_base_r) < REG_WIDTH'(SIZE-lane);
            end else begin : g_outside_tile
                assign lane_in_tile = 1'b0;
            end
        end else begin : g_column_range_general
            assign lane_in_tile = REG_WIDTH'(rd_rsp_col_base_r) + REG_WIDTH'(lane) < REG_WIDTH'(SIZE);
            assign rd_rsp_lane_in_data_comb[lane] =
                !rd_head.valid_cols_high_zero || (COL_W'(rd_rsp_col_base_comb + lane) < rd_head.valid_cols_low);
        end
        assign wr_valid[lane] = rd_rsp_valid_r && lane_enabled && lane_in_tile;
        assign wr_data[lane] = wr_valid[lane] && lane_in_data ? adjusted_data : '0;
    end

    // ---------------------------------------------------------------------
    // 写引擎的配置与状态。
    // ---------------------------------------------------------------------
    logic [REG_WIDTH-1:0] wr_cfg_row_stride;
    write_row_count_t wr_cfg_rows;
    logic [7:0] wr_cfg_burst_len_m1;
    beat_count_t wr_cfg_burst_len_p1;
    write_row_count_t wr_cmd_row_cnt;
    logic [REG_WIDTH-1:0] wr_cmd_row_addr_cur;
    logic [REG_WIDTH-1:0] wr_cmd_cur_addr;
    beat_count_t wr_cmd_rem_last_beat;
    logic [16:0] wr_cmd_next_lo_q;
    write_row_count_t wr_data_row_cnt;
    logic [11:0] wr_data_row_addr_cur;
    logic [12-ADDR_LSB-1:0] wr_data_page_offset;
    beat_count_t wr_data_rem_last_beat;
    logic wr_row_end_q;
    beat_count_t wr_segment_beat_cnt, wr_segment_last_beat;
    logic [BUS_WIDTH-1:0] wr_tail_data;
    logic [BUS_WIDTH/8-1:0] wr_tail_mask;
    logic wr_active;
    logic wr_data_active;
    logic [WR_OUTS_W-1:0] wr_outstanding_cnt;
    logic [WR_OUTS_W-1:0] wr_pending_data_cnt;
    // 相邻计数提前并行形成，握手条件仅选择已经计算的结果。
    logic [WR_OUTS_W-1:0] wr_pending_increment, wr_pending_decrement;
    logic [WR_OUTS_W-1:0] wr_pending_inc_bits, wr_pending_dec_bits;
    assign wr_pending_inc_bits[0] = ~wr_pending_data_cnt[0];
    assign wr_pending_dec_bits[0] = ~wr_pending_data_cnt[0];
    for (genvar bit_index = 1; bit_index < WR_OUTS_W; bit_index++) begin : g_pending_count
        assign wr_pending_inc_bits[bit_index] = wr_pending_data_cnt[bit_index] ^
            (&wr_pending_data_cnt[bit_index-1:0]);
        assign wr_pending_dec_bits[bit_index] = wr_pending_data_cnt[bit_index] ^
            !(|wr_pending_data_cnt[bit_index-1:0]);
    end
    always_comb begin
        wr_pending_increment = wr_pending_inc_bits;
        wr_pending_decrement = wr_pending_dec_bits;

    end
    logic wr_done_r;
    logic wr_error_r;
    logic wr_abort;
    logic wr_abort_hold_valid;
    logic [BUS_WIDTH-1:0] wr_abort_hold_data;
    logic [BUS_WIDTH/8-1:0] wr_abort_hold_mask;

    logic [REG_WIDTH-1:0] wr_cmd_next_addr;
    logic [11:0] wr_data_next_addr_12b;
    logic [REG_WIDTH-1:0] wr_cmd_step_addr;
    beat_count_t wr_aw_beats;
    assign wr_aw_beats = beat_count_t'(m_axi_awlen_int) + beat_count_t'(1);
    // 写数据侧仅需 4 KiB 页内 12 位地址即可确定页偏移与跨字状态（3 级 CARRY4）。
    assign wr_data_next_addr_12b = wr_data_row_addr_cur + wr_cfg_row_stride[11:0];

    if (REG_WIDTH == 32) begin : g_wr_addr_csel
        // wr_cmd_next_addr: 在发送 AW 有效周期提前寄存低 16 位和，握手周期仅执行高 16 位加法（4 级 CARRY4）。
        assign wr_cmd_next_addr = {
            wr_cmd_row_addr_cur[31:16] + wr_cfg_row_stride[31:16] + {15'd0, wr_cmd_next_lo_q[16]},
            wr_cmd_next_lo_q[15:0]
        };

        // wr_cmd_step_addr: 直接将 +1 融入低段拍地址加法，消除串行 CARRY4
        logic [16-ADDR_LSB:0] wr_step_lo;
        logic [15:0] wr_step_hi1;
        assign wr_step_lo = {1'b0, wr_cmd_cur_addr[15:ADDR_LSB]} +
            (17-ADDR_LSB)'(m_axi_awlen_int) + (17-ADDR_LSB)'(1);
        assign wr_step_hi1 = wr_cmd_cur_addr[31:16] + 16'd1;
        assign wr_cmd_step_addr = {wr_step_lo[16-ADDR_LSB] ? wr_step_hi1 : wr_cmd_cur_addr[31:16],
            wr_step_lo[15-ADDR_LSB:0], {ADDR_LSB{1'b0}}};
    end else begin : g_wr_addr_plain
        assign wr_cmd_next_addr = wr_cmd_row_addr_cur + wr_cfg_row_stride;
        assign wr_cmd_step_addr = wr_cmd_cur_addr + (REG_WIDTH'(wr_aw_beats) << ADDR_LSB);
    end

    // 中止期间保留已有效且正在等待接收的写数据拍。
    // 后续已接收写地址对应的突发使用零字节使能完成，不再等待上游数据。
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_abort <= 1'b0;
            wr_abort_hold_valid <= 1'b0;
            wr_abort_hold_data <= '0;
            wr_abort_hold_mask <= '0;
        end else begin
            if (abort) wr_abort <= 1'b1;
            else if (!wr_active) wr_abort <= 1'b0;
            if (abort && !wr_abort && m_axi_wvalid && !m_axi_wready) begin
                wr_abort_hold_valid <= 1'b1;
                wr_abort_hold_data <= m_axi_wdata;
                wr_abort_hold_mask <= m_axi_wstrb;
            end else if (wr_abort_hold_valid && wr_w_hs) begin
                wr_abort_hold_valid <= 1'b0;
            end
        end
    end

    assign wr_busy  = wr_active;
    assign wr_done  = wr_done_r;
    assign wr_error = wr_error_r;

    wire [BEAT_CNT_W-1:0] wr_cfg_burst_len_ext = BEAT_CNT_W'(wr_cfg_burst_len_m1);
    wire [ADDR_LSB-1:0] wr_row_offset = wr_data_row_addr_cur[ADDR_LSB-1:0];
    wire wr_row_cross = (wr_row_offset != '0);
    // 剩余末拍计数已包含跨字偏移，归零即为当前行最后一拍。
    wire wr_row_end = wr_row_end_q;
    wire wr_tail_beat = wr_row_cross && wr_row_end;

    logic [12-ADDR_LSB-1:0] wr_segment_page_offset [2];
    beat_count_t wr_remaining_last_beat [2];
    beat_count_t wr_selected_last_beat [2];

    assign wr_segment_page_offset[0] = wr_cmd_cur_addr[11:ADDR_LSB];
    assign wr_segment_page_offset[1] = wr_data_page_offset;
    assign wr_remaining_last_beat[0] = wr_cmd_rem_last_beat;
    assign wr_remaining_last_beat[1] = wr_data_rem_last_beat;

    for (genvar segment = 0; segment < 2; segment++) begin : g_write_segment
        logic [12-ADDR_LSB-1:0] page_last_beat;
        beat_count_t boundary_last_beat;
        logic remaining_within_page;
        logic remaining_within_burst;
        logic page_within_burst;

        // 页内偏移已寄存，取反直接得到页内可传输的末拍编号。
        assign page_last_beat = ~wr_segment_page_offset[segment];
        assign remaining_within_burst = wr_remaining_last_beat[segment] < beat_count_t'(MAX_BURST_BEATS);
        if ((12 - ADDR_LSB) > 8 && MAX_BURST_BEATS <= 256) begin : g_fast_page_cmp
            logic page_ge_256;
            assign page_ge_256 = |page_last_beat[12-ADDR_LSB-1:8];
            assign page_within_burst = !page_ge_256 &&
                (page_last_beat[7:0] < 8'(MAX_BURST_BEATS - 1));
            assign remaining_within_page = page_ge_256 ||
                (wr_remaining_last_beat[segment][7:0] <= page_last_beat[7:0]);
            assign boundary_last_beat = page_within_burst ?
                {1'b0, page_last_beat[7:0]} : beat_count_t'(MAX_BURST_BEATS - 1);
        end else begin : g_gen_page_cmp
            assign page_within_burst = 13'(page_last_beat) < 13'(MAX_BURST_BEATS - 1);
            assign remaining_within_page = 13'(wr_remaining_last_beat[segment]) <= 13'(page_last_beat);
            assign boundary_last_beat = page_within_burst ?
                beat_count_t'(page_last_beat) : beat_count_t'(MAX_BURST_BEATS - 1);
        end
        assign wr_selected_last_beat[segment] = (remaining_within_burst && remaining_within_page) ?
            wr_remaining_last_beat[segment] : boundary_last_beat;
    end
    wire wr_need_src_beat = !wr_tail_beat;
    wire wr_can_issue_aw = wr_active && !abort && !wr_abort &&
                            (wr_cmd_row_cnt < wr_cfg_rows) &&
                            (wr_outstanding_cnt < WR_OUTS_W'(WR_OUTS_MAX));
    wire wr_can_start_data = wr_active && !wr_data_active &&
                              (wr_pending_data_cnt != '0);
    wire wr_segment_done = wr_w_hs && m_axi_wlast;

    logic [BUS_WIDTH-1:0] wr_aligned_wdata;
    logic [BUS_WIDTH/8-1:0] wr_aligned_wstrb;
    logic [2*BUS_WIDTH-1:0] wr_shifted_data;
    logic [2*BYTE_PER_BEAT-1:0] wr_shifted_mask;

    // 单字宽分级字节左旋：当前字与后续尾字共享同一套旋转字节，
    // 按字节位置单级选择尾字或旋转字，消除 2*BUS_WIDTH 宽移位器、按位 OR 及多层 cross/tail 选择。
    if (BYTE_PER_BEAT == 8 && ADDR_LSB == 3) begin : g_write_rot_64b
        logic [BUS_WIDTH-1:0] wr_rot_lo_data, wr_rot_data;
        logic [BYTE_PER_BEAT-1:0] wr_rot_lo_mask, wr_rot_mask;
        for (genvar jb = 0; jb < 8; jb++) begin : g_wr_rot_lo
            always_comb begin
                case (wr_row_offset[1:0])
                    2'd0: begin
                        wr_rot_lo_data[8*jb +: 8] = src_wdata[8*((jb + 0) & 7) +: 8];
                        wr_rot_lo_mask[jb]        = src_wmask[(jb + 0) & 7];
                    end
                    2'd1: begin
                        wr_rot_lo_data[8*jb +: 8] = src_wdata[8*((jb + 7) & 7) +: 8];
                        wr_rot_lo_mask[jb]        = src_wmask[(jb + 7) & 7];
                    end
                    2'd2: begin
                        wr_rot_lo_data[8*jb +: 8] = src_wdata[8*((jb + 6) & 7) +: 8];
                        wr_rot_lo_mask[jb]        = src_wmask[(jb + 6) & 7];
                    end
                    2'd3: begin
                        wr_rot_lo_data[8*jb +: 8] = src_wdata[8*((jb + 5) & 7) +: 8];
                        wr_rot_lo_mask[jb]        = src_wmask[(jb + 5) & 7];
                    end
                endcase
            end
        end
        assign wr_rot_data = wr_row_offset[2] ?
            {wr_rot_lo_data[31:0], wr_rot_lo_data[63:32]} : wr_rot_lo_data;
        assign wr_rot_mask = wr_row_offset[2] ?
            {wr_rot_lo_mask[3:0], wr_rot_lo_mask[7:4]} : wr_rot_lo_mask;

        assign wr_shifted_data[BUS_WIDTH-1:0] = '0;
        assign wr_shifted_mask[BYTE_PER_BEAT-1:0] = '0;
        for (genvar lane = 0; lane < 8; lane++) begin : g_wr_byte_sel
            localparam int unsigned p_swap = (lane ^ 4);
            wire belongs_to_tail = (lane < 7) && (wr_row_offset > 3'(lane));
            wire use_tail_byte   = wr_tail_beat || belongs_to_tail;
            assign wr_aligned_wdata[8*lane +: 8] = use_tail_byte ?
                wr_tail_data[8*lane +: 8] :
                (wr_row_offset[2] ? wr_rot_lo_data[8*p_swap +: 8] : wr_rot_lo_data[8*lane +: 8]);
            assign wr_aligned_wstrb[lane] = use_tail_byte ?
                wr_tail_mask[lane] :
                (wr_row_offset[2] ? wr_rot_lo_mask[p_swap] : wr_rot_lo_mask[lane]);
            assign wr_shifted_data[BUS_WIDTH+8*lane +: 8] = belongs_to_tail ?
                (wr_row_offset[2] ? wr_rot_lo_data[8*p_swap +: 8] : wr_rot_lo_data[8*lane +: 8]) : 8'd0;
            assign wr_shifted_mask[BYTE_PER_BEAT+lane] = belongs_to_tail ?
                (wr_row_offset[2] ? wr_rot_lo_mask[p_swap] : wr_rot_lo_mask[lane]) : 1'b0;
        end
    end else if (BYTE_PER_BEAT > 1 && BYTE_PER_BEAT == (1 << ADDR_LSB)) begin : g_write_rotation
        logic [2*BUS_WIDTH-1:0] repeated_data;
        logic [2*BYTE_PER_BEAT-1:0] repeated_mask;
        logic [BUS_WIDTH-1:0] rotated_data;
        logic [BYTE_PER_BEAT-1:0] rotated_mask;

        assign repeated_data = {src_wdata, src_wdata} << {wr_row_offset, 3'b000};
        assign repeated_mask = {src_wmask, src_wmask} << wr_row_offset;
        assign rotated_data = repeated_data[2*BUS_WIDTH-1:BUS_WIDTH];
        assign rotated_mask = repeated_mask[2*BYTE_PER_BEAT-1:BYTE_PER_BEAT];
        assign wr_shifted_data[BUS_WIDTH-1:0] = '0;
        assign wr_shifted_mask[BYTE_PER_BEAT-1:0] = '0;
        for (genvar lane = 0; lane < BYTE_PER_BEAT; lane++) begin : g_byte
            wire belongs_to_tail = wr_row_offset > ADDR_LSB'(lane);
            wire use_tail_byte   = wr_tail_beat || belongs_to_tail;
            assign wr_aligned_wdata[8*lane +: 8] = use_tail_byte ?
                wr_tail_data[8*lane +: 8] : rotated_data[8*lane +: 8];
            assign wr_aligned_wstrb[lane] = use_tail_byte ?
                wr_tail_mask[lane] : rotated_mask[lane];
            assign wr_shifted_data[BUS_WIDTH+8*lane +: 8] = belongs_to_tail ?
                rotated_data[8*lane +: 8] : 8'b0;
            assign wr_shifted_mask[BYTE_PER_BEAT+lane] = belongs_to_tail ?
                rotated_mask[lane] : 1'b0;
        end
    end else begin : g_write_shift
        assign wr_shifted_data = {{BUS_WIDTH{1'b0}}, src_wdata} << {wr_row_offset, 3'b000};
        assign wr_shifted_mask = {{BYTE_PER_BEAT{1'b0}}, src_wmask} << wr_row_offset;
        always_comb begin
            wr_aligned_wdata = src_wdata;
            wr_aligned_wstrb = src_wmask;
            if (wr_row_cross) begin
                if (wr_tail_beat) begin
                    wr_aligned_wdata = wr_tail_data;
                    wr_aligned_wstrb = wr_tail_mask;
                end else begin
                    wr_aligned_wdata = wr_shifted_data[BUS_WIDTH-1:0] | wr_tail_data;
                    wr_aligned_wstrb = wr_shifted_mask[BYTE_PER_BEAT-1:0] | wr_tail_mask;
                end
            end
        end
    end

    assign m_axi_awsize  = 3'(AXI_SIZE_VALUE);
    assign m_axi_awburst = 2'b01; // 地址递增突发
    assign m_axi_wdata   = wr_abort_hold_valid ? wr_abort_hold_data :
                          wr_abort ? '0 : wr_aligned_wdata;
    assign m_axi_wstrb   = wr_abort_hold_valid ? wr_abort_hold_mask :
                          wr_abort ? '0 : wr_aligned_wstrb;
    assign m_axi_wvalid  = wr_active && wr_data_active &&
                           (wr_abort || (wr_need_src_beat ? src_wvalid : 1'b1));
    assign m_axi_wlast   = (wr_segment_beat_cnt == wr_segment_last_beat);
    assign m_axi_bready  = wr_active;
    assign src_wready    = wr_active && wr_data_active && !wr_abort &&
                           wr_need_src_beat && m_axi_wready;

    wire last_wr_b = wr_b_hs && (wr_outstanding_cnt == WR_OUTS_W'(1)) &&
        (wr_cmd_row_cnt == wr_cfg_rows) && !m_axi_awvalid_int;
    wire wr_abort_drained = wr_abort && !m_axi_awvalid_int &&
        wr_outstanding_cnt == '0 && !wr_data_active && wr_pending_data_cnt == '0;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_done_r <= 1'b0;
        end else begin
            wr_done_r <= wr_active && (last_wr_b || wr_abort_drained);
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_active           <= 1'b0;
            wr_cfg_row_stride   <= '0;
            wr_cfg_rows         <= '0;
            wr_cfg_burst_len_m1 <= '0;
            wr_cfg_burst_len_p1 <= beat_count_t'(1);
            wr_error_r          <= 1'b0;
        end else if (wr_start && !wr_active && !abort) begin
            wr_active           <= 1'b1;
            wr_cfg_row_stride   <= wr_row_stride;
            wr_cfg_rows         <= write_row_count_t'(wr_rows_to_write);
            wr_cfg_burst_len_m1 <= wr_burst_len_m1;
            wr_cfg_burst_len_p1 <= beat_count_t'(wr_burst_len_m1) + beat_count_t'(1);
            wr_error_r          <= 1'b0;
        end else begin
            if (wr_b_hs && m_axi_bresp[1]) wr_error_r <= 1'b1;
            if (wr_done_r) wr_active <= 1'b0;
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            m_axi_awvalid_int <= 1'b0;
            m_axi_awaddr_int  <= '0;
            m_axi_awlen_int   <= '0;
            wr_cmd_row_cnt <= '0;
            wr_cmd_row_addr_cur <= '0;
            wr_cmd_cur_addr <= '0;
            wr_cmd_rem_last_beat <= '0;
            wr_cmd_next_lo_q <= '0;
            wr_data_row_cnt <= '0;
            wr_data_row_addr_cur <= '0;
            wr_data_page_offset <= '0;
            wr_data_rem_last_beat <= '0;
            wr_row_end_q <= 1'b0;
            wr_segment_beat_cnt <= '0;
            wr_segment_last_beat <= '0;
            wr_tail_data   <= '0;
            wr_tail_mask   <= '0;
            wr_data_active <= 1'b0;
            wr_outstanding_cnt <= '0;
            wr_pending_data_cnt <= '0;
        end else if (wr_start && !wr_active && !abort) begin
            m_axi_awvalid_int <= 1'b0;
            m_axi_awaddr_int  <= wr_base_addr;
            m_axi_awlen_int   <= wr_burst_len_m1;
            wr_cmd_row_cnt <= '0;
            wr_cmd_row_addr_cur <= wr_base_addr;
            wr_cmd_cur_addr <= {wr_base_addr[REG_WIDTH-1:ADDR_LSB], {ADDR_LSB{1'b0}}};
            wr_cmd_rem_last_beat <= beat_count_t'(wr_burst_len_m1) +
                beat_count_t'(wr_base_addr[ADDR_LSB-1:0] != '0);
            wr_data_row_cnt <= '0;
            wr_cmd_next_lo_q <= '0;
            wr_data_row_addr_cur <= wr_base_addr[11:0];
            wr_data_page_offset <= wr_base_addr[11:ADDR_LSB];
            wr_data_rem_last_beat <= beat_count_t'(wr_burst_len_m1) +
                beat_count_t'(wr_base_addr[ADDR_LSB-1:0] != '0);
            wr_row_end_q <= (wr_burst_len_m1 == 8'd0) && (wr_base_addr[ADDR_LSB-1:0] == '0);
            wr_segment_beat_cnt <= '0;
            wr_segment_last_beat <= '0;
            wr_tail_data   <= '0;
            wr_tail_mask   <= '0;
            wr_data_active <= 1'b0;
            wr_outstanding_cnt <= '0;
            wr_pending_data_cnt <= '0;
        end else if (wr_active) begin
            if (wr_done_r) begin
                m_axi_awvalid_int <= 1'b0;
                wr_data_active <= 1'b0;
                wr_outstanding_cnt <= '0;
                wr_pending_data_cnt <= '0;
            end else begin
                if (wr_aw_hs) begin
                    m_axi_awvalid_int <= 1'b0;
                    if (beat_count_t'(m_axi_awlen_int) == wr_cmd_rem_last_beat) begin
                        wr_cmd_row_cnt <= wr_cmd_row_cnt + write_row_count_t'(1);
                        wr_cmd_row_addr_cur <= wr_cmd_next_addr;
                        wr_cmd_cur_addr <= {wr_cmd_next_addr[REG_WIDTH-1:ADDR_LSB], {ADDR_LSB{1'b0}}};
                        wr_cmd_rem_last_beat <= (wr_cmd_next_addr[ADDR_LSB-1:0] != '0) ?
                            wr_cfg_burst_len_p1 : wr_cfg_burst_len_ext;
                    end else begin
                        wr_cmd_cur_addr <= wr_cmd_step_addr;
                        wr_cmd_rem_last_beat <= wr_cmd_rem_last_beat - wr_aw_beats;
                    end
                end else if (!m_axi_awvalid_int && wr_can_issue_aw) begin
                    m_axi_awvalid_int <= 1'b1;
                    m_axi_awaddr_int  <= wr_cmd_cur_addr;
                    m_axi_awlen_int   <= 8'(wr_selected_last_beat[0]);
                    if (REG_WIDTH == 32) wr_cmd_next_lo_q <= {1'b0, wr_cmd_row_addr_cur[15:0]} + {1'b0, wr_cfg_row_stride[15:0]};
                end

                unique case ({wr_aw_hs, wr_b_hs})
                    2'b10: wr_outstanding_cnt <= wr_outstanding_cnt + 1'b1;
                    2'b01: wr_outstanding_cnt <= wr_outstanding_cnt - 1'b1;
                    default: wr_outstanding_cnt <= wr_outstanding_cnt;
                endcase

                // 已接收物理写地址与已完成写数据突发分别计数，逻辑行进度独立保存。
                unique case ({wr_aw_hs, wr_segment_done})
                    2'b10: wr_pending_data_cnt <= wr_pending_increment;
                    2'b01: wr_pending_data_cnt <= wr_pending_decrement;
                    default: wr_pending_data_cnt <= wr_pending_data_cnt;
                endcase

                if (wr_can_start_data) begin
                    wr_data_active <= 1'b1;
                    wr_segment_beat_cnt <= '0;
                    wr_segment_last_beat <= wr_selected_last_beat[1];
                end

                if (wr_w_hs) begin
                    if (wr_segment_done) begin
                        wr_data_active <= 1'b0;
                        wr_segment_beat_cnt <= '0;
                    end else begin
                        wr_segment_beat_cnt <= wr_segment_beat_cnt + beat_count_t'(1);
                    end
                    if (wr_need_src_beat && wr_row_cross) begin
                        wr_tail_data <= wr_shifted_data[2*BUS_WIDTH-1:BUS_WIDTH];
                        wr_tail_mask <= wr_shifted_mask[2*BYTE_PER_BEAT-1:BYTE_PER_BEAT];
                    end
                    if (wr_row_end) begin
                        wr_data_active <= 1'b0;
                        wr_data_row_cnt <= wr_data_row_cnt + write_row_count_t'(1);
                        wr_data_row_addr_cur <= wr_data_next_addr_12b;
                        wr_data_page_offset <= wr_data_next_addr_12b[11:ADDR_LSB];
                        wr_data_rem_last_beat <= (wr_data_next_addr_12b[ADDR_LSB-1:0] != '0) ?
                            wr_cfg_burst_len_p1 : wr_cfg_burst_len_ext;
                        wr_row_end_q <= (wr_cfg_burst_len_m1 == 8'd0) &&
                            (wr_data_next_addr_12b[ADDR_LSB-1:0] == '0);
                        wr_tail_data   <= '0;
                        wr_tail_mask   <= '0;
                    end else begin
                        wr_data_page_offset <= wr_data_page_offset + (12-ADDR_LSB)'(1);
                        wr_data_rem_last_beat <= wr_data_rem_last_beat - beat_count_t'(1);
                        wr_row_end_q <= (wr_data_rem_last_beat == beat_count_t'(1));
                    end
                end

            end
        end else begin
            m_axi_awvalid_int <= 1'b0;
            wr_cmd_row_cnt <= '0;
            wr_cmd_row_addr_cur <= '0;
            wr_cmd_cur_addr <= '0;
            wr_cmd_rem_last_beat <= '0;
            wr_cmd_next_lo_q <= '0;
            wr_data_row_cnt <= '0;
            wr_data_row_addr_cur <= '0;
            wr_data_page_offset <= '0;
            wr_data_rem_last_beat <= '0;
            wr_row_end_q <= 1'b0;
            wr_segment_beat_cnt <= '0;
            wr_segment_last_beat <= '0;
            wr_tail_data   <= '0;
            wr_tail_mask   <= '0;
            wr_data_active <= 1'b0;
            wr_outstanding_cnt <= '0;
            wr_pending_data_cnt <= '0;
        end
    end


  assign m_axi_awaddr = m_axi_awaddr_int;
  assign m_axi_awlen = m_axi_awlen_int;
  assign m_axi_awvalid = m_axi_awvalid_int;
  assign rd_response_tag = rd_response_tag_int;
endmodule

`default_nettype wire
