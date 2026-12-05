`timescale 1ns/1ps
`default_nettype none
// 两组各八通道共用八路完整乘加，快照包含已接收但尚未提交的乘积。
module s16_dw_vector_accum_grouped (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位，取消在途乘积。
  input wire logic i_flush, // 取消在途乘积和快照请求。
  input wire logic i_initialize, // 加载下一像素的十六个偏置。
  input wire logic [1023:0] i_bias, // 十六个有符号六十四位初始值。
  input wire logic i_issue_valid, // 当前八路输入与权重有效。
  output logic o_issue_ready, // 当前索引合法且可以接收运算。
  input wire logic [4:0] i_issue_base, // 当前组首通道，仅支持零或八。
  input wire logic [7:0] i_issue_mask, // 当前组八路有效标志。
  input wire logic [127:0] i_activation, // 八路有符号十六位输入。
  input wire logic [63:0] i_weight, // 八路有符号八位权重。
  input wire logic i_snapshot_request, // 请求当前像素完整快照。
  output logic o_snapshot_valid, // 包含末组结果的快照有效。
  input wire logic i_snapshot_ready, // 下游接受当前快照。
  output logic [1023:0] o_snapshot_data, // 十六个完整有符号累加值。
  output logic o_pending, // 有已接收但尚未提交的乘积。
  output logic o_snapshot_overflow // 当前或之前发生六十四位有符号溢出。
);
  logic signed [63:0] accum[16], chosen[8], sum[8];
  logic signed [23:0] product[8];
  logic [7:0] pending_mask, lane_overflow;
  logic pending, pending_group, overflow_sticky;
  logic legal_base;
  assign legal_base=(i_issue_base==0 || i_issue_base==8);
  assign o_issue_ready=rst_n && !i_flush && !i_initialize && !i_snapshot_request && legal_base;
  assign o_snapshot_valid=rst_n && !i_flush && !i_initialize && i_snapshot_request;
  assign o_pending=pending;
  assign o_snapshot_overflow=overflow_sticky || (|lane_overflow);
  for (genvar lane=0;lane<8;lane++) begin : g_lane
    assign chosen[lane]=pending_group ? accum[lane+8] : accum[lane];
    assign sum[lane]=chosen[lane]+{{40{product[lane][23]}},product[lane]};
    assign lane_overflow[lane]=pending && pending_mask[lane] &&
        (chosen[lane][63]==product[lane][23]) && (sum[lane][63]!=chosen[lane][63]);
    // 每路加法只服务当前组；未选中的另一组直接提供保持值。
    assign o_snapshot_data[64*lane+:64]=pending && pending_mask[lane] && !pending_group ? sum[lane] : accum[lane];
    assign o_snapshot_data[64*(lane+8)+:64]=pending && pending_mask[lane] && pending_group ? sum[lane] : accum[lane+8];
    always_ff @(posedge clk) begin
      if (rst_n && !i_flush) begin
        if (i_initialize || (o_snapshot_valid && i_snapshot_ready)) begin
          accum[lane]<=$signed(i_bias[64*lane+:64]);
          accum[lane+8]<=$signed(i_bias[64*(lane+8)+:64]);
        end else if (pending && pending_mask[lane]) begin
          if (pending_group) accum[lane+8]<=sum[lane];
          else accum[lane]<=sum[lane];
        end
      end
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin pending<=0;pending_mask<=0;pending_group<=0;overflow_sticky<=0;end
    else if (i_flush) begin pending<=0;pending_mask<=0;overflow_sticky<=0;end
    else if (i_initialize || (o_snapshot_valid && i_snapshot_ready)) begin
      pending<=0;pending_mask<=0;overflow_sticky<=0;
    end else begin
      if (pending && (|lane_overflow)) overflow_sticky<=1'b1;
      pending<=i_issue_valid && o_issue_ready;
      if (i_issue_valid && o_issue_ready) begin
        pending_group<=i_issue_base[3];pending_mask<=i_issue_mask;
        for (int lane=0;lane<8;lane++)
          product[lane]<=$signed(i_activation[16*lane+:16])*$signed(i_weight[8*lane+:8]);
      end
    end
  end
endmodule
`default_nettype wire
