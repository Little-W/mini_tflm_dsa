module tb_requant_wide_error_candidate;
    logic clk = 0, rst_n = 0, en = 0, clear = 0, valid = 0, wide = 0;
    logic signed [63:0] value = 0;
    logic signed [6:0] shift = 0;
    logic signed [31:0] minimum = 0, maximum = 0;
    logic [1:0] reference_error = 0;
    wire candidate_error;
    always #5 clk = !clk;
    requant_wide_error_candidate dut (
        .clk(clk), .rst_n(rst_n), .i_en(en), .i_clear(clear), .i_valid(valid),
        .i_wide_mode(wide), .i_value(value), .i_shift(shift), .i_minimum(minimum),
        .i_maximum(maximum), .o_error(candidate_error));
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) reference_error <= '0;
        else if (clear) reference_error <= '0;
        else if (en) reference_error <= {reference_error[0], valid && wide &&
            ((value[63:47] != {17{value[47]}}) || (shift < -7'sd31) ||
             (shift > 7'sd7) || (minimum > maximum))};
    end
    initial begin
        for (int cycle = 0; cycle < 20000; cycle++) begin
            @(negedge clk);
            rst_n = cycle > 0 && ($urandom_range(0, 199) != 0);
            en = ($urandom_range(0, 4) != 0);
            clear = ($urandom_range(0, 49) == 0);
            valid = 1'($urandom); wide = 1'($urandom);
            value = $signed({$urandom, $urandom});
            if (cycle % 2 == 0) value = $signed({{17{value[47]}}, value[46:0]});
            shift = 7'($urandom);
            minimum = $signed($urandom); maximum = $signed($urandom);
            @(posedge clk); #1;
            if (candidate_error !== reference_error[1])
                $fatal(1, "wide error mismatch cycle=%0d", cycle);
        end
        $display("WIDE_ERROR_CANDIDATE_PASS"); $finish;
    end
endmodule
