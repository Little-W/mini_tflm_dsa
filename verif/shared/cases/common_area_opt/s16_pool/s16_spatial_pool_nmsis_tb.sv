module s16_spatial_pool_nmsis_tb;
  logic clk=0; always #5 clk=!clk;
  logic rst_n=0,enable=1,flush=0,task_active=1,global_pool=0,fallback;
  logic request=0,response=0,response_last=0,consume=0,consume_allow,task_error;
  logic [31:0] position=0,col=0;
  logic [15:0] active=0;
  logic [7:0] mask=0;
  logic start=0,start_ready,average=0;
  logic [8:0] taps=0;
  logic signed [15:0] amin=0,amax=0,data;
  logic [3:0] read_index;
  logic signed [31:0] acc[16];
  logic valid,ready=0,last,error,busy;
  logic [4:0] out_tag;
  int fd,rc,id,mode,active_int,ntap,lo,hi,expected_error,value,total=0,skipped=0;
  int expected[16],sum[16],maximum[16],tap_valid[9],tap_mask[9],count,cycles,first_lane;
  bit common_window;
  string filename;
  s16_spatial_pool_control dut (
    .clk(clk),.rst_n(rst_n),.i_enable(enable),.i_flush(flush),.i_task_active(task_active),
    .i_global_pool(global_pool),.o_software_fallback(fallback),.i_request_fire(request),
    .i_request_slot(2'd0),.i_request_position(position),.i_request_active(active),
    .i_response_fire(response),.i_response_slot(2'd0),.i_response_column(col),.i_response_mask(mask),
    .i_response_last(response_last),.i_response_error(1'b0),.i_consume_fire(consume),
    .i_consume_slot(2'd0),.i_consume_position(position),.o_consume_allow(consume_allow),
    .o_task_error(task_error),.i_finish_start_valid(start),.o_finish_start_ready(start_ready),
    .i_finish_active(active),.i_average(average),.i_valid_taps(taps),.i_activation_min(amin),
    .i_activation_max(amax),.i_window_tag(1'b1),.o_acc_read_index(read_index),
    .i_acc_read_data(acc[read_index]),.o_valid(valid),.i_ready(ready),.o_data(data),
    .o_tag(out_tag),.o_last(last),.o_error(error),.o_busy(busy));
  initial begin
    if(!$value$plusargs("VECTORS=%s",filename)) $fatal(1,"缺少向量文件");
    fd=$fopen(filename,"r");if(fd==0) $fatal(1,"无法打开向量文件");
    repeat(2) @(negedge clk);rst_n=1;
    while(!$feof(fd)) begin
      rc=$fscanf(fd,"%d %d %d %d %d %d %d\n",id,mode,active_int,ntap,lo,hi,expected_error);
      if(rc==7) begin
        for(int lane=0;lane<16;lane++) begin
          rc=$fscanf(fd,"%d",expected[lane]);if(rc!=1) $fatal(1,"结果格式错误");
          sum[lane]=0;maximum[lane]=-32768;
        end
        common_window=1;count=0;
        for(int tap=0;tap<ntap;tap++) begin
          rc=$fscanf(fd,"%d %d",tap_valid[tap],tap_mask[tap]);if(rc!=2) $fatal(1,"输入格式错误");
          if(tap_valid[tap]!=0 && (tap_mask[tap] & active_int)!=0 && (tap_mask[tap] & active_int)!=active_int)
            common_window=0;
          if(tap_valid[tap]!=0 && active_int!=0 && (tap_mask[tap] & active_int)==active_int) count++;
          for(int lane=0;lane<16;lane++) begin
            rc=$fscanf(fd,"%d",value);if(rc!=1) $fatal(1,"通道格式错误");
            if(tap_valid[tap]!=0 && ((tap_mask[tap]>>lane)&1)!=0 && ((active_int>>lane)&1)!=0) begin
              sum[lane]+=value;if(value>maximum[lane]) maximum[lane]=value;
            end
          end
        end
        if(common_window) begin
          position=32'(id);active=16'(active_int);average=1'(mode);taps=9'(count);amin=16'(lo);amax=16'(hi);
          for(int lane=0;lane<16;lane++) acc[lane]=(mode!=0) ? sum[lane] : maximum[lane];
          for(int tap=0;tap<ntap;tap++) begin
            if(tap_valid[tap]!=0 && active_int!=0 && (tap_mask[tap] & active_int)==active_int) begin
              @(negedge clk);request=1;@(posedge clk);#1;@(negedge clk);request=0;
              if((active_int & 255)!=0) begin
                response=1;col=0;mask=8'(active_int);response_last=(active_int & 65280)==0;
                @(posedge clk);#1;@(negedge clk);response=0;response_last=0;
              end
              if((active_int & 65280)!=0) begin
                response=1;col=8;mask=8'(active_int>>8);response_last=1;
                @(posedge clk);#1;@(negedge clk);response=0;response_last=0;
              end
              cycles=0;while(!consume_allow) begin @(negedge clk);cycles++;if(cycles>10) $fatal(1,"覆盖结果超时"); end
              consume=1;@(posedge clk);#1;@(negedge clk);consume=0;
            end
          end
          first_lane=0;for(int lane=15;lane>=0;lane--) if(active[lane]) first_lane=lane;
          @(negedge clk);start=1;#1;if(!start_ready) $fatal(1,"完成请求未准备");
          @(posedge clk);#1;@(negedge clk);start=0;
          for(int lane=0;lane<16;lane++) if((expected_error==0 && active[lane]) || (expected_error!=0 && lane==0)) begin
            cycles=0;while(!valid) begin @(negedge clk);cycles++;if(cycles>1000) $fatal(1,"完成结果超时"); end
            repeat(2) begin
              if(error!==1'(expected_error) || out_tag!=={1'b1,4'(expected_error!=0 ? first_lane : lane)} ||
                 last!==1'(expected_error!=0 || ((active>> (lane+1))==0)) ||
                 (expected_error==0 && data!==16'(expected[lane])))
                $fatal(1,"NMSIS 不一致 case=%0d lane=%0d",id,lane);
              @(negedge clk);
            end
            ready=1;@(posedge clk);#1;@(negedge clk);ready=0;
          end
          if(busy || task_error) $fatal(1,"窗口结束状态错误");
          total++;
        end else begin
          bit issued;
          issued=0;position=32'(id);active=16'(active_int);
          for(int tap=0;tap<ntap;tap++) begin
            if(!issued && tap_valid[tap]!=0 && (tap_mask[tap] & active_int)!=0 &&
               (tap_mask[tap] & active_int)!=active_int) begin
              @(negedge clk);request=1;@(posedge clk);#1;@(negedge clk);request=0;
              if((tap_mask[tap]&255)!=0) begin
                response=1;col=0;mask=8'(tap_mask[tap]);response_last=(tap_mask[tap]&65280)==0;
                @(posedge clk);#1;@(negedge clk);response=0;response_last=0;
              end
              if((tap_mask[tap]&65280)!=0) begin
                response=1;col=8;mask=8'(tap_mask[tap]>>8);response_last=1;
                @(posedge clk);#1;@(negedge clk);response=0;response_last=0;
              end
              cycles=0;while(!task_error) begin @(negedge clk);cycles++;if(cycles>10) $fatal(1,"部分响应未报错"); end
              #1;if(start_ready || consume_allow) $fatal(1,"部分响应未阻止执行");
              @(negedge clk);flush=1;@(posedge clk);#1;@(negedge clk);flush=0;
              issued=1;
            end
          end
          if(!issued) $fatal(1,"缺少部分响应测试");
          skipped++;
        end
      end else if(rc!=-1) $fatal(1,"头部格式错误");
    end
    if(total<200 || total+skipped!=320) $fatal(1,"用例数量错误");
    $display("空间预取及通道完成对照 NMSIS 通过：%0d 个窗口，拒绝 %0d 个非共享掩码窗口",total,skipped);
    $finish;
  end
endmodule
