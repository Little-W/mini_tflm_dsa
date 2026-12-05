module tb_requant_multiplier_candidate;
    logic clk = 0, en = 0, wide = 0;
    logic signed [31:0] value = 0, multiplier = 0;
    logic signed [63:0] wide_value = 0;
    wire signed [63:0] reference_product [2], candidate_product [2];
    int steps = 0;
    always #5 clk = !clk;

    for (genvar mode = 0; mode < 2; mode++) begin : g_compare
        requant_shared_multiplier #(.p_delayed_parameters(mode != 0)) reference_unit (
            .clk(clk), .i_en(en), .i_wide_mode(wide), .i_value(value),
            .i_wide_value(wide_value), .i_multiplier(multiplier), .o_product(reference_product[mode]));
        requant_multiplier_candidate #(.p_delayed_parameters(mode != 0)) candidate_unit (
            .clk(clk), .i_en(en), .i_wide_mode(wide), .i_value(value),
            .i_wide_value(wide_value), .i_multiplier(multiplier), .o_product(candidate_product[mode]));
    end

    initial begin
        for (int cycle = 0; cycle < 20000; cycle++) begin
            @(negedge clk);
            en = ($urandom_range(0, 4) != 0);
            wide = 1'($urandom);
            value = $signed($urandom);
            wide_value = $signed({$urandom, $urandom});
            case (cycle % 9)
                0: multiplier = 32'sh80000000;
                1: multiplier = 32'sh7fffffff;
                2: multiplier = 32'sh00008000;
                3: multiplier = 32'sh00018000;
                4: multiplier = 32'shffff8000;
                5: multiplier = 32'shfffe8000;
                default: multiplier = $signed($urandom);
            endcase
            @(posedge clk); #1;
            if (en) steps++;
            if (steps >= 3) begin
                for (int mode = 0; mode < 2; mode++) begin
                    if (reference_product[mode] !== candidate_product[mode])
                        $fatal(1, "multiplier mismatch cycle=%0d mode=%0d", cycle, mode);
                end
            end
        end
        $display("MULTIPLIER_CANDIDATE_PASS steps=%0d", steps);
        $finish;
    end
endmodule
