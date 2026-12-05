`timescale 1ns/1ps
module s16_parameter_guard_case #(parameter int TILE=16,PE_COUNT=8) (
  input logic clk,rst_n,output logic finished
);
  import vector_engine_pkg::*;
  localparam bit S16_DW_ALLOWED=TILE==16 && PE_COUNT==8;
  logic start=0;
  vector_engine_cfg_t cfg;
  wire ready,done,error;
  wire [31:0] kernels,positions;
  wire [63:0] input_bytes,output_bytes,weight_bytes;
  wire [32:0] ends[4];
  vector_config_check #(.TILE(TILE),.PE_COUNT(PE_COUNT)) dut (
    .clk(clk),.rst_n(rst_n),.start(start),.i_input_range(1'b0),.cfg(cfg),
    .ready(ready),.done(done),.error(error),.kernel_count(kernels),.position_count(positions),
    .input_bytes(input_bytes),.output_bytes(output_bytes),.weight_bytes(weight_bytes),.o_read_end(ends));
  task automatic check(input bit expected_error);
    wait(ready);@(negedge clk);start=1;@(negedge clk);start=0;
    wait(done);#1;if(error!==expected_error) $fatal(1,"TILE=%0d PE=%0d op=%0d s16=%0d error=%b expected=%b",TILE,PE_COUNT,cfg.op,cfg.vector_s16,error,expected_error);
    @(negedge clk);
  endtask
  initial begin
    finished=0;cfg='0;cfg.op=DW_S8;cfg.vector_s16=1;
    cfg.input_base=32'h1000;cfg.rhs_base=32'h2000;cfg.bias_base=32'h3000;
    cfg.multiplier_base=32'h4000;cfg.shift_base=32'h5000;cfg.output_base=32'h6000;
    cfg.activation_min=-32768;cfg.activation_max=32767;
    cfg.image.input_h=2;cfg.image.input_w=2;cfg.image.input_c=3;
    cfg.image.output_h=2;cfg.image.output_w=2;cfg.image.kernel_h=1;cfg.image.kernel_w=1;
    cfg.image.stride_h=1;cfg.image.stride_w=1;cfg.image.dilation_h=1;cfg.image.dilation_w=1;
    wait(rst_n);check(!S16_DW_ALLOWED);
    cfg.vector_s16=0;cfg.activation_min=-128;cfg.activation_max=127;check(0);
    cfg.vector_s16=1;cfg.op=VEC_SUM;cfg.length=4;check(0);
    $display("PARAMETER_GUARD TILE=%0d PE=%0d S16_DW=%0d S8_DW=1 LINEAR_S16=1",TILE,PE_COUNT,S16_DW_ALLOWED);
    finished=1;
  end
endmodule
module s16_parameter_guard_tb;
  logic clk=0,rst_n=0;wire [8:0] finished;
  always #5 clk=~clk;
  for(genvar t=0;t<3;t++) begin : g_tile
    for(genvar p=0;p<3;p++) begin : g_pe
      localparam int TILE=8<<t;
      localparam int PE_COUNT=4<<p;
      s16_parameter_guard_case #(.TILE(TILE),.PE_COUNT(PE_COUNT)) u_case(clk,rst_n,finished[3*t+p]);
    end
  end
  initial begin repeat(2) @(negedge clk);rst_n=1;wait(&finished);$display("S16_PARAMETER_GUARD_PASS cases=27");$finish;end
endmodule
