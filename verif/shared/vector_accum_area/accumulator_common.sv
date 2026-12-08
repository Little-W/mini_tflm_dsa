`default_nettype none
module accumulator_common #(parameter int P_LANES=8, P_ENTRIES=16) (
  input wire logic compute_fire, bias_write, constant_write,
  input wire logic [31:0] result[P_LANES], bias[P_ENTRIES],
  input wire logic [31:0] constant_data,
  output logic [31:0] write_data[P_ENTRIES]
);
  logic [31:0] common_data[P_LANES];
  for(genvar lane=0;lane<P_LANES;lane++) begin : g_common
    assign common_data[lane] = ({32{compute_fire}} & result[lane]) |
                               ({32{constant_write}} & constant_data);
  end
  for(genvar entry=0;entry<P_ENTRIES;entry++) begin : g_entry
    assign write_data[entry] = common_data[entry%P_LANES] |
                               ({32{bias_write}} & bias[entry]);
  end
endmodule

module accumulator_reference #(parameter int P_LANES=8, P_ENTRIES=16) (
  input wire logic compute_fire, bias_write, constant_write,
  input wire logic [31:0] result[P_LANES], bias[P_ENTRIES],
  input wire logic [31:0] constant_data,
  output logic [31:0] write_data[P_ENTRIES]
);
  for(genvar entry=0;entry<P_ENTRIES;entry++) begin : g_entry
    assign write_data[entry] = ({32{compute_fire}} & result[entry%P_LANES]) |
                               ({32{bias_write}} & bias[entry]) |
                               ({32{constant_write}} & constant_data);
  end
endmodule
`default_nettype wire
