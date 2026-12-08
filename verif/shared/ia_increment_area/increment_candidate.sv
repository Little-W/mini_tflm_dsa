`default_nettype none
module increment_reference #(parameter int p_width=32) (
 input wire logic [p_width-1:0] i_a,i_target,output logic o_equal
);
 increment_equal #(.p_width(p_width),.p_preserve_pairs(1'b1),.p_reduce_group_width(6)) u_reference (.*);
endmodule
module increment_candidate #(parameter int p_width=32) (
 input wire logic [p_width-1:0] i_a,i_target,output logic o_equal
);
 logic reference_equal;
 (* use_dsp = "yes" *) logic [p_width-1:0] difference;
 increment_equal #(.p_width(p_width),.p_preserve_pairs(1'b1),.p_reduce_group_width(6)) u_reference (
   .i_a(i_a),.i_target(i_target),.o_equal(reference_equal));
 assign difference=i_a-i_target;
 always_comb begin
   case (^{i_a,i_target})
     1'b0,1'b1: o_equal=&difference;
     default: o_equal=reference_equal;
   endcase
 end
endmodule
`default_nettype wire
