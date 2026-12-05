// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 对比窗口队列和响应缓冲组成的输入接收逻辑。
module window_queue_fifo_ooc #(
  parameter bit p_buffered = 1'b0
) (
  input wire logic clk,rst_n,configure,enable,
  input wire logic req_valid,
  output logic req_ready,
  input wire logic [31:0] req_p0,req_q0,req_cols,
  input wire logic [1:0] req_tag,
  input wire logic frontend_ready,
  output logic frontend_valid,frontend_active,
  output logic [31:0] frontend_p0,frontend_q0,frontend_cols,
  output logic frontend_cols_valid,
  input wire logic frontend_rsp_valid,frontend_rsp_last,frontend_error,
  output logic frontend_rsp_ready,
  input wire logic [3:0] frontend_rsp_col,
  input wire logic signed [15:0] frontend_rsp_data[8],
  input wire logic [7:0] frontend_rsp_mask,
  input wire logic [3:0] input_ready,
  input wire logic state_failed,
  output logic rsp_valid,rsp_last,rsp_error,busy,
  output logic [1:0] rsp_tag,
  output logic [3:0] rsp_col,
  output logic signed [15:0] rsp_data[8],
  output logic [7:0] rsp_mask
);
  localparam int p_width=2+4+16*8+8+2;
  logic queue_rsp_valid,queue_rsp_ready,queue_rsp_last,queue_rsp_error,queue_busy;
  logic [1:0] queue_rsp_tag;
  logic [3:0] queue_rsp_col;
  logic signed [15:0] queue_rsp_data[8];
  logic [7:0] queue_rsp_mask;
  logic [7:0][15:0] queue_packed,rsp_packed;
  logic [p_width-1:0] fifo_input,fifo_output;
  logic consumer_ready,fifo_busy;
  for(genvar lane=0;lane<8;lane++) begin : g_lane
    assign queue_packed[lane]=queue_rsp_data[lane];
    assign rsp_data[lane]=(!p_buffered || rsp_valid) ? $signed(rsp_packed[lane]) : 16'sd0;
  end
  assign consumer_ready=!input_ready[rsp_tag] || state_failed || rsp_error;
  assign fifo_input={queue_rsp_tag,queue_rsp_col,queue_packed,queue_rsp_mask,queue_rsp_last,queue_rsp_error};
  assign {rsp_tag,rsp_col,rsp_packed,rsp_mask,rsp_last,rsp_error}=
      (!p_buffered || rsp_valid) ? fifo_output : '0;
  assign busy=queue_busy || fifo_busy;
  if(p_buffered) begin : g_buffered
    window_response_fifo2 #(.p_width(p_width)) u_fifo (
      .i_clk(clk),.i_rst_n(rst_n),.i_clear(configure),.i_valid(queue_rsp_valid),
      .o_ready(queue_rsp_ready),.i_data(fifo_input),.o_valid(rsp_valid),
      .i_ready(consumer_ready),.o_data(fifo_output),.o_busy(fifo_busy));
  end else begin : g_direct
    assign rsp_valid=queue_rsp_valid;
    assign queue_rsp_ready=consumer_ready;
    assign fifo_output=fifo_input;
    assign fifo_busy=1'b0;
  end
  conv_window_queue #(.DEPTH(4),.COL_W(4),.WINDOW_LANES(8),
      .p_max_cols(16),.p_frontend_outstanding(3)) u_queue (
    .clk(clk),.rst_n(rst_n),.configure(configure),.enable(enable),
    .req_valid(req_valid),.req_ready(req_ready),.req_p0(req_p0),.req_q0(req_q0),
    .req_cols(req_cols),.req_tag(req_tag),.rsp_valid(queue_rsp_valid),.rsp_ready(queue_rsp_ready),
    .rsp_tag(queue_rsp_tag),.rsp_col(queue_rsp_col),.rsp_data(queue_rsp_data),.rsp_mask(queue_rsp_mask),
    .rsp_last(queue_rsp_last),.rsp_error(queue_rsp_error),.busy(queue_busy),
    .frontend_valid(frontend_valid),.frontend_active(frontend_active),.frontend_ready(frontend_ready),
    .frontend_p0(frontend_p0),.frontend_q0(frontend_q0),.frontend_cols(frontend_cols),
    .frontend_cols_valid(frontend_cols_valid),.frontend_rsp_valid(frontend_rsp_valid),
    .frontend_rsp_ready(frontend_rsp_ready),.frontend_rsp_col(frontend_rsp_col),
    .frontend_rsp_data(frontend_rsp_data),.frontend_rsp_mask(frontend_rsp_mask),
    .frontend_rsp_last(frontend_rsp_last),.frontend_error(frontend_error));
endmodule

`default_nettype wire
