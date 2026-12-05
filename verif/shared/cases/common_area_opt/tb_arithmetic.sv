module arithmetic_check #(parameter int L = 1, H = 1, ID = 0)(output bit done);
    logic [L-1:0] la, lb;
    logic [H-1:0] ha, hb;
    wire [L-1:0] sl0, sl1, sl2, sl3, dl0, dl1, dl2, dl3;
    wire [H-1:0] sh0, sh1, sh2, sh3, dh0, dh1, dh2, dh3;

    parallel_prefix_native_sums #(.p_low_width(L), .p_high_width(H)) s0
        (.i_low_a(la), .i_low_b(lb), .i_high_a(ha), .i_high_b(hb), .o_low_sum(sl0), .o_high_sum(sh0));
    candidate_sums #(.p_low_width(L), .p_high_width(H)) s1
        (.i_low_a(la), .i_low_b(lb), .i_high_a(ha), .i_high_b(hb), .o_low_sum(sl1), .o_high_sum(sh1));
    parallel_prefix_native_differences #(.p_low_width(L), .p_high_width(H)) d0
        (.i_low_a(la), .i_low_b(lb), .i_high_a(ha), .i_high_b(hb), .o_low_difference(dl0), .o_high_difference(dh0));
    candidate_differences #(.p_low_width(L), .p_high_width(H)) d1
        (.i_low_a(la), .i_low_b(lb), .i_high_a(ha), .i_high_b(hb), .o_low_difference(dl1), .o_high_difference(dh1));
    packed_sums #(.p_low_width(L), .p_high_width(H)) s2
        (.i_low_a(la), .i_low_b(lb), .i_high_a(ha), .i_high_b(hb), .o_low_sum(sl2), .o_high_sum(sh2));
    packed_differences #(.p_low_width(L), .p_high_width(H)) d2
        (.i_low_a(la), .i_low_b(lb), .i_high_a(ha), .i_high_b(hb), .o_low_difference(dl2), .o_high_difference(dh2));
    guarded_sums #(.p_low_width(L), .p_high_width(H)) s3
        (.i_low_a(la), .i_low_b(lb), .i_high_a(ha), .i_high_b(hb), .o_low_sum(sl3), .o_high_sum(sh3));
    guarded_differences #(.p_low_width(L), .p_high_width(H)) d3
        (.i_low_a(la), .i_low_b(lb), .i_high_a(ha), .i_high_b(hb), .o_low_difference(dl3), .o_high_difference(dh3));

    task automatic check;
        #1;
        if ({sl0,sh0,dl0,dh0} !== {sl1,sh1,dl1,dh1})
            $fatal(1, "实例 %0d：结果不一致", ID);
        if ({sl0,sh0,dl0,dh0} !== {sl2,sh2,dl2,dh2})
            $fatal(1, "实例 %0d：打包结果不一致", ID);
        if ({sl0,sh0,dl0,dh0} !== {sl3,sh3,dl3,dh3})
            $fatal(1, "实例 %0d：未知值隔离结果不一致", ID);
        if (sl1 !== L'(la + lb) || sh1 !== H'(ha + hb) ||
            dl1 !== L'(la - lb) || dh1 !== H'(ha - hb))
            $fatal(1, "实例 %0d：算术结果错误", ID);
    endtask

    initial begin
        done = 0;
        la = '0; lb = '0; ha = '0; hb = '0; check();
        la = '1; lb = '1; ha = '1; hb = '1; check();
        la = '0; lb = '1; ha = '0; hb = '1; check();
        la = '1; lb = '0; ha = '1; hb = '0; check();
        if (L <= 3 && H <= 3) begin
            for (int a = 0; a < (1 << L); a++)
                for (int b = 0; b < (1 << L); b++)
                    for (int c = 0; c < (1 << H); c++)
                        for (int d = 0; d < (1 << H); d++) begin
                            la = L'(a); lb = L'(b); ha = H'(c); hb = H'(d);
                            check();
                        end
        end
        for (int i = 0; i < 20000; i++) begin
            la = L'({$urandom, $urandom}); lb = L'({$urandom, $urandom});
            ha = H'({$urandom, $urandom}); hb = H'({$urandom, $urandom});
            check();
        end
        done = 1;
    end
endmodule

module tb_arithmetic;
    wire [9:0] done;
    arithmetic_check #(1, 1, 0) c0(done[0]);
    arithmetic_check #(2, 3, 1) c1(done[1]);
    arithmetic_check #(4, 5, 2) c2(done[2]);
    arithmetic_check #(16, 17, 3) c3(done[3]);
    arithmetic_check #(17, 18, 4) c4(done[4]);
    arithmetic_check #(24, 25, 5) c5(done[5]);
    arithmetic_check #(32, 33, 6) c6(done[6]);
    arithmetic_check #(48, 64, 7) c7(done[7]);
    arithmetic_check #(23, 24, 8) c8(done[8]);
    arithmetic_check #(24, 24, 9) c9(done[9]);
    initial begin
        wait (&done);
        $display("10 组位宽的算术比较通过");
        $finish;
    end
endmodule
