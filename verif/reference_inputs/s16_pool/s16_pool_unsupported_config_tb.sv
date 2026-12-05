`timescale 1ns/1ps
module s16_pool_unsupported_config_tb;
  import vector_engine_pkg::*;
  logic clk=0,rst_n=0,start=0;
  vector_engine_cfg_t cfg;
  wire ready,done,error;
  wire [31:0] kernels,positions;
  wire [63:0] input_bytes,output_bytes,weight_bytes;
  wire [32:0] ends[4];
  always #5 clk=~clk;
  vector_config_check #(.TILE(16),.PE_COUNT(4)) dut (
    .clk(clk),.rst_n(rst_n),.start(start),.i_input_range(1'b0),.cfg(cfg),
    .ready(ready),.done(done),.error(error),.kernel_count(kernels),.position_count(positions),
    .input_bytes(input_bytes),.output_bytes(output_bytes),.weight_bytes(weight_bytes),.o_read_end(ends));
  task automatic check(input bit expected);
    wait(ready);@(negedge clk);start=1;@(negedge clk);start=0;wait(done);#1;
    if(error!==expected) $fatal(1,"不支持并行度的配置检查错误");
    @(negedge clk);
  endtask
  initial begin
    cfg='0;cfg.op=AVGPOOL_S8;cfg.vector_s16=1;
    cfg.input_base=32'h1000;cfg.output_base=32'h6000;
    cfg.activation_min=-32768;cfg.activation_max=32767;
    cfg.image.input_h=3;cfg.image.input_w=3;cfg.image.input_c=3;
    cfg.image.output_h=2;cfg.image.output_w=2;cfg.image.kernel_h=2;cfg.image.kernel_w=2;
    cfg.image.stride_h=1;cfg.image.stride_w=1;cfg.image.dilation_h=1;cfg.image.dilation_w=1;
    repeat(2) @(negedge clk);rst_n=1;
    check(1);cfg.vector_s16=0;cfg.activation_min=-128;cfg.activation_max=127;check(0);
    $display("不支持的 S16 配置与原 S8 配置检查通过");$finish;
  end
endmodule
