`timescale 1ns/1ps
module kernel_group_step_check #(
    parameter int W = 32,
    parameter int C = 29
) (
    input logic clk,
    input logic [63:0] stimulus,
    input logic [28:0] reuse,
    output logic mismatch
);
    wire [W-1:0] original, candidate;
    kernel_group_step #(.p_width(W), .p_count_width(C)) ref_unit (
        .i_step(stimulus[W-1:0]), .i_reuse(reuse[C-1:0]), .o_product(original));
    kernel_group_step_candidate #(.p_width(W), .p_count_width(C)) candidate_unit (
        .i_step(stimulus[W-1:0]), .i_reuse(reuse[C-1:0]), .o_product(candidate));
    always @(negedge clk) mismatch = (original !== candidate);
endmodule

module tb_kernel_group_step;
    logic clk=0;
    logic [63:0] stimulus=0;
    logic [28:0] reuse=0;
    wire [2:0] mismatch;
    integer checks=0, unknown_checks=0;
    always #5 clk=~clk;
    kernel_group_step_check #(.W(32),.C(29)) a(clk,stimulus,reuse,mismatch[0]);
    kernel_group_step_check #(.W(16),.C(5)) b(clk,stimulus,reuse,mismatch[1]);
    kernel_group_step_check #(.W(64),.C(16)) c(clk,stimulus,reuse,mismatch[2]);
    initial begin
        for (int cycle=0; cycle<100000; cycle++) begin
            @(posedge clk);
            stimulus={$urandom,$urandom};
            case(cycle%14)
                0: reuse=2; 1: reuse=4; 2: reuse=8; 3: reuse=16;
                4: reuse=25; 5: reuse=32; 6: reuse=64; 7: reuse=128;
                8: reuse=256; 9: reuse=512; 10: reuse=1024;
                default: reuse=29'($urandom);
            endcase
            case(cycle%19)
                0: stimulus='0; 1: stimulus='1; 2: stimulus=64'h8000000080000000;
                3: stimulus=64'h7fffffff7fffffff; default: begin end
            endcase
`ifndef VERILATOR
            if(cycle%23==0) begin stimulus[cycle%64]=1'bx; unknown_checks++; end
            if(cycle%29==0) begin stimulus[cycle%64]=1'bz; unknown_checks++; end
            if(cycle%31==0) begin reuse[cycle%29]=1'bx; unknown_checks++; end
            if(cycle%37==0) begin reuse[cycle%29]=1'bz; unknown_checks++; end
`endif
            @(negedge clk); #1;
            if(|mismatch) $fatal(1,"GROUP_STEP_MISMATCH cycle=%0d configurations=%b step=%h reuse=%h",cycle,mismatch,stimulus,reuse);
            checks+=3;
        end
        $display("KERNEL_GROUP_STEP_PASS cycles=100000 comparisons=%0d unknown_injections=%0d",checks,unknown_checks);
        $finish;
    end
endmodule
