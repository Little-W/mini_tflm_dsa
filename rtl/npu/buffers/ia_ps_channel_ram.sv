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
    input wire [15:0] i_sp_wr_mask = 16'd0 /* 跨层 Scratchpad 16 位逐字节写掩码 */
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

    logic configured_q;
    logic [p_bank_count_width-1:0] ia_layout_banks;
    logic valid_configuration, access_enabled, memory_access_enabled;
    logic [1:0] ia_read_range, ia_write_range;
    logic [3:0] ps_read_range, ps_write_range, ps_address_equal;
    logic [p_max_ia_banks-1:0] ia_bank_fault;
    logic [1:0] ia_request_fault;
    logic ia_fault_summary;
    logic [3:0] ps_read_fault_ready, ps_write_fault;
    logic capacity_next;

    // 保留参数引用避免综合/lint告警
    wire unused_allow_inactive = p_allow_inactive_return_updates;

    wire [p_bank_count_width-1:0] avail_banks =
        (i_cfg_scratch_banks < p_bank_count_width'(p_banks)) ?
        (p_bank_count_width'(p_banks) - i_cfg_scratch_banks) : '0;
    wire [p_bank_count_width-1:0] ps_bank_limit =
        (ia_layout_banks < avail_banks) ? (avail_banks - ia_layout_banks) : '0;

    assign valid_configuration =
        (i_cfg_ia_banks == p_bank_count_width'(1) ||
         i_cfg_ia_banks == p_bank_count_width'(2) ||
         i_cfg_ia_banks == p_bank_count_width'(4)) &&
        (i_cfg_ia_banks <= p_bank_count_width'(p_max_ia_banks)) &&
        (i_cfg_ia_banks < avail_banks);
    assign access_enabled = configured_q && !o_capacity_fault_int && !i_cfg_valid;
    assign memory_access_enabled = access_enabled && i_access_enable;

    // Scratchpad 地址拆解（顶向下映射：rel_bank 0 -> 物理块 p_banks-1）
    wire [p_sp_bank_bits-1:0] sp_rd_rel_bank = i_sp_rd_addr[p_addr_width-1:p_row_bits];
    wire [1:0]                sp_rd_chunk    = i_sp_rd_addr[p_row_bits-1:p_chunk_bits];
    wire [p_chunk_bits-1:0]   sp_rd_row      = i_sp_rd_addr[p_chunk_bits-1:0];
    wire [p_sp_bank_bits-1:0] sp_wr_rel_bank = i_sp_wr_addr[p_addr_width-1:p_row_bits];
    wire [1:0]                sp_wr_chunk    = i_sp_wr_addr[p_row_bits-1:p_chunk_bits];
    wire [p_chunk_bits-1:0]   sp_wr_row      = i_sp_wr_addr[p_chunk_bits-1:0];

    logic [p_banks-1:0] bank_is_scratch;
    assign bank_is_scratch[0] = 1'b0;
    for (genvar sb = 1; sb < p_banks; sb++) begin : g_scratch_mask
        assign bank_is_scratch[sb] = (p_bank_count_width'(p_banks - 1 - sb) < i_cfg_scratch_banks);
    end

    assign ia_fault_summary = (|ia_request_fault) || (|ia_bank_fault);
    for (genvar channel = 0; channel < 4; channel++) begin : g_prepared_ps_fault
        assign ps_read_fault_ready[channel] = !access_enabled || !ps_read_range[channel] ||
            (i_ps_write_en[channel] && ps_address_equal[channel]);
        assign ps_write_fault[channel] =
            i_ps_write_en[channel] && (!access_enabled || !ps_write_range[channel]);
    end
    shared_ram_capacity_next u_capacity_next (
        .i_access_enable(i_access_enable), .i_cfg_valid(i_cfg_valid),
        .i_configuration_valid(valid_configuration), .i_current_fault(o_capacity_fault_int),
        .i_other_fault(ia_fault_summary || (|ps_write_fault)),
        .i_read_request(i_ps_read_en), .i_read_fault_ready(ps_read_fault_ready),
        .o_next_fault(capacity_next)
    );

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

    if (p_max_ia_banks == 2 && p_bank_count_width >= 3) begin : g_two_bank_layout
        logic two_banks_q;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                two_banks_q <= 1'b0;
            end else if (i_cfg_valid && valid_configuration) begin
                two_banks_q <= i_cfg_ia_banks[1];
            end
        end
        assign ia_layout_banks = two_banks_q ?
            p_bank_count_width'(2) : p_bank_count_width'(1);
    end else begin : g_general_bank_layout
        logic [p_bank_count_width-1:0] ia_banks_q;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                ia_banks_q <= p_bank_count_width'(1);
            end else if (i_cfg_valid && valid_configuration) begin
                ia_banks_q <= i_cfg_ia_banks;
            end
        end
        assign ia_layout_banks = ia_banks_q;
    end

    //! 1. IA 地址与同块请求仲裁
    //! --------------------------

    logic [p_ia_bank_bits-1:0] ia_read_bank [2], ia_write_bank [2];
    logic [p_ia_bank_bits-1:0] ia_return_bank_q [2];
    logic [p_row_bits-1:0] ia_read_row [2], ia_write_row [2];
    logic [p_max_ia_banks-1:0] ia_bank_read_en, ia_bank_write_en;
    logic [p_max_ia_banks-1:0] ia_bank_read_eligible, ia_bank_write_eligible;
    logic [p_row_bits-1:0] ia_bank_read_addr [p_max_ia_banks];
    logic [p_row_bits-1:0] ia_bank_write_addr [p_max_ia_banks];
    logic [127:0] ia_bank_write_data [p_max_ia_banks], ia_bank_read_data [p_max_ia_banks];
    logic [15:0] ia_bank_write_mask [p_max_ia_banks];
    logic ia_row_address_equal [2][2];
    logic [127:0] bank0_sub_rd_data [2];
    logic bank0_split_fault;

    for (genvar port_index = 0; port_index < 2; port_index++) begin : g_ia_address
        logic [p_addr_width-1:0] read_row_full, write_row_full;
        always_comb begin
            ia_read_bank[port_index] = '0;
            ia_write_bank[port_index] = '0;
            read_row_full = i_ia_read_addr[port_index];
            write_row_full = i_ia_write_addr[port_index];
            case (ia_layout_banks)
                p_bank_count_width'(2): begin
                    ia_read_bank[port_index] = p_ia_bank_bits'(i_ia_read_addr[port_index][0]);
                    ia_write_bank[port_index] = p_ia_bank_bits'(i_ia_write_addr[port_index][0]);
                    read_row_full = i_ia_read_addr[port_index] >> 1;
                    write_row_full = i_ia_write_addr[port_index] >> 1;
                end
                p_bank_count_width'(4): begin
                    ia_read_bank[port_index] = p_ia_bank_bits'(i_ia_read_addr[port_index][1:0]);
                    ia_write_bank[port_index] = p_ia_bank_bits'(i_ia_write_addr[port_index][1:0]);
                    read_row_full = i_ia_read_addr[port_index] >> 2;
                    write_row_full = i_ia_write_addr[port_index] >> 2;
                end
                default: begin end
            endcase
        end
        assign ia_read_row[port_index] = p_row_bits'(read_row_full);
        assign ia_write_row[port_index] = p_row_bits'(write_row_full);
        assign ia_read_range[port_index] = (read_row_full[p_addr_width-1:p_row_bits] == '0);
        assign ia_write_range[port_index] = (write_row_full[p_addr_width-1:p_row_bits] == '0);
        logic ia_return_sub_q;
        logic ia_return_use_split_q;
        if (p_paired_ia_ports && p_max_ia_banks == 2 && port_index == 1) begin : g_paired_return
            assign o_ia_read_data[port_index] = (p_bank_bytes >= 8192 && ia_return_use_split_q) ?
                bank0_sub_rd_data[ia_return_sub_q] : ia_bank_read_data[1];
        end else if (p_max_ia_banks == 2) begin : g_two_bank_return
            assign o_ia_read_data[port_index] = (p_bank_bytes >= 8192 && ia_return_use_split_q) ?
                bank0_sub_rd_data[ia_return_sub_q] :
                (ia_return_bank_q[port_index][0] ? ia_bank_read_data[1] : ia_bank_read_data[0]);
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
                ia_return_sub_q <= ia_read_row[port_index][0];
                ia_return_use_split_q <= (p_bank_bytes >= 8192) && (ia_layout_banks == p_bank_count_width'(1));
            end
        end
    end

    for (genvar read_port = 0; read_port < 2; read_port++) begin : g_ia_row_compare
        for (genvar write_port = 0; write_port < 2; write_port++) begin : g_write
            assign ia_row_address_equal[read_port][write_port] =
                (ia_read_row[read_port] == ia_write_row[write_port]);
        end
    end

    for (genvar bank = 0; bank < p_max_ia_banks; bank++) begin : g_ia_route
        logic [1:0] read_request, write_request;
        logic read_port_one, write_port_one, collision;
        logic [3:0] collision_terms;
        for (genvar port_index = 0; port_index < 2; port_index++) begin : g_request
            assign read_request[port_index] = i_ia_read_en[port_index] &&
                ia_read_range[port_index] && ia_read_bank[port_index] == p_ia_bank_bits'(bank);
            assign write_request[port_index] = i_ia_write_en[port_index] &&
                ia_write_range[port_index] && ia_write_bank[port_index] == p_ia_bank_bits'(bank);
        end
        assign read_port_one = read_request[1] && !read_request[0];
        assign write_port_one = write_request[1] && !write_request[0];
        assign ia_bank_read_addr[bank] = read_port_one ? ia_read_row[1] : ia_read_row[0];
        assign ia_bank_write_addr[bank] = write_port_one ? ia_write_row[1] : ia_write_row[0];
        if (p_paired_ia_ports && p_max_ia_banks == 2 && bank == 0) begin : g_paired_write
            assign ia_bank_write_data[bank] = i_ia_write_data[0];
        end else begin : g_general_write
            assign ia_bank_write_data[bank] = write_port_one ? i_ia_write_data[1] : i_ia_write_data[0];
        end
        assign ia_bank_write_mask[bank] = write_port_one ? i_ia_write_mask[1] : i_ia_write_mask[0];
        for (genvar read_port = 0; read_port < 2; read_port++) begin : g_collision_read
            for (genvar write_port = 0; write_port < 2; write_port++) begin : g_collision_write
                assign collision_terms[2*read_port+write_port] =
                    (read_port == 0 ? read_request[0] : read_port_one) &&
                    (write_port == 0 ? write_request[0] : write_port_one) &&
                    (p_ia_nonempty_writes || (|i_ia_write_mask[write_port])) &&
                    ia_row_address_equal[read_port][write_port];
            end
        end
        assign collision = |collision_terms;
        assign ia_bank_read_eligible[bank] = |read_request;
        assign ia_bank_write_eligible[bank] = (|write_request) && !collision;
        assign ia_bank_read_en[bank] = memory_access_enabled && ia_bank_read_eligible[bank];
        assign ia_bank_write_en[bank] = memory_access_enabled && ia_bank_write_eligible[bank];
        if (bank == 0 && p_bank_bytes >= 8192) begin : g_bank0_fault_sel
            assign ia_bank_fault[bank] = (ia_layout_banks == p_bank_count_width'(1)) ?
                bank0_split_fault : (collision || (&read_request) || (&write_request));
        end else begin : g_bank_fault_std
            assign ia_bank_fault[bank] = collision || (&read_request) || (&write_request);
        end
    end

    //! 2. 固定部分和通道地址（覆盖全部物理块 1 .. p_banks-1）
    //! ------------------------------------------------------

    logic [3:0] ps_read_fire;
    logic [3:0] ps_read_eligible;
    logic [p_banks-1:0] ps_read_selection_eligible [4];
    logic [p_banks-1:0] ps_write_selection_eligible [4];
    logic [p_banks-1:0] ps_read_bank_match [4];
    logic [p_banks-1:0] ps_write_bank_match [4];
    logic [p_banks-1:0] ps_write_access_eligible [4];
    logic [p_bank_bits-1:0] ps_return_select_q [4];
    logic [127:0] ps_segment_read_data [4][p_banks];

    for (genvar channel = 0; channel < 4; channel++) begin : g_ps_address
        wire [p_high_bits-1:0] ps_rd_hi = i_ps_read_addr[channel][p_addr_width-1:p_chunk_bits];
        wire [p_high_bits-1:0] ps_wr_hi = i_ps_write_addr[channel][p_addr_width-1:p_chunk_bits];

        assign ps_read_range[channel]  = (ps_rd_hi < p_high_bits'(ps_bank_limit));
        assign ps_write_range[channel] = (ps_wr_hi < p_high_bits'(ps_bank_limit));
        assign ps_read_eligible[channel] = i_ps_read_en[channel] && ps_read_range[channel];

        ps_channel_read_enable u_read_fire (
            .i_read_request(i_ps_read_en[channel]), .i_address_valid(ps_read_range[channel]),
            .i_bank_match(1'b1), .i_access_enabled(access_enabled),
            .i_path_enable(i_access_enable), .o_enable(ps_read_fire[channel])
        );

        // 3 位分段并行比较后合并，避免宽位相等比较器综合为进位链。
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
        assign ps_segment_read_data[channel][0]        = 128'd0;

        for (genvar bank = 1; bank < p_banks; bank++) begin : g_ps_bank_match
            logic destination_valid;
            assign ps_read_bank_match[channel][bank] = !bank_is_scratch[bank] && (
                (ia_layout_banks == p_bank_count_width'(1) && ps_rd_hi == p_high_bits'(bank - 1)) ||
                (bank >= 2 && ia_layout_banks == p_bank_count_width'(2) && ps_rd_hi == p_high_bits'(bank - 2)) ||
                (bank >= 4 && ia_layout_banks == p_bank_count_width'(4) && ps_rd_hi == p_high_bits'(bank - 4))
            );
            assign ps_write_bank_match[channel][bank] = !bank_is_scratch[bank] && (
                (ia_layout_banks == p_bank_count_width'(1) && ps_wr_hi == p_high_bits'(bank - 1)) ||
                (bank >= 2 && ia_layout_banks == p_bank_count_width'(2) && ps_wr_hi == p_high_bits'(bank - 2)) ||
                (bank >= 4 && ia_layout_banks == p_bank_count_width'(4) && ps_wr_hi == p_high_bits'(bank - 4))
            );
            assign ps_read_selection_eligible[channel][bank] =
                ps_read_eligible[channel] && ps_read_bank_match[channel][bank];
            assign destination_valid = ps_write_range[channel] && ps_write_bank_match[channel][bank];
            ps_channel_write_enable u_write_enable (
                .i_write_request(i_ps_write_en[channel]), .i_read_request(i_ps_read_en[channel]),
                .i_read_valid(ps_read_range[channel]), .i_address_equal(ps_address_equal[channel]),
                .i_destination_valid(destination_valid), .i_access_enabled(access_enabled),
                .o_selection_eligible(ps_write_selection_eligible[channel][bank]),
                .o_access_eligible(ps_write_access_eligible[channel][bank])
            );
        end

        assign o_ps_read_data[channel] = ps_segment_read_data[channel][ps_return_select_q[channel]];

        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                ps_return_select_q[channel] <= '0;
            end else if (ps_read_fire[channel]) begin
                ps_return_select_q[channel] <= '0;
                for (int bank = 1; bank < p_banks; bank++) begin
                    if (ps_read_bank_match[channel][bank]) begin
                        ps_return_select_q[channel] <= p_bank_bits'(bank);
                    end
                end
            end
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
        wire split_mode = (ia_layout_banks == p_bank_count_width'(1));
        logic [1:0] sub_fault;
        logic bank0_non_split_sub_q;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) bank0_non_split_sub_q <= 1'b0;
            else if (ia_ram_i_rd_en) bank0_non_split_sub_q <= ia_bank_read_addr[0][0];
        end
        assign ia_bank_read_data[0] = bank0_sub_rd_data[bank0_non_split_sub_q];
        assign bank0_split_fault = |sub_fault;
        assign ia_ram_i_wr_addr = '0;
        assign ia_ram_i_rd_addr = '0;
        assign ia_ram_i_wr_data = '0;
        assign ia_ram_i_wr_mask = '0;
        assign ia_ram_o_rd_data = bank0_sub_rd_data[0];

        for (genvar sub = 0; sub < 2; sub++) begin : g_sub
            wire [1:0] s_rd_req = {
                i_ia_read_en[1] && ia_read_range[1] && (ia_read_row[1][0] == 1'(sub)),
                i_ia_read_en[0] && ia_read_range[0] && (ia_read_row[0][0] == 1'(sub))
            };
            wire [1:0] s_wr_req = {
                i_ia_write_en[1] && ia_write_range[1] && (ia_write_row[1][0] == 1'(sub)),
                i_ia_write_en[0] && ia_write_range[0] && (ia_write_row[0][0] == 1'(sub))
            };
            wire s_rd_p1 = s_rd_req[1] && !s_rd_req[0];
            wire s_wr_p1 = s_wr_req[1] && !s_wr_req[0];
            wire [p_half_bits-1:0] s_rd_addr = split_mode ?
                (s_rd_p1 ? ia_read_row[1][p_row_bits-1:1] : ia_read_row[0][p_row_bits-1:1]) :
                ia_bank_read_addr[0][p_row_bits-1:1];
            wire [p_half_bits-1:0] s_wr_addr = split_mode ?
                (s_wr_p1 ? ia_write_row[1][p_row_bits-1:1] : ia_write_row[0][p_row_bits-1:1]) :
                ia_bank_write_addr[0][p_row_bits-1:1];
            wire [127:0] s_wr_data = split_mode ?
                (s_wr_p1 ? i_ia_write_data[1] : i_ia_write_data[0]) : ia_bank_write_data[0];
            wire [15:0] s_wr_mask = split_mode ?
                (s_wr_p1 ? i_ia_write_mask[1] : i_ia_write_mask[0]) : ia_bank_write_mask[0];
            wire s_coll = split_mode && (|s_rd_req) && (|s_wr_req) &&
                (p_ia_nonempty_writes || (|s_wr_mask)) && (s_rd_addr == s_wr_addr);
            assign sub_fault[sub] = s_coll || (&s_rd_req) || (&s_wr_req);
            wire s_rd_en = split_mode ?
                (memory_access_enabled && (|s_rd_req)) :
                (ia_ram_i_rd_en && (ia_bank_read_addr[0][0] == 1'(sub)));
            wire s_wr_en = split_mode ?
                (memory_access_enabled && (|s_wr_req) && !s_coll) :
                (ia_ram_i_wr_en && (ia_bank_write_addr[0][0] == 1'(sub)));

            regfile #(.p_data_width(128), .p_depth(p_half_rows), .p_addr_width(p_half_bits), .p_write_unit(8)) u_ia_sub_ram (
                .clk(clk), .i_wr_en(s_wr_en), .i_wr_addr(s_wr_addr),
                .i_wr_data(s_wr_data), .i_wr_mask(s_wr_mask),
                .i_rd_en(s_rd_en), .i_rd_addr(s_rd_addr), .o_rd_data(bank0_sub_rd_data[sub])
            );
        end
    end else begin : g_bank0_single
        assign bank0_sub_rd_data[0] = 128'd0;
        assign bank0_sub_rd_data[1] = 128'd0;
        assign bank0_split_fault = 1'b0;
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

    logic [127:0] sp_bank_chunk_rd_data [p_banks][4];
    for (genvar ch0 = 0; ch0 < 4; ch0++) begin : g_sp_bank0_zero
        assign sp_bank_chunk_rd_data[0][ch0] = 128'd0;
    end

    for (genvar bank = 1; bank < p_banks; bank++) begin : g_unified_bank
        localparam int p_sp_rel_bank = p_banks - 1 - bank;
        wire sp_bank_en     = bank_is_scratch[bank];
        wire sp_rd_bank_hit = sp_bank_en && i_sp_rd_en && (sp_rd_rel_bank == p_sp_bank_bits'(p_sp_rel_bank));
        wire sp_wr_bank_hit = sp_bank_en && i_sp_wr_en && (sp_wr_rel_bank == p_sp_bank_bits'(p_sp_rel_bank));

        if (bank < p_max_ia_banks) begin : g_ia_ps_sp_bank
            logic ia_selected;
            logic [1:0] return_chunk_q;
            logic [127:0] chunk_read_data [4];
            assign ia_selected = !sp_bank_en && (p_bank_count_width'(bank) < ia_layout_banks);
            assign ia_bank_read_data[bank] = chunk_read_data[return_chunk_q];
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    return_chunk_q <= '0;
                end else if (ia_bank_read_en[bank]) begin
                    return_chunk_q <= ia_bank_read_addr[bank][p_row_bits-1:p_chunk_bits];
                end
            end
            for (genvar channel = 0; channel < 4; channel++) begin : g_channel
                logic ram_i_wr_en, ram_i_rd_en;
                logic ia_ps_wr_elig, ia_ps_rd_elig;
                logic sp_wr_ch_hit, sp_rd_ch_hit;
                logic [p_chunk_bits-1:0] ram_i_wr_addr, ram_i_rd_addr;
                logic [127:0] ram_i_wr_data, ram_o_rd_data;
                logic [15:0] ram_i_wr_mask;
                logic [127:0] ia_wr_data_sel;

                assign sp_wr_ch_hit = sp_wr_bank_hit && (sp_wr_chunk == 2'(channel));
                assign sp_rd_ch_hit = sp_rd_bank_hit && (sp_rd_chunk == 2'(channel));

                assign ia_ps_wr_elig = (ia_bank_write_eligible[bank] &&
                    ia_bank_write_addr[bank][p_row_bits-1:p_chunk_bits] == 2'(channel)) ||
                    ps_write_selection_eligible[channel][bank];
                assign ia_ps_rd_elig = (ia_bank_read_eligible[bank] &&
                    ia_bank_read_addr[bank][p_row_bits-1:p_chunk_bits] == 2'(channel)) ||
                    ps_read_selection_eligible[channel][bank];

                assign ram_i_wr_en = sp_bank_en ? sp_wr_ch_hit : (memory_access_enabled && ia_ps_wr_elig);
                assign ram_i_rd_en = sp_bank_en ? sp_rd_ch_hit : (memory_access_enabled && ia_ps_rd_elig);
                assign ram_i_wr_addr = sp_bank_en ? sp_wr_row :
                    (ia_selected ? ia_bank_write_addr[bank][p_chunk_bits-1:0] :
                                   i_ps_write_addr[channel][p_chunk_bits-1:0]);
                assign ram_i_rd_addr = sp_bank_en ? sp_rd_row :
                    (ia_selected ? ia_bank_read_addr[bank][p_chunk_bits-1:0] :
                                   i_ps_read_addr[channel][p_chunk_bits-1:0]);

                if (p_shared_write_stage && p_max_ia_banks == 2) begin : g_shared_write_stage
                    assign ia_wr_data_sel = i_ia_shared_write_data;
                end else begin : g_general_write_stage
                    assign ia_wr_data_sel = ia_bank_write_data[bank];
                end

                assign ram_i_wr_data = sp_bank_en ? i_sp_wr_data :
                    (ia_selected ? ia_wr_data_sel : i_ps_write_data[channel]);
                assign ram_i_wr_mask = sp_bank_en ? i_sp_wr_mask :
                    (ia_selected ? ia_bank_write_mask[bank] : 16'hffff);

                assign chunk_read_data[channel] = ram_o_rd_data;
                assign ps_segment_read_data[channel][bank] = ram_o_rd_data;
                assign sp_bank_chunk_rd_data[bank][channel] = ram_o_rd_data;

                regfile #(.p_data_width(128), .p_depth(p_chunk_rows), .p_addr_width(p_chunk_bits), .p_write_unit(8)) u_ram (
                    .clk(clk), .i_wr_en(ram_i_wr_en), .i_wr_addr(ram_i_wr_addr),
                    .i_wr_data(ram_i_wr_data), .i_wr_mask(ram_i_wr_mask),
                    .i_rd_en(ram_i_rd_en), .i_rd_addr(ram_i_rd_addr), .o_rd_data(ram_o_rd_data)
                );
            end
        end else begin : g_ps_sp_bank
            for (genvar channel = 0; channel < 4; channel++) begin : g_channel
                logic ram_i_wr_en, ram_i_rd_en;
                logic sp_wr_ch_hit, sp_rd_ch_hit;
                logic [p_chunk_bits-1:0] ram_i_wr_addr, ram_i_rd_addr;
                logic [127:0] ram_i_wr_data, ram_o_rd_data;
                logic [15:0] ram_i_wr_mask;

                assign sp_wr_ch_hit = sp_wr_bank_hit && (sp_wr_chunk == 2'(channel));
                assign sp_rd_ch_hit = sp_rd_bank_hit && (sp_rd_chunk == 2'(channel));

                assign ram_i_wr_en   = sp_bank_en ? sp_wr_ch_hit : (memory_access_enabled && ps_write_selection_eligible[channel][bank]);
                assign ram_i_rd_en   = sp_bank_en ? sp_rd_ch_hit : (memory_access_enabled && ps_read_selection_eligible[channel][bank]);
                assign ram_i_wr_addr = sp_bank_en ? sp_wr_row : i_ps_write_addr[channel][p_chunk_bits-1:0];
                assign ram_i_rd_addr = sp_bank_en ? sp_rd_row : i_ps_read_addr[channel][p_chunk_bits-1:0];
                assign ram_i_wr_data = sp_bank_en ? i_sp_wr_data : i_ps_write_data[channel];
                assign ram_i_wr_mask = sp_bank_en ? i_sp_wr_mask : 16'hffff;

                assign ps_segment_read_data[channel][bank] = ram_o_rd_data;
                assign sp_bank_chunk_rd_data[bank][channel] = ram_o_rd_data;

                regfile #(.p_data_width(128), .p_depth(p_chunk_rows), .p_addr_width(p_chunk_bits), .p_write_unit(8)) u_ram (
                    .clk(clk), .i_wr_en(ram_i_wr_en), .i_wr_addr(ram_i_wr_addr),
                    .i_wr_data(ram_i_wr_data), .i_wr_mask(ram_i_wr_mask),
                    .i_rd_en(ram_i_rd_en), .i_rd_addr(ram_i_rd_addr), .o_rd_data(ram_o_rd_data)
                );
            end
        end
    end

    //! 5. Scratchpad 1-cycle 同步读返回选择
    //! ------------------------------------

    logic [p_bank_bits-1:0] sp_rd_phys_bank_q;
    logic [1:0]             sp_rd_chunk_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sp_rd_phys_bank_q <= '0;
            sp_rd_chunk_q     <= 2'd0;
        end else if (i_sp_rd_en) begin
            sp_rd_phys_bank_q <= p_bank_bits'(p_banks - 1) - p_bank_bits'(sp_rd_rel_bank);
            sp_rd_chunk_q     <= sp_rd_chunk;
        end
    end

    assign o_sp_rd_data = sp_bank_chunk_rd_data[sp_rd_phys_bank_q][sp_rd_chunk_q];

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
