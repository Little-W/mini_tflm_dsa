`timescale 1ns/1ps
module tb_multiplier_equivalence;
  logic clk=0, en=0, wide=0;
  logic signed [31:0] value=0, multiplier=0;
  logic signed [63:0] wide_value=0;
  wire signed [63:0] original [2], actual [2];
  integer steps=0, unknown_checks=0;
  always #5 clk=~clk;
  for (genvar mode=0;mode<2;mode++) begin : g_mode
    requant_multiplier_reference #(.p_delayed_parameters(mode!=0)) reference_unit (
      .clk(clk),.i_en(en),.i_wide_mode(wide),.i_value(value),.i_wide_value(wide_value),
      .i_multiplier(multiplier),.o_product(original[mode]));
    requant_shared_multiplier #(.p_delayed_parameters(mode!=0)) actual_unit (
      .clk(clk),.i_en(en),.i_wide_mode(wide),.i_value(value),.i_wide_value(wide_value),
      .i_multiplier(multiplier),.i_factor_multiplier(multiplier),.o_product(actual[mode]));
  end
  task compare(input integer index);
    for(int mode=0;mode<2;mode++) begin
      if(original[mode] !== actual[mode])
        $fatal(1,"MULTIPLIER_MISMATCH index=%0d mode=%0d expected=%h got=%h",index,mode,original[mode],actual[mode]);
    end
  endtask
  initial begin
    for (int cycle=0;cycle<20000;cycle++) begin
      @(negedge clk);
      en=($urandom_range(0,4)!=0); wide=1'($urandom); value=$signed($urandom);
      wide_value=$signed({$urandom,$urandom});
      case(cycle%9)
        0: multiplier=32'sh80000000; 1: multiplier=32'sh7fffffff;
        2: multiplier=32'sh00008000; 3: multiplier=32'sh00018000;
        4: multiplier=32'shffff8000; 5: multiplier=32'shfffe8000;
        default: multiplier=$signed($urandom);
      endcase
      @(posedge clk); #1;
      if(en) steps++;
      if(steps>=3) compare(cycle);
    end
`ifndef VERILATOR
    for(int variant=0;variant<8;variant++) begin
      @(negedge clk); en=1; wide=1; value=0; wide_value=64'h123456789abc; multiplier=32'h41118000;
      repeat(5) @(negedge clk);
      case(variant)
        0: wide=1'bx; 1: wide=1'bz; 2: wide_value[63]=1'bx;
        3: wide_value[30]=1'bz; 4: multiplier[31]=1'bx; 5: multiplier[15]=1'bz;
        6: multiplier[16]=1'bx; 7: multiplier[2]=1'bz;
      endcase
      @(negedge clk); wide=1; wide_value=64'h123456789abc; multiplier=32'h41118000;
      repeat(5) begin
        @(posedge clk); #1; compare(20000+variant); unknown_checks+=2;
        @(negedge clk);
      end
    end
    if(unknown_checks!=80) $fatal(1,"unknown coverage missing");
`endif
    $display("MULTIPLIER_EQUIVALENCE_PASS steps=%0d unknown_checks=%0d",steps,unknown_checks);
    $finish;
  end
endmodule
