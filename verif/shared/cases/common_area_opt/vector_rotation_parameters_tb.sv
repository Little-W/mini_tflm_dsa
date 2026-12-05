module rotation_parameter_check #(parameter int W = 8)(output bit done);
  logic [2:0] first;
  logic [W-1:0] data [8];
  wire [W-1:0] expected [8], actual [8];
  vector_rotation_reference #(.p_width(W)) reference_dut (first, data, expected);
  vector_rotation_candidate #(.p_width(W)) candidate_dut (first, data, actual);
  initial begin
    done = 0;
    for (int test_index = 0; test_index < 4000; test_index++) begin
      first = 3'(test_index);
      for (int lane = 0; lane < 8; lane++) begin
        data[lane] = W'($urandom);
        if ($urandom_range(0,7) == 0)
          data[lane][$urandom_range(0,W-1)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      end
      if ($urandom_range(0,7) == 0)
        first[$urandom_range(0,2)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      #1;
      for (int lane = 0; lane < 8; lane++)
        if (expected[lane] !== actual[lane]) $fatal(1, "位宽 %0d 银行 %0d 数据不一致", W, lane);
    end
    done = 1;
  end
endmodule

module vector_rotation_parameters_tb;
  wire [3:0] done;
  rotation_parameter_check #(1) c0(done[0]);
  rotation_parameter_check #(8) c1(done[1]);
  rotation_parameter_check #(16) c2(done[2]);
  rotation_parameter_check #(32) c3(done[3]);
  initial begin
    wait (&done);
    $display("四组数据位宽的循环分配四态比较通过");
    $finish;
  end
endmodule
