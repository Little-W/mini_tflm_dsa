module vector_rotation_tb;
  logic [2:0] first;
  logic [15:0] data [8];
  wire [15:0] expected [8], actual [8];
  vector_rotation_reference reference_dut (first, data, expected);
  vector_rotation_candidate candidate_dut (first, data, actual);

  task automatic check;
    #1;
    for (int i = 0; i < 8; i++)
      if (expected[i] !== actual[i]) $fatal(1, "银行 %0d 数据不一致", i);
  endtask

  initial begin
    for (int test_index = 0; test_index < 10000; test_index++) begin
      first = 3'($urandom);
      for (int i = 0; i < 8; i++) begin
        data[i] = 16'($urandom);
        if ($urandom_range(0,7) == 0)
          data[i][$urandom_range(0,15)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      end
      if ($urandom_range(0,3) == 0)
        first[$urandom_range(0,2)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      check();
    end
    $display("八路循环分配的 10000 组四态比较通过");
    $finish;
  end
endmodule
