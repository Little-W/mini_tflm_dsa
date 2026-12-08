`timescale 1ns/1ps
module pool_window_stalls(
  input logic clk,rst_n,
  input logic m_axi_arvalid,m_axi_arready,m_axi_awvalid,m_axi_awready,m_axi_wvalid,m_axi_wready
);
  int unsigned read_address_stalls=0,write_address_stalls=0,write_data_stalls=0;
  always @(posedge clk) if(rst_n) begin
    if(m_axi_arvalid && !m_axi_arready) read_address_stalls++;
    if(m_axi_awvalid && !m_axi_awready) write_address_stalls++;
    if(m_axi_wvalid && !m_axi_wready) write_data_stalls++;
  end
  final begin
    $display("POOL_STALLS ar=%0d aw=%0d w=%0d",read_address_stalls,write_address_stalls,write_data_stalls);
    if(!read_address_stalls || !write_address_stalls || !write_data_stalls)
      $fatal(1,"required bus stalls were not observed");
  end
endmodule
bind vector_engine_dma_top pool_window_stalls u_pool_window_stalls(.*);
