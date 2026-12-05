module tb_four_state;
    logic [16:0] la, lb, ha, hb;
    wire [16:0] sl0, sh0, sl1, sh1, sl2, sh2;
    wire [16:0] dl0, dh0, dl1, dh1, dl2, dh2;
    wire [16:0] sl3, sh3, dl3, dh3;

    candidate_sums s0 (la, lb, ha, hb, sl0, sh0);
    candidate_sums s1 (la, lb, ha, hb, sl1, sh1);
    packed_sums s2 (la, lb, ha, hb, sl2, sh2);
    candidate_differences d0 (la, lb, ha, hb, dl0, dh0);
    candidate_differences d1 (la, lb, ha, hb, dl1, dh1);
    packed_differences d2 (la, lb, ha, hb, dl2, dh2);
    parallel_prefix_native_sums s3 (la, lb, ha, hb, sl3, sh3);
    parallel_prefix_native_differences d3 (la, lb, ha, hb, dl3, dh3);

    task automatic check_guarded;
        #1;
        if ({sl0,sh0,dl0,dh0} !== {sl3,sh3,dl3,dh3})
            $fatal(1, "未知值隔离实现与原实现不一致");
    endtask

    initial begin
        la = 17'bx; lb = 17'd3; ha = 17'd7; hb = 17'd2;
        #1;
        if ({sl0,sh0,dl0,dh0} !== {sl1,sh1,dl1,dh1})
            $fatal(1, "逻辑资源实现与原实现的四态结果不一致");
        if (sh0 !== 17'd9 || dh0 !== 17'd5 ||
            !$isunknown(sh2) || !$isunknown(dh2))
            $fatal(1, "低位未知值传播结果与预期不符");
        $display("四态测试：原实现及逻辑资源实现的高位结果确定；打包实现的高位结果未知");
        check_guarded();
        for (int port_id = 0; port_id < 4; port_id++) begin
            for (int bit_id = 0; bit_id < 17; bit_id++) begin
                for (int mode = 0; mode < 2; mode++) begin
                    la = 17'h15555; lb = 17'h03456; ha = 17'h1aa55; hb = 17'h07654;
                    case (port_id)
                        0: la[bit_id] = mode ? 1'bz : 1'bx;
                        1: lb[bit_id] = mode ? 1'bz : 1'bx;
                        2: ha[bit_id] = mode ? 1'bz : 1'bx;
                        3: hb[bit_id] = mode ? 1'bz : 1'bx;
                    endcase
                    check_guarded();
                end
            end
        end
        la = 'x; lb = 'z; ha = 'x; hb = 'z; check_guarded();
        $display("未知值隔离实现通过逐位 X/Z 测试");
        $finish;
    end
endmodule
