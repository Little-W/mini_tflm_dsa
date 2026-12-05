// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Split wide-input validation across the first two enabled pipeline edges.
module requant_wide_error_candidate (
    input wire logic clk, rst_n, i_en, i_clear, i_valid, i_wide_mode,
    input wire logic signed [63:0] i_value,
    input wire logic signed [6:0] i_shift,
    input wire logic signed [31:0] i_minimum, i_maximum,
    output logic o_error
);
    logic range_error, shift_error, bounds_error, valid_wide;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            range_error <= 1'b0;
            shift_error <= 1'b0;
            bounds_error <= 1'b0;
            valid_wide <= 1'b0;
            o_error <= 1'b0;
        end else if (i_clear) begin
            range_error <= 1'b0;
            shift_error <= 1'b0;
            bounds_error <= 1'b0;
            valid_wide <= 1'b0;
            o_error <= 1'b0;
        end else if (i_en) begin
            range_error <= i_value[63:47] != {17{i_value[47]}};
            shift_error <= (i_shift < -7'sd31) || (i_shift > 7'sd7);
            bounds_error <= $signed(i_minimum) > $signed(i_maximum);
            valid_wide <= i_valid && i_wide_mode;
            o_error <= valid_wide && (range_error || shift_error || bounds_error);
        end
    end
endmodule

`default_nettype wire
