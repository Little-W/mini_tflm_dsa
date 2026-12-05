`default_nettype none
// 按地址低四位选择组内数据，再按高位选择数据组。
module axil_read_grouped #(
  parameter int p_width = 32
) (
  input wire logic [11:0] i_address, // 以字为单位的读地址。
  input wire logic [p_width-1:0] i_word [128], // 待读取的寄存器字表。
  output logic [p_width-1:0] o_data // 地址有效时选择的数据。
);
  wire [p_width-1:0] group_data [8];
  logic [p_width-1:0] selected;
  for (genvar group = 0; group < 8; group++) begin : g_group
    assign group_data[group] = i_word[{3'(group), i_address[3:0]}];
  end
  always_comb begin
    selected = '0;
    for (int group = 0; group < 8; group++)
      if (i_address[6:4] == 3'(group)) selected = group_data[group];
    o_data = '0;
    if (32'(i_address) < 32'd128) o_data = selected;
  end
endmodule

// 完整地址同时译码，未匹配和未知地址返回零。
module axil_read_decoded #(
  parameter int p_width = 32
) (
  input wire logic [11:0] i_address, // 以字为单位的读地址。
  input wire logic [p_width-1:0] i_word [128], // 待读取的寄存器字表。
  output logic [p_width-1:0] o_data // 地址有效时选择的数据。
);
  always_comb begin
    o_data = '0;
    for (int word_index = 0; word_index < 128; word_index++)
      if (i_address == 12'(word_index)) o_data = i_word[word_index];
  end
endmodule
`default_nettype wire
