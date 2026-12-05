`default_nettype none
module capacity_measure_top (
    input wire logic clk,
    input wire logic [9:0] i_rows,
    input wire logic [4:0] i_frames,
    input wire logic [31:0] i_bank_count,
    input wire logic [31:0] i_slice_tiles,
    input wire logic i_use_frame_commands,
    input wire logic i_admission_phase,
    output logic o_selected_fit
);
    logic [9:0] rows;
    logic [4:0] frames;
    logic [31:0] bank_count, slice_tiles;
    logic use_frame_commands, admission_phase, selected_fit;
    always_ff @(posedge clk) begin
        rows <= i_rows;
        frames <= i_frames;
        bank_count <= i_bank_count;
        slice_tiles <= i_slice_tiles;
        use_frame_commands <= i_use_frame_commands;
        admission_phase <= i_admission_phase;
        o_selected_fit <= selected_fit;
    end
`ifdef SHARED_CAPACITY
    ps_capacity_limits_shared #(.p_max_rows(512), .p_rows_width(10),
        .p_frames_width(5), .p_total_banks(7), .p_bank_bytes(8192),
        .p_tile_shift(4)) u_limits (
        .i_frame_rows(rows), .i_frames(frames), .i_bank_count(bank_count),
        .i_frame_slice_tiles(slice_tiles), .i_use_frame_commands(use_frame_commands),
        .i_admission_phase(admission_phase), .o_selected_fit(selected_fit));
`else
    logic frames_fit, admission_fit;
    ps_capacity_limits #(.p_max_rows(512), .p_rows_width(10),
        .p_frames_width(5), .p_total_banks(7), .p_bank_bytes(8192),
        .p_tile_shift(4)) u_limits (
        .i_frame_rows(rows), .i_frames(frames), .i_bank_count(bank_count),
        .i_frame_slice_tiles(slice_tiles), .i_use_frame_commands(use_frame_commands),
        .o_frames_fit(frames_fit), .o_admission_fit(admission_fit));
    assign selected_fit = admission_phase ? admission_fit : frames_fit;
`endif
endmodule
`default_nettype wire
