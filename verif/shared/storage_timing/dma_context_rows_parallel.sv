// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// Mirror the row count field and compare each context before selecting the head.
module dma_context_rows_parallel #(
    parameter int p_depth = 4,
    parameter int p_row_width = 5,
    parameter int p_addr_width = p_depth <= 1 ? 1 : $clog2(p_depth)
) (
    input wire logic clk, i_write,
    input wire logic [p_addr_width-1:0] i_write_addr, i_read_addr,
    input wire logic [p_row_width-1:0] i_write_rows, i_current_row,
    output logic o_equal
);
    logic [p_row_width-1:0] rows [p_depth];
    logic [p_depth-1:0] slot_equal;
    logic reference_equal;
    always_ff @(posedge clk) begin
        if (i_write) rows[i_write_addr] <= i_write_rows;
    end
    for (genvar slot = 0; slot < p_depth; slot++) begin : g_compare
        add_equal #(.p_width(p_row_width), .p_preserve_bits(1'b1)) u_equal (
            .i_a(i_current_row), .i_b(p_row_width'(1)),
            .i_target(rows[slot]), .i_carry_in(1'b0), .o_equal(slot_equal[slot])
        );
    end
    add_equal #(.p_width(p_row_width), .p_preserve_bits(1'b1)) u_reference_unknown (
        .i_a(i_current_row), .i_b(p_row_width'(1)),
        .i_target(rows[i_read_addr]), .i_carry_in(1'b0), .o_equal(reference_equal)
    );
    always_comb begin
        o_equal = reference_equal;
        case (^i_read_addr)
            1'b0, 1'b1: if (int'(i_read_addr) < p_depth) o_equal = slot_equal[i_read_addr];
            default: begin end
        endcase
    end
endmodule

module dma_context_rows_reference #(
    parameter int p_depth = 4,
    parameter int p_row_width = 5,
    parameter int p_addr_width = p_depth <= 1 ? 1 : $clog2(p_depth)
) (
    input wire logic clk, i_write,
    input wire logic [p_addr_width-1:0] i_write_addr, i_read_addr,
    input wire logic [p_row_width-1:0] i_write_rows, i_current_row,
    output logic o_equal
);
    logic [p_row_width-1:0] rows [p_depth];
    always_ff @(posedge clk) begin
        if (i_write) rows[i_write_addr] <= i_write_rows;
    end
    add_equal #(.p_width(p_row_width), .p_preserve_bits(1'b1)) u_equal (
        .i_a(i_current_row), .i_b(p_row_width'(1)),
        .i_target(rows[i_read_addr]), .i_carry_in(1'b0), .o_equal(o_equal)
    );
endmodule

`default_nettype wire
