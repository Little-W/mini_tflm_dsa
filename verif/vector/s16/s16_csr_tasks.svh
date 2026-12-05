task automatic csr_write(input logic [15:0] address,input logic [31:0] value,input logic [1:0] expected=0);
  bit aa,ww;int timeout;
  aa=0;ww=0;timeout=0;@(negedge clk);awaddr=address;wdata=value;wstrb=15;awvalid=1;wvalid=1;
  while(!aa || !ww) begin
    @(posedge clk);if(awvalid&&awready)aa=1;if(wvalid&&wready)ww=1;
    @(negedge clk);if(aa)awvalid=0;if(ww)wvalid=0;
    timeout++;if(timeout>=1000)$fatal(1,"AXI-Lite write timeout");
  end
  bready=1;do begin @(posedge clk);timeout++;if(timeout>=1000)$fatal(1,"AXI-Lite B timeout");end while(!bvalid);
  if(bresp!=expected)$fatal(1,"AXI-Lite B response %h expected %h",bresp,expected);@(negedge clk);bready=0;
endtask
task automatic csr_read(input logic [15:0] address,output logic [31:0] value);
  int timeout;timeout=0;@(negedge clk);araddr=address;arvalid=1;
  do begin @(posedge clk);timeout++;if(timeout>=1000)$fatal(1,"AXI-Lite AR timeout");end while(!arready);
  @(negedge clk);arvalid=0;rready=1;
  do begin @(posedge clk);timeout++;if(timeout>=1000)$fatal(1,"AXI-Lite R timeout");end while(!rvalid);
  if(rresp!=0)$fatal(1,"AXI-Lite R error");value=rdata;@(negedge clk);rready=0;
endtask
task automatic configure_s16_depthwise;
  csr_write('h010,'h1000);csr_write('h014,'h2000);csr_write('h018,'h6ffe);csr_write('h01c,'h2ff8);
  csr_write('h044,'h4000);csr_write('h048,'h5000);csr_write('h04c,32'hffff8000);csr_write('h050,32'h00007fff);
  csr_write('h074,'h1000);csr_write('h078,'h00010001);csr_write('h07c,'h00020002);
  csr_write('h080,0);csr_write('h084,'h00010001);csr_write('h088,'h00010001);
  csr_write('h08c,'h00010001);csr_write('h090,'h00010001);csr_write('h094,0);csr_write('h098,0);
  csr_write('h0b0,'h100);
endtask
