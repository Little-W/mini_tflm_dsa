// SPDX-License-Identifier: Apache-2.0
`default_nettype none
`timescale 1ns/1ps

// 部分和的四个固定通道共享 IA 可分配空间，每个通道保存一个 128 位数据段。
// 同一配置内，拥有共享块的通路在首次读取后持续保持返回数据，直到下一次读取。
// Interface Contract vs. Peer Module (`ia_ps_channel_ram` <-> `ia_ps_shared_ram`):
// Both modules implement the 2-port IA + 4-port PS 128b shared SRAM contract in `npu_top`.
// Ports/parameters are intentionally kept stable to preserve existing `verif/` testbenches;
// exact naming delta:
//   Parameters:
//     p_bank_bytes       <-> BANK_BYTES
//     p_total_bytes      <-> TOTAL_BYTES
//     p_addr_width       <-> IA_ADDR_BITS / PS_ADDR_BITS
//     p_bank_count_width <-> BANK_COUNT_BITS
//     (ia_ps_channel_ram only: p_shared_write_stage, p_ia_nonempty_writes,
//      p_paired_ia_ports, p_allow_inactive_return_updates)
//   Ports:
//     i_cfg_valid / i_cfg_ia_banks / o_capacity_fault <-> cfg_valid / cfg_ia_banks / capacity_fault
//     i_ia_* / o_ia_read_data ([2])                   <-> ia_* / ia_read_data ([0:1])
//     i_ps_* / o_ps_read_data ([4])                   <-> ps_* / ps_read_data ([0:3])
//     (ia_ps_channel_ram only: i_access_enable, i_ia_shared_write_data)
module ia_ps_channel_ram #(
    parameter bit p_shared_write_stage = 1'b0,
    // 写入来源保证有效命令至少包含一个字节时，可直接使用写使能检查碰撞。
    parameter bit p_ia_nonempty_writes = 1'b0,
    // 两块 IA 行布局中，第二端口的有效命令只访问物理块 1。
    parameter bit p_paired_ia_ports = 1'b0,
    // 允许写入更新未拥有共享块的通路返回值；配置切换后由首次读取建立有效数据。
    parameter bit p_allow_inactive_return_updates = 1'b0,
    parameter int p_bank_bytes = 8192,
    parameter int p_total_bytes = 57344,
    parameter int p_addr_width = $clog2(p_total_bytes/16),
    parameter int p_bank_count_width = $clog2(p_total_bytes/p_bank_bytes+1)
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,
    input wire i_access_enable /* 允许当前计算通路访问共享存储 */,
    input wire i_cfg_valid /* 接收本次共享存储空间分配配置 */,
    input wire [p_bank_count_width-1:0] i_cfg_ia_banks /* 分配给输入数据的物理共享存储块数 */,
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
    input wire [127:0] i_ps_write_data [4] /* 四个部分和通道的各128 位写数据 */
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic o_capacity_fault_int;
    assign o_capacity_fault = o_capacity_fault_int;

    //! 0. 存储尺寸与配置
    //! -------------------

    localparam int p_banks = p_total_bytes / p_bank_bytes;
    localparam int p_rows = p_bank_bytes / 16;
    localparam int p_row_bits = $clog2(p_rows);
    localparam int p_max_ia_banks = p_banks >= 8 ? 4 : 2;
    localparam int p_ia_bank_bits = $clog2(p_max_ia_banks);
    localparam int p_chunk_rows = p_rows / 4;
    localparam int p_chunk_bits = $clog2(p_chunk_rows);
    localparam int p_fixed_rows = (p_banks - p_max_ia_banks) * p_chunk_rows;
    localparam int p_fixed_bits = $clog2(p_fixed_rows);
    localparam int p_high_bits = p_addr_width - p_chunk_bits;
    localparam bit p_independent_read_data =
`ifdef XILINX_FPGA
        p_allow_inactive_return_updates;
`else
        1'b0;
`endif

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

    assign valid_configuration =
        (i_cfg_ia_banks == p_bank_count_width'(1) ||
         i_cfg_ia_banks == p_bank_count_width'(2) ||
         i_cfg_ia_banks == p_bank_count_width'(4)) &&
        i_cfg_ia_banks <= p_bank_count_width'(p_max_ia_banks);
    assign access_enabled = configured_q && !o_capacity_fault_int && !i_cfg_valid;
    assign memory_access_enabled = access_enabled && i_access_enable;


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
        if (p_paired_ia_ports && p_max_ia_banks == 2 && port_index == 1) begin : g_paired_return
            assign o_ia_read_data[port_index] = ia_bank_read_data[1];
        end else if (p_max_ia_banks == 2) begin : g_two_bank_return
            assign o_ia_read_data[port_index] = ia_return_bank_q[port_index][0] ?
                ia_bank_read_data[1] : ia_bank_read_data[0];
        end else begin : g_general_return
            assign o_ia_read_data[port_index] = ia_bank_read_data[ia_return_bank_q[port_index]];
        end
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                ia_return_bank_q[port_index] <= '0;
            end else if (memory_access_enabled && i_ia_read_en[port_index]) begin
                ia_return_bank_q[port_index] <= ia_read_bank[port_index];
            end
        end
    end

    for (genvar read_port = 0; read_port < 2; read_port++) begin : g_ia_row_compare
        for (genvar write_port = 0; write_port < 2; write_port++) begin : g_write
            assign ia_row_address_equal[read_port][write_port] =
                (ia_read_row[read_port] == ia_write_row[write_port]);
        end
    end

    logic [1:0] ia_read_requests [p_max_ia_banks], ia_write_requests [p_max_ia_banks];
    logic [p_max_ia_banks-1:0] ia_write_permitted;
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
        assign ia_read_requests[bank] = read_request;
        assign ia_write_requests[bank] = write_request;
        assign ia_write_permitted[bank] = !collision;
        assign ia_bank_read_eligible[bank] = |read_request;
        assign ia_bank_write_eligible[bank] = (|write_request) && !collision;
        assign ia_bank_read_en[bank] = memory_access_enabled && ia_bank_read_eligible[bank];
        assign ia_bank_write_en[bank] = memory_access_enabled && ia_bank_write_eligible[bank];
        assign ia_bank_fault[bank] = collision || (&read_request) || (&write_request);
    end

    //! 2. 固定部分和通道地址
    //! -----------------------

    logic [3:0] ps_read_fire;
    logic [3:0] ps_read_eligible;
    logic [p_max_ia_banks-1:0] ps_read_selection_eligible [4];
    logic [p_max_ia_banks-1:0] ps_write_selection_eligible [4];
    logic [3:0] ps_fixed_read_match, ps_fixed_write_match;
    logic [p_addr_width-1:0] ps_fixed_read_addr [4], ps_fixed_write_addr [4];
    logic [p_max_ia_banks-1:0] ps_read_select [4], ps_write_select [4];
    logic [p_max_ia_banks-1:0] ps_read_bank_match [4];
    logic [p_max_ia_banks-1:0] ps_write_bank_match [4], ps_write_access_eligible [4];
    logic [p_ia_bank_bits-1:0] ps_return_select_q [4];
    logic [127:0] ps_segment_read_data [4][p_max_ia_banks];

    for (genvar channel = 0; channel < 4; channel++) begin : g_ps_address
        wire [p_high_bits-1:0] ps_rd_hi = i_ps_read_addr[channel][p_addr_width-1:p_chunk_bits];
        wire [p_high_bits-1:0] ps_wr_hi = i_ps_write_addr[channel][p_addr_width-1:p_chunk_bits];
        // 按配置块数直接做常数阈值比较，避免可变比较器引入进位链。
        logic ps_rd_lt_b1, ps_rd_lt_b2, ps_rd_lt_b4;
        logic ps_wr_lt_b1, ps_wr_lt_b2, ps_wr_lt_b4;
        assign ps_rd_lt_b1 = (ps_rd_hi < p_high_bits'(p_banks - 1));
        assign ps_rd_lt_b2 = (ps_rd_hi < p_high_bits'(p_banks - 2));
        assign ps_rd_lt_b4 = (ps_rd_hi < p_high_bits'(p_banks - 4));
        assign ps_wr_lt_b1 = (ps_wr_hi < p_high_bits'(p_banks - 1));
        assign ps_wr_lt_b2 = (ps_wr_hi < p_high_bits'(p_banks - 2));
        assign ps_wr_lt_b4 = (ps_wr_hi < p_high_bits'(p_banks - 4));
        always_comb begin
            ps_read_range[channel]  = 1'b0;
            ps_write_range[channel] = 1'b0;
            case (ia_layout_banks)
                p_bank_count_width'(1): begin
                    ps_read_range[channel]  = ps_rd_lt_b1;
                    ps_write_range[channel] = ps_wr_lt_b1;
                end
                p_bank_count_width'(2): begin
                    ps_read_range[channel]  = ps_rd_lt_b2;
                    ps_write_range[channel] = ps_wr_lt_b2;
                end
                p_bank_count_width'(4): begin
                    ps_read_range[channel]  = ps_rd_lt_b4;
                    ps_write_range[channel] = ps_wr_lt_b4;
                end
                default: begin end
            endcase
        end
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

        always_comb begin
            ps_fixed_read_addr[channel] = i_ps_read_addr[channel];
            ps_fixed_write_addr[channel] = i_ps_write_addr[channel];
            ps_fixed_read_match[channel] = 1'b1;
            ps_fixed_write_match[channel] = 1'b1;
            case (ia_layout_banks)
                p_bank_count_width'(1): begin
                    ps_fixed_read_addr[channel] = {
                        ps_rd_hi - p_high_bits'(p_max_ia_banks - 1),
                        i_ps_read_addr[channel][p_chunk_bits-1:0]};
                    ps_fixed_write_addr[channel] = {
                        ps_wr_hi - p_high_bits'(p_max_ia_banks - 1),
                        i_ps_write_addr[channel][p_chunk_bits-1:0]};
                    ps_fixed_read_match[channel] = ps_rd_hi >= p_high_bits'(p_max_ia_banks - 1);
                    ps_fixed_write_match[channel] = ps_wr_hi >= p_high_bits'(p_max_ia_banks - 1);
                end
                p_bank_count_width'(2): begin
                    ps_fixed_read_addr[channel] = {
                        ps_rd_hi - p_high_bits'(p_max_ia_banks - 2),
                        i_ps_read_addr[channel][p_chunk_bits-1:0]};
                    ps_fixed_write_addr[channel] = {
                        ps_wr_hi - p_high_bits'(p_max_ia_banks - 2),
                        i_ps_write_addr[channel][p_chunk_bits-1:0]};
                    ps_fixed_read_match[channel] = p_max_ia_banks == 2 || (|ps_rd_hi[p_high_bits-1:1]);
                    ps_fixed_write_match[channel] = p_max_ia_banks == 2 || (|ps_wr_hi[p_high_bits-1:1]);
                end
                default: begin end
            endcase
        end
        for (genvar bank = 1; bank < p_max_ia_banks; bank++) begin : g_shared_select
            assign ps_read_bank_match[channel][bank] =
                (ia_layout_banks == p_bank_count_width'(1) && ps_rd_hi == p_high_bits'(bank - 1)) ||
                (bank >= 2 && ia_layout_banks == p_bank_count_width'(2) && ps_rd_hi == p_high_bits'(bank - 2));
            assign ps_read_selection_eligible[channel][bank] =
                ps_read_eligible[channel] && ps_read_bank_match[channel][bank];
            assign ps_write_bank_match[channel][bank] =
                (ia_layout_banks == p_bank_count_width'(1) && ps_wr_hi == p_high_bits'(bank - 1)) ||
                (bank >= 2 && ia_layout_banks == p_bank_count_width'(2) && ps_wr_hi == p_high_bits'(bank - 2));
        end
        assign ps_read_bank_match[channel][0] = ps_fixed_read_match[channel];
        assign ps_read_selection_eligible[channel][0] = ps_read_eligible[channel] && ps_fixed_read_match[channel];
        for (genvar bank = 0; bank < p_max_ia_banks; bank++) begin : g_read_selection_enable
            ps_channel_read_enable u_read_enable (
                .i_read_request(i_ps_read_en[channel]), .i_address_valid(ps_read_range[channel]),
                .i_bank_match(ps_read_bank_match[channel][bank]), .i_access_enabled(access_enabled),
                .i_path_enable(i_access_enable), .o_enable(ps_read_select[channel][bank])
            );
        end
        assign ps_write_bank_match[channel][0] = ps_fixed_write_match[channel];
        for (genvar bank = 0; bank < p_max_ia_banks; bank++) begin : g_write_selection_enable
            logic destination_valid;
            assign destination_valid = ps_write_range[channel] && ps_write_bank_match[channel][bank];
            ps_channel_write_enable u_write_enable (
                .i_write_request(i_ps_write_en[channel]), .i_read_request(i_ps_read_en[channel]),
                .i_read_valid(ps_read_range[channel]), .i_address_equal(ps_address_equal[channel]),
                .i_destination_valid(destination_valid), .i_access_enabled(access_enabled),
                .o_selection_eligible(ps_write_selection_eligible[channel][bank]),
                .o_access_eligible(ps_write_access_eligible[channel][bank])
            );
            assign ps_write_select[channel][bank] = i_access_enable && ps_write_access_eligible[channel][bank];
        end
        if (p_max_ia_banks == 2) begin : g_ps_two_bank_return
            assign o_ps_read_data[channel] = ps_return_select_q[channel][0] ?
                ps_segment_read_data[channel][1] : ps_segment_read_data[channel][0];
        end else begin : g_ps_general_return
            assign o_ps_read_data[channel] = ps_segment_read_data[channel][ps_return_select_q[channel]];
        end
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                ps_return_select_q[channel] <= '0;
            end else if (ps_read_fire[channel]) begin
                ps_return_select_q[channel] <= '0;
                for (int bank = 1; bank < p_max_ia_banks; bank++) begin
                    if (ps_read_bank_match[channel][bank]) begin
                        ps_return_select_q[channel] <= p_ia_bank_bits'(bank);
                    end
                end
            end
        end
    end

    //! 3. IA 专用存储块
    //! -------------------

    logic ia_ram_i_wr_en, ia_ram_i_rd_en;
    logic [p_row_bits-1:0] ia_ram_i_wr_addr, ia_ram_i_rd_addr;
    logic [127:0] ia_ram_i_wr_data, ia_ram_o_rd_data;
    logic [15:0] ia_ram_i_wr_mask;
    assign ia_ram_i_wr_en = ia_bank_write_en[0];
    assign ia_ram_i_rd_en = ia_bank_read_en[0];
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

    //! 4. 可分配存储块与部分和专用区域
    //! ---------------------------------

    for (genvar bank = 1; bank < p_max_ia_banks; bank++) begin : g_shared_bank
        logic ia_selected;
        logic [1:0] return_chunk_q;
        logic [127:0] chunk_read_data [4];
        assign ia_selected = p_bank_count_width'(bank) < ia_layout_banks;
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
            logic ram_write_eligible, ram_read_eligible;
            logic [p_chunk_bits-1:0] ram_i_wr_addr, ram_i_rd_addr;
            logic [127:0] ram_i_wr_data, ram_o_rd_data;
            logic [15:0] ram_i_wr_mask;
            assign ram_write_eligible = (ia_bank_write_eligible[bank] &&
                ia_bank_write_addr[bank][p_row_bits-1:p_chunk_bits] == 2'(channel)) ||
                ps_write_selection_eligible[channel][bank];
            assign ram_i_wr_en = memory_access_enabled && ram_write_eligible;
            assign ram_read_eligible = (ia_bank_read_eligible[bank] &&
                ia_bank_read_addr[bank][p_row_bits-1:p_chunk_bits] == 2'(channel)) ||
                ps_read_selection_eligible[channel][bank];
            assign ram_i_rd_en = memory_access_enabled && ram_read_eligible;
            assign ram_i_wr_addr = ia_selected ? ia_bank_write_addr[bank][p_chunk_bits-1:0] :
                i_ps_write_addr[channel][p_chunk_bits-1:0];
            assign ram_i_rd_addr = ia_selected ? ia_bank_read_addr[bank][p_chunk_bits-1:0] :
                i_ps_read_addr[channel][p_chunk_bits-1:0];
            if (p_shared_write_stage && p_max_ia_banks == 2) begin : g_shared_write_stage
                assign ram_i_wr_data = ia_selected ? i_ia_shared_write_data : i_ps_write_data[channel];
            end else begin : g_general_write_stage
                assign ram_i_wr_data = ia_selected ? ia_bank_write_data[bank] : i_ps_write_data[channel];
            end
            assign ram_i_wr_mask = ia_selected ? ia_bank_write_mask[bank] : 16'hffff;
            if (p_independent_read_data) begin : g_qualified_response
                logic ia_read_qualified, ia_write_qualified;
                logic port_a_enable, port_a_read_allowed, port_b_enable;
                logic [1:0] ia_read_segment, ia_write_segment;
                logic [p_chunk_bits-1:0] port_a_addr, port_b_addr;
                logic [127:0] ia_write_data;
                for (genvar port_index = 0; port_index < 2; port_index++) begin : g_segment
                    assign ia_read_segment[port_index] =
                        ia_read_row[port_index][p_row_bits-1:p_chunk_bits] == 2'(channel);
                    assign ia_write_segment[port_index] =
                        ia_write_row[port_index][p_row_bits-1:p_chunk_bits] == 2'(channel);
                end
                ia_channel_segment_enable u_read_segment (
                    .i_first_request(ia_read_requests[bank][0]), .i_second_request(ia_read_requests[bank][1]),
                    .i_first_segment(ia_read_segment[0]), .i_second_segment(ia_read_segment[1]),
                    .i_permitted(1'b1), .i_access_enabled(access_enabled), .o_enable(ia_read_qualified)
                );
                ia_channel_segment_enable u_write_segment (
                    .i_first_request(ia_write_requests[bank][0]), .i_second_request(ia_write_requests[bank][1]),
                    .i_first_segment(ia_write_segment[0]), .i_second_segment(ia_write_segment[1]),
                    .i_permitted(ia_write_permitted[bank]), .i_access_enabled(access_enabled),
                    .o_enable(ia_write_qualified)
                );
                assign port_a_enable = i_ps_read_en[channel];
                assign port_a_read_allowed = access_enabled && ps_read_range[channel] &&
                    ps_read_bank_match[channel][bank];
                assign port_b_enable = ia_read_qualified;
                assign port_a_addr = ia_selected ? ia_bank_write_addr[bank][p_chunk_bits-1:0] :
                    i_ps_read_addr[channel][p_chunk_bits-1:0];
                assign port_b_addr = ia_selected ? ia_bank_read_addr[bank][p_chunk_bits-1:0] :
                    i_ps_write_addr[channel][p_chunk_bits-1:0];
                if (p_shared_write_stage && p_max_ia_banks == 2) begin : g_shared_data
                    assign ia_write_data = i_ia_shared_write_data;
                end else begin : g_port_data
                    assign ia_write_data = ia_bank_write_data[bank];
                end
                ia_ps_role_ram #(.p_depth(p_chunk_rows), .p_addr_width(p_chunk_bits)) u_ram (
                    .clk(clk), .i_access_enable(i_access_enable),
                    .i_a_enable(port_a_enable), .i_a_read_allowed(port_a_read_allowed), .i_a_write(ia_write_qualified),
                    .i_a_addr(port_a_addr), .i_a_data(ia_write_data), .i_a_mask(ia_bank_write_mask[bank]),
                    .o_a_data(ps_segment_read_data[channel][bank]),
                    .i_b_enable(port_b_enable),
                    .i_b_write(ps_write_access_eligible[channel][bank]),
                    .i_b_addr(port_b_addr), .i_b_data(i_ps_write_data[channel]),
                    .o_b_data(chunk_read_data[channel])
                );
            end else begin : g_held_response
                assign chunk_read_data[channel] = ram_o_rd_data;
                assign ps_segment_read_data[channel][bank] = ram_o_rd_data;
                regfile #(.p_data_width(128), .p_depth(p_chunk_rows), .p_addr_width(p_chunk_bits), .p_write_unit(8)) u_ram (
                    .clk(clk), .i_wr_en(ram_i_wr_en), .i_wr_addr(ram_i_wr_addr),
                    .i_wr_data(ram_i_wr_data), .i_wr_mask(ram_i_wr_mask),
                    .i_rd_en(ram_i_rd_en), .i_rd_addr(ram_i_rd_addr), .o_rd_data(ram_o_rd_data)
                );
            end
        end
    end
    for (genvar channel = 0; channel < 4; channel++) begin : g_fixed_channel
        logic ram_i_wr_en, ram_i_rd_en;
        logic [p_fixed_bits-1:0] ram_i_wr_addr, ram_i_rd_addr;
        logic [127:0] ram_i_wr_data, ram_o_rd_data;
        logic ram_i_wr_mask;
        assign ram_i_wr_en = ps_write_select[channel][0];
        assign ram_i_rd_en = ps_read_select[channel][0];
        assign ram_i_wr_addr = p_fixed_bits'(ps_fixed_write_addr[channel]);
        assign ram_i_rd_addr = p_fixed_bits'(ps_fixed_read_addr[channel]);
        assign ram_i_wr_data = i_ps_write_data[channel];
        assign ram_i_wr_mask = 1'b1;
        assign ps_segment_read_data[channel][0] = ram_o_rd_data;
        regfile #(.p_data_width(128), .p_depth(p_fixed_rows), .p_addr_width(p_fixed_bits), .p_write_unit(128)) u_ram (
            .clk(clk), .i_wr_en(ram_i_wr_en), .i_wr_addr(ram_i_wr_addr),
            .i_wr_data(ram_i_wr_data), .i_wr_mask(ram_i_wr_mask),
            .i_rd_en(ram_i_rd_en), .i_rd_addr(ram_i_rd_addr), .o_rd_data(ram_o_rd_data)
        );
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

// ---- Folded from rtl/npu/buffers/shared/ia_ps_role_ram.sv ----
// 共享存储段采用两个独立地址端口，端口 A 写入 IA 或读取部分和，端口 B 执行相反职责。
// 写入会更新未拥有该段的通路输出；当前拥有者的读输出在相邻读取之间持续保持。
module ia_ps_role_ram #(
    parameter int p_depth = 128,
    parameter int p_addr_width = $clog2(p_depth)
) (
    input wire clk, // 工作时钟
    input wire i_access_enable, // 统一允许本周期的存储访问
    input wire i_a_enable, // 端口 A 的部分和读取请求
    input wire i_a_read_allowed, // 端口 A 读取地址及当前配置允许访问
    input wire i_a_write, // 端口 A 写入 IA 数据
    input wire [p_addr_width-1:0] i_a_addr, // 端口 A 的共享行地址
    input wire [127:0] i_a_data, // 端口 A 的 IA 写入数据
    input wire [15:0] i_a_mask, // 端口 A 的逐字节写入掩码
    output wire [127:0] o_a_data, // 端口 A 同步返回的部分和数据
    input wire i_b_enable, // 端口 B 的 IA 读取使能
    input wire i_b_write, // 端口 B 写入部分和数据
    input wire [p_addr_width-1:0] i_b_addr, // 端口 B 的共享行地址
    input wire [127:0] i_b_data, // 端口 B 的完整部分和写入数据
    output wire [127:0] o_b_data // 端口 B 同步返回的 IA 数据
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic [127:0] o_a_data_int;
    assign o_a_data = o_a_data_int;
    logic [127:0] o_b_data_int;
    assign o_b_data = o_b_data_int;

    logic [127:0] memory [p_depth];

    always_ff @(posedge clk) begin
        for (int byte_index = 0; byte_index < 16; byte_index++) begin
            if (i_access_enable && i_a_write && i_a_mask[byte_index]) begin
                memory[i_a_addr][8*byte_index +: 8] <= i_a_data[8*byte_index +: 8];
            end
        end
        if (i_access_enable && ((i_a_enable && i_a_read_allowed) || i_a_write)) begin
            o_a_data_int <= memory[i_a_addr];
        end
    end
    always_ff @(posedge clk) begin
        if (i_access_enable && i_b_write) begin
            memory[i_b_addr] <= i_b_data;
        end
        if (i_access_enable && (i_b_enable || i_b_write)) begin
            o_b_data_int <= memory[i_b_addr];
        end
    end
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
