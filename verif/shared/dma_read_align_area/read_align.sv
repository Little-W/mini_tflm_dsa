`default_nettype none
module read_align_reference(input wire logic [63:0] current_word,previous_word,
 input wire logic [2:0] offset, input wire logic crossing, output logic [63:0] aligned);
  logic [127:0] joined,shifted;
  assign joined={current_word,previous_word};
  assign shifted=joined >> {offset,3'b000};
  always_comb begin
    aligned=current_word;
    if(crossing) aligned=shifted[63:0];
  end
endmodule
module read_align_candidate(input wire logic [63:0] current_word,previous_word,
 input wire logic [2:0] offset, input wire logic crossing, output logic [63:0] aligned);
  logic [3:0] start_byte;
  logic [127:0] joined,shifted;
  assign joined={current_word,previous_word};
  always_comb begin
    start_byte=4'd8;
    if(crossing) start_byte={1'b0,offset};
  end
  assign shifted=joined >> {start_byte,3'b000};
  assign aligned=shifted[63:0];
endmodule
`default_nettype wire
