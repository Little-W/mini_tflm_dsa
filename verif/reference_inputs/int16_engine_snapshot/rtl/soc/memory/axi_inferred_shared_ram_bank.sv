// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 以六十四位双端口存储字承载两个三十二位访问接口，支持逐字节写入和两拍读取。
module axi_inferred_shared_ram_bank #(
    parameter RAM_STYLE = "ultra",
    parameter integer ADDR_WIDTH = 14,
    parameter integer DEPTH_WORDS = 16384
) (
    input wire clk /* 模块工作时钟。 */,
    input wire rsta /* A 端口读输出的高电平有效复位。 */,
    input wire ena /* A 端口访问使能。 */,
    input wire [3:0] wea /* A 端口写入字节使能。 */,
    input wire [ADDR_WIDTH-1:0] addra /* A 端口六十四位存储字地址。 */,
    input wire addra_hi /* A 端口选择六十四位存储字的高半字。 */,
    input wire [31:0] dina /* A 端口写入数据。 */,
    output wire [31:0] douta /* A 端口读取数据。 */,
    input wire rstb /* B 端口读输出的高电平有效复位。 */,
    input wire enb /* B 端口访问使能。 */,
    input wire [3:0] web /* B 端口写入字节使能。 */,
    input wire [ADDR_WIDTH-1:0] addrb /* B 端口六十四位存储字地址。 */,
    input wire addrb_hi /* B 端口选择六十四位存储字的高半字。 */,
    input wire [31:0] dinb /* B 端口写入数据。 */,
    output wire [31:0] doutb /* B 端口读取数据。 */
);
    reg [63:0] douta_wide, doutb_wide;
    reg [63:0] read_a, read_b;
    (* ram_style = RAM_STYLE *) reg [63:0] memory [0:DEPTH_WORDS-1];
    reg addra_hi_q, addrb_hi_q;
    wire [7:0] wea_wide = addra_hi ? {wea, 4'b0000} : {4'b0000, wea};
    wire [63:0] dina_wide = addra_hi ? {dina, 32'b0} : {32'b0, dina};
    wire [7:0] web_wide = addrb_hi ? {web, 4'b0000} : {4'b0000, web};
    wire [63:0] dinb_wide = addrb_hi ? {dinb, 32'b0} : {32'b0, dinb};
    assign douta = addra_hi_q ? douta_wide[63:32] : douta_wide[31:0];
    assign doutb = addrb_hi_q ? doutb_wide[63:32] : doutb_wide[31:0];

    // Each port holds its read stage during writes; the output stage advances
    // independently of the access enable and has a synchronous reset.
    always @(posedge clk) begin
        if (ena) begin
            for (integer byte_index = 0; byte_index < 8; byte_index = byte_index + 1)
                if (wea_wide[byte_index]) memory[addra][8*byte_index +: 8] <= dina_wide[8*byte_index +: 8];
            if (!(|wea_wide)) read_a <= memory[addra];
        end
        if (rsta) douta_wide <= '0;
        else douta_wide <= read_a;
    end

    always @(posedge clk) begin
        if (enb) begin
            for (integer byte_index = 0; byte_index < 8; byte_index = byte_index + 1)
                if (web_wide[byte_index]) memory[addrb][8*byte_index +: 8] <= dinb_wide[8*byte_index +: 8];
            if (!(|web_wide)) read_b <= memory[addrb];
        end
        if (rstb) doutb_wide <= '0;
        else doutb_wide <= read_b;
    end

    always @(posedge clk) begin
        if (rsta) addra_hi_q <= 1'b0;
        else if (ena && (wea == 4'b0)) addra_hi_q <= addra_hi;
    end

    always @(posedge clk) begin
        if (rstb) addrb_hi_q <= 1'b0;
        else if (enb && (web == 4'b0)) addrb_hi_q <= addrb_hi;
    end
endmodule

`default_nettype wire
