module window_tb;
  logic clk=0; always #5 clk=~clk;
  logic rst_n=0, configure=0, enable=0;
  logic req_valid=0, req_ready;
  logic [31:0] req_p0=0,req_q0=0,req_cols=4;
  logic [1:0] req_tag=0;
  logic rsp_valid,rsp_ready=0,rsp_last,rsp_error,busy;
  logic [1:0] rsp_tag;
  logic [3:0] rsp_col,rsp_mask;
  logic signed [15:0] rsp_data[4];
  logic frontend_valid,frontend_active,frontend_ready=1,frontend_cols_valid;
  logic [31:0] frontend_p0,frontend_q0,frontend_cols;
  logic frontend_rsp_valid=0,frontend_rsp_ready,frontend_rsp_last=1,frontend_error=0;
  logic [3:0] frontend_rsp_col=0,frontend_rsp_mask=4'hf;
  logic signed [15:0] frontend_rsp_data[4];
  integer cycle_index=0;
  bit errors_case;
  conv_window_queue #(.DEPTH(2),.p_frontend_outstanding(1)) dut (.*);

  task automatic sample;
    #1;
    $display("ROW,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%04x,%01x,%0d,%0d",
      cycle_index,req_valid,req_ready,req_tag,frontend_valid,frontend_ready,frontend_active,
      frontend_rsp_valid,frontend_rsp_ready,frontend_error,rsp_valid,rsp_ready,rsp_last,
      rsp_tag,rsp_data[0],rsp_mask,rsp_error,busy);
    @(posedge clk); #1;
    $display("AFTER,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%04x,%01x,%0d,%0d",
      cycle_index,req_valid,req_ready,req_tag,frontend_valid,frontend_ready,frontend_active,
      frontend_rsp_valid,frontend_rsp_ready,frontend_error,rsp_valid,rsp_ready,rsp_last,
      rsp_tag,rsp_data[0],rsp_mask,rsp_error,busy);
    $display("POST,%0d,%0d,%0d,%0d,%0d",cycle_index,dut.count,dut.active_count,rsp_tag,busy);
    cycle_index++; @(negedge clk);
  endtask

  initial begin
    errors_case=$test$plusargs("error");
    foreach(frontend_rsp_data[i]) frontend_rsp_data[i]=16'h1100+16'(i);
    $display("cycle,req_valid,req_ready,req_tag,frontend_valid,frontend_ready,frontend_active,frontend_rsp_valid,frontend_rsp_ready,frontend_error,rsp_valid,rsp_ready,rsp_last,rsp_tag,rsp_data0,rsp_mask,rsp_error,busy");
    @(negedge clk); sample();
    rst_n=1; enable=1; req_valid=1; req_tag=1; req_p0=100; sample();
    if (!req_ready) $fatal(1,"second request unavailable");
    req_tag=2; req_p0=200; sample();
    req_valid=0; sample();
    if (!frontend_active) $fatal(1,"window A was not issued");
    if (errors_case) begin
      frontend_error=1; rsp_ready=0; sample();
      if (!rsp_valid || !rsp_error || rsp_tag!=1 || !rsp_last) $fatal(1,"A error not held");
      rsp_ready=1; sample();
      if (!rsp_valid || !rsp_error || rsp_tag!=2 || !rsp_last) $fatal(1,"B error out of order");
      sample();
      if (busy) $fatal(1,"error responses did not drain");
      frontend_error=0; sample();
    end else begin
      frontend_rsp_valid=1; rsp_ready=0; req_valid=1; req_tag=3; req_p0=300; sample();
      if (!rsp_valid || rsp_tag!=1 || rsp_data[0]!=16'h1100 || rsp_mask!=4'hf || !rsp_last)
        $fatal(1,"A response mismatch");
      if (req_ready) $fatal(1,"full queue accepted C during stall");
      sample();
      if (!rsp_valid || rsp_tag!=1 || rsp_data[0]!=16'h1100 || frontend_rsp_ready)
        $fatal(1,"A response changed while waiting");
      rsp_ready=1; #1; if (!req_ready) $fatal(1,"C unavailable when A retires"); sample();
      req_valid=0;
      if (!frontend_active) $fatal(1,"B was not issued when A retired");
      foreach(frontend_rsp_data[i]) frontend_rsp_data[i]=16'h2200+16'(i);
      #1;
      if (!rsp_valid || rsp_tag!=2 || rsp_data[0]!=16'h2200) $fatal(1,"B response mismatch");
      sample();
      foreach(frontend_rsp_data[i]) frontend_rsp_data[i]=16'h3300+16'(i);
      #1;
      if (!frontend_active || !rsp_valid || rsp_tag!=3 || rsp_data[0]!=16'h3300)
        $fatal(1,"C response mismatch");
      sample();
      frontend_rsp_valid=0; sample();
      if (busy) $fatal(1,"normal responses did not drain");
    end
    $display("PASS"); $finish;
  end
endmodule
