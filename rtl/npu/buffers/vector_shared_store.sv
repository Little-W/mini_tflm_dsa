// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// VCE 独占任务期间使用既有 IA 存储权重，使用四个 PS 端口存储完整的 INT32 结果行。
// 读取在请求上升沿后返回有效数据；返回数据由物理 RAM 保持，直到下一次读取。
module vector_shared_store #(
    parameter int p_bank_bytes = 2048,
    parameter int p_total_bytes = 14336,
    parameter int p_addr_width = $clog2(p_total_bytes / 16),
    parameter int p_bank_count_width = $clog2(p_total_bytes / p_bank_bytes + 1),
    parameter bit p_fixed_ps_channels = 1'b1
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,
    input wire i_cfg_valid /* 接收本次向量任务的共享存储分配配置 */,
    input wire [p_bank_count_width-1:0] i_cfg_ia_banks /* 分配给向量权重数据的输入存储块数 */,
    input wire [p_bank_count_width-1:0] i_cfg_scratch_banks = '0 /* 分配给跨层 Scratchpad 的顶部物理存储块数 */,
    input wire i_enable /* 允许向量通路独占当前共享存储端口 */,
    input wire i_flush /* 清除向量存储接口的有效状态及错误状态 */,
    output wire o_idle /* 全部向量存储访问及其响应已经完成 */,
    output wire o_ps_idle /* 部分和读取响应与写入流水已经完成 */,
    output wire o_error /* 共享存储分配、地址范围或同址读写冲突错误 */,

    input wire i_weight_read_en /* 发起128 位权重存储字读取 */,
    input wire [p_addr_width-1:0] i_weight_read_addr /* 待获取权重的存储字地址 */,
    output wire o_weight_read_valid /* 同步返回的权重存储字有效 */,
    output wire [127:0] o_weight_read_data /* 同步返回的128 位权重数据 */,
    input wire i_weight_write_en /* 发起权重存储字写入 */,
    input wire [p_addr_width-1:0] i_weight_write_addr /* 待写入权重的存储字地址 */,
    input wire [127:0] i_weight_write_data /* 待写入的128 位权重数据 */,
    input wire [15:0] i_weight_write_mask /* 权重存储字的逐字节写使能 */,

    input wire i_ps_read_en /* 发起完整512 位部分和行读取 */,
    input wire [p_addr_width-1:0] i_ps_read_addr /* 待获取部分和行的存储地址 */,
    output wire o_ps_read_valid /* 同步返回的完整部分和行有效 */,
    output wire [511:0] o_ps_read_data /* 同步返回的16 个 32 位部分和元素 */,
    input wire i_ps_write_en /* 写入完整512 位部分和行 */,
    input wire [p_addr_width-1:0] i_ps_write_addr /* 待写入部分和行的存储地址 */,
    input wire [511:0] i_ps_write_data /* 待写入的16 个 32 位部分和元素 */,

    output wire o_ia_read_en /* 输入数据通道 0 的读使能 */,
    output wire o_ia_write_en /* 输入数据通道 0 的写使能 */,
    output wire [p_addr_width-1:0] o_ia_read_addr /* 输入数据通道 0 的存储字读取地址 */,
    output wire [p_addr_width-1:0] o_ia_write_addr /* 输入数据通道 0 的存储字写入地址 */,
    input wire [127:0] i_ia_read_data /* 输入数据通道 0 同步返回的 128 位数据 */,
    output wire [127:0] o_ia_write_data /* 输入数据通道 0 的 128 位写数据 */,
    output wire [15:0] o_ia_write_mask /* 输入数据通道 0 的逐字节写使能 */,
    output wire [3:0] o_ps_read_en /* 四个部分和存储通道的读使能 */,
    output wire [3:0] o_ps_write_en /* 四个部分和存储通道的写使能 */,
    output wire [p_addr_width-1:0] o_ps_read_addr [4] /* 四个部分和通道的存储字读取地址 */,
    output wire [p_addr_width-1:0] o_ps_write_addr [4] /* 四个部分和通道的存储字写入地址 */,
    input wire [127:0] i_ps_read_data [4] /* 四个部分和通道同步返回的各128 位数据 */,
    output wire [127:0] o_ps_write_data [4] /* 四个部分和通道的各128 位写数据 */
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic o_error_int;
    assign o_error = o_error_int;

    //! 0. 存储尺寸与内部状态
    //! ----------------------

    localparam int p_banks = p_total_bytes / p_bank_bytes;
    localparam int p_rows = p_bank_bytes / 16;
    localparam int p_row_bits = $clog2(p_rows);
    localparam int p_chunk_rows = p_rows / 4;
    localparam int p_chunk_bits = $clog2(p_chunk_rows);
    localparam int p_min_ps_banks = p_fixed_ps_channels ? 1 : 4;
    localparam int p_address_groups = (p_addr_width + 2) / 3;

    logic configured;
    logic [p_addr_width-1:0] ia_word_limit;
    logic [p_addr_width-1:0] ps_word_limit;
    logic cfg_legal, access_en, access_err_fire;
    logic weight_write_req, any_req;
    logic weight_read_range, weight_write_range;
    logic ps_read_range, ps_write_range;
    logic weight_collision, ps_collision;
    logic [p_address_groups-1:0] weight_address_equal, ps_address_equal;
    logic weight_access_err, ps_access_err;
    logic weight_read_fire, weight_write_fire, ps_read_fire, ps_write_fire;
    logic weight_return_vld, ps_return_vld, ps_write_recent;

    //! 1. 配置检查与访问判定
    //! ----------------------

    wire [p_bank_count_width-1:0] avail_banks =
        (i_cfg_scratch_banks < p_bank_count_width'(p_banks)) ?
        (p_bank_count_width'(p_banks) - i_cfg_scratch_banks) : '0;
    wire [p_bank_count_width-1:0] cfg_ps_banks =
        (i_cfg_ia_banks < avail_banks) ? (avail_banks - i_cfg_ia_banks) : '0;
    // 固定通道模式每块已含 4 条 128-bit 通道，最少仅需 1 块 PS；轮转模式最少需 4 块 PS。
    assign cfg_legal = (i_cfg_ia_banks == p_bank_count_width'(1) ||
        i_cfg_ia_banks == p_bank_count_width'(2) || i_cfg_ia_banks == p_bank_count_width'(4)) &&
        (avail_banks >= p_bank_count_width'(1 + p_min_ps_banks)) &&
        (i_cfg_ia_banks <= (avail_banks - p_bank_count_width'(p_min_ps_banks)));
    assign access_en = i_enable && configured && !i_cfg_valid && !i_flush && !o_error_int;
    // 有效位与掩码同拍保存，晚到的掩码无需再次参与请求资格归并。
    always_comb begin
        weight_write_req = i_weight_write_en && (|i_weight_write_mask);
        case (i_weight_write_en)
            1'b0: weight_write_req = 1'b0;
            1'b1: weight_write_req = 1'b1;
            default: ;
        endcase
    end
    assign any_req = i_weight_read_en || weight_write_req || i_ps_read_en || i_ps_write_en;
    assign weight_read_range = i_weight_read_addr < ia_word_limit;
    assign weight_write_range = i_weight_write_addr < ia_word_limit;
    assign ps_read_range = i_ps_read_addr < ps_word_limit;
    assign ps_write_range = i_ps_write_addr < ps_word_limit;

    // 地址比较按三对位并行求值，访问资格只参与最后的冲突判断。
    for (genvar group_index = 0; group_index < p_address_groups; group_index++) begin : g_address_equal
        localparam int p_low = group_index * 3;
        localparam int p_width = (p_addr_width - p_low < 3) ? p_addr_width - p_low : 3;
        assign weight_address_equal[group_index] =
            i_weight_read_addr[p_low +: p_width] == i_weight_write_addr[p_low +: p_width];
        assign ps_address_equal[group_index] =
            i_ps_read_addr[p_low +: p_width] == i_ps_write_addr[p_low +: p_width];
    end

    // 同地址读写由调用方分到不同周期。发生冲突时，相关空间的读写均不提交到 RAM。
    assign weight_collision = i_weight_read_en && weight_write_req && (&weight_address_equal);
    assign ps_collision = i_ps_read_en && i_ps_write_en && (&ps_address_equal);
    assign weight_access_err = (i_weight_read_en && !weight_read_range) ||
        (weight_write_req && !weight_write_range) || weight_collision;
    assign ps_access_err = (i_ps_read_en && !ps_read_range) ||
        (i_ps_write_en && !ps_write_range) || ps_collision;
    assign access_err_fire = i_enable && !i_cfg_valid && !i_flush && !o_error_int &&
        ((!configured && any_req) || (configured && (weight_access_err || ps_access_err)));
    always_comb begin
        weight_read_fire = access_en && i_weight_read_en && !weight_access_err;
        case (i_weight_read_en)
            1'b0: weight_read_fire = 1'b0;
            1'b1: weight_read_fire = access_en && weight_read_range &&
                !(weight_write_req && (!weight_write_range || (&weight_address_equal)));
        endcase
    end
    always_comb begin
        weight_write_fire = access_en && weight_write_req && !weight_access_err;
        case (weight_write_req)
            1'b0: weight_write_fire = 1'b0;
            1'b1: weight_write_fire = access_en && weight_write_range &&
                !(i_weight_read_en && (!weight_read_range || (&weight_address_equal)));
        endcase
    end
    always_comb begin
        ps_read_fire = access_en && i_ps_read_en && !ps_access_err;
        case (i_ps_read_en)
            1'b0: ps_read_fire = 1'b0;
            1'b1: ps_read_fire = access_en && ps_read_range &&
                !(i_ps_write_en && (!ps_write_range || (&ps_address_equal)));
        endcase
    end
    always_comb begin
        ps_write_fire = access_en && i_ps_write_en && !ps_access_err;
        case (i_ps_write_en)
            1'b0: ps_write_fire = 1'b0;
            1'b1: ps_write_fire = access_en && ps_write_range &&
                !(i_ps_read_en && (!ps_read_range || (&ps_address_equal)));
        endcase
    end

    //! 2. 配置保存与同步返回
    //! ----------------------

    // flush 结束当前访问上下文，下一次任务必须重新配置；合法配置清除本地错误。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            configured <= 1'b0;
            ia_word_limit <= '0;
            ps_word_limit <= p_addr_width'(p_rows);
            o_error_int <= 1'b0;
        end else if (i_flush) begin
            configured <= 1'b0;
            o_error_int <= 1'b0;
        end else if (i_cfg_valid) begin
            configured <= cfg_legal;
            ia_word_limit <= p_addr_width'(i_cfg_ia_banks) << p_row_bits;
            ps_word_limit <= p_fixed_ps_channels ?
                (p_addr_width'(cfg_ps_banks) << p_chunk_bits) : p_addr_width'(p_rows);
            o_error_int <= !cfg_legal;
        end else if (access_err_fire) begin
            o_error_int <= 1'b1;
        end
    end

    // 有效信号与 RAM 原生同步输出同拍返回，不复制权重或部分和数据。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            weight_return_vld <= 1'b0;
            ps_return_vld <= 1'b0;
            ps_write_recent <= 1'b0;
        end else if (i_flush || i_cfg_valid || !i_enable) begin
            weight_return_vld <= 1'b0;
            ps_return_vld <= 1'b0;
            ps_write_recent <= 1'b0;
        end else begin
            weight_return_vld <= weight_read_fire;
            ps_return_vld <= ps_read_fire;
            ps_write_recent <= ps_write_fire;
        end
    end

    //! 3. 物理端口映射与输出
    //! ----------------------

    assign o_weight_read_valid = weight_return_vld && i_enable && !i_flush && !i_cfg_valid;
    assign o_ps_read_valid = ps_return_vld && i_enable && !i_flush && !i_cfg_valid;
    assign o_weight_read_data = i_ia_read_data;
    assign o_idle = !(weight_return_vld || ps_return_vld || weight_read_fire ||
        weight_write_fire || ps_read_fire || ps_write_fire);
    assign o_ps_idle = !(ps_return_vld || ps_write_recent);

    // 权重仅使用 IA 端口 0（单通道直连）。
    assign o_ia_read_en = weight_read_fire;
    assign o_ia_write_en = weight_write_fire;
    assign o_ia_read_addr = i_weight_read_addr;
    assign o_ia_write_addr = i_weight_write_addr;
    assign o_ia_write_data = i_weight_write_data;
    assign o_ia_write_mask = i_weight_write_mask;

    // VCE 的 PS 地址始终表示 512 位行。固定通道共享行号，轮转映射选择前四个 PS 块。
    assign o_ps_read_en = {4{ps_read_fire}};
    assign o_ps_write_en = {4{ps_write_fire}};
    for (genvar port_index = 0; port_index < 4; port_index++) begin : g_ps_port
        if (p_fixed_ps_channels) begin : g_fixed
            assign o_ps_read_addr[port_index] = i_ps_read_addr;
            assign o_ps_write_addr[port_index] = i_ps_write_addr;
        end else begin : g_rotating
            assign o_ps_read_addr[port_index] = p_addr_width'(port_index * p_rows) |
                p_addr_width'(i_ps_read_addr[p_row_bits-1:0]);
            assign o_ps_write_addr[port_index] = p_addr_width'(port_index * p_rows) |
                p_addr_width'(i_ps_write_addr[p_row_bits-1:0]);
        end
        assign o_ps_write_data[port_index] = i_ps_write_data[128*port_index +: 128];
        assign o_ps_read_data[128*port_index +: 128] = i_ps_read_data[port_index];
    end

`ifdef NPU_SIM_ASSERT
    always_ff @(posedge clk) begin
        if (rst_n && i_weight_write_en) begin
            assert (|i_weight_write_mask)
                else $fatal(1, "Valid vector weight write requires an enabled byte");
        end
    end
`endif
endmodule

`default_nettype wire
