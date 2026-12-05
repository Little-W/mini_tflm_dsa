// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// One-entry elastic input stage for a shared requantization request.
module requant_input_stage_candidate #(
    parameter int unsigned p_payload_width = 128
) (
    input  wire logic                  clk,
    input  wire logic                  rst_n,
    input  wire logic                  i_clear,
    input  wire logic                  i_valid,
    output logic                       o_ready,
    input  wire logic [1:0]            i_owner,
    input  wire logic [4:0]            i_tag,
    input  wire logic [p_payload_width-1:0] i_payload,
    output logic                       o_valid,
    input  wire logic                  i_ready,
    output logic [1:0]                 o_owner,
    output logic [4:0]                 o_tag,
    output logic [p_payload_width-1:0] o_payload,
    output logic                       o_cancelled,
    output logic [1:0]                 o_cancelled_owner,
    output logic [4:0]                 o_cancelled_tag
);
    logic pending;

    assign o_ready = rst_n && !i_clear && (!pending || i_ready);
    assign o_valid = rst_n && !i_clear && pending;

    // A transfer may replace the outgoing request on the same edge.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pending <= 1'b0;
            o_cancelled <= 1'b0;
            o_cancelled_owner <= '0;
            o_cancelled_tag <= '0;
        end else if (i_clear) begin
            o_cancelled <= pending;
            o_cancelled_owner <= o_owner;
            o_cancelled_tag <= o_tag;
            pending <= 1'b0;
        end else begin
            o_cancelled <= 1'b0;
            if (o_ready) begin
                pending <= i_valid;
                if (i_valid) begin
                    o_owner <= i_owner;
                    o_tag <= i_tag;
                    o_payload <= i_payload;
                end
            end
        end
    end
endmodule

`default_nettype wire
