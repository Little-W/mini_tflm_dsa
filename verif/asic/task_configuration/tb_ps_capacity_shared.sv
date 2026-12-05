module capacity_case #(
    parameter int MAX_ROWS = 512,
    parameter int ROW_W = $clog2(MAX_ROWS + 1),
    parameter int FRAME_W = 5,
    parameter int BANKS = 7,
    parameter int BANK_BYTES = 8192,
    parameter int SHIFT = 4
) (output bit done);
    logic [ROW_W-1:0] rows;
    logic [FRAME_W-1:0] frames;
    logic [31:0] banks, tiles;
    logic use_commands, admission, reference_frames, reference_admission, selected;
    logic clock = 0;
    logic [2:0] phase;
    logic valid, ready;
    logic ref_frames_q, shared_frames_q, ref_invalid_q, shared_invalid_q;
    logic stage2_fire;
    always #1 clock = ~clock;
    assign stage2_fire = valid && (phase == 7) && ready;
    always @(posedge clock) begin
        if (valid && phase == 1) begin
            ref_frames_q <= reference_frames;
            shared_frames_q <= selected;
        end
        if (valid && phase == 4) begin
            ref_invalid_q <= !reference_admission || !ref_frames_q;
            shared_invalid_q <= !selected || !shared_frames_q;
        end
    end
    ps_capacity_limits #(.p_max_rows(MAX_ROWS), .p_rows_width(ROW_W),
        .p_frames_width(FRAME_W), .p_total_banks(BANKS),
        .p_bank_bytes(BANK_BYTES), .p_tile_shift(SHIFT)) reference (
        .i_frame_rows(rows), .i_frames(frames), .i_bank_count(banks),
        .i_frame_slice_tiles(tiles), .i_use_frame_commands(use_commands),
        .o_frames_fit(reference_frames), .o_admission_fit(reference_admission));
    ps_capacity_limits_shared #(.p_max_rows(MAX_ROWS), .p_rows_width(ROW_W),
        .p_frames_width(FRAME_W), .p_total_banks(BANKS),
        .p_bank_bytes(BANK_BYTES), .p_tile_shift(SHIFT)) candidate (
        .i_frame_rows(rows), .i_frames(frames), .i_bank_count(banks),
        .i_frame_slice_tiles(tiles), .i_use_frame_commands(use_commands),
        .i_admission_phase(admission), .o_selected_fit(selected));
    initial begin
        done = 0;
        valid = 0; ready = 0; phase = 0;
        for (int b = 0; b <= BANKS + 1; b++) begin
            for (int f = 0; f < (1 << FRAME_W); f++) begin
                for (int r = 0; r < (1 << ROW_W); r++) begin
                    rows = ROW_W'(r); frames = FRAME_W'(f); banks = 32'(b);
                    tiles = 0; use_commands = 0; admission = 0;
                    #1;
                    if (selected !== reference_frames) $fatal(1, "frames banks=%0d frames=%0d rows=%0d", b, f, r);
                    admission = 1; use_commands = 1;
                    tiles = 32'(r >> SHIFT);
                    #1;
                    if (selected !== reference_admission) $fatal(1, "admission banks=%0d frames=%0d rows=%0d tiles=%0d", b, f, r, tiles);
                    tiles = 32'hffffffff;
                    #1;
                    if (selected !== reference_admission) $fatal(1, "admission max tiles");
                    tiles = 32'h80000000;
                    #1;
                    if (selected !== reference_admission) $fatal(1, "admission high tiles");
                    use_commands = 0;
                    #1;
                    if (selected !== reference_admission) $fatal(1, "admission no commands");
                end
            end
        end
        // Reproduce the phase-1 and phase-4 register enables with ready stalls.
        for (int iteration = 0; iteration < 64; iteration++) begin
            @(negedge clock);
            rows = ROW_W'((iteration * 73) % (1 << ROW_W));
            frames = FRAME_W'(iteration);
            banks = 32'(iteration % (BANKS + 3));
            tiles = iteration[0] ? 32'hffffffff : 32'(iteration);
            use_commands = iteration[1];
            valid = 1; ready = 0;
            for (int p = 0; p <= 7; p++) begin
                phase = 3'(p);
                admission = (phase == 4);
                #1;
                if (stage2_fire) $fatal(1, "unexpected completion during stall");
                @(negedge clock);
                if (p >= 1 && ref_frames_q !== shared_frames_q)
                    $fatal(1, "phase 1 register mismatch");
                if (p >= 4 && ref_invalid_q !== shared_invalid_q)
                    $fatal(1, "phase 4 register mismatch");
            end
            ready = 1;
            #1;
            if (!stage2_fire) $fatal(1, "missing completion after stall");
            @(negedge clock);
            valid = 0;
        end
        done = 1;
    end
endmodule

module tb_ps_capacity_shared;
    bit done0, done1;
    capacity_case default_case (.done(done0));
    capacity_case #(.MAX_ROWS(31), .FRAME_W(3), .BANKS(6), .BANK_BYTES(240), .SHIFT(2)) small_case (.done(done1));
    initial begin
        wait(done0 && done1);
        $display("capacity comparisons passed");
        $finish;
    end
endmodule
