// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 32-bit Galois LFSR shared between DfT/LBIST and LCV-QZO-Int on-chip learning.
// Polynomial: 32'h8020_0003 (maximal length 2^32 - 1), all-zero guard: 32'h2468_ACE1.
module zo_lfsr (
    input  wire logic        clk,          // System clock
    input  wire logic        rst_n,        // Active-low async reset
    input  wire logic        i_lbist_en,   // DfT LBIST stepping enable (isolated from ZO)
    input  wire logic        i_zo_lfsr_en, // ZO stepping enable (ignored when i_lbist_en=1)
    input  wire logic        i_seed_load,  // Synchronous seed load pulse
    input  wire logic [31:0] i_seed_in,    // 32-bit seed value (0 replaced by 32'h2468_ACE1)
    output logic      [31:0] o_lfsr        // Current 32-bit LFSR state
);
    localparam logic [31:0] POLY       = 32'h8020_0003;
    localparam logic [31:0] ZERO_GUARD = 32'h2468_ACE1;

    logic [31:0] lfsr_q;
    logic        step_en;
    logic [31:0] seed_guarded;
    logic [31:0] lfsr_next;

    assign step_en      = i_lbist_en || i_zo_lfsr_en;
    assign seed_guarded = (i_seed_in == 32'd0) ? ZERO_GUARD : i_seed_in;
    assign lfsr_next    = lfsr_q[0] ? ((lfsr_q >> 1) ^ POLY) : (lfsr_q >> 1);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lfsr_q <= ZERO_GUARD;
        end else if (i_seed_load && !i_lbist_en) begin
            lfsr_q <= seed_guarded;
        end else if (step_en) begin
            lfsr_q <= lfsr_next;
        end
    end

    assign o_lfsr = lfsr_q;
endmodule

`default_nettype wire
