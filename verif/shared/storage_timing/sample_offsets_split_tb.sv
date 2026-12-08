// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module sample_offsets_split_tb;
    logic [7:0][7:0] data;
    logic [8:0] offset;
    logic [7:0][8:0] reference_sum, candidate_sum;
    conv_im2col_sample_offsets #(.p_lanes(8)) u_reference (
        .i_data(data), .i_offset(offset), .o_sum(reference_sum)
    );
    sample_offsets_split #(.p_lanes(8)) u_candidate (
        .i_data(data), .i_offset(offset), .o_sum(candidate_sum)
    );
    initial begin
        for (int value = 0; value < 256; value++) begin
            for (int correction = 0; correction < 512; correction++) begin
                for (int lane = 0; lane < 8; lane++) data[lane] = 8'(value + 19*lane);
                offset = 9'(correction);
                #1;
                if (reference_sum !== candidate_sum)
                    $fatal(1, "Mismatch value=%0d offset=%0d", value, correction);
            end
        end
        $display("PASS: 131072 complete offset input combinations across 8 lanes");
        $finish;
    end
endmodule

`default_nettype wire
