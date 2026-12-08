`timescale 1ns/1ps
module dw_window_boundary_stalls(
  input logic clk,rst_n,
  input logic m_axi_arvalid,m_axi_arready,m_axi_awvalid,m_axi_awready,m_axi_wvalid,m_axi_wready,
  input logic [31:0] m_axi_araddr,
  input logic win_req_valid,win_req_ready,win_rsp_valid,win_rsp_ready,win_rsp_last,win_rsp_error,
  input logic [31:0] win_req_p0,win_req_q0,win_req_cols,win_rsp_col,
  input logic [1:0] win_req_tag,win_rsp_tag,
  input logic [7:0] win_rsp_mask
);
  int unsigned read_stalls=0,write_address_stalls=0,write_data_stalls=0;
  int unsigned trace_count=0;
  bit input_before_page=0,input_after_page=0;
  always @(posedge clk) if(rst_n) begin
    if(m_axi_arvalid && !m_axi_arready) read_stalls++;
    if(m_axi_awvalid && !m_axi_awready) write_address_stalls++;
    if(m_axi_wvalid && !m_axi_wready) write_data_stalls++;
    if(win_req_valid && win_req_ready && trace_count<80) begin
      $display("DW_REQUEST p=%0d q=%0d cols=%0d tag=%0d",win_req_p0,win_req_q0,win_req_cols,win_req_tag);
      trace_count++;
    end
    if(win_rsp_valid && win_rsp_ready && trace_count<80) begin
      $display("DW_RESPONSE tag=%0d col=%0d mask=%h last=%0d error=%0d",win_rsp_tag,win_rsp_col,win_rsp_mask,win_rsp_last,win_rsp_error);
      trace_count++;
    end
    if(m_axi_arvalid && m_axi_arready && m_axi_araddr>=32'hffe && m_axi_araddr<32'h1400) begin
      if(m_axi_araddr<32'h1000)input_before_page=1;
      else input_after_page=1;
    end
  end
  final begin
    $display("DW_WINDOW_COVERAGE ar_stalls=%0d aw_stalls=%0d w_stalls=%0d page_before=%0d page_after=%0d",
      read_stalls,write_address_stalls,write_data_stalls,input_before_page,input_after_page);
    if($test$plusargs("REQUIRE_STALLS") &&
       (read_stalls==0 || write_address_stalls==0 || write_data_stalls==0 || !input_before_page || !input_after_page))
      $fatal(1,"required coverage was not observed");
  end
endmodule
bind vector_engine_dma_top dw_window_boundary_stalls u_dw_window_boundary_stalls(.*);
