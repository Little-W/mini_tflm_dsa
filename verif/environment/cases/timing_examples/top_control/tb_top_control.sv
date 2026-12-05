`timescale 1ns/1ps
module tb_top_control;
  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;
  logic [15:0] s_axil_awaddr = 0, s_axil_araddr = 0;
  logic [31:0] s_axil_wdata = 0;
  logic [3:0] s_axil_wstrb = 4'hf;
  logic s_axil_awvalid = 0, s_axil_wvalid = 0, s_axil_bready = 0;
  logic s_axil_arvalid = 0, s_axil_rready = 0;
  logic npu_sa_ready = 1, npu_done_valid = 0;
  logic [1:0] npu_err_code = 0;
  wire s_axil_awready, s_axil_wready, s_axil_bvalid, s_axil_arready, s_axil_rvalid;
  wire [1:0] s_axil_bresp, s_axil_rresp;
  wire [31:0] s_axil_rdata, status_bits, lhs_base;
  wire npu_done_ready, npu_busy, calc_start, irq;

  npu_axil_reg_if dut (
    .clk, .rst_n,
    .s_axil_awaddr, .s_axil_awprot(3'b0), .s_axil_awvalid, .s_axil_awready,
    .s_axil_wdata, .s_axil_wstrb, .s_axil_wvalid, .s_axil_wready,
    .s_axil_bresp, .s_axil_bvalid, .s_axil_bready,
    .s_axil_araddr, .s_axil_arprot(3'b0), .s_axil_arvalid, .s_axil_arready,
    .s_axil_rdata, .s_axil_rresp, .s_axil_rvalid, .s_axil_rready,
    .npu_sa_ready, .npu_done_valid, .npu_done_ready, .npu_err_code,
    .calc_start, .npu_busy, .irq, .status_bits, .lhs_base,
    .cfg_conv_enable(), .cfg_vector_enable(), .cfg_vector_op(), .cfg_vector_s16(),
    .cfg_vector_length(), .cfg_add_input1_multiplier(), .cfg_add_input1_shift(),
    .cfg_add_input2_multiplier(), .cfg_add_input2_shift(), .cfg_add_left_shift(),
    .cfg_conv(), .cfg_16bits_ia(), .cfg_16x8(), .cfg_dataflow_mode(),
    .cfg_lhs_tile_packed(), .cfg_rhs_tile_packed(), .use_per_channel(),
    .cfg_ia_reuse_num(), .cfg_w_reuse_num(), .cfg_row_groups(), .cfg_row_tail_tiles(),
    .cfg_col_groups(), .cfg_col_tail_tiles(), .cfg_ps_control(), .cfg_shared_ia_banks(),
    .rhs_base(), .dst_base(), .bias_base(), .lhs_zp(), .rhs_zp(), .dst_zp(),
    .q_mult_pt(), .q_shift_pt(), .k(), .n(), .m(), .lhs_row_stride_b(),
    .rhs_col_stride_b(), .dst_row_stride_b(), .act_min(), .act_max()
  );

  integer trace_file;
  string scenario;
  integer edge_id;
  task automatic record(input string phase);
    $fdisplay(trace_file,"%s,%0d,%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%08x,%04x,%08x",
      scenario,edge_id,phase,s_axil_awvalid,s_axil_awready,s_axil_wvalid,s_axil_wready,
      s_axil_bvalid,s_axil_bready,s_axil_bresp,dut.awvalid_q,dut.wvalid_q,dut.write_commit,
      npu_sa_ready,npu_done_valid,npu_done_ready,npu_err_code,calc_start,npu_busy,dut.done_sticky,
      irq,status_bits,s_axil_awaddr,s_axil_wdata);
  endtask
  task automatic cycle;
    @(posedge clk);
    record("before");
    #1;
    record("after");
    edge_id++;
  endtask
  task automatic inputs_idle;
    s_axil_awvalid=0; s_axil_wvalid=0; s_axil_bready=0;
    s_axil_awaddr=0; s_axil_wdata=0; s_axil_wstrb=4'hf;
    npu_sa_ready=1; npu_done_valid=0; npu_err_code=0;
  endtask
  task automatic reset_case(input string name);
    @(negedge clk); rst_n=0; inputs_idle();
    repeat (2) @(negedge clk);
    rst_n=1; scenario=name; edge_id=1;
  endtask
  task automatic check(input bit condition, input string message);
    if (!condition) $fatal(1,"%s edge %0d: %s",scenario,edge_id-1,message);
  endtask

  initial begin
    trace_file=$fopen("trace.csv","w");
    if (trace_file == 0) $fatal(1,"cannot open trace.csv");
    $fdisplay(trace_file,"scenario,edge,phase,s_axil_awvalid,s_axil_awready,s_axil_wvalid,s_axil_wready,s_axil_bvalid,s_axil_bready,s_axil_bresp,awvalid_q,wvalid_q,write_commit,npu_sa_ready,npu_done_valid,npu_done_ready,npu_err_code,calc_start,npu_busy,done_sticky,irq,status_bits,s_axil_awaddr,s_axil_wdata");

    reset_case("split_write");
    s_axil_awaddr=16'h0010; s_axil_awvalid=1; cycle(); check(dut.awvalid_q && !dut.wvalid_q,"address capture");
    @(negedge clk); s_axil_awvalid=0; cycle(); check(dut.awvalid_q && !s_axil_bvalid,"address waiting");
    @(negedge clk); s_axil_wvalid=1; s_axil_wdata=32'h12345678; cycle(); check(dut.wvalid_q && !s_axil_bvalid,"data capture");
    @(negedge clk); s_axil_wvalid=0; cycle(); check(s_axil_bvalid && lhs_base==32'h12345678 && s_axil_bresp==0,"write execution");
    @(negedge clk); cycle(); check(s_axil_bvalid && !s_axil_awready && !s_axil_wready,"response wait");
    @(negedge clk); s_axil_bready=1; cycle(); check(!s_axil_bvalid && s_axil_awready && s_axil_wready,"response accepted");
    @(negedge clk); s_axil_bready=0; cycle();

    reset_case("start_complete");
    s_axil_awvalid=1; s_axil_wvalid=1; s_axil_wdata=32'h11; cycle();
    @(negedge clk); s_axil_awvalid=0; s_axil_wvalid=0; cycle(); check(calc_start && npu_busy,"start");
    @(negedge clk); s_axil_bready=1; cycle(); check(!calc_start && npu_busy && !irq,"running");
    @(negedge clk); s_axil_bready=0; npu_sa_ready=0; cycle(); check(npu_busy,"active");
    @(negedge clk); npu_done_valid=1; npu_err_code=2; cycle(); check(!npu_busy && dut.done_sticky && irq && status_bits[4:3]==2,"completion");
    @(negedge clk); npu_done_valid=0; npu_sa_ready=1; cycle(); check(dut.done_sticky && irq,"completion held");

    reset_case("complete_clear");
    s_axil_awvalid=1; s_axil_wvalid=1; s_axil_wdata=32'h11; cycle();
    @(negedge clk); s_axil_awvalid=0; s_axil_wvalid=0; cycle(); check(npu_busy,"start");
    @(negedge clk); s_axil_bready=1; cycle();
    @(negedge clk); s_axil_bready=0; s_axil_awaddr=16'h0004; s_axil_wdata=32'h04; s_axil_awvalid=1; s_axil_wvalid=1; cycle();
    @(negedge clk); s_axil_awvalid=0; s_axil_wvalid=0; npu_done_valid=1; npu_err_code=1; cycle();
    check(!npu_busy && dut.done_sticky && irq && status_bits[4:3]==1 && s_axil_bvalid && s_axil_bresp==0,"completion has priority over STATUS clear");
    @(negedge clk); npu_done_valid=0; s_axil_bready=1; cycle(); check(dut.done_sticky && irq,"completion retained");
    @(negedge clk); s_axil_bready=0; cycle();
    $fclose(trace_file);
    $display("TOP_CONTROL_PASS");
    $finish;
  end
endmodule
