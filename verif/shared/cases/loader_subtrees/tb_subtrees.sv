`timescale 1ns/1ps
module tb_subtrees;
  localparam int W = 8;
  logic update;
  logic [W-1:0] pb, qb, pn, qn, po, qo, column, group_count, group_limit, repeat_count, repeat_limit;
  logic [W-4:0] target;
  wire pm, ref_pm, gl, rl, ref_gl, ref_rl;
  wire [1:0] um, ref_um;
  wire [W-1:0] next_column, ref_next_column;
  logic clk = 0;
  logic [2:0] sampled, ref_sampled;

  ia_ordered_coordinate #(.p_width(W), .p_low_width(3)) dut_ia (
    .i_update(update), .i_p_base(pb), .i_q_base(qb), .i_p_next_base(pn), .i_q_next_base(qn),
    .i_p_offset(po), .i_q_offset(qo), .i_p_target(target), .o_p_match(pm), .o_update_match(um)
  );
  ia_ordered_coordinate_equal #(.p_width(W), .p_low_width(3)) ref_p (
    .i_a(po), .i_b(pb), .i_target(target), .o_equal(ref_pm)
  );
  ia_ordered_coordinate_update #(.p_width(W), .p_low_width(3)) ref_p_update (
    .i_update(update), .i_base(pb), .i_next_base(pn), .i_offset(po), .o_equal(ref_um[0])
  );
  ia_ordered_coordinate_update #(.p_width(W), .p_low_width(3), .p_preserve_increment_groups(0)) ref_q_update (
    .i_update(update), .i_base(qb), .i_next_base(qn), .i_offset(qo), .o_equal(ref_um[1])
  );
  kernel_traversal_count #(.p_width(W)) dut_count (
    .i_column(column), .i_group(group_count), .i_group_limit(group_limit),
    .i_repeat(repeat_count), .i_repeat_limit(repeat_limit), .o_column_next(next_column),
    .o_group_last(gl), .o_repeat_last(rl)
  );
  kernel_count_increment #(.p_width(W)) ref_increment (.i_value(column), .o_next(ref_next_column));
  kernel_count_next_reaches #(.p_width(W)) ref_group (
    .i_value(group_count), .i_limit(group_limit), .o_reaches(ref_gl)
  );
  kernel_count_next_reaches #(.p_width(W)) ref_repeat (
    .i_value(repeat_count), .i_limit(repeat_limit), .o_reaches(ref_rl)
  );
  always #5 clk = ~clk;
  always @(posedge clk) begin
    sampled <= {pm, um};
    ref_sampled <= {ref_pm, ref_um};
  end
  initial begin
    for (int i = 0; i < 3000; i++) begin
      @(negedge clk);
      {update, pb, qb, pn, qn, po, qo, target, column, group_count, group_limit, repeat_count, repeat_limit} =
        {$random, $random, $random, $random};
      case (i % 12)
        0: update = 1'bx;
        1: pb[i % W] = 1'bx;
        2: pn[i % W] = 1'bz;
        3: qo[i % W] = 1'bx;
        4: group_count[i % W] = 1'bz;
        5: repeat_limit[i % W] = 1'bx;
        6: column = '1;
        7: begin group_count = '1; group_limit = '0; end
      endcase
      #1;
      if ({pm, um, next_column, gl, rl} !== {ref_pm, ref_um, ref_next_column, ref_gl, ref_rl})
        $fatal(1, "combinational mismatch at %0d", i);
      @(posedge clk); #1;
      if (sampled !== ref_sampled) $fatal(1, "registered mismatch at %0d", i);
    end
    $display("PASS: 3000 four-state combinational and registered comparisons");
    $finish;
  end
endmodule
