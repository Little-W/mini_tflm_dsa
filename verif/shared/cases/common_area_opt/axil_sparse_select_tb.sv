module axil_sparse_select_tb;
  logic [11:0] address;
  logic [31:0] registers [47];
  wire [31:0] expected, actual;
  axil_sparse_select #(.p_decoded(0)) reference_dut (address, registers, expected);
  axil_sparse_select #(.p_decoded(1)) candidate_dut (address, registers, actual);
  task automatic check;
    #1;
    if (expected !== actual) $fatal(1, "地址 %b 的读回数据不一致", address);
  endtask
  initial begin
    for (int i = 0; i < 47; i++) registers[i] = $urandom;
    for (int i = 0; i < 4096; i++) begin address = 12'(i); check(); end
    for (int i = 0; i < 10000; i++) begin
      address = 12'($urandom);
      if (i%2 == 0) address[$urandom_range(0,11)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      if (i%3 == 0) registers[$urandom_range(0,46)][$urandom_range(0,31)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      check();
    end
    $display("稀疏寄存器读回选择的地址及四态比较通过");
    $finish;
  end
endmodule
