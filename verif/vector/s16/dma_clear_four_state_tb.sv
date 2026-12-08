`timescale 1ns/1ps
module dma_clear_four_state_tb;
  bridge_arbiter_busy_tb #(.S16_COALESCE(1'b1)) testbench();
  initial begin
    force testbench.dma.u_dma.cfg_fire=1'b0;
    force testbench.dma.u_dma.abort=1'b1;
    #0.1;
    if(testbench.dma.u_dma.g_s16_window_merge.u_window_merge.clear!==1'b0)
      $fatal(1,"abort must preserve a partial window");
    force testbench.dma.u_dma.cfg_fire=1'b1;
    #0.1;
    if(testbench.dma.u_dma.g_s16_window_merge.u_window_merge.clear!==1'b1)
      $fatal(1,"configuration must clear the window");
`ifdef FOUR_STATE_TEST
    force testbench.dma.u_dma.cfg_fire=1'b0;
    force testbench.dma.u_dma.abort=1'bx;
    #0.1;
    if(testbench.dma.u_dma.g_s16_window_merge.u_window_merge.clear!==1'b0)
      $fatal(1,"unknown abort changed clear");
    force testbench.dma.u_dma.abort=1'bz;
    #0.1;
    if(testbench.dma.u_dma.g_s16_window_merge.u_window_merge.clear!==1'b0)
      $fatal(1,"high-impedance abort changed clear");
    force testbench.dma.u_dma.cfg_fire=1'bx;
    force testbench.dma.u_dma.abort=1'b1;
    #0.1;
    if(testbench.dma.u_dma.g_s16_window_merge.u_window_merge.clear!==1'bx)
      $fatal(1,"unknown configuration clear was masked");
    $display("DMA_CLEAR_FOUR_STATE_PASS known=2 unknown=3");
`else
    $display("DMA_CLEAR_TWO_STATE_PASS known=2");
`endif
    release testbench.dma.u_dma.cfg_fire;
    release testbench.dma.u_dma.abort;
  end
endmodule
