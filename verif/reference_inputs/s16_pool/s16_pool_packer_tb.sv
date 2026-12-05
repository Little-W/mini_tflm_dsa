module s16_pool_packer_tb;
  logic clk=0; always #5 clk=!clk;
  logic rst_n=0,flush=0,request=0,response=0,response_last=0,consume=0,consume_allow,task_error;
  logic [15:0] active;
  logic [31:0] col,position=0,base;
  logic [7:0] mask;
  logic start=0,start_ready,valid,ready,last,error,busy,fallback;
  logic [3:0] index;
  logic signed [31:0] accum[16];
  logic signed [15:0] data;
  logic [4:0] tag;
  logic pack_start=0,pack_ready,write_valid,write_ready,write_last,write_done,write_busy,write_fault;
  logic [31:0] write_addr;
  logic [63:0] write_data;
  logic [7:0] write_mask;
  int signed expected[16];
  bit seen[32];
  s16_spatial_pool_control dut (
    .clk(clk),.rst_n(rst_n),.i_enable(1'b1),.i_flush(flush),.i_task_active(1'b1),.i_global_pool(1'b0),
    .o_software_fallback(fallback),.i_request_fire(request),.i_request_slot(2'd0),.i_request_position(position),
    .i_request_active(active),.i_response_fire(response),.i_response_slot(2'd0),.i_response_column(col),
    .i_response_mask(mask),.i_response_last(response_last),.i_response_error(1'b0),.i_consume_fire(consume),
    .i_consume_slot(2'd0),.i_consume_position(position),.o_consume_allow(consume_allow),.o_task_error(task_error),
    .i_finish_start_valid(start),.o_finish_start_ready(start_ready),.i_finish_active(active),.i_average(1'b1),
    .i_valid_taps(9'd2),.i_activation_min(-16'sd32768),.i_activation_max(16'sd32767),.i_window_tag(1'b0),
    .o_acc_read_index(index),.i_acc_read_data(accum[index]),.o_valid(valid),.i_ready(ready),
    .o_data(data),.o_tag(tag),.o_last(last),.o_error(error),.o_busy(busy));
  s16_output_packer packer (
    .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_start(pack_start),.i_base(base),.i_count(5'($countones(active))),
    .i_data_valid(valid && !error),.o_data_ready(pack_ready),.i_channel({1'b0,tag[3:0]}),.i_data(data),
    .o_write_valid(write_valid),.i_write_ready(write_ready),.o_write_addr(write_addr),.o_write_data(write_data),
    .o_write_mask(write_mask),.o_write_last(write_last),.o_done(write_done),.o_busy(write_busy),.o_fault(write_fault));
  assign ready=pack_ready;
  initial begin
    base=0;active=0;col=0;mask=0;write_ready=0;
    for(int lane=0;lane<16;lane++) begin expected[lane]=lane*237-1400;accum[lane]=expected[lane]*2; end
    repeat(2) @(negedge clk);rst_n=1;
    for(int count=1;count<=16;count++) for(int offset=0;offset<8;offset+=2) begin
      int cycles;
      active=16'((32'd1<<count)-1);base=32'h1000+32'(offset);position++;
      for(int byte_index=0;byte_index<32;byte_index++) seen[byte_index]=0;
      @(negedge clk);request=1;@(posedge clk);#1;@(negedge clk);request=0;
      response=1;col=0;mask=8'(active);response_last=count<=8;
      @(posedge clk);#1;@(negedge clk);response=0;response_last=0;
      if(count>8) begin
        response=1;col=8;mask=8'(active>>8);response_last=1;
        @(posedge clk);#1;@(negedge clk);response=0;response_last=0;
      end
      cycles=0;while(!consume_allow) begin @(negedge clk);cycles++;if(cycles>10) $fatal(1,"等待输入槽位超时"); end
      consume=1;@(posedge clk);#1;@(negedge clk);consume=0;
      start=1;pack_start=1;#1;if(!start_ready || write_busy) $fatal(1,"写出未准备");
      @(posedge clk);#1;@(negedge clk);start=0;pack_start=0;cycles=0;
      while(!write_done) begin
        write_ready=($urandom_range(0,3)!=0);#1;
        if(task_error || error || write_fault) $fatal(1,"写出阶段发生错误");
        if(write_valid && write_ready) begin
          for(int byte_index=0;byte_index<8;byte_index++) if(write_mask[byte_index]) begin
            int absolute_offset,channel,byte_in_channel;
            logic [15:0] expected_half;
            absolute_offset=int'(write_addr+32'(byte_index)-base);
            if(absolute_offset<0 || absolute_offset>=count*2 || seen[absolute_offset]) $fatal(1,"写入位置错误");
            channel=absolute_offset/2;byte_in_channel=absolute_offset%2;expected_half=16'(expected[channel]);
            if(write_data[byte_index*8+:8] !== expected_half[byte_in_channel*8+:8]) $fatal(1,"写入数据错误");
            seen[absolute_offset]=1;
          end
        end
        @(posedge clk);#1;if(write_done) break;@(negedge clk);
        cycles++;if(cycles>2000) $fatal(1,"等待写出超时");
      end
      for(int byte_index=0;byte_index<count*2;byte_index++) if(!seen[byte_index]) $fatal(1,"缺少写入字节");
      @(negedge clk);write_ready=0;
    end
    $display("空间池化控制和真实结果打包器：64种通道数及地址组合通过");
    $finish;
  end
endmodule
