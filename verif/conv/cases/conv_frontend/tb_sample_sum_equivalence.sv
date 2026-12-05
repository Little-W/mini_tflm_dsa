`timescale 1ns/1ps
module tb_sample_sum_equivalence;
  logic [8:0] a, b;
  wire [8:0] actual, reference_sum;
  wire [2:0][2:0] zero_value, one_value;
  wire [2:0] generate_value, propagate_value;
  wire high_carry;
  logic [31:0] random_bits;

  conv_im2col_sample_sum dut(.i_a(a), .i_b(b), .o_sum(actual));
  for (genvar part = 0; part < 3; part++) begin : g_reference
    conv_im2col_sample_sum_group u_group(
      .i_a(a[3*part+:3]), .i_b(b[3*part+:3]),
      .o_zero(zero_value[part]), .o_one(one_value[part]),
      .o_generate(generate_value[part]), .o_propagate(propagate_value[part]));
  end
  reference_sample_sum_carry u_carry(
    .i_g0(generate_value[0]), .i_g1(generate_value[1]),
    .i_p1(propagate_value[1]), .o_carry(high_carry));
  assign reference_sum[2:0] = zero_value[0];
  reference_sample_sum_select u_middle(
    .i_zero(zero_value[1]), .i_one(one_value[1]),
    .i_carry(generate_value[0]), .o_sum(reference_sum[5:3]));
  reference_sample_sum_select u_high(
    .i_zero(zero_value[2]), .i_one(one_value[2]),
    .i_carry(high_carry), .o_sum(reference_sum[8:6]));

  task automatic check_result;
    #1;
    if (actual !== reference_sum)
      $fatal(1, "a=%b b=%b actual=%b reference=%b", a, b, actual, reference_sum);
  endtask

  initial begin
    for (int x = 0; x < 512; x++) begin
      for (int y = 0; y < 512; y++) begin
        a = 9'(x);
        b = 9'(y);
        check_result();
        if (actual !== 9'(x + y)) $fatal(1, "binary addition mismatch");
      end
    end
    for (int iteration = 0; iteration < 50000; iteration++) begin
      for (int bit_index = 0; bit_index < 9; bit_index++) begin
        random_bits = $random;
        case (random_bits[1:0])
          0: a[bit_index] = 1'b0;
          1: a[bit_index] = 1'b1;
          2: a[bit_index] = 1'bx;
          3: a[bit_index] = 1'bz;
        endcase
        case (random_bits[3:2])
          0: b[bit_index] = 1'b0;
          1: b[bit_index] = 1'b1;
          2: b[bit_index] = 1'bx;
          3: b[bit_index] = 1'bz;
        endcase
      end
      check_result();
    end
    $display("sample sum equivalence passed");
    $finish;
  end
endmodule

module reference_sample_sum_carry(
  input wire logic i_g0, i_g1, i_p1,
  output wire logic o_carry
);
  assign o_carry = i_g1 | (i_p1 & i_g0);
endmodule

module reference_sample_sum_select(
  input wire logic [2:0] i_zero, i_one,
  input wire logic i_carry,
  output wire logic [2:0] o_sum
);
  assign o_sum = i_carry ? i_one : i_zero;
endmodule
