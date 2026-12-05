// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// 组合连续的窗口响应；非16位模式直接透传现有接口。
module s16_window_coalesce #(
  parameter int LANES=8,
  parameter int COL_W=4,
  localparam int COUNT_W=$clog2(2*LANES+1)
) (
  input wire logic clk, // 工作时钟
  input wire logic rst_n, // 低有效复位
  input wire logic clear, // 清除未完成的窗口数据
  input wire logic input_s16, // 当前任务使用十六位输入
  input wire logic in_valid, // 输入响应有效
  output logic in_ready, // 可以接收输入响应
  input wire logic [COL_W-1:0] in_col, // 输入响应起始列
  input wire logic signed [15:0] in_data[LANES], // 输入响应数据
  input wire logic [LANES-1:0] in_mask, // 输入响应有效通道
  input wire logic in_last, // 输入响应为当前窗口最后一拍
  input wire logic in_error, // 当前窗口发生错误
  output logic out_valid, // 输出响应有效
  input wire logic out_ready, // 下游可以接收输出响应
  output logic [COL_W-1:0] out_col, // 输出响应起始列
  output logic signed [15:0] out_data[LANES], // 输出响应数据
  output logic [LANES-1:0] out_mask, // 输出响应有效通道
  output logic out_last, // 输出响应为当前窗口最后一拍
  output logic out_error, // 当前窗口错误已可报告
  output logic busy // 仍有缓存数据或错误等待处理
);
  logic signed [15:0] data_q[2*LANES];
  logic [2*LANES-1:0] mask_q;
  logic [COUNT_W-1:0] count_q, incoming_span;
  logic [COL_W-1:0] col_q;
  logic final_q,error_q;
  logic grouped_valid,grouped_last;
  logic signed [15:0] rotated_data[LANES];
  logic [LANES-1:0] rotated_mask;
  if (LANES==8) begin : g_input_rotation
    for (genvar lane=0;lane<LANES;lane++) begin : g_lane
      logic [2:0] source_lane;
      assign source_lane=3'(lane)-count_q[2:0];
      assign rotated_data[lane]=in_data[source_lane];
      assign rotated_mask[lane]=in_mask[source_lane];
    end
  end else begin : g_unused_rotation
    for (genvar lane=0;lane<LANES;lane++) begin : g_lane
      assign rotated_data[lane]='0;
      assign rotated_mask[lane]=1'b0;
    end
  end
  always_comb begin
    incoming_span='0;
    for (int lane=0;lane<LANES;lane++)
      if (in_mask[lane]) incoming_span=COUNT_W'(lane+1);
  end
  assign grouped_valid=(count_q>=COUNT_W'(LANES)) || final_q || (error_q && count_q!=0);
  assign grouped_last=final_q && count_q<=COUNT_W'(LANES);
  assign in_ready=input_s16 ? (!grouped_valid && !in_error && !error_q) : out_ready;
  assign out_valid=input_s16 ? grouped_valid : in_valid;
  assign out_col=input_s16 ? col_q : in_col;
  assign out_mask=input_s16 ? mask_q[LANES-1:0] : in_mask;
  assign out_last=input_s16 ? grouped_last : in_last;
  assign out_error=input_s16 ? (error_q && count_q==0) : in_error;
  assign busy=input_s16 && (count_q!=0 || final_q || error_q);
  for (genvar lane=0;lane<LANES;lane++) begin : g_output
    assign out_data[lane]=input_s16 ? data_q[lane] : in_data[lane];
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      count_q<=0;mask_q<='0;col_q<=0;final_q<=0;error_q<=0;
      for (int lane=0;lane<2*LANES;lane++) data_q[lane]<=0;
    end else if (clear) begin
      count_q<=0;mask_q<='0;col_q<=0;final_q<=0;error_q<=0;
    end else if (input_s16) begin
      if (in_error) error_q<=1;
      if (out_valid && out_ready) begin
        if (out_last) begin count_q<=0;mask_q<='0;col_q<=0;final_q<=0; end
        else if (error_q && count_q<=COUNT_W'(LANES)) begin
          count_q<=0;mask_q<='0;col_q<=0;final_q<=0;
        end
        else begin
          count_q<=count_q-COUNT_W'(LANES);col_q<=col_q+COL_W'(LANES);
          mask_q<=mask_q>>LANES;
          for (int lane=0;lane<LANES;lane++) begin
            data_q[lane]<=data_q[lane+LANES];
            data_q[lane+LANES]<=0;
          end
        end
      end else if (in_valid && in_ready) begin
        if (count_q==0) col_q<=in_col;
        if (LANES==8) begin
          // 两个存储区共享输入旋转，仅对本次覆盖的位置写入。
          for (int lane=0;lane<2*LANES;lane++) begin
            if ((lane>=int'(count_q)) && (lane<int'(count_q)+int'(incoming_span))) begin
              data_q[lane]<=rotated_data[lane%LANES];
              mask_q[lane]<=rotated_mask[lane%LANES];
            end
          end
        end else begin
          for (int lane=0;lane<LANES;lane++) begin
            if (lane<int'(incoming_span)) begin
              data_q[int'(count_q)+lane]<=in_data[lane];
              mask_q[int'(count_q)+lane]<=in_mask[lane];
            end
          end
        end
        count_q<=count_q+incoming_span;
        if (in_last) final_q<=1;
      end
    end
  end
endmodule

`default_nettype wire
