`timescale 1ns/1ps
module bridge_history_four_state_tb;
  logic clk=0,rst_n=0,start=0,flush=0,abort=0,grant=0,data_valid=0,write_ready=0,write_busy=0,write_done=0,write_error=0,dma_idle=0;
  logic signed [15:0] input_data=16'sd321;
  wire start_ready,data_ready,req,wr_start,valid,done,error,cancelled;
  wire [63:0] data;wire [7:0] mask;
  int known_cases=0;
`ifdef FOUR_STATE_TEST
  int unknown_cases=0;
`endif
  always #5 clk=~clk;
  s16_output_dma_bridge #(.p_bus_width(64),.p_channels(16)) dut (
    .clk,.rst_n,.i_flush(flush),.i_dma_abort(abort),.i_start(start),.o_start_ready(start_ready),
    .i_base(32'h1000),.i_count(5'd1),.i_data_valid(data_valid),.o_data_ready(data_ready),
    .i_channel(5'd0),.i_data(input_data),.o_dw_wr_req(req),.i_dw_wr_granted(grant),.o_dw_wr_start(wr_start),
    .o_dw_wr_base(),.o_dw_wr_rows(),.o_dw_wr_burst_len_m1(),.o_dw_src_wdata(data),.o_dw_src_wmask(mask),
    .o_dw_src_wvalid(valid),.i_dw_src_wready(write_ready),.i_dw_wr_busy(write_busy),.i_dw_wr_done(write_done),
    .i_dw_wr_error(write_error),.i_dma_idle(dma_idle),.o_done(done),.o_error(error),.o_cancelled(cancelled));
  task automatic tick; @(posedge clk);#1;@(negedge clk); endtask
  task automatic reset_case;
    rst_n=0;start=0;flush=0;abort=0;grant=0;data_valid=0;write_ready=0;write_busy=0;write_done=0;write_error=0;dma_idle=0;input_data=321;
    repeat(2)tick();rst_n=1;tick();
    if(start_ready!==1'b1 || done!==1'b0 || dut.fast_known_q!==1'b0)$fatal(1,"reset failed");
  endtask
  task automatic begin_write;
    start=1;tick();start=0;
    if(req!==1'b1)$fatal(1,"request missing");grant=1;write_busy=1;tick();grant=0;
    if(data_ready!==1'b1)$fatal(1,"input not ready");
  endtask
  task automatic send_data;
    data_valid=1;tick();data_valid=0;
    for(int n=0;n<20 && !valid;n++)tick();
    if(valid!==1'b1)$fatal(1,"write data missing");
  endtask
  task automatic acknowledge_data;
    write_ready=1;tick();write_ready=0;
  endtask
  task automatic successful_response;
    write_done=1;tick();write_done=0;write_busy=0;
  endtask
  task automatic fallback(input string label);
    repeat(3)begin if(done!==1'b0)$fatal(1,"%s completed or became unknown without global idle",label);tick();end
    dma_idle=1;tick();if(done!==1'b1)$fatal(1,"%s failed to drain",label);dma_idle=0;
  endtask
  initial begin
    reset_case();begin_write();send_data();acknowledge_data();successful_response();tick();
    if(done!==1'b1 || error!==1'b0 || cancelled!==1'b0)$fatal(1,"known fast completion failed");known_cases++;
    reset_case();begin_write();send_data();acknowledge_data();write_done=1;flush=1;tick();write_done=0;flush=0;write_busy=0;
    fallback("same-cycle flush");if(cancelled!==1'b1)$fatal(1,"flush not reported");known_cases++;
    reset_case();begin_write();send_data();acknowledge_data();write_done=1;abort=1;tick();write_done=0;abort=0;write_busy=0;
    fallback("same-cycle abort");if(cancelled!==1'b1)$fatal(1,"abort not reported");known_cases++;
`ifdef FOUR_STATE_TEST
    for(int kind=0;kind<2;kind++)begin
      reset_case();begin_write();send_data();acknowledge_data();write_error=kind==0 ? 1'bx : 1'bz;
      successful_response();write_error=0;
      if(dut.fast_known_q!==1'b0)$fatal(1,"unknown write error history not recorded");
      fallback("unknown write error");unknown_cases++;
    end
    for(int kind=0;kind<2;kind++)begin
      reset_case();begin_write();input_data=kind==0 ? 16'h00xx : 16'h00zz;send_data();input_data=321;acknowledge_data();successful_response();
      if(dut.fast_known_q!==1'b0)$fatal(1,"unknown valid byte history not recorded");
      fallback("unknown valid data");unknown_cases++;
    end
    for(int kind=0;kind<2;kind++)begin
      reset_case();begin_write();send_data();
      if(kind==0)force dut.o_dw_src_wmask=8'b0000000x;else force dut.o_dw_src_wmask=8'b0000000z;
      acknowledge_data();release dut.o_dw_src_wmask;successful_response();
      if(dut.fast_known_q!==1'b0)$fatal(1,"unknown mask history not recorded");
      fallback("unknown mask");unknown_cases++;
    end
    for(int kind=0;kind<2;kind++)begin
      reset_case();begin_write();send_data();acknowledge_data();
      if(kind==0)force dut.sent_beats=8'b0000000x;else force dut.sent_beats=8'b0000000z;
      successful_response();release dut.sent_beats;
      if(dut.fast_known_q!==1'b0)$fatal(1,"unknown beat history not recorded");
      fallback("unknown beat count");unknown_cases++;
    end
    reset_case();begin_write();send_data();flush=1'bx;tick();flush=0;
    if(dut.fast_known_q!==1'b0)$fatal(1,"unknown control history not recorded");
    acknowledge_data();successful_response();fallback("unknown control");
    reset_case();if(dut.fast_known_q!==1'b0)$fatal(1,"reset retained history");unknown_cases++;
    $display("BRIDGE_HISTORY_FOUR_STATE_PASS known=%0d unknown=%0d",known_cases,unknown_cases);
`else
    $display("BRIDGE_HISTORY_TWO_STATE_PASS known=%0d",known_cases);
`endif
    $finish;
  end
  initial begin #100000;$fatal(1,"timeout");end
endmodule
