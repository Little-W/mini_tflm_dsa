`default_nettype none
module ps_capacity_limits_shared #(
    parameter int p_max_rows = 1024,
    parameter int p_rows_width = $clog2(p_max_rows + 1),
    parameter int p_frames_width = 5,
    parameter int p_total_banks = 7,
    parameter int p_bank_bytes = 2048,
    parameter int p_tile_shift = 4
) (
    input wire logic [p_rows_width-1:0] i_frame_rows,
    input wire logic [p_frames_width-1:0] i_frames,
    input wire logic [31:0] i_bank_count,
    input wire logic [31:0] i_frame_slice_tiles,
    input wire logic i_use_frame_commands,
    input wire logic i_admission_phase,
    output logic o_selected_fit
);
    localparam int p_frame_codes = 1 << p_frames_width;
    localparam int p_bank_words = p_bank_bytes / 16;
    localparam int p_bank_count0 = p_total_banks - 1;
    localparam int p_bank_count1 = p_total_banks - 2;
    localparam int p_bank_count2 = p_total_banks - 4;

    logic [2:0] bank_select;
    logic [p_frames_width-1:0] selected_frames;
    logic [p_rows_width-1:0] row_limit_table [0:p_frame_codes-1];
    logic [p_rows_width-1:0] selected_row_limit;
    logic [31:0] selected_tile_limit;

    assign bank_select[0] = i_bank_count == 32'(p_bank_count0);
    assign bank_select[1] = i_bank_count == 32'(p_bank_count1);
    assign bank_select[2] = i_bank_count == 32'(p_bank_count2);
    assign selected_frames = i_admission_phase ? p_frames_width'(1) : i_frames;
    assign row_limit_table[0] = '0;
    for (genvar frame_count = 1; frame_count < p_frame_codes; frame_count++) begin : g_frame_limit
        localparam int p_limit0 = (p_bank_count0 * (p_bank_words / frame_count)) / 4;
        localparam int p_limit1 = (p_bank_count1 * (p_bank_words / frame_count)) / 4;
        localparam int p_limit2 = (p_bank_count2 * (p_bank_words / frame_count)) / 4;
        localparam int p_rows0 = (p_limit0 < p_max_rows) ? p_limit0 : p_max_rows;
        localparam int p_rows1 = (p_limit1 < p_max_rows) ? p_limit1 : p_max_rows;
        localparam int p_rows2 = (p_limit2 < p_max_rows) ? p_limit2 : p_max_rows;
        assign row_limit_table[frame_count] =
            ({p_rows_width{bank_select[0]}} & p_rows_width'(p_rows0)) |
            ({p_rows_width{bank_select[1]}} & p_rows_width'(p_rows1)) |
            ({p_rows_width{bank_select[2]}} & p_rows_width'(p_rows2));
    end
    assign selected_row_limit = row_limit_table[selected_frames];
    assign selected_tile_limit = 32'(selected_row_limit) >> p_tile_shift;
    assign o_selected_fit = (i_bank_count == 32'd0) ||
        (!i_admission_phase && (i_frames == '0)) ||
        ((|bank_select) && ((i_frame_rows <= selected_row_limit) ||
         (i_admission_phase && i_use_frame_commands &&
          (i_frame_slice_tiles <= selected_tile_limit))));
endmodule
`default_nettype wire
