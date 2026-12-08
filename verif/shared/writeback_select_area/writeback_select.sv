`default_nettype none
module writeback_select_reference #(
  parameter int TILE=16, BUS_WIDTH=64, CAPACITY=4*TILE,
  localparam int BUS_BYTES=BUS_WIDTH/8,
  localparam int ROW_WIDTH=$clog2(CAPACITY/BUS_BYTES)
)(input wire logic [32*TILE-1:0] result_words, input wire logic request_byte_output,
  input wire logic [ROW_WIDTH-1:0] source_group, output logic [BUS_WIDTH-1:0] source_word);
  for(genvar bank=0;bank<BUS_BYTES;bank++) begin : g_bank
    logic [7:0] source_bytes[1<<ROW_WIDTH];
    for(genvar group=0;group<(1<<ROW_WIDTH);group++) begin : g_group
      localparam int INDEX=group*BUS_BYTES+bank;
      logic [7:0] word_value,byte_value;
      if(INDEX<CAPACITY) assign word_value=result_words[8*INDEX+:8];
      else assign word_value='0;
      if(INDEX<TILE) assign byte_value=result_words[32*INDEX+:8];
      else assign byte_value='0;
      assign source_bytes[group]=request_byte_output ? byte_value : word_value;
    end
    assign source_word[8*bank+:8]=source_bytes[source_group];
  end
endmodule
module writeback_select_candidate #(
  parameter int TILE=16, BUS_WIDTH=64, CAPACITY=4*TILE,
  localparam int BUS_BYTES=BUS_WIDTH/8,
  localparam int ROW_WIDTH=$clog2(CAPACITY/BUS_BYTES)
)(input wire logic [32*TILE-1:0] result_words, input wire logic request_byte_output,
  input wire logic [ROW_WIDTH-1:0] source_group, output logic [BUS_WIDTH-1:0] source_word);
  for(genvar bank=0;bank<BUS_BYTES;bank++) begin : g_bank
    logic [7:0] word_values[1<<ROW_WIDTH],byte_values[1<<ROW_WIDTH];
    for(genvar group=0;group<(1<<ROW_WIDTH);group++) begin : g_group
      localparam int INDEX=group*BUS_BYTES+bank;
      if(INDEX<CAPACITY) assign word_values[group]=result_words[8*INDEX+:8];
      else assign word_values[group]='0;
      if(INDEX<TILE) assign byte_values[group]=result_words[32*INDEX+:8];
      else assign byte_values[group]='0;
    end
    assign source_word[8*bank+:8]=request_byte_output ? byte_values[source_group] : word_values[source_group];
  end
endmodule
`default_nettype wire
