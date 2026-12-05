module tb_four_state_small;
    logic la, lb, ha, hb;
    wire sl0, sh0, dl0, dh0, sl1, sh1, dl1, dh1;
    candidate_sums #(.p_low_width(1), .p_high_width(1)) s0 (la, lb, ha, hb, sl0, sh0);
    candidate_differences #(.p_low_width(1), .p_high_width(1)) d0 (la, lb, ha, hb, dl0, dh0);
    parallel_prefix_native_sums #(.p_low_width(1), .p_high_width(1)) s1 (la, lb, ha, hb, sl1, sh1);
    parallel_prefix_native_differences #(.p_low_width(1), .p_high_width(1)) d1 (la, lb, ha, hb, dl1, dh1);

    function automatic logic state(input int index);
        case (index)
            0: state = 1'b0;
            1: state = 1'b1;
            2: state = 1'bx;
            3: state = 1'bz;
            default: state = 1'bx;
        endcase
    endfunction

    initial begin
        for (int a = 0; a < 4; a++)
            for (int b = 0; b < 4; b++)
                for (int c = 0; c < 4; c++)
                    for (int d = 0; d < 4; d++) begin
                        la = state(a); lb = state(b); ha = state(c); hb = state(d);
                        #1;
                        if ({sl0,sh0,dl0,dh0} !== {sl1,sh1,dl1,dh1})
                            $fatal(1, "单个位宽的四态结果不一致");
                    end
        $display("单个位宽的 256 组四态输入比较通过");
        $finish;
    end
endmodule
