// SPDX-License-Identifier: Apache-2.0
// =============================================================================
// 模块名称：ia_ps_shared_ram
// 功能说明：输入激活（IA）与部分和（PS）共享片上存储阵列。
//           将多个物理存储体（1R1W、128 位宽、支持逐字节写掩码）按任务配置
//           动态划分为 IA 区（1/2/4 块，低位交织）与 PS 区（剩余块，高位寻址）。
//           关键优化设计：
//           1. 将 IA（2 端口）与 PS（4 端口）仲裁按物理块角色（纯 IA、共享、纯 PS）
//              解耦，直接生成紧凑的 1/2 位端口选择编码，替代 6 路宽位宽或门树；
//           2. 仅对 128 位写数据多路选择保留紧凑编码信号，解除控制/行比较路径上的
//              综合阻隔，并将全局故障判定与按块冲突路径解耦，大幅压缩组合深度；
//           3. 将 access_enabled 门控移至物理存储使能与故障锁存末端，切断
//              capacity_fault 经仲裁与冲突树返回自身的超长组合环路；
//           4. PS 读返回采用寄存器化两级 4:1 选择编码（每比特严格映射为 2 级 LUT6），
//              IA 读返回采用 2 位选择单级 4:1 LUT6，显著降低 LUT 占用与组合逻辑深度。
// =============================================================================
`timescale 1ns/1ps
`default_nettype none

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
module ia_ps_shared_ram #(
    parameter int BANK_BYTES      = 2048,
    parameter int TOTAL_BYTES     = 14336,
    parameter int IA_ADDR_BITS    = $clog2(TOTAL_BYTES / 16),
    parameter int PS_ADDR_BITS    = $clog2(TOTAL_BYTES / 16),
    localparam int BANK_COUNT_BITS = $clog2(TOTAL_BYTES / BANK_BYTES + 1)
) (
    input wire                       clk,                  // 模块工作时钟
    input wire                       rst_n,                // 低有效异步复位
    input wire                       cfg_valid,            // 共享存储分配配置有效脉冲
    input wire [BANK_COUNT_BITS-1:0] cfg_ia_banks,         // 分配给 IA 区的物理存储块数量（合法值 1/2/4）
    input wire [BANK_COUNT_BITS-1:0] cfg_scratch_banks = '0, // 分配给跨层 Scratchpad 的顶部物理存储块数
    output wire                            capacity_fault,       // 容量配置非法、越界访问或端口冲突故障锁存标志
    input wire [1:0]                 ia_read_en,           // 2 路 IA 通道读使能
    input wire [1:0]                 ia_write_en,          // 2 路 IA 通道写使能
    input wire [IA_ADDR_BITS-1:0]    ia_read_addr  [0:1],  // 2 路 IA 通道 128 位字读地址
    input wire [IA_ADDR_BITS-1:0]    ia_write_addr [0:1],  // 2 路 IA 通道 128 位字写地址
    output wire      [127:0]               ia_read_data  [0:1],  // 2 路 IA 通道同步返回的 128 位读数据
    input wire [127:0]               ia_write_data [0:1],  // 2 路 IA 通道 128 位写数据
    input wire [15:0]                ia_write_mask [0:1],  // 2 路 IA 通道逐字节写掩码
    input wire [3:0]                 ps_read_en,           // 4 路 PS 通道读使能
    input wire [3:0]                 ps_write_en,          // 4 路 PS 通道写使能
    input wire [PS_ADDR_BITS-1:0]    ps_read_addr  [0:3],  // 4 路 PS 通道 128 位字读地址
    input wire [PS_ADDR_BITS-1:0]    ps_write_addr [0:3],  // 4 路 PS 通道 128 位字写地址
    output wire      [127:0]               ps_read_data  [0:3],  // 4 路 PS 通道同步返回的 128 位读数据
    input wire [127:0]               ps_write_data [0:3],  // 4 路 PS 通道 128 位写数据
    input wire                       sp_rd_en = 1'b0,      // 跨层 Scratchpad 128 位同步读使能
    input wire [IA_ADDR_BITS-1:0]    sp_rd_addr = '0,      // 跨层 Scratchpad 128 位字读地址
    output wire [127:0]              sp_rd_data,           // 跨层 Scratchpad 同步返回的 128 位读数据
    input wire                       sp_wr_en = 1'b0,      // 跨层 Scratchpad 128 位写使能
    input wire [IA_ADDR_BITS-1:0]    sp_wr_addr = '0,      // 跨层 Scratchpad 128 位字写地址
    input wire [127:0]               sp_wr_data = 128'd0,  // 跨层 Scratchpad 128 位写数据
    input wire [15:0]                sp_wr_mask = 16'd0    // 跨层 Scratchpad 16 位逐字节写掩码
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic capacity_fault_int;
    assign capacity_fault = capacity_fault_int;

    //! 0. 常量与内部信号
    //! --------------------
    localparam int p_banks      = TOTAL_BYTES / BANK_BYTES;
    localparam int p_rows       = BANK_BYTES / 16;
    localparam int p_row_bits   = $clog2(p_rows);
    localparam int p_bank_bits  = (p_banks <= 1) ? 1 : $clog2(p_banks);
    localparam int p_ps_hi_bits = (PS_ADDR_BITS > p_row_bits) ? (PS_ADDR_BITS - p_row_bits) : 1;

    logic configured;
    logic [BANK_COUNT_BITS-1:0] ia_banks_q;
    logic cfg_ia_is_1, cfg_ia_is_2, cfg_ia_is_4;
    logic valid_configuration, access_enabled;
    logic any_req_en, raw_access_fault;

    logic [p_banks-1:0]    read_en, write_en;
    logic [p_row_bits-1:0] read_addr [p_banks], write_addr [p_banks];
    logic [127:0]          write_data [p_banks], read_data [p_banks];
    logic [15:0]           write_mask [p_banks];

    logic [p_row_bits-1:0] ia_read_row [2], ia_write_row [2];
    logic [1:0]            ia_read_bank [2], ia_write_bank [2];
    logic [1:0]            ia_read_range, ia_write_range;
    logic [1:0]            ia_wr_mask_nonzero;
    logic                  ia_addr_eq [2][2];

    logic [p_ps_hi_bits-1:0] ps_read_bank_off [4], ps_write_bank_off [4];
    logic [3:0]              ps_read_range, ps_write_range;
    logic [p_bank_bits-1:0]  ps_return_bank [4];
    logic [1:0]              ps_return_top_sel [4];
    logic [15:0]             ps_col_global_terms;
    logic [5:0]              ps_rd_conf_terms, ps_wr_conf_terms;
    logic [3:0]              ia_col_global_terms;
    logic                    ia_rd_conf_global, ia_wr_conf_global;

    logic [1:0]             ia_read_bank_hold [2];
    logic [p_bank_bits-1:0] ps_read_bank_hold [4];
    logic [1:0]             ps_read_top_sel_q [4];

    //! 1. 全局配置译码、地址拆分与输入侧全局故障预检测
    //! ------------------------------------------------
    localparam int p_sp_bank_bits = (IA_ADDR_BITS > p_row_bits) ? (IA_ADDR_BITS - p_row_bits) : 1;
    wire [BANK_COUNT_BITS-1:0] avail_banks =
        (cfg_scratch_banks < BANK_COUNT_BITS'(p_banks)) ?
        (BANK_COUNT_BITS'(p_banks) - cfg_scratch_banks) : '0;
    wire [p_sp_bank_bits-1:0] sp_rd_rel_bank = sp_rd_addr[IA_ADDR_BITS-1:p_row_bits];
    wire [p_row_bits-1:0]     sp_rd_row      = sp_rd_addr[p_row_bits-1:0];
    wire [p_sp_bank_bits-1:0] sp_wr_rel_bank = sp_wr_addr[IA_ADDR_BITS-1:p_row_bits];
    wire [p_row_bits-1:0]     sp_wr_row      = sp_wr_addr[p_row_bits-1:0];
    logic [p_banks-1:0] bank_is_scratch;
    assign bank_is_scratch[0] = 1'b0;
    for (genvar sb = 1; sb < p_banks; sb++) begin : g_scratch_mask
        assign bank_is_scratch[sb] = (BANK_COUNT_BITS'(p_banks - 1 - sb) < cfg_scratch_banks);
    end
    assign valid_configuration = ((cfg_ia_banks == BANK_COUNT_BITS'(1)) ||
                                  (cfg_ia_banks == BANK_COUNT_BITS'(2)) ||
                                  (cfg_ia_banks == BANK_COUNT_BITS'(4))) &&
                                 (cfg_ia_banks < avail_banks);
    assign access_enabled = configured && !capacity_fault_int && !cfg_valid;

    // ia_banks_q 仅在合法配置（1/2/4）下更新且复位为 1，天然独热编码，直接按位引出以消除 3 位译码开销。
    assign cfg_ia_is_1 = ia_banks_q[0];
    assign cfg_ia_is_2 = ia_banks_q[1];
    assign cfg_ia_is_4 = ia_banks_q[2];

    assign any_req_en = (|ia_read_en) || (|ia_write_en) || (|ps_read_en) || (|ps_write_en);

    // 全局冲突与同址读写故障直接基于输入地址并行预计算，与按块仲裁路径完全解耦。
    generate
        for (genvar r = 0; r < 2; r++) begin : g_ia_eq_r
            for (genvar w = 0; w < 2; w++) begin : g_ia_eq_w
                assign ia_addr_eq[r][w] = (ia_read_addr[r] == ia_write_addr[w]);
                assign ia_col_global_terms[2 * r + w] = ia_read_en[r] && ia_write_en[w] &&
                                                        ia_wr_mask_nonzero[w] && ia_addr_eq[r][w];
            end
        end

        for (genvar r = 0; r < 4; r++) begin : g_ps_eq_r
            for (genvar w = 0; w < 4; w++) begin : g_ps_eq_w
                assign ps_col_global_terms[4 * r + w] = ps_read_en[r] && ps_write_en[w] &&
                                                        (ps_read_addr[r] == ps_write_addr[w]);
            end
        end

        // IA 按 1、2、4 块低位交织：低位选块，高位选行；同时预计算每路写掩码是否非零。
        for (genvar port_index = 0; port_index < 2; port_index++) begin : g_ia_address
            logic [IA_ADDR_BITS-1:0] read_row_full, write_row_full;
            always_comb begin
                ia_read_bank[port_index]  = 2'd0;
                ia_write_bank[port_index] = 2'd0;
                read_row_full             = ia_read_addr[port_index];
                write_row_full            = ia_write_addr[port_index];
                if (cfg_ia_is_2) begin
                    ia_read_bank[port_index]  = {1'b0, ia_read_addr[port_index][0]};
                    ia_write_bank[port_index] = {1'b0, ia_write_addr[port_index][0]};
                    read_row_full             = ia_read_addr[port_index] >> 1;
                    write_row_full            = ia_write_addr[port_index] >> 1;
                end else if (cfg_ia_is_4) begin
                    ia_read_bank[port_index]  = ia_read_addr[port_index][1:0];
                    ia_write_bank[port_index] = ia_write_addr[port_index][1:0];
                    read_row_full             = ia_read_addr[port_index] >> 2;
                    write_row_full            = ia_write_addr[port_index] >> 2;
                end
            end
            assign ia_read_row[port_index]        = p_row_bits'(read_row_full);
            assign ia_write_row[port_index]       = p_row_bits'(write_row_full);
            assign ia_read_range[port_index]      = (int'(read_row_full) < p_rows);
            assign ia_write_range[port_index]     = (int'(write_row_full) < p_rows);
            assign ia_wr_mask_nonzero[port_index] = |ia_write_mask[port_index];
        end

        // PS 高位为相对块号，按固定偏移映射物理块号并预计算两级 4:1 返回选择编码。
        for (genvar port_index = 0; port_index < 4; port_index++) begin : g_ps_address
            if (PS_ADDR_BITS > p_row_bits) begin : g_hi_slice
                assign ps_read_bank_off[port_index]  = ps_read_addr[port_index][PS_ADDR_BITS-1:p_row_bits];
                assign ps_write_bank_off[port_index] = ps_write_addr[port_index][PS_ADDR_BITS-1:p_row_bits];
            end else begin : g_hi_zero
                assign ps_read_bank_off[port_index]  = '0;
                assign ps_write_bank_off[port_index] = '0;
            end

            assign ps_read_range[port_index] =
                (cfg_ia_is_1 && (int'(ps_read_bank_off[port_index]) < (int'(avail_banks) - 1))) ||
                (cfg_ia_is_2 && (int'(ps_read_bank_off[port_index]) < (int'(avail_banks) - 2))) ||
                (cfg_ia_is_4 && (int'(ps_read_bank_off[port_index]) < (int'(avail_banks) - 4)));

            assign ps_write_range[port_index] =
                (cfg_ia_is_1 && (int'(ps_write_bank_off[port_index]) < (int'(avail_banks) - 1))) ||
                (cfg_ia_is_2 && (int'(ps_write_bank_off[port_index]) < (int'(avail_banks) - 2))) ||
                (cfg_ia_is_4 && (int'(ps_write_bank_off[port_index]) < (int'(avail_banks) - 4)));

            always_comb begin
                if (cfg_ia_is_1) begin
                    ps_return_bank[port_index] = p_bank_bits'(ps_read_bank_off[port_index]) + p_bank_bits'(1);
                end else if (cfg_ia_is_2) begin
                    ps_return_bank[port_index] = p_bank_bits'(ps_read_bank_off[port_index]) + p_bank_bits'(2);
                end else begin
                    ps_return_bank[port_index] = p_bank_bits'(ps_read_bank_off[port_index]) + p_bank_bits'(4);
                end
            end

            // 当 p_banks 在 5..7 之间时，预编码第二级 4:1 选择（00->0..3, 01->4, 10->5, 11->6）
            always_comb begin
                ps_return_top_sel[port_index] = 2'd0;
                if (p_banks > 4 && p_banks <= 7) begin
                    if (ps_return_bank[port_index][2]) begin
                        case (ps_return_bank[port_index][1:0])
                            2'd0:    ps_return_top_sel[port_index] = 2'd1;
                            2'd1:    ps_return_top_sel[port_index] = 2'd2;
                            2'd2:    ps_return_top_sel[port_index] = 2'd3;
                            default: ps_return_top_sel[port_index] = 2'd0;
                        endcase
                    end
                end
            end
        end
    endgenerate

    // 两两端口同块冲突直接比较块号，避免经由按块请求译码再汇聚。
    assign ia_rd_conf_global = ia_read_en[0]  && ia_read_en[1]  && (ia_read_bank[0]  == ia_read_bank[1]);
    assign ia_wr_conf_global = ia_write_en[0] && ia_write_en[1] && (ia_write_bank[0] == ia_write_bank[1]);

    assign ps_rd_conf_terms[0] = ps_read_en[0] && ps_read_en[1] && (ps_read_bank_off[0] == ps_read_bank_off[1]);
    assign ps_rd_conf_terms[1] = ps_read_en[0] && ps_read_en[2] && (ps_read_bank_off[0] == ps_read_bank_off[2]);
    assign ps_rd_conf_terms[2] = ps_read_en[0] && ps_read_en[3] && (ps_read_bank_off[0] == ps_read_bank_off[3]);
    assign ps_rd_conf_terms[3] = ps_read_en[1] && ps_read_en[2] && (ps_read_bank_off[1] == ps_read_bank_off[2]);
    assign ps_rd_conf_terms[4] = ps_read_en[1] && ps_read_en[3] && (ps_read_bank_off[1] == ps_read_bank_off[3]);
    assign ps_rd_conf_terms[5] = ps_read_en[2] && ps_read_en[3] && (ps_read_bank_off[2] == ps_read_bank_off[3]);

    assign ps_wr_conf_terms[0] = ps_write_en[0] && ps_write_en[1] && (ps_write_bank_off[0] == ps_write_bank_off[1]);
    assign ps_wr_conf_terms[1] = ps_write_en[0] && ps_write_en[2] && (ps_write_bank_off[0] == ps_write_bank_off[2]);
    assign ps_wr_conf_terms[2] = ps_write_en[0] && ps_write_en[3] && (ps_write_bank_off[0] == ps_write_bank_off[3]);
    assign ps_wr_conf_terms[3] = ps_write_en[1] && ps_write_en[2] && (ps_write_bank_off[1] == ps_write_bank_off[2]);
    assign ps_wr_conf_terms[4] = ps_write_en[1] && ps_write_en[3] && (ps_write_bank_off[1] == ps_write_bank_off[3]);
    assign ps_wr_conf_terms[5] = ps_write_en[2] && ps_write_en[3] && (ps_write_bank_off[2] == ps_write_bank_off[3]);

    assign raw_access_fault = ia_rd_conf_global || ia_wr_conf_global || (|ia_col_global_terms) ||
                              (|ps_rd_conf_terms) || (|ps_wr_conf_terms) || (|ps_col_global_terms) ||
                              (|(ia_read_en  & ~ia_read_range))  ||
                              (|(ia_write_en & ~ia_write_range)) ||
                              (|(ps_read_en  & ~ps_read_range))  ||
                              (|(ps_write_en & ~ps_write_range));

    //! 2. 按物理块角色解耦的仲裁、路由与写抑制检测
    //! --------------------------------------------
    generate
        for (genvar bank = 0; bank < p_banks; bank++) begin : g_port_route
            logic rd_any_raw, wr_any_raw;
            logic collision_raw;

            if (bank == 0) begin : g_ia_only
                // 第 0 块恒属于 IA，仅需 2 路 IA 仲裁与 2:1 路由。
                logic [1:0] ia_rd_req, ia_wr_req;
                logic [1:0] ia_rd_grant, ia_wr_grant;
                logic ia_rd_sel, ia_wr_sel;
                logic [3:0] ia_col_terms;

                for (genvar p = 0; p < 2; p++) begin : g_ia_req
                    assign ia_rd_req[p] = ia_read_en[p]  && ia_read_range[p]  && (ia_read_bank[p]  == 2'd0);
                    assign ia_wr_req[p] = ia_write_en[p] && ia_write_range[p] && (ia_write_bank[p] == 2'd0);
                end

                assign ia_rd_grant[0] = ia_rd_req[0];
                assign ia_rd_grant[1] = ia_rd_req[1] && !ia_rd_req[0];
                assign ia_wr_grant[0] = ia_wr_req[0];
                assign ia_wr_grant[1] = ia_wr_req[1] && !ia_wr_req[0];
                assign ia_rd_sel      = !ia_rd_req[0];
                assign ia_wr_sel      = !ia_wr_req[0];
                assign rd_any_raw     = ia_rd_req[0] || ia_rd_req[1];
                assign wr_any_raw     = ia_wr_req[0] || ia_wr_req[1];

                assign read_addr[bank]  = ia_rd_sel ? ia_read_row[1]   : ia_read_row[0];
                assign write_addr[bank] = ia_wr_sel ? ia_write_row[1]  : ia_write_row[0];
                assign write_data[bank] = ia_wr_sel ? ia_write_data[1] : ia_write_data[0];
                assign write_mask[bank] = ia_wr_sel ? ia_write_mask[1] : ia_write_mask[0];

                for (genvar r = 0; r < 2; r++) begin : g_col_r
                    for (genvar w = 0; w < 2; w++) begin : g_col_w
                        assign ia_col_terms[2 * r + w] = ia_rd_grant[r] && ia_wr_grant[w] &&
                                                         ia_wr_mask_nonzero[w] && ia_addr_eq[r][w];
                    end
                end
                assign collision_raw = |ia_col_terms;

            end else if (bank >= 4) begin : g_ps_only
                // 第 4 及以上块恒属于 PS，仅需 4 路 PS 仲裁与 4:1 LUT6 路由，写掩码恒全 1。
                logic [3:0] ps_rd_req, ps_wr_req;
                logic [1:0] ps_rd_sel, ps_wr_sel_ctrl;
                logic [1:0] ps_wr_sel_data;
                logic same_row;

                for (genvar p = 0; p < 4; p++) begin : g_ps_req
                    logic rd_hit, wr_hit;
                    assign rd_hit =
                        (cfg_ia_is_1 && (int'(ps_read_bank_off[p]) == (bank - 1))) ||
                        (cfg_ia_is_2 && (int'(ps_read_bank_off[p]) == (bank - 2))) ||
                        (cfg_ia_is_4 && (int'(ps_read_bank_off[p]) == (bank - 4)));
                    assign wr_hit =
                        (cfg_ia_is_1 && (int'(ps_write_bank_off[p]) == (bank - 1))) ||
                        (cfg_ia_is_2 && (int'(ps_write_bank_off[p]) == (bank - 2))) ||
                        (cfg_ia_is_4 && (int'(ps_write_bank_off[p]) == (bank - 4)));
                    assign ps_rd_req[p] = ps_read_en[p]  && rd_hit;
                    assign ps_wr_req[p] = ps_write_en[p] && wr_hit;
                end

                assign ps_rd_sel[1]      = !(ps_rd_req[0] || ps_rd_req[1]);
                assign ps_rd_sel[0]      = !ps_rd_req[0] && (ps_rd_req[1] || !ps_rd_req[2]);
                assign ps_wr_sel_ctrl[1] = !(ps_wr_req[0] || ps_wr_req[1]);
                assign ps_wr_sel_ctrl[0] = !ps_wr_req[0] && (ps_wr_req[1] || !ps_wr_req[2]);
                assign ps_wr_sel_data[1] = !(ps_wr_req[0] || ps_wr_req[1]);
                assign ps_wr_sel_data[0] = !ps_wr_req[0] && (ps_wr_req[1] || !ps_wr_req[2]);

                assign rd_any_raw = |ps_rd_req;
                assign wr_any_raw = |ps_wr_req;

                assign read_addr[bank]  = ps_rd_sel[1] ?
                    (ps_rd_sel[0] ? ps_read_addr[3][p_row_bits-1:0]  : ps_read_addr[2][p_row_bits-1:0]) :
                    (ps_rd_sel[0] ? ps_read_addr[1][p_row_bits-1:0]  : ps_read_addr[0][p_row_bits-1:0]);
                assign write_addr[bank] = ps_wr_sel_ctrl[1] ?
                    (ps_wr_sel_ctrl[0] ? ps_write_addr[3][p_row_bits-1:0] : ps_write_addr[2][p_row_bits-1:0]) :
                    (ps_wr_sel_ctrl[0] ? ps_write_addr[1][p_row_bits-1:0] : ps_write_addr[0][p_row_bits-1:0]);
                assign write_data[bank] = ps_wr_sel_data[1] ?
                    (ps_wr_sel_data[0] ? ps_write_data[3] : ps_write_data[2]) :
                    (ps_wr_sel_data[0] ? ps_write_data[1] : ps_write_data[0]);
                assign write_mask[bank] = 16'hFFFF;

                assign same_row      = (read_addr[bank] == write_addr[bank]);
                assign collision_raw = rd_any_raw && wr_any_raw && same_row;

            end else begin : g_shared_role
                // 第 1..3 块按 ia_banks_q 在 IA 与 PS 角色间互斥切换。
                logic ia_bank;
                logic [1:0] ia_rd_req, ia_wr_req;
                logic [1:0] ia_rd_grant, ia_wr_grant;
                logic [3:0] ps_rd_req, ps_wr_req;
                logic ia_rd_sel, ia_wr_sel;
                logic [1:0] ps_rd_sel, ps_wr_sel_ctrl;
                logic [1:0] ps_wr_sel_data;
                logic ia_rd_any, ia_wr_any, ps_rd_any, ps_wr_any;
                logic [3:0] ia_col_terms;
                logic ps_same_row, ps_col, ia_col;
                logic [p_row_bits-1:0] ps_rd_row_mux, ps_wr_row_mux;
                logic [127:0]          ps_wr_data_mux;

                assign ia_bank = (bank == 1) ? !cfg_ia_is_1 : cfg_ia_is_4;

                for (genvar p = 0; p < 2; p++) begin : g_ia_req
                    assign ia_rd_req[p] = ia_read_en[p]  && ia_read_range[p]  && (ia_read_bank[p]  == 2'(bank));
                    assign ia_wr_req[p] = ia_write_en[p] && ia_write_range[p] && (ia_write_bank[p] == 2'(bank));
                end

                for (genvar p = 0; p < 4; p++) begin : g_ps_req
                    logic rd_hit, wr_hit;
                    assign rd_hit =
                        (cfg_ia_is_1 && (int'(ps_read_bank_off[p]) == (bank - 1))) ||
                        (cfg_ia_is_2 && (bank >= 2) && (int'(ps_read_bank_off[p]) == (bank - 2)));
                    assign wr_hit =
                        (cfg_ia_is_1 && (int'(ps_write_bank_off[p]) == (bank - 1))) ||
                        (cfg_ia_is_2 && (bank >= 2) && (int'(ps_write_bank_off[p]) == (bank - 2)));
                    assign ps_rd_req[p] = ps_read_en[p]  && rd_hit;
                    assign ps_wr_req[p] = ps_write_en[p] && wr_hit;
                end

                assign ia_rd_grant[0]    = ia_rd_req[0];
                assign ia_rd_grant[1]    = ia_rd_req[1] && !ia_rd_req[0];
                assign ia_wr_grant[0]    = ia_wr_req[0];
                assign ia_wr_grant[1]    = ia_wr_req[1] && !ia_wr_req[0];
                assign ia_rd_sel         = !ia_rd_req[0];
                assign ia_wr_sel         = !ia_wr_req[0];
                assign ps_rd_sel[1]      = !(ps_rd_req[0] || ps_rd_req[1]);
                assign ps_rd_sel[0]      = !ps_rd_req[0] && (ps_rd_req[1] || !ps_rd_req[2]);
                assign ps_wr_sel_ctrl[1] = !(ps_wr_req[0] || ps_wr_req[1]);
                assign ps_wr_sel_ctrl[0] = !ps_wr_req[0] && (ps_wr_req[1] || !ps_wr_req[2]);
                assign ps_wr_sel_data[1] = !(ps_wr_req[0] || ps_wr_req[1]);
                assign ps_wr_sel_data[0] = !ps_wr_req[0] && (ps_wr_req[1] || !ps_wr_req[2]);

                assign ia_rd_any  = ia_rd_req[0] || ia_rd_req[1];
                assign ia_wr_any  = ia_wr_req[0] || ia_wr_req[1];
                assign ps_rd_any  = |ps_rd_req;
                assign ps_wr_any  = |ps_wr_req;
                assign rd_any_raw = ia_bank ? ia_rd_any : ps_rd_any;
                assign wr_any_raw = ia_bank ? ia_wr_any : ps_wr_any;

                // PS 4:1（1 LUT6/bit）+ 角色与 IA 2:1 合并（1 LUT5/bit），显式多路选择避免 sv2v 乘法器综合
                assign ps_rd_row_mux    = ps_rd_sel[1] ?
                    (ps_rd_sel[0] ? ps_read_addr[3][p_row_bits-1:0]  : ps_read_addr[2][p_row_bits-1:0]) :
                    (ps_rd_sel[0] ? ps_read_addr[1][p_row_bits-1:0]  : ps_read_addr[0][p_row_bits-1:0]);
                assign ps_wr_row_mux    = ps_wr_sel_ctrl[1] ?
                    (ps_wr_sel_ctrl[0] ? ps_write_addr[3][p_row_bits-1:0] : ps_write_addr[2][p_row_bits-1:0]) :
                    (ps_wr_sel_ctrl[0] ? ps_write_addr[1][p_row_bits-1:0] : ps_write_addr[0][p_row_bits-1:0]);
                assign ps_wr_data_mux   = ps_wr_sel_data[1] ?
                    (ps_wr_sel_data[0] ? ps_write_data[3] : ps_write_data[2]) :
                    (ps_wr_sel_data[0] ? ps_write_data[1] : ps_write_data[0]);
                assign read_addr[bank]  = ia_bank ? (ia_rd_sel ? ia_read_row[1]   : ia_read_row[0])   : ps_rd_row_mux;
                assign write_addr[bank] = ia_bank ? (ia_wr_sel ? ia_write_row[1]  : ia_write_row[0])  : ps_wr_row_mux;
                assign write_data[bank] = ia_bank ? (ia_wr_sel ? ia_write_data[1] : ia_write_data[0]) : ps_wr_data_mux;
                assign write_mask[bank] = ia_bank ? (ia_wr_sel ? ia_write_mask[1] : ia_write_mask[0]) : 16'hFFFF;

                for (genvar r = 0; r < 2; r++) begin : g_col_r
                    for (genvar w = 0; w < 2; w++) begin : g_col_w
                        assign ia_col_terms[2 * r + w] = ia_rd_grant[r] && ia_wr_grant[w] &&
                                                         ia_wr_mask_nonzero[w] && ia_addr_eq[r][w];
                    end
                end
                assign ia_col        = |ia_col_terms;
                assign ps_same_row   = (ps_rd_row_mux == ps_wr_row_mux);
                assign ps_col        = ps_rd_any && ps_wr_any && ps_same_row;
                assign collision_raw = ia_bank ? ia_col : ps_col;
            end

            // access_enabled 仅在最终 BRAM 使能处门控，不参与前端仲裁与冲突树
            assign read_en[bank]  = access_enabled && rd_any_raw;
            assign write_en[bank] = access_enabled && wr_any_raw && !collision_raw;
        end
    endgenerate

    //! 3. 配置状态、故障锁存与读返回块号寄存
    //! ----------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            configured     <= 1'b0;
            ia_banks_q     <= BANK_COUNT_BITS'(1);
            capacity_fault_int <= 1'b0;
            for (int port_index = 0; port_index < 2; port_index++) begin
                ia_read_bank_hold[port_index] <= 2'd0;
            end
            for (int port_index = 0; port_index < 4; port_index++) begin
                ps_read_bank_hold[port_index] <= '0;
                ps_read_top_sel_q[port_index] <= 2'd0;
            end
        end else begin
            if (cfg_valid) begin
                configured <= valid_configuration;
                if (valid_configuration) begin
                    ia_banks_q <= cfg_ia_banks;
                end
                capacity_fault_int <= !valid_configuration || any_req_en;
            end else if (!capacity_fault_int) begin
                if (configured ? raw_access_fault : any_req_en) begin
                    capacity_fault_int <= 1'b1;
                end
            end

            if (access_enabled) begin
                for (int port_index = 0; port_index < 2; port_index++) begin
                    if (ia_read_en[port_index]) begin
                        ia_read_bank_hold[port_index] <= ia_read_bank[port_index];
                    end
                end
                for (int port_index = 0; port_index < 4; port_index++) begin
                    if (ps_read_en[port_index] && ps_read_range[port_index]) begin
                        ps_read_bank_hold[port_index] <= ps_return_bank[port_index];
                        ps_read_top_sel_q[port_index] <= ps_return_top_sel[port_index];
                    end
                end
            end
        end
    end

    //! 4. 读数据选择与物理存储体例化
    //! --------------------------------
    generate
        // IA 仅访问 0..3 号物理存储体，使用 2 位选择实现单级 4:1 LUT6 读返回
        for (genvar port_index = 0; port_index < 2; port_index++) begin : g_ia_return
            logic [1:0] sel;
            assign sel = ia_read_bank_hold[port_index];
            assign ia_read_data[port_index] = sel[1] ?
                (sel[0] ? read_data[3] : read_data[2]) :
                (sel[0] ? read_data[1] : read_data[0]);
        end

        // PS 读返回：5..7 块采用寄存器化两级 4:1（每比特严格 2 级 LUT6），其余规格调用通用多路器
        for (genvar port_index = 0; port_index < 4; port_index++) begin : g_ps_return
            if (p_banks > 4 && p_banks <= 7) begin : g_two_level_4to1
                logic [1:0]   grp_sel, top_sel;
                logic [127:0] group0_data;
                logic [127:0] hi_data [3];

                assign grp_sel = ps_read_bank_hold[port_index][1:0];
                assign top_sel = ps_read_top_sel_q[port_index];

                for (genvar idx = 0; idx < 3; idx++) begin : g_hi_pad
                    if ((4 + idx) < p_banks) begin : g_present
                        assign hi_data[idx] = read_data[4 + idx];
                    end else begin : g_zero
                        assign hi_data[idx] = 128'd0;
                    end
                end

                assign group0_data = grp_sel[1] ?
                    (grp_sel[0] ? read_data[3] : read_data[2]) :
                    (grp_sel[0] ? read_data[1] : read_data[0]);

                assign ps_read_data[port_index] = top_sel[1] ?
                    (top_sel[0] ? hi_data[2] : hi_data[1]) :
                    (top_sel[0] ? hi_data[0] : group0_data);
            end else begin : g_generic_mux
                logic [127:0]           return_i_data [p_banks];
                logic [p_bank_bits-1:0] return_i_select;
                logic [127:0]           return_o_data;
                assign return_i_data            = read_data;
                assign return_i_select          = ps_read_bank_hold[port_index];
                assign ps_read_data[port_index] = return_o_data;

                shared_ram_read_mux #(
                    .p_width       (128),
                    .p_inputs      (p_banks),
                    .p_select_width(p_bank_bits)
                ) u_return (
                    .i_data  (return_i_data),
                    .i_select(return_i_select),
                    .o_data  (return_o_data)
                );
            end
        end

        for (genvar bank = 0; bank < p_banks; bank++) begin : g_bank
            logic                  ram_i_wr_en, ram_i_rd_en;
            logic [p_row_bits-1:0] ram_i_wr_addr, ram_i_rd_addr;
            logic [127:0]          ram_i_wr_data, ram_o_rd_data;
            logic [15:0]           ram_i_wr_mask;

            localparam int p_sp_rel_b = p_banks - 1 - bank;
            wire sp_b_en = (bank > 0) && bank_is_scratch[bank];
            wire sp_b_rd = sp_b_en && sp_rd_en && (sp_rd_rel_bank == p_sp_bank_bits'(p_sp_rel_b));
            wire sp_b_wr = sp_b_en && sp_wr_en && (sp_wr_rel_bank == p_sp_bank_bits'(p_sp_rel_b));

            assign ram_i_wr_en     = sp_b_en ? sp_b_wr    : write_en[bank];
            assign ram_i_wr_addr   = sp_b_en ? sp_wr_row  : write_addr[bank];
            assign ram_i_wr_data   = sp_b_en ? sp_wr_data : write_data[bank];
            assign ram_i_wr_mask   = sp_b_en ? sp_wr_mask : write_mask[bank];
            assign ram_i_rd_en     = sp_b_en ? sp_b_rd    : read_en[bank];
            assign ram_i_rd_addr   = sp_b_en ? sp_rd_row  : read_addr[bank];
            assign read_data[bank] = ram_o_rd_data;

`ifdef ASIC_SRAM
            logic [127:0] ram_i_bit_write_mask;
            for (genvar byte_index = 0; byte_index < 16; byte_index++) begin : g_mask
                assign ram_i_bit_write_mask[byte_index * 8 +: 8] = {8{ram_i_wr_mask[byte_index]}};
            end
            smic40_sram_1r1w #(
                .DATA_WIDTH(128),
                .DEPTH     (p_rows),
                .ADDR_WIDTH(p_row_bits)
            ) u_ram (
                .clk          (clk),
                .write_enable (ram_i_wr_en),
                .write_address(ram_i_wr_addr),
                .write_data   (ram_i_wr_data),
                .write_mask   (ram_i_bit_write_mask),
                .read_enable  (ram_i_rd_en),
                .read_address (ram_i_rd_addr),
                .read_data    (ram_o_rd_data)
            );
`else
            regfile #(
                .p_data_width(128),
                .p_depth     (p_rows),
                .p_addr_width(p_row_bits),
                .p_write_unit(8)
            ) u_ram (
                .clk      (clk),
                .i_wr_en  (ram_i_wr_en),
                .i_wr_addr(ram_i_wr_addr),
                .i_wr_data(ram_i_wr_data),
                .i_wr_mask(ram_i_wr_mask),
                .i_rd_en  (ram_i_rd_en),
                .i_rd_addr(ram_i_rd_addr),
                .o_rd_data(ram_o_rd_data)
            );
`endif
        end
    endgenerate

`ifdef NPU_SIM_ASSERT
    initial begin
        if (BANK_BYTES < 32 || (BANK_BYTES & (BANK_BYTES - 1)) != 0 ||
            TOTAL_BYTES % BANK_BYTES != 0 || p_banks < 4) begin
            $fatal(1, "Invalid shared SRAM dimensions");
        end
    end
`endif

    logic [p_bank_bits-1:0] sp_rd_phys_bank_q;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sp_rd_phys_bank_q <= '0;
        end else if (sp_rd_en) begin
            sp_rd_phys_bank_q <= p_bank_bits'(p_banks - 1) - p_bank_bits'(sp_rd_rel_bank);
        end
    end
    assign sp_rd_data = read_data[sp_rd_phys_bank_q];

endmodule

// ---- Folded from rtl/npu/buffers/shared/shared_ram_read_mux.sv ----
// =============================================================================
// 模块名称：shared_ram_read_mux
// 功能说明：共享存储体同步读数据多路选择器。
//           针对 5~7 路输入采用“一级 4:1 + 二级 4:1（共享 2 位选择编码）”的两级
//           树形选择结构，每比特仅需 2 级 LUT6 即可完成选择，显著降低宽位宽读
//           数据通路的 LUT 占用与组合逻辑深度；对 8~16 路输入沿用分组二级选择。
// =============================================================================

module shared_ram_read_mux #(
    parameter int p_width = 128,
    parameter int p_inputs = 7,
    parameter int p_select_width = $clog2(p_inputs)
) (
    input wire [p_width-1:0]        i_data [p_inputs], // 各候选物理存储体同步返回的读数据
    input wire [p_select_width-1:0] i_select,          // 目标读取物理存储体的选择编号
    output wire      [p_width-1:0]        o_data             // 选中物理存储体输出的同步读数据
);
    //! 0. 辅助常量
    //! -----------
    localparam int p_groups = (p_inputs <= 8) ? 2 : 4;

    //! 1. 读数据树形选择逻辑
    //! ---------------------
    generate
        if (p_inputs > 4 && p_inputs <= 7) begin : g_two_level_4to1
            logic [p_width-1:0] group0_data;
            logic [p_width-1:0] hi_data [3];
            logic [1:0] top_select;

            // 将索引 4..6 的高位输入补齐为 3 路，超出 p_inputs 的高位固定补零
            for (genvar idx = 0; idx < 3; idx++) begin : g_hi_pad
                if ((4 + idx) < p_inputs) begin : g_present
                    assign hi_data[idx] = i_data[4 + idx];
                end else begin : g_unused
                    assign hi_data[idx] = '0;
                end
            end

            // 第一级 4:1 选择：在低 4 个存储体（0..3）中选出候选数据
            assign group0_data = i_select[1] ?
                (i_select[0] ? i_data[3] : i_data[2]) :
                (i_select[0] ? i_data[1] : i_data[0]);

            // 生成第二级 2 位共享选择编码：
            // 2'd0 -> group0_data (0..3), 2'd1 -> i_data[4], 2'd2 -> i_data[5], 2'd3 -> i_data[6]
            always_comb begin
                top_select = 2'd0;
                if (i_select[2]) begin
                    case (i_select[1:0])
                        2'd0:    top_select = 2'd1;
                        2'd1:    top_select = 2'd2;
                        2'd2:    top_select = 2'd3;
                        default: top_select = 2'd0;
                    endcase
                end
            end

            // 第二级 4:1 选择：在 group0_data 与高位 3 路之间输出最终读数据
            assign o_data = top_select[1] ?
                (top_select[0] ? hi_data[2] : hi_data[1]) :
                (top_select[0] ? hi_data[0] : group0_data);
        end else if (p_inputs >= 8 && p_inputs <= 16) begin : g_grouped
            logic [p_width-1:0] group_data [p_groups];
            logic [p_width-1:0] padded_data [4 * p_groups];

            for (genvar bank = 0; bank < 4 * p_groups; bank++) begin : g_pad
                if (bank < p_inputs) begin : g_present
                    assign padded_data[bank] = i_data[bank];
                end else begin : g_unused
                    assign padded_data[bank] = '0;
                end
            end

            for (genvar group_index = 0; group_index < p_groups; group_index++) begin : g_group
                assign group_data[group_index] = i_select[1] ?
                    (i_select[0] ? padded_data[4 * group_index + 3] : padded_data[4 * group_index + 2]) :
                    (i_select[0] ? padded_data[4 * group_index + 1] : padded_data[4 * group_index]);
            end

            if (p_inputs <= 8) begin : g_eight
                assign o_data = group_data[i_select[2]];
            end else begin : g_sixteen
                assign o_data = group_data[i_select[3:2]];
            end
        end else begin : g_direct
            assign o_data = i_data[i_select];
        end
    endgenerate
endmodule

`default_nettype wire
