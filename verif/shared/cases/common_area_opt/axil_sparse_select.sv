`default_nettype none
// 按现有寄存器分布组织读回数据，供独立资源比较使用。
module axil_sparse_select #(
  parameter bit p_decoded = 1'b0
) (
  input wire logic [11:0] i_address, // 以字为单位的读地址。
  input wire logic [31:0] i_registers [47], // 寄存器与动态状态数据。
  output logic [31:0] o_data // 当前地址的读回数据。
);
  logic [31:0] words [128];
  always_comb begin
    for (int index = 0; index < 128; index++) words[index] = '0;
    words[0] = {21'd0, i_registers[0][10:1], 1'b0};
    words[1] = {24'd0, i_registers[1][7:0]};
    words[2] = i_registers[2];
    for (int index = 0; index < 19; index++) words[index+4] = i_registers[index+3];
    words[23] = {31'd0, i_registers[22][0]};
    for (int index = 0; index < 4; index++) words[index+24] = i_registers[index+23];
    words[28] = 32'd2;
    words[29] = i_registers[27];
    words[30] = i_registers[28];
    words[31] = i_registers[29];
    words[32] = {16'd0, i_registers[30][15:0]};
    for (int index = 0; index < 5; index++) words[index+33] = i_registers[index+31];
    words[38] = {{16{i_registers[36][15]}}, i_registers[36][15:0]};
    words[39] = 32'h0001_0007;
    words[44] = {23'd0, i_registers[37][8:0]};
    words[45] = i_registers[38];
    words[46] = 32'h0131_087f;
    for (int index = 0; index < 5; index++) words[index+51] = i_registers[index+41];
    words[56] = 32'd256;
    words[57] = 32'h1010_0407;
    words[63] = 32'h4e50_5531;
    words[64] = 32'd57344;
    words[65] = 32'd8192;
    words[66] = {29'd0, i_registers[40][2:0]};
    words[67] = 32'd22;
    words[68] = 32'd512;
    words[72] = i_registers[46];
    words[73] = 32'd31;
    words[77] = 32'd57344 - ({29'd0, i_registers[40][2:0]} * 32'd8192);
    words[78] = {29'd0, i_registers[40][2:0]} * 32'd8192;
    words[79] = 32'd4096;
  end
  if (p_decoded) begin : g_decoded
    axil_read_decoded u_select (i_address, words, o_data);
  end else begin : g_grouped
    axil_read_grouped u_select (i_address, words, o_data);
  end
endmodule
`default_nettype wire
