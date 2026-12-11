// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 0-BRAM 1-beat 打包与直连握手模块：
// 将 vec_requant 的 p_compute_lanes (4 路) 窄输出实时打包/拆分为 BUS_WIDTH (32-bit/64-bit) 总线拍，
// 直接与 oa_writer 进行 valid/ready 握手，下游背压直接回传暂停 7 级量化流水线。
module requant_to_oa_packer #(
    parameter int unsigned p_bus_width     = 64,
    parameter int unsigned p_compute_lanes = 4
) (
    input  wire logic clk,
    input  wire logic rst_n,
    input  wire logic i_clear,

    // 上游 vec_requant 窄流输出接口
    input  wire logic                       i_in_valid,
    output logic                            o_in_ready,
    input  wire logic signed [7:0]          i_in_s8  [p_compute_lanes],
    input  wire logic signed [15:0]         i_in_s16 [p_compute_lanes],
    input  wire logic [p_compute_lanes-1:0] i_in_mask,
    input  wire logic                       i_in_s16_mode,
    input  wire logic                       i_in_row_last,
    input  wire logic                       i_in_tile_last,
    input  wire logic                       i_in_is_dw,
    input  wire logic                       i_in_dw_tag,
    input  wire logic [31:0]                i_in_dw_addr,
    input  wire logic [4:0]                 i_in_dw_count,
    input  wire logic                       i_in_dw_last,

    // 下游 oa_writer 直连握手接口
    output logic                            o_out_valid,
    input  wire logic                       i_out_ready,
    output logic [p_bus_width-1:0]          o_out_data,
    output logic [p_bus_width/8-1:0]        o_out_mask,
    output logic                            o_out_row_last,
    output logic                            o_out_tile_last,
    output logic                            o_out_is_dw,
    output logic                            o_out_dw_tag,
    output logic [31:0]                     o_out_dw_addr,
    output logic [4:0]                      o_out_dw_count,
    output logic                            o_out_dw_last
);
    localparam int unsigned p_bus_bytes = p_bus_width / 8;

    logic                       out_valid_q;
    logic [p_bus_width-1:0]     out_data_q;
    logic [p_bus_bytes-1:0]     out_mask_q;
    logic                       out_row_last_q;
    logic                       out_tile_last_q;
    logic                       out_is_dw_q;
    logic                       out_dw_tag_q;
    logic [31:0]                out_dw_addr_q;
    logic [4:0]                 out_dw_count_q;
    logic                       out_dw_last_q;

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

    wire logic out_can_load = !out_valid_q || i_out_ready;
    wire logic out_fire     = out_valid_q && i_out_ready;

    assign o_out_valid     = out_valid_q;
    assign o_out_data      = out_data_q;
    assign o_out_mask      = out_mask_q;
    assign o_out_row_last  = out_row_last_q;
    assign o_out_tile_last = out_tile_last_q;
    assign o_out_is_dw     = out_is_dw_q;
    assign o_out_dw_tag    = out_dw_tag_q;
    assign o_out_dw_addr   = out_dw_addr_q;
    assign o_out_dw_count  = out_dw_count_q;
    assign o_out_dw_last   = out_dw_last_q;

    generate
        if (p_bus_bytes >= p_compute_lanes * 2) begin : g_wide_bus
            // 64-bit 总线（8B/beat）：S8 两拍拼一拍，S16 单拍直发
            logic                         half_valid_q;
            logic [p_compute_lanes*8-1:0] half_data_q;
            logic [p_compute_lanes-1:0]   half_mask_q;

            wire logic will_emit = i_in_s16_mode || half_valid_q || i_in_row_last;
            assign o_in_ready = !will_emit || out_can_load;
            wire logic in_fire = i_in_valid && o_in_ready;

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    out_valid_q     <= 1'b0;
                    out_data_q      <= '0;
                    out_mask_q      <= '0;
                    out_row_last_q  <= 1'b0;
                    out_tile_last_q <= 1'b0;
                    out_is_dw_q     <= 1'b0;
                    out_dw_tag_q    <= 1'b0;
                    out_dw_addr_q   <= '0;
                    out_dw_count_q  <= '0;
                    out_dw_last_q   <= 1'b0;
                    half_valid_q    <= 1'b0;
                    half_data_q     <= '0;
                    half_mask_q     <= '0;
                end else if (i_clear) begin
                    out_valid_q     <= 1'b0;
                    half_valid_q    <= 1'b0;
                    out_row_last_q  <= 1'b0;
                    out_tile_last_q <= 1'b0;
                    out_is_dw_q     <= 1'b0;
                end else begin
                    if (out_fire && !(in_fire && will_emit)) begin
                        out_valid_q <= 1'b0;
                    end

                    if (in_fire) begin
                        if (i_in_s16_mode) begin
                            half_valid_q    <= 1'b0;
                            out_valid_q     <= 1'b1;
                            out_data_q      <= p_bus_width'(in_s16_packed);
                            out_mask_q      <= p_bus_bytes'(in_s16_mask);
                            out_row_last_q  <= i_in_row_last;
                            out_tile_last_q <= i_in_tile_last;
                            out_is_dw_q     <= i_in_is_dw;
                            out_dw_tag_q    <= i_in_dw_tag;
                            out_dw_addr_q   <= i_in_dw_addr;
                            out_dw_count_q  <= i_in_dw_count;
                            out_dw_last_q   <= i_in_dw_last;
                        end else if (!half_valid_q) begin
                            if (i_in_row_last) begin
                                out_valid_q     <= 1'b1;
                                out_data_q      <= {{(p_bus_width-p_compute_lanes*8){1'b0}}, in_s8_packed};
                                out_mask_q      <= {{(p_bus_bytes-p_compute_lanes){1'b0}}, i_in_mask};
                                out_row_last_q  <= 1'b1;
                                out_tile_last_q <= i_in_tile_last;
                                out_is_dw_q     <= i_in_is_dw;
                                out_dw_tag_q    <= i_in_dw_tag;
                                out_dw_addr_q   <= i_in_dw_addr;
                                out_dw_count_q  <= i_in_dw_count;
                                out_dw_last_q   <= i_in_dw_last;
                            end else begin
                                half_valid_q <= 1'b1;
                                half_data_q  <= in_s8_packed;
                                half_mask_q  <= i_in_mask;
                            end
                        end else begin
                            half_valid_q    <= 1'b0;
                            out_valid_q     <= 1'b1;
                            out_data_q      <= p_bus_width'({in_s8_packed, half_data_q});
                            out_mask_q      <= p_bus_bytes'({i_in_mask, half_mask_q});
                            out_row_last_q  <= i_in_row_last;
                            out_tile_last_q <= i_in_tile_last;
                            out_is_dw_q     <= i_in_is_dw;
                            out_dw_tag_q    <= i_in_dw_tag;
                            out_dw_addr_q   <= i_in_dw_addr;
                            out_dw_count_q  <= i_in_dw_count;
                            out_dw_last_q   <= i_in_dw_last;
                        end
                    end
                end
            end
        end else begin : g_narrow_bus
            // 32-bit 总线（4B/beat）：S8 单拍直发，S16 按低/高半拍拆分为最多两拍
            logic                   s16_hi_valid_q;
            logic [p_bus_width-1:0] s16_hi_data_q;
            logic [p_bus_bytes-1:0] s16_hi_mask_q;
            logic                   s16_hi_row_last_q;
            logic                   s16_hi_tile_last_q;
            logic                   s16_hi_is_dw_q;
            logic                   s16_hi_dw_tag_q;
            logic [31:0]            s16_hi_dw_addr_q;
            logic [4:0]             s16_hi_dw_count_q;
            logic                   s16_hi_dw_last_q;

            assign o_in_ready = !s16_hi_valid_q && out_can_load;
            wire logic in_fire = i_in_valid && o_in_ready;
            wire logic s16_need_hi = |in_s16_mask[p_compute_lanes*2-1:p_bus_bytes];

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    out_valid_q        <= 1'b0;
                    out_data_q         <= '0;
                    out_mask_q         <= '0;
                    out_row_last_q     <= 1'b0;
                    out_tile_last_q    <= 1'b0;
                    out_is_dw_q        <= 1'b0;
                    out_dw_tag_q       <= 1'b0;
                    out_dw_addr_q      <= '0;
                    out_dw_count_q     <= '0;
                    out_dw_last_q      <= 1'b0;
                    s16_hi_valid_q     <= 1'b0;
                    s16_hi_data_q      <= '0;
                    s16_hi_mask_q      <= '0;
                    s16_hi_row_last_q  <= 1'b0;
                    s16_hi_tile_last_q <= 1'b0;
                    s16_hi_is_dw_q     <= 1'b0;
                    s16_hi_dw_tag_q    <= 1'b0;
                    s16_hi_dw_addr_q   <= '0;
                    s16_hi_dw_count_q  <= '0;
                    s16_hi_dw_last_q   <= 1'b0;
                end else if (i_clear) begin
                    out_valid_q     <= 1'b0;
                    s16_hi_valid_q  <= 1'b0;
                    out_row_last_q  <= 1'b0;
                    out_tile_last_q <= 1'b0;
                    out_is_dw_q     <= 1'b0;
                end else begin
                    if (s16_hi_valid_q && out_can_load) begin
                        s16_hi_valid_q  <= 1'b0;
                        out_valid_q     <= 1'b1;
                        out_data_q      <= s16_hi_data_q;
                        out_mask_q      <= s16_hi_mask_q;
                        out_row_last_q  <= s16_hi_row_last_q;
                        out_tile_last_q <= s16_hi_tile_last_q;
                        out_is_dw_q     <= s16_hi_is_dw_q;
                        out_dw_tag_q    <= s16_hi_dw_tag_q;
                        out_dw_addr_q   <= s16_hi_dw_addr_q;
                        out_dw_count_q  <= s16_hi_dw_count_q;
                        out_dw_last_q   <= s16_hi_dw_last_q;
                    end else if (in_fire) begin
                        out_valid_q <= 1'b1;
                        if (i_in_s16_mode) begin
                            out_data_q      <= in_s16_packed[p_bus_width-1:0];
                            out_mask_q      <= in_s16_mask[p_bus_bytes-1:0];
                            out_row_last_q  <= s16_need_hi ? 1'b0 : i_in_row_last;
                            out_tile_last_q <= s16_need_hi ? 1'b0 : i_in_tile_last;
                            out_is_dw_q     <= i_in_is_dw;
                            out_dw_tag_q    <= i_in_dw_tag;
                            out_dw_addr_q   <= i_in_dw_addr;
                            out_dw_count_q  <= i_in_dw_count;
                            out_dw_last_q   <= s16_need_hi ? 1'b0 : i_in_dw_last;
                            if (s16_need_hi) begin
                                s16_hi_valid_q     <= 1'b1;
                                s16_hi_data_q      <= in_s16_packed[p_bus_width +: p_bus_width];
                                s16_hi_mask_q      <= in_s16_mask[p_bus_bytes +: p_bus_bytes];
                                s16_hi_row_last_q  <= i_in_row_last;
                                s16_hi_tile_last_q <= i_in_tile_last;
                                s16_hi_is_dw_q     <= i_in_is_dw;
                                s16_hi_dw_tag_q    <= i_in_dw_tag;
                                s16_hi_dw_addr_q   <= i_in_dw_addr;
                                s16_hi_dw_count_q  <= i_in_dw_count;
                                s16_hi_dw_last_q   <= i_in_dw_last;
                            end
                        end else begin
                            out_data_q      <= in_s8_packed[p_bus_width-1:0];
                            out_mask_q      <= i_in_mask[p_bus_bytes-1:0];
                            out_row_last_q  <= i_in_row_last;
                            out_tile_last_q <= i_in_tile_last;
                            out_is_dw_q     <= i_in_is_dw;
                            out_dw_tag_q    <= i_in_dw_tag;
                            out_dw_addr_q   <= i_in_dw_addr;
                            out_dw_count_q  <= i_in_dw_count;
                            out_dw_last_q   <= i_in_dw_last;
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
