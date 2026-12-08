// SPDX-License-Identifier: Apache-2.0
module vector_engine_dma_top #(parameter int TILE=16, PE_COUNT=(TILE<8 ? TILE : 8), CACHE_SETS=128, CACHE_LINE_BYTES=16, BUS_WIDTH=32,
  WINDOW_LANES=BUS_WIDTH/8, parameter bit S16_WINDOW_COALESCE=1'b0,
  parameter bit SHARED_STORAGE_ENABLE=1'b0, parameter bit REGISTER_DMA_BUS_ERROR=1'b1, parameter int SHARED_STORAGE_ADDR_WIDTH=12,
  SHARED_BANK_BYTES=4096, SHARED_BANK_COUNT=8, SHARED_IA_BANKS=1)(
  input logic clk,rst_n,start,done_ready,sim_abort,
  input logic [31:0] config_words[40],
  output logic [31:0] pe_count,
  output logic [31:0] quant_lane_count,
  output logic [31:0] observed_window_elements, expected_window_elements,
  output logic ready,done_valid,o_sim_bus_error_seen,
  output logic [1:0] error,
  output logic [31:0] stat_cycles,stat_compute,stat_dma_wait,cache_reads,
  output logic [31:0] cache_hits,cache_misses,cache_prefetch_lines,cache_prefetch_used,
  output logic [31:0] cache_prefetch_wasted,cache_prefetch_unused,cache_prefetch_bytes,cache_prefetch_late,
  output logic [31:0] quant_inputs,quant_consecutive,mac_quant_overlap,mac_write_overlap,all_overlap,
  output logic [31:0] write_bursts16,write_beats16,
  output logic [31:0] window_requests,window_completions,window_peak_outstanding,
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
  assign quant_lane_count=32'd2;
  assign observed_window_elements=engine.window_received;
  assign expected_window_elements=32'(engine.active);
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
  logic quant_rsp_cancelled;logic [1:0] quant_rsp_cancelled_mask;
  logic signed [31:0] quant_req_accumulator[TILE],quant_req_multiplier[TILE];
  logic [5:0] quant_req_right[TILE];
  logic [TILE-1:0] quant_req_mask;
  logic signed [31:0] quant_req_offset,quant_req_minimum,quant_req_maximum;
  logic signed [7:0] quant_rsp_data[TILE];
  logic o_weight_read_en,o_weight_write_en,i_weight_read_valid;
  logic [SHARED_STORAGE_ADDR_WIDTH-1:0] o_weight_read_addr,o_weight_write_addr;
  logic [127:0] o_weight_write_data,i_weight_read_data;
  logic [15:0] o_weight_write_mask;
  logic o_ps_read_en,o_ps_write_en,i_ps_read_valid,i_storage_error;
  logic [SHARED_STORAGE_ADDR_WIDTH-1:0] o_ps_read_addr,o_ps_write_addr;
  logic [511:0] o_ps_write_data,i_ps_read_data;
  logic [1023:0] i_s16_bias;
  logic i_s16_bias_ready;
  logic i_s16_snapshot_ready,i_s16_snapshot_retired,i_s16_backend_busy;
  logic [4:0] i_s16_param_index;
  logic o_s16_snapshot_valid,o_s16_snapshot_last,o_s16_accum_error;
  logic [1023:0] o_s16_snapshot_data;
  logic [4:0] o_s16_snapshot_count;
  logic [31:0] o_s16_snapshot_address;
  logic signed [31:0] o_s16_param_multiplier;
  logic signed [6:0] o_s16_param_shift;
  logic signed [15:0] o_s16_activation_min,o_s16_activation_max;
  logic o_s16_bias_load_start,o_s16_bias_load_valid,o_s16_bias_load_done,o_s16_bias_load_error;
  logic s16_mode,s16_pool_mode,s16_any,s16_bias_absent,dma_idle,dma_bus_error,s16_range_error,s16_bus_error,raw_storage_error;
  logic sim_abort_pending,s16_ps_drain_ready;
  logic s16_quant_req_valid,s16_quant_req_ready,s16_quant_rsp_valid,s16_quant_rsp_ready,s16_quant_rsp_error,s16_quant_flush,s16_quant_idle;
  logic [4:0] s16_quant_req_tag,s16_quant_rsp_tag;
  logic signed [63:0] s16_quant_req_acc;
  logic signed [31:0] s16_quant_req_multiplier;
  logic signed [6:0] s16_quant_req_shift;
  logic signed [15:0] s16_quant_req_min,s16_quant_req_max,s16_quant_rsp_data;
  logic i_s16_pool_start_ready,i_s16_pool_data_ready,i_s16_pool_write_done,i_s16_pool_write_error,i_s16_pool_write_busy;
  logic o_s16_pool_start,o_s16_pool_valid,o_s16_pool_last,o_s16_pool_cancel;
  logic [31:0] o_s16_pool_address;
  logic [4:0] o_s16_pool_count,o_s16_pool_channel;
  logic signed [15:0] o_s16_pool_data;
  logic e_ps_read_en,e_ps_write_en,b_ps_read_en,b_ps_write_en;
  logic [SHARED_STORAGE_ADDR_WIDTH-1:0] e_ps_read_addr,e_ps_write_addr,b_ps_read_addr,b_ps_write_addr;
  logic [511:0] e_ps_write_data,b_ps_write_data;
  logic e_wr_req,e_wr_start,e_src_wvalid,b_wr_req,b_wr_start,b_src_wvalid;
  logic [31:0] e_wr_base,e_wr_stride,e_wr_rows,b_wr_base,b_wr_rows;
  logic [7:0] e_wr_len,b_wr_len;
  logic [BUS_WIDTH-1:0] e_src_wdata,b_src_wdata;
  logic [BUS_BYTES-1:0] e_src_wmask,b_src_wmask;
  logic signed [63:0] loaded_bias[16];
  logic bias_ready,bias_fault,bias_done;
  logic [7:0] bias_offset;
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin s16_mode<=0;s16_pool_mode<=0;s16_bias_absent<=1;bias_offset<=0;bias_done<=0;o_sim_bus_error_seen<=0;sim_abort_pending<=0;end
    else begin
      if(start && ready) begin
        s16_mode<=cfg.op==DW_S8 && cfg.vector_s16;
        s16_pool_mode<=(cfg.op==AVGPOOL_S8 || cfg.op==MAXPOOL_S8) && cfg.vector_s16;
        s16_bias_absent<=cfg.bias_base==0;
        o_sim_bus_error_seen<=0;
      end
      if(s16_any && dma_bus_error) o_sim_bus_error_seen<=1;
      if(s16_any && dma_bus_error) sim_abort_pending<=1;
      else if(done_valid && done_ready) sim_abort_pending<=0;
      if(o_s16_bias_load_start) begin bias_offset<=0;bias_done<=0;end
      else if(o_s16_bias_load_valid) bias_offset<=bias_offset+8'(BUS_BYTES);
      if(o_s16_bias_load_done && !o_s16_bias_load_error) bias_done<=1;
    end
  end
  for(genvar s16_lane=0;s16_lane<16;s16_lane++) begin : g_s16_bias
    assign i_s16_bias[64*s16_lane+:64]=s16_bias_absent ? 64'd0 : loaded_bias[s16_lane];
  end
  assign i_s16_bias_ready=s16_bias_absent || (bias_ready && bias_done && !bias_fault);
  s16_bias_loader #(.p_bus_width(BUS_WIDTH)) u_s16_bias (
    .clk(clk),.rst_n(rst_n),.i_flush(engine.state_failed),.i_start(o_s16_bias_load_start),.i_bias_present(1'b1),
    .i_active(o_s16_snapshot_count),.i_valid(o_s16_bias_load_valid),.i_byte_offset({24'd0,bias_offset}),
    .i_data(rd_raw_data),.i_error(o_s16_bias_load_done && o_s16_bias_load_error),.o_ready(bias_ready),.o_fault(bias_fault),.o_bias(loaded_bias));
  assign o_ps_read_en=s16_mode ? b_ps_read_en : e_ps_read_en;
  assign o_ps_write_en=s16_mode ? b_ps_write_en : e_ps_write_en;
  assign o_ps_read_addr=s16_mode ? b_ps_read_addr : e_ps_read_addr;
  assign o_ps_write_addr=s16_mode ? b_ps_write_addr : e_ps_write_addr;
  assign o_ps_write_data=s16_mode ? b_ps_write_data : e_ps_write_data;
  assign s16_any=s16_mode || s16_pool_mode;
  assign wr_req=s16_any ? b_wr_req : e_wr_req;
  assign wr_start=s16_any ? b_wr_start : e_wr_start;
  assign wr_base_addr=s16_any ? b_wr_base : e_wr_base;
  assign wr_row_stride=s16_any ? 32'd0 : e_wr_stride;
  assign wr_rows_to_write=s16_any ? b_wr_rows : e_wr_rows;
  assign wr_burst_len_m1=s16_any ? b_wr_len : e_wr_len;
  assign src_wdata=s16_any ? b_src_wdata : e_src_wdata;
  assign src_wmask=s16_any ? b_src_wmask : e_src_wmask;
  assign src_wvalid=s16_any ? b_src_wvalid : e_src_wvalid;
  s16_dw_backend #(.p_bus_width(BUS_WIDTH),.p_addr_width(SHARED_STORAGE_ADDR_WIDTH)) u_s16_backend (
    .clk(clk),.rst_n(rst_n),.i_enable(s16_mode),.i_flush(engine.state_failed || sim_abort_pending),.i_dma_abort(sim_abort || sim_abort_pending),
    .i_storage_error(raw_storage_error),
    .i_pool_mode(s16_pool_mode),.i_pool_start(o_s16_pool_start),.o_pool_start_ready(i_s16_pool_start_ready),
    .i_pool_address(o_s16_pool_address),.i_pool_count(o_s16_pool_count),.i_pool_data_valid(o_s16_pool_valid),
    .o_pool_data_ready(i_s16_pool_data_ready),.i_pool_channel(o_s16_pool_channel),.i_pool_data(o_s16_pool_data),
    .i_pool_cancel(o_s16_pool_cancel),.o_pool_write_done(i_s16_pool_write_done),
    .o_pool_write_error(i_s16_pool_write_error),.o_pool_write_busy(i_s16_pool_write_busy),
    .i_snapshot_valid(o_s16_snapshot_valid),.o_snapshot_ready(i_s16_snapshot_ready),.i_snapshot_data(o_s16_snapshot_data),
    .i_snapshot_count(o_s16_snapshot_count),.i_snapshot_address(o_s16_snapshot_address),.o_param_index(i_s16_param_index),
    .i_param_multiplier(o_s16_param_multiplier),.i_param_shift(o_s16_param_shift),.i_activation_min(o_s16_activation_min),
    .i_activation_max(o_s16_activation_max),.o_ps_write_en(b_ps_write_en),.o_ps_write_addr(b_ps_write_addr),
    .o_ps_write_data(b_ps_write_data),.o_ps_read_en(b_ps_read_en),.o_ps_read_addr(b_ps_read_addr),
    .i_ps_read_valid(i_ps_read_valid),.i_ps_read_data(i_ps_read_data),.i_ps_drain_ready(s16_ps_drain_ready),.o_dw_wr_req(b_wr_req),.i_dw_wr_granted(wr_granted),
    .o_quant_req_valid(s16_quant_req_valid),.i_quant_req_ready(s16_quant_req_ready),.o_quant_req_tag(s16_quant_req_tag),
    .o_quant_req_acc(s16_quant_req_acc),.o_quant_req_multiplier(s16_quant_req_multiplier),.o_quant_req_shift(s16_quant_req_shift),
    .o_quant_req_min(s16_quant_req_min),.o_quant_req_max(s16_quant_req_max),.i_quant_rsp_valid(s16_quant_rsp_valid),
    .o_quant_rsp_ready(s16_quant_rsp_ready),.i_quant_rsp_tag(s16_quant_rsp_tag),.i_quant_rsp_data(s16_quant_rsp_data),
    .i_quant_rsp_error(s16_quant_rsp_error),.o_quant_flush(s16_quant_flush),.i_quant_idle(s16_quant_idle),
    .o_dw_wr_start(b_wr_start),.o_dw_wr_base(b_wr_base),.o_dw_wr_rows(b_wr_rows),.o_dw_wr_burst_len_m1(b_wr_len),
    .o_dw_src_wdata(b_src_wdata),.o_dw_src_wmask(b_src_wmask),.o_dw_src_wvalid(b_src_wvalid),.i_dw_src_wready(src_wready),
    .i_dw_wr_busy(wr_busy),.i_dw_wr_done(wr_done),.i_dw_wr_error(wr_error),.i_dma_idle(dma_idle),
    .o_snapshot_retired(i_s16_snapshot_retired),.o_busy(i_s16_backend_busy),.o_range_error(s16_range_error),.o_bus_error(s16_bus_error));
  vector_engine #(.TILE(TILE),.DMA_SIZE(DMA_SIZE),.PE_COUNT(PE_COUNT),.BUS_WIDTH(BUS_WIDTH),
    .WINDOW_LANES(WINDOW_LANES),
    .SHARED_STORAGE_ENABLE(SHARED_STORAGE_ENABLE),.SHARED_STORAGE_ADDR_WIDTH(SHARED_STORAGE_ADDR_WIDTH)) engine(
    .o_s16_range_event(),.o_s16_failed(),.o_s16_pool_fault(),
    .o_ps_read_en(e_ps_read_en),.o_ps_read_addr(e_ps_read_addr),.o_ps_write_en(e_ps_write_en),
    .o_ps_write_addr(e_ps_write_addr),.o_ps_write_data(e_ps_write_data),
    .wr_req(e_wr_req),.wr_start(e_wr_start),.wr_base_addr(e_wr_base),.wr_row_stride(e_wr_stride),
    .wr_rows_to_write(e_wr_rows),.wr_burst_len_m1(e_wr_len),.src_wdata(e_src_wdata),.src_wmask(e_src_wmask),.src_wvalid(e_src_wvalid),
    .*);
  if (SHARED_STORAGE_ENABLE) begin : g_shared_storage
    logic storage_active,storage_cfg_valid,storage_idle,storage_ps_idle,adapter_error,ram_error;
    logic [1:0] ia_read_en,ia_write_en;
    logic [SHARED_STORAGE_ADDR_WIDTH-1:0] ia_read_addr[2],ia_write_addr[2];
    logic [127:0] ia_read_data[2],ia_write_data[2],ia_shared_write_data;
    logic [15:0] ia_write_mask[2];
    logic [3:0] ps_read_en,ps_write_en;
    logic [SHARED_STORAGE_ADDR_WIDTH-1:0] ps_read_addr[4],ps_write_addr[4];
    logic [127:0] ps_read_data[4],ps_write_data[4];
    logic [511:0] expected_snapshot[2];
    logic expected_ps_read_address;
    logic previous_weight_read,previous_ps_read;
    longint unsigned weight_write_bytes,weight_reads,snapshot_writes,snapshot_reads;

    assign storage_cfg_valid=start && ready;
    assign raw_storage_error=adapter_error || ram_error;
    assign i_storage_error=raw_storage_error || (s16_any && (s16_range_error || s16_bus_error || sim_abort || sim_abort_pending)) ||
        (s16_mode && (o_s16_accum_error || bias_fault));
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) storage_active<=1'b0;
      else if (storage_cfg_valid) storage_active<=1'b1;
      else if (done_valid && done_ready) storage_active<=1'b0;
    end
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) s16_ps_drain_ready<=0;
      else s16_ps_drain_ready<=storage_ps_idle && !o_ps_read_en && !o_ps_write_en;
    end
    vector_shared_store #(.p_bank_bytes(SHARED_BANK_BYTES),.p_total_bytes(SHARED_BANK_BYTES*SHARED_BANK_COUNT),
      .p_addr_width(SHARED_STORAGE_ADDR_WIDTH),.p_bank_count_width(4),.p_fixed_ps_channels(1'b1)) u_store (
      .clk,.rst_n,.i_cfg_valid(storage_cfg_valid),.i_cfg_ia_banks(4'(SHARED_IA_BANKS)),
      .i_enable(storage_active),.i_flush(1'b0),.o_idle(storage_idle),.o_ps_idle(storage_ps_idle),.o_error(adapter_error),
      .i_weight_read_en(o_weight_read_en),.i_weight_read_addr(o_weight_read_addr),
      .o_weight_read_valid(i_weight_read_valid),.o_weight_read_data(i_weight_read_data),
      .i_weight_write_en(o_weight_write_en),.i_weight_write_addr(o_weight_write_addr),
      .i_weight_write_data(o_weight_write_data),.i_weight_write_mask(o_weight_write_mask),
      .i_ps_read_en(o_ps_read_en),.i_ps_read_addr(o_ps_read_addr),
      .o_ps_read_valid(i_ps_read_valid),.o_ps_read_data(i_ps_read_data),
      .i_ps_write_en(o_ps_write_en),.i_ps_write_addr(o_ps_write_addr),.i_ps_write_data(o_ps_write_data),
      .o_ia_read_en(ia_read_en),.o_ia_write_en(ia_write_en),
      .o_ia_read_addr(ia_read_addr),.o_ia_write_addr(ia_write_addr),
      .i_ia_read_data(ia_read_data),.o_ia_write_data(ia_write_data),.o_ia_write_mask(ia_write_mask),
      .o_ia_shared_write_data(ia_shared_write_data),
      .o_ps_read_en(ps_read_en),.o_ps_write_en(ps_write_en),
      .o_ps_read_addr(ps_read_addr),.o_ps_write_addr(ps_write_addr),
      .i_ps_read_data(ps_read_data),.o_ps_write_data(ps_write_data));
    ia_ps_channel_ram #(.p_bank_bytes(SHARED_BANK_BYTES),.p_total_bytes(SHARED_BANK_BYTES*SHARED_BANK_COUNT),
      .p_addr_width(SHARED_STORAGE_ADDR_WIDTH),.p_bank_count_width(4)) u_ram (
      .clk,.rst_n,.i_cfg_valid(storage_cfg_valid),.i_cfg_ia_banks(4'(SHARED_IA_BANKS)),.o_capacity_fault(ram_error),
      .i_ia_read_en(ia_read_en),.i_ia_write_en(ia_write_en),
      .i_ia_read_addr(ia_read_addr),.i_ia_write_addr(ia_write_addr),
      .o_ia_read_data(ia_read_data),.i_ia_write_data(ia_write_data),
      .i_ia_shared_write_data(ia_shared_write_data),.i_ia_write_mask(ia_write_mask),
      .i_ps_read_en(ps_read_en),.i_ps_write_en(ps_write_en),
      .i_ps_read_addr(ps_read_addr),.i_ps_write_addr(ps_write_addr),
      .o_ps_read_data(ps_read_data),.i_ps_write_data(ps_write_data));

    // 使用实际共享 RAM 检查同步返回、整行部分和、写掩码及任务完成前的访问排空。
    initial begin
      assert(TILE==16);
      weight_write_bytes=0;weight_reads=0;snapshot_writes=0;snapshot_reads=0;
    end
    always @(posedge clk) begin
      if (!rst_n || storage_cfg_valid) begin
        previous_weight_read<=1'b0;
        previous_ps_read<=1'b0;
      end else begin
        assert(i_weight_read_valid==previous_weight_read);
        assert(i_ps_read_valid==previous_ps_read);
        previous_weight_read<=o_weight_read_en;
        previous_ps_read<=o_ps_read_en;
        assert(!raw_storage_error);
        if (o_weight_write_en)
          weight_write_bytes<=weight_write_bytes+64'($countones(o_weight_write_mask));
        if (o_weight_read_en) weight_reads<=weight_reads+1;
        if (o_ps_write_en) begin
          assert(!o_ps_read_en);
          expected_snapshot[o_ps_write_addr[0]]<=o_ps_write_data;
          snapshot_writes<=snapshot_writes+1;
        end
        if (o_ps_read_en) expected_ps_read_address<=o_ps_read_addr[0];
        if (i_ps_read_valid) begin
          assert(i_ps_read_data==expected_snapshot[expected_ps_read_address]);
          snapshot_reads<=snapshot_reads+1;
        end
        if (done_valid) assert(storage_idle);
      end
    end
    final $display("VECTOR_SHARED_STORAGE_CHECK weight_bytes=%0d weight_reads=%0d snapshot_writes=%0d snapshot_reads=%0d",
      weight_write_bytes,weight_reads,snapshot_writes,snapshot_reads);
  end else begin : g_private_storage
    assign raw_storage_error=1'b0;
    assign s16_ps_drain_ready=1'b1;
    assign i_weight_read_valid=1'b0;
    assign i_weight_read_data='0;
    assign i_ps_read_valid=1'b0;
    assign i_ps_read_data='0;
    assign i_storage_error=1'b0;
  end
  vector_shared_quant_test #(.TILE(TILE),.BUS_WIDTH(BUS_WIDTH)) u_quant (.*);
    assign stat_cycles=engine.tb_observer.stat_cycles;
    assign stat_compute=engine.tb_observer.stat_compute;
    assign stat_dma_wait=engine.tb_observer.stat_dma_wait;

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
      if (quant_issue) quant_inputs<=quant_inputs+32'(engine.active);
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
          assert(wr_burst_len_m1==8'(16/BUS_BYTES-1));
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
  axi_block_dma_arbiter #(.SIZE(TILE),.DMA_SIZE(DMA_SIZE),.DATA_WIDTH(16),.BUS_WIDTH(BUS_WIDTH),
    .WINDOW_LANES(WINDOW_LANES),
    .CONV_CACHE_SETS(CACHE_SETS),.CONV_LINE_BYTES(CACHE_LINE_BYTES),
    .p_s16_window_coalesce(S16_WINDOW_COALESCE),.p_register_bus_error(REGISTER_DMA_BUS_ERROR)) dma(
    .idle(dma_idle),.bus_error(dma_bus_error),.abort(sim_abort || sim_abort_pending),
    .clk,.rst_n,.conv_cfg_valid(dma_cfg_valid),.conv_cfg_ready(dma_cfg_ready),
    .conv_enable(dma_conv_enable),.dma_range_enable,.conv_cfg(dma_conv_cfg),
    .coord_hint_ready(),.coord_hint_ready_early(),.coord_final_ready(),.conv_error(),.conv_busy(),
    .conv_range_base(dma_range_base),.conv_range_end(dma_range_end),
    .ia_granted(),.ia_busy(),.ia_done(),.ia_wr_slot(),.ia_wr_row(),.ia_wr_col_base(),.ia_wr_data(),.ia_wr_valid(),.ia_wr_use_16bits(),
    .ia_req(1'b0),.ia_start(1'b0),.ia_linear_read_mode(1'b0),.ia_base_addr(32'd0),
    .ia_row_stride(32'd0),.ia_rows_to_read(32'd0),.ia_burst_len_m1(8'd0),.ia_slot_id(2'd0),.ia_use_16bits(1'b0),.ia_lhs_zp(32'd0),
    .kernel_req(1'b0),.kernel_start(1'b0),.kernel_linear_read_mode(1'b0),.kernel_base_addr(32'd0),
    .kernel_granted(),.kernel_busy(),.kernel_done(),.kernel_wr_slot(),.kernel_wr_row(),.kernel_wr_col_base(),.kernel_wr_data(),.kernel_wr_valid(),
    .kernel_row_stride(32'd0),.kernel_rows_to_read(32'd0),.kernel_burst_len_m1(8'd0),.kernel_slot_id(1'b0),.kernel_use_16bits(1'b0),.kernel_lhs_zp(32'd0),
    .bias_req(1'b0),.bias_start(1'b0),.bias_linear_read_mode(1'b0),.bias_base_addr(32'd0),
    .bias_granted(),.bias_busy(),.bias_done(),.bias_wr_slot(),.bias_wr_row(),.bias_wr_col_base(),.bias_wr_data(),.bias_wr_valid(),.bias_wr_use_16bits(),
    .bias_row_stride(32'd0),.bias_rows_to_read(32'd0),.bias_burst_len_m1(8'd0),.bias_slot_id(1'b0),.bias_use_16bits(1'b0),.bias_lhs_zp(32'd0),
    .quant_req(1'b0),.quant_start(1'b0),.quant_linear_read_mode(1'b0),.quant_base_addr(32'd0),
    .quant_granted(),.quant_busy(),.quant_done(),.quant_raw_data(),.quant_raw_valid(),
    .quant_row_stride(32'd0),.quant_rows_to_read(32'd0),.quant_burst_len_m1(8'd0),.quant_slot_id(1'b0),.quant_use_16bits(1'b0),.quant_lhs_zp(32'd0),
    .oa_req(1'b0),.oa_start(1'b0),.oa_base_addr(32'd0),.oa_row_stride(32'd0),
    .oa_rows_to_read(32'd0),.oa_burst_len_m1(8'd0),.oa_src_wdata(BUS_WIDTH'(0)),.oa_src_wmask(BUS_BYTES'(0)),.oa_src_wvalid(1'b0),
    .oa_granted(),.oa_src_wready(),.oa_busy(),.oa_done(),.o_kernel_eligible(),.dw_row(),
            .win_req_valid,.win_req_ready,.win_req_p0,.win_req_q0,.win_req_cols,.win_req_tag,
            .win_rsp_valid,.win_rsp_ready,.win_rsp_tag,.win_rsp_col,.win_rsp_data,.win_rsp_mask,
            .win_rsp_last,.win_rsp_error,.win_busy,
    .dw_req(rd_req),.dw_start(rd_start),.dw_granted(rd_granted),.dw_im2col(rd_im2col),
    .dw_p0(rd_p0),.dw_q0(rd_q0),.dw_base_addr(rd_base_addr),.dw_row_stride(rd_row_stride),
    .dw_rows_to_read(rd_rows_to_read),.dw_valid_cols(rd_valid_cols),.dw_burst_len_m1(rd_burst_len_m1),
    .dw_use_16bits(rd_use_16bits),.dw_busy(rd_busy),.dw_done(rd_done),.dw_error(rd_error),
    .dw_data(rd_data),.dw_valid(rd_valid),.dw_col_base(rd_col_base),.dw_raw_data(rd_raw_data),.dw_raw_valid(rd_raw_valid),
    .dw_wr_req(wr_req),.dw_wr_start(wr_start),.dw_wr_granted(wr_granted),.dw_wr_base_addr(wr_base_addr),
    .dw_wr_row_stride(wr_row_stride),.dw_wr_rows_to_write(wr_rows_to_write),.dw_wr_burst_len_m1(wr_burst_len_m1),
    .dw_src_wdata(src_wdata),.dw_src_wmask(src_wmask),.dw_src_wvalid(src_wvalid),.dw_src_wready(src_wready),
    .dw_wr_busy(wr_busy),.dw_wr_done(wr_done),.dw_wr_error(wr_error),
    .m_axi_arvalid,.m_axi_arready,.m_axi_araddr,.m_axi_arlen,.m_axi_arsize,.m_axi_arburst,
    .m_axi_rvalid,.m_axi_rready,.m_axi_rdata,.m_axi_rresp,.m_axi_rlast,
    .m_axi_awvalid,.m_axi_awready,.m_axi_awaddr,.m_axi_awlen,.m_axi_awsize,.m_axi_awburst,
    .m_axi_wvalid,.m_axi_wready,.m_axi_wdata,.m_axi_wstrb,.m_axi_wlast,
    .m_axi_bvalid,.m_axi_bready,.m_axi_bresp
  );
    assign cache_reads=dma.tb_observer.conv_stat_read_bytes;
    assign cache_hits=dma.tb_observer.conv_stat_hits;
    assign cache_misses=dma.tb_observer.conv_stat_misses;

endmodule
