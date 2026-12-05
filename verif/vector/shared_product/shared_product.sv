`default_nettype none

module shared_product_lane (
  input wire logic clk, i_en, i_s16,
  input wire logic [2:0] i_op,
  input wire logic signed [15:0] i_a, i_b,
  input wire logic signed [31:0] i_acc,
  output logic signed [31:0] o_result,
  output logic signed [23:0] o_s16_product
);
  logic [2:0] op;
  logic signed [15:0] a, b, mul_a, mul_b;
  logic signed [31:0] acc, product, extended_a;
  logic signed [32:0] mac_value;
  logic [16:0] low_difference;
  logic acc_high_equal, acc_less_than_a;
  logic result_multiply, result_zero, result_compare, compare_select;

  always_ff @(posedge clk) begin
    if (i_en) begin
      op <= i_op;
      result_multiply <= (i_op == 0 || i_op == 1 || i_op == 4);
      result_compare <= (i_op == 2 || i_op == 3);
      result_zero <= (i_op == 5 || i_op == 6);
      a <= i_a;
      b <= i_op == 1 ? 16'sd1 : i_b;
      acc <= (i_op == 4 || i_op == 5 || i_op == 6) ? 32'sd0 : i_acc;
    end
  end

  assign mul_a = i_s16 ? i_a : a;
  assign mul_b = i_s16 ? $signed({{8{i_b[7]}}, i_b[7:0]}) : b;
  assign product = mul_a * mul_b;
  assign o_s16_product = product[23:0];
  assign mac_value = $signed(product) + $signed({acc[31],acc});
  assign extended_a = {{16{a[15]}},a};
  assign acc_high_equal = acc[31:16] == {16{a[15]}};
  assign low_difference = {1'b0,acc[15:0]} - {1'b0,a[15:0]};
  assign acc_less_than_a = acc_high_equal ? low_difference[16] : acc[31];
  assign compare_select = result_compare && (acc_less_than_a ^ op[0]);
  assign o_result = result_multiply ? mac_value[31:0] : result_zero ? 32'sd0 :
                    compare_select ? extended_a : acc;
endmodule

module shared_product_accum (
  input wire logic clk, rst_n, i_flush, i_initialize,
  input wire logic [1023:0] i_bias,
  input wire logic i_issue_valid,
  output logic o_issue_ready,
  input wire logic [4:0] i_issue_base,
  input wire logic [7:0] i_issue_mask,
  input wire logic signed [23:0] i_product [8],
  input wire logic i_snapshot_request,
  output logic o_snapshot_valid,
  input wire logic i_snapshot_ready,
  output logic [1023:0] o_snapshot_data,
  output logic o_pending, o_snapshot_overflow
);
  logic signed [63:0] accum[16], chosen[8], sum[8];
  logic signed [23:0] product[8];
  logic [7:0] pending_mask, lane_overflow;
  logic pending, pending_group, overflow_sticky;
  logic legal_base;
  assign legal_base = (i_issue_base == 0 || i_issue_base == 8);
  assign o_issue_ready = rst_n && !i_flush && !i_initialize && !i_snapshot_request && legal_base;
  assign o_snapshot_valid = rst_n && !i_flush && !i_initialize && i_snapshot_request;
  assign o_pending = pending;
  assign o_snapshot_overflow = overflow_sticky || (|lane_overflow);
  for (genvar lane=0; lane<8; lane++) begin : g_lane
    assign chosen[lane] = pending_group ? accum[lane+8] : accum[lane];
    assign sum[lane] = chosen[lane] + {{40{product[lane][23]}},product[lane]};
    assign lane_overflow[lane] = pending && pending_mask[lane] &&
        (chosen[lane][63] == product[lane][23]) && (sum[lane][63] != chosen[lane][63]);
    assign o_snapshot_data[64*lane+:64] = pending && pending_mask[lane] && !pending_group ? sum[lane] : accum[lane];
    assign o_snapshot_data[64*(lane+8)+:64] = pending && pending_mask[lane] && pending_group ? sum[lane] : accum[lane+8];
    always_ff @(posedge clk) begin
      if (rst_n && !i_flush) begin
        if (i_initialize || (o_snapshot_valid && i_snapshot_ready)) begin
          accum[lane] <= $signed(i_bias[64*lane+:64]);
          accum[lane+8] <= $signed(i_bias[64*(lane+8)+:64]);
        end else if (pending && pending_mask[lane]) begin
          if (pending_group) accum[lane+8] <= sum[lane];
          else accum[lane] <= sum[lane];
        end
      end
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin pending<=0; pending_mask<=0; pending_group<=0; overflow_sticky<=0; end
    else if (i_flush) begin pending<=0; pending_mask<=0; overflow_sticky<=0; end
    else if (i_initialize || (o_snapshot_valid && i_snapshot_ready)) begin
      pending<=0; pending_mask<=0; overflow_sticky<=0;
    end else begin
      if (pending && (|lane_overflow)) overflow_sticky<=1'b1;
      pending<=i_issue_valid && o_issue_ready;
      if (i_issue_valid && o_issue_ready) begin
        pending_group<=i_issue_base[3]; pending_mask<=i_issue_mask;
        for (int lane=0; lane<8; lane++) product[lane]<=i_product[lane];
      end
    end
  end
endmodule

`default_nettype wire
