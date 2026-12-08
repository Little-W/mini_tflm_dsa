`timescale 1ns/1ps
module tb_row_step_boundaries;
  logic clk=0,rst_n=0,en=0,packed_mode=0,use16=0;
  logic [63:0] reuse_num=0,stride=0,tiles=0;
  int checks=0;
  always #5 clk=~clk;
  for(genvar cfg=0;cfg<12;cfg++) begin : g_cases
    localparam int W=cfg==0?1:cfg==1?2:cfg==2?3:cfg==3?4:cfg==4?5:cfg==5?6:
                     cfg==6?7:cfg==7?8:cfg==8?16:cfg==9?31:cfg==10?32:64;
    localparam int S=cfg==0?1:cfg==1?2:cfg<4?3:cfg<6?4:cfg<8?8:cfg<11?16:32;
    wire [W-1:0] rt,rg,ct,cg;
    ia_row_step_register #(.p_width(W),.p_size(S)) a(.clk,.rst_n,.i_enable(en),
      .i_tile_packed(packed_mode),.i_use_16bits(use16),.i_reuse_num(W'(reuse_num)),
      .i_row_stride(W'(stride)),.i_packed_tiles(W'(tiles)),.o_tile_step(rt),.o_group_step(rg));
    ia_row_step_register_candidate #(.p_width(W),.p_size(S)) b(.clk,.rst_n,.i_enable(en),
      .i_tile_packed(packed_mode),.i_use_16bits(use16),.i_reuse_num(W'(reuse_num)),
      .i_row_stride(W'(stride)),.i_packed_tiles(W'(tiles)),.o_tile_step(ct),.o_group_step(cg));
    always @(posedge clk) begin #1; if({rt,rg} !== {ct,cg}) $fatal(1,"BOUNDARY_FAIL width=%0d size=%0d",W,S); end
  end
  initial begin
    for(int cycle=0;cycle<200000;cycle++) begin
      @(negedge clk); rst_n=(cycle>1 && cycle%1999!=0); en=($urandom_range(0,3)!=0);
      packed_mode=1'($urandom);use16=1'($urandom);stride={$urandom,$urandom};tiles={$urandom,$urandom};
      case(cycle%12)
        0:reuse_num=0; 1:reuse_num=1; 2:reuse_num=2; 3:reuse_num=4; 4:reuse_num=8;
        5:reuse_num=16;6:reuse_num=25;7:reuse_num=32;8:reuse_num=64;9:reuse_num=128;
        10:reuse_num='1;default:reuse_num={$urandom,$urandom};
      endcase
      if(cycle%53==0) stride='1;
      if(cycle%67==0) tiles='1;
      @(posedge clk);#2;checks+=12;
    end
    $display("ROW_BOUNDARIES_PASS cycles=200000 configs=12 comparisons=%0d",checks);$finish;
  end
endmodule
