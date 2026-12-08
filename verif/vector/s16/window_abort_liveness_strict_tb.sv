`timescale 1ns/1ps
module window_abort_liveness_strict_tb;
  logic clk=0,rst_n=0,abort=0,conv_cfg_valid=0,win_req_valid=0,allow_ar=1;
  logic pending=0;logic [8:0] remaining=0;int accepted_ar=0,responses=0;
  wire conv_cfg_ready,win_req_ready,win_busy,win_rsp_valid,win_rsp_last,win_rsp_error;
  wire m_axi_arvalid,m_axi_rready,idle;wire [7:0] m_axi_arlen;
  wire [31:0] m_axi_araddr;wire m_axi_rvalid=pending,m_axi_rlast=(remaining==1);
  conv_im2col_pkg::conv_cfg_t cfg;
  always #5 clk=~clk;
  axi_block_dma_arbiter #(.DATA_WIDTH(16),.SIZE(16),.DMA_SIZE(64),.BUS_WIDTH(64),.CACHE_BLOCKS(4),
    .WINDOW_LANES(8),.CONV_CACHE_SETS(16),.CONV_CACHE_WAYS(2),.CONV_LINE_BYTES(128),
    .p_s16_window_coalesce(1'b1),.p_register_bus_error(1'b1)) dut (
    .clk,.rst_n,.abort,.conv_cfg_valid,.conv_cfg_ready,.conv_enable(1'b1),.dma_range_enable(1'b0),.conv_cfg(cfg),
    .win_req_valid,.win_req_ready,.win_req_p0(32'd0),.win_req_q0(32'd0),.win_req_cols(32'd9),.win_req_tag(2'd0),
    .win_rsp_valid,.win_rsp_ready(1'b1),.win_rsp_tag(),.win_rsp_col(),.win_rsp_data(),.win_rsp_mask(),.win_rsp_last,.win_rsp_error,.win_busy,.idle,
    .coord_hint_ready(),.coord_hint_ready_early(),.coord_final_ready(),.conv_error(),.conv_busy(),
    .ia_req(1'b0),.ia_start(1'b0),.ia_granted(),.ia_busy(),.ia_done(),.ia_linear_read_mode(1'b0),
    .ia_base_addr('0),.ia_row_stride('0),.ia_rows_to_read('0),.ia_burst_len_m1('0),.ia_slot_id('0),.ia_use_16bits(1'b0),.ia_lhs_zp('0),
    .ia_wr_slot(),.ia_wr_row(),.ia_wr_col_base(),.ia_wr_data(),.ia_wr_valid(),.ia_wr_use_16bits(),
    .kernel_req(1'b0),.kernel_start(1'b0),.kernel_granted(),.kernel_busy(),.kernel_done(),.kernel_linear_read_mode(1'b0),
    .kernel_base_addr('0),.kernel_row_stride('0),.kernel_rows_to_read('0),.kernel_burst_len_m1('0),.kernel_slot_id('0),.kernel_use_16bits(1'b0),.kernel_lhs_zp('0),
    .kernel_wr_slot(),.kernel_wr_row(),.kernel_wr_col_base(),.kernel_wr_data(),.kernel_wr_valid(),
    .bias_req(1'b0),.bias_start(1'b0),.bias_granted(),.bias_busy(),.bias_done(),.bias_linear_read_mode(1'b0),
    .bias_base_addr('0),.bias_row_stride('0),.bias_rows_to_read('0),.bias_burst_len_m1('0),.bias_slot_id('0),.bias_use_16bits(1'b0),.bias_lhs_zp('0),
    .bias_wr_slot(),.bias_wr_row(),.bias_wr_col_base(),.bias_wr_data(),.bias_wr_valid(),.bias_wr_use_16bits(),
    .quant_req(1'b0),.quant_start(1'b0),.quant_granted(),.quant_busy(),.quant_done(),.quant_linear_read_mode(1'b0),
    .quant_base_addr('0),.quant_row_stride('0),.quant_rows_to_read('0),.quant_burst_len_m1('0),.quant_slot_id('0),.quant_use_16bits(1'b0),.quant_lhs_zp('0),
    .quant_raw_data(),.quant_raw_valid(),.dw_req(1'b0),.dw_start(1'b0),.dw_granted(),.dw_busy(),.dw_done(),.dw_error(),
    .dw_row(),.dw_col_base(),.dw_data(),.dw_valid(),.dw_raw_data(),.dw_raw_valid(),
    .dw_wr_req(1'b0),.dw_wr_start(1'b0),.dw_wr_granted(),.dw_src_wready(),.dw_wr_busy(),.dw_wr_done(),.dw_wr_error(),
    .oa_req(1'b0),.oa_start(1'b0),.oa_granted(),.oa_base_addr('0),.oa_row_stride('0),.oa_rows_to_read('0),.oa_burst_len_m1('0),
    .oa_src_wdata('0),.oa_src_wmask('0),.oa_src_wvalid(1'b0),.oa_src_wready(),.oa_busy(),.oa_done(),
    .m_axi_arvalid,.m_axi_arready(allow_ar && !pending),.m_axi_araddr,.m_axi_arlen,.m_axi_arsize(),.m_axi_arburst(),
    .m_axi_rvalid,.m_axi_rready,.m_axi_rdata(64'h0004_0003_0002_0001),.m_axi_rresp(2'b00),.m_axi_rlast,
    .m_axi_awvalid(),.m_axi_awready(1'b0),.m_axi_awaddr(),.m_axi_awlen(),.m_axi_awsize(),.m_axi_awburst(),
    .m_axi_wvalid(),.m_axi_wready(1'b0),.m_axi_wdata(),.m_axi_wstrb(),.m_axi_wlast(),
    .m_axi_bvalid(1'b0),.m_axi_bready(),.m_axi_bresp('0),.bus_error(),.o_kernel_eligible());
  always @(posedge clk) begin
    if(!rst_n)begin pending<=0;remaining<=0;accepted_ar<=0;responses<=0;end
    else begin
      if(m_axi_arvalid && allow_ar && !pending)begin
        $display("AXI_READ_ACCEPT addr=%h beats=%0d",m_axi_araddr,9'(m_axi_arlen)+9'd1);
        pending<=1;remaining<={1'b0,m_axi_arlen}+9'd1;accepted_ar<=accepted_ar+1;
      end
      if(m_axi_rvalid && m_axi_rready)begin
        remaining<=remaining-9'd1;if(m_axi_rlast)pending<=0;
      end
      if(win_rsp_valid && win_rsp_last)begin
        if(win_rsp_error)$fatal(1,"unexpected window error");
        responses<=responses+1;
      end
    end
  end
  initial begin
    cfg='0;cfg.input_s16=1;cfg.input_base='h107a;cfg.input_h=1;cfg.input_w=1;cfg.input_c=9;cfg.group_c=9;
    cfg.kernel_h=1;cfg.kernel_w=1;cfg.output_h=1;cfg.output_w=1;cfg.stride_h=1;cfg.stride_w=1;cfg.dilation_h=1;cfg.dilation_w=1;
    repeat(4)@(negedge clk);rst_n=1;
    for(int n=0;n<100 && !conv_cfg_ready;n++)@(negedge clk);
    if(!conv_cfg_ready)$fatal(1,"configuration not ready");
    conv_cfg_valid=1;@(negedge clk);conv_cfg_valid=0;win_req_valid=1;
    for(int n=0;n<500 && !win_req_ready;n++)@(negedge clk);
    if(!win_req_ready)$fatal(1,"window request not ready");
    @(negedge clk);win_req_valid=0;
    for(int n=0;n<2000 && accepted_ar<1;n++)@(negedge clk);
    if(accepted_ar!=1)$fatal(1,"first AXI address absent");
    for(int n=0;n<2000 && dut.u_dma.g_s16_window_merge.u_window_merge.count_q==0;n++)@(negedge clk);
    if(dut.u_dma.g_s16_window_merge.u_window_merge.count_q==0)$fatal(1,"partial response absent, ar=%0d pending=%0d request=%b addr=%h fe_error=%b fe_busy=%b fe_output=%b win_busy=%b",accepted_ar,pending,m_axi_arvalid,m_axi_araddr,dut.u_dma.fe_error,dut.u_dma.fe_busy,dut.u_dma.fe_output_valid,win_busy);
    allow_ar=0;
    for(int n=0;n<100 && pending;n++)@(negedge clk);
    if(pending)$fatal(1,"accepted AXI response did not drain");
    repeat(20)@(negedge clk);
    if(!win_busy || win_rsp_valid || dut.u_dma.fe_error)$fatal(1,"unexpected partial state");
    abort=1;
    repeat(64)begin
      @(negedge clk);
      if(!win_busy || responses!=0 || dut.u_dma.fe_error || idle)$fatal(1,"partial window retired during stalled input");
    end
    $display("ABORT_STALLED_PARTIAL_OBSERVED cycles=64 count=%0d accepted_ar=%0d",dut.u_dma.g_s16_window_merge.u_window_merge.count_q,accepted_ar);
    allow_ar=1;
    for(int n=0;n<3000 && responses==0;n++)@(negedge clk);
    if(responses!=1)$fatal(1,"window did not retire after AXI responses resumed");
    for(int n=0;n<100 && win_busy;n++)@(negedge clk);
    if(win_busy)$fatal(1,"window busy did not clear");
    $display("ABORT_RESUMED_RESPONSE_PASS accepted_ar=%0d responses=%0d",accepted_ar,responses);$finish;
  end
  initial begin #100000;$fatal(1,"timeout");end
endmodule
