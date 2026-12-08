`timescale 1ns/1ps
module kernel_case #(parameter int SIZE=16, DW=8, W=$clog2(SIZE)) (output bit done);
  bit clk=0; always #1 clk=~clk;
  logic rst_n, flush, discard, start, row_valid, row_slot, load_done, done_slot, send_start;
  logic [W-1:0] row_idx;
  logic signed [DW-1:0] row_data [SIZE];
  logic [7:0] ref_flags, opt_flags;
  logic signed [DW-1:0] ref_weight[SIZE], opt_weight[SIZE];
  int commits=0, emissions=0, completions=0, discards=0, flushes=0;
  kernel_loader_buffer #(.SIZE(SIZE), .DATA_WIDTH(DW)) ref_dut (
    .clk(clk),.rst_n(rst_n),.cache_flush(flush),.discard_head(discard),.load_start(start),
    .load_slot_id(ref_flags[0]),.row_valid(row_valid),.row_slot(row_slot),.row_idx(row_idx),.row_data(row_data),
    .load_done(load_done),.done_slot(done_slot),.send_start(send_start),.load_ready(ref_flags[1]),
    .load_commit(ref_flags[2]),.load_commit_slot(ref_flags[3]),.discard_ready(ref_flags[4]),
    .weight_data_valid(ref_flags[5]),.weight_sending_done(ref_flags[6]),.store_weight_req(ref_flags[7]),.weight_out(ref_weight));
  kernel_loader_buffer_candidate #(.SIZE(SIZE), .DATA_WIDTH(DW)) opt_dut (
    .clk(clk),.rst_n(rst_n),.cache_flush(flush),.discard_head(discard),.load_start(start),
    .load_slot_id(opt_flags[0]),.row_valid(row_valid),.row_slot(row_slot),.row_idx(row_idx),.row_data(row_data),
    .load_done(load_done),.done_slot(done_slot),.send_start(send_start),.load_ready(opt_flags[1]),
    .load_commit(opt_flags[2]),.load_commit_slot(opt_flags[3]),.discard_ready(opt_flags[4]),
    .weight_data_valid(opt_flags[5]),.weight_sending_done(opt_flags[6]),.store_weight_req(opt_flags[7]),.weight_out(opt_weight));
  task automatic compare_outputs(input int t);
    if (ref_flags !== opt_flags) $fatal(1,"SIZE=%0d flags mismatch cycle %0d",SIZE,t);
    for(int i=0;i<SIZE;i++) if(ref_weight[i] !== opt_weight[i])
      $fatal(1,"SIZE=%0d weight %0d mismatch cycle %0d",SIZE,i,t);
  endtask
  initial begin
    done=0;rst_n=0;flush=0;discard=0;start=0;row_valid=0;row_slot=0;row_idx=0;
    load_done=0;done_slot=0;send_start=0;
    for(int j=0;j<SIZE;j++) row_data[j]=0;
    repeat(3) @(negedge clk);rst_n=1;
    for(int t=0;t<30000;t++) begin
      @(negedge clk);
      flush=($urandom_range(0,399)==0);
      discard=($urandom_range(0,7)==0);
      start=($urandom_range(0,5)==0);
      row_valid=($urandom_range(0,2)==0);
      row_slot=1'($urandom); row_idx=W'($urandom); load_done=($urandom_range(0,7)==0);
      done_slot=1'($urandom); send_start=($urandom_range(0,2)==0);
      for(int j=0;j<SIZE;j++) row_data[j]=DW'($urandom);
`ifdef FOUR_STATE
      if ((t%997)==0) row_idx='x;
      if ((t%911)==0) row_data[0]='x;
      if ((t%1237)==0) send_start=1'bx;
`endif
      #0.1; compare_outputs(t);
      if (discard && ref_flags[4]) discards++;
      if (flush) flushes++;
      @(posedge clk); #0.1; compare_outputs(t);
      if (ref_flags[2]) commits++;
      if (ref_flags[7]) emissions++;
      if (ref_flags[6]) completions++;
    end
    if (commits==0 || emissions==0 || completions==0 || discards==0 || flushes==0)
      $fatal(1,"SIZE=%0d insufficient exercised activity",SIZE);
    $display("SIZE=%0d commits=%0d emissions=%0d completions=%0d discards=%0d flushes=%0d",SIZE,commits,emissions,completions,discards,flushes);
    done=1;
  end
endmodule
module tb_kernel_full;
  bit a,b,c;
  kernel_case #(.SIZE(16),.DW(16)) u16(a);
  kernel_case #(.SIZE(5)) u5(b);
  kernel_case #(.SIZE(4)) u4(c);
  initial begin wait(a&&b&&c); $display("kernel full comparison passed"); $finish; end
endmodule
