module axil_read_select_tb;
  logic [11:0] address;
  logic [31:0] words [128];
  wire [31:0] expected, actual;
  axil_read_grouped reference_dut (address, words, expected);
  axil_read_decoded candidate_dut (address, words, actual);
  task automatic check;
    #1;
    if (expected !== actual) $fatal(1, "地址 %b 的读回数据不一致", address);
  endtask
  initial begin
    for (int i = 0; i < 128; i++) words[i] = $urandom;
    for (int i = 0; i < 4096; i++) begin address = 12'(i); check(); end
    for (int i = 0; i < 20000; i++) begin
      address = 12'($urandom);
      if (i%2 == 0) address[$urandom_range(0,11)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%3 == 0) words[$urandom_range(0,127)][$urandom_range(0,31)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      check();
    end
    $display("读回选择的地址及四态比较通过");
    $finish;
  end
endmodule
