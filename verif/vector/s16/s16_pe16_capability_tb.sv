`timescale 1ns/1ps
module s16_pe16_capability_tb;
  import vector_engine_pkg::*;
  logic clk=0,rst_n=0,start=0;
  vector_engine_cfg_t cfg;
  wire ready8,done8,error8,ready16,done16,error16,allowed8,allowed16;
  bit seen8,seen16;
  int checks=0;
  always #5 clk=~clk;
  s16_spatial_qualification #(.p_enabled(1),.p_vector_capable(1),.p_shared_capable(1),
      .p_tile(16),.p_pe_count(8),.p_bus_width(64),.p_window_lanes(8),.p_shared_banks(7)) q8(.o_allowed(allowed8));
  s16_spatial_qualification #(.p_enabled(1),.p_vector_capable(1),.p_shared_capable(1),
      .p_tile(16),.p_pe_count(16),.p_bus_width(64),.p_window_lanes(16),.p_shared_banks(7)) q16(.o_allowed(allowed16));
  vector_config_check #(.TILE(16),.PE_COUNT(8)) c8(.clk,.rst_n,.start,.i_input_range(1'b0),.cfg,
      .ready(ready8),.done(done8),.error(error8),.kernel_count(),.position_count(),.input_bytes(),.output_bytes(),.weight_bytes(),.o_read_end());
  vector_config_check #(.TILE(16),.PE_COUNT(16)) c16(.clk,.rst_n,.start,.i_input_range(1'b0),.cfg,
      .ready(ready16),.done(done16),.error(error16),.kernel_count(),.position_count(),.input_bytes(),.output_bytes(),.weight_bytes(),.o_read_end());
  task automatic check(input bit expected8,input bit expected16);
    for(int n=0;n<200 && !(ready8 && ready16);n++)begin @(posedge clk);#1;end
    if(!ready8 || !ready16)$fatal(1,"configuration interface did not become ready");
    @(negedge clk);start=1;@(negedge clk);start=0;seen8=0;seen16=0;
    for(int n=0;n<200 && !(seen8 && seen16);n++)begin
      @(posedge clk);#1;
      if(done8)begin if(error8!==expected8)$fatal(1,"PE8 error mismatch");seen8=1;end
      if(done16)begin if(error16!==expected16)$fatal(1,"PE16 error mismatch");seen16=1;end
    end
    if(!seen8 || !seen16)$fatal(1,"configuration timeout");checks++;
  endtask
  initial begin
    cfg='0;cfg.vector_s16=1;cfg.op=DW_S8;
    cfg.input_base=32'h1000;cfg.rhs_base=32'h2000;cfg.bias_base=32'h3000;
    cfg.multiplier_base=32'h4000;cfg.shift_base=32'h5000;cfg.output_base=32'h6000;
    cfg.activation_min=-32768;cfg.activation_max=32767;
    cfg.image.input_h=3;cfg.image.input_w=3;cfg.image.input_c=17;
    cfg.image.output_h=2;cfg.image.output_w=2;cfg.image.kernel_h=2;cfg.image.kernel_w=2;
    cfg.image.stride_h=1;cfg.image.stride_w=1;cfg.image.dilation_h=1;cfg.image.dilation_w=1;
    repeat(2)@(negedge clk);rst_n=1;#1;
    if(allowed8!==1'b1 || allowed16!==1'b0)$fatal(1,"unexpected spatial capability");
    check(0,1);cfg.op=AVGPOOL_S8;check(0,1);cfg.op=MAXPOOL_S8;check(0,1);
    cfg.op=DW_S8;cfg.vector_s16=0;cfg.activation_min=-128;cfg.activation_max=127;check(0,0);
    cfg.vector_s16=1;cfg.op=VEC_HADAMARD;cfg.length=17;cfg.activation_min=-32768;cfg.activation_max=32767;check(0,0);
    $display("S16_PE16_CAPABILITY_PASS spatial_rejected=3 s8_accepted=1 linear_config_accepted=1 checks=%0d",checks);
    $finish;
  end
  initial begin #30000;$fatal(1,"timeout");end
endmodule
