`timescale 1ns/1ps
module s16_config_tb;
  import vector_engine_pkg::*;
  logic clk=0,rst_n=0,start=0;
  vector_engine_cfg_t cfg;
  wire ready,done,error;
  wire [31:0] kernels,positions;
  wire [63:0] input_bytes,output_bytes,weight_bytes;
  wire [32:0] ends[4];
  always #5 clk=~clk;
  vector_config_check dut (.clk(clk),.rst_n(rst_n),.start(start),.i_input_range(1'b0),.cfg(cfg),
    .ready(ready),.done(done),.error(error),.kernel_count(kernels),.position_count(positions),
    .input_bytes(input_bytes),.output_bytes(output_bytes),.weight_bytes(weight_bytes),.o_read_end(ends));
  task automatic run_check(input bit expected_error);
    wait(ready);@(negedge clk);start=1;@(negedge clk);start=0;
    wait(done);#1;if(error!==expected_error) $fatal(1,"Unexpected config result");
    @(negedge clk);
  endtask
  initial begin
    cfg='0;cfg.op=DW_S8;cfg.vector_s16=1;
    cfg.input_base=32'h1000;cfg.rhs_base=32'h2000;cfg.bias_base=32'h3000;
    cfg.multiplier_base=32'h4000;cfg.shift_base=32'h5000;cfg.output_base=32'h6000;
    cfg.activation_min=-32768;cfg.activation_max=32767;
    cfg.image.input_h=2;cfg.image.input_w=2;cfg.image.input_c=3;
    cfg.image.output_h=2;cfg.image.output_w=2;
    cfg.image.kernel_h=1;cfg.image.kernel_w=1;
    cfg.image.stride_h=1;cfg.image.stride_w=1;
    cfg.image.dilation_h=1;cfg.image.dilation_w=1;
    repeat(2) @(negedge clk);rst_n=1;
    run_check(0);
    if(input_bytes!=24 || output_bytes!=24 || weight_bytes!=3 || ends[1]!=33'h3018)
      $fatal(1,"Incorrect S16 tensor or bias range");
    cfg.input_base=32'h1001;run_check(1);cfg.input_base=32'h1000;
    cfg.output_base=32'h6001;run_check(1);cfg.output_base=32'h6000;
    cfg.bias_base=32'h3004;run_check(1);cfg.bias_base=32'h3000;
    cfg.image.input_offset=1;run_check(1);cfg.image.input_offset=0;
    cfg.output_offset=1;run_check(1);cfg.output_offset=0;
    cfg.bias_base=0;run_check(0);if(ends[1]!=0) $fatal(1,"Absent bias range not cleared");cfg.bias_base=32'h3000;
    cfg.output_base=32'hfffffff0;run_check(1);cfg.output_base=32'h6000;
    cfg.bias_base=32'hfffffff8;run_check(1);cfg.bias_base=32'h3000;
    cfg.input_base=32'h00000ff0;cfg.bias_base=32'h00002ff8;run_check(0);
    if(input_bytes!=24 || ends[1]!=33'h3010) $fatal(1,"Incorrect cross-page bias range");
    cfg.input_base=32'h1000;cfg.bias_base=32'h3000;
    cfg.output_base=32'h1010;run_check(1);cfg.output_base=32'h6000;
    cfg.op=AVGPOOL_S8;run_check(0);
    if(input_bytes!=24 || output_bytes!=24) $fatal(1,"Incorrect S16 pooling ranges");
    cfg.op=MAXPOOL_S8;run_check(0);
    cfg.op=MINPOOL_S8;run_check(1);
    cfg.op=AVGPOOL_S8;cfg.image.output_h=1;cfg.image.output_w=1;
    cfg.image.kernel_h=2;cfg.image.kernel_w=2;run_check(1);
    cfg.image.output_h=2;cfg.image.output_w=2;cfg.image.kernel_h=1;cfg.image.kernel_w=1;
    cfg.op=DW_S8;
    cfg.vector_s16=0;cfg.activation_min=-128;cfg.activation_max=127;run_check(0);
    if(input_bytes!=12 || output_bytes!=12 || ends[1]!=33'h300c) $fatal(1,"S8 ranges changed");
    cfg.vector_s16=1;cfg.activation_min=-32768;cfg.activation_max=32767;
    cfg.image.input_h=1;cfg.image.input_w=1;cfg.image.output_h=1;cfg.image.output_w=1;cfg.image.input_c=16'hffff;
    cfg.input_base=32'h1000;cfg.rhs_base=32'h00100000;cfg.bias_base=32'h00200000;
    cfg.multiplier_base=32'h00400000;cfg.shift_base=32'h00500000;cfg.output_base=32'h00600000;
    run_check(0);
    if(input_bytes!=131070 || output_bytes!=131070 || weight_bytes!=65535 || ends[1]!=33'h27fff8)
      $fatal(1,"Incorrect maximum channel range");
    $display("PASS S16 and S8 configuration, range and rejection checks");$finish;
  end
endmodule
