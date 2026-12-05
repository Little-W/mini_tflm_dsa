module four_state_parameter_check #(parameter int L = 17, H = 17)(output bit done);
    logic [L-1:0] la, lb;
    logic [H-1:0] ha, hb;
    wire [L-1:0] sl0, sl1, dl0, dl1;
    wire [H-1:0] sh0, sh1, dh0, dh1;
    candidate_sums #(.p_low_width(L), .p_high_width(H)) s0 (la, lb, ha, hb, sl0, sh0);
    candidate_differences #(.p_low_width(L), .p_high_width(H)) d0 (la, lb, ha, hb, dl0, dh0);
    parallel_prefix_native_sums #(.p_low_width(L), .p_high_width(H)) s1 (la, lb, ha, hb, sl1, sh1);
    parallel_prefix_native_differences #(.p_low_width(L), .p_high_width(H)) d1 (la, lb, ha, hb, dl1, dh1);

    task automatic check;
        #1;
        if ({sl0,sh0,dl0,dh0} !== {sl1,sh1,dl1,dh1})
            $fatal(1, "位宽 %0d,%0d 的四态结果不一致", L, H);
    endtask

    initial begin
        done = 0;
        la = '0; lb = '0; ha = '0; hb = '0; check();
        la = '1; lb = '1; ha = '1; hb = '1; check();
        la = '0; lb = '1; ha = '0; hb = '1; check();
        for (int i = 0; i < 2000; i++) begin
            la = L'({$urandom, $urandom}); lb = L'({$urandom, $urandom});
            ha = H'({$urandom, $urandom}); hb = H'({$urandom, $urandom});
            if ($urandom_range(0,3) == 0) la[$urandom_range(0,L-1)] = $urandom_range(0,1) ? 1'bx : 1'bz;
            if ($urandom_range(0,3) == 0) lb[$urandom_range(0,L-1)] = $urandom_range(0,1) ? 1'bx : 1'bz;
            if ($urandom_range(0,3) == 0) ha[$urandom_range(0,H-1)] = $urandom_range(0,1) ? 1'bx : 1'bz;
            if ($urandom_range(0,3) == 0) hb[$urandom_range(0,H-1)] = $urandom_range(0,1) ? 1'bx : 1'bz;
            check();
        end
        done = 1;
    end
endmodule

module tb_four_state_parameters;
    wire [17:0] done;
    four_state_parameter_check #(8,8) c0(done[0]);
    four_state_parameter_check #(14,15) c1(done[1]);
    four_state_parameter_check #(15,15) c2(done[2]);
    four_state_parameter_check #(15,16) c3(done[3]);
    four_state_parameter_check #(16,15) c4(done[4]);
    four_state_parameter_check #(16,16) c5(done[5]);
    four_state_parameter_check #(17,14) c6(done[6]);
    four_state_parameter_check #(17,17) c7(done[7]);
    four_state_parameter_check #(17,18) c8(done[8]);
    four_state_parameter_check #(17,20) c9(done[9]);
    four_state_parameter_check #(18,17) c10(done[10]);
    four_state_parameter_check #(18,18) c11(done[11]);
    four_state_parameter_check #(18,19) c12(done[12]);
    four_state_parameter_check #(19,17) c13(done[13]);
    four_state_parameter_check #(1,1) c14(done[14]);
    four_state_parameter_check #(23,24) c15(done[15]);
    four_state_parameter_check #(24,24) c16(done[16]);
    four_state_parameter_check #(48,64) c17(done[17]);
    initial begin
        wait (&done);
        $display("18 组位宽的随机四态算术比较通过");
        $finish;
    end
endmodule
