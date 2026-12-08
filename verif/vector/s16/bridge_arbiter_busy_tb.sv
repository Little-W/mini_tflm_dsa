`timescale 1ns/1ps
module bridge_arbiter_busy_tb #(parameter bit S16_COALESCE=1'b0);
  logic clk=0,rst_n=0,bridge_start=0,bridge_data_valid=0,allow_b=0,serve_reads=0;
  logic [4:0] read_req=0,read_start=0;
  wire [4:0] read_granted,read_busy,read_done;
  wire bridge_ready,bridge_data_ready,bridge_req,bridge_grant,bridge_wr_start,bridge_done,bridge_error,bridge_cancelled;
  wire [31:0] bridge_base,bridge_rows;wire [7:0] bridge_len,bridge_mask;wire [63:0] bridge_data;
  wire bridge_valid,bridge_write_ready,bridge_write_busy,bridge_write_done,bridge_write_error;
  wire arvalid,rready,awvalid,wvalid,wlast,bready,idle;
  logic b_pending=0,read_pending=0;
  int completed=0;
  always #5 clk=~clk;
  always @(posedge clk) begin
    if(!rst_n)begin b_pending<=0;read_pending<=0;end
    else begin
      if(arvalid)read_pending<=1;
      if(serve_reads && read_pending && rready)read_pending<=0;
      if(wvalid && wlast)b_pending<=1;
      if(b_pending && allow_b && bready)b_pending<=0;
    end
  end
  s16_output_dma_bridge #(.p_bus_width(64)) bridge (
    .clk,.rst_n,.i_flush(1'b0),.i_dma_abort(1'b0),.i_start(bridge_start),.o_start_ready(bridge_ready),
    .i_base(32'h6000),.i_count(5'd1),.i_data_valid(bridge_data_valid),.o_data_ready(bridge_data_ready),
    .i_channel(5'd0),.i_data(16'sd321),.o_dw_wr_req(bridge_req),.i_dw_wr_granted(bridge_grant),
    .o_dw_wr_start(bridge_wr_start),.o_dw_wr_base(bridge_base),.o_dw_wr_rows(bridge_rows),
    .o_dw_wr_burst_len_m1(bridge_len),.o_dw_src_wdata(bridge_data),.o_dw_src_wmask(bridge_mask),
    .o_dw_src_wvalid(bridge_valid),.i_dw_src_wready(bridge_write_ready),.i_dw_wr_busy(bridge_write_busy),
    .i_dw_wr_done(bridge_write_done),.i_dw_wr_error(bridge_write_error),.i_dma_idle(idle),
    .o_done(bridge_done),.o_error(bridge_error),.o_cancelled(bridge_cancelled));
  axi_block_dma_arbiter #(.DATA_WIDTH(16),.SIZE(4),.DMA_SIZE(4),.BUS_WIDTH(64),.CACHE_BLOCKS(4),
      .CONV_CACHE_SETS(4),.CONV_CACHE_WAYS(2),.p_register_bus_error(1'b1),.p_s16_window_coalesce(S16_COALESCE)) dma (
    .clk,.rst_n,.abort(1'b0),.win_req_ready(),.win_rsp_valid(),.win_rsp_tag(),.win_rsp_col(),.win_rsp_data(),.win_rsp_mask(),.win_rsp_last(),.win_rsp_error(),.win_busy(),
    .conv_cfg_ready(),.coord_hint_ready(),.coord_hint_ready_early(),.coord_final_ready(),.conv_error(),.conv_busy(),
    .ia_req(read_req[0]),.ia_start(read_start[0]),.ia_granted(read_granted[0]),.ia_busy(read_busy[0]),.ia_done(read_done[0]),
    .ia_linear_read_mode(1'b0),.ia_base_addr(32'h1000),.ia_row_stride(32'd8),.ia_rows_to_read(32'd1),.ia_burst_len_m1(8'd0),.ia_slot_id(2'd0),.ia_use_16bits(1'b0),.ia_lhs_zp(32'd0),
    .ia_wr_slot(),.ia_wr_row(),.ia_wr_col_base(),.ia_wr_data(),.ia_wr_valid(),.ia_wr_use_16bits(),
    .kernel_req(read_req[1]),.kernel_start(read_start[1]),.kernel_granted(read_granted[1]),.kernel_busy(read_busy[1]),.kernel_done(read_done[1]),
    .kernel_linear_read_mode(1'b0),.kernel_base_addr(32'h2000),.kernel_row_stride(32'd8),.kernel_rows_to_read(32'd1),.kernel_burst_len_m1(8'd0),.kernel_slot_id(1'b0),.kernel_use_16bits(1'b0),.kernel_lhs_zp(32'd0),
    .kernel_wr_slot(),.kernel_wr_row(),.kernel_wr_col_base(),.kernel_wr_data(),.kernel_wr_valid(),
    .bias_req(read_req[2]),.bias_start(read_start[2]),.bias_granted(read_granted[2]),.bias_busy(read_busy[2]),.bias_done(read_done[2]),
    .bias_linear_read_mode(1'b0),.bias_base_addr(32'h3000),.bias_row_stride(32'd8),.bias_rows_to_read(32'd1),.bias_burst_len_m1(8'd0),.bias_slot_id(1'b0),.bias_use_16bits(1'b0),.bias_lhs_zp(32'd0),
    .bias_wr_slot(),.bias_wr_row(),.bias_wr_col_base(),.bias_wr_data(),.bias_wr_valid(),.bias_wr_use_16bits(),
    .quant_req(read_req[3]),.quant_start(read_start[3]),.quant_granted(read_granted[3]),.quant_busy(read_busy[3]),.quant_done(read_done[3]),
    .quant_linear_read_mode(1'b0),.quant_base_addr(32'h4000),.quant_row_stride(32'd8),.quant_rows_to_read(32'd1),.quant_burst_len_m1(8'd0),.quant_slot_id(1'b0),.quant_use_16bits(1'b0),.quant_lhs_zp(32'd0),.quant_raw_data(),.quant_raw_valid(),
    .dw_req(read_req[4]),.dw_start(read_start[4]),.dw_granted(read_granted[4]),.dw_busy(read_busy[4]),.dw_done(read_done[4]),.dw_error(),
    .dw_base_addr(32'h5000),.dw_row_stride(32'd8),.dw_rows_to_read(32'd1),.dw_valid_cols(32'd4),.dw_row(),.dw_col_base(),.dw_data(),.dw_valid(),.dw_raw_data(),.dw_raw_valid(),
    .dw_wr_req(bridge_req),.dw_wr_granted(bridge_grant),.dw_wr_start(bridge_wr_start),.dw_wr_base_addr(bridge_base),.dw_wr_row_stride(32'd0),
    .dw_wr_rows_to_write(bridge_rows),.dw_wr_burst_len_m1(bridge_len),.dw_src_wdata(bridge_data),.dw_src_wmask(bridge_mask),.dw_src_wvalid(bridge_valid),
    .dw_src_wready(bridge_write_ready),.dw_wr_busy(bridge_write_busy),.dw_wr_done(bridge_write_done),.dw_wr_error(bridge_write_error),
    .oa_req(1'b0),.oa_start(1'b0),.oa_granted(),.oa_base_addr(32'd0),.oa_row_stride(32'd0),.oa_rows_to_read(32'd0),.oa_burst_len_m1(8'd0),.oa_src_wdata(64'd0),.oa_src_wmask(8'd0),.oa_src_wvalid(1'b0),.oa_src_wready(),.oa_busy(),.oa_done(),
    .m_axi_arvalid(arvalid),.m_axi_arready(1'b1),.m_axi_araddr(),.m_axi_arlen(),.m_axi_arsize(),.m_axi_arburst(),
    .m_axi_rvalid(serve_reads && read_pending),.m_axi_rready(rready),.m_axi_rdata(64'h1234),.m_axi_rresp(2'b00),.m_axi_rlast(1'b1),
    .m_axi_awvalid(awvalid),.m_axi_awready(1'b1),.m_axi_awaddr(),.m_axi_awlen(),.m_axi_awsize(),.m_axi_awburst(),
    .m_axi_wvalid(wvalid),.m_axi_wready(1'b1),.m_axi_wdata(),.m_axi_wstrb(),.m_axi_wlast(wlast),
    .m_axi_bvalid(allow_b && b_pending),.m_axi_bready(bready),.m_axi_bresp(2'b00),.idle,.bus_error(),.o_kernel_eligible());
  task automatic tick;@(posedge clk);#1;@(negedge clk);endtask
  task automatic run_client(input int client);
    rst_n=0;read_req=0;read_start=0;bridge_start=0;bridge_data_valid=0;allow_b=0;serve_reads=0;repeat(3)tick();rst_n=1;tick();
    read_req=5'(1<<client);read_start=read_req;
    for(int n=0;n<100 && !read_granted[client];n++)tick();
    if(!read_granted[client])$fatal(1,"read grant timeout client=%0d",client);
    tick();read_req=0;read_start=0;
    for(int n=0;n<100 && !read_pending;n++)tick();
    if(!read_pending || idle)$fatal(1,"read was not retained client=%0d",client);
    bridge_start=1;tick();bridge_start=0;
    for(int n=0;n<100 && !bridge_data_ready;n++)tick();
    if(!bridge_data_ready)$fatal(1,"bridge did not accept data");
    bridge_data_valid=1;tick();bridge_data_valid=0;
    for(int n=0;n<100 && !b_pending;n++)tick();
    if(!b_pending)$fatal(1,"write response not pending");
    repeat(5)begin if(bridge_done)$fatal(1,"completed before response");tick();end
    allow_b=1;
    for(int n=0;n<100 && !bridge_done;n++)tick();
    if(!bridge_done || bridge_error || bridge_cancelled || !read_pending || idle)
      $fatal(1,"write did not finish with read outstanding client=%0d",client);
    completed++;
    serve_reads=1;for(int n=0;n<100 && !idle;n++)tick();
    if(!idle)$fatal(1,"read did not drain client=%0d",client);
  endtask
  initial begin
    for(int client=0;client<5;client++)run_client(client);
    $display("BRIDGE_ARBITER_BUSY_PASS clients=%0d delayed_write_response=1",completed);$finish;
  end
  initial begin #100000;$fatal(1,"timeout");end
endmodule
