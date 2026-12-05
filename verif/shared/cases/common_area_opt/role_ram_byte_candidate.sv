`default_nettype none
// 双端口逐字节存储，读取输出在未访问时保持。
module role_ram_byte_candidate #(
  parameter int p_depth = 128,
  parameter int p_addr_width = $clog2(p_depth)
) (
  input wire logic clk, // 工作时钟。
  input wire logic i_access_enable, // 当前周期允许访问存储器。
  input wire logic i_a_enable, // 端口 A 的读取请求。
  input wire logic i_a_read_allowed, // 端口 A 的读取地址允许访问。
  input wire logic i_a_write, // 端口 A 的逐字节写请求。
  input wire logic [p_addr_width-1:0] i_a_addr, // 端口 A 地址。
  input wire logic [127:0] i_a_data, // 端口 A 写入数据。
  input wire logic [15:0] i_a_mask, // 端口 A 逐字节写入掩码。
  output logic [127:0] o_a_data, // 端口 A 保持的同步读取结果。
  input wire logic i_b_enable, // 端口 B 的读取请求。
  input wire logic i_b_write, // 端口 B 的整字写请求。
  input wire logic [p_addr_width-1:0] i_b_addr, // 端口 B 地址。
  input wire logic [127:0] i_b_data, // 端口 B 写入数据。
  output logic [127:0] o_b_data // 端口 B 保持的同步读取结果。
);
  for (genvar byte_index = 0; byte_index < 16; byte_index++) begin : g_byte
    (* ram_style = "block" *) logic [7:0] memory [p_depth];
    // 每个端口分别更新同一字节，输出读取边沿之前保存的数据。
    always_ff @(posedge clk) begin
      if (i_access_enable && i_a_write && i_a_mask[byte_index])
        memory[i_a_addr] <= i_a_data[8*byte_index+:8];
      if (i_access_enable && ((i_a_enable && i_a_read_allowed) || i_a_write))
        o_a_data[8*byte_index+:8] <= memory[i_a_addr];
    end
    always_ff @(posedge clk) begin
      if (i_access_enable && i_b_write) memory[i_b_addr] <= i_b_data[8*byte_index+:8];
      if (i_access_enable && (i_b_enable || i_b_write))
        o_b_data[8*byte_index+:8] <= memory[i_b_addr];
    end
  end
endmodule
`default_nettype wire
