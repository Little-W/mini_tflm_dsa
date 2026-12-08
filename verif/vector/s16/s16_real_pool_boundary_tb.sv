`timescale 1ns/1ps
module s16_real_pool_boundary_tb;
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
  logic signed [15:0] input_values[27];
  logic [31:0] value;
  int done_count=0;
  always @(posedge clk) if(rst_n && dut.npu_done_fire)done_count++;
  function automatic logic signed [15:0] get16(input int address);
    return 16'(memory.mem[address>>2] >> (8*(address&3)));
  endfunction
  task automatic put16(input int address,input logic [15:0] v);
    if((address&2)!=0)memory.mem[address>>2][31:16]=v;
    else memory.mem[address>>2][15:0]=v;
  endtask
  function automatic int expected(input int mode,input int y,input int x,input int ch);
    int total,maximum,number,rounded,remainder;
    total=0;maximum=-32768;
    for(int ky=0;ky<2;ky++)for(int kx=0;kx<2;kx++)begin
      number=int'(input_values[((y+ky)*3+x+kx)*3+ch]);total+=number;
      if(number>maximum)maximum=number;
    end
    if(mode==1)begin
      rounded=(total<0 ? -total : total)/4;remainder=(total<0 ? -total : total)%4;
      if(remainder>2 || (remainder==2 && (rounded&1)!=0))rounded++;
      number=total<0 ? -rounded : rounded;
    end else number=maximum;
    return number < -1000 ? -1000 : (number>1000 ? 1000 : number);
  endfunction
  task automatic configure(input int mode);
    csr_write('h010,'h0ffe);csr_write('h018,'h6ffe);
    csr_write('h04c,-32'sd1000);csr_write('h050,32'd1000);
    csr_write('h074,'h0ffe);csr_write('h078,'h00030003);csr_write('h07c,'h00030003);
    csr_write('h080,0);csr_write('h084,'h00020002);csr_write('h088,'h00020002);
    csr_write('h08c,'h00010001);csr_write('h090,'h00010001);csr_write('h094,0);csr_write('h098,0);
    csr_write('h0b0,32'h100 | 32'(mode));
  endtask
  task automatic run_case(input int mode);
    for(int i=0;i<12;i++)put16('h6ffe+2*i,16'ha5a5);
    configure(mode);csr_write('h000,'h111);
    for(int cycle=0;cycle<200000 && !irq;cycle++)@(posedge clk);
    if(!irq)$fatal(1,"pool task timed out mode=%0d",mode);
    csr_read('h004,value);if(!value[2] || value[4:3]!=0)$fatal(1,"task status %h",value);
    csr_read('h114,value);if(value!==32'ha)$fatal(1,"S16 status %h",value);
    for(int y=0;y<2;y++)for(int x=0;x<2;x++)for(int ch=0;ch<3;ch++)begin
      int index=(y*2+x)*3+ch;int exp=expected(mode,y,x,ch);
      if(get16('h6ffe+2*index)!==16'(exp))
        $fatal(1,"mode=%0d output=%0d actual=%0d expected=%0d",mode,index,get16('h6ffe+2*index),exp);
    end
    if(get16('h6ffc)!==16'ha5a5 || get16('h7016)!==16'ha5a5)$fatal(1,"output guard changed");
    if(done_count!=mode)$fatal(1,"completion count %0d",done_count);
    csr_write('h004,4);if(irq)$fatal(1,"IRQ acknowledgement failed");
    $display("S16_REAL_POOL_CASE_PASS mode=%0d outputs=12",mode);
  endtask
  initial begin
    for(int i=0;i<16384;i++)memory.mem[i]=32'ha5a5a5a5;
    for(int i=0;i<27;i++)begin
      input_values[i]=16'(((i*719+37)%4001)-2000);
      put16('h0ffe+2*i,input_values[i]);
    end
    input_values[0]=-32768;put16('h0ffe,input_values[0]);
    input_values[1]=32767;put16('h1000,input_values[1]);
    repeat(8)@(posedge clk);@(negedge clk);rst_n=1;repeat(8)@(posedge clk);
    csr_read('h0f8,value);if(value!==3)$fatal(1,"S16 capability mismatch %h",value);
    run_case(1);run_case(2);
    $display("S16_REAL_POOL_BOUNDARY_PASS tasks=2 outputs=24");$finish;
  end
  initial begin #4000000;$fatal(1,"real top timeout");end
endmodule
