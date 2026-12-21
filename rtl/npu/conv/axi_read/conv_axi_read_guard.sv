// -----------------------------------------------------------------------------
// 模块文件: conv_axi_read_guard.sv
// 功能说明: 卷积 AXI 读越界与 4KB 页边界保护单元
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/axi_read/conv_guard_page_boundary.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 检查完整字突发是否位于当前 4 KiB 页内。
module conv_guard_page_boundary #(parameter int p_width=9)(
    input wire [p_width-1:0] i_offset, // 当前页内的起始字索引
    input wire [7:0] i_length, // 突发字数减一
    output wire o_fits // 最后一个字仍位于当前页内
);
    wire [p_width:0] page_last = {1'b0, i_offset} + (p_width + 1)'(i_length);
    assign o_fits = !page_last[p_width];
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/axi_read/conv_guard_range_compare.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
module conv_guard_range_compare #(
    parameter int unsigned p_width = 33,
    parameter bit p_preserve_equal_output = 1'b1
) (
    input wire [p_width-1:0] i_a,
    input wire [p_width-1:0] i_b,
    output wire o_less,
    output wire o_equal
);
    assign o_less  = (i_a < i_b);
    assign o_equal = (i_a == i_b);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/axi_read/conv_guard_read_valid.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 合并保存的读取请求与完成页边界检查的直通请求。
module conv_guard_read_valid (
    input wire i_stored, // 保存状态产生的地址请求
    input wire i_direct, // 直通请求满足模式和格式条件
    input wire i_page, // 直通突发全部位于当前页
    output wire o_valid // 外部读取地址请求有效
);
    assign o_valid = i_stored || (i_direct && i_page);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/axi_read/conv_axi_read_guard.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// The native block DMA aligns reads to complete words and may fetch tail
// padding. During Conv, restrict external reads to the four real allocations
// (OHWI weights, bias, multipliers, shifts), returning zero for padding lanes.
// Safe bursts remain bursts. Boundary requests use single word/byte transfers.
// GEMM can retain its direct path while splitting bursts at 4 KiB boundaries.
module conv_axi_read_guard #( // 将外部读取限制在已配置的有效字节区间，并处理尾部补零和突发边界。
    parameter int ADDR_W=32, DATA_W=32,
    parameter bit SPLIT_GEMM_4K=1'b0,
    parameter int READ_OUTSTANDING=4
) (
    input wire clk /* 模块工作时钟。 */, rst_n /* 低有效复位输入。 */, enable /* 启用卷积有效字节区间保护。 */, cfg_valid /* 接收四个允许读取的地址区间。 */,
    input wire [31:0] cfg_base[4], // 四个允许读取区间的起始字节地址。
    input wire [32:0] cfg_end[4], // 四个读取区间的右端地址，不包含该地址。
    input wire s_arvalid /* 上游 AXI 接口：读地址请求有效。 */, output wire s_arready /* 上游 AXI 接口：能够接收读地址请求。 */,
    input wire s_bypass_guard = 1'b0,
    input wire [ADDR_W-1:0] s_araddr, // 上游 AXI 接口：读事务起始字节地址。
    input wire [7:0] s_arlen, // 上游 AXI 接口：读突发的传输拍数减一。
    input wire [2:0] s_arsize, // 上游 AXI 接口：每拍读取字节数的二进制对数。
    input wire [1:0] s_arburst, // 上游 AXI 接口：读事务的突发类型。
    output wire s_rvalid /* 上游 AXI 接口：返回的读取数据有效。 */, input wire s_rready /* 上游 AXI 接口：能够接收读取响应。 */,
    output wire [DATA_W-1:0] s_rdata, // 上游 AXI 接口：读取响应的数据。
    output wire [1:0] s_rresp /* 上游 AXI 接口：读取响应的状态编码。 */, output wire s_rlast /* 上游 AXI 接口：当前读突发的最后一拍。 */,
    output wire m_arvalid /* 外部 AXI 接口：读地址请求有效。 */, o_arb_arvalid /* 提供给共享读仲裁器的当前地址请求资格。 */, input wire m_arready /* 外部 AXI 接口：能够接收读地址请求。 */,
    output wire [ADDR_W-1:0] m_araddr, // 外部 AXI 接口：读事务起始字节地址。
    output wire [7:0] m_arlen, // 外部 AXI 接口：读突发的传输拍数减一。
    output wire [2:0] m_arsize, // 外部 AXI 接口：每拍读取字节数的二进制对数。
    output wire [1:0] m_arburst, // 外部 AXI 接口：读事务的突发类型。
    input wire m_rvalid /* 外部 AXI 接口：返回的读取数据有效。 */, output wire m_rready /* 外部 AXI 接口：能够接收读取响应。 */,
    input wire [DATA_W-1:0] m_rdata, // 外部 AXI 接口：读取响应的数据。
    input wire [1:0] m_rresp /* 外部 AXI 接口：读取响应的状态编码。 */, input wire m_rlast /* 外部 AXI 接口：当前读突发的最后一拍。 */,
    output wire idle // 地址保护逻辑及已接收读取事务均已空闲。
);

    logic [ADDR_W-1:0] m_araddr_int;
    logic [1:0] m_arburst_int;
    logic [7:0] m_arlen_int;
    logic [2:0] m_arsize_int;
    logic m_arvalid_int;
    logic s_arready_int;
    logic [DATA_W-1:0] s_rdata_int;
    logic s_rlast_int;
    logic [1:0] s_rresp_int;
    logic s_rvalid_int;

    localparam int BUS_BYTES    = DATA_W / 8;
    localparam int BUS_SHIFT    = $clog2(BUS_BYTES);
    localparam int p_word_width = 33 - BUS_SHIFT;
    localparam int OUTS_W       = READ_OUTSTANDING < 2 ? 1 : $clog2(READ_OUTSTANDING + 1);

    typedef enum logic [2:0] {IDLE, CHECK, FAST_AR, FAST_R, PREP, WORD_AR, WORD_R, OUT} state_t;
    state_t state;
    logic [1:0] alloc_idx_q;

    logic [31:0] base_q[4];
    logic [32:0] end_q[4];
    // Keep the 33rd-bit carry on the word cursor so a burst starting at
    // 0xffff_fffc never wraps into an unrelated low-address allocation.
    // Accepted requests are bus-word aligned (s_araddr[BUS_SHIFT-1:0] == 0).
    logic [p_word_width-1:0] addr_word_q;
    logic [7:0] len_q, beat_q;
    logic [BUS_BYTES-1:0] pending_mask;
    logic [BUS_SHIFT-1:0] lane;
    logic whole_word, error_q, bypass_q;
    logic [DATA_W-1:0] word_q;
    logic fast_slot0;
    logic [32:0] request_addr_ext;
    logic request_page_fits;
    logic request_format_legal;
    logic direct_legal;
    logic alloc_fast_match;
    logic [BUS_SHIFT-1:0] selected_lane;
    logic [ADDR_W-1:0] selected_word_addr;
    logic [OUTS_W-1:0] direct_outstanding;
    logic [BUS_BYTES-1:0] alloc_mask;
    logic [BUS_BYTES-1:0] next_pending_mask;
    logic [3:0] base_present_q;
    logic [BUS_BYTES-1:0] lane_onehot;
    logic [1:0] cmp_idx;
    logic [31:0] sel_base;
    logic [32:0] sel_end;
    logic sel_present;

    wire addr_overflow = addr_word_q[p_word_width-1];
    wire direct_mode   = SPLIT_GEMM_4K && !enable && (state == IDLE);
    wire direct_ar     = direct_mode && direct_legal && s_arvalid && m_arready;
    wire direct_last   = direct_mode && m_rvalid && s_rready && m_rlast;

    assign request_addr_ext = 33'(s_araddr);

    // 预寄存当前比较槽 sel_base_q/sel_end_q/sel_present_q，消除 diff_base/diff_end 减法器前的 4:1 多路选择器。
    logic [31:0] sel_base_q;
    logic [32:0] sel_end_q;
    logic        sel_present_q;
    assign cmp_idx     = (state == IDLE) ? 2'd0 : alloc_idx_q;
    assign sel_base    = sel_base_q;
    assign sel_end     = sel_end_q;
    assign sel_present = sel_present_q;
    wire unused_cmp_idx = ^cmp_idx;

    if (BUS_SHIFT <= 4) begin : g_page_range
        localparam int p_page_word_w = 12 - BUS_SHIFT;
        logic [p_page_word_w-1:0] page_off_in;
        logic [7:0]               page_len_in;
        logic [20:0]              page_hi_in;
        logic [p_page_word_w:0]   page_last_word;
        logic                     burst_end_wrap;
        logic                     use_burst_cmp;
        logic [p_word_width-1:0]  cmp_base_word;
        logic [p_word_width-1:0]  cmp_end_word;

        assign page_off_in = (state == IDLE) ? request_addr_ext[11:BUS_SHIFT] : addr_word_q[p_page_word_w-1:0];
        assign page_len_in = (state == IDLE) ? s_arlen : len_q;
        assign page_hi_in  = (state == IDLE) ? request_addr_ext[32:12] : addr_word_q[p_word_width-1:p_page_word_w];
        assign page_last_word    = {1'b0, page_off_in} + (p_page_word_w + 1)'(page_len_in);
        assign request_page_fits = !page_last_word[p_page_word_w];
        // 保留33位地址运算的回绕语义；32位地址配置会将此项化简为零。
        assign burst_end_wrap    = (&page_hi_in) && (&page_last_word[p_page_word_w-1:0]);

        assign use_burst_cmp = (state == IDLE) || (state == CHECK);
        assign cmp_base_word = (state == IDLE) ? request_addr_ext[32:BUS_SHIFT] : addr_word_q;
        assign cmp_end_word  = use_burst_cmp
            ? {page_hi_in, page_last_word[p_page_word_w-1:0]}
            : addr_word_q;

        wire [p_word_width:0] diff_base = {2'b00, sel_base[31:BUS_SHIFT]} - {1'b0, cmp_base_word};
        wire [p_word_width:0] diff_end  = {1'b0, cmp_end_word} - {1'b0, sel_end[32:BUS_SHIFT]};
        wire after_base_word   = diff_base[p_word_width];
        wire at_base_word      = (diff_base[p_word_width-1:0] == '0);
        wire before_end_word   = diff_end[p_word_width];
        wire at_end_word       = (diff_end[p_word_width-1:0] == '0);
        wire base_word_aligned = (sel_base[BUS_SHIFT-1:0] == '0);

        // IDLE / CHECK 态快速突发检查（配合 request_format_legal 与 request_page_fits，等价于 33 位字节区间包含）。
        assign alloc_fast_match = sel_present &&
            (after_base_word || (at_base_word && base_word_aligned)) &&
            (burst_end_wrap || before_end_word);

        // PREP 态逐字节有效掩码生成。
        for (genvar byte_lane = 0; byte_lane < BUS_BYTES; byte_lane++) begin : g_byte_lane
            wire after_base_byte, before_end_byte;
            if (byte_lane == BUS_BYTES - 1) begin : g_last_byte
                assign after_base_byte = 1'b1;
                assign before_end_byte = 1'b0;
            end else begin : g_offset_compare
                assign after_base_byte = BUS_SHIFT'(byte_lane) >= sel_base[BUS_SHIFT-1:0];
                assign before_end_byte = BUS_SHIFT'(byte_lane) < sel_end[BUS_SHIFT-1:0];
            end
            assign alloc_mask[byte_lane] = sel_present &&
                (after_base_word || (at_base_word && after_base_byte)) &&
                (before_end_word || (at_end_word && before_end_byte));
        end
    end else begin : g_wide_bus_range
        logic [32:0] burst_base_ext, burst_end_ext;
        logic [7:0]  burst_len_cur;
        assign burst_base_ext = (state == IDLE) ? request_addr_ext : {addr_word_q, {BUS_SHIFT{1'b0}}};
        assign burst_len_cur  = (state == IDLE) ? s_arlen : len_q;
        assign burst_end_ext  = burst_base_ext + ((33'(burst_len_cur) + 33'd1) << BUS_SHIFT);
        assign request_page_fits = {1'b0, s_araddr[11:0]} + ((13'(s_arlen) + 13'd1) << BUS_SHIFT) <= 13'd4096;

        wire after_base_word = ({1'b0, sel_base[31:BUS_SHIFT]} < addr_word_q);
        wire at_base_word    = ({1'b0, sel_base[31:BUS_SHIFT]} == addr_word_q);
        wire before_end_word = (addr_word_q < sel_end[32:BUS_SHIFT]);
        wire at_end_word     = (addr_word_q == sel_end[32:BUS_SHIFT]);
        wire below_base      = (burst_base_ext < {1'b0, sel_base});
        wire after_end       = (sel_end < burst_end_ext);

        assign alloc_fast_match = sel_present && !below_base && !after_end;
        for (genvar byte_lane = 0; byte_lane < BUS_BYTES; byte_lane++) begin : g_byte_lane
            wire after_base_byte, before_end_byte;
            if (byte_lane == BUS_BYTES - 1) begin : g_last_byte
                assign after_base_byte = 1'b1;
                assign before_end_byte = 1'b0;
            end else begin : g_offset_compare
                assign after_base_byte = BUS_SHIFT'(byte_lane) >= sel_base[BUS_SHIFT-1:0];
                assign before_end_byte = BUS_SHIFT'(byte_lane) < sel_end[BUS_SHIFT-1:0];
            end
            assign alloc_mask[byte_lane] = sel_present &&
                (after_base_word || (at_base_word && after_base_byte)) &&
                (before_end_word || (at_end_word && before_end_byte));
        end
    end

    assign next_pending_mask = pending_mask | alloc_mask;

    // 直接传输只检查 AXI 请求格式和页范围；分配区间检查由卷积请求使用。
    assign request_format_legal = (s_arsize == 3'(BUS_SHIFT)) &&
                                  (s_arburst == 2'b01) && (s_araddr[BUS_SHIFT-1:0] == '0);
    assign direct_legal = request_format_legal && request_page_fits;
    assign fast_slot0   = direct_legal && (!enable || s_bypass_guard || alloc_fast_match);

    if (BUS_BYTES == 8) begin : g_lane_enc_8
        wire       low4_any = |pending_mask[3:0];
        wire       hi4_any  = |pending_mask[7:4];
        wire [1:0] lane_lo2 = pending_mask[0] ? 2'd0 :
                              pending_mask[1] ? 2'd1 :
                              pending_mask[2] ? 2'd2 : 2'd3;
        wire [1:0] lane_hi2 = pending_mask[4] ? 2'd0 :
                              pending_mask[5] ? 2'd1 :
                              pending_mask[6] ? 2'd2 : 2'd3;
        always_comb begin
            lane = low4_any ? {1'b0, lane_lo2} : (hi4_any ? {1'b1, lane_hi2} : 3'd0);
            lane_onehot = 8'd0;
            for (int b = 7; b >= 0; b--) begin
                if (pending_mask[b]) begin
                    lane_onehot = 8'd1 << b;
                end
            end
            whole_word = &pending_mask;
        end
    end else begin : g_lane_enc_gen
        always_comb begin
            lane = '0;
            lane_onehot = '0;
            for (int b = BUS_BYTES - 1; b >= 0; b--) begin
                if (pending_mask[b]) begin
                    lane = BUS_SHIFT'(b);
                    lane_onehot = BUS_BYTES'(1) << b;
                end
            end
            whole_word = &pending_mask;
        end
    end

    assign selected_lane      = (state == WORD_AR && !whole_word) ? lane : '0;
    assign selected_word_addr = {addr_word_q[ADDR_W-BUS_SHIFT-1:0], selected_lane};
    assign idle               = (state == IDLE) && (direct_outstanding == '0);
    // 通道仲裁直接读取保护模式的待发状态，直通请求继续使用完整格式和页范围检查。
    assign o_arb_arvalid      = enable && (state == FAST_AR || state == WORD_AR);

    // 单字返回独立接收；直通与整段返回并行选择下游就绪状态。
    if (SPLIT_GEMM_4K) begin : g_split_response_ready
        assign m_rready = (state == WORD_R) ||
            (s_rready && ((state == FAST_R) || (!enable && state == IDLE)));
    end else begin : g_response_ready
        assign m_rready = (enable && state == WORD_R) ||
            (s_rready && (!enable || state == FAST_R));
    end

    logic m_arvalid_reference;
    logic parallel_read_valid;
    if (SPLIT_GEMM_4K) begin : g_parallel_read_valid
        logic stored_request, direct_request;
        assign stored_request = (state == FAST_AR) || (state == WORD_AR);
        assign direct_request = !enable && (state == IDLE) && s_arvalid && request_format_legal;
        conv_guard_read_valid u_valid (
            .i_stored(stored_request), .i_direct(direct_request),
            .i_page(request_page_fits), .o_valid(parallel_read_valid)
        );
        always_comb begin
            m_arvalid_int = parallel_read_valid;
        end
    end else begin : g_direct_read_valid
        assign parallel_read_valid = m_arvalid_reference;
        assign m_arvalid_int = m_arvalid_reference;
    end

    always_comb begin
        s_arready_int = m_arready; s_rvalid_int = m_rvalid; s_rdata_int = m_rdata;
        s_rresp_int = m_rresp; s_rlast_int = m_rlast;
        m_arvalid_reference = s_arvalid; m_araddr_int = s_araddr; m_arlen_int = s_arlen;
        m_arsize_int = s_arsize; m_arburst_int = s_arburst;
        if (enable || SPLIT_GEMM_4K) begin
            s_arready_int = (state == IDLE);
            s_rvalid_int = (state == FAST_R && m_rvalid) || (state == OUT);
            s_rdata_int = (state == OUT) ? word_q : m_rdata;
            s_rresp_int = (state == OUT) ? (error_q ? 2'b10 : 2'b00) : m_rresp;
            s_rlast_int = (state == OUT) ? (beat_q == len_q) : m_rlast;
            m_arvalid_reference = (state == FAST_AR) || (state == WORD_AR);
            m_araddr_int = selected_word_addr;
            m_arlen_int = (state == FAST_AR) ? len_q : 8'd0;
            m_arsize_int = (state == WORD_AR && !whole_word) ? 3'd0 : 3'(BUS_SHIFT);
            m_arburst_int = 2'b01;
            if (direct_mode) begin
                s_arready_int = direct_legal ? m_arready : (direct_outstanding == '0);
                m_arvalid_reference = s_arvalid && direct_legal;
                m_araddr_int = s_araddr; m_arlen_int = s_arlen;
                m_arsize_int = s_arsize; m_arburst_int = s_arburst;
                s_rvalid_int = m_rvalid; s_rdata_int = m_rdata;
                s_rresp_int = m_rresp; s_rlast_int = m_rlast;
            end
        end
    end

    // 控制状态寄存器：保留低有效异步复位。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state              <= IDLE;
            alloc_idx_q        <= 2'd0;
            pending_mask       <= '0;
            error_q            <= 1'b0;
            direct_outstanding <= '0;
            base_present_q     <= 4'b0;
            sel_present_q      <= 1'b0;
        end else begin
            if (cfg_valid) begin
                for (int i = 0; i < 4; i++) begin
                    base_present_q[i] <= (cfg_base[i] != 32'd0);
                end
                sel_present_q <= (cfg_base[0] != 32'd0);
            end
            case ({direct_ar, direct_last})
                2'b10: direct_outstanding <= direct_outstanding + 1'b1;
                2'b01: direct_outstanding <= direct_outstanding - 1'b1;
                default: ;
            endcase
            if (enable || SPLIT_GEMM_4K) case (state)
                IDLE: if (s_arvalid && s_arready_int) begin
                    if (!direct_mode || !fast_slot0) begin
                        if (fast_slot0) begin
                            state <= FAST_AR;
                        end else if (direct_legal && (|base_present_q[3:1])) begin
                            state         <= CHECK;
                            alloc_idx_q   <= 2'd1;
                            sel_present_q <= base_present_q[1];
                        end else begin
                            state         <= PREP;
                            alloc_idx_q   <= 2'd0;
                            sel_present_q <= base_present_q[0];
                            pending_mask  <= '0;
                        end
                    end
                end
                CHECK: begin
                    if (alloc_fast_match) begin
                        state         <= FAST_AR;
                        sel_present_q <= base_present_q[0];
                    end else if (alloc_idx_q == 2'd3) begin
                        state         <= PREP;
                        alloc_idx_q   <= 2'd0;
                        sel_present_q <= base_present_q[0];
                        pending_mask  <= '0;
                    end else begin
                        alloc_idx_q   <= alloc_idx_q + 2'd1;
                        sel_present_q <= base_present_q[alloc_idx_q + 2'd1];
                    end
                end
                FAST_AR: if (m_arready) state <= FAST_R;
                FAST_R:  if (m_rvalid && m_rready && m_rlast) state <= IDLE;
                PREP: begin
                    if (!enable || bypass_q) begin
                        error_q      <= !enable && addr_overflow;
                        pending_mask <= !addr_overflow ? {BUS_BYTES{1'b1}} : '0;
                        state        <= addr_overflow ? OUT : WORD_AR;
                    end else begin
                        pending_mask <= next_pending_mask;
                        if (alloc_idx_q == 2'd3) begin
                            error_q       <= 1'b0;
                            sel_present_q <= base_present_q[0];
                            state         <= (next_pending_mask == '0) ? OUT : WORD_AR;
                        end else begin
                            alloc_idx_q   <= alloc_idx_q + 2'd1;
                            sel_present_q <= base_present_q[alloc_idx_q + 2'd1];
                        end
                    end
                end
                WORD_AR: if (m_arready) state <= WORD_R;
                WORD_R: if (m_rvalid && m_rready) begin
                    error_q <= error_q || m_rresp[1] || !m_rlast;
                    if (whole_word) begin
                        pending_mask <= '0;
                        state        <= OUT;
                    end else begin
                        pending_mask <= pending_mask & ~lane_onehot;
                        state        <= ((pending_mask & ~lane_onehot) == '0) ? OUT : WORD_AR;
                    end
                end
                OUT: if (s_rready) begin
                    if (beat_q == len_q) begin
                        state <= IDLE;
                    end else begin
                        state        <= PREP;
                        alloc_idx_q  <= 2'd0;
                        pending_mask <= '0;
                    end
                end
                default: state <= IDLE;
            endcase
        end
    end

    // 数据通路与区间配置寄存器：总在读取前写入，免除全局异步复位开销。
    always_ff @(posedge clk) begin
        if (cfg_valid) begin
            for (int i = 0; i < 4; i++) begin
                base_q[i] <= cfg_base[i];
                end_q[i]  <= cfg_end[i];
            end
            sel_base_q <= cfg_base[0];
            sel_end_q  <= cfg_end[0];
        end else if (enable || SPLIT_GEMM_4K) begin
            case (state)
                IDLE: if (s_arvalid && s_arready_int && (!direct_mode || !fast_slot0) && !fast_slot0 &&
                          direct_legal && (|base_present_q[3:1])) begin
                    sel_base_q <= base_q[1];
                    sel_end_q  <= end_q[1];
                end
                CHECK: begin
                    if (alloc_fast_match || (alloc_idx_q == 2'd3)) begin
                        sel_base_q <= base_q[0];
                        sel_end_q  <= end_q[0];
                    end else begin
                        sel_base_q <= base_q[alloc_idx_q + 2'd1];
                        sel_end_q  <= end_q[alloc_idx_q + 2'd1];
                    end
                end
                PREP: if (enable && !bypass_q) begin
                    if (alloc_idx_q == 2'd3) begin
                        sel_base_q <= base_q[0];
                        sel_end_q  <= end_q[0];
                    end else begin
                        sel_base_q <= base_q[alloc_idx_q + 2'd1];
                        sel_end_q  <= end_q[alloc_idx_q + 2'd1];
                    end
                end
                default: ;
            endcase
        end
        if (enable || SPLIT_GEMM_4K) case (state)
            IDLE: if (s_arvalid && s_arready_int) begin
                // direct_mode && fast_slot0 停留在 IDLE 时以下寄存器为无关态，去除 32-bit 比较器 CE 门控
                addr_word_q <= request_addr_ext[32:BUS_SHIFT];
                len_q       <= s_arlen;
                beat_q      <= '0;
                bypass_q    <= s_bypass_guard;
            end
            PREP: begin
                word_q <= '0;
            end
            WORD_R: if (m_rvalid && m_rready) begin
                if (whole_word) begin
                    word_q <= m_rdata;
                end else begin
                    for (int b = 0; b < BUS_BYTES; b++) begin
                        if (lane_onehot[b]) begin
                            word_q[b*8 +: 8] <= m_rdata[b*8 +: 8];
                        end
                    end
                end
            end
            OUT: if (s_rready && (beat_q != len_q)) begin
                addr_word_q <= addr_word_q + p_word_width'(1);
                beat_q      <= beat_q + 8'd1;
            end
            default: ;
        endcase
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
    initial begin : check_s_rvalid_stability
        logic stalled;
        logic [$bits({s_rdata_int,s_rresp_int,s_rlast_int})-1:0] held_payload;
        stalled=1'b0;
        forever begin
            @(posedge clk);
            if (!rst_n) stalled=1'b0;
            else begin
                if (stalled) assert(s_rvalid_int && {s_rdata_int,s_rresp_int,s_rlast_int}==held_payload);
                stalled=s_rvalid_int && !s_rready;
                held_payload={s_rdata_int,s_rresp_int,s_rlast_int};
            end
        end
    end
    initial forever @(posedge clk) if (rst_n && (enable || SPLIT_GEMM_4K) && s_arvalid && s_arready_int)
        assert(s_arsize == 3'(BUS_SHIFT) && s_araddr[BUS_SHIFT-1:0] == 0 && s_arburst == 2'b01);
    initial forever @(posedge clk) if (rst_n && SPLIT_GEMM_4K) begin
        assert(direct_outstanding <= OUTS_W'(READ_OUTSTANDING));
        if (direct_last) assert(direct_outstanding != 0 || direct_ar);
        if (enable || state != IDLE) assert(direct_outstanding == 0);
    end
`endif

    assign m_araddr  = m_araddr_int;
    assign m_arburst = m_arburst_int;
    assign m_arlen   = m_arlen_int;
    assign m_arsize  = m_arsize_int;
    assign m_arvalid = m_arvalid_int;
    assign s_arready = s_arready_int;
    assign s_rdata   = s_rdata_int;
    assign s_rlast   = s_rlast_int;
    assign s_rresp   = s_rresp_int;
    assign s_rvalid  = s_rvalid_int;
endmodule

`default_nettype wire
