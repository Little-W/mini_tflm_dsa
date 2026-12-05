// SPDX-License-Identifier: Apache-2.0
module window_error_top #(
  parameter int TILE=16, PE_COUNT=(TILE<8 ? TILE : 8), CACHE_SETS=128, CACHE_LINE_BYTES=16,
  parameter int BUS_WIDTH=32, WINDOW_LANES=4, SHARED_QUANT_ENABLE=0
)(
  input logic clk,rst_n,start,done_ready,inject_fault,inject_inflight,inject_early,stress_quant_backpressure,
  output logic [31:0] injected_errors,write_launches_in_failed,early_fault_events,
  output logic shared_quant_enabled, shared_quant_idle,
  output logic dma_idle,write_idle,
  input logic [31:0] config_words[40],
  output logic [31:0] pe_count,
  output logic [31:0] observed_window_elements, expected_window_elements,
  output logic ready,done_valid,
  output logic [1:0] error,
  output logic [31:0] stat_cycles,stat_compute,stat_dma_wait,cache_reads,
  output logic [31:0] cache_hits,cache_misses,cache_prefetch_lines,cache_prefetch_used,
  output logic [31:0] cache_prefetch_wasted,cache_prefetch_unused,cache_prefetch_bytes,cache_prefetch_late,
  output logic [31:0] quant_inputs,quant_consecutive,mac_quant_overlap,mac_write_overlap,all_overlap,
  output logic [31:0] write_bursts16,write_beats16,
  output logic [31:0] window_requests,window_completions,window_peak_outstanding,
  output logic [31:0] slot_requests[4],
  output logic [31:0] early_requests,owned_pending_cycles,held_responses,blocked_requests,protected_responses,
  output logic [31:0] window_response_beats,window_consecutive_responses,window_request_response_overlap,
  output logic m_axi_arvalid,input logic m_axi_arready,
  output logic [31:0] m_axi_araddr,output logic [7:0] m_axi_arlen,
  output logic [2:0] m_axi_arsize,output logic [1:0] m_axi_arburst,
  input logic m_axi_rvalid,output logic m_axi_rready,input logic [BUS_WIDTH-1:0] m_axi_rdata,
  input logic [1:0] m_axi_rresp,input logic m_axi_rlast,
  output logic m_axi_awvalid,input logic m_axi_awready,
  output logic [31:0] m_axi_awaddr,output logic [7:0] m_axi_awlen,
  output logic [2:0] m_axi_awsize,output logic [1:0] m_axi_awburst,
  output logic m_axi_wvalid,input logic m_axi_wready,output logic [BUS_WIDTH-1:0] m_axi_wdata,
  output logic [BUS_WIDTH/8-1:0] m_axi_wstrb,output logic m_axi_wlast,
  input logic m_axi_bvalid,output logic m_axi_bready,input logic [1:0] m_axi_bresp
);
  import vector_engine_pkg::*;
  localparam int DMA_SIZE=4*TILE;
  localparam int BUS_BYTES=BUS_WIDTH/8;
  vector_engine_cfg_t cfg;
  assign pe_count=32'(PE_COUNT);
  assign shared_quant_enabled=SHARED_QUANT_ENABLE;
  assign shared_quant_idle=engine.dw_shared_inflight==0;
  assign observed_window_elements=engine.window_received;
  assign expected_window_elements=engine.active;
  always_comb begin
    cfg='0;
    cfg.op=4'(config_words[0]); cfg.vector_s16=config_words[0][8];cfg.length=config_words[1];
    cfg.input_base=config_words[2];cfg.rhs_base=config_words[3];cfg.output_base=config_words[4];
    cfg.bias_base=config_words[5];cfg.multiplier_base=config_words[6];cfg.shift_base=config_words[7];
    cfg.output_offset=$signed(config_words[8]);cfg.activation_min=$signed(config_words[9]);cfg.activation_max=$signed(config_words[10]);
    cfg.image.input_base=config_words[2];
    cfg.image.input_h=16'(config_words[11]);cfg.image.input_w=16'(config_words[12]);
    cfg.image.input_c=16'(config_words[13]);cfg.image.group_c=16'(config_words[13]);
    cfg.image.kernel_h=16'(config_words[14]);cfg.image.kernel_w=16'(config_words[15]);
    cfg.image.output_h=16'(config_words[16]);cfg.image.output_w=16'(config_words[17]);
    cfg.image.stride_h=16'(config_words[18]);cfg.image.stride_w=16'(config_words[19]);
    cfg.image.dilation_h=16'(config_words[20]);cfg.image.dilation_w=16'(config_words[21]);
    cfg.image.pad_top=16'(config_words[22]);cfg.image.pad_left=16'(config_words[23]);
    cfg.image.input_offset=16'(config_words[24]);cfg.image.bypass_cache=config_words[25][0];
    cfg.add.input1_offset=$signed(config_words[26]);cfg.add.input2_offset=$signed(config_words[27]);
    cfg.add.input1_multiplier=$signed(config_words[28]);cfg.add.input1_shift=$signed(config_words[29]);
    cfg.add.input2_multiplier=$signed(config_words[30]);cfg.add.input2_shift=$signed(config_words[31]);
    cfg.add.left_shift=$signed(config_words[32]);cfg.add.output_multiplier=$signed(config_words[33]);
    cfg.add.output_shift=$signed(config_words[34]);
  end
  logic dma_cfg_valid,dma_cfg_ready,dma_conv_enable,dma_range_enable;
  conv_im2col_pkg::conv_cfg_t dma_conv_cfg;
  logic [31:0] dma_range_base[4];logic [32:0] dma_range_end[4];
  logic unused_coord_hint_ready,unused_coord_hint_ready_early,unused_coord_final_ready;
  logic unused_conv_error,unused_conv_busy,unused_bus_error,unused_kernel_eligible;
  logic unused_ia_granted,unused_ia_busy,unused_ia_done,unused_ia_wr_use_16bits;
  logic [1:0] unused_ia_wr_slot;
  logic [$clog2(TILE)-1:0] unused_ia_wr_row,unused_ia_wr_col_base;
  logic signed [15:0] unused_ia_wr_data[BUS_BYTES];
  logic unused_ia_wr_valid[BUS_BYTES];
  logic unused_kernel_granted,unused_kernel_busy,unused_kernel_done,unused_kernel_wr_slot;
  logic [$clog2(TILE)-1:0] unused_kernel_wr_row,unused_kernel_wr_col_base;
  logic signed [15:0] unused_kernel_wr_data[BUS_BYTES];
  logic unused_kernel_wr_valid[BUS_BYTES];
  logic unused_bias_granted,unused_bias_busy,unused_bias_done,unused_bias_wr_slot,unused_bias_wr_use_16bits;
  logic [$clog2(DMA_SIZE)-1:0] unused_bias_wr_row,unused_bias_wr_col_base,unused_dw_row;
  logic signed [7:0] unused_bias_wr_data[BUS_BYTES];
  logic unused_bias_wr_valid[BUS_BYTES];
  logic unused_quant_granted,unused_quant_busy,unused_quant_done,unused_quant_raw_valid;
  logic [BUS_WIDTH-1:0] unused_quant_raw_data;
  logic unused_oa_granted,unused_oa_src_wready,unused_oa_busy,unused_oa_done;
    logic win_req_valid,win_req_ready,win_rsp_valid,win_rsp_ready;
    logic [31:0] win_req_p0,win_req_q0,win_req_cols,win_rsp_col;
    logic [1:0] win_req_tag,win_rsp_tag;
    logic signed [15:0] win_rsp_data[WINDOW_LANES];
    logic [WINDOW_LANES-1:0] win_rsp_mask;
    logic win_rsp_last,win_rsp_error,win_busy;
  logic rd_req,rd_start,rd_granted,rd_im2col,rd_use_16bits,rd_busy,rd_done,rd_error;
  logic [31:0] rd_p0,rd_q0,rd_base_addr,rd_row_stride,rd_rows_to_read,rd_valid_cols;
  logic [BUS_WIDTH-1:0] rd_raw_data;
  logic [7:0] rd_burst_len_m1;logic rd_raw_valid;logic signed [15:0] rd_data[BUS_BYTES];logic rd_valid[BUS_BYTES];
  logic [$clog2(DMA_SIZE)-1:0] rd_col_base;
  logic wr_req,wr_start,wr_granted,src_wvalid,src_wready,wr_busy,wr_done,wr_error;
  logic [31:0] wr_base_addr,wr_row_stride,wr_rows_to_write;
  logic [BUS_WIDTH-1:0] src_wdata;
  logic [7:0] wr_burst_len_m1;logic [BUS_BYTES-1:0] src_wmask;
  logic quant_req_valid,quant_req_ready,quant_req_tag,quant_rsp_valid,quant_rsp_tag;
  logic quant_rsp_cancelled;
  logic [1:0] quant_rsp_cancelled_mask;
  logic signed [31:0] quant_req_accumulator[TILE],quant_req_multiplier[TILE];
  logic [5:0] quant_req_right[TILE];
  logic [TILE-1:0] quant_req_mask;
  logic signed [31:0] quant_req_offset,quant_req_minimum,quant_req_maximum;
  logic signed [7:0] quant_rsp_data[TILE];
  logic engine_response_valid,engine_response_ready,engine_response_error;
  logic response_allow,fault_target,dma_write_request;
  logic early_error_active;
  logic [1:0] early_error_tag;
  assign fault_target=inject_fault && injected_errors==0 && win_rsp_valid &&
    (inject_early ? (engine.input_ready[win_rsp_tag] && engine.input_reserved[win_rsp_tag]) :
     (win_rsp_last && window_completions==1));
  // 第一个像素进入待写队列后才返回第二个像素的错误响应。
  // 错误处理必须发送已接收的数据，并等待其写入响应。
  assign dma_write_request=wr_req && (!inject_fault || injected_errors!=0 || fault_target);
  assign response_allow=!fault_target || inject_early || (inject_inflight ?
    engine.dw_shared_inflight!=0 : (engine.u_writeback.pending_bytes!=0 && !wr_granted));
  assign win_rsp_ready=engine_response_ready && response_allow;
  assign engine_response_valid=win_rsp_valid && response_allow;
  assign engine_response_error=win_rsp_error || (fault_target && response_allow) ||
    (early_error_active && win_rsp_tag==early_error_tag);
  vector_engine #(.TILE(TILE),.DMA_SIZE(DMA_SIZE),.PE_COUNT(PE_COUNT),.BUS_WIDTH(BUS_WIDTH),
    .WINDOW_LANES(WINDOW_LANES)) engine(
    .win_rsp_valid(engine_response_valid),.win_rsp_ready(engine_response_ready),
    .o_weight_read_en(),.o_weight_read_addr(),.i_weight_read_valid(1'b0),.i_weight_read_data(128'd0),
    .o_weight_write_en(),.o_weight_write_addr(),.o_weight_write_data(),.o_weight_write_mask(),
    .o_ps_read_en(),.o_ps_read_addr(),.i_ps_read_valid(1'b0),.i_ps_read_data(512'd0),
    .o_ps_write_en(),.o_ps_write_addr(),.o_ps_write_data(),.i_storage_error(1'b0),
    .i_s16_bias('0),.i_s16_bias_ready(1'b0),.i_s16_snapshot_ready(1'b0),
    .i_s16_snapshot_retired(1'b0),.i_s16_backend_busy(1'b0),.i_s16_param_index('0),
    .o_s16_snapshot_valid(),.o_s16_snapshot_data(),.o_s16_snapshot_count(),.o_s16_snapshot_address(),
    .o_s16_snapshot_last(),.o_s16_accum_error(),.o_s16_range_event(),.o_s16_failed(),.o_s16_pool_fault(),
    .o_s16_param_multiplier(),.o_s16_param_shift(),.o_s16_activation_min(),.o_s16_activation_max(),
    .o_s16_bias_load_start(),.o_s16_bias_load_valid(),.o_s16_bias_load_done(),.o_s16_bias_load_error(),
    .i_s16_pool_start_ready(1'b0),.i_s16_pool_data_ready(1'b0),.i_s16_pool_write_done(1'b0),
    .i_s16_pool_write_error(1'b0),.i_s16_pool_write_busy(1'b0),.o_s16_pool_start(),
    .o_s16_pool_address(),.o_s16_pool_count(),.o_s16_pool_valid(),.o_s16_pool_channel(),
    .o_s16_pool_data(),.o_s16_pool_last(),.o_s16_pool_cancel(),
    .win_rsp_error(engine_response_error),.*);
  begin : g_shared_quant
    logic quant_backend_ready, quant_request_allow;
    logic [8:0] quant_wait_cycles;
    always_ff @(posedge clk) begin
      if (!rst_n || (start && ready)) quant_wait_cycles<=0;
      else if (stress_quant_backpressure && quant_req_valid && quant_wait_cycles<9'd300)
        quant_wait_cycles<=quant_wait_cycles+1;
    end
    // 在途错误场景先保存第二个窗口响应，再启动真实量化流水。
    assign quant_request_allow=(!inject_fault || !inject_inflight || fault_target) &&
        (!stress_quant_backpressure || quant_wait_cycles>=9'd300);
    assign quant_req_ready=quant_backend_ready && quant_request_allow;
    vector_shared_quant_test #(.TILE(TILE),.BUS_WIDTH(BUS_WIDTH)) u_quant (
      .quant_req_valid(quant_req_valid && quant_request_allow),.quant_req_ready(quant_backend_ready),.*);
  end
    assign stat_cycles=engine.tb_observer.stat_cycles;
    assign stat_compute=engine.tb_observer.stat_compute;
    assign stat_dma_wait=engine.tb_observer.stat_dma_wait;

  assign write_idle=engine.tb_observer.is_WB_IDLE;
  // 第二个窗口的末响应等待第一个像素完成量化并进入写入队列。
  always_ff @(posedge clk) begin
    if (!rst_n || (start && ready)) begin
      injected_errors<=0;write_launches_in_failed<=0;early_fault_events<=0;
      early_error_active<=0;early_error_tag<=0;
      early_requests<=0;owned_pending_cycles<=0;held_responses<=0;blocked_requests<=0;protected_responses<=0;
      for (int slot=0;slot<4;slot++) slot_requests[slot]<=0;
    end else begin
      if (engine.window_request_fire) begin
        assert(!engine.input_reserved[engine.wf_bank]);
        slot_requests[engine.wf_bank]<=slot_requests[engine.wf_bank]+1;
        if (engine.input_ready[engine.wf_bank]) early_requests<=early_requests+1;
      end
      if (|(engine.input_ready & engine.input_reserved)) owned_pending_cycles<=owned_pending_cycles+1;
      if (win_rsp_valid && !win_rsp_ready) held_responses<=held_responses+1;
      if (engine.u_address.window_slot_available && engine.input_reserved[engine.wf_bank] && win_req_ready) begin
        assert(!win_req_valid);
        blocked_requests<=blocked_requests+1;
      end
      if (engine.win_rsp_valid && engine.input_ready[engine.win_rsp_tag] && !engine.state_failed && !engine.win_rsp_error) begin
        assert(!engine.win_rsp_ready);
        protected_responses<=protected_responses+1;
      end
      if (engine.window_response_fire && !engine.state_failed && !engine.win_rsp_error) begin
        assert(engine.input_reserved[engine.win_rsp_tag]);
        assert(!engine.input_ready[engine.win_rsp_tag]);
      end
      if (fault_target && response_allow && win_rsp_valid && win_rsp_ready) begin
        if (inject_early) begin
          assert(engine.input_ready[win_rsp_tag] && engine.input_reserved[win_rsp_tag]);
          early_fault_events<=early_fault_events+1;
          early_error_active<=!win_rsp_last;
          early_error_tag<=win_rsp_tag;
        end else if (inject_inflight) begin
          assert(window_requests==2 && window_completions==1);
          assert(SHARED_QUANT_ENABLE && engine.dw_shared_inflight!=0);
        end else begin
          assert(window_requests==2 && window_completions==1);
          assert(engine.u_writeback.pending_bytes!=0 && !wr_granted);
        end
        injected_errors<=injected_errors+1;
      end
      if (early_error_active && win_rsp_valid && win_rsp_ready && win_rsp_last && win_rsp_tag==early_error_tag)
        early_error_active<=0;
      if (wr_start && engine.tb_observer.is_FAILED) begin
        assert(wr_granted && !wr_busy);
        write_launches_in_failed<=write_launches_in_failed+1;
      end
      if (done_valid) begin
        assert(dma_idle && write_idle && shared_quant_idle);
        assert(window_requests==window_completions);
      end
    end
  end
  assign window_requests=dma.u_dma.tb_observer.win_stat_requests;
  assign window_completions=dma.u_dma.tb_observer.win_stat_completions;
  assign window_peak_outstanding=dma.u_dma.tb_observer.win_stat_peak_outstanding;
  assign window_response_beats=dma.u_dma.tb_observer.win_stat_response_beats;
  assign window_consecutive_responses=dma.u_dma.tb_observer.win_stat_consecutive_responses;
  assign window_request_response_overlap=dma.u_dma.tb_observer.win_stat_request_response_overlap;
  logic mac_active,quant_issue,quant_active,write_active;
  logic previous_quant_issue,write16;
  logic [31:0] write16_beats;
  assign mac_active=engine.depthwise && engine.tb_observer.is_EXECUTE;
  assign quant_active=engine.depthwise && engine.dw_shared_inflight!=0 &&
    !engine.tb_observer.is_FAILED;
  assign quant_issue=engine.dw_shared_fire &&
    !engine.tb_observer.is_FAILED;
  assign write_active=engine.depthwise && !engine.tb_observer.is_WB_IDLE;
  assign cache_prefetch_lines=dma.u_dma.tb_observer.conv_stat_prefetch_lines;
  assign cache_prefetch_used=dma.u_dma.tb_observer.conv_stat_prefetch_used;
  assign cache_prefetch_wasted=dma.u_dma.tb_observer.conv_stat_prefetch_wasted;
  assign cache_prefetch_unused=dma.u_dma.tb_observer.conv_stat_prefetch_unused;
  assign cache_prefetch_bytes=dma.u_dma.tb_observer.conv_stat_prefetch_bytes;
  assign cache_prefetch_late=dma.u_dma.tb_observer.conv_stat_prefetch_late;
  always_ff @(posedge clk) begin
    if (!rst_n || (start && ready)) begin
      quant_inputs<=0;quant_consecutive<=0;mac_quant_overlap<=0;mac_write_overlap<=0;all_overlap<=0;
      write_bursts16<=0;write_beats16<=0;write16<=0;write16_beats<=0;
      previous_quant_issue<=0;
    end else begin
      previous_quant_issue<=quant_issue;
      if (quant_issue) begin
        assert($countones(quant_req_mask)==engine.active);
        quant_inputs<=quant_inputs+32'($countones(quant_req_mask));
      end
      if (quant_issue && previous_quant_issue) quant_consecutive<=quant_consecutive+1;
      if (mac_active && quant_active) mac_quant_overlap<=mac_quant_overlap+1;
      if (mac_active && write_active) mac_write_overlap<=mac_write_overlap+1;
      if (mac_active && quant_active && write_active) all_overlap<=all_overlap+1;
      if (wr_start) begin
        write16<=engine.depthwise && engine.u_writeback.total_bytes==16 &&
                 engine.u_writeback.lane_offset==0;
        write16_beats<=0;
        if (engine.depthwise && engine.u_writeback.total_bytes==16 &&
            engine.u_writeback.lane_offset==0) begin
          assert(wr_burst_len_m1==16/BUS_BYTES-1);
          write_bursts16<=write_bursts16+1;
        end
      end
      if (write16 && src_wvalid && src_wready) begin
        write16_beats<=write16_beats+1;write_beats16<=write_beats16+1;
        assert(src_wmask=={BUS_BYTES{1'b1}});
      end
      if (write16 && wr_done) begin assert(write16_beats==16/BUS_BYTES);write16<=0;end
    end
  end
  axi_block_dma_arbiter #(.SIZE(TILE),.DMA_SIZE(DMA_SIZE),.DATA_WIDTH(16),.BUS_WIDTH(BUS_WIDTH),.WINDOW_LANES(WINDOW_LANES),
    .CONV_CACHE_SETS(CACHE_SETS),.CONV_LINE_BYTES(CACHE_LINE_BYTES)) dma(
    .clk,.rst_n,.abort(1'b0),.conv_cfg_valid(dma_cfg_valid),.conv_cfg_ready(dma_cfg_ready),
    .conv_enable(dma_conv_enable),.dma_range_enable,.conv_cfg(dma_conv_cfg),
    .conv_sched_r(32'd0),.conv_sched_groups(32'd0),
    .coord_hint_valid(1'b0),.coord_hint_ready(unused_coord_hint_ready),
    .coord_hint_ready_early(unused_coord_hint_ready_early),.coord_hint_id(16'd0),
    .coord_hint_config(16'd0),.coord_hint_p0(32'd0),.coord_hint_q0(32'd0),
    .coord_final_valid(1'b0),.coord_final_ready(unused_coord_final_ready),
    .coord_final_id(16'd0),.coord_final_config(16'd0),.coord_final_fields(192'd0),
    .coord_cancel_valid(1'b0),.coord_cancel_id(16'd0),.coord_cancel_config(16'd0),.coord_cancel_all(1'b0),
    .conv_range_base(dma_range_base),.conv_range_end(dma_range_end),
    .conv_error(unused_conv_error),.conv_busy(unused_conv_busy),
    .ia_req(1'b0),.ia_start(1'b0),.ia_linear_read_mode(1'b0),.ia_base_addr(32'd0),
    .ia_row_stride(32'd0),.ia_rows_to_read(32'd0),.ia_burst_len_m1(8'd0),.ia_slot_id(2'd0),.ia_use_16bits(1'b0),.ia_lhs_zp(32'd0),
    .ia_granted(unused_ia_granted),.ia_im2col(1'b0),.ia_p0(32'd0),.ia_q0(32'd0),.ia_group(32'd0),
    .ia_busy(unused_ia_busy),.ia_done(unused_ia_done),.ia_wr_slot(unused_ia_wr_slot),
    .ia_wr_row(unused_ia_wr_row),.ia_wr_col_base(unused_ia_wr_col_base),
    .ia_wr_data(unused_ia_wr_data),.ia_wr_valid(unused_ia_wr_valid),
    .ia_wide_im2col(1'b0),.ia_wr_use_16bits(unused_ia_wr_use_16bits),
    .kernel_req(1'b0),.kernel_start(1'b0),.kernel_linear_read_mode(1'b0),.kernel_base_addr(32'd0),
    .kernel_row_stride(32'd0),.kernel_rows_to_read(32'd0),.kernel_burst_len_m1(8'd0),.kernel_slot_id(1'b0),.kernel_use_16bits(1'b0),.kernel_lhs_zp(32'd0),
    .kernel_granted(unused_kernel_granted),.kernel_im2col(1'b0),.kernel_p0(32'd0),.kernel_q0(32'd0),.kernel_group(32'd0),
    .kernel_busy(unused_kernel_busy),.kernel_done(unused_kernel_done),.kernel_wr_slot(unused_kernel_wr_slot),
    .kernel_wr_row(unused_kernel_wr_row),.kernel_wr_col_base(unused_kernel_wr_col_base),
    .kernel_wr_data(unused_kernel_wr_data),.kernel_wr_valid(unused_kernel_wr_valid),
    .bias_req(1'b0),.bias_start(1'b0),.bias_linear_read_mode(1'b0),.bias_base_addr(32'd0),
    .bias_row_stride(32'd0),.bias_rows_to_read(32'd0),.bias_burst_len_m1(8'd0),.bias_slot_id(1'b0),.bias_use_16bits(1'b0),.bias_lhs_zp(32'd0),
    .bias_granted(unused_bias_granted),.bias_busy(unused_bias_busy),.bias_done(unused_bias_done),
    .bias_wr_slot(unused_bias_wr_slot),.bias_wr_row(unused_bias_wr_row),.bias_wr_col_base(unused_bias_wr_col_base),
    .bias_wr_data(unused_bias_wr_data),.bias_wr_valid(unused_bias_wr_valid),.bias_wr_use_16bits(unused_bias_wr_use_16bits),
    .quant_req(1'b0),.quant_start(1'b0),.quant_linear_read_mode(1'b0),.quant_base_addr(32'd0),
    .quant_row_stride(32'd0),.quant_rows_to_read(32'd0),.quant_burst_len_m1(8'd0),.quant_slot_id(1'b0),.quant_use_16bits(1'b0),.quant_lhs_zp(32'd0),
    .quant_granted(unused_quant_granted),.quant_busy(unused_quant_busy),.quant_done(unused_quant_done),
    .quant_raw_data(unused_quant_raw_data),.quant_raw_valid(unused_quant_raw_valid),
    .oa_req(1'b0),.oa_start(1'b0),.oa_base_addr(32'd0),.oa_row_stride(32'd0),
    .oa_rows_to_read(32'd0),.oa_burst_len_m1(8'd0),.oa_src_wdata({BUS_WIDTH{1'b0}}),.oa_src_wmask({BUS_BYTES{1'b0}}),.oa_src_wvalid(1'b0),
    .oa_granted(unused_oa_granted),.oa_src_wready(unused_oa_src_wready),.oa_busy(unused_oa_busy),.oa_done(unused_oa_done),
            .win_req_valid,.win_req_ready,.win_req_p0,.win_req_q0,.win_req_cols,.win_req_tag,
            .win_rsp_valid,.win_rsp_ready,.win_rsp_tag,.win_rsp_col,.win_rsp_data,.win_rsp_mask,
            .win_rsp_last,.win_rsp_error,.win_busy,
    .dw_req(rd_req),.dw_start(rd_start),.dw_granted(rd_granted),.dw_im2col(rd_im2col),
    .dw_p0(rd_p0),.dw_q0(rd_q0),.dw_group(32'd0),.dw_linear_read_mode(1'b0),.dw_lhs_zp(32'sd0),
    .dw_base_addr(rd_base_addr),.dw_row_stride(rd_row_stride),.dw_row(unused_dw_row),
    .dw_rows_to_read(rd_rows_to_read),.dw_valid_cols(rd_valid_cols),.dw_burst_len_m1(rd_burst_len_m1),
    .dw_use_16bits(rd_use_16bits),.dw_busy(rd_busy),.dw_done(rd_done),.dw_error(rd_error),
    .dw_data(rd_data),.dw_valid(rd_valid),.dw_col_base(rd_col_base),.dw_raw_data(rd_raw_data),.dw_raw_valid(rd_raw_valid),
    .dw_wr_req(dma_write_request),.dw_wr_start(wr_start),.dw_wr_granted(wr_granted),.dw_wr_base_addr(wr_base_addr),
    .dw_wr_row_stride(wr_row_stride),.dw_wr_rows_to_write(wr_rows_to_write),.dw_wr_burst_len_m1(wr_burst_len_m1),
    .dw_src_wdata(src_wdata),.dw_src_wmask(src_wmask),.dw_src_wvalid(src_wvalid),.dw_src_wready(src_wready),
    .dw_wr_busy(wr_busy),.dw_wr_done(wr_done),.dw_wr_error(wr_error),
    .m_axi_arvalid,.m_axi_arready,.m_axi_araddr,.m_axi_arlen,.m_axi_arsize,.m_axi_arburst,
    .m_axi_rvalid,.m_axi_rready,.m_axi_rdata,.m_axi_rresp,.m_axi_rlast,
    .m_axi_awvalid,.m_axi_awready,.m_axi_awaddr,.m_axi_awlen,.m_axi_awsize,.m_axi_awburst,
    .m_axi_wvalid,.m_axi_wready,.m_axi_wdata,.m_axi_wstrb,.m_axi_wlast,
    .m_axi_bvalid,.m_axi_bready,.m_axi_bresp,
    .idle(dma_idle),.bus_error(unused_bus_error),.o_kernel_eligible(unused_kernel_eligible)
  );
    assign cache_reads=dma.tb_observer.conv_stat_read_bytes;
    assign cache_hits=dma.tb_observer.conv_stat_hits;
    assign cache_misses=dma.tb_observer.conv_stat_misses;

endmodule
