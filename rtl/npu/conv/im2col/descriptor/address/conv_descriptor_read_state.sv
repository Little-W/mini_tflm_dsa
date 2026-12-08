// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 保存准备描述符的首字读取归属、数据字标签和单拍范围。
// 请求写入边沿保存标签分组比较结果，随后合并各组结果以取消重复读取。
module conv_descriptor_read_state #(
  parameter int p_word_shift = 3,
  parameter int p_lanes = 8,
  parameter int p_narrow_lanes = 4,
  parameter bit p_enabled = 1'b1
) (
  input wire logic i_clk, // 状态寄存器时钟
  input wire logic i_rst_n, // 低有效异步复位
  input wire logic i_configure, // 接收新卷积配置并清除读取状态
  input wire logic i_error, // 当前任务错误并清除读取状态
  input wire logic i_accept, // 接收新的准备描述符
  input wire logic i_commit, // 准备描述符转入运行项
  input wire logic i_read_fire, // 新描述符的首字候选进入请求寄存器
  input wire logic i_read_candidate, // 忽略快速路径和缓存字命中时的首字读取资格
  input wire logic i_response_consumed, // 当前运行项已经消费缓存响应
  input wire logic i_prepared_valid, // 当前存在尚未提交的准备描述符
  input wire logic i_request_write, // 请求寄存器本周期保存新候选
  input wire logic i_request_pending, // 请求寄存器内存在有效候选
  input wire logic [31:p_word_shift] i_capture_tag, // 本周期选中的请求地址标签
  input wire logic [31:0] i_incoming_address, // 待接收描述符的完整首地址
  input wire logic [31:0] i_columns, // 待接收描述符的有效列数
  input wire logic i_one_row, // 待接收描述符只有一行
  input wire logic i_narrow, // 待接收描述符限制输出通道数量
  input wire logic i_input_s16, // 输入样本占两个字节
  input wire logic i_fast, // 待接收描述符的快速上下文有效
  input wire logic i_padding, // 待接收描述符的首位置需要填充
  input wire logic i_group_fits, // 待接收描述符的列数处于当前通道组内
  input wire logic i_word_hit, // 待接收描述符命中运行数据字或当前响应
  output logic o_prepared_pending, // 准备项首字已经提交读取候选
  output logic o_active_pending, // 运行项正在等待其首字响应
  output logic [31:p_word_shift] o_prepared_tag, // 准备项实际首地址的数据字标签
  output logic o_prepared_word_ready, // 准备项可以复用已存在的数据字
  output logic o_single_word, // 准备项可在一个输出拍和一个数据字内完成
  output logic o_request_cancel // 当前请求复用前一准备项的数据字
);
  logic prepared_shape_q;
  logic [p_word_shift-1:0] prepared_offset_q;
  logic [31:0] prepared_bytes_q;
  logic prepared_word_fits;
  logic compare_valid_q, compare_candidate_q, compare_fast_q, compare_hit_q, tag_match;
  localparam int TAG_WIDTH = 32 - p_word_shift;
  localparam int TAG_GROUP_WIDTH = 4;
  localparam int TAG_GROUP_COUNT = (TAG_WIDTH + TAG_GROUP_WIDTH - 1) / TAG_GROUP_WIDTH;
  logic [TAG_GROUP_COUNT-1:0] compare_tag_equal_group_q;
  (* keep = "true" *) logic incoming_shape_ready;
  // 列范围与数据格式独立于填充比较准备，填充结果只参与保存前的最后选择。
  assign incoming_shape_ready = i_fast && i_one_row && i_columns <= 32'(p_lanes) &&
      (!i_narrow || i_columns <= 32'(p_narrow_lanes)) && i_group_fits;

  // 首地址低位和传输字节数在接收边沿保存，范围加法位于寄存器之后。
  conv_descriptor_word_span #(.p_word_shift(p_word_shift)) u_word_span (
    .i_offset(prepared_offset_q), .i_bytes(prepared_bytes_q), .o_inside(prepared_word_fits)
  );
  assign o_single_word = prepared_shape_q && prepared_word_fits;
  always_ff @(posedge i_clk) begin
    if (i_accept) begin
      o_prepared_tag <= i_incoming_address[31:p_word_shift];
      prepared_offset_q <= i_incoming_address[p_word_shift-1:0];
      prepared_bytes_q <= i_columns << i_input_s16;
      prepared_shape_q <= incoming_shape_ready && !i_padding;
      o_prepared_word_ready <= i_word_hit;
    end else if (o_request_cancel) o_prepared_word_ready <= 1'b1;
  end
  // 按四位保存相等标志，捕获后只需合并分组结果。
  for (genvar tag_group = 0; tag_group < TAG_GROUP_COUNT; tag_group++) begin : g_tag_match
    localparam int GROUP_LSB = p_word_shift + tag_group * TAG_GROUP_WIDTH;
    localparam int GROUP_REMAINING = 32 - GROUP_LSB;
    localparam int GROUP_WIDTH = GROUP_REMAINING < TAG_GROUP_WIDTH ? GROUP_REMAINING : TAG_GROUP_WIDTH;
    logic group_equal;

    assign group_equal = i_capture_tag[GROUP_LSB +: GROUP_WIDTH] ==
        o_prepared_tag[GROUP_LSB +: GROUP_WIDTH];
    always_ff @(posedge i_clk) begin
      if (i_request_write) compare_tag_equal_group_q[tag_group] <= group_equal;
    end
  end
  assign tag_match = &compare_tag_equal_group_q;
  assign o_request_cancel = p_enabled && compare_valid_q && i_request_pending && tag_match;
  // 分别保存独立资格和命中结果，在需要取消重复请求时合并。
  assign compare_valid_q = compare_candidate_q && compare_fast_q && !compare_hit_q;

  // 接收新项时写入其标志，提交时读取旧准备项标志；重复请求不进入缓存队列。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      o_prepared_pending <= 1'b0;
      o_active_pending <= 1'b0;
      compare_candidate_q <= 1'b0;
      compare_fast_q <= 1'b0;
      compare_hit_q <= 1'b0;
    end else if (i_configure || i_error) begin
      o_prepared_pending <= 1'b0;
      o_active_pending <= 1'b0;
      compare_candidate_q <= 1'b0;
      compare_fast_q <= 1'b0;
      compare_hit_q <= 1'b0;
    end else begin
      if (i_request_write) begin
        compare_candidate_q <= p_enabled && i_read_candidate && i_prepared_valid &&
            o_single_word && (o_prepared_pending || o_prepared_word_ready);
        compare_fast_q <= i_fast;
        compare_hit_q <= i_word_hit;
      end
      if (i_accept) o_prepared_pending <= i_read_fire;
      else if (i_commit || o_request_cancel) o_prepared_pending <= 1'b0;
      if (i_commit) o_active_pending <= o_prepared_pending && !o_request_cancel;
      else if (i_response_consumed) o_active_pending <= 1'b0;
    end
  end
endmodule

`default_nettype wire
