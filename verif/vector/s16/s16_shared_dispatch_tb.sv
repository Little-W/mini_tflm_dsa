`timescale 1ns/1ps
module s16_shared_dispatch_tb;
  logic clk=0,rst_n=0,flush=0,start=0,inject_error=0;
  logic [1023:0] snapshot;
  wire ready,wr,rd,qreq,qready,qrsp,qack,qerr,qflush,qidle,valid,busy,fault,range_fault,storage_fault;
  wire [11:0] wa,ra;wire [511:0] wd;logic [511:0] memory[2],rdata;logic rvalid=0;
  wire [3:0] param_index;wire [4:0] reqtag,rsptag,result_tag;
  wire signed [63:0] reqacc;wire signed [31:0] reqmult;wire signed [6:0] reqshift;
  wire signed [15:0] reqmin,reqmax,rspdata,result;
  logic pending=0,response_valid=0,response_error=0;logic [4:0] response_tag;logic signed [15:0] response_data;
  int wait_cycles=0,cycle=0,outputs=0;
  wire result_ready=(cycle%5)!=0;
  always #5 clk=~clk;
  assign qready=!pending && !response_valid && !qflush;
  assign qidle=!pending && !response_valid;
  assign qrsp=response_valid && !qflush;
  assign qerr=response_error;assign rsptag=response_tag;assign rspdata=response_data;
  s16_shared_nmsis_param_path #(.p_addr_width(12)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(1'b1),.i_flush(flush),.i_storage_error(1'b0),
    .i_snapshot_valid(start),.o_snapshot_ready(ready),.i_snapshot_slot(1'b0),.i_snapshot_count(5'd9),.i_snapshot_data(snapshot),
    .o_param_index(param_index),.i_param_multiplier(32'sd1000+$signed({28'd0,param_index})),.i_param_shift(-7'sd3),
    .i_activation_min(-16'sd32768),.i_activation_max(16'sd32767),
    .o_ps_write_en(wr),.o_ps_write_addr(wa),.o_ps_write_data(wd),.o_ps_read_en(rd),.o_ps_read_addr(ra),
    .i_ps_read_valid(rvalid),.i_ps_drain_ready(1'b1),.i_ps_read_data(rdata),
    .o_quant_req_valid(qreq),.i_quant_req_ready(qready),.o_quant_req_tag(reqtag),.o_quant_req_acc(reqacc),
    .o_quant_req_multiplier(reqmult),.o_quant_req_shift(reqshift),.o_quant_req_min(reqmin),.o_quant_req_max(reqmax),
    .i_quant_rsp_valid(qrsp),.o_quant_rsp_ready(qack),.i_quant_rsp_tag(rsptag),.i_quant_rsp_data(rspdata),
    .i_quant_rsp_error(qerr),.o_quant_flush(qflush),.i_quant_idle(qidle),
    .o_result_valid(valid),.i_result_ready(result_ready),.o_result_tag(result_tag),.o_result(result),
    .o_busy(busy),.o_fault(fault),.o_range_fault(range_fault),.o_storage_fault(storage_fault));
  always @(posedge clk) begin
    cycle<=cycle+1;if(cycle>2000)$fatal(1,"Dispatcher timeout");
    rvalid<=rd;if(rd)rdata<=memory[ra[0]];if(wr)memory[wa[0]]<=wd;
    if(!rst_n || qflush)begin pending<=0;response_valid<=0;wait_cycles<=0;end
    else begin
      if(qreq && qready) begin
        if(reqmult!==32'sd1000+$signed({28'd0,reqtag[3:0]}) || reqshift!==-7'sd3 || reqmin!==-16'sd32768 || reqmax!==16'sd32767)
          $fatal(1,"Request metadata mismatch");
        pending<=1;wait_cycles<=2;response_tag<=reqtag;response_data<=reqacc[15:0];response_error<=inject_error && reqtag[3:0]==3;
      end
      if(pending && wait_cycles>0)wait_cycles<=wait_cycles-1;
      else if(pending)begin pending<=0;response_valid<=1;end
      if(qrsp && qack)response_valid<=0;
    end
    if(valid && result_ready)begin
      if(result_tag!==5'(outputs) || result!==16'(100+outputs))$fatal(1,"Result ordering mismatch");
      outputs<=outputs+1;
    end
    if(qrsp && qerr && !qready && !qreq)$fatal(1,"Blocked request disappeared before flush");
  end
  task automatic issue;
    wait(ready);@(negedge clk);start=1;@(negedge clk);start=0;
  endtask
  initial begin
    snapshot=0;for(int i=0;i<16;i++)snapshot[64*i+:64]=64'(100+i);
    repeat(2) @(negedge clk);rst_n=1;issue();wait(outputs==9);wait(!busy);
    inject_error=1;outputs=0;issue();wait(range_fault);@(negedge clk);flush=1;
    repeat(3) @(negedge clk);if(!qidle)$fatal(1,"Shared quantization failed to drain");flush=0;
    @(negedge clk);if(fault || storage_fault)$fatal(1,"Fault did not clear");
    $display("S16_SHARED_DISPATCH_PASS channels=9 backpressure=1 range_error=1 flush=1");$finish;
  end
endmodule
