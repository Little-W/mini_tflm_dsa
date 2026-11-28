`timescale 1ns/1ps
module tb_compare;
  logic clk = 0;
  always #5 clk = ~clk;
  logic rsta = 1, rstb = 1, ena = 0, enb = 0;
  logic [3:0] wea = 0, web = 0;
  logic [5:0] addra = 0, addrb = 0;
  logic addra_hi = 0, addrb_hi = 0;
  logic [31:0] dina = 0, dinb = 0;
  wire [31:0] outa, outb;
  wire [63:0] refa, refb;
  logic refa_hi, refb_hi;
  integer checks = 0;

  axi_inferred_shared_ram_bank #(.RAM_STYLE("block"), .ADDR_WIDTH(6), .DEPTH_WORDS(64)) dut (
    .clk(clk), .rsta(rsta), .ena(ena), .wea(wea), .addra(addra), .addra_hi(addra_hi), .dina(dina), .douta(outa),
    .rstb(rstb), .enb(enb), .web(web), .addrb(addrb), .addrb_hi(addrb_hi), .dinb(dinb), .doutb(outb));

  xpm_memory_tdpram #(.ADDR_WIDTH_A(6), .ADDR_WIDTH_B(6), .MEMORY_SIZE(4096),
    .MEMORY_PRIMITIVE("block"), .CLOCKING_MODE("common_clock"), .ECC_MODE("no_ecc"),
    .BYTE_WRITE_WIDTH_A(8), .BYTE_WRITE_WIDTH_B(8), .WRITE_DATA_WIDTH_A(64), .WRITE_DATA_WIDTH_B(64),
    .READ_DATA_WIDTH_A(64), .READ_DATA_WIDTH_B(64), .READ_LATENCY_A(2), .READ_LATENCY_B(2),
    .WRITE_MODE_A("no_change"), .WRITE_MODE_B("no_change"), .RST_MODE_A("SYNC"), .RST_MODE_B("SYNC"),
    .MEMORY_INIT_FILE("none"), .MEMORY_INIT_PARAM("0"), .USE_MEM_INIT(0), .WRITE_PROTECT(1)) refmem (
    .sleep(1'b0), .clka(clk), .clkb(clk), .rsta(rsta), .rstb(rstb), .ena(ena), .enb(enb),
    .regcea(1'b1), .regceb(1'b1), .addra(addra), .addrb(addrb),
    .wea(addra_hi ? {wea,4'b0} : {4'b0,wea}), .web(addrb_hi ? {web,4'b0} : {4'b0,web}),
    .dina(addra_hi ? {dina,32'b0} : {32'b0,dina}), .dinb(addrb_hi ? {dinb,32'b0} : {32'b0,dinb}),
    .injectsbiterra(1'b0), .injectdbiterra(1'b0), .injectsbiterrb(1'b0), .injectdbiterrb(1'b0),
    .douta(refa), .doutb(refb), .sbiterra(), .dbiterra(), .sbiterrb(), .dbiterrb());
  always @(posedge clk) begin
    if (rsta) refa_hi <= 0; else if (ena && wea == 0) refa_hi <= addra_hi;
    if (rstb) refb_hi <= 0; else if (enb && web == 0) refb_hi <= addrb_hi;
  end
  task automatic check;
    @(posedge clk); #1;
    if (outa !== (refa_hi ? refa[63:32] : refa[31:0]) ||
        outb !== (refb_hi ? refb[63:32] : refb[31:0]))
      $fatal(1, "Mismatch cycle=%0d A=%h ref=%h B=%h ref=%h", checks,
        outa, refa_hi ? refa[63:32] : refa[31:0], outb, refb_hi ? refb[63:32] : refb[31:0]);
    checks++;
  endtask
  initial begin
    repeat (2) @(negedge clk);
    rsta=0; rstb=0;
    // Initialize disjoint words and both halves before observing outputs.
    for (int i=0; i<32; i++) begin
      for (int half=0; half<2; half++) begin
        ena=1; enb=1; wea=15; web=15; addra=i; addrb=i+32;
        addra_hi=half; addrb_hi=half; dina=32'h12340000+i+half; dinb=32'h98760000+i+half;
        @(negedge clk);
      end
    end
    wea=0; web=0; addra=0; addrb=32; addra_hi=0; addrb_hi=0;
    repeat (3) @(negedge clk);
    for (int i=0; i<3000; i++) begin
      ena=$urandom_range(0,1); enb=$urandom_range(0,1);
      wea=$urandom_range(0,15); web=$urandom_range(0,15);
      addra=$urandom_range(0,31); addrb=$urandom_range(32,63);
      addra_hi=$urandom_range(0,1); addrb_hi=$urandom_range(0,1);
      dina=$urandom; dinb=$urandom;
      rsta=(i%131==0); rstb=(i%173==0);
      check(); @(negedge clk);
    end
    $display("BANK_COMPARE_PASS checks=%0d", checks); $finish;
  end
endmodule
