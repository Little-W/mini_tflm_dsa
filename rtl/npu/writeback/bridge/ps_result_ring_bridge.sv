// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Shared PS SRAM 统一结果池与并发水位线桥接：
// 1. 将 GEMM 最终累加行与 VCE (DW_CONV_2D) 待量化 32-bit 结果统一写入 4-bank x 128-bit 1R1W Shared PS SRAM 顶部环形区。
// 2. 通过行级写/读水位线防止 RAW 与同地址读写冲突，支持上游边写、下游 vec_requant 按 p_compute_lanes 主动 fetch。
// 3. IS 转置模式采用循环 bank 交错写入与无冲突 4-bank 并发读出，彻底消除独立转置 FIFO。
// 4. WS 原地覆写地址采用 8 项行程编码（RLE）段队列替代 64x12-bit 逐行地址表，支持任意不满 16 行尾块与 64 行回绕。
// 5. DW 写回地址/有效列数按 1-bit dw_tag 存入 2 项查表，DW 逐通道 (mul, right) 经 o_dw_param_we 直装 vec_requant 空闲 ws_mul_q/ws_amt_q。
module ps_result_ring_bridge #(
    parameter int unsigned p_size               = 16,
    parameter int unsigned p_compute_lanes      = 4,
    parameter int unsigned p_ring_rows          = 64,
    parameter bit          p_shared_ram_enabled = 1'b1,
    parameter int unsigned p_ps_addr_width      = 12
) (
    input  wire logic clk,
    input  wire logic rst_n,
    input  wire logic i_clear,
    input  wire logic i_is_mode,
    input  wire logic [p_ps_addr_width-1:0] i_ring_base_addr,

    // GEMM 最终累加行写入接口
    input  wire logic               i_gemm_valid,
    input  wire logic               i_gemm_tile_done,
    input  wire logic signed [31:0] i_gemm_data [p_size],
    input  wire logic               i_gemm_inplace_valid = 1'b0,
    input  wire logic [p_ps_addr_width-1:0] i_gemm_inplace_addr = '0,
    output logic                    o_inplace_busy,
    input  wire logic [31:0]        i_group_rows,
    output logic                    o_group_ready,

    // VCE DW_CONV_2D 待量化写入接口
    input  wire logic               i_dw_enable,
    input  wire logic               i_dw_valid,
    output logic                    o_dw_ready,
    input  wire logic               i_dw_tag,
    input  wire logic signed [31:0] i_dw_accumulator [p_size],
    input  wire logic [p_size-1:0]  i_dw_mask,
    input  wire logic signed [31:0] i_dw_offset,
    input  wire logic signed [31:0] i_dw_minimum,
    input  wire logic signed [31:0] i_dw_maximum,
    input  wire logic [31:0]        i_dw_address,
    input  wire logic [4:0]         i_dw_count,
    output logic                    o_dw_param_we,

    // 下游 vec_requant 主动窄 Fetch 读取接口
    output logic                    o_fetch_avail,
    output logic                    o_fetch_is_dw,
    output logic [4:0]              o_fetch_dw_count,
    input  wire logic               i_fetch_req,
    input  wire logic [3:0]         i_fetch_row_sel,
    input  wire logic [1:0]         i_fetch_batch_sel,
    input  wire logic               i_fetch_row_done,
    output logic                    o_fetch_grant,
    output logic                    o_fetch_rsp_valid,
    output logic signed [31:0]      o_fetch_rsp_data [p_compute_lanes],
    output logic                    o_fetch_rsp_is_dw,

    // 与 o_fetch_rsp_valid 同拍对齐的 VCE 元数据
    output logic                       o_dw_meta_tag,
    output logic [p_compute_lanes-1:0] o_dw_meta_mask,
    output logic signed [31:0]         o_dw_meta_offset,
    output logic signed [31:0]         o_dw_meta_min,
    output logic signed [31:0]         o_dw_meta_max,

    // 下游 oa_writer 按 1-bit dw_tag 组合查表获取目标写回地址与有效列数
    input  wire logic                  i_dw_lookup_tag,
    output logic [31:0]                o_dw_lookup_addr,
    output logic [4:0]                 o_dw_lookup_count,

    // 共享 PS SRAM 4-bank x 128-bit 仲裁端口（上游 ps_buffer / vector_shared_store 优先）
    input  wire logic                       i_ram_rd_busy,
    input  wire logic                       i_ram_wr_busy,
    output logic [3:0]                      o_ram_wr_en,
    output logic [p_ps_addr_width-1:0]      o_ram_wr_addr [0:3],
    output logic [127:0]                    o_ram_wr_data [0:3],
    output logic [3:0]                      o_ram_rd_en,
    output logic [p_ps_addr_width-1:0]      o_ram_rd_addr [0:3],
    input  wire logic [127:0]               i_ram_rd_data [0:3]
);
    localparam int unsigned ROW_W      = $clog2(p_ring_rows);
    localparam int unsigned PTR_W      = ROW_W + 1;
    localparam int unsigned TILE_SLOTS = p_ring_rows / p_size;
    localparam int unsigned SLOT_W     = (TILE_SLOTS <= 1) ? 1 : $clog2(TILE_SLOTS);
    localparam int unsigned SEG_DEPTH  = 8;
    localparam int unsigned SEG_PTR_W  = $clog2(SEG_DEPTH);
    localparam int unsigned SEG_CNT_W  = SEG_PTR_W + 1;

    // 线性水位线（WS / VCE 模式）
    logic [PTR_W-1:0]       wr_ptr_q;
    logic [PTR_W-1:0]       rd_ptr_q;
    logic [PTR_W-1:0]       used_rows;
    logic [PTR_W-1:0]       free_rows;
    logic [p_ring_rows-1:0] row_is_dw_q;
    logic [p_ring_rows-1:0] ws_row_inplace_q;
    logic [PTR_W-1:0]       ws_inplace_cnt_q;

    // WS 原地覆写 8 项 RLE 段队列（替代 64x12-bit ws_row_addr_q）
    logic [p_ps_addr_width-1:0] seg_base_q      [SEG_DEPTH];
    logic [ROW_W-1:0]           seg_start_ptr_q [SEG_DEPTH];
    logic [ROW_W-1:0]           seg_end_ptr_q   [SEG_DEPTH];
    logic [SEG_PTR_W-1:0]       seg_wr_ptr_q;
    logic [SEG_PTR_W-1:0]       seg_rd_ptr_q;
    logic [SEG_CNT_W-1:0]       seg_cnt_q;
    logic                       seg_wr_open_q;
    logic [p_ps_addr_width-1:0] seg_wr_expect_addr_q;

    // IS 转置分块槽位状态
    logic [SLOT_W-1:0]      is_wr_slot_q;
    logic [3:0]             is_wr_row_q;
    logic [SLOT_W-1:0]      is_rd_slot_q;
    logic [TILE_SLOTS-1:0]  is_slot_ready_q;
    logic [TILE_SLOTS-1:0]  is_slot_inplace_q;
    logic [p_ps_addr_width-1:0] is_slot_base_q [TILE_SLOTS];
    logic [3:0]             is_slot_last_row_q [TILE_SLOTS];
    logic [SLOT_W:0]        is_free_slots;

    // VCE DW_CONV_2D 单项标量元数据缓存 + 按 1-bit dw_tag 索引的 2 项写回查表
    // （逐通道 mul/right 经 o_dw_param_we 直接写入 vec_requant 空闲 ws_mul_q/ws_amt_q）
    logic                   dw_meta_valid_q;
    logic                   dw_meta_tag_q;
    logic [p_size-1:0]      dw_meta_mask_q;
    logic signed [31:0]     dw_meta_offset_q;
    logic signed [31:0]     dw_meta_min_q;
    logic signed [31:0]     dw_meta_max_q;
    logic [31:0]            dw_tag_addr_q     [2];
    logic [4:0]             dw_tag_cnt_q      [2];

    // 响应对齐寄存器（匹配 SRAM 1 拍同步读延迟）
    logic                   rsp_valid_q;
    logic                   rsp_is_mode_q;
    logic [1:0]             rsp_bank_q;
    logic [1:0]             rsp_is_g_q;
    logic [1:0]             rsp_is_sub_q;
    logic                   rsp_is_dw_q;
    logic                   rsp_dw_tag_q;
    logic [p_compute_lanes-1:0] rsp_dw_mask_q;
    logic signed [31:0]     rsp_dw_offset_q;
    logic signed [31:0]     rsp_dw_min_q;
    logic signed [31:0]     rsp_dw_max_q;

    // 水位线与背压计算
    assign used_rows = wr_ptr_q - rd_ptr_q;
    assign free_rows = PTR_W'(p_ring_rows) - used_rows;

    always_comb begin
        is_free_slots = '0;
        for (int s = 0; s < TILE_SLOTS; s++) begin
            if (!is_slot_ready_q[s]) begin
                is_free_slots = is_free_slots + (SLOT_W+1)'(1);
            end
        end
    end

    wire logic [31:0] group_rows_req = (i_group_rows == 32'd0) ? 32'(p_size) :
        ((i_group_rows > 32'(p_ring_rows)) ? 32'(p_ring_rows) : i_group_rows);
    wire logic [31:0] is_free_rows = 32'(is_free_slots) * 32'(p_size);
    wire logic        is_wr_active_slot = (is_wr_row_q != 4'd0);
    wire logic [31:0] is_free_rows_eff = is_wr_active_slot ?
        ((is_free_rows >= 32'(p_size)) ? (is_free_rows - 32'(p_size)) : 32'd0) : is_free_rows;

    assign o_group_ready = i_is_mode ? (is_free_rows_eff >= group_rows_req) :
        ((32'(free_rows) >= group_rows_req) && (seg_cnt_q < SEG_CNT_W'(SEG_DEPTH - 1)));
    assign o_inplace_busy = (i_is_mode && !i_dw_enable) ?
        ((|(is_slot_ready_q & is_slot_inplace_q)) || (is_wr_active_slot && is_slot_inplace_q[is_wr_slot_q])) :
        (ws_inplace_cnt_q != '0);

    // 写使能判定
    wire logic dw_wr_fire   = i_dw_enable && i_dw_valid && o_dw_ready;
    wire logic gemm_wr_fire = !i_dw_enable && i_gemm_valid && !i_clear && !i_ram_wr_busy;
    assign o_dw_ready = i_dw_enable && !i_clear && !i_ram_wr_busy &&
        (used_rows < PTR_W'(p_ring_rows)) && !dw_meta_valid_q;
    assign o_dw_param_we = dw_wr_fire;

    // 读可用与仲裁判定（用指针不等替代减法判非零，缩短 o_fetch_avail 组合逻辑深度）
    wire logic [ROW_W-1:0] ws_rd_idx = rd_ptr_q[ROW_W-1:0];
    wire logic [ROW_W-1:0] ws_wr_idx = wr_ptr_q[ROW_W-1:0];
    wire logic linear_non_empty = (wr_ptr_q != rd_ptr_q);
    wire logic linear_avail = linear_non_empty &&
        (!row_is_dw_q[ws_rd_idx] || dw_meta_valid_q);
    assign o_fetch_avail    = (i_is_mode && !i_dw_enable) ? is_slot_ready_q[is_rd_slot_q] : linear_avail;
    assign o_fetch_is_dw    = (!i_is_mode || i_dw_enable) && linear_non_empty &&
        row_is_dw_q[ws_rd_idx];
    assign o_fetch_dw_count = dw_tag_cnt_q[dw_meta_tag_q];

    assign o_dw_lookup_addr  = dw_tag_addr_q[i_dw_lookup_tag];
    assign o_dw_lookup_count = dw_tag_cnt_q[i_dw_lookup_tag];

    assign o_fetch_grant = i_fetch_req && o_fetch_avail && !i_ram_rd_busy && !i_clear;

    // 写口地址与数据生成（IS 模式循环 bank 交错，WS/VCE 模式线性映射；多 K 最终拍原地覆写 PS 行）
    logic [p_ps_addr_width-1:0] wr_row_offset;
    logic [p_ps_addr_width-1:0] wr_addr_eff;
    logic [127:0]               wr_chunks [0:3];
    always_comb begin
        for (int g = 0; g < 4; g++) begin
            for (int lane = 0; lane < 4; lane++) begin
                wr_chunks[g][lane*32 +: 32] = dw_wr_fire ?
                    i_dw_accumulator[g*4 + lane] : i_gemm_data[g*4 + lane];
            end
        end

        if (i_is_mode && !i_dw_enable) begin
            wr_row_offset = p_ps_addr_width'({is_wr_slot_q, is_wr_row_q});
        end else begin
            wr_row_offset = p_ps_addr_width'(ws_wr_idx);
        end
        wr_addr_eff = (!i_dw_enable && i_gemm_inplace_valid) ?
            i_gemm_inplace_addr : (i_ring_base_addr + wr_row_offset);

        for (int b = 0; b < 4; b++) begin
            o_ram_wr_en[b]   = (gemm_wr_fire || dw_wr_fire);
            o_ram_wr_addr[b] = wr_addr_eff;
            o_ram_wr_data[b] = (i_is_mode && !i_dw_enable) ?
                wr_chunks[2'(b) - is_wr_row_q[1:0]] : wr_chunks[b];
        end
    end

    // WS 原地覆写 RLE 段队列控制与读地址重建
    wire logic [SEG_PTR_W-1:0]       seg_tail_idx      = seg_wr_ptr_q - SEG_PTR_W'(1);
    wire logic                       ws_inplace_wr     = gemm_wr_fire && !i_is_mode && i_gemm_inplace_valid;
    wire logic                       ws_non_inplace_wr = (gemm_wr_fire && !i_is_mode && !i_gemm_inplace_valid) || dw_wr_fire;
    wire logic                       ws_inplace_rd_done = o_fetch_grant && (!i_is_mode || i_dw_enable) &&
        !o_fetch_is_dw && i_fetch_row_done && ws_row_inplace_q[ws_rd_idx];
    wire logic                       seg_pop           = ws_inplace_rd_done && (ws_rd_idx == seg_end_ptr_q[seg_rd_ptr_q]);
    wire logic                       seg_can_extend    = seg_wr_open_q && (seg_cnt_q != '0) &&
        !(seg_pop && (seg_cnt_q == SEG_CNT_W'(1))) &&
        (wr_addr_eff == seg_wr_expect_addr_q) &&
        (ws_wr_idx != seg_start_ptr_q[seg_tail_idx]);
    wire logic                       seg_push          = ws_inplace_wr && !seg_can_extend;
    wire logic [ROW_W-1:0]           ws_inplace_off    = ws_rd_idx - seg_start_ptr_q[seg_rd_ptr_q];
    wire logic [p_ps_addr_width-1:0] ws_rd_addr        = ws_row_inplace_q[ws_rd_idx] ?
        (seg_base_q[seg_rd_ptr_q] + p_ps_addr_width'(ws_inplace_off)) :
        (i_ring_base_addr + p_ps_addr_width'(ws_rd_idx));

    // 读口地址与使能生成（IS 模式 4-bank 并发转置读，WS/VCE 模式单 bank 128-bit 读）
    always_comb begin
        logic [3:0] is_rd_row_off;
        is_rd_row_off = 4'd0;
        o_ram_rd_en = 4'b0000;
        for (int b = 0; b < 4; b++) begin
            o_ram_rd_addr[b] = i_ring_base_addr;
        end
        if (o_fetch_grant) begin
            if (i_is_mode && !i_dw_enable) begin
                o_ram_rd_en = 4'b1111;
                for (int b = 0; b < 4; b++) begin
                    is_rd_row_off = {i_fetch_batch_sel, 2'(2'(b) - i_fetch_row_sel[3:2])};
                    o_ram_rd_addr[b] = is_slot_base_q[is_rd_slot_q] +
                        p_ps_addr_width'((is_rd_row_off <= is_slot_last_row_q[is_rd_slot_q]) ? is_rd_row_off : 4'd0);
                end
            end else begin
                o_ram_rd_en = 4'b0001 << i_fetch_batch_sel;
                for (int b = 0; b < 4; b++) begin
                    o_ram_rd_addr[b] = ws_rd_addr;
                end
            end
        end
    end

    // 可选本地回退存储（仅当 p_shared_ram_enabled == 0 时启用）
    logic [127:0] ram_rd_data_eff [0:3];
    generate
        if (p_shared_ram_enabled) begin : g_ext_ps_ram
            for (genvar b = 0; b < 4; b++) begin : g_b
                assign ram_rd_data_eff[b] = i_ram_rd_data[b];
            end
        end else begin : g_local_fallback_ram
            for (genvar b = 0; b < 4; b++) begin : g_b
                logic [127:0] mem_q [p_ring_rows];
                logic [127:0] rdata_q;
                always_ff @(posedge clk) begin
                    if (o_ram_wr_en[b]) mem_q[o_ram_wr_addr[b][ROW_W-1:0]] <= o_ram_wr_data[b];
                    if (o_ram_rd_en[b]) rdata_q <= mem_q[o_ram_rd_addr[b][ROW_W-1:0]];
                end
                assign ram_rd_data_eff[b] = rdata_q;
            end
        end
    endgenerate

    // 读响应解交错输出
    assign o_fetch_rsp_valid = rsp_valid_q;
    assign o_fetch_rsp_is_dw = rsp_is_dw_q;
    assign o_dw_meta_tag     = rsp_dw_tag_q;
    assign o_dw_meta_mask    = rsp_dw_mask_q;
    assign o_dw_meta_offset  = rsp_dw_offset_q;
    assign o_dw_meta_min     = rsp_dw_min_q;
    assign o_dw_meta_max     = rsp_dw_max_q;
    always_comb begin
        for (int lane = 0; lane < p_compute_lanes; lane++) begin
            o_fetch_rsp_data[lane] = rsp_is_mode_q ?
                $signed(ram_rd_data_eff[2'(rsp_is_g_q + 2'(lane))][rsp_is_sub_q*32 +: 32]) :
                $signed(ram_rd_data_eff[rsp_bank_q][lane*32 +: 32]);
        end
    end

    // 主状态与指针更新
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr_q             <= '0;
            rd_ptr_q             <= '0;
            row_is_dw_q          <= '0;
            ws_row_inplace_q     <= '0;
            ws_inplace_cnt_q     <= '0;
            seg_wr_ptr_q         <= '0;
            seg_rd_ptr_q         <= '0;
            seg_cnt_q            <= '0;
            seg_wr_open_q        <= 1'b0;
            seg_wr_expect_addr_q <= '0;
            is_wr_slot_q         <= '0;
            is_wr_row_q          <= '0;
            is_rd_slot_q         <= '0;
            is_slot_ready_q      <= '0;
            is_slot_inplace_q    <= '0;
            for (int s = 0; s < TILE_SLOTS; s++) begin
                is_slot_base_q[s]     <= '0;
                is_slot_last_row_q[s] <= 4'd0;
            end
            dw_meta_valid_q      <= 1'b0;
            rsp_valid_q          <= 1'b0;
            rsp_is_mode_q        <= 1'b0;
            rsp_bank_q           <= 2'd0;
            rsp_is_g_q           <= 2'd0;
            rsp_is_sub_q         <= 2'd0;
            rsp_is_dw_q          <= 1'b0;
            rsp_dw_tag_q         <= 1'b0;
            rsp_dw_mask_q        <= '0;
            rsp_dw_offset_q      <= '0;
            rsp_dw_min_q         <= '0;
            rsp_dw_max_q         <= '0;
        end else if (i_clear) begin
            wr_ptr_q             <= '0;
            rd_ptr_q             <= '0;
            row_is_dw_q          <= '0;
            ws_row_inplace_q     <= '0;
            ws_inplace_cnt_q     <= '0;
            seg_wr_ptr_q         <= '0;
            seg_rd_ptr_q         <= '0;
            seg_cnt_q            <= '0;
            seg_wr_open_q        <= 1'b0;
            seg_wr_expect_addr_q <= '0;
            is_wr_slot_q         <= '0;
            is_wr_row_q          <= '0;
            is_rd_slot_q         <= '0;
            is_slot_ready_q      <= '0;
            is_slot_inplace_q    <= '0;
            dw_meta_valid_q      <= 1'b0;
            rsp_valid_q          <= 1'b0;
            rsp_is_dw_q          <= 1'b0;
        end else begin
            // 写指针更新
            if (gemm_wr_fire) begin
                if (i_is_mode) begin
                    if (is_wr_row_q == 4'd0) begin
                        is_slot_base_q[is_wr_slot_q]    <= wr_addr_eff;
                        is_slot_inplace_q[is_wr_slot_q] <= i_gemm_inplace_valid;
                    end
                    is_slot_last_row_q[is_wr_slot_q] <= is_wr_row_q;
                    if (i_gemm_tile_done || (is_wr_row_q == 4'(p_size - 1))) begin
                        is_slot_ready_q[is_wr_slot_q] <= 1'b1;
                        is_wr_slot_q                  <= is_wr_slot_q + SLOT_W'(1);
                        is_wr_row_q                   <= 4'd0;
                    end else begin
                        is_wr_row_q <= is_wr_row_q + 4'd1;
                    end
                end else begin
                    row_is_dw_q[ws_wr_idx]      <= 1'b0;
                    ws_row_inplace_q[ws_wr_idx] <= i_gemm_inplace_valid;
                    wr_ptr_q                    <= wr_ptr_q + PTR_W'(1);
                end
            end else if (dw_wr_fire) begin
                row_is_dw_q[ws_wr_idx]      <= 1'b1;
                ws_row_inplace_q[ws_wr_idx] <= 1'b0;
                wr_ptr_q                    <= wr_ptr_q + PTR_W'(1);
            end

            // WS 原地覆写 RLE 段队列指针与状态更新
            if (ws_inplace_wr) begin
                seg_wr_open_q        <= 1'b1;
                seg_wr_expect_addr_q <= wr_addr_eff + p_ps_addr_width'(1);
                if (seg_push) begin
                    seg_wr_ptr_q <= seg_wr_ptr_q + SEG_PTR_W'(1);
                end
            end else if (ws_non_inplace_wr) begin
                seg_wr_open_q <= 1'b0;
            end
            if (seg_pop) begin
                seg_rd_ptr_q <= seg_rd_ptr_q + SEG_PTR_W'(1);
            end
            case ({seg_push, seg_pop})
                2'b10: seg_cnt_q <= seg_cnt_q + SEG_CNT_W'(1);
                2'b01: seg_cnt_q <= seg_cnt_q - SEG_CNT_W'(1);
                default: ;
            endcase

            // WS 原地覆写未读行计数更新
            case ({ws_inplace_wr, ws_inplace_rd_done})
                2'b10: ws_inplace_cnt_q <= ws_inplace_cnt_q + PTR_W'(1);
                2'b01: ws_inplace_cnt_q <= ws_inplace_cnt_q - PTR_W'(1);
                default: ;
            endcase

            // 读指针与响应对齐更新
            rsp_valid_q <= o_fetch_grant;
            if (o_fetch_grant) begin
                rsp_is_mode_q <= (i_is_mode && !i_dw_enable);
                rsp_bank_q    <= i_fetch_batch_sel;
                rsp_is_g_q    <= i_fetch_row_sel[3:2];
                rsp_is_sub_q  <= i_fetch_row_sel[1:0];
                rsp_is_dw_q   <= o_fetch_is_dw;
                if (i_is_mode && !i_dw_enable) begin
                    if (i_fetch_row_done) begin
                        is_slot_ready_q[is_rd_slot_q]   <= 1'b0;
                        is_slot_inplace_q[is_rd_slot_q] <= 1'b0;
                        is_rd_slot_q                    <= is_rd_slot_q + SLOT_W'(1);
                    end
                end else begin
                    if (o_fetch_is_dw) begin
                        rsp_dw_tag_q    <= dw_meta_tag_q;
                        rsp_dw_offset_q <= dw_meta_offset_q;
                        rsp_dw_min_q    <= dw_meta_min_q;
                        rsp_dw_max_q    <= dw_meta_max_q;
                        for (int lane = 0; lane < p_compute_lanes; lane++) begin
                            rsp_dw_mask_q[lane] <= dw_meta_mask_q[{i_fetch_batch_sel, 2'(lane)}];
                        end
                    end
                    if (i_fetch_row_done) begin
                        rd_ptr_q <= rd_ptr_q + PTR_W'(1);
                    end
                end
            end

            // DW 单项元数据有效位更新（dw_wr_fire 与 fetch_row_done 严格互斥）
            if (dw_wr_fire) begin
                dw_meta_valid_q <= 1'b1;
            end else if (o_fetch_grant && o_fetch_is_dw && i_fetch_row_done) begin
                dw_meta_valid_q <= 1'b0;
            end
        end
    end

    // WS RLE 段表与 DW 元数据/查表（无复位以省面积）
    always_ff @(posedge clk) begin
        if (ws_inplace_wr) begin
            if (seg_push) begin
                seg_base_q[seg_wr_ptr_q]      <= wr_addr_eff;
                seg_start_ptr_q[seg_wr_ptr_q] <= ws_wr_idx;
                seg_end_ptr_q[seg_wr_ptr_q]   <= ws_wr_idx;
            end else begin
                seg_end_ptr_q[seg_tail_idx]   <= ws_wr_idx;
            end
        end
        if (dw_wr_fire) begin
            dw_meta_tag_q           <= i_dw_tag;
            dw_meta_mask_q          <= i_dw_mask;
            dw_meta_offset_q        <= i_dw_offset;
            dw_meta_min_q           <= i_dw_minimum;
            dw_meta_max_q           <= i_dw_maximum;
            dw_tag_addr_q[i_dw_tag] <= i_dw_address;
            dw_tag_cnt_q[i_dw_tag]  <= i_dw_count;
        end
    end

`ifdef NPU_SIM_ASSERT
    always_ff @(posedge clk) begin
        if (rst_n && !i_clear) begin
            if (!i_dw_enable && i_gemm_valid) begin
                assert (!i_ram_wr_busy)
                    else $fatal(1, "ps_result_ring_bridge: GEMM final row overlapped upstream PS write");
                if (!i_is_mode) begin
                    assert (used_rows < PTR_W'(p_ring_rows))
                        else $fatal(1, "ps_result_ring_bridge: WS ring overflow");
                end else begin
                    assert (!is_slot_ready_q[is_wr_slot_q])
                        else $fatal(1, "ps_result_ring_bridge: IS tile slot overflow");
                end
            end
            assert (!(seg_push && !seg_pop && (seg_cnt_q == SEG_CNT_W'(SEG_DEPTH))))
                else $fatal(1, "ps_result_ring_bridge: WS inplace RLE segment FIFO overflow");
            for (int b = 0; b < 4; b++) begin
                if (o_ram_wr_en[b] && o_ram_rd_en[b]) begin
                    assert (o_ram_wr_addr[b] != o_ram_rd_addr[b])
                        else $fatal(1, "ps_result_ring_bridge: same-cycle same-address PS SRAM collision on bank %0d", b);
                end
            end
        end
    end
`endif

endmodule

`default_nettype wire
