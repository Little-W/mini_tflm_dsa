`timescale 1ns/1ps
module tb_wrap_select;
  logic i_configuration, i_commit, i_descriptor_check, i_stream_error, i_stream_accept, i_running;
  logic [3:0][5:0] i_candidate;
  wire [2:0] o_write, o_value;
  logic [5:0] expected;

  conv_im2col_wrap_update_select dut (.*);

  // The reference selects the first asserted request in priority order.
  always_comb begin
    expected = i_candidate[3];
    case (1'b1)
      i_configuration: expected = i_candidate[0];
      i_commit: expected = i_candidate[1];
      i_descriptor_check: expected = '0;
      i_stream_error: expected = '0;
      i_stream_accept: expected = i_candidate[2];
      (!i_commit && i_stream_error !== 1'b1 && i_stream_accept !== 1'b1 && i_running): expected = '0;
      default: expected = i_candidate[3];
    endcase
  end

  initial begin
    for (int v=0; v<64; v++) begin
      {i_configuration,i_commit,i_descriptor_check,i_stream_error,i_stream_accept,i_running}=6'(v);
      for (int k=0; k<256; k++) begin
        i_candidate={$urandom,$urandom};
        #1;
        if ({o_write,o_value} !== expected) $fatal(1,"mismatch controls %0h",v);
      end
    end
    $display("wrap selection comparison passed: 16384 vectors");
    $finish;
  end
endmodule
