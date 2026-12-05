// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 选择正式输入或已保存请求的释放描述，生成三十二位缓存行释放序号。
// 位[17:0]保存行号，位[21:18]保存右移量，位22表示禁止释放。
module conv_cache_retire_decode (
  input wire logic i_use_incoming, // 当前处理采用正式输入请求的元数据
  input wire logic [31:0] i_incoming, // 正式输入请求的完整释放描述
  input wire logic [31:0] i_saved, // 已保存请求的完整释放描述
  output logic [31:0] o_retire // 处理请求对应的完整释放序号
);
  logic [22:0] selected_payload;

  // 先选择请求描述，再共享一套移位逻辑；未知选择信号沿用保存请求。
  always_comb begin
    selected_payload = i_saved[22:0];
    if (i_use_incoming) selected_payload = i_incoming[22:0];
    o_retire = selected_payload[22] ? 32'hffff_ffff :
        ({14'd0, selected_payload[17:0]} >> selected_payload[21:18]);
  end
endmodule

`default_nettype wire
