// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Compute the full-width group stride for the supported reuse factors.
module kernel_group_step_candidate #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_count_width = 29
) (
    input wire logic [p_width-1:0] i_step,
    input wire logic [p_count_width-1:0] i_reuse,
    output logic [p_width-1:0] o_product
);
    logic [3:0] shift_amount;
    logic select_twenty_five;
    logic [10:0] factor;
    logic [p_width-1:0] shifted_product, product_twenty_five;

    // Reuse factors select a shift, except for the sum of 16, 8 and 1.
    always_comb begin
        shift_amount = '0;
        select_twenty_five = 1'b0;
        factor = 11'd1;
        case (i_reuse)
            p_count_width'(2):    begin shift_amount = 4'd1; factor = 11'd2; end
            p_count_width'(4):    begin shift_amount = 4'd2; factor = 11'd4; end
            p_count_width'(8):    begin shift_amount = 4'd3; factor = 11'd8; end
            p_count_width'(16):   begin shift_amount = 4'd4; factor = 11'd16; end
            p_count_width'(25):   begin select_twenty_five = 1'b1; factor = 11'd25; end
            p_count_width'(32):   begin shift_amount = 4'd5; factor = 11'd32; end
            p_count_width'(64):   begin shift_amount = 4'd6; factor = 11'd64; end
            p_count_width'(128):  begin shift_amount = 4'd7; factor = 11'd128; end
            p_count_width'(256):  begin shift_amount = 4'd8; factor = 11'd256; end
            p_count_width'(512):  begin shift_amount = 4'd9; factor = 11'd512; end
            p_count_width'(1024): begin shift_amount = 4'd10; factor = 11'd1024; end
            default: begin end
        endcase
    end
    assign shifted_product = i_step << shift_amount;
    assign product_twenty_five = (i_step << 4) + (i_step << 3) + i_step;

    // Preserve the multiplication result for partially unknown input data.
    always_comb begin
        case (^i_step)
            1'b0, 1'b1: o_product = select_twenty_five ? product_twenty_five : shifted_product;
            default: o_product = i_step * factor;
        endcase
    end
endmodule

`default_nettype wire
