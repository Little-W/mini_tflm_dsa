`timescale 1ns/1ps
module fifo_compare_case #(parameter integer BANKS=16, BUS_WIDTH=64, ID=0)
    (input wire clk, output reg done=0);
  reg rst_n=0, start_permitted=0, in_valid=0, in_tile_done=0;
  reg [127:0] in_vec_s8=0;
  reg transpose_mode=0, coalesce_enable=1, coalesce_group_start=1;
  reg [31:0] coalesce_rows=1, coalesce_cols=1, reserve_banks=1, threshold=0;
  reg [3:0] valid_col=0, valid_row=0;
  reg output_ready=0;
  wire ref_req, ref_valid, ref_switch, ref_full;
  wire new_req, new_valid, new_switch, new_full;
  wire [BUS_WIDTH/8-1:0] ref_mask, new_mask;
  wire [BUS_WIDTH-1:0] ref_data, new_data;
  integer simultaneous=0, stalls=0, checked=0, unknown_checks=0;

  vec_s8_to_fifo_reference #(.VLEN(16),.BANKS(BANKS),.BUS_WIDTH(BUS_WIDTH),
      .p_cyclic_storage(1),.p_precomputed_watermark(1)) ref_fifo (
    .clk(clk),.rst_n(rst_n),.start_permitted(start_permitted),.in_valid(in_valid),
    .in_tile_done(in_tile_done),.in_vec_s8(in_vec_s8),.oa_fifo_req(ref_req),
    .transpose_mode(transpose_mode),.coalesce_enable(coalesce_enable),
    .coalesce_group_start(coalesce_group_start),.coalesce_rows(coalesce_rows),
    .coalesce_cols(coalesce_cols),.reserve_banks(reserve_banks),.i_ready_bank_threshold(threshold),
    .vec_valid_num_col(valid_col),.vec_valid_num_row(valid_row),.output_valid(ref_valid),
    .output_ready(output_ready),.output_row_switch(ref_switch),.output_mask(ref_mask),
    .output_data(ref_data),.fifo_full_flag(ref_full));
  vec_s8_to_fifo_full #(.VLEN(16),.BANKS(BANKS),.BUS_WIDTH(BUS_WIDTH),
      .p_cyclic_storage(1),.p_precomputed_watermark(1)) new_fifo (
    .clk(clk),.rst_n(rst_n),.start_permitted(start_permitted),.in_valid(in_valid),
    .in_tile_done(in_tile_done),.in_vec_s8(in_vec_s8),.oa_fifo_req(new_req),
    .transpose_mode(transpose_mode),.coalesce_enable(coalesce_enable),
    .coalesce_group_start(coalesce_group_start),.coalesce_rows(coalesce_rows),
    .coalesce_cols(coalesce_cols),.reserve_banks(reserve_banks),.i_ready_bank_threshold(threshold),
    .vec_valid_num_col(valid_col),.vec_valid_num_row(valid_row),.output_valid(new_valid),
    .output_ready(output_ready),.output_row_switch(new_switch),.output_mask(new_mask),
    .output_data(new_data),.fifo_full_flag(new_full));

  task compare;
    begin
      if ({ref_req,ref_valid,ref_switch,ref_mask,ref_data,ref_full} !==
          {new_req,new_valid,new_switch,new_mask,new_data,new_full} ||
          ref_fifo.ready_bank_count_q !== new_fifo.ready_bank_count_q ||
          ref_fifo.co_count_after !== new_fifo.co_count_after ||
          ref_fifo.bank_ready !== new_fifo.bank_ready)
        $fatal(1,"FIFO mismatch banks=%0d bus=%0d step=%0d",BANKS,BUS_WIDTH,checked);
      checked=checked+1;
    end
  endtask

  initial begin
    repeat (3) @(negedge clk);
    rst_n=1; start_permitted=1; threshold=BANKS-1;
    for (integer i=0;i<5000;i=i+1) begin
      @(negedge clk);
      output_ready=($urandom_range(0,3)!=0);
      #1;
      in_valid=($urandom_range(0,3)!=0) && !ref_fifo.write_bank_blocked &&
          (int'(ref_fifo.ready_bank_count_q) < BANKS-1 || ref_fifo.co_finish);
      in_tile_done=in_valid;
      in_vec_s8={$urandom,$urandom,$urandom,$urandom};
      #1; compare();
      if (ref_valid && !output_ready) stalls=stalls+1;
      if (ref_fifo.co_finish && ref_fifo.finish_write_bank && !ref_fifo.write_bank_blocked)
        simultaneous=simultaneous+1;
    end
    if (simultaneous==0 || stalls==0) $fatal(1,"coverage missing banks=%0d bus=%0d same=%0d stalls=%0d",BANKS,BUS_WIDTH,simultaneous,stalls);
    in_valid=0; in_tile_done=0; start_permitted=0; output_ready=0;
    for (integer row=0;row<32;row=row+1) begin
      for (integer col=0;col<32;col=col+1) begin
        coalesce_rows=row; coalesce_cols=col; #1; compare();
      end
    end
`ifndef SYNTHESIS
    // Test unknown row/column and write events independently after reset.
    for (integer j=0;j<8;j=j+1) begin
      @(negedge clk); rst_n=0; in_valid=0; in_tile_done=0; coalesce_rows=1; coalesce_cols=1;
      repeat (2) @(negedge clk);
      rst_n=1;
      case (j)
        0: coalesce_rows=32'bx;
        1: coalesce_rows=32'bz;
        2: coalesce_cols=32'bx;
        3: coalesce_cols=32'bz;
        4: begin in_valid=1'bx; in_tile_done=1; end
        5: begin in_valid=1'bz; in_tile_done=1; end
        6: begin in_valid=1; in_tile_done=1'bx; end
        7: begin in_valid=1; in_tile_done=1'bz; end
      endcase
      #1; compare(); unknown_checks=unknown_checks+1;
      @(negedge clk); #1; compare();
    end
    if (unknown_checks!=8) $fatal(1,"unknown coverage missing");
`endif
    $display("FIFO_COMPARE_PASS banks=%0d bus=%0d steps=%0d simultaneous=%0d stalls=%0d unknown=%0d",BANKS,BUS_WIDTH,checked,simultaneous,stalls,unknown_checks);
    done=1;
  end
endmodule

module tb_compare;
  reg clk=0;
  wire [7:0] done;
  always #5 clk=~clk;
  fifo_compare_case #(.BANKS(2), .BUS_WIDTH(32),.ID(0)) a(clk,done[0]);
  fifo_compare_case #(.BANKS(2), .BUS_WIDTH(64),.ID(1)) b(clk,done[1]);
  fifo_compare_case #(.BANKS(8), .BUS_WIDTH(32),.ID(2)) c(clk,done[2]);
  fifo_compare_case #(.BANKS(8), .BUS_WIDTH(64),.ID(3)) d(clk,done[3]);
  fifo_compare_case #(.BANKS(16),.BUS_WIDTH(32),.ID(4)) e(clk,done[4]);
  fifo_compare_case #(.BANKS(16),.BUS_WIDTH(64),.ID(5)) f(clk,done[5]);
  fifo_compare_case #(.BANKS(32),.BUS_WIDTH(32),.ID(6)) g(clk,done[6]);
  fifo_compare_case #(.BANKS(32),.BUS_WIDTH(64),.ID(7)) h(clk,done[7]);
  initial begin wait (&done); $display("ALL_FIFO_COMPARE_PASS"); $finish; end
  initial begin #200000; $fatal(1,"comparison timeout"); end
endmodule
