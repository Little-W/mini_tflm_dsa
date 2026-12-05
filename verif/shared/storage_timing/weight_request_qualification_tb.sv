// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module weight_request_qualification_tb;
    logic access_enable, inhibit, read_request, write_request;
    logic read_in_range, write_in_range, address_equal;
    logic read_actual, write_actual, write_fire;
    logic reference_read, reference_write, reference_fire;
    integer count;

    function automatic logic four_state(input int value);
        case (value)
            0: four_state = 1'b0;
            1: four_state = 1'b1;
            2: four_state = 1'bx;
            default: four_state = 1'bz;
        endcase
    endfunction

    weight_request_qualification dut (
        .i_access_enable(access_enable), .i_inhibit(inhibit),
        .i_read_request(read_request), .i_write_request(write_request),
        .i_read_in_range(read_in_range), .i_write_in_range(write_in_range),
        .i_address_equal(address_equal), .o_read_request(read_actual),
        .o_write_request(write_actual), .o_weight_write_fire(write_fire)
    );

    weight_request_reference reference_dut (
        .i_access_enable(access_enable), .i_inhibit(inhibit),
        .i_read_request(read_request), .i_write_request(write_request),
        .i_read_in_range(read_in_range), .i_write_in_range(write_in_range),
        .i_address_equal(address_equal), .o_read_request(reference_read),
        .o_write_request(reference_write), .o_weight_write_fire(reference_fire)
    );

    initial begin
        count = 0;
        for (int value = 0; value < 128; value++) begin
            {access_enable, inhibit, read_request, write_request,
             read_in_range, write_in_range, address_equal} = 7'(value);
            #1;
            if ({read_actual, write_actual, write_fire} !==
                {reference_read, reference_write, reference_fire}) begin
                $fatal(1, "Mismatch for inputs %07b", 7'(value));
            end
            count++;
        end
        $display("PASS: %0d binary combinations", count);
`ifndef VERILATOR
        count = 0;
        for (int value = 0; value < 16384; value++) begin
            access_enable = four_state((value >> 0) & 3);
            inhibit = four_state((value >> 2) & 3);
            read_request = four_state((value >> 4) & 3);
            write_request = four_state((value >> 6) & 3);
            read_in_range = four_state((value >> 8) & 3);
            write_in_range = four_state((value >> 10) & 3);
            address_equal = four_state((value >> 12) & 3);
            #1;
            if ({read_actual, write_actual, write_fire} !==
                {reference_read, reference_write, reference_fire}) begin
                $fatal(1, "Four-state mismatch at vector %0d", value);
            end
            count++;
        end
        $display("PASS: %0d four-state combinations", count);
`endif
        $finish;
    end
endmodule

`default_nettype wire
