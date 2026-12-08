`timescale 1ns/1ps
module requant_control_tb;
  logic clk=0,rst_n=0,en=0,clear=0,valid=0,lane_enable=1,wide=0,s16=0;
  logic signed [31:0] value=1,multiplier=32'sh40000000,minimum=-32768,maximum=32767;
  logic signed [63:0] wide_value=0;
  logic signed [6:0] shift=0;
  logic [6:0] amount=15;
  wire out_valid,out_error;
  wire signed [7:0] result8;
  wire signed [15:0] result16;
  logic [6:0] expected_valid=0,expected_error=0,expected_lane=0;
  int errors_seen=0,disabled_seen=0,stalls=0,clears=0,checked=0;
  always #5 clk=~clk;
  requant_compute_lane dut(.clk,.rst_n,.i_en(en),.i_clear(clear),.i_valid(valid),.i_lane_enable(lane_enable),
    .i_value(value),.i_wide_mode(wide),.i_wide_value(wide_value),.i_wide_shift(shift),
    .i_multiplier(multiplier),.i_factor_multiplier(multiplier),.i_amount(amount),.i_s16(s16),
    .i_dst_offset(32'sd0),.i_activation_min(minimum),.i_activation_max(maximum),
    .o_valid(out_valid),.o_wide_error(out_error),.o_s8(result8),.o_s16(result16));
  initial begin
    repeat(3) @(negedge clk);rst_n=1;
    for(int n=0;n<20000;n++)begin
      @(negedge clk);
      clear=(n%1009==0);en=($urandom_range(0,4)!=0);valid=($urandom_range(0,3)!=0);
      wide=($urandom_range(0,1)!=0);s16=wide;lane_enable=($urandom_range(0,5)!=0);
      minimum=-32768;maximum=32767;value=$signed($urandom);wide_value=$signed($urandom_range(0,10000));
      case(n%8)
        0:shift=-32; 1:shift=-31; 2:shift=7; 3:shift=8;
        4:begin shift=0;minimum=1;maximum=-1;end
        5:begin shift=0;wide_value=64'sh0000800000000000;end
        6:begin shift=0;wide_value=-64'sh0000800000000000;end
        default:shift=0;
      endcase
      @(posedge clk);
      if(clear)begin expected_valid=0;expected_error=0;expected_lane=0;clears++;end
      else if(en)begin
        expected_valid={expected_valid[5:0],valid};
        expected_error={expected_error[5:0],valid && wide &&
          ((wide_value[63:47]!={17{wide_value[47]}}) || shift < -31 || shift > 7 || minimum>maximum)};
        expected_lane={expected_lane[5:0],valid && lane_enable};
      end else stalls++;
      #1;
      if(out_valid!==expected_valid[6] || out_error!==expected_error[6])
        $fatal(1,"control mismatch n=%0d valid=%b/%b error=%b/%b",n,out_valid,expected_valid[6],out_error,expected_error[6]);
      if(out_valid && (out_error || !expected_lane[6]))begin
        if(result8!==0 || result16!==0)$fatal(1,"disabled or erroneous output nonzero n=%0d",n);
        if(out_error) errors_seen++;else disabled_seen++;
      end
      checked++;
    end
    if(errors_seen<100 || disabled_seen<100 || stalls<100 || clears<10)$fatal(1,"coverage incomplete");
    $display("REQUANT_CONTROL_PASS cycles=%0d errors=%0d disabled=%0d stalls=%0d clears=%0d",checked,errors_seen,disabled_seen,stalls,clears);$finish;
  end
  initial begin #500000;$fatal(1,"timeout");end
endmodule
