// SPDX-License-Identifier: Apache-2.0
`default_nettype none

module requant_multiplier_candidate #(
    parameter bit p_delayed_parameters = 1'b0
) (
    input wire logic clk,
    input wire logic i_en,
    input wire logic i_wide_mode,
    input wire logic signed [31:0] i_value,
    input wire logic signed [63:0] i_wide_value,
    input wire logic signed [31:0] i_multiplier,
    output logic signed [63:0] o_product
);
    logic [47:0] value_q;
    logic negative_value_q, wide_q, wide_product_q, negative_product_q;
    logic signed [31:0] multiplier_selected;
    logic [31:0] magnitude;
    logic [16:0] rounded_factor;
    logic [15:0] factor_comb, factor_selected;
    logic [31:0] partial_low;
    logic signed [32:0] partial_low_high, partial_high_low;
    logic signed [31:0] partial_high;
    logic [15:0] low_factor;
    logic signed [16:0] low_high_a, low_high_b, high_low_a, high_low_b;
    logic signed [15:0] high_a, high_b;
    logic [47:0] diagonal, low_high_extended, high_low_extended, upper_sum;
    logic [63:0] wide_sum;

    always_ff @(posedge clk) begin
        if (i_en) begin
            value_q <= i_wide_mode ? (i_wide_value[63] ?
                48'(~$unsigned(i_wide_value) + 64'd1) : i_wide_value[47:0]) :
                {{16{i_value[31]}}, i_value};
            negative_value_q <= i_wide_value[63];
            wide_q <= i_wide_mode;
        end
    end

    if (p_delayed_parameters) begin : g_delayed_multiplier
        assign multiplier_selected = i_multiplier;
        assign factor_selected = factor_comb;
        assign magnitude = multiplier_selected[31] ?
            (~$unsigned(multiplier_selected) + 32'd1) : $unsigned(multiplier_selected);
    end else begin : g_saved_multiplier
        logic signed [31:0] multiplier_q;
        logic [15:0] factor_q;
        assign magnitude = i_multiplier[31] ? (~$unsigned(i_multiplier) + 32'd1) : $unsigned(i_multiplier);
        always_ff @(posedge clk) begin
            if (i_en) begin
                multiplier_q <= i_multiplier;
                factor_q <= factor_comb;
            end
        end
        assign multiplier_selected = multiplier_q;
        assign factor_selected = factor_q;
    end
    assign rounded_factor = {1'b0, magnitude[31:16]} +
        17'(magnitude[15] && ((|magnitude[14:0]) || magnitude[16]));
    assign factor_comb = (!(p_delayed_parameters ? multiplier_selected[31] : i_multiplier[31]) &&
        rounded_factor > 17'd32767) ? 16'd32767 : rounded_factor[15:0];

    assign low_factor = wide_q ? factor_selected : multiplier_selected[15:0];
    assign low_high_a = wide_q ? $signed({1'b0, value_q[31:16]}) : $signed({1'b0, value_q[15:0]});
    assign low_high_b = wide_q ? $signed({1'b0, factor_selected}) : $signed({multiplier_selected[31], multiplier_selected[31:16]});
    assign high_low_a = wide_q ? $signed({1'b0, value_q[47:32]}) : $signed({value_q[31], value_q[31:16]});
    assign high_low_b = wide_q ? $signed({1'b0, factor_selected}) : $signed({1'b0, multiplier_selected[15:0]});
    assign high_a = wide_q ? 16'sd0 : $signed(value_q[31:16]);
    assign high_b = wide_q ? 16'sd0 : $signed(multiplier_selected[31:16]);
    always_ff @(posedge clk) begin
        if (i_en) begin
            wide_product_q <= wide_q;
            negative_product_q <= negative_value_q ^ multiplier_selected[31];
            partial_low <= value_q[15:0] * low_factor;
            partial_low_high <= 33'(low_high_a * low_high_b);
            partial_high_low <= 33'(high_low_a * high_low_b);
            partial_high <= high_a * high_b;
        end
    end
    assign diagonal = {partial_high, partial_low[31:16]};
    assign low_high_extended = {{15{partial_low_high[32]}}, partial_low_high};
    assign high_low_extended = {{15{partial_high_low[32]}}, partial_high_low};
    assign upper_sum = diagonal + low_high_extended + high_low_extended;
    assign wide_sum = {32'b0, partial_low} + {15'b0, partial_low_high, 16'b0} + {partial_high_low[31:0], 32'b0};
    always_ff @(posedge clk) begin
        if (i_en) begin
            if (wide_product_q) o_product <= negative_product_q ? -$signed(wide_sum) : $signed(wide_sum);
            else o_product <= $signed({upper_sum, partial_low[15:0]});
        end
    end
endmodule

`default_nettype wire
