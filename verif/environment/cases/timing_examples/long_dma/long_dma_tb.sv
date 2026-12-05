// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
module long_dma_tb;
  import conv_im2col_pkg::*;
  logic clk=0;
  always #5 clk=~clk;
  logic rst_n=0;
  logic conv_cfg_valid=0, conv_cfg_ready, conv_error, conv_busy;
  conv_cfg_t conv_cfg;
  logic win_req_valid=0, win_req_ready;
  logic [31:0] win_req_p0=0, win_req_q0=0, win_req_cols=16;
  logic [1:0] win_req_tag=0;
  logic win_rsp_valid, win_rsp_ready=0, win_rsp_last, win_rsp_error, win_busy;
  logic [1:0] win_rsp_tag;
  logic [31:0] win_rsp_col;
  logic signed [15:0] win_rsp_data[16];
  logic [15:0] win_rsp_mask;
  wire [255:0] win_rsp_data_packed;
  for (genvar lane=0; lane<16; lane++) begin : g_trace_data
    assign win_rsp_data_packed[lane*16+:16]=win_rsp_data[lane];
  end
  logic rd_busy,rd_done;
  logic m_axi_arvalid, m_axi_arready=0;
  logic [31:0] m_axi_araddr;
  logic [7:0] m_axi_arlen;
  logic [2:0] m_axi_arsize;
  logic [1:0] m_axi_arburst;
  logic m_axi_rvalid=0, m_axi_rready, m_axi_rlast=0;
  logic [31:0] m_axi_rdata=0;
  logic [1:0] m_axi_rresp=0;
  logic [31:0] range_base[4];
  logic [32:0] range_end[4];

  axi_dual_block_dma #(
    .DATA_WIDTH(16), .SIZE(16), .IM2COL_SIZE(16), .BUS_WIDTH(32),
    .WINDOW_OUTSTANDING(4), .WINDOW_LANES(16), .CACHE_BLOCKS(4),
    .CONV_CACHE_SETS(16), .CONV_CACHE_WAYS(2), .CONV_LINE_BYTES(128)
  ) dut (
    .clk, .rst_n, .abort(1'b0),
    .win_req_valid, .win_req_ready, .win_req_p0, .win_req_q0, .win_req_cols, .win_req_tag,
    .win_rsp_valid, .win_rsp_ready, .win_rsp_tag, .win_rsp_col, .win_rsp_data, .win_rsp_mask,
    .win_rsp_last, .win_rsp_error, .win_busy,
    .conv_cfg_valid, .conv_cfg_ready, .conv_enable(1'b1), .dma_range_enable(1'b0), .conv_cfg,
    .conv_sched_r(32'd0), .conv_sched_groups(32'd0), .conv_range_base(range_base), .conv_range_end(range_end),
    .conv_error, .conv_busy,
    .rd_im2col(1'b0), .rd_wide_im2col(1'b0), .rd_p0(32'd0), .rd_q0(32'd0), .rd_group(32'd0),
    .rd_start(1'b0), .rd_tag(3'd0), .rd_start_ready(), .rd_resource_ready(), .rd_response_tag(), .rd_finish_tag(),
    .rd_linear_read_mode(1'b0), .rd_base_addr(32'd0), .rd_row_stride(32'd0), .rd_rows_to_read(32'd0),
    .rd_valid_cols(32'd0), .rd_image_columns(5'd0), .rd_burst_len_m1(8'd0), .rd_slot_id(2'd0),
    .rd_use_16bits(1'b0), .rd_lhs_zp(32'sd0), .rd_busy, .rd_done, .rd_finish_beat(),
    .wr_start(1'b0), .wr_base_addr(32'd0), .wr_row_stride(32'd0), .wr_rows_to_write(32'd0),
    .wr_burst_len_m1(8'd0), .wr_busy(), .wr_done(),
    .src_wdata(32'd0), .src_wmask(4'd0), .src_wvalid(1'b0), .src_wready(),
    .m_axi_arvalid, .m_axi_arready, .m_axi_araddr, .m_axi_arlen, .m_axi_arsize, .m_axi_arburst,
    .m_axi_rvalid, .m_axi_rready, .m_axi_rdata, .m_axi_rresp, .m_axi_rlast,
    .m_axi_awvalid(), .m_axi_awready(1'b0), .m_axi_awaddr(), .m_axi_awlen(), .m_axi_awsize(), .m_axi_awburst(),
    .m_axi_wvalid(), .m_axi_wready(1'b0), .m_axi_wdata(), .m_axi_wstrb(), .m_axi_wlast(),
    .m_axi_bvalid(1'b0), .m_axi_bready(), .m_axi_bresp(2'd0),
    .wr_slot(), .wr_row(), .wr_col_base(), .wr_data(), .wr_valid(), .wr_use_16bits(),
    .rd_raw_data(), .rd_raw_valid(), .rd_raw_row(), .rd_raw_col_base(), .rd_error(), .wr_error()
  );

  integer trace_fd, trace_cycle=0, scenario=0;
  string trace_path;
  bit mem_active=0, r_consumed=0, inject_error=0, injection_seen=0;
  int unsigned mem_addr=0, mem_left=0, mem_bytes=0, mem_beat=0;
  int accepted=0, retired=0, normal_returns=0, error_returns=0;
  int ar_count=0, r_beats=0, r_error_beats=0, hit_count=0, miss_count=0, rsp_stalls=0, ar_stalls=0;
  int expected_q[8];
  logic [1:0] expected_tag[8];
  bit previous_ar_hold=0, previous_r_hold=0, previous_rsp_hold=0;
  logic [31:0] saved_araddr, saved_rdata, saved_rsp_col;
  logic [7:0] saved_arlen;
  logic [2:0] saved_arsize;
  logic [1:0] saved_rresp, saved_rsp_tag, saved_arburst;
  logic saved_rlast, saved_rsp_last, saved_rsp_error;
  logic [15:0] saved_rsp_mask;
  logic [255:0] saved_rsp_data;
  bit stall_started=0;
  int stall_left=0, ar_wait=0;

  function automatic logic [7:0] sample_byte(input logic [31:0] address);
    return 8'((address*32'd29) ^ (address>>4) ^ (address>>8) ^ 32'h5a);
  endfunction

  // Inputs to the DUT are only changed on falling clock edges.
  always @(negedge clk) begin
    if (!rst_n) begin
      m_axi_arready=0; m_axi_rvalid=0; m_axi_rlast=0; m_axi_rdata=0; m_axi_rresp=0;
      win_rsp_ready=0; stall_started=0; stall_left=0; ar_wait=0;
    end else begin
      if (mem_active || !m_axi_arvalid) begin m_axi_arready=0; ar_wait=0; end
      else if (ar_wait<2) begin m_axi_arready=0; ar_wait++; end
      else m_axi_arready=1;
      if (!m_axi_rvalid || r_consumed) begin
        if (mem_active && (trace_cycle%7 != 0)) begin
          m_axi_rvalid=1; m_axi_rlast=(mem_left==1);
          m_axi_rresp=(inject_error && !injection_seen && mem_beat==5) ? 2'b10 : 2'b00;
          for (int b=0;b<4;b++) m_axi_rdata[b*8+:8]=sample_byte(mem_addr+unsigned'(b));
        end else begin m_axi_rvalid=0; m_axi_rlast=0; m_axi_rresp=0; end
      end
      if (!stall_started && win_rsp_valid) begin stall_started=1; stall_left=4; end
      if (stall_left>0) begin win_rsp_ready=0; stall_left--; end
      else win_rsp_ready=stall_started;
    end
  end

  // Count accepted transactions, check held values, and validate every returned sample.
  always @(posedge clk) begin
    if (!rst_n) begin
      mem_active=0; mem_addr=0; mem_left=0; mem_bytes=0; mem_beat=0; r_consumed=0;
      previous_ar_hold=0; previous_r_hold=0; previous_rsp_hold=0;
    end else begin
      r_consumed=0;
      if (previous_ar_hold && (!m_axi_arvalid || m_axi_araddr!==saved_araddr ||
          m_axi_arlen!==saved_arlen || m_axi_arsize!==saved_arsize || m_axi_arburst!==saved_arburst))
        $fatal(1,"AXI read address changed under backpressure");
      if (previous_r_hold && (!m_axi_rvalid || m_axi_rdata!==saved_rdata ||
          m_axi_rresp!==saved_rresp || m_axi_rlast!==saved_rlast))
        $fatal(1,"AXI read response changed under backpressure");
      if (previous_rsp_hold && (!win_rsp_valid || win_rsp_tag!==saved_rsp_tag ||
          win_rsp_col!==saved_rsp_col || win_rsp_mask!==saved_rsp_mask ||
          win_rsp_data_packed!==saved_rsp_data || win_rsp_last!==saved_rsp_last ||
          win_rsp_error!==saved_rsp_error))
        $fatal(1,"window response changed under backpressure");
      previous_ar_hold=m_axi_arvalid && !m_axi_arready;
      if (previous_ar_hold) begin saved_araddr=m_axi_araddr; saved_arlen=m_axi_arlen; saved_arsize=m_axi_arsize; saved_arburst=m_axi_arburst; ar_stalls++; end
      previous_r_hold=m_axi_rvalid && !m_axi_rready;
      if (previous_r_hold) begin saved_rdata=m_axi_rdata; saved_rresp=m_axi_rresp; saved_rlast=m_axi_rlast; end
      previous_rsp_hold=win_rsp_valid && !win_rsp_ready;
      if (previous_rsp_hold) begin
        saved_rsp_tag=win_rsp_tag; saved_rsp_col=win_rsp_col; saved_rsp_mask=win_rsp_mask;
        saved_rsp_data=win_rsp_data_packed; saved_rsp_last=win_rsp_last; saved_rsp_error=win_rsp_error;
        rsp_stalls++;
      end
      if (m_axi_arvalid && m_axi_arready) begin
        if (mem_active || m_axi_rvalid || m_axi_arburst!=1 || m_axi_arsize!=2)
          $fatal(1,"unexpected or overlapping AXI read");
        mem_active=1; mem_addr=m_axi_araddr; mem_left=int'(m_axi_arlen)+1; mem_bytes=1<<m_axi_arsize; mem_beat=0;
        ar_count++;
      end
      if (m_axi_rvalid && m_axi_rready) begin
        if (!mem_active || m_axi_rlast!=(mem_left==1)) $fatal(1,"invalid AXI response length");
        r_consumed=1; r_beats++;
        if (m_axi_rresp!=0) begin r_error_beats++; injection_seen=1; end
        mem_addr+=mem_bytes; mem_left--; mem_beat++;
        if (mem_left==0) mem_active=0;
      end
      if (win_req_valid && win_req_ready) begin
        if (accepted>=8) $fatal(1,"unexpected window request");
        expected_q[accepted]=int'(win_req_q0); expected_tag[accepted]=win_req_tag; accepted++;
      end
      if (dut.g_im2col.u_frontend.u_cache.g_window.u_window.req_fire &&
          dut.g_im2col.u_frontend.u_cache.g_window.u_window.lookup_range) begin
        if (dut.g_im2col.u_frontend.u_cache.g_window.u_window.lookup_hit) hit_count++;
        else miss_count++;
      end
      if (win_rsp_valid && win_rsp_ready) begin
        if (retired>=accepted || win_rsp_tag!==expected_tag[retired] || !win_rsp_last)
          $fatal(1,"window tag/order/last mismatch retired=%0d tag=%0d",retired,win_rsp_tag);
        if (win_rsp_error) begin
          if (win_rsp_mask!==16'h0000) $fatal(1,"error response mask is nonzero");
          error_returns++;
        end else begin
          if (win_rsp_mask!==16'hffff || win_rsp_col!=0) $fatal(1,"window mask or column mismatch");
          for (int lane=0;lane<16;lane++) begin
            logic signed [7:0] expected;
            expected=sample_byte(32'h1340+32'(expected_q[retired]-320)+32'(lane));
            if (win_rsp_data[lane]!==16'(expected))
              $fatal(1,"window data mismatch tag=%0d lane=%0d q=%0d got=%0d expected=%0d",
                     win_rsp_tag,lane,expected_q[retired],win_rsp_data[lane],expected);
          end
          normal_returns++;
        end
        retired++;
      end
    end
  end

  task automatic trace_row(input string phase_name);
    $fdisplay(trace_fd,"%0d,%s,%0b,%0b,%0b,%0b,%0b,%0b,%0d,%08x,%08x,%0d,%0b,%0b,%0b,%0d,%08x,%04x,%0b,%0b,%064x,%04x,%04x,%0b,%0b,%08x,%0d,%0d,%0d,%0b,%0b,%08x,%0d,%0b,%0b,%0b,%0b,%0b,%0b,%0b,%0b,%0b,%0b,%0b,%0d,%0d,%0b,%0b,%0b,%08x,%0b,%0b,%0b,%0b,%0d,%0b,%0b",
      trace_cycle,phase_name,clk,rst_n,conv_cfg_valid,conv_cfg_ready,win_req_valid,win_req_ready,
      win_req_tag,win_req_p0,win_req_q0,win_req_cols,win_busy,win_rsp_valid,win_rsp_ready,win_rsp_tag,
      win_rsp_col,win_rsp_mask,win_rsp_last,win_rsp_error,win_rsp_data_packed,win_rsp_data[0],win_rsp_data[15],
      m_axi_arvalid,m_axi_arready,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,
      m_axi_rvalid,m_axi_rready,m_axi_rdata,m_axi_rresp,m_axi_rlast,
      conv_error,conv_busy,rd_busy,rd_done,dut.win_frontend_valid,dut.fe_tile_ready,
      dut.fe_wr_valid,dut.fe_input_ready,dut.fe_done,dut.fe_tile_error,
      dut.u_window_queue.count,dut.u_window_queue.active_count,dut.u_window_queue.failed,
      dut.fe_output_valid,dut.g_im2col.u_frontend.cache_port_valid,
      dut.g_im2col.u_frontend.request_addr_q,dut.g_im2col.u_frontend.cache_port_ready,
      dut.g_im2col.u_frontend.u_cache.g_window.u_window.req_fire,
      dut.g_im2col.u_frontend.u_cache.g_window.u_window.lookup_range,
      dut.g_im2col.u_frontend.u_cache.g_window.u_window.lookup_hit,
      dut.g_im2col.u_frontend.u_cache.g_window.u_window.fill_state,
      dut.g_im2col.u_frontend.cache_rsp_valid,dut.g_im2col.u_frontend.cache_rsp_ready);
  endtask

  initial begin
    if (!$value$plusargs("scenario=%d",scenario) || !$value$plusargs("trace=%s",trace_path))
      $fatal(1,"scenario and trace arguments required");
    trace_fd=$fopen(trace_path,"w");
    if (!trace_fd) $fatal(1,"cannot open trace");
    $fdisplay(trace_fd,"cycle,phase,clk,rst_n,conv_cfg_valid,conv_cfg_ready,win_req_valid,win_req_ready,win_req_tag,win_req_p0,win_req_q0,win_req_cols,win_busy,win_rsp_valid,win_rsp_ready,win_rsp_tag,win_rsp_col,win_rsp_mask,win_rsp_last,win_rsp_error,win_rsp_data,win_rsp_data0,win_rsp_data15,m_axi_arvalid,m_axi_arready,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_rvalid,m_axi_rready,m_axi_rdata,m_axi_rresp,m_axi_rlast,conv_error,conv_busy,rd_busy,rd_done,win_frontend_valid,fe_tile_ready,fe_wr_valid,fe_input_ready,fe_done,fe_tile_error,queue_count,queue_active_count,queue_failed,fe_output_valid,cache_port_valid,cache_request_addr,cache_port_ready,cache_req_fire,cache_lookup_range,cache_lookup_hit,cache_fill_state,cache_rsp_valid,cache_rsp_ready");
    forever begin
      #4; trace_row("pre");
      @(posedge clk); #1; trace_row("post"); trace_cycle++;
      @(negedge clk);
    end
  end

  task automatic configure;
    @(negedge clk); conv_cfg_valid=1;
    do @(posedge clk); while (!conv_cfg_ready);
    @(negedge clk); conv_cfg_valid=0;
  endtask
  task automatic send_window(input int q,input logic [1:0] tag);
    @(negedge clk); win_req_valid=1; win_req_p0=4; win_req_q0=32'(q); win_req_cols=16; win_req_tag=tag;
    do @(posedge clk); while (!win_req_ready);
    @(negedge clk); win_req_valid=0;
  endtask
  task automatic drain(input int goal);
    while (retired<goal) @(negedge clk);
    while (win_busy || rd_busy || mem_active || m_axi_rvalid) @(negedge clk);
    repeat (3) @(negedge clk);
  endtask

  initial begin
    conv_cfg='0;
    for(int i=0;i<4;i++) begin range_base[i]=0; range_end[i]=0; end
    conv_cfg.input_base=32'h1000; conv_cfg.input_h=5; conv_cfg.input_w=5; conv_cfg.input_c=64;
    conv_cfg.group_c=64; conv_cfg.group_offset=0; conv_cfg.kernel_h=3; conv_cfg.kernel_w=3;
    conv_cfg.output_h=3; conv_cfg.output_w=3; conv_cfg.stride_h=1; conv_cfg.stride_w=1;
    conv_cfg.dilation_h=1; conv_cfg.dilation_w=1; conv_cfg.pad_top=0; conv_cfg.pad_left=0;
    conv_cfg.input_offset=0; conv_cfg.input_s16=0; conv_cfg.bypass_cache=0;
    conv_cfg.windowed=1; conv_cfg.prefetch_enable=0;
    repeat (5) @(negedge clk); rst_n=1;
    configure();
    if (scenario==2) begin @(negedge clk); inject_error=1; end
    for (int i=0;i<4;i++) send_window(320+16*i,2'(i));
    drain(4);
    if (rsp_stalls<3 || ar_stalls<1) $fatal(1,"required backpressure was not exercised");
    if (scenario==1) begin
      if (normal_returns!=4 || error_returns!=0 || ar_count!=1 || r_beats!=32 || miss_count<1 || hit_count<1)
        $fatal(1,"cold-fill/hit scenario incomplete normal=%0d errors=%0d ar=%0d beats=%0d miss=%0d hit=%0d",
               normal_returns,error_returns,ar_count,r_beats,miss_count,hit_count);
    end else if (scenario==2) begin
      if (!injection_seen || r_error_beats!=1 || error_returns!=4 || normal_returns!=0 || !conv_error)
        $fatal(1,"error drain incomplete injected=%0d bad_beats=%0d errors=%0d normal=%0d conv_error=%0b",
               injection_seen,r_error_beats,error_returns,normal_returns,conv_error);
      @(negedge clk); inject_error=0;
      configure();
      for (int i=0;i<2;i++) send_window(320+16*i,2'(i));
      drain(6);
      if (normal_returns!=2 || error_returns!=4 || conv_error || ar_count!=2 || r_beats!=64)
        $fatal(1,"recovery incomplete normal=%0d errors=%0d ar=%0d beats=%0d conv_error=%0b",
               normal_returns,error_returns,ar_count,r_beats,conv_error);
    end else $fatal(1,"unsupported scenario");
    $display("LONG_DMA_PASS scenario=%0d accepted=%0d retired=%0d normal=%0d errors=%0d ar=%0d beats=%0d bad_beats=%0d cache_hits=%0d cache_misses=%0d rsp_stalls=%0d ar_stalls=%0d cycles=%0d",
             scenario,accepted,retired,normal_returns,error_returns,ar_count,r_beats,r_error_beats,hit_count,miss_count,rsp_stalls,ar_stalls,trace_cycle);
    $fclose(trace_fd);
    $finish;
  end
  initial begin #1000000; $fatal(1,"long DMA timeout"); end
endmodule
