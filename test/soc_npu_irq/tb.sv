`timescale 1ns/1ps
module tb;
  logic clk=0, rst_n=0;
  wire npu_busy,npu_irq,uart_tx,soc_finish,cpu_trap;
  wire [31:0] soc_status;
  integer cycles=0, starts=0, dones=0, rises=0;
  integer expected_jobs=3;
  logic old_irq=0;
  always #5 clk=~clk;
  soc_top #(.SIZE(16),.IA_CACHE_BLOCKS(4),.PS_FRAME_COUNT(16),
    .SHARED_BANK_BYTES(8192),.SHARED_BANK_COUNT(7),.VECTOR_PE_COUNT(8),
    .CPU_MEM_DP(131072),.CPU_MEM_PATH("cpu.mem"),.CPU_MEM_INIT_EN(1)) dut
    (.clk,.rst_n,.mem_reload_req(1'b0),.npu_busy,.npu_irq,.uart_tx,.uart_rx(1'b1),.soc_finish,.soc_status,.cpu_trap);
  initial begin void'($value$plusargs("EXPECTED_JOBS=%d", expected_jobs)); repeat(8) @(negedge clk); rst_n=1; end
  always @(posedge clk) if (rst_n) begin
    cycles++;
    if (dut.u_npu_axil_top.npu_core_calc_start && dut.u_npu_axil_top.npu_sa_ready) starts++;
    if (dut.u_npu_axil_top.npu_done_fire) dones++;
    if (npu_irq && !old_irq) rises++;
    old_irq=npu_irq;
    if (cpu_trap) $fatal(1,"CPU trap cycle=%0d pc=%h",cycles,dut.u_picorv32.reg_pc);
    if (cycles>3000000) $fatal(1,"timeout pc=%h starts=%0d dones=%0d",dut.u_picorv32.reg_pc,starts,dones);
    if (soc_finish) begin
      $display("RESULT status=%h starts=%0d dones=%0d rises=%0d cycles=%0d",soc_status,starts,dones,rises,cycles);
      assert(soc_status==0 && starts==expected_jobs && dones==expected_jobs && rises==expected_jobs && !npu_irq && !npu_busy)
        else $fatal(1,"IRQ test failed");
      $finish;
    end
  end
endmodule
