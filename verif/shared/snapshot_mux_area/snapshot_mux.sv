`default_nettype none
module snapshot_mux_reference(input wire logic [1023:0] data, input wire logic [3:0] channel,
    output logic [63:0] selected);
  assign selected=channel[3] ? data[512+64*channel[2:0]+:64] : data[64*channel[2:0]+:64];
endmodule
module snapshot_mux_candidate(input wire logic [1023:0] data, input wire logic [3:0] channel,
    output logic [63:0] selected);
  logic [15:0] decode;
  logic [63:0] selected_known;
  for(genvar j=0;j<16;j++) begin : g_decode
    assign decode[j]=channel==4'(j);
  end
  for(genvar bit_index=0;bit_index<64;bit_index++) begin : g_bit
    logic [15:0] masked;
    for(genvar j=0;j<16;j++) begin : g_input
      assign masked[j]=decode[j] & data[64*j+bit_index];
    end
    assign selected_known[bit_index]=|masked;
  end
  always_comb begin
    case (^channel)
      1'b0,1'b1: selected=selected_known;
      default: selected=channel[3] ? data[512+64*channel[2:0]+:64] : data[64*channel[2:0]+:64];
    endcase
  end
endmodule
`default_nettype wire
