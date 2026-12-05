`timescale 1ns/1ps
module tb_s16_bias_integrity;
  parameter int BUS_WIDTH=64;
  localparam int BEATS_PER_BIAS=64/BUS_WIDTH;
  logic clk=0,rst_n=0,start=0,start_ready,present=1,req,dw_start,busy=0,dw_done=0,dw_error=0,raw_valid=0,dma_idle=1;
  logic [31:0] base=32'h1000,rows,rd_base;logic [4:0] active=2;logic [7:0] len;
  logic [BUS_WIDTH-1:0] raw_data=0;
  logic done,error,cancelled;logic signed [63:0] bias[16];
  logic mac_allow=0;
  int cases=0;
  logic [63:0] expected[2];
  always #5 clk=~clk;
  always @(posedge clk) if(!rst_n || start) mac_allow<=0;else if(done && !error && !cancelled)mac_allow<=1;
  s16_bias_dma_bridge #(.p_bus_width(BUS_WIDTH)) dut (
    .clk,.rst_n,.i_flush(1'b0),.i_dma_abort(1'b0),.i_start(start),.o_start_ready(start_ready),
    .i_bias_present(present),.i_base(base),.i_active(active),.o_dw_req(req),.i_dw_granted(1'b1),
    .o_dw_start(dw_start),.o_dw_base(rd_base),.o_dw_rows(rows),.o_dw_burst_len_m1(len),
    .i_dw_busy(busy),.i_dw_done(dw_done),.i_dw_error(dw_error),.i_dw_raw_valid(raw_valid),
    .i_dw_raw_data(raw_data),.i_dma_idle(dma_idle),.o_done(done),.o_error(error),.o_cancelled(cancelled),.o_bias(bias)
  );
  function automatic logic [BUS_WIDTH-1:0] beat(input int n);
    logic [63:0] x;
    x=expected[n/BEATS_PER_BIAS];
    if(BUS_WIDTH==32 && n%BEATS_PER_BIAS==1)x=x>>32;
    return BUS_WIDTH'(x);
  endfunction
  task automatic begin_read(input bit has_bias);
    @(negedge clk);wait(start_ready);present=has_bias;start=1;
    @(posedge clk);@(negedge clk);start=0;
    if(has_bias) begin
      wait(dw_start);if(rd_base!==base || rows!==1 || len!==8'(2*BEATS_PER_BIAS-1))$fatal(1,"read command mismatch");
      @(posedge clk);@(negedge clk);busy=1;dma_idle=0;
    end
  endtask
  task automatic send_beat(input logic [BUS_WIDTH-1:0] data,input bit last,input bit fault);
    @(negedge clk);raw_valid=1;raw_data=data;dw_done=last;dw_error=fault;
    @(posedge clk);@(negedge clk);raw_valid=0;dw_done=0;dw_error=0;
  endtask
  task automatic complete(input bit expect_error,input bit allow_mac);
    @(negedge clk);busy=0;dma_idle=1;
    wait(done);#1;if(error!==expect_error || cancelled)$fatal(1,"completion mismatch");
    @(posedge clk);#1;if(mac_allow!==allow_mac)$fatal(1,"MAC permission mismatch");
    cases++;
  endtask
  initial begin
    expected[0]=64'h8877665544332211;expected[1]=64'h1020304050607080;
    repeat(3)@(posedge clk);@(negedge clk);rst_n=1;
    begin_read(1);for(int i=0;i<2*BEATS_PER_BIAS;i++)send_beat(beat(i),i==2*BEATS_PER_BIAS-1,0);
    complete(0,1);if(bias[0]!==expected[0] || bias[1]!==expected[1])$fatal(1,"little-endian bias mismatch");
    begin_read(0);wait(done);#1;if(error || req || bias[0]!==0 || bias[1]!==0)$fatal(1,"zero bias mismatch");
    @(posedge clk);#1;if(!mac_allow)$fatal(1,"zero bias should allow MAC");cases++;
    begin_read(1);for(int i=0;i<2*BEATS_PER_BIAS-1;i++)send_beat(beat(i),0,0);
    @(negedge clk);dw_done=1;@(posedge clk);@(negedge clk);dw_done=0;complete(1,0);
    begin_read(1);send_beat(beat(0),1,0);send_beat(beat(1),0,0);complete(1,0);
    begin_read(1);for(int i=0;i<2*BEATS_PER_BIAS;i++)send_beat(beat(i),0,0);
    send_beat(beat(2*BEATS_PER_BIAS-1),1,0);complete(1,0);
    begin_read(1);for(int i=0;i<2*BEATS_PER_BIAS;i++)send_beat(beat(i),i==2*BEATS_PER_BIAS-1,i==2*BEATS_PER_BIAS-1);
    complete(1,0);
    // 等数量的数据重复无法仅凭无标签数据流识别，核对当前接口的实际能力。
    begin_read(1);for(int i=0;i<2*BEATS_PER_BIAS;i++)send_beat(beat(i==2*BEATS_PER_BIAS-1 ? 0 : i),i==2*BEATS_PER_BIAS-1,0);
    complete(0,1);if(bias[1]===expected[1])$fatal(1,"duplicate stimulus did not alter bias");
    if(cases!=7)$fatal(1,"bias case count mismatch");
    $display("BIAS_INTEGRITY_PASS bus=%0d cases=%0d",BUS_WIDTH,cases);$finish;
  end
  initial begin #1000000;$fatal(1,"bias integrity timeout");end
endmodule
