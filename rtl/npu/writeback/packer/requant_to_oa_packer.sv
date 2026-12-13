// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 0-BRAM 1-beat 打包与直连握手模块：
// 将 vec_requant 的 p_compute_lanes (4/8 路) 窄输出实时打包/拆分为 BUS_WIDTH (32-bit/64-bit) 总线拍，
// 通过 1 项输出 Skid Buffer 与 oa_writer 进行 valid/ready 握手，在保持 1 beat/cycle 满吞吐的同时
// 彻底打断 oa_writer -> requant_to_oa_packer -> vec_requant -> ps_result_ring_bridge 组合反压链。
// 当 p_compute_lanes == p_bus_bytes（如 8 路 @ 64-bit 总线）时：
//   - WS/DW S8 全宽输入单拍直发（零拼接延迟，100% 跑满 64-bit 总线带宽）；
//   - IS S8 半宽输入（i_in_half_lanes=1，低 4 路有效）按 2 拍拼 1 拍 64-bit 输出；
//   - S16 输入按低/高半拍拆分为 1~2 拍（IS S16 仅低 4 路有效时单拍直发）。
module requant_to_oa_packer #(
    parameter int unsigned p_bus_width     = 64,
    parameter int unsigned p_compute_lanes = 8
) (
    input  wire logic clk,
    input  wire logic rst_n,
    input  wire logic i_clear,

    // 上游 vec_requant 窄流输出接口
    input  wire logic                       i_in_valid,
    output wire                            o_in_ready,
    input  wire logic signed [7:0]          i_in_s8  [p_compute_lanes],
    input  wire logic signed [15:0]         i_in_s16 [p_compute_lanes],
    input  wire logic [p_compute_lanes-1:0] i_in_mask,
    input  wire logic                       i_in_s16_mode,
    input  wire logic                       i_in_row_last,
    input  wire logic                       i_in_is_dw,
    input  wire logic                       i_in_dw_tag,
    input  wire logic                       i_in_half_lanes = 1'b0,

    // 下游 oa_writer 直连握手接口
    output wire                            o_out_valid,
    input  wire logic                       i_out_ready,
    output wire [p_bus_width-1:0]          o_out_data,
    output wire [p_bus_width/8-1:0]        o_out_mask,
    output wire                            o_out_is_dw,
    output wire                            o_out_dw_tag
);
    localparam int unsigned p_bus_bytes = p_bus_width / 8;

    // 主输出寄存器（直连下游 oa_writer）
    logic                   out_valid_q;
    logic [p_bus_width-1:0] out_data_q;
    logic [p_bus_bytes-1:0] out_mask_q;
    logic                   out_is_dw_q;
    logic                   out_dw_tag_q;

    // 1 项输出 Skid Buffer（打拍隔离 i_out_ready，使 o_in_ready 仅由本地寄存器驱动）
    logic                   skid_valid_q;
    logic [p_bus_width-1:0] skid_data_q;
    logic [p_bus_bytes-1:0] skid_mask_q;
    logic                   skid_is_dw_q;
    logic                   skid_dw_tag_q;

    logic [p_compute_lanes*8-1:0]  in_s8_packed;
    logic [p_compute_lanes*16-1:0] in_s16_packed;
    logic [p_compute_lanes*2-1:0]  in_s16_mask;

    always_comb begin
        for (int i = 0; i < p_compute_lanes; i++) begin
            in_s8_packed[i*8 +: 8]    = i_in_s8[i];
            in_s16_packed[i*16 +: 16] = i_in_s16[i];
            in_s16_mask[i*2 +: 2]     = {2{i_in_mask[i]}};
        end
    end

    // out_can_load 仅依赖已寄存的 skid_valid_q，完全切断下游 i_out_ready 组合路径
    wire logic out_can_load = !skid_valid_q;
    wire logic out_fire     = out_valid_q && i_out_ready;
    wire logic out_direct   = !out_valid_q || i_out_ready;

    assign o_out_valid  = out_valid_q;
    assign o_out_data   = out_data_q;
    assign o_out_mask   = out_mask_q;
    assign o_out_is_dw  = out_is_dw_q;
    assign o_out_dw_tag = out_dw_tag_q;

    generate
        if (p_bus_bytes >= p_compute_lanes * 2) begin : g_wide_bus
            // 64-bit 总线 + 4 路（8B/beat）：S8 两拍拼一拍，S16 单拍直发
            logic                         half_valid_q;
            logic [p_compute_lanes*8-1:0] half_data_q;
            logic [p_compute_lanes-1:0]   half_mask_q;

            wire logic unused_half_lanes = i_in_half_lanes;

            wire logic will_emit  = i_in_s16_mode || half_valid_q || i_in_row_last;
            assign o_in_ready     = !will_emit || out_can_load;
            wire logic in_fire    = i_in_valid && o_in_ready;
            wire logic emit_valid = in_fire && will_emit;

            logic [p_bus_width-1:0] emit_data;
            logic [p_bus_bytes-1:0] emit_mask;
            always_comb begin
                if (i_in_s16_mode) begin
                    emit_data = p_bus_width'(in_s16_packed);
                    emit_mask = p_bus_bytes'(in_s16_mask);
                end else if (!half_valid_q) begin
                    emit_data = {{(p_bus_width-p_compute_lanes*8){1'b0}}, in_s8_packed};
                    emit_mask = {{(p_bus_bytes-p_compute_lanes){1'b0}}, i_in_mask};
                end else begin
                    emit_data = p_bus_width'({in_s8_packed, half_data_q});
                    emit_mask = p_bus_bytes'({i_in_mask, half_mask_q});
                end
            end

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    out_valid_q   <= 1'b0;
                    out_data_q    <= '0;
                    out_mask_q    <= '0;
                    out_is_dw_q   <= 1'b0;
                    out_dw_tag_q  <= 1'b0;
                    skid_valid_q  <= 1'b0;
                    skid_data_q   <= '0;
                    skid_mask_q   <= '0;
                    skid_is_dw_q  <= 1'b0;
                    skid_dw_tag_q <= 1'b0;
                    half_valid_q  <= 1'b0;
                    half_data_q   <= '0;
                    half_mask_q   <= '0;
                end else if (i_clear) begin
                    out_valid_q  <= 1'b0;
                    skid_valid_q <= 1'b0;
                    half_valid_q <= 1'b0;
                    out_is_dw_q  <= 1'b0;
                    skid_is_dw_q <= 1'b0;
                end else begin
                    // 上游半拍拼接状态更新
                    if (in_fire) begin
                        if (i_in_s16_mode) begin
                            half_valid_q <= 1'b0;
                        end else if (!half_valid_q) begin
                            if (!i_in_row_last) begin
                                half_valid_q <= 1'b1;
                                half_data_q  <= in_s8_packed;
                                half_mask_q  <= i_in_mask;
                            end
                        end else begin
                            half_valid_q <= 1'b0;
                        end
                    end

                    // 输出寄存器与 1 项 Skid Buffer 更新
                    if (skid_valid_q) begin
                        if (i_out_ready) begin
                            out_valid_q  <= 1'b1;
                            out_data_q   <= skid_data_q;
                            out_mask_q   <= skid_mask_q;
                            out_is_dw_q  <= skid_is_dw_q;
                            out_dw_tag_q <= skid_dw_tag_q;
                            skid_valid_q <= 1'b0;
                        end
                    end else if (emit_valid) begin
                        if (out_direct) begin
                            out_valid_q  <= 1'b1;
                            out_data_q   <= emit_data;
                            out_mask_q   <= emit_mask;
                            out_is_dw_q  <= i_in_is_dw;
                            out_dw_tag_q <= i_in_dw_tag;
                        end else begin
                            skid_valid_q  <= 1'b1;
                            skid_data_q   <= emit_data;
                            skid_mask_q   <= emit_mask;
                            skid_is_dw_q  <= i_in_is_dw;
                            skid_dw_tag_q <= i_in_dw_tag;
                        end
                    end else if (out_fire) begin
                        out_valid_q <= 1'b0;
                    end
                end
            end
        end else begin : g_narrow_bus
            // p_bus_bytes == p_compute_lanes（如 64-bit 总线 + 8 路，或 32-bit 总线 + 4 路）：
            // - WS/DW S8 单拍直发；
            // - IS S8 半宽（i_in_half_lanes=1）两拍拼一拍；
            // - S16 按低/高半拍拆分为最多两拍（IS S16 仅低半有效时单拍直发）。
            localparam int unsigned HALF_BYTES = (p_bus_bytes >= 2) ? (p_bus_bytes / 2) : 1;
            localparam int unsigned HALF_BITS  = HALF_BYTES * 8;

            logic                   s16_hi_valid_q;
            logic [p_bus_width-1:0] s16_hi_data_q;
            logic [p_bus_bytes-1:0] s16_hi_mask_q;
            logic                   s16_hi_is_dw_q;
            logic                   s16_hi_dw_tag_q;

            logic                   half_valid_q;
            logic [HALF_BITS-1:0]   half_data_q;
            logic [HALF_BYTES-1:0]  half_mask_q;

            wire logic will_emit        = i_in_s16_mode || !i_in_half_lanes || half_valid_q || i_in_row_last;
            assign o_in_ready           = !s16_hi_valid_q && (!will_emit || out_can_load);
            wire logic in_fire          = i_in_valid && o_in_ready;
            wire logic s16_need_hi      = |in_s16_mask[p_compute_lanes*2-1:p_bus_bytes];
            wire logic emit_from_s16_hi = s16_hi_valid_q && out_can_load;
            wire logic emit_from_in     = !s16_hi_valid_q && in_fire && will_emit;
            wire logic emit_valid       = emit_from_s16_hi || emit_from_in;

            logic [p_bus_width-1:0] emit_data;
            logic [p_bus_bytes-1:0] emit_mask;
            logic                   emit_is_dw;
            logic                   emit_dw_tag;
            always_comb begin
                if (s16_hi_valid_q) begin
                    emit_data   = s16_hi_data_q;
                    emit_mask   = s16_hi_mask_q;
                    emit_is_dw  = s16_hi_is_dw_q;
                    emit_dw_tag = s16_hi_dw_tag_q;
                end else if (i_in_s16_mode) begin
                    emit_data   = in_s16_packed[p_bus_width-1:0];
                    emit_mask   = in_s16_mask[p_bus_bytes-1:0];
                    emit_is_dw  = i_in_is_dw;
                    emit_dw_tag = i_in_dw_tag;
                end else if (!i_in_half_lanes) begin
                    emit_data   = in_s8_packed[p_bus_width-1:0];
                    emit_mask   = i_in_mask[p_bus_bytes-1:0];
                    emit_is_dw  = i_in_is_dw;
                    emit_dw_tag = i_in_dw_tag;
                end else if (!half_valid_q) begin
                    emit_data   = {{(p_bus_width-HALF_BITS){1'b0}}, in_s8_packed[HALF_BITS-1:0]};
                    emit_mask   = {{(p_bus_bytes-HALF_BYTES){1'b0}}, i_in_mask[HALF_BYTES-1:0]};
                    emit_is_dw  = i_in_is_dw;
                    emit_dw_tag = i_in_dw_tag;
                end else begin
                    emit_data   = p_bus_width'({in_s8_packed[HALF_BITS-1:0], half_data_q});
                    emit_mask   = p_bus_bytes'({i_in_mask[HALF_BYTES-1:0], half_mask_q});
                    emit_is_dw  = i_in_is_dw;
                    emit_dw_tag = i_in_dw_tag;
                end
            end

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    out_valid_q     <= 1'b0;
                    out_data_q      <= '0;
                    out_mask_q      <= '0;
                    out_is_dw_q     <= 1'b0;
                    out_dw_tag_q    <= 1'b0;
                    skid_valid_q    <= 1'b0;
                    skid_data_q     <= '0;
                    skid_mask_q     <= '0;
                    skid_is_dw_q    <= 1'b0;
                    skid_dw_tag_q   <= 1'b0;
                    s16_hi_valid_q  <= 1'b0;
                    s16_hi_data_q   <= '0;
                    s16_hi_mask_q   <= '0;
                    s16_hi_is_dw_q  <= 1'b0;
                    s16_hi_dw_tag_q <= 1'b0;
                    half_valid_q    <= 1'b0;
                    half_data_q     <= '0;
                    half_mask_q     <= '0;
                end else if (i_clear) begin
                    out_valid_q    <= 1'b0;
                    skid_valid_q   <= 1'b0;
                    s16_hi_valid_q <= 1'b0;
                    half_valid_q   <= 1'b0;
                    out_is_dw_q    <= 1'b0;
                    skid_is_dw_q   <= 1'b0;
                end else begin
                    // 上游 S16 高半拍与 IS 半宽拼接状态更新
                    if (emit_from_s16_hi) begin
                        s16_hi_valid_q <= 1'b0;
                    end else if (in_fire) begin
                        if (i_in_s16_mode) begin
                            half_valid_q <= 1'b0;
                            if (s16_need_hi) begin
                                s16_hi_valid_q  <= 1'b1;
                                s16_hi_data_q   <= in_s16_packed[p_bus_width +: p_bus_width];
                                s16_hi_mask_q   <= in_s16_mask[p_bus_bytes +: p_bus_bytes];
                                s16_hi_is_dw_q  <= i_in_is_dw;
                                s16_hi_dw_tag_q <= i_in_dw_tag;
                            end
                        end else if (!i_in_half_lanes) begin
                            half_valid_q <= 1'b0;
                        end else if (!half_valid_q) begin
                            if (!i_in_row_last) begin
                                half_valid_q <= 1'b1;
                                half_data_q  <= in_s8_packed[HALF_BITS-1:0];
                                half_mask_q  <= i_in_mask[HALF_BYTES-1:0];
                            end
                        end else begin
                            half_valid_q <= 1'b0;
                        end
                    end

                    // 输出寄存器与 1 项 Skid Buffer 更新
                    if (skid_valid_q) begin
                        if (i_out_ready) begin
                            out_valid_q  <= 1'b1;
                            out_data_q   <= skid_data_q;
                            out_mask_q   <= skid_mask_q;
                            out_is_dw_q  <= skid_is_dw_q;
                            out_dw_tag_q <= skid_dw_tag_q;
                            skid_valid_q <= 1'b0;
                        end
                    end else if (emit_valid) begin
                        if (out_direct) begin
                            out_valid_q  <= 1'b1;
                            out_data_q   <= emit_data;
                            out_mask_q   <= emit_mask;
                            out_is_dw_q  <= emit_is_dw;
                            out_dw_tag_q <= emit_dw_tag;
                        end else begin
                            skid_valid_q  <= 1'b1;
                            skid_data_q   <= emit_data;
                            skid_mask_q   <= emit_mask;
                            skid_is_dw_q  <= emit_is_dw;
                            skid_dw_tag_q <= emit_dw_tag;
                        end
                    end else if (out_fire) begin
                        out_valid_q <= 1'b0;
                    end
                end
            end
        end
    endgenerate

endmodule

`default_nettype wire
