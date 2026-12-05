module vector_rotation_exhaustive_tb;
  logic [2:0] first;
  logic [0:0] data [8];
  wire [0:0] expected [8], actual [8];
  vector_rotation_reference #(.p_width(1)) reference_dut (first, data, expected);
  vector_rotation_candidate #(.p_width(1)) candidate_dut (first, data, actual);

  function automatic logic state(input int index);
    case (index)
      0: state = 1'b0;
      1: state = 1'b1;
      2: state = 1'bx;
      default: state = 1'bz;
    endcase
  endfunction

  task automatic check;
    #1;
    for (int lane = 0; lane < 8; lane++)
      if (expected[lane] !== actual[lane])
        $fatal(1, "起点 %b 的银行 %0d 数据不一致", first, lane);
  endtask

  initial begin
    for (int pattern = 0; pattern < 65536; pattern++) begin
      for (int lane = 0; lane < 8; lane++) data[lane] = state((pattern >> (2*lane)) & 3);
      for (int index = 0; index < 8; index++) begin
        first = 3'(index);
        check();
      end
    end
    for (int index = 0; index < 64; index++) begin
      for (int bit_index = 0; bit_index < 3; bit_index++)
        first[bit_index] = state((index >> (2*bit_index)) & 3);
      for (int pattern = 0; pattern < 256; pattern++) begin
        for (int lane = 0; lane < 8; lane++) data[lane] = 1'(pattern >> lane);
        check();
      end
    end
    $display("全部单个位数据四态组合及选择位四态组合比较通过");
    $finish;
  end
endmodule
