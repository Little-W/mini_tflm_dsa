`default_nettype none

// 普通行步长与复用组步长共用计算输入，并在同一配置边沿保存。
module ia_row_step_register #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_size = 16
) (
    input wire logic clk /* 工作时钟 */,
    input wire logic rst_n /* 低有效复位 */,
    input wire logic i_enable /* 接收本次配置并保存两类字节步长 */,
    input wire logic i_tile_packed /* 输入矩阵采用连续分块布局 */,
    input wire logic i_use_16bits /* 每个输入元素占两个字节 */,
    input wire logic [p_width-1:0] i_reuse_num /* 一组输入复用的矩阵块数 */,
    input wire logic [p_width-1:0] i_row_stride /* 普通行布局相邻行的字节步长 */,
    input wire logic [p_width-1:0] i_packed_tiles /* 连续分块布局在归约方向上的矩阵块数 */,
    output logic [p_width-1:0] o_tile_step /* 已保存的单个行矩阵块地址步长 */,
    output logic [p_width-1:0] o_group_step /* 已保存的整个复用组地址步长 */
);
    localparam int p_log2_size = $clog2(p_size);
    logic [p_width-1:0] tile_step_nxt, group_step_nxt;
    logic [p_width-1:0] tile_step, group_step;
    logic [6:0] reuse_factor;
    (* use_dsp = "yes" *) logic [p_width-1:0] row_product;

    assign tile_step_nxt = i_tile_packed ?
        (i_packed_tiles << (2*p_log2_size + (i_use_16bits ? 1 : 0))) :
        (i_row_stride << p_log2_size);

    if (p_width >= 7) begin : g_encoded_factor
        always_comb begin
            reuse_factor = 7'd1;
            case (i_reuse_num)
                p_width'(2):  reuse_factor = 7'd2;
                p_width'(4):  reuse_factor = 7'd4;
                p_width'(8):  reuse_factor = 7'd8;
                p_width'(16): reuse_factor = 7'd16;
                p_width'(25): reuse_factor = 7'd25;
                p_width'(32): reuse_factor = 7'd32;
                p_width'(64): reuse_factor = 7'd64;
                default: ;
            endcase
        end
        assign row_product = p_width'(tile_step_nxt * reuse_factor);
        assign group_step_nxt = row_product;
    end else begin : g_narrow_factor
        always_comb begin
            group_step_nxt = tile_step_nxt;
            case (i_reuse_num)
                p_width'(1):  group_step_nxt = tile_step_nxt;
                p_width'(2):  group_step_nxt = tile_step_nxt << 1;
                p_width'(4):  group_step_nxt = tile_step_nxt << 2;
                p_width'(8):  group_step_nxt = tile_step_nxt << 3;
                p_width'(16): group_step_nxt = tile_step_nxt << 4;
                p_width'(25): group_step_nxt = (tile_step_nxt << 4) + (tile_step_nxt << 3) + tile_step_nxt;
                p_width'(32): group_step_nxt = tile_step_nxt << 5;
                p_width'(64): group_step_nxt = tile_step_nxt << 6;
                default: ;
            endcase
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tile_step <= '0;
            group_step <= '0;
        end else if (i_enable) begin
            tile_step <= tile_step_nxt;
            group_step <= group_step_nxt;
        end
    end

    assign o_tile_step = tile_step;
    assign o_group_step = group_step;
endmodule

`default_nettype wire
