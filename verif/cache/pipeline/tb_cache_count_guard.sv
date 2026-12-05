`timescale 1ns/1ps
module tb_cache_count_guard;
  tb_cache_pipeline #(.DEMAND_DEPTH(1)) env();
  int fault;
  initial begin
    if(!$value$plusargs("FAULT=%d",fault) || fault<1 || fault>3)
      $fatal(1,"select a count guard fault");
    wait(env.rst_n && env.dut.g_window.u_window.configured && env.req_ready);
    @(negedge env.clk);#1;
    case(fault)
      1: begin
        force env.dut.g_window.u_window.outstanding_count=1;
        force env.dut.g_window.u_window.accepted_request=1;
        force env.dut.g_window.u_window.consumed_response=0;
      end
      2: begin
        force env.dut.g_window.u_window.request_count=1;
        force env.dut.g_window.u_window.request_push=1;
        force env.dut.g_window.u_window.request_pop=0;
      end
      3: begin
        force env.dut.g_window.u_window.response_count=1;
        force env.dut.g_window.u_window.response_push=1;
        force env.dut.g_window.u_window.response_pop=0;
      end
    endcase
    $display("CACHE_COUNT_FAULT_INJECTED kind=%0d",fault);
    @(posedge env.clk);#1;
    $fatal(1,"the count guard did not detect the injected overflow");
  end
  initial begin #1000000;$fatal(1,"count guard test timeout");end
endmodule
