module tb_shared_dw #(parameter int LANES=2);
  localparam int VLEN=16;
  logic clk=0,rst_n=0,init=0,dw_enable=0,dw_valid=0,dw_ready,dw_tag=0,dw_out_valid,dw_out_tag;
  logic dw_cancelled;logic [1:0] dw_cancelled_mask;
  logic s16_valid=0,s16_ready,s16_flush=0,s16_idle,s16_rsp_valid,s16_rsp_ready=0,s16_error,s16_cancelled;
  logic [4:0] s16_tag=0,s16_rsp_tag,s16_cancelled_tag;
  logic [31:0] s16_cancelled_mask;
  logic signed [63:0] s16_value=0;
  logic signed [31:0] s16_multiplier=0;
  logic signed [6:0] s16_shift=0;
  logic signed [15:0] s16_min=-32768,s16_max=32767,s16_data;
  logic group_start=0,group_waiting=0,group_ready,in_valid=0,out_valid,out_tile_done;
  logic [VLEN-1:0] mask=0;
  logic signed [31:0] values[VLEN],multipliers[VLEN],conv_values[VLEN];
  logic [5:0] shifts[VLEN];
  logic signed [7:0] output_values[VLEN];
  logic signed [15:0] output_s16[VLEN];
  logic signed [31:0] offset=3,minimum=-100,maximum=100;
  int expected[VLEN],accepted=0,returned=0;
  int clock_count=0,s16_latency=-1;
  always #5 clk=!clk;
  always @(posedge clk) clock_count++;
  vec_requant #(.VLEN(VLEN),.p_compute_lanes(LANES),.p_input_rows(16),.MAX_IA_REUSE(1),
      .ENABLE_PER_CHANNEL(0),.ENABLE_IS_MODE(0)) dut (
    .clk(clk),.rst_n(rst_n),.init_cfg(init),.cfg_per_channel(1'b0),.cfg_dataflow_mode(1'b0),.cfg_s16(1'b0),
    .activation_min_in(-32'sd128),.activation_max_in(32'sd127),.dst_offset_in(32'sd0),
    .multiplier_in(32'sh40000000),.shift_in(32'sd1),.k(32'd16),.m(32'd16),.ia_reuse_num_in(32'd1),
    .load_quant_req(),.load_quant_granted(1'b0),.quant_params_valid(),
    .dma_start(),.dma_is_write(),.dma_linear_read_mode(),.dma_base_addr(),
    .dma_row_stride(),.dma_rows_to_read(),.dma_burst_len_m1(),.dma_slot_id(),
    .dma_use_16bits(),.dma_lhs_zp(),.dma_raw_data('0),.dma_raw_valid(1'b0),
    .i_group_start(group_start),.i_group_waiting(group_waiting),.i_group_rows(32'd1),.o_group_ready(group_ready),
    .i_dw_enable(dw_enable),.i_dw_valid(dw_valid),.o_dw_ready(dw_ready),.i_dw_tag(dw_tag),
    .i_dw_accumulator(values),.i_dw_multiplier(multipliers),.i_dw_right(shifts),.i_dw_mask(mask),
    .i_dw_offset(offset),.i_dw_minimum(minimum),.i_dw_maximum(maximum),.o_dw_valid(dw_out_valid),.o_dw_tag(dw_out_tag),
    .o_dw_cancelled(dw_cancelled),.o_dw_cancelled_mask(dw_cancelled_mask),
    .i_s16_req_valid(s16_valid),.i_s16_flush(s16_flush),.o_s16_req_ready(s16_ready),.o_s16_idle(s16_idle),
    .i_s16_req_tag(s16_tag),.i_s16_req_value(s16_value),.i_s16_req_multiplier(s16_multiplier),.i_s16_req_shift(s16_shift),
    .i_s16_req_minimum(s16_min),.i_s16_req_maximum(s16_max),.o_s16_rsp_valid(s16_rsp_valid),.i_s16_rsp_ready(s16_rsp_ready),
    .o_s16_rsp_tag(s16_rsp_tag),.o_s16_rsp_data(s16_data),.o_s16_rsp_error(s16_error),
    .o_s16_cancelled(s16_cancelled),.o_s16_cancelled_tag(s16_cancelled_tag),
    .o_s16_cancelled_mask(s16_cancelled_mask),
    .in_valid(in_valid),.in_tile_done(1'b1),.in_vec_s32(conv_values),.out_valid(out_valid),
    .out_tile_done(out_tile_done),.out_vec_s8(output_values),.out_vec_s16(output_s16),
    .quant_multiplier_lane(),.quant_shift_lane());
  task automatic configure;
    @(negedge clk);init=1;@(posedge clk);#1;@(negedge clk);init=0;
  endtask
  task automatic request_s16(input logic [4:0] tag,input longint signed input_value,input int signed coefficient,
      input int signed shift_value,input int signed expected_value,input bit expected_error,
      input shortint signed lower,input shortint signed upper);
    int accepted_cycle;
    @(negedge clk);dw_valid=0;s16_valid=1;s16_tag=tag;s16_value=input_value;
    s16_multiplier=coefficient;s16_shift=7'(shift_value);s16_min=lower;s16_max=upper;s16_rsp_ready=0;
    while(!s16_ready) @(negedge clk);
    @(posedge clk);#1;accepted_cycle=clock_count;@(negedge clk);s16_valid=0;
    s16_tag=~tag;s16_value=0;s16_multiplier=0;s16_shift=0;s16_min=0;s16_max=0;
    while(!s16_rsp_valid) @(negedge clk);
    if(s16_latency<0) s16_latency=clock_count-accepted_cycle;
    repeat(3) begin
      if(s16_idle || group_ready || s16_rsp_tag!==tag || s16_error!==expected_error ||
          s16_data!==16'(expected_value)) $fatal(1,"S16结果或背压保持错误 tag=%0d data=%0d error=%0d",s16_rsp_tag,s16_data,s16_error);
      @(negedge clk);
    end
    s16_rsp_ready=1;@(posedge clk);#1;@(negedge clk);s16_rsp_ready=0;
    if(!s16_idle || s16_rsp_valid) $fatal(1,"S16结果接收后未释放");
  endtask
  task automatic stream_s16(input bit with_stalls);
    int sent,received,cycles,expected_value,handshakes;
    logic stalled;
    logic [4:0] saved_tag;
    logic signed [15:0] saved_data;
    sent=0;received=0;cycles=0;handshakes=0;stalled=0;
    while(received<24) begin
      @(negedge clk);cycles++;if(cycles>1000) $fatal(1,"连续请求未完成");
      s16_rsp_ready=!with_stalls || (cycles%7)<4;
      s16_valid=(sent<24);s16_tag=5'(sent);s16_value=sent*2-20;
      s16_multiplier=32'sh40000000;s16_shift=1;s16_min=-10;s16_max=20;
      #1;
      if(stalled && (!s16_rsp_valid || s16_rsp_tag!==saved_tag || s16_data!==saved_data))
        $fatal(1,"连续请求的背压保持错误");
      stalled=s16_rsp_valid && !s16_rsp_ready;
      if(stalled) begin saved_tag=s16_rsp_tag;saved_data=s16_data;end
      if(s16_rsp_valid && s16_rsp_ready) begin
        expected_value=received*2-20;
        if(expected_value< -10) expected_value=-10;
        if(expected_value>20) expected_value=20;
        if(s16_rsp_tag!==5'(received) || s16_error || s16_data!==16'(expected_value))
          $fatal(1,"连续请求结果错误 idx=%0d tag=%0d data=%0d",received,s16_rsp_tag,s16_data);
        received++;
      end
      if(s16_valid && s16_ready) begin sent++;handshakes++;end
      @(posedge clk);#1;
    end
    @(negedge clk);s16_valid=0;s16_rsp_ready=0;
    if(!s16_idle || handshakes!=24 || cycles>=24*8 || (!with_stalls && cycles>32))
      $fatal(1,"连续请求吞吐量或排空状态错误");
    $display("S16连续请求通过 lanes=%0d requests=%0d cycles=%0d stalls=%0d",LANES,handshakes,cycles,with_stalls);
  endtask
  task automatic cancel_stream;
    logic [31:0] expected_mask;
    expected_mask='0;s16_rsp_ready=0;
    for(int index=0;index<5;index++) begin
      @(negedge clk);s16_valid=1;s16_tag=5'(index+3);s16_value=64'(index);s16_multiplier=32'sh40000000;
      s16_shift=1;s16_min=-32768;s16_max=32767;#1;
      if(!s16_ready) $fatal(1,"连续取消测试未能接收请求");
      expected_mask[index+3]=1'b1;
      @(posedge clk);#1;
    end
    @(negedge clk);s16_valid=0;s16_flush=1;
    @(posedge clk);#1;
    if(!s16_cancelled || s16_cancelled_mask!==expected_mask || !s16_idle || s16_rsp_valid)
      $fatal(1,"多个在途请求的取消标签错误");
    @(negedge clk);s16_flush=0;
    repeat(12) begin @(negedge clk);if(s16_rsp_valid) $fatal(1,"取消后出现旧结果");end
  endtask
  task automatic cancel_after_error;
    int completed;
    logic [31:0] expected_mask;
    completed=0;s16_rsp_ready=0;
    for(int index=0;index<5;index++) begin
      @(negedge clk);s16_valid=1;s16_tag=5'(index);s16_value=(index==2) ? 64'sh0000800000000000 : 64'(index);
      s16_multiplier=32'sh40000000;s16_shift=1;s16_min=-32768;s16_max=32767;#1;
      if(!s16_ready) $fatal(1,"异常测试请求未接收");@(posedge clk);#1;
    end
    @(negedge clk);s16_valid=0;s16_rsp_ready=1;
    while(completed<3) begin
      #1;if(s16_rsp_valid) begin
        if(s16_rsp_tag!==5'(completed) || s16_error!==(completed==2)) $fatal(1,"异常响应顺序错误");
        completed++;
      end
      @(posedge clk);#1;@(negedge clk);
    end
    expected_mask=(32'b1<<3)|(32'b1<<4);s16_flush=1;
    @(posedge clk);#1;
    if(!s16_cancelled || s16_cancelled_mask!==expected_mask || !s16_idle) $fatal(1,"异常后未正确取消剩余标签");
    @(negedge clk);s16_flush=0;s16_rsp_ready=0;
    repeat(12) begin @(negedge clk);if(s16_rsp_valid) $fatal(1,"异常取消后出现旧结果");end
  endtask
  task automatic stream_nmsis(input string path);
    logic [63:0] input_values[1024];
    logic [31:0] coefficients[1024];
    logic [6:0] shifts_in[1024];
    logic [15:0] lowers[1024],uppers[1024],results[1024];
    int file,fields,sent,received,cycles;
    file=$fopen(path,"r");if(file==0) $fatal(1,"无法读取连续请求参考数据");
    for(int index=0;index<1024;index++) begin
      fields=$fscanf(file,"%h %h %h %h %h %h\n",input_values[index],coefficients[index],shifts_in[index],
                     lowers[index],uppers[index],results[index]);
      if(fields!=6) $fatal(1,"连续请求参考数据不足");
    end
    $fclose(file);sent=0;received=0;cycles=0;
    while(received<1024) begin
      @(negedge clk);cycles++;if(cycles>6000) $fatal(1,"连续NMSIS请求未完成");
      s16_rsp_ready=($urandom_range(0,4)!=0);s16_valid=(sent<1024);
      if(sent<1024) begin
        s16_tag=5'(sent);s16_value=$signed(input_values[sent]);s16_multiplier=$signed(coefficients[sent]);
        s16_shift=$signed(shifts_in[sent]);s16_min=$signed(lowers[sent]);s16_max=$signed(uppers[sent]);
      end
      #1;
      if(s16_rsp_valid && s16_rsp_ready) begin
        if(s16_rsp_tag!==5'(received) || s16_error || s16_data!==$signed(results[received]))
          $fatal(1,"连续NMSIS结果错误 idx=%0d tag=%0d data=%0d expected=%0d",received,s16_rsp_tag,s16_data,$signed(results[received]));
        received++;
      end
      if(s16_valid && s16_ready) sent++;
      @(posedge clk);#1;
    end
    @(negedge clk);s16_valid=0;s16_rsp_ready=0;
    if(!s16_idle) $fatal(1,"连续NMSIS请求未排空");
    $display("S16连续NMSIS参考通过 lanes=%0d requests=%0d cycles=%0d",LANES,received,cycles);
  endtask
  task automatic mixed_transition;
    bit saw_matrix;
    configure();saw_matrix=0;
    @(negedge clk);dw_enable=0;group_start=1;s16_valid=1;s16_tag=5'h0c;
    s16_value=64'sd4295098368;s16_multiplier=32'sh40008000;s16_shift=-17;
    s16_min=-32768;s16_max=32767;s16_rsp_ready=0;
    for(int lane=0;lane<VLEN;lane++) conv_values[lane]=lane-8;
    #1;if(!group_ready || s16_ready) $fatal(1,"矩阵组预留与S16请求优先级错误");
    @(posedge clk);#1;@(negedge clk);group_start=0;in_valid=1;
    @(posedge clk);#1;@(negedge clk);in_valid=0;
    while(!s16_ready) begin
      if(out_valid) begin
        saw_matrix=1;
        for(int lane=0;lane<VLEN;lane++) if(output_values[lane]!==8'(lane-8)) $fatal(1,"切换前矩阵结果错误");
      end
      @(negedge clk);
    end
    if(!saw_matrix) $fatal(1,"矩阵未排空即允许S16请求");
    @(posedge clk);#1;@(negedge clk);s16_valid=0;
    while(!s16_rsp_valid) @(negedge clk);
    if(s16_error || s16_rsp_tag!==5'h0c || s16_data!==16'sd16384) $fatal(1,"切换时S16结果错误");
    s16_rsp_ready=1;@(posedge clk);#1;@(negedge clk);s16_rsp_ready=0;
    request(202,16'hffff);
    $display("矩阵、S16和S8深度卷积切换通过 lanes=%0d",LANES);
  endtask
  task automatic reserve_during_stream;
    int received,cycles;
    bit matrix_seen;
    received=0;cycles=0;matrix_seen=0;s16_rsp_ready=0;
    for(int index=0;index<5;index++) begin
      @(negedge clk);s16_valid=1;s16_tag=5'(index);s16_value=64'(index);s16_multiplier=32'sh40000000;
      s16_shift=1;s16_min=-32768;s16_max=32767;#1;
      if(!s16_ready) $fatal(1,"测试请求未接收");@(posedge clk);#1;
    end
    @(negedge clk);s16_tag=5'd7;s16_value=7;group_waiting=1;s16_rsp_ready=1;
    while(!group_ready) begin
      #1;if(s16_ready) $fatal(1,"矩阵组等待期间仍接受新S16请求");
      if(s16_rsp_valid && s16_rsp_ready) received++;
      @(posedge clk);#1;@(negedge clk);cycles++;if(cycles>100) $fatal(1,"矩阵组等待超时");
    end
    if(received!=5) $fatal(1,"S16结果未全部交付");
    #1;if(s16_ready) $fatal(1,"矩阵组请求未优先");
    group_start=1;@(posedge clk);#1;@(negedge clk);group_start=0;group_waiting=0;in_valid=1;
    for(int lane=0;lane<VLEN;lane++) conv_values[lane]=lane-8;
    @(posedge clk);#1;@(negedge clk);in_valid=0;
    while(!s16_ready) begin
      if(out_valid) matrix_seen=1;
      @(negedge clk);cycles++;if(cycles>200) $fatal(1,"矩阵组处理超时");
    end
    if(!matrix_seen) $fatal(1,"矩阵组未完成");
    @(posedge clk);#1;@(negedge clk);s16_valid=0;
    while(!s16_rsp_valid) @(negedge clk);
    if(s16_rsp_tag!==5'd7 || s16_data!==16'sd7 || s16_error) $fatal(1,"矩阵组之后的S16结果错误");
    @(posedge clk);#1;@(negedge clk);s16_rsp_ready=0;
    $display("在途S16与矩阵组仲裁通过 lanes=%0d",LANES);
  endtask
  task automatic dw_during_stream;
    int received,cycles;
    bit dw_seen;
    received=0;cycles=0;dw_seen=0;s16_rsp_ready=0;
    for(int index=0;index<5;index++) begin
      @(negedge clk);s16_valid=1;s16_tag=5'(index);s16_value=64'(index);s16_multiplier=32'sh40000000;
      s16_shift=1;s16_min=-32768;s16_max=32767;#1;
      if(!s16_ready) $fatal(1,"测试请求未接收");@(posedge clk);#1;
    end
    @(negedge clk);s16_tag=5'd7;s16_value=7;dw_enable=1;dw_valid=1;dw_tag=1;mask='1;
    offset=0;minimum=-128;maximum=127;s16_rsp_ready=1;
    for(int lane=0;lane<VLEN;lane++) begin values[lane]=lane+1;multipliers[lane]=32'sh40000000;shifts[lane]=30;end
    while(!dw_ready) begin
      #1;if(s16_ready) $fatal(1,"S8请求等待期间仍接受新S16请求");
      if(s16_rsp_valid && s16_rsp_ready) received++;
      @(posedge clk);#1;@(negedge clk);cycles++;if(cycles>100) $fatal(1,"S8请求等待超时");
    end
    if(received!=5) $fatal(1,"S16结果未全部交付");
    @(posedge clk);#1;@(negedge clk);dw_valid=0;
    while(!s16_ready) begin
      if(dw_out_valid) begin
        dw_seen=1;if(dw_out_tag!==1) $fatal(1,"S8请求标签错误");
        for(int lane=0;lane<VLEN;lane++) if(output_values[lane]!==8'(lane+1)) $fatal(1,"S8请求结果错误");
      end
      @(negedge clk);cycles++;if(cycles>200) $fatal(1,"S8请求处理超时");
    end
    if(!dw_seen) $fatal(1,"S8请求未完成");
    @(posedge clk);#1;@(negedge clk);s16_valid=0;
    while(!s16_rsp_valid) @(negedge clk);
    if(s16_rsp_tag!==5'd7 || s16_data!==16'sd7 || s16_error) $fatal(1,"S8请求之后的S16结果错误");
    @(posedge clk);#1;@(negedge clk);s16_rsp_ready=0;
    $display("在途S16与S8深度卷积仲裁通过 lanes=%0d",LANES);
  endtask
  task automatic request(input int number,input logic [15:0] lane_mask);
    int value;
    @(negedge clk);dw_enable=1;dw_valid=1;dw_tag=1'(number);mask=lane_mask;
    offset=3;minimum=-100;maximum=100;
    for(int lane=0;lane<VLEN;lane++) begin
      value=((number*19+lane*37)%401)-200;
      values[lane]=value;multipliers[lane]=32'sh40000000;shifts[lane]=30;
      expected[lane]=!lane_mask[lane] ? 0 : ((value+3 < -100) ? -100 : ((value+3>100) ? 100 : value+3));
    end
    #1;
    while(!dw_ready) @(negedge clk);
    @(posedge clk);#1;accepted++;@(negedge clk);dw_valid=0;
    // 请求一旦接收，后续参数变化不得改变在途结果。
    dw_tag=~dw_tag;mask='0;offset=-19;minimum=-3;maximum=5;
    for(int lane=0;lane<VLEN;lane++) begin values[lane]=999;multipliers[lane]=0;shifts[lane]=0;end
    while(!dw_out_valid) begin
      if(group_ready || ((LANES<VLEN) && dw_ready) || out_valid) $fatal(1,"计算期间出现错误的接收或输出许可");
      @(negedge clk);
    end
    if(dw_out_tag!==1'(number) || ((LANES<VLEN) && dw_ready) || out_valid) $fatal(1,"标签或输出许可错误");
    for(int lane=0;lane<VLEN;lane++) if(output_values[lane]!==8'(expected[lane]))
      $fatal(1,"结果错误 lanes=%0d case=%0d lane=%0d expected=%0d actual=%0d",LANES,number,lane,expected[lane],output_values[lane]);
    returned++;@(negedge clk);if(dw_out_valid) $fatal(1,"结果有效信号超过一拍");
  endtask
  initial begin
    string vectors_path;
    int file,fields,nmsis_count;
    logic [63:0] vector_value;
    logic [31:0] vector_multiplier;
    logic [6:0] vector_shift;
    logic [15:0] vector_lower,vector_upper,vector_expected;
    for(int lane=0;lane<VLEN;lane++) begin values[lane]=0;multipliers[lane]=0;shifts[lane]=0;conv_values[lane]=0;end
    repeat(3) @(negedge clk);rst_n=1;configure();
    // 矩阵整组预留与DW同拍请求时，整组先获得许可。
    @(negedge clk);dw_enable=1;dw_valid=1;group_start=1;dw_tag=1;mask='1;
    offset=0;minimum=-128;maximum=127;
    for(int lane=0;lane<VLEN;lane++) begin
      conv_values[lane]=lane-8;values[lane]=lane+1;multipliers[lane]=32'sh40000000;shifts[lane]=30;
    end
    #1;if(!group_ready || dw_ready) $fatal(1,"整组预留未优先接收");
    @(posedge clk);#1;@(negedge clk);group_start=0;in_valid=1;
    @(posedge clk);#1;@(negedge clk);in_valid=0;
    while(!out_valid) begin if(dw_ready) $fatal(1,"整组排空前接受DW");@(negedge clk);end
    if(!out_tile_done) $fatal(1,"矩阵末行标志丢失");
    for(int lane=0;lane<VLEN;lane++) if(output_values[lane]!==8'(lane-8)) $fatal(1,"矩阵结果错误");
    while(!dw_ready) @(negedge clk);
    @(posedge clk);#1;@(negedge clk);dw_valid=0;
    while(!dw_out_valid) @(negedge clk);
    if(dw_out_tag!==1'b1) $fatal(1,"等待中的DW标签错误");
    for(int lane=0;lane<VLEN;lane++) if(output_values[lane]!==8'(lane+1)) $fatal(1,"等待中的DW结果错误");
    @(negedge clk);
    for(int test=0;test<64;test++) request(test,test==0 ? 16'h0000 : 16'($urandom));
    // 清除运算中的请求后不允许输出旧结果。
    @(negedge clk);dw_enable=1;dw_valid=1;mask='1;dw_tag=1;
    while(!dw_ready) @(negedge clk);
    @(posedge clk);#1;@(negedge clk);dw_valid=0;init=1;
    @(posedge clk);#1;if(!dw_cancelled || dw_cancelled_mask!==2'b10) $fatal(1,"清除未通知请求对应的槽位");
    @(negedge clk);init=0;
    repeat(24) begin @(negedge clk);if(dw_out_valid || out_valid) $fatal(1,"清除后出现旧结果");end
    request(101,16'hffff);
    request_s16(5'h11,64'sd4295098368,32'sh40008000,-17,16384,0,-32768,32767);
    request_s16(5'h02,-64'sd4295098368,32'sh40008000,-17,-16384,0,-32768,32767);
    request_s16(5'h13,64'sh0000800000000000,32'sh40000000,0,0,1,-32768,32767);
    request_s16(5'h04,64'sd19,32'sh40000000,8,0,1,-32768,32767);
    request_s16(5'h06,64'sd65536,32'sh00008000,0,0,0,-32768,32767);
    request_s16(5'h07,64'sd65536,32'sh00018000,0,4,0,-32768,32767);
    request_s16(5'h08,64'sd65536,32'shffff8000,0,0,0,-32768,32767);
    request_s16(5'h09,64'sd65536,32'shfffe8000,0,-4,0,-32768,32767);
    request_s16(5'h0a,64'sd1,32'sh40000000,0,0,0,-32768,32767);
    request_s16(5'h0b,64'sd3,32'sh40000000,0,2,0,-32768,32767);
    request_s16(5'h0c,-64'sd3,32'sh40000000,0,-2,0,-32768,32767);
    @(negedge clk);s16_valid=1;s16_tag=5'h1b;s16_value=64'sd42;s16_multiplier=32'sh40000000;s16_shift=0;
    while(!s16_ready) @(negedge clk);
    @(posedge clk);#1;@(negedge clk);s16_valid=0;s16_flush=1;
    @(posedge clk);#1;if(!s16_cancelled || s16_cancelled_tag!==5'h1b || !s16_idle || s16_rsp_valid)
      $fatal(1,"S16取消或排空状态错误");
    @(negedge clk);s16_flush=0;
    repeat(12) begin @(negedge clk);if(s16_rsp_valid || out_valid || dw_out_valid) $fatal(1,"取消后出现旧结果");end
    request_s16(5'h05,64'sd4295098368,32'sh40008000,-17,16384,0,-32768,32767);
    stream_s16(0);stream_s16(1);cancel_stream();cancel_after_error();mixed_transition();reserve_during_stream();dw_during_stream();
    if(LANES>=VLEN) begin
      // 连续请求使用不同槽位和限幅参数，各自保存至输出。
      @(negedge clk);dw_enable=1;dw_valid=1;dw_tag=0;mask='1;offset=7;minimum=-90;maximum=90;
      for(int lane=0;lane<VLEN;lane++) begin values[lane]=lane-8;multipliers[lane]=32'sh40000000;shifts[lane]=30;end
      #1;if(!dw_ready) $fatal(1,"首个并行请求未接收");@(posedge clk);#1;
      @(negedge clk);dw_tag=1;offset=-11;minimum=-50;maximum=50;
      for(int lane=0;lane<VLEN;lane++) values[lane]=lane+20;
      #1;if(!dw_ready) $fatal(1,"第二个并行请求未接收");@(posedge clk);#1;
      @(negedge clk);dw_valid=0;offset=0;minimum=0;maximum=0;
      while(!dw_out_valid) @(negedge clk);
      if(dw_out_tag!==0) $fatal(1,"首个并行请求标签错误");
      for(int lane=0;lane<VLEN;lane++) if(output_values[lane]!==8'(lane-1)) $fatal(1,"首个并行请求结果错误");
      @(negedge clk);if(!dw_out_valid || dw_out_tag!==1) $fatal(1,"第二个并行请求标签错误");
      for(int lane=0;lane<VLEN;lane++) if(output_values[lane]!==8'(lane+9)) $fatal(1,"第二个并行请求结果错误");
      @(negedge clk);
      // 初始化同时取消两个在途槽位。
      dw_valid=1;dw_tag=0;@(posedge clk);#1;@(negedge clk);dw_tag=1;
      @(posedge clk);#1;@(negedge clk);dw_valid=0;init=1;
      @(posedge clk);#1;if(!dw_cancelled || dw_cancelled_mask!==2'b11) $fatal(1,"并行请求取消槽位错误");
      @(negedge clk);init=0;repeat(12) begin @(negedge clk);if(dw_out_valid) $fatal(1,"取消后出现旧DW结果");end
    end
    if($value$plusargs("NMSIS=%s",vectors_path)) begin
      stream_nmsis(vectors_path);
      file=$fopen(vectors_path,"r");if(file==0) $fatal(1,"无法读取NMSIS参考数据");nmsis_count=0;
      while(!$feof(file)) begin
        fields=$fscanf(file,"%h %h %h %h %h %h\n",vector_value,vector_multiplier,vector_shift,vector_lower,vector_upper,vector_expected);
        if(fields==6) begin
          request_s16(5'(nmsis_count),$signed(vector_value),$signed(vector_multiplier),int'($signed(vector_shift)),
                      int'($signed(vector_expected)),0,$signed(vector_lower),$signed(vector_upper));
          nmsis_count++;
        end else if(fields!=-1) $fatal(1,"NMSIS参考数据格式错误");
      end
      $fclose(file);if(nmsis_count!=201784) $fatal(1,"NMSIS参考数据数量不符");
      $display("NMSIS S16量化参考通过 samples=%0d",nmsis_count);
    end
    if(accepted!=returned) $fatal(1,"请求与输出数量不一致");
    $display("共享 DW 量化通过 lanes=%0d requests=%0d",LANES,accepted);
    $display("S16请求至结果有效周期 lanes=%0d cycles=%0d",LANES,s16_latency);
    $finish;
  end
endmodule
