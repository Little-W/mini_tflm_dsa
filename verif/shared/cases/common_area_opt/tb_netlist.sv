module tb_netlist;
    logic [16:0] la, lb, ha, hb;
    wire [16:0] sl0, sh0, dl0, dh0, sl1, sh1, dl1, dh1;
    candidate_sums s0 (la, lb, ha, hb, sl0, sh0);
    candidate_differences d0 (la, lb, ha, hb, dl0, dh0);
    parallel_prefix_native_sums s1 (la, lb, ha, hb, sl1, sh1);
    parallel_prefix_native_differences d1 (la, lb, ha, hb, dl1, dh1);
    initial begin
        for (int i = 0; i < 20000; i++) begin
            la = 17'($urandom); lb = 17'($urandom);
            ha = 17'($urandom); hb = 17'($urandom);
            #1;
            if ({sl0,sh0,dl0,dh0} !== {sl1,sh1,dl1,dh1})
                $fatal(1, "综合网表的算术结果不一致");
        end
        $display("综合网表通过 20000 组二态算术比较");
        $finish;
    end
endmodule
