`timescale 1ns/1ps
module tb_descriptor_fourstate;
  logic clk=0,rst_n=0,configure=0,error=0,accept=0,commit=0,read_fire=0;
  logic read_candidate=0,response_consumed=0,prepared_valid=0,request_write=0,request_pending=0;
  logic [28:0] request_tag,capture_tag=0;
  logic [31:0] incoming_address=0,columns=0;
  logic one_row=0,narrow=0,input_s16=0,fast=0,padding=0,group_fits=0,word_hit=0;
  wire ref_prepared,ref_active,ref_ready,ref_single,ref_cancel;
  wire new_prepared,new_active,new_ready,new_single,new_cancel;
  wire [28:0] ref_tag,new_tag;
  int checks=0;
  always #5 clk=~clk;
  always @(posedge clk) if(request_write) request_tag<=capture_tag;
  conv_descriptor_read_state #(.p_word_shift(3),.p_lanes(8),.p_narrow_lanes(8),.p_enabled(1)) u_ref (
    .i_clk(clk),.i_rst_n(rst_n),.i_configure(configure),.i_error(error),.i_accept(accept),.i_commit(commit),
    .i_read_fire(read_fire),.i_read_candidate(read_candidate),.i_response_consumed(response_consumed),
    .i_prepared_valid(prepared_valid),.i_request_write(request_write),.i_request_pending(request_pending),
    .i_request_tag(request_tag),.i_incoming_address(incoming_address),.i_columns(columns),.i_one_row(one_row),
    .i_narrow(narrow),.i_input_s16(input_s16),.i_fast(fast),.i_padding(padding),.i_group_fits(group_fits),
    .i_word_hit(word_hit),.o_prepared_pending(ref_prepared),.o_active_pending(ref_active),.o_prepared_tag(ref_tag),
    .o_prepared_word_ready(ref_ready),.o_single_word(ref_single),.o_request_cancel(ref_cancel)
  );
  conv_descriptor_read_state_miter #(.p_word_shift(3),.p_lanes(8),.p_narrow_lanes(8),.p_enabled(1)) u_new (
    .i_clk(clk),.i_rst_n(rst_n),.i_configure(configure),.i_error(error),.i_accept(accept),.i_commit(commit),
    .i_read_fire(read_fire),.i_read_candidate(read_candidate),.i_response_consumed(response_consumed),
    .i_prepared_valid(prepared_valid),.i_request_write(request_write),.i_request_pending(request_pending),
    .i_capture_tag(capture_tag),.i_incoming_address(incoming_address),.i_columns(columns),.i_one_row(one_row),
    .i_narrow(narrow),.i_input_s16(input_s16),.i_fast(fast),.i_padding(padding),.i_group_fits(group_fits),
    .i_word_hit(word_hit),.o_prepared_pending(new_prepared),.o_active_pending(new_active),.o_prepared_tag(new_tag),
    .o_prepared_word_ready(new_ready),.o_single_word(new_single),.o_request_cancel(new_cancel)
  );
  task automatic verify;
    #1;
    if ({ref_prepared,ref_active,ref_tag,ref_ready,ref_single,ref_cancel} !==
        {new_prepared,new_active,new_tag,new_ready,new_single,new_cancel})
      $fatal(1,"descriptor mismatch check=%0d",checks);
    checks++;
  endtask
  initial begin
    repeat(2) @(negedge clk);rst_n=1;
    for(int n=0;n<10000;n++) begin
      @(negedge clk);
      rst_n=($urandom_range(0,31)!=0);configure=1'($urandom);error=1'($urandom);
      accept=1'($urandom);commit=1'($urandom);read_fire=1'($urandom);read_candidate=1'($urandom);
      response_consumed=1'($urandom);prepared_valid=1'($urandom);request_write=1'($urandom);
      request_pending=1'($urandom);capture_tag=29'($urandom);incoming_address=$urandom;columns=32'($urandom_range(0,20));
      one_row=1'($urandom);narrow=1'($urandom);input_s16=1'($urandom);fast=1'($urandom);
      padding=1'($urandom);group_fits=1'($urandom);word_hit=1'($urandom);
      if(n%17==0) capture_tag[n%29]=1'bx;
      if(n%23==0) incoming_address[n%32]=1'bz;
      if(n%29==0) request_pending=1'bx;
      if(n%31==0) request_write=1'bx;
      if(n%37==0) accept=1'bx;
      if(n%41==0) prepared_valid=1'bx;
      verify();@(posedge clk);verify();
    end
    for(int mode=0;mode<2;mode++) begin
      @(negedge clk);rst_n=0;configure=0;error=0;accept=0;request_write=0;request_pending=0;
      @(negedge clk);rst_n=1;commit=0;response_consumed=0;incoming_address=32'h1230;columns=1;one_row=1;narrow=0;input_s16=0;
      fast=1;padding=0;group_fits=1;word_hit=0;accept=1;read_fire=1;
      @(negedge clk);accept=0;prepared_valid=1;read_candidate=1;request_write=1;capture_tag=29'h246;
      @(negedge clk);request_write=0;request_pending=1;#1;
      if(ref_cancel !== 1'b1 || new_cancel !== 1'b1)$fatal(1,"missing cancellation before clear");
      verify();if(mode==0)configure=1;else error=1;
      @(negedge clk);#1;
      if(ref_cancel !== 1'b0 || new_cancel !== 1'b0 || ref_prepared !== 1'b0 || new_prepared !== 1'b0)
        $fatal(1,"configuration/error clear failed");
      verify();
    end
    $display("DESCRIPTOR_FOURSTATE_PASS checks=%0d",checks);$finish;
  end
endmodule
