`timescale 1ns/1ps
module window_error_backpressure_tb;
  logic clk=0,rst_n=0,configure=0,req_valid=0,rsp_ready=0;
  logic in_valid=0,in_last=0,in_error=0;logic [3:0] in_col=0;logic [7:0] in_mask=0;
  logic [1:0] request_tag=0;logic signed [15:0] in_data[8];
  wire req_ready,rsp_valid,rsp_last,rsp_error,busy,frontend_valid,frontend_active,frontend_cols_valid;
  wire [1:0] rsp_tag;wire [3:0] rsp_col;wire [7:0] rsp_mask;wire signed [15:0] rsp_data[8];
  wire [31:0] frontend_p0,frontend_q0,frontend_cols;
  wire in_ready,merged_valid,merged_ready,merged_last,merged_error,merged_busy;
  wire [3:0] merged_col;wire [7:0] merged_mask;wire signed [15:0] merged_data[8];
  int launches=0,normal_beats=0,error_beats=0;
  always #5 clk=~clk;
  always @(posedge clk) if(rst_n && !configure) begin
    if(frontend_valid) launches++;
    if(rsp_valid && rsp_ready) begin
      if(rsp_error) begin
        if(!rsp_last || rsp_mask!=0 || rsp_tag!=2'(error_beats))$fatal(1,"error retirement mismatch");
        error_beats++;
      end else begin
        if(rsp_tag!=0 || rsp_last || rsp_mask!==8'h0f)$fatal(1,"partial response mismatch");
        normal_beats++;
      end
    end
  end
  conv_window_queue #(.DEPTH(4),.TAG_W(2),.COL_W(4),.WINDOW_LANES(8),.p_frontend_outstanding(3)) q (
    .clk,.rst_n,.configure,.enable(1'b1),.req_valid,.req_ready,.req_p0(32'd0),.req_q0(32'd0),.req_cols(32'd4),.req_tag(request_tag),
    .rsp_valid,.rsp_ready,.rsp_tag,.rsp_col,.rsp_data,.rsp_mask,.rsp_last,.rsp_error,.busy,
    .frontend_valid,.frontend_active,.frontend_ready(1'b1),.frontend_p0,.frontend_q0,.frontend_cols,.frontend_cols_valid,
    .frontend_rsp_valid(merged_valid),.frontend_rsp_ready(merged_ready),.frontend_rsp_col(merged_col),
    .frontend_rsp_data(merged_data),.frontend_rsp_mask(merged_mask),.frontend_rsp_last(merged_last),.frontend_error(merged_error));
  s16_window_coalesce #(.LANES(8),.COL_W(4)) m (
    .clk,.rst_n,.clear(configure),.input_s16(1'b1),.in_valid,.in_ready,.in_col,.in_data,.in_mask,.in_last,.in_error,
    .out_valid(merged_valid),.out_ready(merged_ready),.out_col(merged_col),.out_data(merged_data),.out_mask(merged_mask),
    .out_last(merged_last),.out_error(merged_error),.busy(merged_busy));
  task automatic tick; @(posedge clk);#1;@(negedge clk);endtask
  initial begin
    for(int i=0;i<8;i++)in_data[i]=16'(i+1);
    repeat(2)tick();rst_n=1;tick();req_valid=1;
    if(!req_ready)$fatal(1,"request not ready");tick();request_tag=1;
    if(!req_ready)$fatal(1,"second request not ready");tick();req_valid=0;
    wait(launches==2);@(negedge clk);
    in_valid=1;in_mask=8'h0f;in_last=0;tick();in_valid=0;
    in_error=1;in_valid=1;in_last=1;#1;if(in_ready)$fatal(1,"error accepted final input");
    tick();in_error=0;in_valid=0;in_last=0;
    repeat(3)begin if(!rsp_valid || rsp_error || rsp_last || rsp_mask!==8'h0f)$fatal(1,"partial response not held");tick();end
    rsp_ready=1;tick();
    if(!rsp_valid || !rsp_error || !rsp_last)$fatal(1,"missing error after partial response");
    tick();if(!rsp_valid || !rsp_error || rsp_tag!=1)$fatal(1,"missing second error");
    tick();rsp_ready=0;repeat(2)tick();
    if(normal_beats!=1 || error_beats!=2 || busy)$fatal(1,"error did not retire windows");
    configure=1;tick();configure=0;tick();
    if(busy || merged_busy || rsp_valid)$fatal(1,"error survived configuration");
    request_tag=2;req_valid=1;tick();req_valid=0;wait(launches==3);@(negedge clk);
    in_error=1;tick();in_error=0;
    repeat(3)begin if(!rsp_valid || !rsp_error || !rsp_last || rsp_tag!=2)$fatal(1,"empty error not held");tick();end
    rsp_ready=1;tick();rsp_ready=0;tick();
    if(error_beats!=3 || busy)$fatal(1,"empty error not retired");
    $display("WINDOW_ERROR_BACKPRESSURE_PASS partial=1 no_last=1 stalled=1 error_windows=3 empty_error=1 drained=1 reset=1");$finish;
  end
  initial begin #10000;$fatal(1,"timeout");end
endmodule
