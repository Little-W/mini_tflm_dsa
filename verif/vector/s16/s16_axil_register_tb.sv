`timescale 1ns/1ps
module s16_axil_register_tb;
  logic clk=0,rst_n=0,awvalid=0,wvalid=0,bready=0,arvalid=0,rready=0;
  logic [15:0] awaddr=0,araddr=0;
  logic [31:0] wdata=0;
  logic [3:0] wstrb=4'hf;
  logic [4:0] status=0;
  wire awready,wready,bvalid,arready,rvalid;
  wire [1:0] bresp,rresp;
  wire [31:0] rdata;
  always #5 clk=~clk;
  npu_axil_reg_if dut (
    .clk(clk),.rst_n(rst_n),.s_axil_awaddr(awaddr),.s_axil_awprot(3'd0),.s_axil_awvalid(awvalid),.s_axil_awready(awready),
    .s_axil_wdata(wdata),.s_axil_wstrb(wstrb),.s_axil_wvalid(wvalid),.s_axil_wready(wready),
    .s_axil_bresp(bresp),.s_axil_bvalid(bvalid),.s_axil_bready(bready),
    .s_axil_araddr(araddr),.s_axil_arprot(3'd0),.s_axil_arvalid(arvalid),.s_axil_arready(arready),
    .s_axil_rdata(rdata),.s_axil_rresp(rresp),.s_axil_rvalid(rvalid),.s_axil_rready(rready),
    .npu_sa_ready(1'b1),.npu_done_valid(1'b0),.npu_err_code(2'b00),.s16_task_status(status));
  task automatic read_word(input logic [15:0] addr,input logic [31:0] expected);
    @(negedge clk);araddr=addr;arvalid=1;wait(arready);@(posedge clk);@(negedge clk);arvalid=0;
    wait(rvalid);#1;if(rresp!==0 || rdata!==expected)$fatal(1,"read addr=%h data=%h expected=%h",addr,rdata,expected);
    repeat(2) begin @(negedge clk);if(!rvalid || rdata!==expected)$fatal(1,"read response changed during backpressure");end
    rready=1;@(posedge clk);@(negedge clk);rready=0;
  endtask
  task automatic write_word(input logic [15:0] addr);
    @(negedge clk);awaddr=addr;wdata=32'hffffffff;awvalid=1;wvalid=1;
    wait(awready && wready);@(posedge clk);@(negedge clk);awvalid=0;wvalid=0;
    wait(bvalid);#1;if(bresp!==0)$fatal(1,"write response error");
    repeat(2) begin @(negedge clk);if(!bvalid || bresp!==0)$fatal(1,"write response changed during backpressure");end
    bready=1;@(posedge clk);@(negedge clk);bready=0;
  endtask
  initial begin
    repeat(2) @(negedge clk);rst_n=1;
    read_word(16'h00f8,0);read_word(16'h0114,0);
    status=5'b11011;read_word(16'h0114,32'h1b);
    write_word(16'h00f8);write_word(16'h0114);
    read_word(16'h00f8,0);read_word(16'h0114,32'h1b);
    $display("S16_AXIL_REGISTER_PASS caps=0 status=0x1b read_write_backpressure=1");$finish;
  end
  initial begin #100000;$fatal(1,"AXI-Lite register timeout");end
endmodule
