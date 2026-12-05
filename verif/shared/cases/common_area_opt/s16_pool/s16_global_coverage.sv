// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 检查分段原始读取逐元素的有效位、通道次序和完成数量。
module s16_global_coverage #(
  parameter int unsigned p_channels=16,
  parameter int unsigned p_lanes=4,
  parameter int unsigned p_max_taps=256,
  parameter int unsigned p_count_width=$clog2(p_max_taps+1),
  parameter int unsigned p_channel_width=p_channels>1 ? $clog2(p_channels) : 1
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效异步复位。
  input wire logic i_flush, // 撤销当前检查及结果。
  input wire logic i_start, // 启动一次分段读取的覆盖检查。
  input wire logic [p_channels-1:0] i_active, // 当前读取所需的活动通道。
  input wire logic [p_count_width-1:0] i_expected_taps, // 每个活动通道要求的有效位置数。
  input wire logic i_response_valid, // 当前原始读取拍有效。
  input wire logic [p_lanes-1:0] i_expected_mask, // 当前命令要求的元素位置。
  input wire logic [p_lanes-1:0] i_valid_mask, // DMA 实际提供的元素有效位。
  input wire logic [p_lanes-1:0][p_channel_width-1:0] i_channel, // 各元素实际写入的通道编号。
  input wire logic [p_lanes-1:0][p_count_width-1:0] i_tap_index, // 各元素对应的位置序号。
  input wire logic i_done, // 当前读取任务结束，可与最后响应同拍。
  input wire logic i_response_error, // DMA 返回错误。
  output logic o_done_valid, // 当前读取任务的检查结果有效一拍。
  output logic o_error // 遗漏、重复、次序错误、数量异常或 DMA 错误。
);
  logic [p_channels-1:0] active_q, active_work;
  logic [p_count_width-1:0] expected_q, expected_work;
  logic [p_count_width-1:0] counts [p_channels], counts_next [p_channels];
  logic [p_channel_width-1:0] next_channel, next_work, first_channel;
  logic running, prior_error, fault_work, found_first;

  // 按活动通道的自然顺序循环，跳过无效尾通道或空洞。
  function automatic [p_channel_width-1:0] next_active(
      input logic [p_channels-1:0] active_mask,
      input logic [p_channel_width-1:0] current);
    logic found;
    begin
      next_active = '0;
      found = 1'b0;
      for (int index=0;index<p_channels;index++)
        if (active_mask[index] && index > int'(current) && !found) begin
          next_active = p_channel_width'(index);
          found = 1'b1;
        end
      if (!found)
        for (int index=0;index<p_channels;index++)
          if (active_mask[index] && !found) begin
            next_active = p_channel_width'(index);
            found = 1'b1;
          end
    end
  endfunction

  always_comb begin
    first_channel='0; found_first=1'b0;
    for(int index=0;index<p_channels;index++)
      if(i_active[index] && !found_first) begin
        first_channel=p_channel_width'(index); found_first=1'b1;
      end
    active_work=i_start ? i_active : active_q;
    expected_work=i_start ? i_expected_taps : expected_q;
    next_work=i_start ? first_channel : next_channel;
    fault_work=i_start ? (running || !(|i_active) || i_expected_taps=='0 ||
                          i_expected_taps>p_count_width'(p_max_taps)) : prior_error;
    for(int index=0;index<p_channels;index++) counts_next[index]=i_start ? '0 : counts[index];
    if(i_response_valid) begin
      if(!running && !i_start) fault_work=1'b1;
      for(int lane=0;lane<p_lanes;lane++) begin
        if(i_expected_mask[lane]) begin
          if(!i_valid_mask[lane] || int'(i_channel[lane])>=p_channels ||
             !active_work[i_channel[lane]] || i_channel[lane]!=next_work ||
             i_tap_index[lane]!=counts_next[i_channel[lane]]) fault_work=1'b1;
          else begin
            if(counts_next[i_channel[lane]] == p_count_width'(p_max_taps)) fault_work=1'b1;
            else counts_next[i_channel[lane]]=counts_next[i_channel[lane]]+1'b1;
            next_work=next_active(active_work,next_work);
          end
        end
      end
    end
    if(i_response_error) fault_work=1'b1;
    if(i_done) begin
      if(!running && !i_start) fault_work=1'b1;
      for(int index=0;index<p_channels;index++)
        if(active_work[index] && counts_next[index]!=expected_work) fault_work=1'b1;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      running<=1'b0; prior_error<=1'b0; active_q<='0; expected_q<='0;
      next_channel<='0; o_done_valid<=1'b0; o_error<=1'b0;
      for(int index=0;index<p_channels;index++) counts[index]<='0;
    end else if(i_flush) begin
      running<=1'b0; prior_error<=1'b0; o_done_valid<=1'b0; o_error<=1'b0;
    end else begin
      o_done_valid<=1'b0;
      if(i_start || i_response_valid || i_done) begin
        if(i_start) begin active_q<=i_active; expected_q<=i_expected_taps; running<=1'b1; end
        next_channel<=next_work;
        prior_error<=fault_work;
        for(int index=0;index<p_channels;index++) counts[index]<=counts_next[index];
        if(i_done) begin o_done_valid<=1'b1; o_error<=fault_work; running<=1'b0; end
      end
    end
  end
endmodule
`default_nettype wire
