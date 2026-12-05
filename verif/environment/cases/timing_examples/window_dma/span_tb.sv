module span_tb;
  logic clk=0; always #5 clk=~clk;
  logic rst_n=0,req_valid=0,req_ready,rsp_valid,rsp_ready=1,rsp_last,rsp_error,busy;
  logic [31:0] req_addr=32'h00000ff8,rsp_word_addr;
  logic [15:0] req_bytes=16;
  logic [63:0] rsp_data,rdata=0;
  logic [7:0] rsp_strb,arlen;
  logic arvalid,arready=1,rvalid=0,rready,rlast=0;
  logic [31:0] araddr;
  logic [2:0] arsize;
  logic [1:0] arburst,rresp=0;
  integer cycle_index=0,addresses=0,responses=0;
  conv_axi_span_reader #(.BUS_WIDTH(64),.MAX_REQUEST_BYTES(16)) dut (.*);
  task automatic sample;
    #1;
    $display("ROW,%0d,%0d,%0d,%08x,%0d,%0d,%0d,%08x,%0d,%0d,%0d,%0d,%0d,%016x,%0d,%0d,%08x,%02x,%0d,%0d,%0d",
      cycle_index,req_valid,req_ready,req_addr,req_bytes,arvalid,arready,araddr,arlen,arsize,
      rvalid,rready,rlast,rdata,rsp_valid,rsp_ready,rsp_word_addr,rsp_strb,rsp_last,rsp_error,busy);
    if (arvalid && arready) begin
      if (arlen!=0 || arsize!=3 || araddr!=(addresses==0 ? 32'hff8 : 32'h1000)) $fatal(1,"wrong address segment");
      addresses++;
    end
    if (rsp_valid && rsp_ready) begin
      if (rsp_word_addr!=(responses==0 ? 32'hff8 : 32'h1000) || rsp_strb!=8'hff || rsp_last!=(responses==1) || rsp_error)
        $fatal(1,"wrong response");
      responses++;
    end
    @(posedge clk); #1;
    $display("AFTER,%0d,%0d,%0d,%08x,%0d,%0d,%0d,%08x,%0d,%0d,%0d,%0d,%0d,%016x,%0d,%0d,%08x,%02x,%0d,%0d,%0d",
      cycle_index,req_valid,req_ready,req_addr,req_bytes,arvalid,arready,araddr,arlen,arsize,
      rvalid,rready,rlast,rdata,rsp_valid,rsp_ready,rsp_word_addr,rsp_strb,rsp_last,rsp_error,busy);
    $display("POST,%0d,%0d,%08x,%0d,%0d",cycle_index,dut.state,dut.cursor,busy,req_ready);
    cycle_index++; @(negedge clk);
  endtask
  initial begin
    $display("cycle,req_valid,req_ready,req_addr,req_bytes,arvalid,arready,araddr,arlen,arsize,rvalid,rready,rlast,rdata,rsp_valid,rsp_ready,rsp_word_addr,rsp_strb,rsp_last,rsp_error,busy");
    @(negedge clk); sample(); rst_n=1; req_valid=1; sample(); req_valid=0; sample();
    rvalid=1; rlast=1; rdata=64'h0123456789abcdef; sample();
    rvalid=0; rlast=0; sample(); sample();
    rvalid=1; rlast=1; rdata=64'hfedcba9876543210; sample();
    rvalid=0; rlast=0; sample();
    if (addresses!=2 || responses!=2 || busy) $fatal(1,"split did not complete");
    $display("PASS"); $finish;
  end
endmodule
