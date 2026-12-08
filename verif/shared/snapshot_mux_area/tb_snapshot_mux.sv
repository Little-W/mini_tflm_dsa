`timescale 1ns/1ps
module tb_snapshot_mux;
  bit clk=0; always #1 clk=~clk;
  logic [1023:0] data;
  logic [3:0] channel;
  logic [63:0] ref_data,opt_data,ref_q,opt_q;
  snapshot_mux_reference a(.data(data),.channel(channel),.selected(ref_data));
  snapshot_mux_candidate b(.data(data),.channel(channel),.selected(opt_data));
  always @(posedge clk) begin ref_q<=ref_data;opt_q<=opt_data;end
  initial begin
    data='0;channel=0;
    for(int t=0;t<10000;t++) begin
      @(negedge clk);channel=4'($urandom);
      for(int j=0;j<32;j++) data[32*j+:32]=$urandom;
      #0.1;if(ref_data!==opt_data) $fatal(1,"data mismatch");
      @(posedge clk);#0.1;if(ref_q!==opt_q) $fatal(1,"registered mismatch");
    end
    $display("snapshot mux comparison passed");$finish;
  end
endmodule
