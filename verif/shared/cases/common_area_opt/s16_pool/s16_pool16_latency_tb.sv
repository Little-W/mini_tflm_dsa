module s16_pool16_latency_tb #(parameter int DIVIDERS=4);
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0, start_valid=0, start_ready, tap_valid=0, tap_ready, out_valid;
  logic busy,error,last;
  logic [11:0] tag;
  logic signed [15:0] data;
  logic [15:0][15:0] values;
  int cycle=0, last_tap_cycle, first_result_cycle, last_result_cycle, outputs=0;
  s16_pool16_scheduler #(.p_tag_width(8), .p_dividers(DIVIDERS)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(1'b1),.i_flush(1'b0),
    .i_start_valid(start_valid),.o_start_ready(start_ready),.i_average(1'b1),
    .i_active(16'hffff),.i_tag(8'h12),.i_activation_min(-16'sd32768),
    .i_activation_max(16'sd32767),.i_tap_valid(tap_valid),.o_tap_ready(tap_ready),
    .i_tap_last(1'b1),.i_tap_in_window(1'b1),.i_tap_mask(16'hffff),.i_tap_data(values),
    .o_valid(out_valid),.i_ready(1'b1),.o_busy(busy),.o_error(error),
    .o_tag(tag),.o_last(last),.o_data(data));
  always @(posedge clk) begin
    cycle++;
    if (tap_valid && tap_ready) last_tap_cycle=cycle;
    if (out_valid) begin
      if(outputs==0) first_result_cycle=cycle;
      if(error || data!==16'sd7 || tag[3:0]!==4'(outputs) || last!==(outputs==15))
        $fatal(1,"吞吐测试输出错误");
      outputs++;
      if(last) last_result_cycle=cycle;
    end
  end
  initial begin
    values={16{16'd7}};
    repeat(2) @(negedge clk); rst_n=1; start_valid=1;
    @(negedge clk); start_valid=0; tap_valid=1;
    @(negedge clk); tap_valid=0;
    wait(outputs==16); @(negedge clk);
    $display("POOL16_LATENCY dividers=%0d first=%0d last=%0d",DIVIDERS,first_result_cycle-last_tap_cycle,last_result_cycle-last_tap_cycle);
    $finish;
  end
endmodule
