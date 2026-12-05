// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module weight_request_reference (
    input wire logic i_access_enable, i_inhibit, i_read_request, i_write_request,
    input wire logic i_read_in_range, i_write_in_range, i_address_equal,
    output logic o_read_request, o_write_request, o_weight_write_fire
);
    logic access_error;
    assign o_read_request = i_read_request && !i_inhibit;
    assign o_write_request = i_write_request && !i_inhibit;
    assign access_error = (o_read_request && !i_read_in_range) ||
        (o_write_request && !i_write_in_range) ||
        (o_read_request && o_write_request && i_address_equal);
    always_comb begin
        o_weight_write_fire = i_access_enable && o_write_request && !access_error;
        case (o_write_request)
            1'b0: o_weight_write_fire = 1'b0;
            1'b1: o_weight_write_fire = i_access_enable && i_write_in_range &&
                !(o_read_request && (!i_read_in_range || i_address_equal));
            default: begin end
        endcase
    end
endmodule

`default_nettype wire
