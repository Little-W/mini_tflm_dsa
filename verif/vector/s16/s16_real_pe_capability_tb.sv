`timescale 1ns/1ps
module s16_real_pe_capability_tb #(parameter int TB_PE_COUNT=16);
  logic clk=0,rst_n=0;
  always #5 clk=~clk;
  logic [15:0] awaddr=0,araddr=0;
  logic [31:0] wdata=0,rdata;logic [3:0] wstrb=0;
  logic awvalid=0,wvalid=0,bready=0,arvalid=0,rready=0;
  wire awready,wready,bvalid,arready,rvalid;wire [1:0] bresp,rresp;
  wire irq,npu_busy;
  npu_axil_top #(.SIZE(16),.BUS_WIDTH(64),.VECTOR_PE_COUNT(TB_PE_COUNT),.PS_FRAME_COUNT(16),
    .SHARED_BANK_BYTES(8192),.SHARED_BANK_COUNT(7),.ENABLE_CLOCK_GATING(1),
    .ENABLE_VECTOR_S16_SPATIAL(1),.ENABLE_VECTOR_S16_CAPABILITY(1)) dut (
    .clk(clk),.rst_n(rst_n),
    .s_axil_awaddr(awaddr),.s_axil_awprot(3'd0),.s_axil_awvalid(awvalid),.s_axil_awready(awready),
    .s_axil_wdata(wdata),.s_axil_wstrb(wstrb),.s_axil_wvalid(wvalid),.s_axil_wready(wready),
    .s_axil_bresp(bresp),.s_axil_bvalid(bvalid),.s_axil_bready(bready),
    .s_axil_araddr(araddr),.s_axil_arprot(3'd0),.s_axil_arvalid(arvalid),.s_axil_arready(arready),
    .s_axil_rdata(rdata),.s_axil_rresp(rresp),.s_axil_rvalid(rvalid),.s_axil_rready(rready),
    .m_axi_arvalid(),.m_axi_arready(1'b0),.m_axi_araddr(),.m_axi_arcache(),.m_axi_arprot(),.m_axi_arlock(),
    .m_axi_arburst(),.m_axi_arlen(),.m_axi_arsize(),.m_axi_rvalid(1'b0),.m_axi_rready(),
    .m_axi_rdata(64'd0),.m_axi_rresp(2'd0),.m_axi_rlast(1'b0),
    .m_axi_awvalid(),.m_axi_awready(1'b0),.m_axi_awaddr(),.m_axi_awcache(),.m_axi_awprot(),.m_axi_awlock(),
    .m_axi_awburst(),.m_axi_awlen(),.m_axi_awsize(),.m_axi_wvalid(),.m_axi_wready(1'b0),
    .m_axi_wdata(),.m_axi_wstrb(),.m_axi_wlast(),.m_axi_bvalid(1'b0),.m_axi_bready(),.m_axi_bresp(2'd0),
    .irq(irq),.npu_busy(npu_busy));
`include "s16_csr_tasks.svh"
  logic [31:0] value,expected_vector,expected_s16;
  task automatic check_held_read(input logic [15:0] address,input logic [31:0] expected);
    int timeout=0;
    @(negedge clk);araddr=address;arvalid=1;rready=0;
    do begin @(posedge clk);timeout++;if(timeout>=1000)$fatal(1,"AR timeout");end while(!arready);
    @(negedge clk);arvalid=0;
    do begin @(posedge clk);timeout++;if(timeout>=1000)$fatal(1,"R timeout");end while(!rvalid);
    for(int i=0;i<5;i++)begin
      @(negedge clk);
      if(!rvalid || rresp!==0 || rdata!==expected)$fatal(1,"held read changed address=%h data=%h",address,rdata);
    end
    rready=1;@(posedge clk);@(negedge clk);rready=0;
  endtask
  initial begin
    if(TB_PE_COUNT!=8 && TB_PE_COUNT!=16)$fatal(1,"unsupported test parameter");
    expected_vector=32'h013100ff | (32'(TB_PE_COUNT)<<8);
    expected_s16=TB_PE_COUNT==8 ? 32'd3 : 32'd0;
    repeat(8)@(posedge clk);@(negedge clk);rst_n=1;repeat(8)@(posedge clk);
    for(int repeat_index=0;repeat_index<3;repeat_index++)begin
      csr_read('h0b8,value);if(value!==expected_vector)$fatal(1,"vector capability %h",value);
      csr_read('h0f8,value);if(value!==expected_s16)$fatal(1,"S16 capability %h",value);
    end
    check_held_read('h0b8,expected_vector);check_held_read('h0f8,expected_s16);
    if(irq || npu_busy)$fatal(1,"unexpected NPU state");
    $display("S16_REAL_PE_CAPABILITY_PASS pe=%0d vector=%h s16=%h held_cycles=5",TB_PE_COUNT,expected_vector,expected_s16);$finish;
  end
  initial begin #100000;$fatal(1,"timeout");end
endmodule
