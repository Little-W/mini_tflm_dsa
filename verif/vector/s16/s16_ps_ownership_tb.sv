`timescale 1ns/1ps
module s16_ps_ownership_tb;
  logic clk=0,rst_n=0,cfg=0,owner=1,flush=0,start=0;
  logic [1023:0] snapshot;
  logic [4:0] count=9;
  wire ready,ps_write,ps_read,store_idle,store_ps_idle,store_fault,store_valid,qvalid,busy,fault;
  wire [11:0] ps_waddr,ps_raddr;
  wire [511:0] ps_wdata,store_data;
  wire [3:0] mem_re,mem_we,qchannel;
  wire signed [63:0] qacc;
  wire [11:0] mem_ra[4],mem_wa[4];
  wire [127:0] mem_wdata[4],ia_data[2];
  logic [127:0] mem_rdata[4],memory[4][2];
  logic pending=0,delayed_valid=0,drain_ready=0,weight_active=0,previous_ps_write=0,previous_ps_read=0;
  logic [511:0] pending_data,delayed_data;
  integer delay_count=0,observed=0,expected_base=0,cycles=0;
  always #5 clk=~clk;
  assign ia_data[0]=0;assign ia_data[1]=0;
  s16_snapshot_store dut (.clk(clk),.rst_n(rst_n),.i_enable(owner),.i_flush(flush),.i_storage_error(store_fault),
    .i_snapshot_valid(start),.o_snapshot_ready(ready),.i_snapshot_count(count),.i_snapshot_data(snapshot),
    .o_ps_write_en(ps_write),.o_ps_write_addr(ps_waddr),.o_ps_write_data(ps_wdata),
    .o_ps_read_en(ps_read),.o_ps_read_addr(ps_raddr),.i_ps_read_valid(delayed_valid),.i_ps_read_data(delayed_data),
    .i_ps_drain_ready(drain_ready),.o_quant_valid(qvalid),.i_quant_ready(1'b1),.o_quant_channel(qchannel),
    .o_quant_acc(qacc),.o_busy(busy),.o_fault(fault));
  vector_shared_store #(.p_bank_bytes(8192),.p_total_bytes(57344),.p_addr_width(12),.p_bank_count_width(3)) store (
    .clk(clk),.rst_n(rst_n),.i_cfg_valid(cfg),.i_cfg_ia_banks(3'd1),.i_enable(1'b1),.i_flush(1'b0),.o_idle(store_idle),.o_ps_idle(store_ps_idle),.o_error(store_fault),
    .i_weight_read_en(weight_active),.i_weight_read_addr(12'd0),.o_weight_read_valid(),.o_weight_read_data(),
    .i_weight_write_en(1'b0),.i_weight_write_addr(12'd0),.i_weight_write_data(128'd0),.i_weight_write_mask(16'd0),
    .i_ps_read_en(ps_read),.i_ps_read_addr(ps_raddr),.o_ps_read_valid(store_valid),.o_ps_read_data(store_data),
    .i_ps_write_en(ps_write),.i_ps_write_addr(ps_waddr),.i_ps_write_data(ps_wdata),
    .o_ia_read_en(),.o_ia_write_en(),.o_ia_read_addr(),.o_ia_write_addr(),.i_ia_read_data(ia_data),
    .o_ia_write_data(),.o_ia_write_mask(),.o_ia_shared_write_data(),.o_ps_read_en(mem_re),.o_ps_write_en(mem_we),
    .o_ps_read_addr(mem_ra),.o_ps_write_addr(mem_wa),.i_ps_read_data(mem_rdata),.o_ps_write_data(mem_wdata));
  // 返回缓冲保留先前请求，模拟共享存储响应被延迟的情况。
  always @(posedge clk) begin
    cycles<=cycles+1;if(cycles>1000)$fatal(1,"PS ownership timeout");
    for(int i=0;i<4;i++) begin
      if(mem_we[i]) memory[i][mem_wa[i][0]]<=mem_wdata[i];
      if(mem_re[i]) mem_rdata[i]<=memory[i][mem_ra[i][0]];
    end
    if(!rst_n) begin pending<=0;delayed_valid<=0;drain_ready<=0;delay_count<=0;end
    else begin
      delayed_valid<=0;
      if(store_valid) begin
        if(pending) $fatal(1,"Overlapping PS reads");
        pending<=1;pending_data<=store_data;delay_count<=4;
      end else if(pending && delay_count>0) delay_count<=delay_count-1;
      else if(pending) begin pending<=0;delayed_valid<=1;delayed_data<=pending_data;end
      drain_ready<=store_ps_idle && !pending && !store_valid && !delayed_valid && !ps_read && !ps_write;
    end
    if(rst_n && previous_ps_write && store_ps_idle)$fatal(1,"PS write omitted from drain status");
    if(rst_n && previous_ps_read && store_ps_idle)$fatal(1,"PS read omitted from drain status");
    previous_ps_write<=ps_write;previous_ps_read<=ps_read;
    if(weight_active && store_idle)$fatal(1,"Whole store unexpectedly idle during weight reads");
    if(qvalid) begin
      if(qchannel!==4'(observed) || qacc!==64'(expected_base+observed)) $fatal(1,"PS result mismatch");
      observed<=observed+1;
    end
    if(store_fault || fault) $fatal(1,"Unexpected PS error");
  end
  task automatic start_snapshot(input integer value);
    wait(ready);@(negedge clk);snapshot='0;for(int i=0;i<16;i++)snapshot[64*i+:64]=64'(value+i);
    start=1;@(negedge clk);start=0;
  endtask
  initial begin
    snapshot=0;repeat(2) @(negedge clk);rst_n=1;@(negedge clk);cfg=1;@(negedge clk);cfg=0;weight_active=1;
    expected_base=100;start_snapshot(100);wait(ps_read);@(posedge clk);@(negedge clk);owner=0;
    repeat(2) @(negedge clk);owner=1;wait(observed==9);@(negedge clk);observed=0;
    start_snapshot(200);wait(ps_read);@(posedge clk);@(negedge clk);flush=1;
    repeat(2) @(negedge clk);flush=0;
    if(pending && ready) $fatal(1,"Ready before old PS response drained");
    expected_base=300;start_snapshot(300);wait(observed==9);@(negedge clk);
    $display("S16_PS_OWNERSHIP_PASS channels=9 pause=1 flush=1 delayed=1 continuous_weight=1");$finish;
  end
endmodule
