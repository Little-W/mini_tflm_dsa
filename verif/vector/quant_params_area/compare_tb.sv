`timescale 1ns/1ps
`default_nettype none

module compare_case #(
    parameter int ENTRIES = 16,
    parameter int BUS = 64,
    parameter bit PARALLEL = 1,
    parameter int ID = 0,
    parameter int DMA_W = $clog2(4*ENTRIES),
    parameter int READ_W = $clog2(ENTRIES+1),
    parameter int ACTIVE_W = $clog2(ENTRIES+1)
) (output logic done);
    logic clk = 0;
    logic wr_en, wr_multiplier, wr_shift;
    logic [DMA_W-1:0] wr_index;
    logic [BUS-1:0] wr_data;
    logic [ACTIVE_W-1:0] active;
    logic [READ_W-1:0] rd_index;
    wire signed [31:0] ref_mult, dut_mult;
    wire [5:0] ref_shift, dut_shift;
    wire signed [31:0] ref_mult_vec[ENTRIES], dut_mult_vec[ENTRIES];
    wire [5:0] ref_shift_vec[ENTRIES], dut_shift_vec[ENTRIES];
    logic [31:0] sampled_ref, sampled_dut;
    int cycles = 0;

    always #5 clk = ~clk;

    vector_quant_params #(.p_entries(ENTRIES), .p_bus_width(BUS),
        .p_dma_index_width(DMA_W), .p_read_index_width(READ_W),
        .p_active_width(ACTIVE_W), .p_parallel_output(PARALLEL)) u_ref (
        .clk(clk), .i_wr_en(wr_en), .i_wr_multiplier(wr_multiplier),
        .i_wr_shift(wr_shift), .i_wr_byte_index(wr_index), .i_wr_data(wr_data),
        .i_active(active), .i_rd_index(rd_index), .o_multiplier(ref_mult),
        .o_right_shift(ref_shift), .o_multiplier_vec(ref_mult_vec), .o_right_shift_vec(ref_shift_vec)
    );
    vector_quant_params_candidate #(.p_entries(ENTRIES), .p_bus_width(BUS),
        .p_dma_index_width(DMA_W), .p_read_index_width(READ_W),
        .p_active_width(ACTIVE_W), .p_parallel_output(PARALLEL)) u_dut (
        .clk(clk), .i_wr_en(wr_en), .i_wr_multiplier(wr_multiplier),
        .i_wr_shift(wr_shift), .i_wr_byte_index(wr_index), .i_wr_data(wr_data),
        .i_active(active), .i_rd_index(rd_index), .o_multiplier(dut_mult),
        .o_right_shift(dut_shift), .o_multiplier_vec(dut_mult_vec), .o_right_shift_vec(dut_shift_vec)
    );

    task automatic check_outputs;
        if (ref_mult !== dut_mult || ref_shift !== dut_shift)
            $fatal(1, "case %0d cycle %0d scalar mismatch", ID, cycles);
        for (int lane = 0; lane < ENTRIES; lane++) begin
            if (ref_mult_vec[lane] !== dut_mult_vec[lane] || ref_shift_vec[lane] !== dut_shift_vec[lane])
                $fatal(1, "case %0d cycle %0d lane %0d mismatch", ID, cycles, lane);
        end
    endtask

    initial begin
        done = 0;
        wr_en = 0; wr_multiplier = 0; wr_shift = 0;
        wr_index = 0; wr_data = 0; active = ENTRIES; rd_index = 0;
        #1; check_outputs();
        for (int n = 0; n < 2200; n++) begin
            @(negedge clk);
            wr_en = $urandom_range(0, 1);
            wr_multiplier = $urandom_range(0, 1);
            wr_shift = $urandom_range(0, 1);
            wr_index = $urandom;
            wr_data = {$urandom, $urandom};
            active = $urandom;
            rd_index = $urandom;
            if (n < 128) begin
                wr_en = 1;
                wr_multiplier = (n / 32) & 1;
                wr_shift = (n / 64) & 1;
                wr_index = DMA_W'((n % ENTRIES) * 4);
                active = (n % 4 == 0) ? ACTIVE_W'(n % ENTRIES) : ACTIVE_W'(ENTRIES);
                rd_index = READ_W'(n % ENTRIES);
            end else begin
                case (n % 41)
                    0: wr_en = 1'bx;
                    1: wr_multiplier = 1'bx;
                    2: wr_shift = 1'bz;
                    3: wr_index[0] = 1'bx;
                    4: wr_index[DMA_W-1] = 1'bx;
                    5: active[ACTIVE_W-1] = 1'bx;
                    6: rd_index[READ_W-1] = 1'bx;
                    7: wr_data[0] = 1'bx;
                    8: wr_data[5] = 1'bz;
                endcase
            end
            #1; check_outputs();
            sampled_ref = ref_mult; sampled_dut = dut_mult;
            @(posedge clk);
            if (sampled_ref !== ref_mult || sampled_dut !== dut_mult)
                $fatal(1, "case %0d read changed before update", ID);
            #1; cycles++; check_outputs();
        end
        $display("PASS case=%0d entries=%0d bus=%0d parallel=%0d cycles=%0d", ID, ENTRIES, BUS, PARALLEL, cycles);
        done = 1;
    end
endmodule

module compare_tb;
    wire [7:0] done;
    compare_case #(.ID(0)) c0(done[0]);
    compare_case #(.BUS(32), .ID(1)) c1(done[1]);
    compare_case #(.PARALLEL(0), .ID(2)) c2(done[2]);
    compare_case #(.BUS(32), .PARALLEL(0), .ID(3)) c3(done[3]);
    compare_case #(.ENTRIES(5), .ID(4)) c4(done[4]);
    compare_case #(.ENTRIES(5), .BUS(32), .ID(5)) c5(done[5]);
    compare_case #(.ENTRIES(1), .BUS(32), .ID(6)) c6(done[6]);
    compare_case #(.ENTRIES(3), .PARALLEL(0), .ID(7)) c7(done[7]);
    initial begin
        wait (&done);
        $display("PASS all configurations");
        $finish;
    end
endmodule
`default_nettype wire
