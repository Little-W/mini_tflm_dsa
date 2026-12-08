`default_nettype none
module conv_coordinate_range_candidate #(parameter int p_width=35) (
  input wire logic [p_width-1:0] i_base,i_lower,i_upper,
  input wire logic i_block_cross,
  output logic o_valid
);
  logic [16:0] lower_difference,upper_difference;
  logic candidate_valid, reference_valid;
  parallel_prefix_native_differences #(.p_low_width(17),.p_high_width(17)) u_differences (
    .i_low_a({1'b0,i_base[15:0]}),.i_low_b({1'b0,i_lower[15:0]}),
    .i_high_a({1'b0,i_base[15:0]}),.i_high_b({1'b0,i_upper[15:0]}),
    .o_low_difference(lower_difference),.o_high_difference(upper_difference));
  assign candidate_valid = i_block_cross ?
      (((i_base[p_width-1:16] == i_lower[p_width-1:16]) && !lower_difference[16]) ||
       ((i_base[p_width-1:16] == i_upper[p_width-1:16]) && upper_difference[16])) :
      ((i_base[p_width-1:16] == i_lower[p_width-1:16]) && !lower_difference[16] && upper_difference[16]);
  assign reference_valid = i_block_cross ?
      (((i_base[p_width-1:16] == i_lower[p_width-1:16]) && !(i_base[15:0] < i_lower[15:0])) ||
       ((i_base[p_width-1:16] == i_upper[p_width-1:16]) && (i_base[15:0] < i_upper[15:0]))) :
      ((i_base[p_width-1:16] == i_lower[p_width-1:16]) && !(i_base[15:0] < i_lower[15:0]) && (i_base[15:0] < i_upper[15:0]));
  always_comb begin
    case (^{i_base,i_lower,i_upper,i_block_cross})
      1'b0,1'b1: o_valid=candidate_valid;
      default: o_valid=reference_valid;
    endcase
  end
endmodule
`default_nettype wire
