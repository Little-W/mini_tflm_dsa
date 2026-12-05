`default_nettype none
// 将八路输入按起始银行循环分配到八路输出。
module vector_rotation_reference #(
  parameter int p_width = 16
) (
  input wire logic [2:0] i_first, // 循环选择起点。
  input wire logic [p_width-1:0] i_data [8], // 八路待分配的数据。
  output logic [p_width-1:0] o_data [8] // 分配给八个银行的数据。
);
  wire [p_width-1:0] half [8];
  for (genvar bank = 0; bank < 8; bank++) begin : g_bank
    wire [p_width-1:0] halves [2];
    wire [p_width-1:0] choices [4];
    assign halves[0] = i_data[bank];
    assign halves[1] = i_data[(bank+4)%8];
    assign half[bank] = halves[i_first[2]];
    for (genvar step = 0; step < 4; step++) begin : g_step
      assign choices[step] = half[(bank+8-step)%8];
    end
    assign o_data[bank] = choices[i_first[1:0]];
  end
endmodule

// 共用八个起点选择信号，并保留未知选择位的四态结果。
module vector_rotation_candidate #(
  parameter int p_width = 16
) (
  input wire logic [2:0] i_first, // 循环选择起点。
  input wire logic [p_width-1:0] i_data [8], // 八路待分配的数据。
  output logic [p_width-1:0] o_data [8] // 分配给八个银行的数据。
);
  logic [7:0] select;
  logic data_parity;
  wire [p_width-1:0] reference_data [8];
  vector_rotation_reference #(.p_width(p_width)) u_reference (i_first, i_data, reference_data);
  always_comb begin
    data_parity = 1'b0;
    for (int lane = 0; lane < 8; lane++) data_parity ^= ^i_data[lane];
  end
  for (genvar step = 0; step < 8; step++) begin : g_step
    assign select[step] = i_first == 3'(step);
  end
  for (genvar bank = 0; bank < 8; bank++) begin : g_bank
    logic [p_width-1:0] selected;
    always_comb begin
      selected = '0;
      for (int step = 0; step < 8; step++)
        selected |= {p_width{select[step]}} & i_data[(bank+8-step)%8];
      case (^{i_first, data_parity})
        1'b0, 1'b1: o_data[bank] = selected;
        default: o_data[bank] = reference_data[bank];
      endcase
    end
  end
endmodule
`default_nettype wire
