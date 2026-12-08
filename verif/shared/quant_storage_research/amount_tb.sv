`timescale 1ns/1ps
`default_nettype none
module amount_case #(parameter int DEPTH = 128, parameter int ID = 0,
    parameter int AW = (DEPTH <= 1) ? 1 : $clog2(DEPTH)) (output logic done);
    logic clk = 0;
    logic wr_en, rd_en, rd_half;
    logic [AW-1:0] wr_addr, rd_addr;
    logic [13:0] wr_data;
    wire [6:0] reference_data, candidate_data;
    always #5 clk = ~clk;
    amount_read_reference #(.p_depth(DEPTH)) reference (
        .clk(clk), .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data),
        .rd_en(rd_en), .rd_addr(rd_addr), .rd_half(rd_half), .rd_data(reference_data));
    amount_read_candidate #(.p_depth(DEPTH)) candidate (
        .clk(clk), .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data),
        .rd_en(rd_en), .rd_addr(rd_addr), .rd_half(rd_half), .rd_data(candidate_data));
    initial begin
        done = 0; wr_en = 0; rd_en = 0; wr_addr = 0; rd_addr = 0; rd_half = 0; wr_data = 0;
        for (int cycle = 0; cycle < 5000; cycle++) begin
            @(negedge clk);
            wr_en = $urandom_range(0,1); rd_en = $urandom_range(0,1);
            wr_addr = $urandom; rd_addr = $urandom; rd_half = $urandom;
            wr_data = $urandom;
            if (cycle < 2*DEPTH) begin
                wr_en = 1; rd_en = 1; wr_addr = AW'(cycle % DEPTH);
                rd_addr = wr_addr; rd_half = cycle & 1;
            end
            if (cycle >= 2*DEPTH) begin
                case (cycle % 41)
                    0: rd_half = 1'bx;
                    1: rd_half = 1'bz;
                    2: rd_addr[0] = 1'bx;
                    3: wr_addr[0] = 1'bx;
                    4: wr_en = 1'bx;
                    5: rd_en = 1'bx;
                    6: wr_data[0] = 1'bx;
                    7: wr_data[7] = 1'bz;
                endcase
            end
            #1;
            if (reference_data !== candidate_data) $fatal(1, "case %0d cycle %0d before edge", ID, cycle);
            @(posedge clk); #1;
            if (reference_data !== candidate_data) $fatal(1, "case %0d cycle %0d after edge ref=%h dut=%h", ID, cycle, reference_data, candidate_data);
        end
        $display("PASS case %0d depth %0d", ID, DEPTH);
        done = 1;
    end
endmodule

module amount_tb;
    wire [2:0] done;
    amount_case #(128,0) c0(done[0]);
    amount_case #(3,1) c1(done[1]);
    amount_case #(1,2) c2(done[2]);
    initial begin
        wait (&done);
        $display("PASS all amount cases");
        $finish;
    end
endmodule
`default_nettype wire
