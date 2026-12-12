// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Combinational 24-bit leading-one / log2 exponent encoder for LCV-QZO-Int L1 norm dynamic shift.
// Maps i_val = l1_abs_acc[29:6] to o_clz = floor(log2(i_val)) in [0, 23] (returns 0 when i_val == 0),
// so Phase 2 right-shift amount = o_clz + 8 increases monotonically with the L1 norm.
module zo_clz24 (
    input  wire logic [23:0] i_val,
    output wire      [4:0]  o_clz
);
  logic [4:0] o_clz_int;
  assign o_clz = o_clz_int;

    always_comb begin
        o_clz_int = 5'd0;
        for (int idx = 0; idx < 24; idx++) begin
            if (i_val[idx]) begin
                o_clz_int = 5'(idx);
            end
        end
    end
endmodule

`default_nettype wire
