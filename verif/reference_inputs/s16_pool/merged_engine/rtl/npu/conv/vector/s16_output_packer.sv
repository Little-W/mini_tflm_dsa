`timescale 1ns/1ps
`default_nettype none
// 将按通道顺序产生的十六位结果合并为带字节使能的对齐总线数据拍。
module s16_output_packer #(
  parameter int p_bus_width=64,
  parameter int p_channels=16,
  parameter int p_count_width=$clog2(p_channels+1)
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位，取消当前写回。
  input wire logic i_flush, // 取消当前写回和未接收的数据拍。
  input wire logic i_start, // 开始写出一个像素的结果。
  input wire logic [31:0] i_base, // 结果首字节地址，要求二字节对齐。
  input wire logic [p_count_width-1:0] i_count, // 当前像素的有效通道数量。
  input wire logic i_data_valid, // 输入通道数据和编号有效。
  output logic o_data_ready, // 可以接收当前通道数据。
  input wire logic [p_count_width-1:0] i_channel, // 当前结果在像素中的通道编号。
  input wire logic signed [15:0] i_data, // 当前通道的有符号十六位结果。
  output logic o_write_valid, // 对齐数据拍及字节使能有效。
  input wire logic i_write_ready, // 下游可以接收当前数据拍。
  output logic [31:0] o_write_addr, // 当前对齐数据拍的字节地址。
  output logic [p_bus_width-1:0] o_write_data, // 按小端顺序排列的结果数据。
  output logic [p_bus_width/8-1:0] o_write_mask, // 当前数据拍逐字节写使能。
  output logic o_write_last, // 当前数据拍包含最后一个通道。
  output logic o_done, // 最后一个数据拍已被接收的单周期标志。
  output logic o_busy, // 当前像素仍有未完成的输出。
  output logic o_fault // 起始地址、长度或通道顺序无效。
);
  localparam int p_bytes=p_bus_width/8;
  localparam int p_lane_bits=$clog2(p_bytes);
  logic active, pending, pending_last;
  logic [31:0] next_addr, beat_addr;
  logic [p_count_width-1:0] count_saved, next_channel;
  logic [p_bus_width-1:0] beat_data;
  logic [p_bytes-1:0] beat_mask;
  logic [32:0] end_address;
  logic end_overflow;
  assign end_address={1'b0,i_base}+(33'(i_count)<<1);
  assign end_overflow=end_address[32] && (|end_address[31:0]);
  assign o_data_ready=active && !pending && !o_fault && !i_flush;
  assign o_write_valid=pending && !o_fault && !i_flush;
  assign o_write_addr=beat_addr;
  assign o_write_data=beat_data;
  assign o_write_mask=beat_mask;
  assign o_write_last=pending_last;
  assign o_busy=active || pending;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      active<=0;pending<=0;pending_last<=0;next_addr<=0;beat_addr<=0;
      count_saved<=0;next_channel<=0;beat_data<=0;beat_mask<=0;o_done<=0;o_fault<=0;
    end else if (i_flush) begin
      active<=0;pending<=0;pending_last<=0;beat_mask<=0;o_done<=0;o_fault<=0;
    end else begin
      o_done<=0;
      if (i_start && !active && !pending) begin
        o_fault <= i_base[0] || i_count==0 || i_count>p_count_width'(p_channels) || end_overflow;
        active <= !(i_base[0] || i_count==0 || i_count>p_count_width'(p_channels) || end_overflow);
        next_addr<=i_base;beat_addr<=i_base & ~32'(p_bytes-1);
        count_saved<=i_count;next_channel<=0;beat_data<=0;beat_mask<=0;pending_last<=0;
      end else begin
        if (o_write_valid && i_write_ready) begin
          pending<=0;beat_data<=0;beat_mask<=0;beat_addr<=beat_addr+32'(p_bytes);
          if (pending_last) begin active<=0;o_done<=1;end
          pending_last<=0;
        end
        if (i_data_valid && o_data_ready) begin
          if (i_channel != next_channel) begin o_fault<=1;active<=0;end
          else begin
            // 半字按低字节在前放置；非最后数据拍在总线字边界提交。
            beat_data[8*next_addr[p_lane_bits-1:0]+:16] <= i_data;
            beat_mask[next_addr[p_lane_bits-1:0]+:2] <= 2'b11;
            next_addr<=next_addr+32'd2;next_channel<=next_channel+1'b1;
            if (next_channel+1'b1 == count_saved || next_addr[p_lane_bits-1:0] == p_lane_bits'(p_bytes-2)) begin
              pending<=1;pending_last <= next_channel+1'b1 == count_saved;
            end
          end
        end
      end
    end
  end
endmodule
`default_nettype wire
