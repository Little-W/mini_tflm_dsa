// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Shared PS SRAM 统一结果池与并发水位线桥接（L4 8-lane + 2-entry DW 直通队列优化）：
// 1. 将 GEMM 最终累加行写入 4-bank x 128-bit 1R1W Shared PS SRAM 顶部环形区，WS 模式按
//    p_compute_lanes (4/8/16) 多 bank 并发读取（8 lane 时每拍读 2 bank = 256-bit，吞吐翻倍）。
// 2. IS 转置模式保持循环 4-bank 交错写入与无冲突 4-bank 并发读出（每拍 4 路，高 lane 补零）。
// 3. WS 原地覆写地址采用 8 项行程编码（RLE）段队列替代 64x12-bit 逐行地址表。
// 4. VCE DW_CONV_2D 采用独立 2 项寄存器队列（与 vector_engine 2-slot dw_tag 对齐）完全旁路
//    Shared PS SRAM，彻底消除 DW 与 vector_shared_store 的 PS SRAM 读写端口争用与单项阻塞；
//    DW 逐通道 (mul, right) 按槽位号直装 vec_requant 双槽参数缓存，写回地址/列数按 1-bit dw_tag 查表。
module ps_result_ring_bridge #(
    parameter int unsigned p_size               = 16,
    parameter int unsigned p_compute_lanes      = 8,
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
    output wire                    o_inplace_busy,
    input  wire logic [31:0]        i_group_rows,
    output wire                    o_group_ready,

    // VCE DW_CONV_2D 待量化写入接口
    input  wire logic               i_dw_enable,
    input  wire logic               i_dw_valid,
    output wire                    o_dw_ready,
    input  wire logic               i_dw_tag,
    input  wire logic signed [31:0] i_dw_accumulator [p_size],
    input  wire logic [p_size-1:0]  i_dw_mask,
    input  wire logic signed [31:0] i_dw_offset,
    input  wire logic signed [31:0] i_dw_minimum,
    input  wire logic signed [31:0] i_dw_maximum,
    input  wire logic [31:0]        i_dw_address,
    input  wire logic [4:0]         i_dw_count,
    output wire                    o_dw_param_we,
    output wire                    o_dw_param_wr_slot,
    output wire                    o_dw_param_rd_slot,

    // 下游 vec_requant 主动窄 Fetch 读取接口
    output wire                    o_fetch_avail,
    output wire                    o_fetch_is_dw,
    output wire [4:0]              o_fetch_dw_count,
    input  wire logic               i_fetch_req,
    input  wire logic [3:0]         i_fetch_row_sel,
    input  wire logic [1:0]         i_fetch_batch_sel,
    input  wire logic               i_fetch_row_done,
    output wire                    o_fetch_grant,
    output wire                    o_fetch_rsp_valid,
    output wire signed [31:0]      o_fetch_rsp_data [p_compute_lanes],
    output wire                    o_fetch_rsp_is_dw,

    // 与 o_fetch_rsp_valid 同拍对齐的 VCE 元数据
    output wire                       o_dw_meta_tag,
    output wire [p_compute_lanes-1:0] o_dw_meta_mask,
    output wire signed [31:0]         o_dw_meta_offset,
    output wire signed [31:0]         o_dw_meta_min,
    output wire signed [31:0]         o_dw_meta_max,

    // 下游 oa_writer 按 1-bit dw_tag 组合查表获取目标写回地址与有效列数
    input  wire logic                  i_dw_lookup_tag,
    output wire [31:0]                o_dw_lookup_addr,
    output wire [4:0]                 o_dw_lookup_count,

    // 共享 PS SRAM 4-bank x 128-bit 仲裁端口（上游 ps_buffer / vector_shared_store 优先）
    input  wire logic                       i_ram_rd_busy,
    input  wire logic                       i_ram_wr_busy,
    output wire [3:0]                      o_ram_wr_en,
    output wire [p_ps_addr_width-1:0]      o_ram_wr_addr [0:3],
    output wire [127:0]                    o_ram_wr_data [0:3],
    output wire [3:0]                      o_ram_rd_en,
    output wire [p_ps_addr_width-1:0]      o_ram_rd_addr [0:3],
    input  wire logic [127:0]               i_ram_rd_data [0:3]
);
  logic signed [31:0] o_fetch_rsp_data_int [p_compute_lanes];
  logic [3:0] o_ram_wr_en_int;
  logic [p_ps_addr_width-1:0] o_ram_wr_addr_int [0:3];
  logic [127:0] o_ram_wr_data_int [0:3];
  logic [3:0] o_ram_rd_en_int;
  logic [p_ps_addr_width-1:0] o_ram_rd_addr_int [0:3];
  assign o_fetch_rsp_data = o_fetch_rsp_data_int;
  assign o_ram_wr_en = o_ram_wr_en_int;
  assign o_ram_wr_addr = o_ram_wr_addr_int;
  assign o_ram_wr_data = o_ram_wr_data_int;
  assign o_ram_rd_en = o_ram_rd_en_int;
  assign o_ram_rd_addr = o_ram_rd_addr_int;

    localparam int unsigned ROW_W              = $clog2(p_ring_rows);
    localparam int unsigned PTR_W              = ROW_W + 1;
    localparam int unsigned TILE_SLOTS         = p_ring_rows / p_size;
    localparam int unsigned SLOT_W             = (TILE_SLOTS <= 1) ? 1 : $clog2(TILE_SLOTS);
    localparam int unsigned SEG_DEPTH          = 8;
    localparam int unsigned SEG_PTR_W          = $clog2(SEG_DEPTH);
    localparam int unsigned SEG_CNT_W          = SEG_PTR_W + 1;
    localparam int unsigned LANE_SHIFT         = (p_compute_lanes <= 1) ? 0 : $clog2(p_compute_lanes);
    localparam int unsigned BANKS_PER_WS_BATCH = (p_compute_lanes + 3) / 4;
    localparam int unsigned BANK_BATCH_SHIFT   = (BANKS_PER_WS_BATCH <= 1) ? 0 : $clog2(BANKS_PER_WS_BATCH);
    localparam logic [3:0]  WS_BANK_MASK       = (BANKS_PER_WS_BATCH >= 4) ? 4'b1111 :
                                                 (BANKS_PER_WS_BATCH == 2) ? 4'b0011 : 4'b0001;

    // 线性水位线（WS GEMM 模式）
    logic [PTR_W-1:0]       wr_ptr_q;
    logic [PTR_W-1:0]       rd_ptr_q;
    logic [PTR_W-1:0]       used_rows;
    logic [PTR_W-1:0]       free_rows;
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

    // VCE DW_CONV_2D 独立 2 项直通队列（旁路 Shared PS SRAM，消除端口争用与单项阻塞）
    logic                   dw_wr_ptr_q;
    logic                   dw_rd_ptr_q;
    logic [1:0]             dw_cnt_q;
    logic signed [31:0]     dw_q_acc_q    [2][p_size];
    logic                   dw_q_tag_q    [2];
    logic [p_size-1:0]      dw_q_mask_q   [2];
    logic signed [31:0]     dw_q_offset_q [2];
    logic signed [31:0]     dw_q_min_q    [2];
    logic signed [31:0]     dw_q_max_q    [2];
    logic [4:0]             dw_q_count_q  [2];
    logic [31:0]            dw_tag_addr_q [2];
    logic [4:0]             dw_tag_cnt_q  [2];

    // 响应对齐寄存器（匹配 SRAM 1 拍同步读延迟，DW 队列同步寄存对齐以保持下游协议统一）
    logic                   rsp_valid_q;
    logic                   rsp_is_mode_q;
    logic [1:0]             rsp_bank_q;
    logic [1:0]             rsp_is_g_q;
    logic [1:0]             rsp_is_sub_q;
    logic                   rsp_is_dw_q;
    logic signed [31:0]     rsp_dw_data_q [p_compute_lanes];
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

    // 写使能判定（DW 直接入 2 项寄存器队列，不受 i_ram_wr_busy 阻塞）
    wire logic dw_wr_fire   = i_dw_enable && i_dw_valid && o_dw_ready;
    wire logic gemm_wr_fire = !i_dw_enable && i_gemm_valid && !i_clear && !i_ram_wr_busy;
    assign o_dw_ready         = i_dw_enable && !i_clear && (dw_cnt_q < 2'd2);
    assign o_dw_param_we      = dw_wr_fire;
    assign o_dw_param_wr_slot = dw_wr_ptr_q;
    assign o_dw_param_rd_slot = dw_rd_ptr_q;

    // 读可用与仲裁判定（DW 读走本地队列，不受 i_ram_rd_busy 阻塞）
    wire logic [ROW_W-1:0] ws_rd_idx = rd_ptr_q[ROW_W-1:0];
    wire logic [ROW_W-1:0] ws_wr_idx = wr_ptr_q[ROW_W-1:0];
    wire logic linear_non_empty = (wr_ptr_q != rd_ptr_q);
    wire logic dw_avail         = i_dw_enable && (dw_cnt_q != 2'd0);

    assign o_fetch_avail    = i_dw_enable ? dw_avail :
        (i_is_mode ? is_slot_ready_q[is_rd_slot_q] : linear_non_empty);
    assign o_fetch_is_dw    = dw_avail;
    assign o_fetch_dw_count = dw_q_count_q[dw_rd_ptr_q];

    assign o_dw_lookup_addr  = dw_tag_addr_q[i_dw_lookup_tag];
    assign o_dw_lookup_count = dw_tag_cnt_q[i_dw_lookup_tag];

    // IS 转置读取仲裁与 2-line 4x8 缓存（仅 p_compute_lanes == 8 启用，4-lane 保持原样）
    wire logic       dw_fetch_grant      = i_fetch_req && dw_avail && !i_clear;
    wire logic       ws_fetch_grant      = i_fetch_req && linear_non_empty && !i_clear && !i_dw_enable && !i_is_mode && !i_ram_rd_busy;
    wire logic       is_fetch_req_active = i_fetch_req && is_slot_ready_q[is_rd_slot_q] && !i_clear && !i_dw_enable && i_is_mode;
    wire logic [1:0] is_req_g            = i_fetch_row_sel[3:2];
    wire logic       is_req_b8           = i_fetch_batch_sel[0];

    logic                 is_fetch_grant_int;
    logic                 is_sram_rd_fire;
    logic [1:0]           is_sram_batch4;
    logic [1:0]           is_sram_g;
    logic signed [31:0]   is_rsp_data [p_compute_lanes];

    assign o_fetch_grant = i_dw_enable ? dw_fetch_grant : (i_is_mode ? is_fetch_grant_int : ws_fetch_grant);

    wire logic dw_rd_done = dw_fetch_grant && i_fetch_row_done;

    // 写口地址与数据生成（仅 GEMM 写 Shared PS SRAM；IS 模式循环 bank 交错，WS 模式线性映射）
    logic [p_ps_addr_width-1:0] wr_row_offset;
    logic [p_ps_addr_width-1:0] wr_addr_eff;
    logic [127:0]               wr_chunks [0:3];
    always_comb begin
        for (int g = 0; g < 4; g++) begin
            for (int lane = 0; lane < 4; lane++) begin
                wr_chunks[g][lane*32 +: 32] = i_gemm_data[g*4 + lane];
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
            o_ram_wr_en_int[b]   = gemm_wr_fire;
            o_ram_wr_addr_int[b] = wr_addr_eff;
            o_ram_wr_data_int[b] = (i_is_mode && !i_dw_enable) ?
                wr_chunks[2'(b) - is_wr_row_q[1:0]] : wr_chunks[b];
        end
    end

    // WS 原地覆写 RLE 段队列控制与读地址重建
    wire logic [SEG_PTR_W-1:0]       seg_tail_idx       = seg_wr_ptr_q - SEG_PTR_W'(1);
    wire logic                       ws_inplace_wr      = gemm_wr_fire && !i_is_mode && i_gemm_inplace_valid;
    wire logic                       ws_non_inplace_wr  = gemm_wr_fire && !i_is_mode && !i_gemm_inplace_valid;
    wire logic                       ws_inplace_rd_done = ws_fetch_grant &&
        i_fetch_row_done && ws_row_inplace_q[ws_rd_idx];
    wire logic                       seg_pop            = ws_inplace_rd_done && (ws_rd_idx == seg_end_ptr_q[seg_rd_ptr_q]);
    wire logic                       seg_can_extend     = seg_wr_open_q && (seg_cnt_q != '0) &&
        !(seg_pop && (seg_cnt_q == SEG_CNT_W'(1))) &&
        (wr_addr_eff == seg_wr_expect_addr_q) &&
        (ws_wr_idx != seg_start_ptr_q[seg_tail_idx]);
    wire logic                       seg_push           = ws_inplace_wr && !seg_can_extend;
    wire logic [ROW_W-1:0]           ws_inplace_off     = ws_rd_idx - seg_start_ptr_q[seg_rd_ptr_q];
    wire logic [p_ps_addr_width-1:0] ws_rd_addr         = ws_row_inplace_q[ws_rd_idx] ?
        (seg_base_q[seg_rd_ptr_q] + p_ps_addr_width'(ws_inplace_off)) :
        (i_ring_base_addr + p_ps_addr_width'(ws_rd_idx));

    // 读口地址与使能生成（IS 模式 4-bank 并发转置读，WS 模式按 p_compute_lanes 并发读 1/2/4 bank，DW 不读 SRAM）
    always_comb begin
        logic [3:0] is_rd_row_off;
        is_rd_row_off = 4'd0;
        o_ram_rd_en_int = 4'b0000;
        for (int b = 0; b < 4; b++) begin
            o_ram_rd_addr_int[b] = i_ring_base_addr;
        end
        for (int b = 0; b < 4; b++) begin
            is_rd_row_off = {is_sram_batch4, 2'(2'(b) - is_sram_g)};
            if (i_is_mode) begin
                o_ram_rd_addr_int[b] = is_slot_base_q[is_rd_slot_q] +
                    p_ps_addr_width'((is_rd_row_off <= is_slot_last_row_q[is_rd_slot_q]) ? is_rd_row_off : 4'd0);
            end else begin
                o_ram_rd_addr_int[b] = ws_rd_addr;
            end
        end
        if (i_is_mode && !o_fetch_is_dw) begin
            if (is_sram_rd_fire) begin
                o_ram_rd_en_int = 4'b1111;
            end
        end else if (o_fetch_grant && !o_fetch_is_dw) begin
            o_ram_rd_en_int = WS_BANK_MASK << (32'(i_fetch_batch_sel) << BANK_BATCH_SHIFT);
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
                    if (o_ram_wr_en_int[b]) mem_q[o_ram_wr_addr_int[b][ROW_W-1:0]] <= o_ram_wr_data_int[b];
                    if (o_ram_rd_en_int[b]) rdata_q <= mem_q[o_ram_rd_addr_int[b][ROW_W-1:0]];
                end
                assign ram_rd_data_eff[b] = rdata_q;
            end
        end
    endgenerate

    // IS 2-line 4x8 转置缓存（p_compute_lanes == 8）或直通 4-bank 读取（p_compute_lanes != 8）
    generate
        if (p_compute_lanes == 8) begin : g_is_cache
            typedef enum logic [1:0] {
                IS_RSP_CACHE         = 2'd0,
                IS_RSP_HALF0_ONLY    = 2'd1,
                IS_RSP_HALF1_COMBINE = 2'd2
            } is_rsp_src_e;

            logic signed [31:0] is_c_data_q [0:1][0:3][0:7];
            logic [1:0]         is_c_valid_q;
            logic [SLOT_W-1:0]  is_c_slot_q;
            logic [1:0]         is_c_g_q;

            logic               is_half1_pending_q;
            logic               is_half1_b8_q;
            logic [1:0]         is_half1_g_q;

            logic               is_fill_valid_q;
            logic               is_fill_half_q;
            logic               is_fill_single_q;
            logic               is_fill_b8_q;
            logic [1:0]         is_fill_g_q;
            logic [SLOT_W-1:0]  is_fill_slot_q;
            logic               is_fill_drop_q;

            is_rsp_src_e        rsp_is_src_q;
            logic               rsp_is_b8_q;

            wire logic is_cache_hit = is_c_valid_q[is_req_b8] &&
                (is_c_slot_q == is_rd_slot_q) && (is_c_g_q == is_req_g);
            wire logic is_fill_bypass_hit = is_fill_valid_q && (is_fill_half_q || is_fill_single_q) &&
                !is_fill_drop_q && (is_fill_slot_q == is_rd_slot_q) &&
                (is_fill_g_q == is_req_g) && (is_fill_b8_q == is_req_b8);
            wire logic is_hit_eff     = !is_half1_pending_q && (is_cache_hit || is_fill_bypass_hit);
            wire logic is_need_half1  = (is_slot_last_row_q[is_rd_slot_q] >= {is_req_b8, 3'b100});
            wire logic is_issue_half1 = is_fetch_req_active && is_half1_pending_q && !i_ram_rd_busy;
            wire logic is_issue_single = is_fetch_req_active && !is_half1_pending_q && !is_hit_eff && !is_need_half1 && !i_ram_rd_busy;
            wire logic is_issue_half0 = is_fetch_req_active && !is_half1_pending_q && !is_hit_eff && is_need_half1 && !i_ram_rd_busy;

            assign is_fetch_grant_int = is_fetch_req_active && (is_hit_eff || is_issue_single || is_issue_half1);
            assign is_sram_rd_fire    = is_issue_half0 || is_issue_single || is_issue_half1;
            assign is_sram_batch4     = is_half1_pending_q ? {is_half1_b8_q, 1'b1} : {is_req_b8, 1'b0};
            assign is_sram_g          = is_half1_pending_q ? is_half1_g_q : is_req_g;

            always_comb begin
                for (int lane = 0; lane < 4; lane++) begin
                    if (rsp_is_src_q == IS_RSP_HALF0_ONLY) begin
                        is_rsp_data[lane] = $signed(ram_rd_data_eff[2'(rsp_is_g_q + 2'(lane))][rsp_is_sub_q*32 +: 32]);
                    end else begin
                        is_rsp_data[lane] = is_c_data_q[rsp_is_b8_q][rsp_is_sub_q][lane];
                    end
                end
                for (int lane = 0; lane < 4; lane++) begin
                    if (rsp_is_src_q == IS_RSP_HALF0_ONLY) begin
                        is_rsp_data[4 + lane] = 32'sd0;
                    end else if (rsp_is_src_q == IS_RSP_HALF1_COMBINE) begin
                        is_rsp_data[4 + lane] = $signed(ram_rd_data_eff[2'(rsp_is_g_q + 2'(lane))][rsp_is_sub_q*32 +: 32]);
                    end else begin
                        is_rsp_data[4 + lane] = is_c_data_q[rsp_is_b8_q][rsp_is_sub_q][4 + lane];
                    end
                end
            end

            always_ff @(posedge clk) begin
                if (is_fill_valid_q) begin
                    for (int sub = 0; sub < 4; sub++) begin
                        for (int k = 0; k < 4; k++) begin
                            if (!is_fill_half_q) begin
                                is_c_data_q[is_fill_b8_q][sub][k] <=
                                    $signed(ram_rd_data_eff[2'(is_fill_g_q + 2'(k))][sub*32 +: 32]);
                                if (is_fill_single_q) begin
                                    is_c_data_q[is_fill_b8_q][sub][4 + k] <= 32'sd0;
                                end
                            end else begin
                                is_c_data_q[is_fill_b8_q][sub][4 + k] <=
                                    $signed(ram_rd_data_eff[2'(is_fill_g_q + 2'(k))][sub*32 +: 32]);
                            end
                        end
                    end
                end
            end

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    is_c_valid_q       <= 2'b00;
                    is_c_slot_q        <= '0;
                    is_c_g_q           <= 2'd0;
                    is_half1_pending_q <= 1'b0;
                    is_half1_b8_q      <= 1'b0;
                    is_half1_g_q       <= 2'd0;
                    is_fill_valid_q    <= 1'b0;
                    is_fill_half_q     <= 1'b0;
                    is_fill_single_q   <= 1'b0;
                    is_fill_b8_q       <= 1'b0;
                    is_fill_g_q        <= 2'd0;
                    is_fill_slot_q     <= '0;
                    is_fill_drop_q     <= 1'b0;
                    rsp_is_src_q       <= IS_RSP_CACHE;
                    rsp_is_b8_q        <= 1'b0;
                end else if (i_clear || !i_is_mode || i_dw_enable) begin
                    is_c_valid_q       <= 2'b00;
                    is_half1_pending_q <= 1'b0;
                    is_fill_valid_q    <= 1'b0;
                    is_fill_drop_q     <= 1'b0;
                end else begin
                    if (is_fill_valid_q && !is_fill_drop_q) begin
                        if ((is_fill_slot_q != is_c_slot_q) || (is_fill_g_q != is_c_g_q)) begin
                            is_c_slot_q <= is_fill_slot_q;
                            is_c_g_q    <= is_fill_g_q;
                            if (is_fill_half_q || is_fill_single_q) begin
                                is_c_valid_q <= is_fill_b8_q ? 2'b10 : 2'b01;
                            end else begin
                                is_c_valid_q <= 2'b00;
                            end
                        end else if (is_fill_half_q || is_fill_single_q) begin
                            is_c_valid_q[is_fill_b8_q] <= 1'b1;
                        end
                    end

                    is_fill_valid_q <= is_sram_rd_fire;
                    if (is_issue_half0) begin
                        is_fill_half_q     <= 1'b0;
                        is_fill_single_q   <= 1'b0;
                        is_fill_b8_q       <= is_req_b8;
                        is_fill_g_q        <= is_req_g;
                        is_fill_slot_q     <= is_rd_slot_q;
                        is_fill_drop_q     <= 1'b0;
                        is_half1_pending_q <= 1'b1;
                        is_half1_b8_q      <= is_req_b8;
                        is_half1_g_q       <= is_req_g;
                    end else if (is_issue_single) begin
                        is_fill_half_q     <= 1'b0;
                        is_fill_single_q   <= 1'b1;
                        is_fill_b8_q       <= is_req_b8;
                        is_fill_g_q        <= is_req_g;
                        is_fill_slot_q     <= is_rd_slot_q;
                        is_fill_drop_q     <= i_fetch_row_done;
                    end else if (is_issue_half1) begin
                        is_half1_pending_q <= 1'b0;
                        is_fill_half_q     <= 1'b1;
                        is_fill_single_q   <= 1'b0;
                        is_fill_b8_q       <= is_half1_b8_q;
                        is_fill_g_q        <= is_half1_g_q;
                        is_fill_slot_q     <= is_rd_slot_q;
                        is_fill_drop_q     <= i_fetch_row_done;
                    end

                    if (is_fetch_grant_int) begin
                        rsp_is_b8_q <= is_issue_half1 ? is_half1_b8_q : is_req_b8;
                        if (is_issue_single) begin
                            rsp_is_src_q <= IS_RSP_HALF0_ONLY;
                        end else if (is_issue_half1) begin
                            rsp_is_src_q <= IS_RSP_HALF1_COMBINE;
                        end else begin
                            rsp_is_src_q <= IS_RSP_CACHE;
                        end
                        if (i_fetch_row_done) begin
                            is_c_valid_q <= 2'b00;
                        end
                    end
                end
            end
        end else begin : g_no_is_cache
            wire logic _unused_is_req_b8 = is_req_b8;
            assign is_fetch_grant_int = is_fetch_req_active && !i_ram_rd_busy;
            assign is_sram_rd_fire    = is_fetch_grant_int;
            assign is_sram_batch4     = i_fetch_batch_sel;
            assign is_sram_g          = is_req_g;
            always_comb begin
                for (int lane = 0; lane < p_compute_lanes; lane++) begin
                    is_rsp_data[lane] = (lane < 4) ?
                        $signed(ram_rd_data_eff[2'(rsp_is_g_q + 2'(lane))][rsp_is_sub_q*32 +: 32]) :
                        32'sd0;
                end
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
            if (rsp_is_dw_q) begin
                o_fetch_rsp_data_int[lane] = rsp_dw_data_q[lane];
            end else if (rsp_is_mode_q) begin
                o_fetch_rsp_data_int[lane] = is_rsp_data[lane];
            end else begin
                o_fetch_rsp_data_int[lane] = $signed(
                    ram_rd_data_eff[2'((32'(rsp_bank_q) << BANK_BATCH_SHIFT) + (32'(lane) >> 2))][(lane & 3)*32 +: 32]
                );
            end
        end
    end

    // 主状态与指针更新
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr_q             <= '0;
            rd_ptr_q             <= '0;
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
            dw_wr_ptr_q          <= 1'b0;
            dw_rd_ptr_q          <= 1'b0;
            dw_cnt_q             <= 2'd0;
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
            dw_wr_ptr_q          <= 1'b0;
            dw_rd_ptr_q          <= 1'b0;
            dw_cnt_q             <= 2'd0;
            rsp_valid_q          <= 1'b0;
            rsp_is_dw_q          <= 1'b0;
        end else begin
            // GEMM 写指针更新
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
                    ws_row_inplace_q[ws_wr_idx] <= i_gemm_inplace_valid;
                    wr_ptr_q                    <= wr_ptr_q + PTR_W'(1);
                end
            end

            // DW 2 项队列指针与计数更新
            if (dw_wr_fire) begin
                dw_wr_ptr_q <= ~dw_wr_ptr_q;
            end
            if (dw_rd_done) begin
                dw_rd_ptr_q <= ~dw_rd_ptr_q;
            end
            case ({dw_wr_fire, dw_rd_done})
                2'b10: dw_cnt_q <= dw_cnt_q + 2'd1;
                2'b01: dw_cnt_q <= dw_cnt_q - 2'd1;
                default: ;
            endcase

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
                rsp_is_mode_q <= (i_is_mode && !o_fetch_is_dw);
                rsp_bank_q    <= i_fetch_batch_sel;
                rsp_is_g_q    <= i_fetch_row_sel[3:2];
                rsp_is_sub_q  <= i_fetch_row_sel[1:0];
                rsp_is_dw_q   <= o_fetch_is_dw;
                if (o_fetch_is_dw) begin
                    rsp_dw_tag_q    <= dw_q_tag_q[dw_rd_ptr_q];
                    rsp_dw_offset_q <= dw_q_offset_q[dw_rd_ptr_q];
                    rsp_dw_min_q    <= dw_q_min_q[dw_rd_ptr_q];
                    rsp_dw_max_q    <= dw_q_max_q[dw_rd_ptr_q];
                    for (int lane = 0; lane < p_compute_lanes; lane++) begin
                        rsp_dw_mask_q[lane] <= dw_q_mask_q[dw_rd_ptr_q][4'((32'(i_fetch_batch_sel) << LANE_SHIFT) + lane)];
                    end
                end else if (i_is_mode) begin
                    if (i_fetch_row_done) begin
                        is_slot_ready_q[is_rd_slot_q]   <= 1'b0;
                        is_slot_inplace_q[is_rd_slot_q] <= 1'b0;
                        is_rd_slot_q                    <= is_rd_slot_q + SLOT_W'(1);
                    end
                end else begin
                    if (i_fetch_row_done) begin
                        rd_ptr_q <= rd_ptr_q + PTR_W'(1);
                    end
                end
            end
        end
    end

    // WS RLE 段表与 DW 2 项直通队列数据/查表（无复位以省面积）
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
            for (int c = 0; c < p_size; c++) begin
                dw_q_acc_q[dw_wr_ptr_q][c] <= i_dw_accumulator[c];
            end
            dw_q_tag_q[dw_wr_ptr_q]    <= i_dw_tag;
            dw_q_mask_q[dw_wr_ptr_q]   <= i_dw_mask;
            dw_q_offset_q[dw_wr_ptr_q] <= i_dw_offset;
            dw_q_min_q[dw_wr_ptr_q]    <= i_dw_minimum;
            dw_q_max_q[dw_wr_ptr_q]    <= i_dw_maximum;
            dw_q_count_q[dw_wr_ptr_q]  <= i_dw_count;
            dw_tag_addr_q[i_dw_tag]    <= i_dw_address;
            dw_tag_cnt_q[i_dw_tag]     <= i_dw_count;
        end
        if (o_fetch_grant && o_fetch_is_dw) begin
            for (int lane = 0; lane < p_compute_lanes; lane++) begin
                rsp_dw_data_q[lane] <= dw_q_acc_q[dw_rd_ptr_q][4'((32'(i_fetch_batch_sel) << LANE_SHIFT) + lane)];
            end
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
                if (o_ram_wr_en_int[b] && o_ram_rd_en_int[b]) begin
                    assert (o_ram_wr_addr_int[b] != o_ram_rd_addr_int[b])
                        else $fatal(1, "ps_result_ring_bridge: same-cycle same-address PS SRAM collision on bank %0d", b);
                end
            end
        end
    end
`endif

endmodule

`default_nettype wire
