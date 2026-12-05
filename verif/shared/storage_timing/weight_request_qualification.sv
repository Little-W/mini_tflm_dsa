// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// Prepare the write decision independently of a shared same-cycle inhibit.
module weight_request_qualification (
    input  wire logic i_access_enable,
    input  wire logic i_inhibit,
    input  wire logic i_read_request,
    input  wire logic i_write_request,
    input  wire logic i_read_in_range,
    input  wire logic i_write_in_range,
    input  wire logic i_address_equal,
    output logic o_read_request,
    output logic o_write_request,
    output logic o_weight_write_fire
);
    logic read_actual, write_actual, access_error;
    logic original_write_fire, prepared_write_fire;

    assign read_actual = i_read_request && !i_inhibit;
    assign write_actual = i_write_request && !i_inhibit;
    assign access_error = (read_actual && !i_read_in_range) ||
        (write_actual && !i_write_in_range) ||
        (read_actual && write_actual && i_address_equal);

    // Preserve the reference case behavior for unknown request values.
    always_comb begin
        original_write_fire = i_access_enable && write_actual && !access_error;
        case (write_actual)
            1'b0: original_write_fire = 1'b0;
            1'b1: original_write_fire = i_access_enable && i_write_in_range &&
                !(read_actual && (!i_read_in_range || i_address_equal));
            default: begin end
        endcase
    end

    assign prepared_write_fire = i_access_enable && i_write_request && i_write_in_range &&
        !(i_read_request && (!i_read_in_range || i_address_equal));
    always_comb begin
        o_weight_write_fire = original_write_fire;
        case (^{i_access_enable, i_inhibit, i_read_request, i_write_request,
                i_read_in_range, i_write_in_range, i_address_equal})
            1'b0, 1'b1: o_weight_write_fire = prepared_write_fire && !i_inhibit;
            default: begin end
        endcase
    end

    assign o_read_request = read_actual;
    assign o_write_request = write_actual;
endmodule

`default_nettype wire
