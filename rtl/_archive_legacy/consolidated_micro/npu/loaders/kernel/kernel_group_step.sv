// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 计算权重列组步长与复用次数的完整定宽乘积。
module kernel_group_step #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_count_width = 29
) (
    input wire logic [p_width-1:0] i_step, // 每个权重列组的地址步长
    input wire logic [p_count_width-1:0] i_reuse, // 权重列组复用次数
    output logic [p_width-1:0] o_product // 列组步长与复用次数之积
);
    logic [3:0] shift_amount;
    logic select_twenty_five;
    logic [p_width-1:0] shifted_product, product_twenty_five;

    always_comb begin
        shift_amount = '0;
        select_twenty_five = 1'b0;
        case (i_reuse)
            p_count_width'(2):    shift_amount = 4'd1;
            p_count_width'(4):    shift_amount = 4'd2;
            p_count_width'(8):    shift_amount = 4'd3;
            p_count_width'(16):   shift_amount = 4'd4;
            p_count_width'(25):   select_twenty_five = 1'b1;
            p_count_width'(32):   shift_amount = 4'd5;
            p_count_width'(64):   shift_amount = 4'd6;
            p_count_width'(128):  shift_amount = 4'd7;
            p_count_width'(256):  shift_amount = 4'd8;
            p_count_width'(512):  shift_amount = 4'd9;
            p_count_width'(1024): shift_amount = 4'd10;
            default: ;
        endcase
    end

    assign shifted_product = i_step << shift_amount;
    assign product_twenty_five = (i_step << 4) + (i_step << 3) + i_step;
    assign o_product = select_twenty_five ? product_twenty_five : shifted_product;
endmodule

`default_nettype wire
