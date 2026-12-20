// SPDX-License-Identifier: Apache-2.0
`default_nettype none
`timescale 1ns/1ps

// Unified 3-way shared on-chip SRAM (IA / 4-channel striped PS / cross-layer Scratchpad).
// Physical banks [0 .. p_banks-1] are partitioned strictly at configuration time:
//   - Bank 0                           : IA dedicated (128b x p_rows, byte-masked)
//   - Banks [1 .. ia_layout_banks-1]   : IA (interleaved 2/4-way, 4x 128b x p_chunk_rows)
//   - Banks [ia_layout_banks .. p_banks-1-scratch_banks] : PS (4 fixed 128b channels in parallel)
//   - Banks [p_banks-scratch_banks .. p_banks-1]         : Scratchpad (top-down mapped:
//       sp_rel_bank = 0 -> Bank (p_banks-1), sp_rel_bank = 1 -> Bank (p_banks-2), ...)
// Strict bank-level mutual exclusion guarantees zero dynamic port contention between IA, PS,
// and Scratchpad while eliminating any standalone Scratchpad SRAM array.
module ia_ps_channel_ram #(
    parameter bit p_shared_write_stage = 1'b0,
    parameter bit p_ia_nonempty_writes = 1'b0,
    parameter bit p_paired_ia_ports = 1'b0,
    parameter bit p_allow_inactive_return_updates = 1'b0,
    parameter bit p_merged_ps_wr_mux = 1'b0,
    parameter int p_bank_bytes = 8192,
    parameter int p_total_bytes = 65536,
    parameter int p_addr_width = $clog2(p_total_bytes/16),
    parameter int p_bank_count_width = $clog2(p_total_bytes/p_bank_bytes+1)
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,
    input wire i_access_enable /* 允许当前计算通路访问共享存储 */,
    input wire i_cfg_valid /* 接收本次共享存储空间分配配置 */,
    input wire [p_bank_count_width-1:0] i_cfg_ia_banks /* 分配给输入数据的物理共享存储块数 */,
    input wire [p_bank_count_width-1:0] i_cfg_scratch_banks = '0 /* 分配给跨层 Scratchpad 的顶部物理存储块数 */,
    output wire o_capacity_fault /* 存储分配或访问发生越界及端口冲突 */,
    input wire [1:0] i_ia_read_en /* 两个输入数据通道的读使能 */,
    input wire [1:0] i_ia_write_en /* 两个输入数据通道的写使能 */,
    input wire [p_addr_width-1:0] i_ia_read_addr [2] /* 两个输入数据通道的存储字读取地址 */,
    input wire [p_addr_width-1:0] i_ia_write_addr [2] /* 两个输入数据通道的存储字写入地址 */,
    output wire [127:0] o_ia_read_data [2] /* 两个输入数据通道同步返回的各128 位数据 */,
    input wire [127:0] i_ia_write_data [2] /* 两个输入数据通道的各128 位写数据 */,
    input wire [127:0] i_ia_shared_write_data /* 预先选择的共享物理存储块写数据 */,
    input wire [15:0] i_ia_write_mask [2] /* 两个输入数据通道的逐字节写使能 */,
    input wire [3:0] i_ps_read_en /* 四个部分和存储通道的读使能 */,
    input wire [3:0] i_ps_write_en /* 四个部分和存储通道的写使能 */,
    input wire [p_addr_width-1:0] i_ps_read_addr [4] /* 四个部分和通道的存储字读取地址 */,
    input wire [p_addr_width-1:0] i_ps_write_addr [4] /* 四个部分和通道的存储字写入地址 */,
    output wire [127:0] o_ps_read_data [4] /* 四个部分和通道同步返回的各128 位数据 */,
    input wire [127:0] i_ps_write_data [4] /* 四个部分和通道的各128 位写数据 */,
    input wire i_sp_rd_en = 1'b0 /* 跨层 Scratchpad 128 位同步读使能 */,
    input wire [p_addr_width-1:0] i_sp_rd_addr = '0 /* 跨层 Scratchpad 128 位字读地址 */,
    output wire [127:0] o_sp_rd_data /* 跨层 Scratchpad 同步返回的 128 位读数据 */,
    input wire i_sp_wr_en = 1'b0 /* 跨层 Scratchpad 128 位写使能 */,
    input wire [p_addr_width-1:0] i_sp_wr_addr = '0 /* 跨层 Scratchpad 128 位字写地址 */,
    input wire [127:0] i_sp_wr_data = 128'd0 /* 跨层 Scratchpad 128 位写数据 */,
    input wire [15:0] i_sp_wr_mask = 16'd0 /* 跨层 Scratchpad 16 位逐字节写掩码 */,
    output wire o_sp_wr_stall /* Scratchpad 写通道与 PS 写通道冲突时的 1-bit 写反压信号 */,
    input wire [511:0] i_ps_wr_src0 = 512'd0 /* 合并 4:1 写通道源 0 (vector) */,
    input wire [511:0] i_ps_wr_src1 = 512'd0 /* 合并 4:1 写通道源 1 (matrix) */,
    input wire [511:0] i_ps_wr_src2 = 512'd0 /* 合并 4:1 写通道源 2 (out_ring) */,
    input wire [1:0]   i_ps_wr_src_sel = 2'd0 /* 合并 4:1 写通道 PS 源选择 */
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic o_capacity_fault_int;
    assign o_capacity_fault = o_capacity_fault_int;

    //! 0. 存储尺寸与配置
    //! -------------------

    localparam int p_banks = p_total_bytes / p_bank_bytes;
    localparam int p_bank_bits = (p_banks <= 1) ? 1 : $clog2(p_banks);
    localparam int p_rows = p_bank_bytes / 16;
    localparam int p_row_bits = $clog2(p_rows);
    localparam int p_max_ia_banks = p_banks >= 8 ? 4 : 2;
    localparam int p_ia_bank_bits = $clog2(p_max_ia_banks);
    localparam int p_chunk_rows = p_rows / 4;
    localparam int p_chunk_bits = $clog2(p_chunk_rows);
    localparam int p_high_bits = p_addr_width - p_chunk_bits;
    localparam int p_sp_bank_bits = (p_addr_width > p_row_bits) ? (p_addr_width - p_row_bits) : 1;
    localparam int p_idx2 = (p_banks > 2) ? 2 : 0;
    localparam int p_idx4 = (p_banks > 4) ? 4 : 0;

    logic configured_q;
    logic ia_layout_1_q;
    logic ia_layout_2_q;
    logic ia_layout_4_q;
    logic [p_bank_count_width-1:0] ia_layout_banks;
    logic valid_configuration, access_enabled, memory_access_enabled;
    logic [1:0] ia_read_range, ia_write_range;
    logic [3:0] ps_read_range, ps_write_range;
    logic [3:0] ps_address_equal;
    logic [1:0] ia_request_fault;
    logic ia_pair_coll_any;
    logic ia_non_coll_fault;
    logic [3:0] ps_read_fault_ready, ps_write_fault;
    logic ps_write_fault_any;
    logic capacity_next;

    // 保留参数引用避免综合/lint告警
    wire unused_allow_inactive = p_allow_inactive_return_updates;

    // 物理块是否为 Scratchpad 掩码（寄存一拍切断 npu_axil_reg_if -> ia_ps_channel_ram -> npu_local_sram_router 跨核路径）
    logic [p_banks-1:0] bank_is_scratch_c;
    logic [p_banks-1:0] bank_is_scratch;
    assign bank_is_scratch_c[0] = 1'b0;
    for (genvar sb = 1; sb < p_banks; sb++) begin : g_scratch_mask
        assign bank_is_scratch_c[sb] = (p_bank_count_width'(p_banks - 1 - sb) < i_cfg_scratch_banks);
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) bank_is_scratch <= '0;
        else        bank_is_scratch <= bank_is_scratch_c;
    end

    wire cfg_ia_1 = (i_cfg_ia_banks == p_bank_count_width'(1));
    wire cfg_ia_2 = (p_max_ia_banks >= 2) && (i_cfg_ia_banks == p_bank_count_width'(2));
    wire cfg_ia_4 = (p_max_ia_banks >= 4) && (i_cfg_ia_banks == p_bank_count_width'(4));

    assign valid_configuration =
        (cfg_ia_1 && (p_banks > 1) && !bank_is_scratch[1]) ||
        (cfg_ia_2 && (p_banks > 2) && !bank_is_scratch[p_idx2]) ||
        (cfg_ia_4 && (p_banks > 4) && !bank_is_scratch[p_idx4]);
    assign access_enabled = configured_q && !o_capacity_fault_int && !i_cfg_valid;
    assign memory_access_enabled = access_enabled && i_access_enable;

    // 在 i_cfg_valid 时预译码并寄存 PS 相对块有效掩码 ps_rel_valid_q（0 周期额外延迟，切断 i_cfg_scratch_banks -> capacity_next 组合链）。
    logic [p_banks-1:0] ps_rel_valid_next;
    logic [p_banks-1:0] ps_rel_valid_q;
    assign ps_rel_valid_next[p_banks-1] = 1'b0;
    for (genvar rel = 0; rel < p_banks - 1; rel++) begin : g_ps_rel_valid
        localparam int p_b1 = rel + 1;
        localparam int p_b2 = (rel + 2 < p_banks) ? (rel + 2) : 0;
        localparam int p_b4 = (rel + 4 < p_banks) ? (rel + 4) : 0;
        assign ps_rel_valid_next[rel] =
            (cfg_ia_4 && (rel + 4 < p_banks) && !bank_is_scratch[p_b4]) ||
            (cfg_ia_2 && (rel + 2 < p_banks) && !bank_is_scratch[p_b2]) ||
            (cfg_ia_1 && !bank_is_scratch[p_b1]);
    end

    // Scratchpad 地址拆解（顶向下映射：rel_bank 0 -> 物理块 p_banks-1）
    wire [p_sp_bank_bits-1:0] sp_rd_rel_bank = i_sp_rd_addr[p_addr_width-1:p_row_bits];
    wire [1:0]                sp_rd_chunk    = i_sp_rd_addr[p_row_bits-1:p_chunk_bits];
    wire [p_chunk_bits-1:0]   sp_rd_row      = i_sp_rd_addr[p_chunk_bits-1:0];
    wire [p_sp_bank_bits-1:0] sp_wr_rel_bank = i_sp_wr_addr[p_addr_width-1:p_row_bits];
    wire [1:0]                sp_wr_chunk    = i_sp_wr_addr[p_row_bits-1:p_chunk_bits];
    wire [p_chunk_bits-1:0]   sp_wr_row      = i_sp_wr_addr[p_chunk_bits-1:0];

    for (genvar channel = 0; channel < 4; channel++) begin : g_prepared_ps_fault
        assign ps_read_fault_ready[channel] = !access_enabled || !ps_read_range[channel] ||
            (i_ps_write_en[channel] && ps_address_equal[channel]);
        assign ps_write_fault[channel] =
            i_ps_write_en[channel] && (!access_enabled || !ps_write_range[channel]);
    end
    assign ps_write_fault_any = |ps_write_fault;

    // 单级 LUT3 归并配置/历史故障，再以单级 LUT5 直接合并 3 路故障源（省去一层中间 OR）。
    wire cfg_base_fault =
        (!i_cfg_valid && o_capacity_fault_int) || (i_cfg_valid && !valid_configuration);
    wire prepared_fault_fast =
        cfg_base_fault || (i_access_enable && (ia_pair_coll_any || ia_non_coll_fault || ps_write_fault_any));
    wire [1:0] ps_read_group_fault = {
        i_access_enable && ((i_ps_read_en[2] && ps_read_fault_ready[2]) || (i_ps_read_en[3] && ps_read_fault_ready[3])),
        i_access_enable && ((i_ps_read_en[0] && ps_read_fault_ready[0]) || (i_ps_read_en[1] && ps_read_fault_ready[1]))
    };
    assign capacity_next = prepared_fault_fast || (|ps_read_group_fault);

    for (genvar port_index = 0; port_index < 2; port_index++) begin : g_ia_request_fault
        ps_channel_request_fault u_request_fault (
            .i_read_request(i_ia_read_en[port_index]), .i_write_request(i_ia_write_en[port_index]),
            .i_read_valid(ia_read_range[port_index]), .i_write_valid(ia_write_range[port_index]),
            .i_address_equal(1'b0), .i_access_enabled(access_enabled),
            .o_request_fault(ia_request_fault[port_index])
        );
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            configured_q <= 1'b0;
            o_capacity_fault_int <= 1'b0;
        end else begin
            if (i_cfg_valid) begin
                configured_q <= valid_configuration;
            end
            o_capacity_fault_int <= capacity_next;
        end
    end

    // 独热寄存 IA 布局模式与预译码 PS 有效掩码，避免多比特比较进入各物理块使能与故障路径。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ia_layout_1_q  <= 1'b1;
            ia_layout_2_q  <= 1'b0;
            ia_layout_4_q  <= 1'b0;
            ps_rel_valid_q <= '0;
        end else if (i_cfg_valid && valid_configuration) begin
            ia_layout_1_q  <= cfg_ia_1;
            ia_layout_2_q  <= cfg_ia_2;
            ia_layout_4_q  <= cfg_ia_4;
            ps_rel_valid_q <= ps_rel_valid_next;
        end
    end

    assign ia_layout_banks = ia_layout_4_q ? p_bank_count_width'(4) :
        (ia_layout_2_q ? p_bank_count_width'(2) : p_bank_count_width'(1));

    //! 1. IA 地址与同块请求仲裁
    //! --------------------------

    logic [p_ia_bank_bits-1:0] ia_read_bank [2], ia_write_bank [2];
    logic [p_ia_bank_bits-1:0] ia_return_bank_q [2];
    logic [p_row_bits-1:0] ia_read_row [2], ia_write_row [2];
    logic [1:0] ia_rd_chunk_p [2], ia_wr_chunk_p [2];
    logic [p_max_ia_banks-1:0] ia_bank_read_en, ia_bank_write_en;
    logic [p_max_ia_banks-1:0] ia_bank_read_eligible;
    logic [p_max_ia_banks-1:0] ia_bank_write_eligible;
    logic [1:0] ia_route_rd_req [p_max_ia_banks], ia_route_wr_req [p_max_ia_banks];
    logic [p_max_ia_banks-1:0] ia_route_coll_p0, ia_route_coll_p1;
    logic [p_row_bits-1:0] ia_bank_read_addr [p_max_ia_banks];
    logic [p_row_bits-1:0] ia_bank_write_addr [p_max_ia_banks];
    logic [127:0] ia_bank_write_data [p_max_ia_banks], ia_bank_read_data [p_max_ia_banks];
    logic [15:0] ia_bank_write_mask [p_max_ia_banks];
    logic [3:0] ia_row_address_equal;
    logic [1:0] ia_wr_nonempty;
    logic [3:0] ia_pair_addr_coll;
    logic [127:0] bank0_sub_rd_data [2];

    for (genvar port_index = 0; port_index < 2; port_index++) begin : g_ia_address
        wire rd_hi0_zero = (i_ia_read_addr[port_index][p_addr_width-1:p_row_bits] == '0);
        wire rd_hi1_zero = (p_addr_width <= p_row_bits + 1) ? 1'b1 :
            (i_ia_read_addr[port_index][p_addr_width-1:((p_addr_width > p_row_bits + 1) ? (p_row_bits + 1) : p_row_bits)] == '0);
        wire rd_hi2_zero = (p_addr_width <= p_row_bits + 2) ? 1'b1 :
            (i_ia_read_addr[port_index][p_addr_width-1:((p_addr_width > p_row_bits + 2) ? (p_row_bits + 2) : p_row_bits)] == '0);
        wire wr_hi0_zero = (i_ia_write_addr[port_index][p_addr_width-1:p_row_bits] == '0);
        wire wr_hi1_zero = (p_addr_width <= p_row_bits + 1) ? 1'b1 :
            (i_ia_write_addr[port_index][p_addr_width-1:((p_addr_width > p_row_bits + 1) ? (p_row_bits + 1) : p_row_bits)] == '0);
        wire wr_hi2_zero = (p_addr_width <= p_row_bits + 2) ? 1'b1 :
            (i_ia_write_addr[port_index][p_addr_width-1:((p_addr_width > p_row_bits + 2) ? (p_row_bits + 2) : p_row_bits)] == '0);

        wire [p_addr_width-1:0] rd_shift1 = i_ia_read_addr[port_index] >> 1;
        wire [p_addr_width-1:0] rd_shift2 = i_ia_read_addr[port_index] >> 2;
        wire [p_addr_width-1:0] wr_shift1 = i_ia_write_addr[port_index] >> 1;
        wire [p_addr_width-1:0] wr_shift2 = i_ia_write_addr[port_index] >> 2;

        assign ia_read_bank[port_index] = ia_layout_4_q ? p_ia_bank_bits'(i_ia_read_addr[port_index][1:0]) :
            (ia_layout_2_q ? p_ia_bank_bits'(i_ia_read_addr[port_index][0]) : '0);
        assign ia_write_bank[port_index] = ia_layout_4_q ? p_ia_bank_bits'(i_ia_write_addr[port_index][1:0]) :
            (ia_layout_2_q ? p_ia_bank_bits'(i_ia_write_addr[port_index][0]) : '0);
        assign ia_read_row[port_index] = ia_layout_4_q ? rd_shift2[p_row_bits-1:0] :
            (ia_layout_2_q ? rd_shift1[p_row_bits-1:0] : i_ia_read_addr[port_index][p_row_bits-1:0]);
        assign ia_write_row[port_index] = ia_layout_4_q ? wr_shift2[p_row_bits-1:0] :
            (ia_layout_2_q ? wr_shift1[p_row_bits-1:0] : i_ia_write_addr[port_index][p_row_bits-1:0]);
        assign ia_rd_chunk_p[port_index] = ia_layout_4_q ?
            rd_shift2[p_row_bits-1:p_chunk_bits] : rd_shift1[p_row_bits-1:p_chunk_bits];
        assign ia_wr_chunk_p[port_index] = ia_layout_4_q ?
            wr_shift2[p_row_bits-1:p_chunk_bits] : wr_shift1[p_row_bits-1:p_chunk_bits];

        assign ia_read_range[port_index] = ia_layout_4_q ? rd_hi2_zero :
            (ia_layout_2_q ? rd_hi1_zero : rd_hi0_zero);
        assign ia_write_range[port_index] = ia_layout_4_q ? wr_hi2_zero :
            (ia_layout_2_q ? wr_hi1_zero : wr_hi0_zero);

        if (p_ia_nonempty_writes) begin : g_ia_wr_nonempty_const
            assign ia_wr_nonempty[port_index] = 1'b1;
        end else begin : g_ia_wr_nonempty_mask
            assign ia_wr_nonempty[port_index] = |i_ia_write_mask[port_index];
        end

        logic ia_return_sub_q;
        logic ia_return_use_split_q;
        if (p_paired_ia_ports && p_max_ia_banks == 2 && port_index == 1) begin : g_paired_return
            // 配对端口 1 恒访问奇数地址（分体模式固定 sub=1，双块模式固定 bank=1），仅需单级 2:1 多路选择。
            assign o_ia_read_data[port_index] = (p_bank_bytes >= 8192 && ia_return_use_split_q) ?
                bank0_sub_rd_data[1] : ia_bank_read_data[1];
        end else if (p_max_ia_banks == 2 && p_bank_bytes >= 8192) begin : g_two_bank_split_return
            // 合并分体/非分体 Bank 0 返回选择，单级 3:1 LUT5 直接选出 bank0_sub_rd_data[sub] 或 ia_bank_read_data[1]。
            assign o_ia_read_data[port_index] = ia_return_bank_q[port_index][0] ?
                ia_bank_read_data[1] : bank0_sub_rd_data[ia_return_sub_q];
        end else if (p_max_ia_banks == 2) begin : g_two_bank_return
            assign o_ia_read_data[port_index] =
                ia_return_bank_q[port_index][0] ? ia_bank_read_data[1] : ia_bank_read_data[0];
        end else begin : g_general_return
            assign o_ia_read_data[port_index] = (p_bank_bytes >= 8192 && ia_return_use_split_q) ?
                bank0_sub_rd_data[ia_return_sub_q] : ia_bank_read_data[ia_return_bank_q[port_index]];
        end
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                ia_return_bank_q[port_index] <= '0;
                ia_return_sub_q <= 1'b0;
                ia_return_use_split_q <= 1'b0;
            end else if (memory_access_enabled && i_ia_read_en[port_index]) begin
                ia_return_bank_q[port_index] <= ia_read_bank[port_index];
                ia_return_sub_q <= ia_layout_1_q ? i_ia_read_addr[port_index][0] : ia_read_row[port_index][0];
                ia_return_use_split_q <= (p_bank_bytes >= 8192) && ia_layout_1_q;
            end
        end
    end

    // 同块合法访问下，(ia_read_row == ia_write_row) 等价于原始输入全地址相等；
    // 每级严格 <= 6 输入（单级 LUT6）：
    //   ia_addr_eq_chunk (d=1) -> ia_row_address_equal (d=2) -> ia_pair_addr_coll (d=3) -> ia_pair_coll_any (d=4)
    localparam int p_ia_eq_chunks = (p_addr_width + 2) / 3;
    for (genvar read_port = 0; read_port < 2; read_port++) begin : g_ia_row_compare
        for (genvar write_port = 0; write_port < 2; write_port++) begin : g_write
            logic [p_ia_eq_chunks-1:0] ia_addr_eq_chunk;
            for (genvar eq_idx = 0; eq_idx < p_ia_eq_chunks; eq_idx++) begin : g_chunk
                localparam int p_lo = eq_idx * 3;
                localparam int p_hi = ((p_lo + 3) > p_addr_width) ? p_addr_width : (p_lo + 3);
                assign ia_addr_eq_chunk[eq_idx] =
                    (i_ia_read_addr[read_port][p_hi-1:p_lo] == i_ia_write_addr[write_port][p_hi-1:p_lo]);
            end
            assign ia_row_address_equal[2*read_port + write_port] = &ia_addr_eq_chunk;
            assign ia_pair_addr_coll[2*read_port + write_port] =
                i_ia_read_en[read_port] && i_ia_write_en[write_port] &&
                ia_read_range[read_port] && ia_row_address_equal[2*read_port + write_port];
        end
    end
    assign ia_pair_coll_any =
        ((ia_pair_addr_coll[0] || ia_pair_addr_coll[2]) && ia_wr_nonempty[0]) ||
        ((ia_pair_addr_coll[1] || ia_pair_addr_coll[3]) && ia_wr_nonempty[1]);

    // 全局 IA 非碰撞故障归并（单级 LUT4）
    wire ia_rd_same_slot = ia_layout_4_q ?
        (i_ia_read_addr[0][1:0] == i_ia_read_addr[1][1:0]) :
        ((ia_layout_2_q || (p_bank_bytes >= 8192)) ? (i_ia_read_addr[0][0] == i_ia_read_addr[1][0]) : 1'b1);
    wire ia_wr_same_slot = ia_layout_4_q ?
        (i_ia_write_addr[0][1:0] == i_ia_write_addr[1][1:0]) :
        ((ia_layout_2_q || (p_bank_bytes >= 8192)) ? (i_ia_write_addr[0][0] == i_ia_write_addr[1][0]) : 1'b1);
    wire ia_same_slot_rd_conflict =
        i_ia_read_en[0] && i_ia_read_en[1] && ia_read_range[0] && ia_read_range[1] && ia_rd_same_slot;
    wire ia_same_slot_wr_conflict =
        i_ia_write_en[0] && i_ia_write_en[1] && ia_write_range[0] && ia_write_range[1] && ia_wr_same_slot;
    assign ia_non_coll_fault =
        ia_request_fault[0] || ia_request_fault[1] || ia_same_slot_rd_conflict || ia_same_slot_wr_conflict;

    for (genvar bank = 0; bank < p_max_ia_banks; bank++) begin : g_ia_route
        logic [1:0] read_request, write_request;
        logic read_port_one, write_port_one;
        logic coll_p0, coll_p1;
        for (genvar port_index = 0; port_index < 2; port_index++) begin : g_request
            assign read_request[port_index] = i_ia_read_en[port_index] &&
                ia_read_range[port_index] && ia_read_bank[port_index] == p_ia_bank_bits'(bank);
            assign write_request[port_index] = i_ia_write_en[port_index] &&
                ia_write_range[port_index] && ia_write_bank[port_index] == p_ia_bank_bits'(bank);
        end
        if (p_paired_ia_ports && p_max_ia_banks == 2 && bank == 0) begin : g_paired_bank0_route
            assign read_port_one = 1'b0;
            assign write_port_one = 1'b0;
            assign ia_bank_read_addr[bank] = ia_read_row[0];
            assign ia_bank_write_addr[bank] = ia_write_row[0];
            assign ia_bank_write_data[bank] = i_ia_write_data[0];
            assign ia_bank_write_mask[bank] = i_ia_write_mask[0];
        end else begin : g_general_bank_route
            assign read_port_one = read_request[1] && !read_request[0];
            assign write_port_one = write_request[1] && !write_request[0];
            assign ia_bank_read_addr[bank] = read_port_one ? ia_read_row[1] : ia_read_row[0];
            assign ia_bank_write_addr[bank] = write_port_one ? ia_write_row[1] : ia_write_row[0];
            assign ia_bank_write_data[bank] = write_port_one ? i_ia_write_data[1] : i_ia_write_data[0];
            assign ia_bank_write_mask[bank] = write_port_one ? i_ia_write_mask[1] : i_ia_write_mask[0];
        end
        assign coll_p0 = read_request[0] && (ia_pair_addr_coll[0] || (ia_pair_addr_coll[1] && !write_request[0]));
        assign coll_p1 = read_request[1] && !read_request[0] && (ia_pair_addr_coll[2] || (ia_pair_addr_coll[3] && !write_request[0]));
        assign ia_route_rd_req[bank]  = read_request;
        assign ia_route_wr_req[bank]  = write_request;
        assign ia_route_coll_p0[bank] = coll_p0;
        assign ia_route_coll_p1[bank] = coll_p1;
        assign ia_bank_read_eligible[bank] = |read_request;
        assign ia_bank_write_eligible[bank] = (|write_request) && !coll_p0 && !coll_p1;
        assign ia_bank_read_en[bank] = memory_access_enabled && ia_bank_read_eligible[bank];
        assign ia_bank_write_en[bank] = memory_access_enabled && ia_bank_write_eligible[bank];
    end

    //! 2. 固定部分和通道地址（覆盖全部物理块 1 .. p_banks-1）
    //! ------------------------------------------------------

    logic [3:0] ps_read_fire;
    logic [p_banks-1:0] ps_read_selection_eligible [4];
    logic [p_banks-1:0] ps_write_selection_eligible [4];
    logic [p_banks-1:0] ps_read_bank_match [4];
    logic [p_banks-1:0] ps_write_bank_match [4];
    logic [p_banks-1:0] ps_write_access_eligible [4];
    localparam int p_ps_banks       = (p_banks > 1) ? (p_banks - 1) : 1;
    localparam int p_ps_bank_bits   = (p_ps_banks <= 1) ? 1 : $clog2(p_ps_banks);
    localparam int p_ps_ret_entries = (1 << p_ps_bank_bits);
    localparam int p_ps_ret_slices  = 4;
    localparam int p_ps_slice_bits  = 128 / p_ps_ret_slices;
    logic [127:0] ps_segment_read_data [4][p_ps_banks];

    for (genvar channel = 0; channel < 4; channel++) begin : g_ps_address
        wire [p_high_bits-1:0] ps_rd_hi = i_ps_read_addr[channel][p_addr_width-1:p_chunk_bits];
        wire [p_high_bits-1:0] ps_wr_hi = i_ps_write_addr[channel][p_addr_width-1:p_chunk_bits];

        logic [p_banks-2:0] ps_rd_hi_eq;
        logic [p_banks-2:0] ps_wr_hi_eq;
        for (genvar rel = 0; rel < p_banks - 1; rel++) begin : g_ps_hi_dec
            assign ps_rd_hi_eq[rel] = (ps_rd_hi == p_high_bits'(rel));
            assign ps_wr_hi_eq[rel] = (ps_wr_hi == p_high_bits'(rel));
        end

        // 2 级 LUT6 查表已寄存的 ps_rel_valid_q（0 CARRY4，每级 <= 6 输入）。
        wire ps_rd_hi_in_window = (p_high_bits <= p_bank_bits) ? 1'b1 :
            (ps_rd_hi[p_high_bits-1:((p_high_bits > p_bank_bits) ? p_bank_bits : 0)] == '0);
        wire ps_wr_hi_in_window = (p_high_bits <= p_bank_bits) ? 1'b1 :
            (ps_wr_hi[p_high_bits-1:((p_high_bits > p_bank_bits) ? p_bank_bits : 0)] == '0);
        if (p_banks == 8) begin : g_ps_range_8
            wire ps_rd_v_lo = ps_rel_valid_q[ps_rd_hi[1:0]];
            wire ps_rd_v_hi = ps_rel_valid_q[{1'b1, ps_rd_hi[1:0]}];
            wire ps_wr_v_lo = ps_rel_valid_q[ps_wr_hi[1:0]];
            wire ps_wr_v_hi = ps_rel_valid_q[{1'b1, ps_wr_hi[1:0]}];
            assign ps_read_range[channel]  = ps_rd_hi_in_window && (ps_rd_hi[2] ? ps_rd_v_hi : ps_rd_v_lo);
            assign ps_write_range[channel] = ps_wr_hi_in_window && (ps_wr_hi[2] ? ps_wr_v_hi : ps_wr_v_lo);
        end else begin : g_ps_range_gen
            assign ps_read_range[channel]  = ps_rd_hi_in_window && ps_rel_valid_q[ps_rd_hi[p_bank_bits-1:0]];
            assign ps_write_range[channel] = ps_wr_hi_in_window && ps_rel_valid_q[ps_wr_hi[p_bank_bits-1:0]];
        end

        // 3 位分段并行比较后合并（每段 LUT6，汇总 LUT4，0 CARRY4）。
        localparam int p_eq_chunks = (p_addr_width + 2) / 3;
        logic [p_eq_chunks-1:0] ps_addr_eq_chunk;
        for (genvar eq_idx = 0; eq_idx < p_eq_chunks; eq_idx++) begin : g_ps_addr_eq_chunk
            localparam int p_lo = eq_idx * 3;
            localparam int p_hi = ((p_lo + 3) > p_addr_width) ? p_addr_width : (p_lo + 3);
            assign ps_addr_eq_chunk[eq_idx] =
                (i_ps_read_addr[channel][p_hi-1:p_lo] == i_ps_write_addr[channel][p_hi-1:p_lo]);
        end
        assign ps_address_equal[channel] = &ps_addr_eq_chunk;

        // Bank 0 恒属于 IA，不参与 PS 映射
        assign ps_read_bank_match[channel][0]          = 1'b0;
        assign ps_write_bank_match[channel][0]         = 1'b0;
        assign ps_read_selection_eligible[channel][0]  = 1'b0;
        assign ps_write_selection_eligible[channel][0] = 1'b0;
        assign ps_write_access_eligible[channel][0]    = 1'b0;

        for (genvar bank = 1; bank < p_banks; bank++) begin : g_ps_bank_match
            localparam int p_rel2 = (bank >= 2) ? (bank - 2) : 0;
            localparam int p_rel4 = (bank >= 4) ? (bank - 4) : 0;
            assign ps_read_bank_match[channel][bank] = !bank_is_scratch[bank] && (
                (ia_layout_1_q && ps_rd_hi_eq[bank - 1]) ||
                ((bank >= 2) && ia_layout_2_q && ps_rd_hi_eq[p_rel2]) ||
                ((bank >= 4) && ia_layout_4_q && ps_rd_hi_eq[p_rel4])
            );
            assign ps_write_bank_match[channel][bank] = !bank_is_scratch[bank] && (
                (ia_layout_1_q && ps_wr_hi_eq[bank - 1]) ||
                ((bank >= 2) && ia_layout_2_q && ps_wr_hi_eq[p_rel2]) ||
                ((bank >= 4) && ia_layout_4_q && ps_wr_hi_eq[p_rel4])
            );
            assign ps_read_selection_eligible[channel][bank] =
                i_ps_read_en[channel] && ps_read_bank_match[channel][bank];
            ps_channel_write_enable u_write_enable (
                .i_write_request(i_ps_write_en[channel]), .i_read_request(i_ps_read_en[channel]),
                .i_read_valid(1'b1), .i_address_equal(ps_address_equal[channel]),
                .i_destination_valid(ps_write_bank_match[channel][bank]), .i_access_enabled(access_enabled),
                .o_selection_eligible(ps_write_selection_eligible[channel][bank]),
                .o_access_eligible(ps_write_access_eligible[channel][bank])
            );
        end

        ps_channel_read_enable u_read_fire (
            .i_read_request(i_ps_read_en[channel]), .i_address_valid(ps_read_range[channel]),
            .i_bank_match(1'b1), .i_access_enabled(access_enabled),
            .i_path_enable(i_access_enable), .o_enable(ps_read_fire[channel])
        );

        // 将 PS 物理块 1..p_banks-1 重编码为 0..p_banks-2（bank-1 = ps_rd_hi + ia_layout_banks - 1），
        // 并将返回选择寄存器复制为 4 个 32-bit 分片以降低扇出与布线延迟。
        logic [p_ps_bank_bits-1:0] ps_rd_bank_m1_next;
        if (p_ps_bank_bits == 3) begin : g_ps_ret_3b
            wire [2:0] b_m1_p0 = ps_rd_hi[2:0];
            wire [2:0] b_m1_p1 = {ps_rd_hi[2] ^ (ps_rd_hi[1] & ps_rd_hi[0]), ps_rd_hi[1] ^ ps_rd_hi[0], ~ps_rd_hi[0]};
            wire [2:0] b_m1_p3 = ps_rd_hi[2:0] + 3'd3;
            assign ps_rd_bank_m1_next = ia_layout_4_q ? b_m1_p3 : (ia_layout_2_q ? b_m1_p1 : b_m1_p0);
        end else begin : g_ps_ret_gen
            assign ps_rd_bank_m1_next =
                ia_layout_4_q ? (ps_rd_hi[p_ps_bank_bits-1:0] + p_ps_bank_bits'(3)) :
                (ia_layout_2_q ? (ps_rd_hi[p_ps_bank_bits-1:0] + p_ps_bank_bits'(1)) :
                                 ps_rd_hi[p_ps_bank_bits-1:0]);
        end

        for (genvar sl = 0; sl < p_ps_ret_slices; sl++) begin : g_ps_rd_return
            logic [p_ps_bank_bits-1:0] ps_return_select_slice_q;
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    ps_return_select_slice_q <= '0;
                end else if (ps_read_fire[channel]) begin
                    ps_return_select_slice_q <= ps_rd_bank_m1_next;
                end
            end

            logic [p_ps_slice_bits-1:0] ps_bank_slice_rd [p_ps_ret_entries];
            for (genvar pb = 0; pb < p_ps_ret_entries; pb++) begin : g_ps_ret_entry
                localparam int p_ps_alias = (pb < p_ps_banks) ? pb :
                    ((pb >= (p_ps_ret_entries / 2) && (pb - (p_ps_ret_entries / 2)) < p_ps_banks) ?
                        (pb - (p_ps_ret_entries / 2)) : (p_ps_banks - 1));
                assign ps_bank_slice_rd[pb] =
                    ps_segment_read_data[channel][p_ps_alias][sl*p_ps_slice_bits +: p_ps_slice_bits];
            end
            assign o_ps_read_data[channel][sl*p_ps_slice_bits +: p_ps_slice_bits] =
                ps_bank_slice_rd[ps_return_select_slice_q];
        end
    end

    //! 3. IA 专用存储块（物理块 0）
    //! -----------------------------

    logic ia_ram_i_wr_en, ia_ram_i_rd_en;
    logic [p_row_bits-1:0] ia_ram_i_wr_addr, ia_ram_i_rd_addr;
    logic [127:0] ia_ram_i_wr_data, ia_ram_o_rd_data;
    logic [15:0] ia_ram_i_wr_mask;
    assign ia_ram_i_wr_en = ia_bank_write_en[0];
    assign ia_ram_i_rd_en = ia_bank_read_en[0];
    if (p_bank_bytes >= 8192) begin : g_bank0_split
        localparam int p_half_rows = p_rows / 2;
        localparam int p_half_bits = p_row_bits - 1;
        wire split_mode = ia_layout_1_q;
        if (p_max_ia_banks > 2) begin : g_bank0_non_split_mux
            logic bank0_non_split_sub_q;
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) bank0_non_split_sub_q <= 1'b0;
                else if (ia_ram_i_rd_en) bank0_non_split_sub_q <= ia_bank_read_addr[0][0];
            end
            assign ia_bank_read_data[0] = bank0_sub_rd_data[bank0_non_split_sub_q];
        end else begin : g_bank0_direct_sub
            assign ia_bank_read_data[0] = 128'd0;
        end
        assign ia_ram_i_wr_addr = '0;
        assign ia_ram_i_rd_addr = '0;
        assign ia_ram_i_wr_data = '0;
        assign ia_ram_i_wr_mask = '0;
        assign ia_ram_o_rd_data = bank0_sub_rd_data[0];

        for (genvar sub = 0; sub < 2; sub++) begin : g_sub
            localparam bit p_sub_p0_only = p_paired_ia_ports && (p_max_ia_banks == 2) && (sub == 0);
            wire [1:0] s_rd_req = {
                p_sub_p0_only ? 1'b0 : (i_ia_read_en[1] && (i_ia_read_addr[1][p_addr_width-1:p_row_bits] == '0) && (i_ia_read_addr[1][0] == 1'(sub))),
                i_ia_read_en[0] && (i_ia_read_addr[0][p_addr_width-1:p_row_bits] == '0) && (i_ia_read_addr[0][0] == 1'(sub))
            };
            wire [1:0] s_wr_req = {
                p_sub_p0_only ? 1'b0 : (i_ia_write_en[1] && (i_ia_write_addr[1][p_addr_width-1:p_row_bits] == '0) && (i_ia_write_addr[1][0] == 1'(sub))),
                i_ia_write_en[0] && (i_ia_write_addr[0][p_addr_width-1:p_row_bits] == '0) && (i_ia_write_addr[0][0] == 1'(sub))
            };
            wire s_rd_p1 = p_sub_p0_only ? 1'b0 : (s_rd_req[1] && !s_rd_req[0]);
            wire s_wr_p1 = p_sub_p0_only ? 1'b0 : (s_wr_req[1] && !s_wr_req[0]);
            wire [p_half_bits-1:0] s_rd_addr = split_mode ?
                (s_rd_p1 ? i_ia_read_addr[1][p_row_bits-1:1] : i_ia_read_addr[0][p_row_bits-1:1]) :
                ia_bank_read_addr[0][p_row_bits-1:1];
            wire [p_half_bits-1:0] s_wr_addr = split_mode ?
                (s_wr_p1 ? i_ia_write_addr[1][p_row_bits-1:1] : i_ia_write_addr[0][p_row_bits-1:1]) :
                ia_bank_write_addr[0][p_row_bits-1:1];
            wire [127:0] s_wr_data = p_sub_p0_only ? i_ia_write_data[0] :
                (split_mode ? (s_wr_p1 ? i_ia_write_data[1] : i_ia_write_data[0]) : ia_bank_write_data[0]);
            wire [15:0] s_wr_mask = p_sub_p0_only ? i_ia_write_mask[0] :
                (split_mode ? (s_wr_p1 ? i_ia_write_mask[1] : i_ia_write_mask[0]) : ia_bank_write_mask[0]);
            wire bank0_sub_rd_en = ia_bank_read_en[0]  && (ia_bank_read_addr[0][0]  == 1'(sub));
            wire bank0_sub_wr_en = ia_bank_write_en[0] && (ia_bank_write_addr[0][0] == 1'(sub));
            wire s_coll_p0 =
                (i_ia_read_addr[0][0] == 1'(sub)) && (ia_pair_addr_coll[0] || (ia_pair_addr_coll[1] && !s_wr_req[0]));
            wire s_coll_p1 =
                (i_ia_read_addr[1][0] == 1'(sub)) && !s_rd_req[0] && (ia_pair_addr_coll[2] || (ia_pair_addr_coll[3] && !s_wr_req[0]));
            wire s_wr_en_split = memory_access_enabled && (|s_wr_req) && !s_coll_p0 && !s_coll_p1;
            wire s_rd_en = split_mode ? (memory_access_enabled && (|s_rd_req)) : bank0_sub_rd_en;
            wire s_wr_en = split_mode ? s_wr_en_split : bank0_sub_wr_en;

            regfile #(.p_data_width(128), .p_depth(p_half_rows), .p_addr_width(p_half_bits), .p_write_unit(8)) u_ia_sub_ram (
                .clk(clk), .i_wr_en(s_wr_en), .i_wr_addr(s_wr_addr),
                .i_wr_data(s_wr_data), .i_wr_mask(s_wr_mask),
                .i_rd_en(s_rd_en), .i_rd_addr(s_rd_addr), .o_rd_data(bank0_sub_rd_data[sub])
            );
        end
    end else begin : g_bank0_single
        assign bank0_sub_rd_data[0] = 128'd0;
        assign bank0_sub_rd_data[1] = 128'd0;
        assign ia_ram_i_wr_addr = ia_bank_write_addr[0];
        assign ia_ram_i_rd_addr = ia_bank_read_addr[0];
        assign ia_ram_i_wr_data = ia_bank_write_data[0];
        assign ia_ram_i_wr_mask = ia_bank_write_mask[0];
        assign ia_bank_read_data[0] = ia_ram_o_rd_data;
        regfile #(.p_data_width(128), .p_depth(p_rows), .p_addr_width(p_row_bits), .p_write_unit(8)) u_ia_ram (
            .clk(clk), .i_wr_en(ia_ram_i_wr_en), .i_wr_addr(ia_ram_i_wr_addr),
            .i_wr_data(ia_ram_i_wr_data), .i_wr_mask(ia_ram_i_wr_mask),
            .i_rd_en(ia_ram_i_rd_en), .i_rd_addr(ia_ram_i_rd_addr), .o_rd_data(ia_ram_o_rd_data)
        );
    end

    //! 4. 统一可分配存储块（物理块 1 .. p_banks-1，按块互斥服务 IA / PS / Scratchpad）
    //! --------------------------------------------------------------------------------

    // 2 组共享 PS/SP 写总线（低组 Banks 2..p_sp_split_bank-1，高组 Banks p_sp_split_bank..p_banks-1）：
    // Bank 1 直连 PS 写总线无 SP 复用；高/低组独立复用写数据/地址/掩码，跨组 PS/SP 并发写入零停顿。
    localparam int p_sp_split_bank = (p_banks > 5) ? ((p_banks + 2) / 2) : p_banks;
    logic [3:0]              ps_wr_grp [2];
    logic [127:0]            ps_wr_data_ch [4];
    logic [p_chunk_bits-1:0] grp_wr_addr [2][4];
    logic [127:0]            grp_wr_data [2][4];
    logic [15:0]             grp_wr_mask [2][4];

    wire sp_wr_in_grp1 = (p_banks > p_sp_split_bank) &&
                         (sp_wr_rel_bank < p_sp_bank_bits'(p_banks - p_sp_split_bank));
    assign o_sp_wr_stall = sp_wr_in_grp1 ? ps_wr_grp[1][sp_wr_chunk] : ps_wr_grp[0][sp_wr_chunk];

    for (genvar ch = 0; ch < 4; ch++) begin : g_shared_wr_bus
        if (p_banks > 2) begin : g_grp0_busy
            assign ps_wr_grp[0][ch] = |ps_write_selection_eligible[ch][p_sp_split_bank-1:2];
        end else begin : g_grp0_none
            assign ps_wr_grp[0][ch] = 1'b0;
        end
        if (p_banks > p_sp_split_bank) begin : g_grp1_busy
            assign ps_wr_grp[1][ch] = |ps_write_selection_eligible[ch][p_banks-1:p_sp_split_bank];
        end else begin : g_grp1_none
            assign ps_wr_grp[1][ch] = 1'b0;
        end

        if (p_merged_ps_wr_mux) begin : g_merged_wr_data_mux
            wire unused_legacy_ps_wr_data = ^i_ps_write_data[ch];
            always_comb begin
                case (i_ps_wr_src_sel)
                    2'b01:   ps_wr_data_ch[ch] = i_ps_wr_src2[ch*128 +: 128];
                    2'b10:   ps_wr_data_ch[ch] = i_ps_wr_src1[ch*128 +: 128];
                    2'b11:   ps_wr_data_ch[ch] = i_ps_wr_src0[ch*128 +: 128];
                    default: ps_wr_data_ch[ch] = i_ps_wr_src2[ch*128 +: 128];
                endcase
            end
        end else begin : g_legacy_wr_data_mux
            wire unused_merged_wr_ports = ^{i_ps_wr_src0[ch*128 +: 128], i_ps_wr_src1[ch*128 +: 128],
                                            i_ps_wr_src2[ch*128 +: 128], i_ps_wr_src_sel};
            assign ps_wr_data_ch[ch] = i_ps_write_data[ch];
        end

        for (genvar grp = 0; grp < 2; grp++) begin : g_grp_bus
            assign grp_wr_addr[grp][ch] = ps_wr_grp[grp][ch] ? i_ps_write_addr[ch][p_chunk_bits-1:0] : sp_wr_row;
            assign grp_wr_mask[grp][ch] = ps_wr_grp[grp][ch] ? 16'hffff : i_sp_wr_mask;
            assign grp_wr_data[grp][ch] = ps_wr_grp[grp][ch] ? ps_wr_data_ch[ch] : i_sp_wr_data;
        end
    end

    // Scratchpad 仅映射顶部最多 p_banks-2 块（Bank 0 恒归 IA，至少 1 块归 PS，Bank 1 恒非 Scratchpad）
    localparam int p_max_scratch_banks = (p_banks > 2) ? (p_banks - 2) : 0;
    localparam int p_sp_arr_banks      = (p_max_scratch_banks > 0) ? p_max_scratch_banks : 1;
    logic [127:0] sp_bank_chunk_rd_data [p_sp_arr_banks][4];

    for (genvar bank = 1; bank < p_banks; bank++) begin : g_unified_bank
        localparam int p_sp_rel_bank = p_banks - 1 - bank;
        localparam int p_wr_grp      = (bank >= p_sp_split_bank) ? 1 : 0;
        wire sp_bank_en = bank_is_scratch[bank];
        // 将块级 Scratchpad 地址命中提升出 4 通道循环
        wire sp_wr_bank_hit = (sp_wr_rel_bank == p_sp_bank_bits'(p_sp_rel_bank));
        wire sp_rd_bank_hit = (sp_rd_rel_bank == p_sp_bank_bits'(p_sp_rel_bank));

        if (bank < p_max_ia_banks) begin : g_ia_ps_sp_bank
            localparam bit p_bank_has_sp = (bank >= 2);
            logic ia_selected;
            logic [1:0] return_chunk_q;
            logic [127:0] chunk_read_data [4];
            wire bank_sp_en = p_bank_has_sp ? sp_bank_en : 1'b0;
            assign ia_selected = !bank_sp_en && ((bank == 1) ? !ia_layout_1_q : ia_layout_4_q);
            assign ia_bank_read_data[bank] = chunk_read_data[return_chunk_q];
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    return_chunk_q <= '0;
                end else if (ia_bank_read_en[bank]) begin
                    return_chunk_q <= ia_bank_read_addr[bank][p_row_bits-1:p_chunk_bits];
                end
            end
            // Bank 1 恒非 Scratchpad：4 通道共享单个 16-bit 写掩码（IA 模式用 ia_bank_write_mask[1]，PS 模式恒全 1）。
            wire [15:0] bank_no_sp_wr_mask = ia_selected ? ia_bank_write_mask[bank] : 16'hffff;
            for (genvar channel = 0; channel < 4; channel++) begin : g_channel
                logic ram_i_wr_en, ram_i_rd_en;
                logic ia_ch_wr_req, ia_ch_rd_req, ia_ch_wr_elig;
                logic ia_ps_wr_en, ia_ps_rd_en;
                logic sp_wr_addr_match, sp_rd_addr_match;
                logic [p_chunk_bits-1:0] ram_i_wr_addr, ram_i_rd_addr;
                logic [127:0] ram_i_wr_data, ram_o_rd_data;
                logic [15:0] ram_i_wr_mask;
                logic [127:0] ia_wr_data_sel;

                assign sp_wr_addr_match = sp_wr_bank_hit && (sp_wr_chunk == 2'(channel));
                assign sp_rd_addr_match = sp_rd_bank_hit && (sp_rd_chunk == 2'(channel));

                // 端口级 chunk 预匹配（各 1 级 LUT4），消除地址多路选择后的 MUXF8 链。
                wire wr_p0_ch_m = (ia_wr_chunk_p[0] == 2'(channel));
                wire wr_p1_ch_m = (ia_wr_chunk_p[1] == 2'(channel));
                wire rd_p0_ch_m = (ia_rd_chunk_p[0] == 2'(channel));
                wire rd_p1_ch_m = (ia_rd_chunk_p[1] == 2'(channel));

                assign ia_ch_wr_req = (ia_route_wr_req[bank][0] && wr_p0_ch_m) ||
                    (ia_route_wr_req[bank][1] && !ia_route_wr_req[bank][0] && wr_p1_ch_m);
                assign ia_ch_rd_req = (ia_route_rd_req[bank][0] && rd_p0_ch_m) ||
                    (ia_route_rd_req[bank][1] && !ia_route_rd_req[bank][0] && rd_p1_ch_m);
                assign ia_ch_wr_elig = ia_ch_wr_req && !ia_route_coll_p0[bank] && !ia_route_coll_p1[bank];

                assign ia_ps_wr_en = memory_access_enabled && (ia_ch_wr_elig || ps_write_selection_eligible[channel][bank]);
                assign ia_ps_rd_en = memory_access_enabled && (ia_ch_rd_req  || ps_read_selection_eligible[channel][bank]);

                if (p_shared_write_stage && p_max_ia_banks == 2) begin : g_shared_write_stage
                    assign ia_wr_data_sel = i_ia_shared_write_data;
                end else begin : g_general_write_stage
                    assign ia_wr_data_sel = ia_bank_write_data[bank];
                end

                if (p_bank_has_sp) begin : g_bank_with_sp
                    assign ram_i_wr_en = bank_sp_en ? (i_sp_wr_en && sp_wr_addr_match && !ps_wr_grp[p_wr_grp][channel]) : ia_ps_wr_en;
                    assign ram_i_rd_en = bank_sp_en ? (i_sp_rd_en && sp_rd_addr_match) : ia_ps_rd_en;
                    assign ram_i_wr_addr = ia_selected ? ia_bank_write_addr[bank][p_chunk_bits-1:0] : grp_wr_addr[p_wr_grp][channel];
                    assign ram_i_rd_addr = bank_sp_en ? sp_rd_row :
                        (ia_selected ? ia_bank_read_addr[bank][p_chunk_bits-1:0] :
                                       i_ps_read_addr[channel][p_chunk_bits-1:0]);
                    assign ram_i_wr_data = ia_selected ? ia_wr_data_sel : grp_wr_data[p_wr_grp][channel];
                    assign ram_i_wr_mask = ia_selected ? ia_bank_write_mask[bank] : grp_wr_mask[p_wr_grp][channel];
                end else begin : g_bank1_no_sp
                    assign ram_i_wr_en   = ia_ps_wr_en;
                    assign ram_i_rd_en   = ia_ps_rd_en;
                    assign ram_i_wr_addr = ia_selected ? ia_bank_write_addr[bank][p_chunk_bits-1:0] : i_ps_write_addr[channel][p_chunk_bits-1:0];
                    assign ram_i_rd_addr = ia_selected ? ia_bank_read_addr[bank][p_chunk_bits-1:0] : i_ps_read_addr[channel][p_chunk_bits-1:0];
                    assign ram_i_wr_data = ia_selected ? ia_wr_data_sel : ps_wr_data_ch[channel];
                    assign ram_i_wr_mask = bank_no_sp_wr_mask;
                end

                assign chunk_read_data[channel] = ram_o_rd_data;
                assign ps_segment_read_data[channel][bank - 1] = ram_o_rd_data;
                if (bank >= 2) begin : g_sp_rd_tap
                    assign sp_bank_chunk_rd_data[p_sp_rel_bank][channel] = ram_o_rd_data;
                end

                regfile #(.p_data_width(128), .p_depth(p_chunk_rows), .p_addr_width(p_chunk_bits), .p_write_unit(8)) u_ram (
                    .clk(clk), .i_wr_en(ram_i_wr_en), .i_wr_addr(ram_i_wr_addr),
                    .i_wr_data(ram_i_wr_data), .i_wr_mask(ram_i_wr_mask),
                    .i_rd_en(ram_i_rd_en), .i_rd_addr(ram_i_rd_addr), .o_rd_data(ram_o_rd_data)
                );
            end
        end else begin : g_ps_sp_bank
            for (genvar channel = 0; channel < 4; channel++) begin : g_channel
                logic ram_i_wr_en, ram_i_rd_en;
                logic ps_wr_en, ps_rd_en;
                logic sp_wr_addr_match, sp_rd_addr_match;
                logic [p_chunk_bits-1:0] ram_i_rd_addr;
                logic [127:0] ram_o_rd_data;

                assign sp_wr_addr_match = sp_wr_bank_hit && (sp_wr_chunk == 2'(channel));
                assign sp_rd_addr_match = sp_rd_bank_hit && (sp_rd_chunk == 2'(channel));

                assign ps_wr_en = memory_access_enabled && ps_write_selection_eligible[channel][bank];
                assign ps_rd_en = memory_access_enabled && ps_read_selection_eligible[channel][bank];

                assign ram_i_wr_en   = sp_bank_en ? (i_sp_wr_en && sp_wr_addr_match && !ps_wr_grp[p_wr_grp][channel]) : ps_wr_en;
                assign ram_i_rd_en   = sp_bank_en ? (i_sp_rd_en && sp_rd_addr_match) : ps_rd_en;
                assign ram_i_rd_addr = sp_bank_en ? sp_rd_row : i_ps_read_addr[channel][p_chunk_bits-1:0];

                assign ps_segment_read_data[channel][bank - 1] = ram_o_rd_data;
                if (bank >= 2) begin : g_sp_rd_tap
                    assign sp_bank_chunk_rd_data[p_sp_rel_bank][channel] = ram_o_rd_data;
                end

                regfile #(.p_data_width(128), .p_depth(p_chunk_rows), .p_addr_width(p_chunk_bits), .p_write_unit(8)) u_ram (
                    .clk(clk), .i_wr_en(ram_i_wr_en), .i_wr_addr(grp_wr_addr[p_wr_grp][channel]),
                    .i_wr_data(grp_wr_data[p_wr_grp][channel]), .i_wr_mask(grp_wr_mask[p_wr_grp][channel]),
                    .i_rd_en(ram_i_rd_en), .i_rd_addr(ram_i_rd_addr), .o_rd_data(ram_o_rd_data)
                );
            end
        end
    end

    //! 5. Scratchpad 1-cycle 同步读返回选择（4 分片寄存器副本降低扇出，排除 Bank 0/1）
    //! ----------------------------------------------------------------------------

    localparam int p_sp_ret_slices    = 4;
    localparam int p_sp_slice_bits    = 128 / p_sp_ret_slices;
    localparam int p_sp_ret_bank_bits = (p_max_scratch_banks <= 1) ? 1 : $clog2(p_max_scratch_banks);
    localparam int p_sp_ret_entries   = (1 << p_sp_ret_bank_bits);

    if (p_max_scratch_banks > 0) begin : g_sp_rd_return_en
        for (genvar sl = 0; sl < p_sp_ret_slices; sl++) begin : g_sp_rd_return
            logic [p_sp_ret_bank_bits-1:0] sp_rd_rel_bank_q;
            logic [1:0]                    sp_rd_chunk_q;

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    sp_rd_rel_bank_q <= '0;
                    sp_rd_chunk_q    <= 2'd0;
                end else if (i_sp_rd_en) begin
                    sp_rd_rel_bank_q <= sp_rd_rel_bank[p_sp_ret_bank_bits-1:0];
                    sp_rd_chunk_q    <= sp_rd_chunk;
                end
            end

            // 先按块做 4:1 chunk 选择（每块每 bit 严格映射为单个 LUT6），再做块级选择，避免 ABC9 跨级拆成双 LUT5。
            logic [p_sp_slice_bits-1:0] sp_bank_chunk_sel [p_max_scratch_banks];
            for (genvar sb_r = 0; sb_r < p_max_scratch_banks; sb_r++) begin : g_sp_chunk_mux
                assign sp_bank_chunk_sel[sb_r] =
                    sp_bank_chunk_rd_data[sb_r][sp_rd_chunk_q][sl*p_sp_slice_bits +: p_sp_slice_bits];
            end
            if (p_max_scratch_banks == 5) begin : g_sp_bank_mux_5
                wire [p_sp_slice_bits-1:0] sp_bank_0123 =
                    sp_rd_rel_bank_q[1] ?
                        (sp_rd_rel_bank_q[0] ? sp_bank_chunk_sel[3] : sp_bank_chunk_sel[2]) :
                        (sp_rd_rel_bank_q[0] ? sp_bank_chunk_sel[1] : sp_bank_chunk_sel[0]);
                assign o_sp_rd_data[sl*p_sp_slice_bits +: p_sp_slice_bits] =
                    sp_rd_rel_bank_q[2] ? sp_bank_chunk_sel[4] : sp_bank_0123;
            end else begin : g_sp_bank_mux_gen
                logic [p_sp_slice_bits-1:0] sp_bank_slice_rd [p_sp_ret_entries];
                for (genvar sb_r = 0; sb_r < p_sp_ret_entries; sb_r++) begin : g_sp_alias_ent
                    localparam int p_sp_alias = (sb_r < p_max_scratch_banks) ? sb_r : (p_max_scratch_banks - 1);
                    assign sp_bank_slice_rd[sb_r] = sp_bank_chunk_sel[p_sp_alias];
                end
                assign o_sp_rd_data[sl*p_sp_slice_bits +: p_sp_slice_bits] =
                    sp_bank_slice_rd[sp_rd_rel_bank_q];
            end
        end
    end else begin : g_sp_rd_return_zero
        assign o_sp_rd_data = 128'd0;
    end

`ifdef NPU_SIM_ASSERT
    if (p_paired_ia_ports && p_max_ia_banks == 2) begin : g_paired_port_check
        always_ff @(posedge clk) begin
            if (rst_n && memory_access_enabled) begin
                if (i_ia_read_en[1]) begin
                    assert (ia_layout_banks == p_bank_count_width'(2) && i_ia_read_addr[1][0])
                        else $fatal(1, "Paired IA read port requires physical bank 1");
                end
                if (i_ia_write_en[1]) begin
                    assert (ia_layout_banks == p_bank_count_width'(2) && i_ia_write_addr[1][0])
                        else $fatal(1, "Paired IA write port requires physical bank 1");
                end
            end
        end
    end
    for (genvar port_index = 0; port_index < 2; port_index++) begin : g_write_mask_check
        always_ff @(posedge clk) begin
            if (rst_n && p_ia_nonempty_writes && i_ia_write_en[port_index]) begin
                assert (|i_ia_write_mask[port_index])
                    else $fatal(1, "IA write command requires at least one enabled byte");
            end
        end
    end
`endif

endmodule

// ---- Folded from rtl/npu/buffers/shared/shared_ram_helpers.sv ----
// Consolidated single-caller domain helper modules (5 modules).

// --- shared_ram_capacity_next.sv ---
// 提前准备共享存储错误状态，四个读取请求按两个通道分组汇总。
module shared_ram_capacity_next (
    input wire i_access_enable, // 顶层允许当前任务访问共享存储。
    input wire i_cfg_valid, // 当前周期接收存储分配配置。
    input wire i_configuration_valid, // 新的输入与部分和空间分配合法。
    input wire i_current_fault, // 已经保存的容量或访问错误状态。
    input wire i_other_fault, // 输入访问或部分和写入存在错误。
    input wire [3:0] i_read_request, // 四个部分和通道的读取请求。
    input wire [3:0] i_read_fault_ready, // 对应读取请求将触发许可、地址或冲突错误。
    output wire o_next_fault // 下一时钟沿保存的容量或访问错误状态。
);
    logic [1:0] read_group_fault;
    logic prepared_fault;

    // 配置、原有错误和其他访问错误先独立归并。
    assign prepared_fault = (!i_cfg_valid && i_current_fault) ||
        (i_cfg_valid && !i_configuration_valid) ||
        (i_access_enable && i_other_fault);
    // 将 i_access_enable 下推至分组级，使晚到的读请求仅经过最后两级 LUT。
    for (genvar group = 0; group < 2; group++) begin : g_read_group
        assign read_group_fault[group] = i_access_enable &&
            ((i_read_request[2*group] && i_read_fault_ready[2*group]) ||
             (i_read_request[2*group+1] && i_read_fault_ready[2*group+1]));
    end
    assign o_next_fault = prepared_fault || (|read_group_fault);
endmodule

// --- ia_channel_segment_enable.sv ---
// 两个端口分别检查目标分段，第一端口优先选择并同时合并访问及碰撞资格。
module ia_channel_segment_enable (
    input wire i_first_request, // 第一端口请求访问当前物理存储块
    input wire i_second_request, // 第二端口请求访问当前物理存储块
    input wire i_first_segment, // 第一端口地址属于当前存储分段
    input wire i_second_segment, // 第二端口地址属于当前存储分段
    input wire i_permitted, // 当前访问不存在阻止操作的端口碰撞
    input wire i_access_enabled, // 当前配置及故障状态允许存储访问
    output wire o_enable // 按端口优先顺序选择的分段访问资格
);
    assign o_enable = i_access_enabled && i_permitted &&
        ((i_first_request && i_first_segment) ||
         (i_second_request && !i_first_request && i_second_segment));
endmodule

// --- ps_channel_write_enable.sv ---
// 部分和写入资格同时检查目标地址、读取碰撞和当前访问状态。
// 各项地址关系独立计算，请求信号在本模块内直接形成最终写入条件。
module ps_channel_write_enable (
    input wire i_write_request, // 当前通道的部分和写入请求
    input wire i_read_request, // 当前通道的部分和读取请求
    input wire i_read_valid, // 当前读取地址位于已分配空间内
    input wire i_address_equal, // 读写地址指向同一个部分和字
    input wire i_destination_valid, // 写入地址位于当前目标银行的有效范围
    input wire i_access_enabled, // 当前配置允许接受存储访问
    output wire o_selection_eligible, // 已通过目标银行与读写冲突检查的写入请求
    output wire o_access_eligible // 同时满足当前配置访问条件的写入请求
);
    assign o_selection_eligible = i_write_request && i_destination_valid &&
        !(i_read_request && i_read_valid && i_address_equal);
    assign o_access_eligible = i_access_enabled && i_write_request && i_destination_valid &&
        !(i_read_request && i_read_valid && i_address_equal);
endmodule

// --- ps_channel_read_enable.sv ---
// 部分和读取使能合并当前请求、空间范围、目标银行和访问许可。
// 地址关系独立准备，晚到的读取请求在此直接参与最终端口使能。
module ps_channel_read_enable (
    input wire i_read_request, // 当前部分和通道的读取请求
    input wire i_address_valid, // 读取地址位于已分配空间内
    input wire i_bank_match, // 读取地址属于当前目标银行
    input wire i_access_enabled, // 当前配置和故障状态允许访问
    input wire i_path_enable, // 当前计算通路允许访问共享存储
    output wire o_enable // 同时满足全部条件的读取使能
);
    assign o_enable = i_read_request && i_address_valid && i_bank_match &&
        i_access_enabled && i_path_enable;
endmodule

// --- ps_channel_request_fault.sv ---
// 检查一个存储通道的请求许可、地址范围和同地址读写冲突。
// 未访问的通道不产生错误，请求到来时直接汇总所有独立准备的检查结果。
module ps_channel_request_fault (
    input wire i_read_request, // 当前通道的读取请求
    input wire i_write_request, // 当前通道的写入请求
    input wire i_read_valid, // 读取地址位于已分配空间内
    input wire i_write_valid, // 写入地址位于已分配空间内
    input wire i_address_equal, // 读写请求指向同一存储字
    input wire i_access_enabled, // 当前配置允许接受存储访问
    output wire o_request_fault // 当前通道存在许可、越界或同地址冲突错误
);
    assign o_request_fault = (i_read_request && (!i_access_enabled || !i_read_valid)) ||
        (i_write_request && (!i_access_enabled || !i_write_valid)) ||
        (i_read_request && i_write_request && i_address_equal);
endmodule

`default_nettype wire
