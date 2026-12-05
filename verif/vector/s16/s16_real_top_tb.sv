`timescale 1ns/1ps
module s16_real_top_tb;
  logic clk=0,rst_n=0;
  always #5 clk=~clk;
  logic [15:0] awaddr=0,araddr=0;
  logic [31:0] wdata=0,rdata;logic [3:0] wstrb=0;
  logic awvalid=0,wvalid=0,bready=0,arvalid=0,rready=0;
  wire awready,wready,bvalid,arready,rvalid;wire [1:0] bresp,rresp;
  wire irq,npu_busy,ma,mar,mr,mrr,mrl,mwa,mwar,mw,mwr,mwl,mb,mbr;
  wire [31:0] maa,mwaa;wire [63:0] mrd,mwd;
  wire [7:0] mal,mwal,mws;wire [2:0] mas,mwas;wire [1:0] mab,mwab,mre,mbe;
  logic [31:0] unused_ranges[4]='{default:'0};
  wire error_injected;longint unsigned read_bytes,input_read_bytes,read_requests,write_bytes;
  npu_axil_top #(.SIZE(16),.BUS_WIDTH(64),.VECTOR_PE_COUNT(8),.PS_FRAME_COUNT(16),
    .SHARED_BANK_BYTES(8192),.SHARED_BANK_COUNT(7),.ENABLE_CLOCK_GATING(1),
    .ENABLE_VECTOR_S16_SPATIAL(1),.ENABLE_VECTOR_S16_CAPABILITY(1)) dut (
    .clk(clk),.rst_n(rst_n),
    .s_axil_awaddr(awaddr),.s_axil_awprot(3'd0),.s_axil_awvalid(awvalid),.s_axil_awready(awready),
    .s_axil_wdata(wdata),.s_axil_wstrb(wstrb),.s_axil_wvalid(wvalid),.s_axil_wready(wready),
    .s_axil_bresp(bresp),.s_axil_bvalid(bvalid),.s_axil_bready(bready),
    .s_axil_araddr(araddr),.s_axil_arprot(3'd0),.s_axil_arvalid(arvalid),.s_axil_arready(arready),
    .s_axil_rdata(rdata),.s_axil_rresp(rresp),.s_axil_rvalid(rvalid),.s_axil_rready(rready),
    .m_axi_arvalid(ma),.m_axi_arready(mar),.m_axi_araddr(maa),.m_axi_arcache(),.m_axi_arprot(),.m_axi_arlock(),
    .m_axi_arburst(mab),.m_axi_arlen(mal),.m_axi_arsize(mas),
    .m_axi_rvalid(mr),.m_axi_rready(mrr),.m_axi_rdata(mrd),.m_axi_rresp(mre),.m_axi_rlast(mrl),
    .m_axi_awvalid(mwa),.m_axi_awready(mwar),.m_axi_awaddr(mwaa),.m_axi_awcache(),.m_axi_awprot(),.m_axi_awlock(),
    .m_axi_awburst(mwab),.m_axi_awlen(mwal),.m_axi_awsize(mwas),
    .m_axi_wvalid(mw),.m_axi_wready(mwr),.m_axi_wdata(mwd),.m_axi_wstrb(mws),.m_axi_wlast(mwl),
    .m_axi_bvalid(mb),.m_axi_bready(mbr),.m_axi_bresp(mbe),.irq(irq),.npu_busy(npu_busy));
  conv_test_axi_memory #(.WORDS(16384),.BUS_WIDTH(64)) memory (
    .clk(clk),.rst_n(rst_n),.new_job(1'b0),.protect_input(1'b0),.inject_error(1'b0),.inject_write_error(1'b0),
    .input_lo(32'd0),.input_hi(32'd0),.other_lo(unused_ranges),.other_hi(unused_ranges),
    .error_injected(error_injected),.read_bytes(read_bytes),.input_read_bytes(input_read_bytes),
    .read_requests(read_requests),.write_bytes(write_bytes),
    .arvalid(ma),.arready(mar),.araddr(maa),.arlen(mal),.arsize(mas),.arburst(mab),
    .rvalid(mr),.rready(mrr),.rdata(mrd),.rresp(mre),.rlast(mrl),
    .awvalid(mwa),.awready(mwar),.awaddr(mwaa),.awlen(mwal),.awsize(mwas),.awburst(mwab),
    .wvalid(mw),.wready(mwr),.wdata(mwd),.wstrb(mws),.wlast(mwl),.bvalid(mb),.bready(mbr),.bresp(mbe));
`include "s16_csr_tasks.svh"
  function automatic logic [15:0] get16(input int address);
    return 16'(memory.mem[address>>2] >> (8*(address&3)));
  endfunction
  int done_count=0;logic [31:0] value;
  always @(posedge clk) if(rst_n && dut.npu_done_fire) done_count++;
  task automatic run_and_check(input int expected_done);
    csr_write('h000,'h111);
    for(int t=0;t<200000 && !irq;t++)@(posedge clk);
    if(!irq)$fatal(1,"S16 task did not complete");
    csr_read('h004,value);if(!value[2] || value[4:3]!=0)$fatal(1,"Task status %h",value);
    csr_read('h114,value);if(value!==32'ha)$fatal(1,"S16 task detail %h",value);
    if(get16('h6ffe)!==16'h4000 || get16('h7000)!==16'hff4c)$fatal(1,"NMSIS output mismatch");
    if(memory.mem['h6ffc>>2][15:0]!==16'ha5a5 || memory.mem['h7000>>2][31:16]!==16'ha5a5)
      $fatal(1,"Output mask damaged adjacent bytes");
    if(done_count!=expected_done)$fatal(1,"Completion count %0d",done_count);
    csr_write('h004,4);if(irq)$fatal(1,"IRQ acknowledgement failed");
    csr_read('h114,value);if(value!==32'ha)$fatal(1,"Acknowledgement changed S16 status");
  endtask
  initial begin
    for(int i=0;i<16384;i++)memory.mem[i]=32'ha5a5a5a5;
    memory.mem['h1000>>2]=32'hffce0064;memory.mem['h2000>>2]=32'h00000302;
    memory.mem['h2ff8>>2]=32'h0001ff38;memory.mem['h2ffc>>2]=32'h00000001;
    memory.mem['h3000>>2]=32'hffffffe2;memory.mem['h3004>>2]=32'hffffffff;
    memory.mem['h4000>>2]=32'h40008000;memory.mem['h4004>>2]=32'h40000000;
    memory.mem['h5000>>2]=32'hffffffef;memory.mem['h5004>>2]=32'h00000001;
    repeat(8)@(posedge clk);@(negedge clk);rst_n=1;repeat(8)@(posedge clk);
    csr_read('h0f8,value);if(value!==3)$fatal(1,"S16 capability mismatch: %h",value);
    configure_s16_depthwise();run_and_check(1);run_and_check(2);
    $display("S16_REAL_TOP_PASS tasks=2 outputs=16384,-180 bias_page_cross=1 output_page_cross=1 irq_ack=1");$finish;
  end
  initial begin #4000000;$fatal(1,"Real top test timeout");end
endmodule
