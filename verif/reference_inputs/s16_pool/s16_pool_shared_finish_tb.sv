module s16_pool_shared_finish_tb #(parameter int DIVIDERS=4);
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0, enable=1, flush=0, in_valid=0, in_ready, average;
  logic signed [31:0] input_value;
  logic [8:0] valid_taps;
  logic signed [15:0] amin, amax, data;
  logic [11:0] tag, out_tag;
  logic out_valid, out_ready=0, busy, error;
  int fd,rc,id,mode,active,taps,lo,hi,expected_error;
  int expected[16], sum[16], max_value[16], valid_int, mask_int, value;
  int per_lane_count[16], total=0, skipped=0, sent, received, needed, send_lane, receive_lane, cycles;
  bit common_window, in_fire, out_fire, was_stalled;
  logic [11:0] hold_tag;
  logic signed [15:0] hold_data;
  logic hold_error;
  string filename;

  s16_pool_shared_finish #(.p_tag_width(12),.p_dividers(DIVIDERS)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(enable),.i_flush(flush),
    .i_valid(in_valid),.o_ready(in_ready),.i_average(average),.i_value(input_value),
    .i_valid_taps(valid_taps),.i_activation_min(amin),.i_activation_max(amax),.i_tag(tag),
    .o_valid(out_valid),.i_ready(out_ready),.o_busy(busy),.o_data(data),.o_tag(out_tag),.o_error(error));

  initial begin
    if (!$value$plusargs("VECTORS=%s",filename)) $fatal(1,"缺少向量文件");
    fd=$fopen(filename,"r"); if(fd==0) $fatal(1,"无法打开向量文件");
    repeat(2) @(negedge clk); rst_n=1;
    while (!$feof(fd)) begin
      rc=$fscanf(fd,"%d %d %d %d %d %d %d\n",id,mode,active,taps,lo,hi,expected_error);
      if(rc==7) begin
        for(int lane=0;lane<16;lane++) begin
          rc=$fscanf(fd,"%d",expected[lane]); if(rc!=1) $fatal(1,"结果格式错误");
          sum[lane]=0; max_value[lane]=-32768; per_lane_count[lane]=0;
        end
        common_window=1;
        for(int tap=0;tap<taps;tap++) begin
          rc=$fscanf(fd,"%d %d",valid_int,mask_int); if(rc!=2) $fatal(1,"输入格式错误");
          if(valid_int!=0 && (mask_int & active)!=0 && (mask_int & active)!=active) common_window=0;
          for(int lane=0;lane<16;lane++) begin
            rc=$fscanf(fd,"%d",value); if(rc!=1) $fatal(1,"通道格式错误");
            if(valid_int!=0 && ((mask_int>>lane)&1)!=0 && ((active>>lane)&1)!=0) begin
              sum[lane]+=value; if(value>max_value[lane]) max_value[lane]=value; per_lane_count[lane]++;
            end
          end
        end
        if(common_window) begin
          average=1'(mode); amin=16'(lo); amax=16'(hi);
          needed=0; send_lane=0; receive_lane=0; sent=0; received=0; cycles=0; was_stalled=0;
          for(int lane=0;lane<16;lane++) if(((active>>lane)&1)!=0) needed++;
          if(expected_error!=0) needed=1;
          while(received<needed) begin
            @(negedge clk);
            enable=($urandom_range(0,7)!=0); out_ready=($urandom_range(0,3)!=0);
            if(sent<needed) begin
              if(expected_error!=0) send_lane=0;
              else while(send_lane<16 && ((active>>send_lane)&1)==0) send_lane++;
              in_valid=1;
              input_value=(mode!=0) ? sum[send_lane] : max_value[send_lane];
              valid_taps=expected_error!=0 ? 0 : 9'(per_lane_count[send_lane]);
              tag={8'(id),4'(send_lane)};
            end else in_valid=0;
            #1;
            if(was_stalled && (!out_valid || out_tag!==hold_tag || data!==hold_data || error!==hold_error))
              $fatal(1,"结果背压时发生变化");
            was_stalled=out_valid && !out_ready;
            hold_tag=out_tag; hold_data=data; hold_error=error;
            in_fire=in_valid && in_ready; out_fire=out_valid && out_ready;
            if(out_fire) begin
              if(expected_error!=0) receive_lane=0;
              else while(receive_lane<16 && ((active>>receive_lane)&1)==0) receive_lane++;
              if(out_tag!=={8'(id),4'(receive_lane)} || error!==1'(expected_error))
                $fatal(1,"输出标签或错误不一致 case=%0d",id);
              if(expected_error==0 && data!==16'(expected[receive_lane]))
                $fatal(1,"NMSIS 数值不一致 case=%0d lane=%0d",id,receive_lane);
            end
            @(posedge clk); #1;
            if(in_fire) begin sent++; send_lane++; end
            if(out_fire) begin received++; receive_lane++; end
            cycles++; if(cycles>3000) $fatal(1,"请求处理超时");
          end
          @(negedge clk); in_valid=0; out_ready=0;
          total++;
        end else skipped++;
      end else if(rc!=-1) $fatal(1,"头部格式错误");
    end
    if(total<200 || total+skipped!=320 || busy) $fatal(1,"用例数量或排空错误");
    // 计算期间清除所有在途请求，随后允许新窗口进入。
    @(negedge clk); average=1; input_value=123; valid_taps=3; in_valid=1; enable=1; tag=12'h123;
    #1; if(!in_ready) $fatal(1,"输入未准备");
    @(posedge clk); #1; @(negedge clk); in_valid=0; enable=0; flush=1;
    @(posedge clk); #1; if(busy || out_valid) $fatal(1,"清除未取消请求");
    @(negedge clk); flush=0; enable=1;
    $display("NMSIS 共享状态池化通过：%0d 窗口，跳过非共享掩码 %0d",total,skipped);
    $finish;
  end
endmodule
