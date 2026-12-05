module tb_factor_input_miter;
  logic clk = 0, en = 0, wide = 0;
  logic signed [31:0] value = 0, narrow_multiplier = 0, wide_multiplier = 0;
  logic signed [63:0] wide_value = 0;
  wire signed [31:0] selected_multiplier = wide ? wide_multiplier : narrow_multiplier;
  wire signed [63:0] original [2], candidate [2];
  int enabled_count = 0;
  always #5 clk = !clk;

  for (genvar mode = 0; mode < 2; mode++) begin : g_mode
    wire signed [31:0] candidate_factor = mode ? selected_multiplier : wide_multiplier;
    requant_shared_multiplier #(.p_delayed_parameters(mode != 0)) u_original (
      .clk(clk), .i_en(en), .i_wide_mode(wide), .i_value(value), .i_wide_value(wide_value),
      .i_multiplier(selected_multiplier), .o_product(original[mode]));
    requant_factor_miter_candidate #(.p_delayed_parameters(mode != 0)) u_candidate (
      .clk(clk), .i_en(en), .i_wide_mode(wide), .i_value(value), .i_wide_value(wide_value),
      .i_multiplier(selected_multiplier), .i_factor_multiplier(candidate_factor), .o_product(candidate[mode]));
  end

  initial begin
    for (int cycle = 0; cycle < 30000; cycle++) begin
      @(negedge clk);
      en = $urandom_range(0, 4) != 0;
      wide = 1'($urandom);
      value = $signed($urandom);
      wide_value = $signed({$urandom, $urandom});
      narrow_multiplier = $signed($urandom);
      case (cycle % 10)
        0: wide_multiplier = 32'sh80000000;
        1: wide_multiplier = 32'sh7fffffff;
        2: wide_multiplier = 32'sh00008000;
        3: wide_multiplier = 32'sh00018000;
        4: wide_multiplier = 32'shffff8000;
        5: wide_multiplier = 32'shfffe8000;
        default: wide_multiplier = $signed($urandom);
      endcase
`ifdef FOUR_STATE
      if (cycle % 31 == 0) wide_multiplier[cycle % 32] = 1'bx;
      if (cycle % 37 == 0) narrow_multiplier[cycle % 32] = 1'bx;
      if (cycle % 41 == 0) wide_value[cycle % 48] = 1'bx;
      if (cycle % 43 == 0) value[cycle % 32] = 1'bx;
`endif
      @(posedge clk); #1;
      if (en) enabled_count++;
      if (enabled_count >= 3) begin
        for (int mode = 0; mode < 2; mode++) begin
          if (original[mode] !== candidate[mode])
            $fatal(1, "factor comparison failed cycle=%0d mode=%0d", cycle, mode);
        end
      end
    end
    $display("FACTOR_MITER_PASS enabled=%0d", enabled_count);
    $finish;
  end
endmodule
