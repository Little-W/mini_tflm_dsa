`timescale 1ns/1ps
module shared_product_tb;
  logic clk=0, rst_n=0, flush=0, initialize=0, issue=0, s16=0;
  logic snapshot_request=0, snapshot_ready=0, en=0;
  logic [4:0] base=0;
  logic [7:0] mask=0;
  logic [2:0] op=0;
  logic [1023:0] bias='0, ref_snapshot, new_snapshot;
  logic [127:0] activation;
  logic [63:0] weight;
  logic signed [15:0] a[8], b[8];
  logic signed [31:0] acc[8], ref_result[8], new_result[8];
  logic signed [23:0] product[8];
  logic ref_ready, new_ready, ref_valid, new_valid, ref_pending, new_pending;
  logic ref_overflow, new_overflow;
  logic s8_seen=0;
  int cycles=0;

  always #5 clk=~clk;
  for (genvar lane=0; lane<8; lane++) begin : g_lane
    assign activation[16*lane+:16]=a[lane];
    assign weight[8*lane+:8]=b[lane][7:0];
    vector_pe #(.ENABLE_EXTENDED_MULTIPLY(1'b0)) ref_pe (
      .clk(clk),.i_en(en),.i_op(op),.i_a(a[lane]),.i_b(b[lane]),
      .i_acc(acc[lane]),.o_result(ref_result[lane]));
    shared_product_lane dut_pe (
      .clk(clk),.i_en(en),.i_s16(s16),.i_op(op),.i_a(a[lane]),.i_b(b[lane]),
      .i_acc(acc[lane]),.o_result(new_result[lane]),.o_s16_product(product[lane]));
  end
  s16_dw_vector_accum_grouped reference_accum (
    .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_initialize(initialize),.i_bias(bias),
    .i_issue_valid(issue),.o_issue_ready(ref_ready),.i_issue_base(base),.i_issue_mask(mask),
    .i_activation(activation),.i_weight(weight),.i_snapshot_request(snapshot_request),
    .o_snapshot_valid(ref_valid),.i_snapshot_ready(snapshot_ready),.o_snapshot_data(ref_snapshot),
    .o_pending(ref_pending),.o_snapshot_overflow(ref_overflow));
  shared_product_accum dut_accum (
    .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_initialize(initialize),.i_bias(bias),
    .i_issue_valid(issue),.o_issue_ready(new_ready),.i_issue_base(base),.i_issue_mask(mask),
    .i_product(product),.i_snapshot_request(snapshot_request),
    .o_snapshot_valid(new_valid),.i_snapshot_ready(snapshot_ready),.o_snapshot_data(new_snapshot),
    .o_pending(new_pending),.o_snapshot_overflow(new_overflow));

  task automatic check;
    #1;
    if ({ref_ready,ref_valid,ref_pending,ref_overflow} !==
        {new_ready,new_valid,new_pending,new_overflow}) $fatal(1,"control mismatch cycle %0d",cycles);
    if (rst_n && !flush && ref_snapshot !== new_snapshot) $fatal(1,"snapshot mismatch cycle %0d",cycles);
    if (!s16 && s8_seen) begin
      for (int k=0;k<8;k++)
        if (ref_result[k] !== new_result[k]) $fatal(1,"PE mismatch cycle %0d lane %0d",cycles,k);
    end
  endtask

  task automatic tick;
    check(); @(posedge clk); #1; cycles++; if (!s16 && en) s8_seen=1; check(); @(negedge clk);
  endtask

  task automatic operands(input int n);
    for (int k=0;k<8;k++) begin
      a[k]=16'((n*7919+k*1327)^32'h8000);
      b[k]=16'((n*313+k*101)^32'hff80);
      acc[k]=32'((n*16777619)^(k*32'h1738a92));
    end
  endtask

  initial begin
    for (int k=0;k<8;k++) begin a[k]=0; b[k]=0; acc[k]=0; end
    @(negedge clk); rst_n=1; initialize=1; tick(); initialize=0;
    s16=1; en=1; issue=1; mask=8'hff;
    for (int n=0;n<32;n++) begin base=0; operands(n); tick(); end
    for (int n=0;n<64;n++) begin base=5'((n%2)*8); mask=8'(n*37); operands(n+32); tick(); end
    issue=0; snapshot_request=1; snapshot_ready=0; tick(); tick(); tick();
    snapshot_ready=1; tick(); snapshot_request=0; snapshot_ready=0;
    bias[63:0]=64'h7fff_ffff_ffff_ffff; initialize=1; tick(); initialize=0;
    base=0; mask=1; issue=1; a[0]=1; b[0]=1; tick();
    issue=0; snapshot_request=1; #1;
    if (!ref_overflow || !new_overflow) $fatal(1,"overflow not detected");
    tick(); snapshot_request=0; flush=1; tick(); flush=0;
    bias='0; initialize=1; tick(); initialize=0;
    s16=0; issue=0; en=1;
    for (int n=0;n<160;n++) begin
      op=3'(n%8); en=(n%5!=0); operands(n+100); tick();
    end
    // Task changes occur while no result is being committed.
    en=1; op=0; operands(501); tick();
    en=0; s16=1; issue=0; operands(502); #1;
    if (ref_result[0] === new_result[0]) $fatal(1,"expected distinct S16 internal PE result");
    tick();
    issue=1; en=1; mask=8'hff; base=0; operands(503); tick();
    issue=1; snapshot_request=1; snapshot_ready=0; tick();
    snapshot_ready=1; tick(); snapshot_request=0; snapshot_ready=0;
    base=5'd4; tick(); if (ref_pending) $fatal(1,"illegal base accepted");
    base=0; operands(506); tick(); if (!ref_pending) $fatal(1,"valid issue not accepted");
    flush=1; tick(); if (ref_pending) $fatal(1,"flush did not clear pending");
    issue=0; flush=0; s16=0; en=0; tick();
    en=1; op=0; operands(504); tick();
    en=0; operands(505); tick();
    $display("PASS shared product cycle comparison: %0d cycles",cycles);
    $finish;
  end
endmodule
