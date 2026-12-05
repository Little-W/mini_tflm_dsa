// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 接收逐位置的十六通道数据，按通道顺序输出平均池化或最大池化结果。
// p_max_taps 支持 1 至 65535，确保十六位输入的完整累加和不超出三十二位。
module s16_pool16_scheduler #(
  parameter int unsigned p_lanes = 16,
  parameter int unsigned p_tag_width = 16,
  parameter int unsigned p_max_taps = 256,
  parameter int unsigned p_dividers = 4,
  parameter int unsigned p_count_width = $clog2(p_max_taps+1),
  parameter int unsigned p_lane_index_width = p_lanes > 1 ? $clog2(p_lanes) : 1
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效异步复位，撤销当前窗口。
  input wire logic i_enable, // 允许接收请求、输入位置并推进计算。
  input wire logic i_flush, // 撤销当前窗口和尚未接收的结果。
  input wire logic i_start_valid, // 新窗口配置有效。
  output logic o_start_ready, // 当前时钟沿能够接收窗口配置。
  input wire logic i_average, // 一为平均池化，零为最大池化。
  input wire logic [p_lanes-1:0] i_active, // 当前窗口需要输出的通道。
  input wire logic [p_tag_width-1:0] i_tag, // 当前窗口标签。
  input wire logic signed [15:0] i_activation_min, // 激活下限。
  input wire logic signed [15:0] i_activation_max, // 激活上限。
  input wire logic i_tap_valid, // 当前池化位置输入有效。
  output logic o_tap_ready, // 当前时钟沿能够接收池化位置。
  input wire logic i_tap_last, // 当前输入为窗口最后一个位置。
  input wire logic i_tap_in_window, // 当前空间位置位于输入张量内。
  input wire logic [p_lanes-1:0] i_tap_mask, // 当前空间位置各通道的数据有效位。
  input wire logic [p_lanes-1:0][15:0] i_tap_data, // 各通道有符号十六位数据。
  output logic o_valid, // 当前通道结果或窗口错误有效。
  input wire logic i_ready, // 调用方能够接收当前结果。
  output logic o_busy, // 当前窗口尚未结束或结果尚未接收。
  output logic o_error, // 有效通道为空或有效元素数超过上限。
  output logic [p_tag_width+p_lane_index_width-1:0] o_tag, // 窗口标签和结果通道号。
  output logic o_last, // 当前结果是窗口的最后一个通道或错误结果。
  output logic signed [15:0] o_data // 当前通道的池化结果。
);
  typedef enum logic [2:0] {IDLE, COLLECT, CHECK, PROCESS, RESULT} state_t;
  state_t state;
  logic average;
  logic [p_lanes-1:0] active;
  logic signed [15:0] activation_min, activation_max;
  logic signed [31:0] sums [p_lanes];
  logic signed [15:0] maxima [p_lanes];
  logic [p_count_width-1:0] counts [p_lanes];
  logic [p_lane_index_width-1:0] lane_index, return_index, return_next_index;
  logic [p_lane_index_width-1:0] output_index, first_index, next_index;
  logic [p_tag_width-1:0] window_tag;
  logic [p_lanes-1:0][15:0] result_data;
  logic found_first, found_next, later_active, found_return_next, return_has_later;
  logic issue_done;
  logic overflow, missing;
  logic divider_ready, divider_valid, divider_busy, divider_error;
  logic signed [15:0] divider_data;

  assign o_start_ready = i_enable && !i_flush && state == IDLE;
  assign o_tap_ready = i_enable && !i_flush && state == COLLECT;
  assign o_valid = !i_flush && state == RESULT;
  assign o_busy = state != IDLE;
  assign o_tag = {window_tag, output_index};
  assign o_last = o_error || !later_active;
  assign o_data = o_error ? 16'sd0 : $signed(result_data[output_index]);
  always_comb begin
    missing = !(|active);
    first_index = '0;
    next_index = '0;
    found_first = 1'b0;
    found_next = 1'b0;
    later_active = 1'b0;
    found_return_next = 1'b0;
    return_has_later = 1'b0;
    return_next_index = '0;
    for (int lane=0; lane<p_lanes; lane++)
      begin
        if (active[lane] && counts[lane] == '0) missing = 1'b1;
        if (active[lane] && !found_first) begin
          first_index = p_lane_index_width'(lane);
          found_first = 1'b1;
        end
        if (active[lane] && lane > int'(output_index)) begin
          later_active = 1'b1;
          if (!found_next) begin
            next_index = p_lane_index_width'(lane);
            found_next = 1'b1;
          end
        end
        if (active[lane] && lane > int'(return_index)) begin
          return_has_later = 1'b1;
          if (!found_return_next) begin
            return_next_index = p_lane_index_width'(lane);
            found_return_next = 1'b1;
          end
        end
      end
  end

  // 平均池化按通道顺序交错提交，各除法单元按同一顺序返回结果。
  s16_avg_pool_parallel #(.p_max_taps(p_max_taps), .p_count_width(p_count_width),
      .p_lanes(p_dividers), .p_pipeline(1'b1)) u_divider (
    .clk(clk), .rst_n(rst_n), .i_enable(i_enable), .i_abort(i_flush),
    .i_valid(state == PROCESS && !issue_done && active[lane_index]), .o_ready(divider_ready),
    .i_sum(sums[lane_index]), .i_count(counts[lane_index]),
    .i_activation_min(activation_min), .i_activation_max(activation_max),
    .o_valid(divider_valid), .i_ready(state == PROCESS && i_enable),
    .o_busy(divider_busy), .o_data(divider_data), .o_error(divider_error)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= IDLE;
      average <= 1'b0;
      active <= '0;
      activation_min <= '0;
      activation_max <= '0;
      lane_index <= '0;
      return_index <= '0;
      issue_done <= 1'b0;
      output_index <= '0;
      overflow <= 1'b0;
      o_error <= 1'b0;
      window_tag <= '0;
      result_data <= '0;
      for (int lane=0; lane<p_lanes; lane++) begin
        sums[lane] <= '0;
        counts[lane] <= '0;
        maxima[lane] <= -16'sd32768;
      end
    end else if (i_flush) begin
      state <= IDLE;
      o_error <= 1'b0;
    end else if (state == RESULT && i_ready) begin
      if (o_last) state <= IDLE;
      else output_index <= next_index;
    end else if (i_enable) begin
      case (state)
        IDLE: if (i_start_valid) begin
          average <= i_average;
          active <= i_active;
          activation_min <= i_activation_min;
          activation_max <= i_activation_max;
          window_tag <= i_tag;
          result_data <= '0;
          o_error <= 1'b0;
          overflow <= 1'b0;
          lane_index <= '0;
          return_index <= '0;
          issue_done <= 1'b0;
          for (int lane=0; lane<p_lanes; lane++) begin
            sums[lane] <= '0;
            counts[lane] <= '0;
            maxima[lane] <= -16'sd32768;
          end
          state <= COLLECT;
        end
        COLLECT: if (i_tap_valid) begin
          if (i_tap_in_window) begin
            for (int lane=0; lane<p_lanes; lane++) begin
              if (active[lane] && i_tap_mask[lane]) begin
                if (counts[lane] == p_count_width'(p_max_taps)) overflow <= 1'b1;
                else begin
                  counts[lane] <= counts[lane] + 1'b1;
                  sums[lane] <= sums[lane] + {{16{i_tap_data[lane][15]}}, i_tap_data[lane]};
                  if ($signed(i_tap_data[lane]) > maxima[lane]) maxima[lane] <= $signed(i_tap_data[lane]);
                end
              end
            end
          end
          if (i_tap_last) state <= CHECK;
        end
        CHECK: begin
          output_index <= first_index;
          if (overflow || missing) begin
            o_error <= 1'b1;
            state <= RESULT;
          end else if (average) begin
            lane_index <= '0;
            return_index <= first_index;
            issue_done <= 1'b0;
            state <= PROCESS;
          end else begin
            for (int lane=0; lane<p_lanes; lane++) begin
              if (active[lane]) begin
                if (maxima[lane] < activation_min) result_data[lane] <= activation_min;
                else if (maxima[lane] > activation_max) result_data[lane] <= activation_max;
                else result_data[lane] <= maxima[lane];
              end
            end
            state <= RESULT;
          end
        end
        PROCESS: begin
          if (!issue_done && (!active[lane_index] || divider_ready)) begin
            if (lane_index == p_lane_index_width'(p_lanes-1)) issue_done <= 1'b1;
            else lane_index <= lane_index + 1'b1;
          end
          if (divider_valid) begin
            result_data[return_index] <= divider_data;
            if (divider_error) o_error <= 1'b1;
            if (!return_has_later) state <= RESULT;
            else return_index <= return_next_index;
          end
        end
        RESULT: ;
        default: state <= IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
