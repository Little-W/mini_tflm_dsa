`timescale 1ns/1ps
module tb_s16_dma_actual;
  parameter int BUS_WIDTH=64;
  localparam int BYTES=BUS_WIDTH/8;
  logic clk=0,rst_n=0,abort=0;
  logic bias_start=0,bias_ready,bias_flush=0,bias_present=1,bias_done,bias_error,bias_cancelled;
  logic [31:0] bias_base=0;logic [4:0] bias_active=0;
  logic signed [63:0] bias_values[16];
  logic read_req,read_granted,read_start,read_busy,read_done,read_error,read_raw_valid;
  logic [31:0] read_base,read_rows;logic [7:0] read_len;
  logic [BUS_WIDTH-1:0] read_raw_data;
  logic output_start=0,output_ready,output_flush=0,output_valid=0,output_data_ready,output_done,output_error,output_cancelled;
  logic [31:0] output_base=0;logic [4:0] output_count=0,output_channel=0;logic signed [15:0] output_data=0;
  logic pool_mode=0,pool_request=0,pool_response=0,pool_response_last=0,pool_consume=0,pool_consume_allow;
  logic pool_finish_start=0,pool_finish_ready,pool_valid,pool_last,pool_error,pool_busy,pool_task_error,pool_fallback;
  logic [15:0] pool_active=0;logic [31:0] pool_col=0;logic [7:0] pool_mask=0;logic [3:0] pool_index;
  logic [8:0] pool_valid_taps=2;
  logic signed [15:0] pool_data;logic [4:0] pool_tag;logic signed [31:0] pool_accumulator;
  logic write_req,write_granted,write_start,write_busy,write_done,write_error,write_data_valid,write_data_ready;
  logic [31:0] write_base,write_rows;logic [7:0] write_len;logic [BUS_WIDTH-1:0] write_data;logic [BYTES-1:0] write_mask;
  logic dma_idle,dma_bus_error,arvalid,arready=0,rvalid=0,rready,rlast=0,awvalid,awready=0,wvalid,wready=0,wlast,bvalid=0,bready;
  logic [31:0] araddr,awaddr;logic [7:0] arlen,awlen;logic [2:0] arsize,awsize;logic [1:0] arburst,awburst,rresp=0,bresp=0;
  logic [BUS_WIDTH-1:0] rdata=0,wdata;logic [BYTES-1:0] wstrb;
  logic [7:0] mem[65536];
  int seed=32'h84b29,cycle=0,read_left=0,write_left=0,read_words=0,write_words=0,read_bursts=0,write_bursts=0;
  int read_addr=0,write_addr=0,read_size=0,write_size=0,read_inject_at=0,write_inject_at=0;
  bit read_injected=0,write_injected=0,read_active=0,write_active=0;
  bit force_write_stall=0;
  bit hold_read_response=0,hold_write_response=0,b_pending=0;
  logic status_start=0,status_ready,status_range=0,status_engine_done=0,status_internal_idle=1;
  logic [4:0] status;
  int observed_read_errors=0,observed_write_errors=0;
  int bias_cases=0,write_cases=0,pool_cases=0;
  int raw_offset=0,raw_limit=0,raw_checks=0,raw_handshakes=0,raw_emissions=0;
  logic [31:0] raw_base=0;
  logic expected_raw_valid=0;
  bit ar_stalled=0,aw_stalled=0,w_stalled=0;
  bit source_stalled=0;
  logic [31:0] held_araddr,held_awaddr;
  logic [7:0] held_arlen,held_awlen;
  logic [BUS_WIDTH-1:0] held_wdata;
  logic [BUS_WIDTH-1:0] held_source_data;
  logic [BYTES-1:0] held_wstrb;
  logic [BYTES-1:0] held_source_mask;
  logic held_wlast;
  always #5 clk=~clk;
  function automatic logic [63:0] expected_bias(input int index);
    return 64'h8123_4567_89ab_cdef ^ (64'h1020_3040_5060_7080 * 64'(index));
  endfunction
  function automatic logic [15:0] expected_output(input int index);
    return 16'h8001 ^ 16'(index*1379);
  endfunction
  assign pool_accumulator=32'($signed(expected_output(int'(pool_index))))*32'sd2;
  s16_spatial_pool_control u_pool (
    .clk,.rst_n,.i_enable(1'b1),.i_flush(output_flush || abort),.i_task_active(pool_mode),.i_global_pool(1'b0),
    .o_software_fallback(pool_fallback),.i_request_fire(pool_request),.i_request_slot(2'd0),.i_request_position(32'd0),
    .i_request_active(pool_active),.i_response_fire(pool_response),.i_response_slot(2'd0),.i_response_column(pool_col),
    .i_response_mask(pool_mask),.i_response_last(pool_response_last),.i_response_error(1'b0),.i_consume_fire(pool_consume),
    .i_consume_slot(2'd0),.i_consume_position(32'd0),.o_consume_allow(pool_consume_allow),.o_task_error(pool_task_error),
    .i_finish_start_valid(pool_finish_start),.o_finish_start_ready(pool_finish_ready),.i_finish_active(pool_active),.i_average(1'b1),
    .i_valid_taps(pool_valid_taps),.i_activation_min(-16'sd32768),.i_activation_max(16'sd32767),.i_window_tag(1'b0),
    .o_acc_read_index(pool_index),.i_acc_read_data(pool_accumulator),.o_valid(pool_valid),.i_ready(pool_mode && output_data_ready),
    .o_data(pool_data),.o_tag(pool_tag),.o_last(pool_last),.o_error(pool_error),.o_busy(pool_busy)
  );

  s16_bias_dma_bridge #(.p_bus_width(BUS_WIDTH)) u_bias (
    .clk,.rst_n,.i_flush(bias_flush),.i_dma_abort(abort),.i_start(bias_start),.o_start_ready(bias_ready),.i_bias_present(bias_present),
    .i_base(bias_base),.i_active(bias_active),.o_dw_req(read_req),.i_dw_granted(read_granted),.o_dw_start(read_start),
    .o_dw_base(read_base),.o_dw_rows(read_rows),.o_dw_burst_len_m1(read_len),.i_dw_busy(read_busy),
    .i_dw_done(read_done),.i_dw_error(read_error),.i_dw_raw_valid(read_raw_valid),.i_dw_raw_data(read_raw_data),
    .i_dma_idle(dma_idle),.o_done(bias_done),.o_error(bias_error),.o_cancelled(bias_cancelled),.o_bias(bias_values)
  );
  s16_output_dma_bridge #(.p_bus_width(BUS_WIDTH)) u_output (
    .clk,.rst_n,.i_flush(output_flush),.i_dma_abort(abort),.i_start(output_start),.o_start_ready(output_ready),
    .i_base(output_base),.i_count(output_count),.i_data_valid(pool_mode ? (pool_valid && !pool_error) : output_valid),.o_data_ready(output_data_ready),
    .i_channel(pool_mode ? {1'b0,pool_tag[3:0]} : output_channel),.i_data(pool_mode ? pool_data : output_data),.o_dw_wr_req(write_req),.i_dw_wr_granted(write_granted),
    .o_dw_wr_start(write_start),.o_dw_wr_base(write_base),.o_dw_wr_rows(write_rows),.o_dw_wr_burst_len_m1(write_len),
    .o_dw_src_wdata(write_data),.o_dw_src_wmask(write_mask),.o_dw_src_wvalid(write_data_valid),
    .i_dw_src_wready(write_data_ready),.i_dw_wr_busy(write_busy),.i_dw_wr_done(write_done),.i_dw_wr_error(write_error),
    .i_dma_idle(dma_idle),.o_done(output_done),.o_error(output_error),.o_cancelled(output_cancelled)
  );
  s16_task_status u_status (
    .clk,.rst_n,.i_start_valid(status_start),.o_start_ready(status_ready),.i_engine_done(status_engine_done),
    .i_range_error(status_range),.i_bus_error(dma_bus_error),.i_abort(abort),.i_dma_idle(dma_idle),
    .i_bridge_idle(bias_ready && output_ready),.i_internal_idle(status_internal_idle),.o_status(status)
  );
  axi_block_dma_arbiter #(.SIZE(16),.DMA_SIZE(64),.BUS_WIDTH(BUS_WIDTH),.WINDOW_LANES(BYTES)) u_dma (
    .clk,.rst_n,.abort,.conv_cfg_valid(1'b0),.conv_enable(1'b0),.dma_range_enable(1'b0),
    .ia_req(1'b0),.ia_start(1'b0),.ia_linear_read_mode(1'b0),.ia_base_addr(32'd0),.ia_row_stride(32'd0),
    .ia_rows_to_read(32'd0),.ia_burst_len_m1(8'd0),.ia_slot_id(2'd0),.ia_use_16bits(1'b0),.ia_lhs_zp(32'sd0),
    .kernel_req(1'b0),.kernel_start(1'b0),.kernel_linear_read_mode(1'b0),.kernel_base_addr(32'd0),.kernel_row_stride(32'd0),
    .kernel_rows_to_read(32'd0),.kernel_burst_len_m1(8'd0),.kernel_slot_id(1'b0),.kernel_use_16bits(1'b0),.kernel_lhs_zp(32'sd0),
    .bias_req(1'b0),.bias_start(1'b0),.bias_linear_read_mode(1'b0),.bias_base_addr(32'd0),.bias_row_stride(32'd0),
    .bias_rows_to_read(32'd0),.bias_burst_len_m1(8'd0),.bias_slot_id(1'b0),.bias_use_16bits(1'b0),.bias_lhs_zp(32'sd0),
    .quant_req(1'b0),.quant_start(1'b0),.quant_linear_read_mode(1'b0),.quant_base_addr(32'd0),.quant_row_stride(32'd0),
    .quant_rows_to_read(32'd0),.quant_burst_len_m1(8'd0),.quant_slot_id(1'b0),.quant_use_16bits(1'b0),.quant_lhs_zp(32'sd0),
    .oa_req(1'b0),.oa_start(1'b0),.oa_base_addr(32'd0),.oa_row_stride(32'd0),.oa_rows_to_read(32'd0),
    .oa_burst_len_m1(8'd0),.oa_src_wdata(BUS_WIDTH'(0)),.oa_src_wmask(BYTES'(0)),.oa_src_wvalid(1'b0),
    .dw_req(read_req),.dw_granted(read_granted),.dw_start(read_start),.dw_im2col(1'b0),.dw_linear_read_mode(1'b0),
    .dw_base_addr(read_base),.dw_row_stride(32'd0),.dw_rows_to_read(read_rows),.dw_valid_cols(32'd64),
    .dw_burst_len_m1(read_len),.dw_use_16bits(1'b0),.dw_lhs_zp(32'sd0),.dw_busy(read_busy),.dw_done(read_done),
    .dw_error(read_error),.dw_raw_data(read_raw_data),.dw_raw_valid(read_raw_valid),
    .dw_wr_req(write_req),.dw_wr_granted(write_granted),.dw_wr_start(write_start),.dw_wr_base_addr(write_base),
    .dw_wr_row_stride(32'd0),.dw_wr_rows_to_write(write_rows),.dw_wr_burst_len_m1(write_len),
    .dw_src_wdata(write_data),.dw_src_wmask(write_mask),.dw_src_wvalid(write_data_valid),.dw_src_wready(write_data_ready),
    .dw_wr_busy(write_busy),.dw_wr_done(write_done),.dw_wr_error(write_error),.idle(dma_idle),.bus_error(dma_bus_error),
    .m_axi_arvalid(arvalid),.m_axi_arready(arready),.m_axi_araddr(araddr),.m_axi_arlen(arlen),.m_axi_arsize(arsize),.m_axi_arburst(arburst),
    .m_axi_rvalid(rvalid),.m_axi_rready(rready),.m_axi_rdata(rdata),.m_axi_rresp(rresp),.m_axi_rlast(rlast),
    .m_axi_awvalid(awvalid),.m_axi_awready(awready),.m_axi_awaddr(awaddr),.m_axi_awlen(awlen),.m_axi_awsize(awsize),.m_axi_awburst(awburst),
    .m_axi_wvalid(wvalid),.m_axi_wready(wready),.m_axi_wdata(wdata),.m_axi_wstrb(wstrb),.m_axi_wlast(wlast),
    .m_axi_bvalid(bvalid),.m_axi_bready(bready),.m_axi_bresp(bresp)
  );
  always @(negedge clk) if(rst_n) begin
    arready=!read_active && (($random(seed)&3)!=0);
    awready=!write_active && !bvalid && !b_pending && (($random(seed)&3)!=0);
    wready=write_active && !force_write_stall && (($random(seed)&3)!=0);
  end
  always @(posedge clk) begin
    if(!rst_n) begin read_active=0;write_active=0;b_pending=0;rvalid<=0;bvalid<=0;cycle=0;ar_stalled=0;aw_stalled=0;w_stalled=0;source_stalled=0;end
    else begin
      cycle++;
      if(ar_stalled && (!arvalid || araddr!==held_araddr || arlen!==held_arlen)) $fatal(1,"read address changed under backpressure");
      if(aw_stalled && (!awvalid || awaddr!==held_awaddr || awlen!==held_awlen)) $fatal(1,"write address changed under backpressure");
      if(w_stalled && (!wvalid || wdata!==held_wdata || wstrb!==held_wstrb || wlast!==held_wlast)) $fatal(1,"write data changed under backpressure");
      if(source_stalled && !abort && (!write_data_valid || write_data!==held_source_data || write_mask!==held_source_mask))
        $fatal(1,"DMA input data changed under backpressure");
      ar_stalled=arvalid && !arready;held_araddr=araddr;held_arlen=arlen;
      aw_stalled=awvalid && !awready;held_awaddr=awaddr;held_awlen=awlen;
      w_stalled=wvalid && !wready;held_wdata=wdata;held_wstrb=wstrb;held_wlast=wlast;
      source_stalled=write_data_valid && !write_data_ready && !abort;held_source_data=write_data;held_source_mask=write_mask;
      if(arvalid && arready) begin
        if(read_active || arburst!=1 || (araddr&4095)+((int'(arlen)+1)<<arsize)>4096) $fatal(1,"invalid read burst");
        read_active=1;read_addr=int'(araddr);read_left=int'(arlen)+1;read_size=1<<arsize;read_bursts++;
      end
      if(rvalid && rready) begin
        if(rresp[1]) observed_read_errors++;
        rvalid<=0;read_addr+=read_size;read_left--;if(read_left==0)read_active=0;
      end else if(read_active && !rvalid && !hold_read_response && (($random(seed)&3)!=0)) begin
        rdata<=0;for(int n=0;n<BYTES;n++) if(n<read_size)rdata[8*((read_addr&(BYTES-1))+n) +: 8]<=mem[read_addr+n];
        read_words++;rresp<=(!read_injected && read_inject_at==read_words) ? 2'b10 : 0;
        if(!read_injected && read_inject_at==read_words)read_injected=1;
        rlast<=read_left==1;rvalid<=1;
      end
      if(awvalid && awready) begin
        if(write_active || awburst!=1 || (awaddr&4095)+((int'(awlen)+1)<<awsize)>4096) $fatal(1,"invalid write burst");
        write_active=1;write_addr=int'(awaddr);write_left=int'(awlen)+1;write_size=1<<awsize;write_bursts++;
      end
      if(wvalid && wready) begin
        if(!write_active || wlast!==(write_left==1))$fatal(1,"invalid write beat");
        for(int n=0;n<BYTES;n++) if(wstrb[n])mem[(write_addr&~(BYTES-1))+n]=wdata[8*n +: 8];
        write_addr+=write_size;write_left--;write_words++;
        if(write_left==0) begin
          write_active=0;b_pending=1;bresp<=(!write_injected && write_inject_at==write_bursts) ? 2'b10 : 0;
          if(!write_injected && write_inject_at==write_bursts)write_injected=1;
        end
      end
      if(b_pending && !bvalid && !hold_write_response)bvalid<=1;
      if(bvalid && bready)begin if(bresp[1])observed_write_errors++;bvalid<=0;b_pending=0;end
    end
  end
  // 按原始总线接收事件核对寄存后的有效拍，再按字节地址检查连续数据。
  always @(posedge clk) begin
    if (!rst_n) begin
      raw_offset=0;raw_limit=0;raw_base=0;expected_raw_valid<=0;
    end else begin
      if(u_dma.u_dma.u_linear.rd_raw_valid !== expected_raw_valid)
        $fatal(1,"raw valid does not match prior AXI response handshake");
      expected_raw_valid<=u_dma.u_dma.u_linear.rd_r_hs && u_dma.u_dma.u_linear.rd_rsp_emit;
      if(u_dma.u_dma.u_linear.rd_r_hs)raw_handshakes++;
      if(u_dma.u_dma.u_linear.rd_r_hs && u_dma.u_dma.u_linear.rd_rsp_emit)raw_emissions++;
      if(bias_start && bias_ready)begin raw_offset=0;raw_limit=int'(bias_active)*8;raw_base=bias_base;end
      if(read_raw_valid) begin
        if(raw_offset+BYTES>raw_limit)$fatal(1,"unexpected raw beat at offset %0d",raw_offset);
        if(u_bias.loader_valid && u_bias.received_bytes!==32'(raw_offset))
          $fatal(1,"bias byte offset differs from raw handshake count");
        for(int lane=0;lane<BYTES;lane++)
          if(read_raw_data[8*lane +: 8]!==mem[int'(raw_base)+raw_offset+lane])
            $fatal(1,"raw byte mismatch address=%h",raw_base+32'(raw_offset+lane));
        raw_offset+=BYTES;raw_checks++;
      end
      if(read_done && !read_error && raw_offset!=raw_limit)
        $fatal(1,"read completed with missing logical bytes: %0d/%0d",raw_offset,raw_limit);
    end
  end
  task automatic bias_case(input int base,input int count,input int inject_beat,input bit cancel);
    for(int i=0;i<count;i++) for(int b=0;b<8;b++) mem[base+8*i+b]=8'(expected_bias(i)>>(8*b));
    @(negedge clk);bias_base=32'(base);bias_active=5'(count);read_injected=0;read_inject_at=inject_beat ? read_words+inject_beat : 0;bias_start=1;
    do @(posedge clk);while(!bias_ready);@(negedge clk);bias_start=0;
    if(cancel) begin wait(read_raw_valid);@(negedge clk);bias_flush=1;@(negedge clk);bias_flush=0;end
    wait(bias_done);#1;
    if(bias_error!==1'(inject_beat!=0) || bias_cancelled!==cancel || (inject_beat!=0 && !read_injected) ||
       !dma_idle || read_active || rvalid) $fatal(1,"bias status or drain mismatch");
    if(inject_beat==0 && !cancel)for(int i=0;i<count;i++)if(bias_values[i]!==expected_bias(i))$fatal(1,"bias data mismatch %0d",i);
    @(negedge clk);wait(bias_ready);bias_cases++;
  endtask
  task automatic output_cancel_case(input int base,input bit global_abort);
    int before_words;
    for(int i=-8;i<40;i++)mem[base+i]=8'h5a;
    before_words=write_words;force_write_stall=1;
    @(negedge clk);output_base=32'(base);output_count=16;output_start=1;
    do @(posedge clk);while(!output_ready);@(negedge clk);output_start=0;
    for(int i=0;i<BYTES/2;i++) begin
      @(negedge clk);output_valid=1;output_channel=5'(i);output_data=16'(expected_output(i));
      do @(posedge clk);while(!output_data_ready);@(negedge clk);output_valid=0;
    end
    wait(wvalid && !wready);@(negedge clk);
    if(global_abort)abort=1;else output_flush=1;
    @(negedge clk);abort=0;output_flush=0;
    repeat(3) @(posedge clk);@(negedge clk);force_write_stall=0;
    wait(output_done);#1;if(output_error || !output_cancelled || !dma_idle || write_active || bvalid || b_pending)
      $fatal(1,"output cancellation status or drain mismatch");
    if(write_words<=before_words)$fatal(1,"stalled write beat was not drained");
    for(int i=BYTES;i<32;i++)if(mem[base+i]!==8'h5a)$fatal(1,"cancelled write modified trailing bytes");
    @(negedge clk);wait(output_ready);write_cases++;
  endtask
  task automatic bias_global_abort_case(input int base);
    for(int i=0;i<16;i++)for(int b=0;b<8;b++)mem[base+8*i+b]=8'(expected_bias(i)>>(8*b));
    @(negedge clk);bias_base=32'(base);bias_active=16;read_inject_at=0;bias_start=1;
    do @(posedge clk);while(!bias_ready);@(negedge clk);bias_start=0;
    wait(read_raw_valid);@(negedge clk);abort=1;@(negedge clk);abort=0;
    wait(bias_done);#1;if(bias_error || !bias_cancelled || !dma_idle || read_active || rvalid)
      $fatal(1,"bias global abort did not drain");
    @(negedge clk);wait(bias_ready);bias_cases++;
  endtask
  task automatic bias_zero_case;
    int prior_reads;
    prior_reads=read_words;
    @(negedge clk);bias_present=0;bias_active=16;bias_start=1;
    do @(posedge clk);while(!bias_ready);@(negedge clk);bias_start=0;
    wait(bias_done);#1;if(bias_error || bias_cancelled || read_words!=prior_reads) $fatal(1,"zero bias status mismatch");
    for(int i=0;i<16;i++)if(bias_values[i]!==0)$fatal(1,"zero bias value mismatch");
    @(negedge clk);bias_present=1;wait(bias_ready);bias_cases++;
  endtask
  task automatic output_case(input int base,input int count,input int inject_burst);
    for(int i=-8;i<count*2+8;i++)mem[base+i]=8'h5a;
    @(negedge clk);output_base=32'(base);output_count=5'(count);write_injected=0;write_inject_at=inject_burst ? write_bursts+inject_burst : 0;output_start=1;
    do @(posedge clk);while(!output_ready);@(negedge clk);output_start=0;
    for(int i=0;i<count;i++) begin
      @(negedge clk);output_valid=1;output_channel=5'(i);output_data=16'(expected_output(i));
      do @(posedge clk);while(!output_data_ready);@(negedge clk);output_valid=0;
    end
    wait(output_done);#1;
    if(output_error!==1'(inject_burst!=0) || output_cancelled || (inject_burst!=0 && !write_injected) ||
       !dma_idle || write_active || bvalid || b_pending) $fatal(1,"output status or drain mismatch");
    if(inject_burst==0) begin
      for(int i=0;i<count;i++)if({mem[base+2*i+1],mem[base+2*i]}!==expected_output(i))$fatal(1,"output mismatch %0d",i);
      for(int i=-8;i<0;i++)if(mem[base+i]!==8'h5a)$fatal(1,"prefix mask mismatch");
      for(int i=count*2;i<count*2+8;i++)if(mem[base+i]!==8'h5a)$fatal(1,"suffix mask mismatch");
    end
    @(negedge clk);wait(output_ready);write_cases++;
  endtask
  task automatic output_bad_channel_case(input int base);
    for(int i=0;i<32;i++)mem[base+i]=8'h5a;
    @(negedge clk);output_base=32'(base);output_count=8;write_inject_at=0;output_start=1;
    do @(posedge clk);while(!output_ready);@(negedge clk);output_start=0;
    @(negedge clk);output_valid=1;output_channel=1;output_data=16'sh1234;
    do @(posedge clk);while(!output_data_ready);@(negedge clk);output_valid=0;
    wait(output_done);#1;if(!output_error || output_cancelled || !dma_idle || bvalid || b_pending)
      $fatal(1,"invalid channel was not drained");
    for(int i=0;i<16;i++)if(mem[base+i]!==8'h5a)$fatal(1,"invalid channel wrote data");
    @(negedge clk);wait(output_ready);write_cases++;
  endtask
  task automatic output_cancel_before_start(input int base);
    int previous_writes;
    previous_writes=write_words;
    @(negedge clk);output_base=32'(base);output_count=8;output_start=1;
    do @(posedge clk);while(!output_ready);@(negedge clk);output_start=0;output_flush=1;
    @(negedge clk);output_flush=0;
    wait(output_done);#1;if(output_error || !output_cancelled || write_words!=previous_writes || !dma_idle)
      $fatal(1,"unissued cancellation failed");
    @(negedge clk);wait(output_ready);write_cases++;
  endtask
  task automatic pool_prepare(input int base,input int count,input int inject_burst,input bit delay_response);
    for(int i=-8;i<count*2+8;i++)mem[base+i]=8'h5a;
    @(negedge clk);pool_mode=1;pool_active=16'((32'd1<<count)-1);pool_request=1;
    @(posedge clk);@(negedge clk);pool_request=0;pool_response=1;pool_col=0;pool_mask=8'(pool_active);pool_response_last=(count<=8);
    @(posedge clk);@(negedge clk);pool_response=0;pool_response_last=0;
    if(count>8) begin
      pool_response=1;pool_col=8;pool_mask=8'(pool_active>>8);pool_response_last=1;
      @(posedge clk);@(negedge clk);pool_response=0;pool_response_last=0;
    end
    wait(pool_consume_allow);@(negedge clk);pool_consume=1;@(posedge clk);@(negedge clk);pool_consume=0;
    output_base=32'(base);output_count=5'(count);write_injected=0;
    write_inject_at=inject_burst ? write_bursts+inject_burst : 0;
    hold_write_response=delay_response;output_start=1;pool_finish_start=1;#1;
    if(!output_ready || !pool_finish_ready || pool_task_error || pool_fallback) $fatal(1,"pool write start not ready");
    @(posedge clk);@(negedge clk);output_start=0;pool_finish_start=0;
  endtask
  task automatic pool_case(input int base,input int count,input int inject_burst,input bit delay_response);
    pool_prepare(base,count,inject_burst,delay_response);
    if(delay_response) begin
      wait(b_pending);repeat(8) begin @(posedge clk);#1;if(output_done || dma_idle)$fatal(1,"pool write finished before B response");end
      @(negedge clk);hold_write_response=0;
    end
    wait(output_done);#1;
    if(output_error!==1'(inject_burst!=0) || output_cancelled || !dma_idle || b_pending ||
       (inject_burst!=0 && !write_injected) || pool_task_error || pool_error) $fatal(1,"pool write status mismatch");
    if(inject_burst==0) begin
      for(int i=0;i<count;i++)if({mem[base+2*i+1],mem[base+2*i]}!==expected_output(i))$fatal(1,"pool output mismatch %0d",i);
      for(int i=-8;i<0;i++)if(mem[base+i]!==8'h5a)$fatal(1,"pool prefix mask mismatch");
      for(int i=count*2;i<count*2+8;i++)if(mem[base+i]!==8'h5a)$fatal(1,"pool suffix mask mismatch");
    end
    @(negedge clk);pool_mode=0;wait(output_ready);pool_cases++;
  endtask
  task automatic pool_cancel_case(input int base,input bit global_abort);
    force_write_stall=1;pool_prepare(base,16,0,0);
    wait(wvalid && !wready);@(negedge clk);if(global_abort)abort=1;else output_flush=1;
    @(negedge clk);abort=0;output_flush=0;repeat(3)@(posedge clk);@(negedge clk);force_write_stall=0;
    wait(output_done);#1;if(output_error || !output_cancelled || !dma_idle || bvalid || b_pending)
      $fatal(1,"pool cancellation did not drain");
    @(negedge clk);pool_mode=0;wait(output_ready);pool_cases++;
  endtask
  task automatic pool_empty_case;
    int prior_bursts;
    prior_bursts=write_bursts;
    @(negedge clk);pool_mode=1;pool_active=3;pool_valid_taps=0;pool_finish_start=1;#1;
    if(!pool_finish_ready) $fatal(1,"empty pool start not ready");
    @(posedge clk);@(negedge clk);pool_finish_start=0;
    wait(pool_valid);#1;if(!pool_error || write_req || write_bursts!=prior_bursts)
      $fatal(1,"empty pool unexpectedly started DMA");
    @(negedge clk);output_flush=1;@(negedge clk);output_flush=0;pool_valid_taps=2;pool_mode=0;pool_cases++;
  endtask
  initial begin
    if ($value$plusargs("SEED=%d",seed)) $display("S16_DMA_SEED value=%0d",seed);
    for(int i=0;i<65536;i++)mem[i]=0;
    repeat(4)@(posedge clk);@(negedge clk);rst_n=1;
    bias_case('h1ff8,16,0,0);bias_case('h1ffc,5,0,0);bias_case('h2200,16,1,0);
    bias_case('h2300,16,2,0);bias_case('h2400,16,16*8/BYTES,0);
    bias_case('h2500,16,0,1);bias_global_abort_case('h2580);bias_case('h2600,16,0,0);bias_zero_case();
    output_case('h2ffe,16,0);output_case('h3006,1,0);output_case('h3102,5,0);output_case('h3204,8,1);output_case('h2ffe,16,2);output_case('h3306,8,0);
    output_cancel_case('h3400,0);output_cancel_case('h3480,1);output_case('h3502,7,0);
    output_bad_channel_case('h3600);output_cancel_before_start('h3700);output_case('h3806,8,0);
    pool_case('h0ffe,1,0,1);pool_case('h1ffe,7,0,0);pool_case('h2ffe,16,0,0);
    pool_case('h4ffe,16,1,1);pool_case('h5ffe,16,2,0);
    pool_cancel_case('h7000,0);pool_cancel_case('h7080,1);pool_case('h7106,7,0,0);
    pool_empty_case();
    // 范围错误后保留真实未决读写响应，两个总线错误均须计入最终状态。
    @(negedge clk);status_start=1;do @(posedge clk);while(!status_ready);@(negedge clk);status_start=0;
    hold_read_response=1;hold_write_response=1;status_internal_idle=0;observed_read_errors=0;observed_write_errors=0;
    fork
      bias_case('h4000,16,2,0);
      output_case('h5000,8,1);
      begin
        wait(read_active && b_pending);@(negedge clk);status_range=1;
        @(negedge clk);status_range=0;
        repeat(8) begin @(posedge clk);#1;if(status[3] || dma_idle) $fatal(1,"status published before pending responses");end
        @(negedge clk);hold_read_response=0;
        repeat(8) begin @(posedge clk);#1;if(status[3] || dma_idle) $fatal(1,"status published before write response");end
        @(negedge clk);hold_write_response=0;
      end
    join
    repeat(5) begin @(posedge clk);#1;if(status[3] || !dma_idle) $fatal(1,"status published before internal drain");end
    @(negedge clk);status_internal_idle=1;
    wait(status[3]);#1;if(status!==5'b01111 || !dma_idle || !bias_ready || !output_ready ||
                          observed_read_errors!=1 || observed_write_errors!=1)
      $fatal(1,"task status mismatch after late errors");
    // 核心已停止时仍保留真实迟到读响应，直到 DMA 排空后才公布中止状态。
    @(negedge clk);status_start=1;do @(posedge clk);while(!status_ready);@(negedge clk);status_start=0;
    fork
      bias_global_abort_case('h6000);
      begin
        wait(read_raw_valid);@(negedge clk);hold_read_response=1;
        wait(abort);@(negedge clk);
        repeat(8) begin @(posedge clk);#1;if(status[3] || dma_idle) $fatal(1,"abort status published before DMA drain");end
        @(negedge clk);hold_read_response=0;
      end
    join
    wait(status[3]);#1;if(status!==5'b11010 || !dma_idle) $fatal(1,"abort task status mismatch");
    if(raw_emissions!=raw_checks || (BUS_WIDTH==64 && raw_handshakes<=raw_emissions))
      $fatal(1,"raw beat accounting mismatch");
    if(bias_cases!=11 || write_cases!=13 || pool_cases!=9)$fatal(1,"case count mismatch");
    $display("RAW_MONITOR_PASS bus=%0d AXI_handshakes=%0d logical_emissions=%0d checked_beats=%0d",BUS_WIDTH,raw_handshakes,raw_emissions,raw_checks);
    $display("S16_ACTUAL_DMA_PASS bus=%0d cases=%0d reads=%0d writes=%0d read_bursts=%0d write_bursts=%0d cycles=%0d",BUS_WIDTH,bias_cases+write_cases+pool_cases,read_words,write_words,read_bursts,write_bursts,cycle);$finish;
  end
  initial begin #10000000;$fatal(1,"DMA test timeout");end
endmodule
