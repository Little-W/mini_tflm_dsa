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
    input  wire logic [2:0]         i_fetch_batch_sel,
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
    localparam int unsigned REQ_ROW_W          = $clog2(p_ring_rows + 1);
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

    // 线性水位线与预计算状态寄存器（WS GEMM 模式，与指针同拍更新、0-cycle-delta）
    logic [PTR_W-1:0]       wr_ptr_q;
    logic [PTR_W-1:0]       rd_ptr_q;
    logic [PTR_W-1:0]       free_rows_q;
    logic                   ws_non_empty_q;
    logic                   ws_row_inplace_q [0:p_ring_rows-1]; // 1R1W 无复位 64x1 阵列，可映射单 RAM64X1D
    logic                   ws_rd_inplace_q;     // 预寄存 ws_row_inplace_q[ws_rd_idx]，消除 64:1 读多路器
    logic [PTR_W-1:0]       ws_inplace_cnt_q;
    logic                   ws_inplace_nonzero_q;
    logic                   ws_seg_ready_q;
    logic                   seg_cnt_eq1_q;       // 预寄存 (seg_cnt_q == 1)，切断 seg_pop -> seg_can_extend 串联

    // WS 原地覆写 8 项 RLE 段队列（替代 64x12-bit ws_row_addr_q）
    logic [p_ps_addr_width-1:0] seg_base_q      [SEG_DEPTH];
    logic [ROW_W-1:0]           seg_start_ptr_q [SEG_DEPTH];
    logic [ROW_W-1:0]           seg_end_ptr_q   [SEG_DEPTH];
    logic [SEG_PTR_W-1:0]       seg_wr_ptr_q;
    logic [SEG_PTR_W-1:0]       seg_rd_ptr_q;
    logic [SEG_CNT_W-1:0]       seg_cnt_q;
    logic                       seg_wr_open_q;
    logic [p_ps_addr_width-1:0] seg_wr_expect_addr_q;
    logic [p_ps_addr_width-1:0] ws_inplace_addr_q;  // 预寄存 WS 原地读地址，消除 RAMD32+减法+加法 9 级输出路径

    // IS 转置分块槽位状态与预计算寄存器（同拍更新、0-cycle-delta）
    logic [SLOT_W-1:0]      is_wr_slot_q;
    logic [3:0]             is_wr_row_q;
    logic [SLOT_W-1:0]      is_rd_slot_q;
    logic [TILE_SLOTS-1:0]  is_slot_ready_q;
    logic [TILE_SLOTS-1:0]  is_slot_inplace_q;
    logic [p_ps_addr_width-1:0] is_slot_base_q [TILE_SLOTS];
    logic [3:0]             is_slot_last_row_q [TILE_SLOTS];
    // 预寄存当前 IS 读槽位基址（拆分为低 4 位 + 高位/高位+1）与末行号，切断 is_rd_slot_q -> 12-bit CARRY4 -> BRAM EN 路径
    logic [3:0]                 is_rd_base_lo_q;
    logic [p_ps_addr_width-5:0] is_rd_base_hi_q;
    logic [p_ps_addr_width-5:0] is_rd_base_hi_p1_q;
    logic [3:0]                 is_rd_last_row_q;
    logic                   is_inplace_any_q;
    logic                   inplace_busy_q; // 预寄存原地覆写忙标志（与 ws/is 状态同拍更新，切断 run_vector 组合路径）
    logic [SLOT_W:0]        is_free_slots_q;     // 已寄存 IS 空闲分块槽位数（替代组合 popcount 树）
    logic [SLOT_W:0]        is_free_slots_eff_q;

    // VCE DW_CONV_2D 独立 1 项直通缓冲（旁路 Shared PS SRAM；保留 2-entry dw_tag 地址/列数查表以支持双在飞标签）
    logic                   dw_valid_q;
    logic signed [31:0]     dw_q_acc_q    [p_size];
    logic                   dw_q_tag_q;
    logic [p_size-1:0]      dw_q_mask_q;
    function automatic logic signed [15:0] sat_s16(input logic signed [31:0] v);
        if (v > 32'sd32767)       return 16'sd32767;
        else if (v < -32'sd32768) return -16'sd32768;
        else                      return v[15:0];
    endfunction

    logic signed [15:0]     dw_q_offset_q;
    logic signed [15:0]     dw_q_min_q;
    logic signed [15:0]     dw_q_max_q;
    logic [4:0]             dw_q_count_q;
    logic [31:0]            dw_tag_addr_q [2];
    logic [4:0]             dw_tag_cnt_q  [2];

    // 响应对齐寄存器（匹配 SRAM 1 拍同步读延迟；DW 数据在 T+1 仍驻留 dw_q_acc_q，无需 rsp_dw_data_q）
    logic                   rsp_valid_q;
    logic                   rsp_is_mode_q;
    logic [2:0]             rsp_bank_q;
    logic [1:0]             rsp_is_g_q;
    logic [1:0]             rsp_is_sub_q;
    logic                   rsp_is_dw_q;
    logic [p_compute_lanes-1:0] rsp_dw_mask_q;

    // 窄位宽并行水位线比较（直接由预计算寄存器 free_rows_q / is_free_slots_eff_q / ws_seg_ready_q 驱动）：
    // 1. 消除 wr_ptr_q - rd_ptr_q -> p_ring_rows - used_rows 串联减法链与 IS popcount 链。
    // 2. 将 i_group_rows 的 0 值判定与高位溢出判定和低 REQ_ROW_W 位比较并行展开。
    wire logic [REQ_ROW_W-1:0] is_free_rows_eff = REQ_ROW_W'(is_free_slots_eff_q) * REQ_ROW_W'(p_size);
    wire logic [PTR_W-1:0]     free_rows_cur    = i_is_mode ? PTR_W'(is_free_rows_eff) : free_rows_q;

    wire logic group_rows_hi_nz   = |i_group_rows[31:REQ_ROW_W];
    wire logic group_rows_is_zero = !group_rows_hi_nz && (i_group_rows[REQ_ROW_W-1:0] == '0);
    wire logic group_rows_gt_ring = group_rows_hi_nz || (i_group_rows[REQ_ROW_W-1:0] > REQ_ROW_W'(p_ring_rows));

    wire logic free_rows_ge_psize   = (free_rows_cur >= PTR_W'(p_size));
    wire logic free_rows_ge_ring    = (free_rows_cur >= PTR_W'(p_ring_rows));
    wire logic free_rows_ge_req_low = (free_rows_cur >= PTR_W'(i_group_rows[REQ_ROW_W-1:0]));
    wire logic free_rows_ge_req     = group_rows_is_zero ? free_rows_ge_psize :
                                      (group_rows_gt_ring ? free_rows_ge_ring : free_rows_ge_req_low);

    assign o_group_ready  = free_rows_ge_req && (i_is_mode || ws_seg_ready_q);
    // 直接输出同拍更新的 1-bit 寄存器，彻底切断 run_vector/i_is_mode 到下游帧调度的组合扇出路径
    assign o_inplace_busy = inplace_busy_q;

    // 写使能判定（DW 直接入 2 项寄存器队列，不受 i_ram_wr_busy 阻塞；i_ram_wr_busy 仅在末级门控）
    wire logic dw_wr_fire   = i_dw_enable && i_dw_valid && o_dw_ready;
    wire logic gemm_wr_req  = !i_dw_enable && i_gemm_valid && !i_clear;
    // npu_top 与断言保证 !i_dw_enable && i_gemm_valid 时 !i_ram_wr_busy 恒成立，去除内部状态对 i_ram_wr_busy 的组合依赖
    wire logic gemm_wr_fire = gemm_wr_req;
    wire logic unused_ram_wr_busy = i_ram_wr_busy;
    assign o_dw_ready         = i_dw_enable && !i_clear && !dw_valid_q;
    assign o_dw_param_we      = dw_wr_fire;
    assign o_dw_param_wr_slot = 1'b0;
    assign o_dw_param_rd_slot = 1'b0;

    // 读可用与仲裁判定（DW 读走本地直通缓冲，不受 i_ram_rd_busy 阻塞）
    wire logic [ROW_W-1:0] ws_rd_idx = rd_ptr_q[ROW_W-1:0];
    wire logic [ROW_W-1:0] ws_wr_idx = wr_ptr_q[ROW_W-1:0];
    wire logic dw_avail              = i_dw_enable && dw_valid_q;

    assign o_fetch_avail    = i_dw_enable ? dw_avail :
        (i_is_mode ? is_slot_ready_q[is_rd_slot_q] : ws_non_empty_q);
    assign o_fetch_is_dw    = dw_avail;
    assign o_fetch_dw_count = dw_q_count_q;

    assign o_dw_lookup_addr  = dw_tag_addr_q[i_dw_lookup_tag];
    assign o_dw_lookup_count = dw_tag_cnt_q[i_dw_lookup_tag];

    // IS 转置读取仲裁与 2-line 4x8 缓存（仅 p_compute_lanes == 8 启用，4-lane 保持原样）
    wire logic       dw_fetch_grant      = i_fetch_req && dw_avail && !i_clear;
    wire logic       ws_fetch_req        = i_fetch_req && ws_non_empty_q && !i_clear && !i_dw_enable && !i_is_mode;
    wire logic       ws_fetch_grant      = ws_fetch_req && !i_ram_rd_busy;
    wire logic       is_fetch_req_active = i_fetch_req && is_slot_ready_q[is_rd_slot_q] && !i_clear && !i_dw_enable && i_is_mode;
    wire logic [1:0] is_req_g            = i_fetch_row_sel[3:2];
    wire logic       is_req_b8           = i_fetch_batch_sel[0];

    logic                 is_sram_rd_req;
    logic                 is_grant_if_busy;
    logic                 is_grant_if_not_busy;
    logic [1:0]           is_sram_batch4;
    logic [1:0]           is_sram_g;
    logic signed [31:0]   is_rsp_data [p_compute_lanes];

    // 将晚到的 i_ram_rd_busy 后置到末级 2:1 选择，缩短 o_fetch_grant 尾部组合深度
    wire logic fetch_grant_if_busy     = i_dw_enable ? dw_fetch_grant : (i_is_mode ? is_grant_if_busy     : 1'b0);
    wire logic fetch_grant_if_not_busy = i_dw_enable ? dw_fetch_grant : (i_is_mode ? is_grant_if_not_busy : ws_fetch_req);
    assign o_fetch_grant = i_ram_rd_busy ? fetch_grant_if_busy : fetch_grant_if_not_busy;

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
        end
    end
    if (p_compute_lanes == 2) begin : g_ram_wr_rot_2lane
        wire logic wr_bank_swap = i_is_mode && !i_dw_enable && is_wr_row_q[0];
        for (genvar b = 0; b < 4; b++) begin : g_b
            assign o_ram_wr_data_int[b] = wr_bank_swap ? wr_chunks[b ^ 1] : wr_chunks[b];
        end
    end else begin : g_ram_wr_rot
        wire logic [1:0] wr_bank_rot = (i_is_mode && !i_dw_enable) ? is_wr_row_q[1:0] : 2'd0;
        for (genvar b = 0; b < 4; b++) begin : g_b
            always_comb begin
                case (wr_bank_rot)
                    2'd0: o_ram_wr_data_int[b] = wr_chunks[(b + 0) & 3];
                    2'd1: o_ram_wr_data_int[b] = wr_chunks[(b + 3) & 3];
                    2'd2: o_ram_wr_data_int[b] = wr_chunks[(b + 2) & 3];
                    2'd3: o_ram_wr_data_int[b] = wr_chunks[(b + 1) & 3];
                endcase
            end
        end
    end

    // WS 原地覆写 RLE 段队列控制与读地址重建（预寄存 seg_tail_idx_q 消除 seg_wr_ptr_q - 1 进位链）
    logic [SEG_PTR_W-1:0]            seg_tail_idx_q;
    wire logic [SEG_PTR_W-1:0]       seg_tail_idx       = seg_tail_idx_q;
    wire logic                       ws_inplace_wr      = gemm_wr_fire && !i_is_mode && i_gemm_inplace_valid;
    wire logic                       ws_non_inplace_wr  = gemm_wr_fire && !i_is_mode && !i_gemm_inplace_valid;
    wire logic                       ws_rd_is_seg_end   = (ws_rd_idx == seg_end_ptr_q[seg_rd_ptr_q]);
    wire logic                       ws_inplace_rd_done = ws_fetch_grant &&
        i_fetch_row_done && ws_rd_inplace_q;
    wire logic                       seg_pop            = ws_inplace_rd_done && ws_rd_is_seg_end;
    // seg_can_extend_base 不依赖 i_fetch_req / seg_pop，将 seg_pop 隔离在末级单级 LUT
    wire logic                       seg_can_extend_base = seg_wr_open_q && (seg_cnt_q != '0) &&
        (i_gemm_inplace_addr == seg_wr_expect_addr_q) &&
        (ws_wr_idx != seg_start_ptr_q[seg_tail_idx]);
    wire logic                       seg_push_no_pop    = ws_inplace_wr && !seg_can_extend_base;
    wire logic                       seg_push           = seg_push_no_pop || (ws_inplace_wr && seg_pop && seg_cnt_eq1_q);
    wire logic                       seg_cnt_inc        = seg_push_no_pop && !seg_pop;
    wire logic                       seg_cnt_dec        = seg_pop && (!ws_inplace_wr || (!seg_cnt_eq1_q && seg_can_extend_base));
    wire logic [p_ps_addr_width-1:0] ws_rd_addr         = ws_rd_inplace_q ?
        ws_inplace_addr_q :
        (i_ring_base_addr + p_ps_addr_width'(ws_rd_idx));

    // 读口地址与使能生成（IS 模式 4-bank 并发转置读，WS 模式按 p_compute_lanes 并发读 1/2/4 bank，DW 不读 SRAM）
    // 预计算无 busy 读使能 ram_rd_en_pre，使晚到的 i_ram_rd_busy 仅在末级 LUT 参与门控
    logic [3:0] ram_rd_en_pre;
    if (p_compute_lanes == 2) begin : g_rd_addr_2lane
        always_comb begin
            logic [3:0] is_rd_off_even, is_rd_off_odd;
            logic       is_rd_vld_even, is_rd_vld_odd;
            logic [4:0] is_rd_sum_even, is_rd_sum_odd;
            logic [p_ps_addr_width-1:0] is_addr_even, is_addr_odd;
            is_rd_off_even = {i_fetch_batch_sel[2:0],  is_sram_g[0]};
            is_rd_off_odd  = {i_fetch_batch_sel[2:0], ~is_sram_g[0]};
            is_rd_vld_even = (is_rd_off_even <= is_rd_last_row_q);
            is_rd_vld_odd  = (is_rd_off_odd  <= is_rd_last_row_q);
            is_rd_sum_even = {1'b0, is_rd_base_lo_q} + {1'b0, is_rd_off_even};
            is_rd_sum_odd  = {1'b0, is_rd_base_lo_q} + {1'b0, is_rd_off_odd};
            is_addr_even   = is_rd_vld_even ? {
                is_rd_sum_even[4] ? is_rd_base_hi_p1_q : is_rd_base_hi_q,
                is_rd_sum_even[3:0]
            } : {is_rd_base_hi_q, is_rd_base_lo_q};
            is_addr_odd    = is_rd_vld_odd ? {
                is_rd_sum_odd[4] ? is_rd_base_hi_p1_q : is_rd_base_hi_q,
                is_rd_sum_odd[3:0]
            } : {is_rd_base_hi_q, is_rd_base_lo_q};

            o_ram_rd_addr_int[0] = i_is_mode ? is_addr_even : ws_rd_addr;
            o_ram_rd_addr_int[1] = i_is_mode ? is_addr_odd  : ws_rd_addr;
            o_ram_rd_addr_int[2] = i_is_mode ? is_addr_even : ws_rd_addr;
            o_ram_rd_addr_int[3] = i_is_mode ? is_addr_odd  : ws_rd_addr;

            ram_rd_en_pre = 4'b0000;
            if (i_is_mode) begin
                if (is_sram_rd_req) begin
                    ram_rd_en_pre = is_sram_g[1] ? 4'b1100 : 4'b0011;
                end
            end else if (ws_fetch_req) begin
                ram_rd_en_pre = 4'b0001 << i_fetch_batch_sel[2:1];
            end
            o_ram_rd_en_int = i_ram_rd_busy ? 4'b0000 : ram_rd_en_pre;
        end
    end else begin : g_rd_addr_gen
        always_comb begin
            logic [3:0] is_rd_row_off;
            logic       is_rd_row_valid;
            logic [4:0] is_rd_lo_sum;
            is_rd_row_off   = 4'd0;
            is_rd_row_valid = 1'b0;
            is_rd_lo_sum    = 5'd0;
            ram_rd_en_pre   = 4'b0000;
            for (int b = 0; b < 4; b++) begin
                o_ram_rd_addr_int[b] = i_ring_base_addr;
            end
            for (int b = 0; b < 4; b++) begin
                // 比较与 4-bit 加法并行执行，避免比较器串入地址加法进位链
                is_rd_row_off   = {is_sram_batch4, 2'(2'(b) - is_sram_g)};
                is_rd_row_valid = (is_rd_row_off <= is_rd_last_row_q);
                is_rd_lo_sum    = {1'b0, is_rd_base_lo_q} + {1'b0, is_rd_row_off};
                if (i_is_mode) begin
                    o_ram_rd_addr_int[b] = is_rd_row_valid ? {
                        is_rd_lo_sum[4] ? is_rd_base_hi_p1_q : is_rd_base_hi_q,
                        is_rd_lo_sum[3:0]
                    } : {is_rd_base_hi_q, is_rd_base_lo_q};
                end else begin
                    o_ram_rd_addr_int[b] = ws_rd_addr;
                end
            end
            if (i_is_mode) begin
                if (is_sram_rd_req) begin
                    ram_rd_en_pre = 4'b1111;
                end
            end else if (ws_fetch_req) begin
                ram_rd_en_pre = WS_BANK_MASK << (32'(i_fetch_batch_sel[1:0]) << BANK_BATCH_SHIFT);
            end
            o_ram_rd_en_int = i_ram_rd_busy ? 4'b0000 : ram_rd_en_pre;
        end
    end

    // 直接连接外部共享 PS SRAM 读返回数据（已移除死本地回退存储与死 8-lane IS 缓存）
    logic [127:0] ram_rd_data_eff [0:3];
    for (genvar b = 0; b < 4; b++) begin : g_ext_ps_ram
        assign ram_rd_data_eff[b] = i_ram_rd_data[b];
    end

    // IS 模式直通并发读取
    wire logic unused_is_req_b8       = is_req_b8;
    wire logic unused_shared_ram_en   = p_shared_ram_enabled;
    assign is_sram_rd_req             = is_fetch_req_active;
    assign is_grant_if_busy           = 1'b0;
    assign is_grant_if_not_busy       = is_fetch_req_active;
    assign is_sram_batch4             = (p_compute_lanes == 2) ? i_fetch_batch_sel[2:1] : i_fetch_batch_sel[1:0];
    assign is_sram_g                  = is_req_g;

    // 读响应解交错输出
    assign o_fetch_rsp_valid = rsp_valid_q;
    assign o_fetch_rsp_is_dw = rsp_is_dw_q;
    // dw_q_* 在单槽缓冲排空后的次拍仍保持稳定（dw_wr_fire 仅在次拍 posedge 更新），直接复用省去全部响应缓存 FF。
    assign o_dw_meta_tag     = dw_q_tag_q;
    assign o_dw_meta_mask    = rsp_dw_mask_q;
    assign o_dw_meta_offset  = {{16{dw_q_offset_q[15]}}, dw_q_offset_q};
    assign o_dw_meta_min     = {{16{dw_q_min_q[15]}},    dw_q_min_q};
    assign o_dw_meta_max     = {{16{dw_q_max_q[15]}},    dw_q_max_q};

    if (p_compute_lanes == 2) begin : g_rsp_out_2lane
        // 统一 WS 与 IS 读 bank/word 多路选择器，并直接复用 dw_q_acc_q 消除 rsp_dw_data_q。
        wire logic         bank_hi     = rsp_is_mode_q ? rsp_is_g_q[1] : rsp_bank_q[2];
        wire logic [127:0] bank_pair_0 = bank_hi ? ram_rd_data_eff[2] : ram_rd_data_eff[0];
        wire logic [127:0] bank_pair_1 = bank_hi ? ram_rd_data_eff[3] : ram_rd_data_eff[1];
        for (genvar lane = 0; lane < 2; lane++) begin : g_lane2
            wire logic [1:0]         word_sel = rsp_is_mode_q ? rsp_is_sub_q : {rsp_bank_q[0], 1'(lane)};
            wire logic               bank_lo  = rsp_is_mode_q ? (rsp_is_g_q[0] ^ 1'(lane)) : rsp_bank_q[1];
            wire logic signed [31:0] b0_word  = $signed(bank_pair_0[word_sel*32 +: 32]);
            wire logic signed [31:0] b1_word  = $signed(bank_pair_1[word_sel*32 +: 32]);
            wire logic signed [31:0] dw_word  = dw_q_acc_q[{rsp_bank_q[2:0], 1'(lane)}];
            assign is_rsp_data[lane] = 32'sd0;
            assign o_fetch_rsp_data_int[lane] = rsp_is_dw_q ? dw_word : (bank_lo ? b1_word : b0_word);
        end
    end else begin : g_rsp_out_gen
        logic [31:0] is_bank_word [0:3];
        for (genvar b = 0; b < 4; b++) begin : g_is_bank_word
            assign is_bank_word[b] = ram_rd_data_eff[b][rsp_is_sub_q*32 +: 32];
        end
        always_comb begin
            for (int lane = 0; lane < p_compute_lanes; lane++) begin
                is_rsp_data[lane] = (lane < 4) ?
                    $signed(is_bank_word[2'(rsp_is_g_q + 2'(lane))]) :
                    32'sd0;
            end
        end
        for (genvar lane = 0; lane < p_compute_lanes; lane++) begin : g_fetch_rsp_out
            if (p_compute_lanes == 8) begin : g_lane8
                localparam int unsigned p_lo_bank = (lane >> 2);
                localparam int unsigned p_hi_bank = p_lo_bank + 2;
                localparam int unsigned p_word    = (lane & 3);
                wire logic signed [31:0] ws_lo = $signed(ram_rd_data_eff[p_lo_bank][p_word*32 +: 32]);
                wire logic signed [31:0] ws_hi = $signed(ram_rd_data_eff[p_hi_bank][p_word*32 +: 32]);
                wire logic signed [31:0] dw_lo = dw_q_acc_q[lane];
                wire logic signed [31:0] dw_hi = dw_q_acc_q[lane + 8];
                logic signed [31:0] ws_dw_4to1;
                always_comb begin
                    case ({rsp_is_dw_q, rsp_bank_q[0]})
                        2'b00:   ws_dw_4to1 = ws_lo;
                        2'b01:   ws_dw_4to1 = ws_hi;
                        2'b10:   ws_dw_4to1 = dw_lo;
                        default: ws_dw_4to1 = dw_hi;
                    endcase
                end
                if (lane < 4) begin : g_lo
                    assign o_fetch_rsp_data_int[lane] = (!rsp_is_dw_q && rsp_is_mode_q) ?
                        is_rsp_data[lane] : ws_dw_4to1;
                end else begin : g_hi
                    assign o_fetch_rsp_data_int[lane] = (!rsp_is_dw_q && rsp_is_mode_q) ?
                        32'sd0 : ws_dw_4to1;
                end
            end else begin : g_lane_other
                wire logic signed [31:0] dw_word = dw_q_acc_q[4'((32'(rsp_bank_q) << LANE_SHIFT) + lane)];
                assign o_fetch_rsp_data_int[lane] = rsp_is_dw_q ? dw_word :
                    (rsp_is_mode_q ? is_rsp_data[lane] :
                        $signed(ram_rd_data_eff[2'((32'(rsp_bank_q[1:0]) << BANK_BATCH_SHIFT) + (32'(lane) >> 2))][(lane & 3)*32 +: 32]));
            end
        end
    end

    // 同拍预计算次态（严格保持与主状态寄存器 0-cycle-delta 比特等价）
    wire logic ws_wr_inc    = gemm_wr_fire && !i_is_mode;
    wire logic ws_rd_inc    = o_fetch_grant && !o_fetch_is_dw && !i_is_mode && i_fetch_row_done;
    wire logic is_slot_push = gemm_wr_fire && i_is_mode && (i_gemm_tile_done || (is_wr_row_q == 4'(p_size - 1)));
    wire logic is_slot_pop  = o_fetch_grant && !o_fetch_is_dw && i_is_mode && i_fetch_row_done;

    logic [PTR_W-1:0]      free_rows_n;
    logic                  ws_non_empty_n;
    logic [PTR_W-1:0]      ws_inplace_cnt_n;
    logic                  ws_inplace_nonzero_n;
    logic [SEG_CNT_W-1:0]  seg_cnt_n;
    logic                  ws_seg_ready_n;
    logic                  seg_cnt_eq1_n;
    logic [TILE_SLOTS-1:0] is_slot_ready_n;
    logic [TILE_SLOTS-1:0] is_slot_inplace_n;
    logic [SLOT_W-1:0]     is_wr_slot_n;
    logic [3:0]            is_wr_row_n;
    logic                  is_wr_active_n;
    logic                  is_inplace_any_n;
    logic [SLOT_W:0]       is_free_slots_n;
    logic [SLOT_W:0]       is_free_slots_eff_n;

    always_comb begin
        case ({ws_wr_inc, ws_rd_inc})
            2'b10: begin
                free_rows_n    = free_rows_q - PTR_W'(1);
                ws_non_empty_n = 1'b1;
            end
            2'b01: begin
                free_rows_n    = free_rows_q + PTR_W'(1);
                ws_non_empty_n = (free_rows_q != PTR_W'(p_ring_rows - 1));
            end
            default: begin
                free_rows_n    = free_rows_q;
                ws_non_empty_n = ws_non_empty_q;
            end
        endcase

        case ({ws_inplace_wr, ws_inplace_rd_done})
            2'b10: begin
                ws_inplace_cnt_n     = ws_inplace_cnt_q + PTR_W'(1);
                ws_inplace_nonzero_n = 1'b1;
            end
            2'b01: begin
                ws_inplace_cnt_n     = ws_inplace_cnt_q - PTR_W'(1);
                ws_inplace_nonzero_n = (ws_inplace_cnt_q != PTR_W'(1));
            end
            default: begin
                ws_inplace_cnt_n     = ws_inplace_cnt_q;
                ws_inplace_nonzero_n = ws_inplace_nonzero_q;
            end
        endcase

        case ({seg_cnt_inc, seg_cnt_dec})
            2'b10: begin
                seg_cnt_n      = seg_cnt_q + SEG_CNT_W'(1);
                ws_seg_ready_n = (seg_cnt_q < SEG_CNT_W'(SEG_DEPTH - 2));
                seg_cnt_eq1_n  = (seg_cnt_q == SEG_CNT_W'(0));
            end
            2'b01: begin
                seg_cnt_n      = seg_cnt_q - SEG_CNT_W'(1);
                ws_seg_ready_n = (seg_cnt_q <= SEG_CNT_W'(SEG_DEPTH - 1));
                seg_cnt_eq1_n  = (seg_cnt_q == SEG_CNT_W'(2));
            end
            default: begin
                seg_cnt_n      = seg_cnt_q;
                ws_seg_ready_n = ws_seg_ready_q;
                seg_cnt_eq1_n  = seg_cnt_eq1_q;
            end
        endcase

        is_slot_ready_n   = is_slot_ready_q;
        is_slot_inplace_n = is_slot_inplace_q;
        is_wr_slot_n      = is_wr_slot_q;
        is_wr_row_n       = is_wr_row_q;
        if (gemm_wr_fire && i_is_mode) begin
            if (is_wr_row_q == 4'd0) begin
                for (int s = 0; s < TILE_SLOTS; s++) begin
                    if (is_wr_slot_q == SLOT_W'(s)) begin
                        is_slot_inplace_n[s] = i_gemm_inplace_valid;
                    end
                end
            end
            if (i_gemm_tile_done || (is_wr_row_q == 4'(p_size - 1))) begin
                for (int s = 0; s < TILE_SLOTS; s++) begin
                    if (is_wr_slot_q == SLOT_W'(s)) begin
                        is_slot_ready_n[s] = 1'b1;
                    end
                end
                is_wr_slot_n = is_wr_slot_q + SLOT_W'(1);
                is_wr_row_n  = 4'd0;
            end else begin
                is_wr_row_n = is_wr_row_q + 4'd1;
            end
        end
        if (o_fetch_grant && !o_fetch_is_dw && i_is_mode && i_fetch_row_done) begin
            for (int s = 0; s < TILE_SLOTS; s++) begin
                if (is_rd_slot_q == SLOT_W'(s)) begin
                    is_slot_ready_n[s]   = 1'b0;
                    is_slot_inplace_n[s] = 1'b0;
                end
            end
        end

        is_wr_active_n   = (is_wr_row_n != 4'd0);
        is_inplace_any_n = (|(is_slot_ready_n & is_slot_inplace_n));
        if (is_wr_active_n) begin
            for (int s = 0; s < TILE_SLOTS; s++) begin
                if (is_wr_slot_n == SLOT_W'(s) && is_slot_inplace_n[s]) begin
                    is_inplace_any_n = 1'b1;
                end
            end
        end

        case ({is_slot_push, is_slot_pop})
            2'b10: begin
                is_free_slots_n     = is_free_slots_q - (SLOT_W + 1)'(1);
                is_free_slots_eff_n = (is_wr_active_n && (is_free_slots_q > (SLOT_W + 1)'(1))) ?
                    (is_free_slots_q - (SLOT_W + 1)'(2)) : (is_free_slots_q - (SLOT_W + 1)'(1));
            end
            2'b01: begin
                is_free_slots_n     = is_free_slots_q + (SLOT_W + 1)'(1);
                is_free_slots_eff_n = is_wr_active_n ?
                    is_free_slots_q : (is_free_slots_q + (SLOT_W + 1)'(1));
            end
            default: begin
                is_free_slots_n     = is_free_slots_q;
                is_free_slots_eff_n = (is_wr_active_n && (is_free_slots_q != '0)) ?
                    (is_free_slots_q - (SLOT_W + 1)'(1)) : is_free_slots_q;
            end
        endcase
    end

    // 主状态、指针与水位线控制寄存器（仅控制/指针/计数保留异步复位）
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int i = 0; i < SEG_DEPTH; i++) seg_end_ptr_q[i] <= '0;
            wr_ptr_q             <= '0;
            rd_ptr_q             <= '0;
            free_rows_q          <= PTR_W'(p_ring_rows);
            ws_non_empty_q       <= 1'b0;
            ws_inplace_cnt_q     <= '0;
            ws_inplace_nonzero_q <= 1'b0;
            ws_seg_ready_q       <= 1'b1;
            seg_cnt_eq1_q        <= 1'b0;
            seg_wr_ptr_q         <= '0;
            seg_tail_idx_q       <= '1;
            seg_rd_ptr_q         <= '0;
            seg_cnt_q            <= '0;
            seg_wr_open_q        <= 1'b0;
            is_wr_slot_q         <= '0;
            is_wr_row_q          <= '0;
            is_rd_slot_q         <= '0;
            is_slot_ready_q      <= '0;
            is_slot_inplace_q    <= '0;
            is_inplace_any_q     <= 1'b0;
            inplace_busy_q       <= 1'b0;
            is_free_slots_q      <= (SLOT_W + 1)'(TILE_SLOTS);
            is_free_slots_eff_q  <= (SLOT_W + 1)'(TILE_SLOTS);
            dw_valid_q           <= 1'b0;
            rsp_valid_q          <= 1'b0;
            rsp_is_dw_q          <= 1'b0;
        end else if (i_clear) begin
            wr_ptr_q             <= '0;
            rd_ptr_q             <= '0;
            free_rows_q          <= PTR_W'(p_ring_rows);
            ws_non_empty_q       <= 1'b0;
            ws_inplace_cnt_q     <= '0;
            ws_inplace_nonzero_q <= 1'b0;
            ws_seg_ready_q       <= 1'b1;
            seg_cnt_eq1_q        <= 1'b0;
            seg_wr_ptr_q         <= '0;
            seg_tail_idx_q       <= '1;
            seg_rd_ptr_q         <= '0;
            seg_cnt_q            <= '0;
            seg_wr_open_q        <= 1'b0;
            is_wr_slot_q         <= '0;
            is_wr_row_q          <= '0;
            is_rd_slot_q         <= '0;
            is_slot_ready_q      <= '0;
            is_slot_inplace_q    <= '0;
            is_inplace_any_q     <= 1'b0;
            inplace_busy_q       <= 1'b0;
            is_free_slots_q      <= (SLOT_W + 1)'(TILE_SLOTS);
            is_free_slots_eff_q  <= (SLOT_W + 1)'(TILE_SLOTS);
            dw_valid_q           <= 1'b0;
            rsp_valid_q          <= 1'b0;
            rsp_is_dw_q          <= 1'b0;
        end else begin
            // GEMM 写指针更新
            if (gemm_wr_fire) begin
                if (i_is_mode) begin
                    if (i_gemm_tile_done || (is_wr_row_q == 4'(p_size - 1))) begin
                        is_wr_slot_q <= is_wr_slot_q + SLOT_W'(1);
                        is_wr_row_q  <= 4'd0;
                    end else begin
                        is_wr_row_q <= is_wr_row_q + 4'd1;
                    end
                end else begin
                    wr_ptr_q <= wr_ptr_q + PTR_W'(1);
                end
            end

            // DW 1 项直通缓冲有效标志更新（dw_wr_fire 与 dw_rd_done 严格互斥）
            if (dw_wr_fire) begin
                dw_valid_q <= 1'b1;
            end else if (dw_rd_done) begin
                dw_valid_q <= 1'b0;
            end

            // WS 原地覆写 RLE 段队列指针与状态更新（seg_end_ptr_q 共 48 bit 纳入 FF 以消除 RAM32M tsu 瓶颈）
            if (ws_inplace_wr) begin
                seg_wr_open_q <= 1'b1;
                if (seg_push) begin
                    seg_tail_idx_q              <= seg_wr_ptr_q;
                    seg_wr_ptr_q                <= seg_wr_ptr_q + SEG_PTR_W'(1);
                    seg_end_ptr_q[seg_wr_ptr_q] <= ws_wr_idx;
                end else begin
                    seg_end_ptr_q[seg_tail_idx] <= ws_wr_idx;
                end
            end else if (ws_non_inplace_wr) begin
                seg_wr_open_q <= 1'b0;
            end
            if (seg_pop) begin
                seg_rd_ptr_q <= seg_rd_ptr_q + SEG_PTR_W'(1);
            end
            seg_cnt_q            <= seg_cnt_n;
            ws_seg_ready_q       <= ws_seg_ready_n;
            seg_cnt_eq1_q        <= seg_cnt_eq1_n;

            // WS 水位线与原地覆写预计算寄存器同拍更新（直连单级判定，跳过宽位加减法器）
            free_rows_q          <= free_rows_n;
            ws_non_empty_q       <= ws_non_empty_n;
            ws_inplace_cnt_q     <= ws_inplace_cnt_n;
            ws_inplace_nonzero_q <= ws_inplace_nonzero_n;

            // IS 槽位与原地覆写忙标志预计算寄存器同拍更新
            is_slot_ready_q      <= is_slot_ready_n;
            is_slot_inplace_q    <= is_slot_inplace_n;
            is_inplace_any_q     <= is_inplace_any_n;
            inplace_busy_q       <= (i_is_mode && !i_dw_enable) ? is_inplace_any_n : ws_inplace_nonzero_n;
            is_free_slots_q      <= is_free_slots_n;
            is_free_slots_eff_q  <= is_free_slots_eff_n;

            // 读指针与响应有效标志更新
            rsp_valid_q <= o_fetch_grant;
            if (o_fetch_grant) begin
                rsp_is_dw_q <= o_fetch_is_dw;
                if (!o_fetch_is_dw) begin
                    if (i_is_mode) begin
                        if (i_fetch_row_done) begin
                            is_rd_slot_q <= is_rd_slot_q + SLOT_W'(1);
                        end
                    end else begin
                        if (i_fetch_row_done) begin
                            rd_ptr_q <= rd_ptr_q + PTR_W'(1);
                        end
                    end
                end
            end
        end
    end

    // 地址表、IS 槽位基址、WS 原地标记与响应对齐元数据（使用前均已写入，无异步复位以省 FDCE 并支持 RAM64X1D）
    always_ff @(posedge clk) begin
        if (ws_wr_inc) begin
            ws_row_inplace_q[ws_wr_idx] <= i_gemm_inplace_valid;
        end

        // 预寄存 ws_row_inplace_q[ws_rd_idx]（与 ws_row_inplace_q 和 rd_ptr_q 严格 0-cycle-delta 等价）
        if (ws_rd_inc) begin
            ws_rd_inplace_q <= (ws_wr_inc && (ws_wr_idx == (ws_rd_idx + ROW_W'(1)))) ?
                i_gemm_inplace_valid : ws_row_inplace_q[ws_rd_idx + ROW_W'(1)];
        end else if (ws_wr_inc && (ws_wr_idx == ws_rd_idx)) begin
            ws_rd_inplace_q <= i_gemm_inplace_valid;
        end

        if (ws_inplace_wr) begin
            seg_wr_expect_addr_q <= i_gemm_inplace_addr + p_ps_addr_width'(1);
        end
        if (seg_pop) begin
            if (ws_inplace_wr && seg_cnt_eq1_q) begin
                ws_inplace_addr_q <= i_gemm_inplace_addr;
            end else begin
                ws_inplace_addr_q <= seg_base_q[seg_rd_ptr_q + SEG_PTR_W'(1)];
            end
        end else if (ws_inplace_rd_done) begin
            ws_inplace_addr_q <= ws_inplace_addr_q + p_ps_addr_width'(1);
        end else if (ws_inplace_wr && (seg_cnt_q == '0)) begin
            ws_inplace_addr_q <= i_gemm_inplace_addr;
        end

        if (gemm_wr_fire && i_is_mode) begin
            if (is_wr_row_q == 4'd0) begin
                is_slot_base_q[is_wr_slot_q] <= wr_addr_eff;
            end
            is_slot_last_row_q[is_wr_slot_q] <= is_wr_row_q;
        end

        // 预寄存当前 IS 读槽位基址与末行号（与 is_slot_base_q/is_slot_last_row_q/is_rd_slot_q 0-cycle-delta 等价）
        begin
            logic [SLOT_W-1:0]          is_rd_slot_next_v;
            logic [p_ps_addr_width-1:0] is_rd_base_next_v;
            is_rd_slot_next_v = is_slot_pop ? (is_rd_slot_q + SLOT_W'(1)) : is_rd_slot_q;
            if (gemm_wr_fire && i_is_mode && (is_wr_row_q == 4'd0) && (is_wr_slot_q == is_rd_slot_next_v)) begin
                is_rd_base_next_v  = wr_addr_eff;
                is_rd_base_lo_q    <= is_rd_base_next_v[3:0];
                is_rd_base_hi_q    <= is_rd_base_next_v[p_ps_addr_width-1:4];
                is_rd_base_hi_p1_q <= is_rd_base_next_v[p_ps_addr_width-1:4] + (p_ps_addr_width - 4)'(1);
            end else if (is_slot_pop) begin
                is_rd_base_next_v  = is_slot_base_q[is_rd_slot_q + SLOT_W'(1)];
                is_rd_base_lo_q    <= is_rd_base_next_v[3:0];
                is_rd_base_hi_q    <= is_rd_base_next_v[p_ps_addr_width-1:4];
                is_rd_base_hi_p1_q <= is_rd_base_next_v[p_ps_addr_width-1:4] + (p_ps_addr_width - 4)'(1);
            end
            if (gemm_wr_fire && i_is_mode && (is_wr_slot_q == is_rd_slot_next_v)) begin
                is_rd_last_row_q <= is_wr_row_q;
            end else if (is_slot_pop) begin
                is_rd_last_row_q <= is_slot_last_row_q[is_rd_slot_q + SLOT_W'(1)];
            end
        end

        if (o_fetch_grant) begin
            rsp_is_mode_q <= (i_is_mode && !o_fetch_is_dw);
            rsp_bank_q    <= i_fetch_batch_sel;
            rsp_is_g_q    <= i_fetch_row_sel[3:2];
            rsp_is_sub_q  <= i_fetch_row_sel[1:0];
            if (o_fetch_is_dw) begin
                for (int lane = 0; lane < p_compute_lanes; lane++) begin
                    rsp_dw_mask_q[lane] <= dw_q_mask_q[4'((32'(i_fetch_batch_sel) << LANE_SHIFT) + lane)];
                end
            end
        end
    end

    // WS RLE 段表与 DW 2 项直通队列数据/查表（无复位以省面积）
    always_ff @(posedge clk) begin
        if (ws_inplace_wr && seg_push) begin
            seg_base_q[seg_wr_ptr_q]      <= wr_addr_eff;
            seg_start_ptr_q[seg_wr_ptr_q] <= ws_wr_idx;
        end
        if (dw_wr_fire) begin
            for (int c = 0; c < p_size; c++) begin
                dw_q_acc_q[c] <= i_dw_accumulator[c];
            end
            dw_q_tag_q              <= i_dw_tag;
            dw_q_mask_q             <= i_dw_mask;
            dw_q_offset_q           <= sat_s16(i_dw_offset);
            dw_q_min_q              <= sat_s16(i_dw_minimum);
            dw_q_max_q              <= sat_s16(i_dw_maximum);
            dw_q_count_q            <= i_dw_count;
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
                    assert ((wr_ptr_q - rd_ptr_q) < PTR_W'(p_ring_rows))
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
