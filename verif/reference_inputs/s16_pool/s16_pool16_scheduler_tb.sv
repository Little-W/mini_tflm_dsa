module s16_pool16_scheduler_tb #(parameter int DIVIDERS=4);
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0, enable=1, flush=0, start_valid=0, start_ready, average;
  logic [15:0] active, tap_mask;
  logic [7:0] tag;
  logic signed [15:0] amin, amax;
  logic tap_valid=0, tap_ready, tap_last, tap_in_window;
  logic [15:0][15:0] tap_data;
  logic out_valid, out_ready=0, busy, error, last;
  logic [11:0] out_tag;
  logic signed [15:0] data;
  int fd, rc, id, mode, active_int, taps, lo, hi, expect_error;
  int expected [16], valid_int, mask_int, value, result_count, total=0, cycles, first_lane;
  string filename;

  s16_pool16_scheduler #(.p_tag_width(8), .p_dividers(DIVIDERS)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(enable),.i_flush(flush),
    .i_start_valid(start_valid),.o_start_ready(start_ready),.i_average(average),
    .i_active(active),.i_tag(tag),.i_activation_min(amin),.i_activation_max(amax),
    .i_tap_valid(tap_valid),.o_tap_ready(tap_ready),.i_tap_last(tap_last),
    .i_tap_in_window(tap_in_window),.i_tap_mask(tap_mask),.i_tap_data(tap_data),
    .o_valid(out_valid),.i_ready(out_ready),.o_busy(busy),.o_error(error),
    .o_tag(out_tag),.o_last(last),.o_data(data));

  task automatic start_window;
    @(negedge clk);
    start_valid=1; enable=1;
    #1; if (!start_ready) $fatal(1,"窗口配置未准备");
    @(posedge clk); #1; @(negedge clk); start_valid=0;
  endtask
  task automatic send_tap;
    bit accepted;
    tap_valid=1;
    do begin
      enable=($urandom_range(0,3)!=0);
      #1; accepted=tap_ready;
      @(posedge clk); #1;
      @(negedge clk);
    end while (!accepted);
    tap_valid=0;
  endtask

  initial begin
    if (!$value$plusargs("VECTORS=%s",filename)) $fatal(1,"缺少向量文件");
    fd=$fopen(filename,"r"); if (fd==0) $fatal(1,"无法打开向量文件");
    repeat(2) @(negedge clk); rst_n=1;
    while (!$feof(fd)) begin
      rc=$fscanf(fd,"%d %d %d %d %d %d %d\n",id,mode,active_int,taps,lo,hi,expect_error);
      if (rc==7) begin
        for (int lane=0;lane<16;lane++) begin
          rc=$fscanf(fd,"%d",expected[lane]); if (rc!=1) $fatal(1,"结果格式错误");
        end
        tag=8'(id); average=1'(mode); active=16'(active_int); amin=16'(lo); amax=16'(hi);
        start_window();
        for (int tap=0;tap<taps;tap++) begin
          rc=$fscanf(fd,"%d %d",valid_int,mask_int); if(rc!=2) $fatal(1,"输入格式错误");
          for (int lane=0;lane<16;lane++) begin
            rc=$fscanf(fd,"%d",value); if(rc!=1) $fatal(1,"通道格式错误");
            tap_data[lane]=16'(value);
          end
          tap_mask=16'(mask_int); tap_in_window=1'(valid_int); tap_last=(tap==taps-1);
          send_tap();
        end
        result_count=0; cycles=0; out_ready=0; first_lane=0;
        for (int lane=15;lane>=0;lane--) if (active[lane]) first_lane=lane;
        while (!out_valid) begin
          enable=($urandom_range(0,3)!=0);
          @(posedge clk); #1; @(negedge clk);
          cycles++; if(cycles>2000) $fatal(1,"等待结果超时");
        end
        for (int lane=0;lane<16;lane++) begin
          if ((active[lane] && expect_error==0) || (expect_error!=0 && lane==0)) begin
            logic [11:0] hold_tag;
            logic signed [15:0] hold_data;
            logic hold_error, hold_last;
            while (!out_valid) @(negedge clk);
            hold_tag=out_tag; hold_data=data; hold_error=error; hold_last=last;
            repeat(2) begin
              enable=1'($urandom); out_ready=0;
              @(posedge clk); #1;
              if (!out_valid || out_tag!==hold_tag || data!==hold_data || error!==hold_error || last!==hold_last)
                $fatal(1,"输出背压时不稳定");
              @(negedge clk);
            end
            if (out_tag[11:4]!==8'(id) || out_tag[3:0]!==4'(expect_error!=0 ? first_lane : lane) || error!==1'(expect_error))
              $fatal(1,"结果标签或错误不一致 case=%0d lane=%0d",id,lane);
            if (expect_error==0 && data!==16'(expected[lane]))
              $fatal(1,"NMSIS 数值不一致 case=%0d lane=%0d expected=%0d got=%0d",id,lane,expected[lane],data);
            if (last !== 1'(expect_error!=0 || ((active >> (lane+1)) == 0)))
              $fatal(1,"末通道标记错误");
            out_ready=1; @(posedge clk); #1; @(negedge clk); out_ready=0;
            result_count++;
          end
        end
        if (busy || out_valid || result_count==0) $fatal(1,"结果未完整结束");
        total++;
      end else if (rc!=-1) $fatal(1,"头部格式错误");
    end
    if (total!=320) $fatal(1,"用例数量错误 %0d",total);
    // 收集和输出阶段的清除均撤销当前窗口。
    tag=8'h55; average=1; active='1; amin=-32768; amax=32767;
    start_window(); @(negedge clk); enable=0; flush=1;
    @(posedge clk); #1; if(busy || out_valid) $fatal(1,"清除未取消收集");
    @(negedge clk); flush=0; enable=1;
    // 正在求平均时清除，随后重新提交并检查完整结果。
    active=16'h0001; tag=8'h56; average=1;
    start_window(); tap_mask=1; tap_data='0; tap_data[0]=16'd6;
    tap_in_window=1; tap_last=1; send_tap();
    enable=1; repeat(6) @(negedge clk); enable=0; flush=1;
    @(posedge clk); #1; if(busy || out_valid) $fatal(1,"清除未取消除法");
    @(negedge clk); flush=0; enable=1;
    tag=8'h57; start_window();
    for(int tap=0;tap<256;tap++) begin
      tap_mask=1; tap_data[0]=16'd6; tap_in_window=1; tap_last=(tap==255); send_tap();
    end
    enable=1; while(!out_valid) @(negedge clk);
    if(error || data!==16'sd6 || out_tag!==12'h570 || !last) $fatal(1,"最大窗口结果错误");
    // 待接收结果在清除后不得继续输出。
    flush=1; #1; if(out_valid) $fatal(1,"清除期间输出仍有效");
    @(posedge clk); #1; if(busy) $fatal(1,"清除未取消待接收结果");
    @(negedge clk); flush=0; tag=8'h58; enable=1;
    start_window();
    for(int tap=0;tap<257;tap++) begin
      tap_mask=1; tap_data[0]=16'd6; tap_in_window=1; tap_last=(tap==256); send_tap();
    end
    enable=1; while(!out_valid) @(negedge clk);
    if(!error || !last || out_tag!==12'h580) $fatal(1,"窗口计数越界未报错");
    out_ready=1; @(posedge clk); #1; @(negedge clk); out_ready=0;
    $display("NMSIS 池化逐通道与调度测试通过：%0d 个窗口",total);
    $finish;
  end
endmodule
