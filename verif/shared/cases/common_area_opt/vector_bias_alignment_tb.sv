module vector_bias_alignment_tb;
  logic [31:0] address;
  wire reference_value, candidate_value;
  vector_bias_alignment_reference reference_dut (address, reference_value);
  vector_bias_alignment_candidate candidate_dut (address, candidate_value);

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
    if (reference_value !== candidate_value) $fatal(1, "偏置地址检查结果不一致：%b", address);
  endtask

  initial begin
    for (int pattern = 0; pattern < 256; pattern++) begin
      address = '0;
      for (int bit_index = 0; bit_index < 4; bit_index++)
        address[bit_index] = state((pattern >> (2*bit_index)) & 3);
      check();
      address[31] = 1'b1; check();
      address[31] = 1'bx; check();
      address[31] = 1'bz; check();
    end
    for (int i = 0; i < 20000; i++) begin
      address = $urandom;
      if ($urandom_range(0,1)) address[$urandom_range(0,31)] = $urandom_range(0,1) ? 1'bx : 1'bz;
      check();
    end
    $display("偏置地址对齐检查的四态比较通过");
    $finish;
  end
endmodule
