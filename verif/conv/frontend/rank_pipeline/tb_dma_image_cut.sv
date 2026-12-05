`timescale 1ns/1ps
`ifndef IMAGE_CUT
`define IMAGE_CUT 0
`endif
module tb_dma_image_cut;
  import conv_im2col_pkg::*;
  logic clk=0,rst_n=0,abort=0,conv_cfg_valid=0,conv_cfg_ready,rd_im2col=0,rd_start=0;
  logic rd_start_ready,rd_busy,rd_done,rd_finish_beat,rd_error,conv_error;
  logic [31:0] rd_base_addr=32'h1100,rd_p0=0,rd_q0=0;
  logic [31:0] rd_rows_to_read=1,rd_valid_cols=16;
  logic [1:0] rd_slot_id=0,wr_slot;
  logic [3:0] wr_row,wr_col_base;
  logic signed [15:0] wr_data[4];
  logic wr_valid[4],wr_use_16bits;
  logic arvalid,arready,rvalid,rready,rlast;
  logic [31:0] araddr,rdata;
  logic [7:0] arlen;
  logic [2:0] arsize;
  logic [1:0] arburst,rresp;
  logic mem_active,block_ar=0;
  longint unsigned read_bytes,ar_count;
  conv_cfg_t cfg;
  int writes=0,accepted_images=0,done_count=0,cycles=0;
  int accepted_cycle[2],issue_cycle[2];
  bit seen[2][16];
  always #5 clk=~clk;
  axi_dual_block_dma #(.SIZE(16),.IM2COL_SIZE(16),.BUS_WIDTH(32),.WINDOW_LANES(4),
      .CONV_CACHE_SETS(8),.CONV_CACHE_WAYS(2),.CONV_LINE_BYTES(16)) dut (
    .clk(clk),.rst_n(rst_n),.abort(abort),.conv_cfg_valid(conv_cfg_valid),.conv_cfg_ready(conv_cfg_ready),
    .win_req_valid(1'b0),.win_req_ready(),.win_req_p0('0),.win_req_q0('0),.win_req_cols('0),
    .win_req_tag('0),.win_rsp_valid(),.win_rsp_ready(1'b1),.win_rsp_tag(),.win_rsp_col(),
    .win_rsp_data(),.win_rsp_mask(),.win_rsp_last(),.win_rsp_error(),.win_busy(),
    .conv_enable(1'b1),.dma_range_enable(1'b0),.conv_cfg(cfg),.conv_sched_r(32'd1),.conv_sched_groups(32'd1),
    .coord_hint_valid(1'b0),.coord_hint_ready(),.coord_hint_ready_early(),.coord_hint_id('0),
    .coord_hint_config('0),.coord_hint_p0('0),.coord_hint_q0('0),.coord_final_valid(1'b0),
    .coord_final_ready(),.coord_final_id('0),.coord_final_config('0),.coord_final_fields('0),
    .coord_cancel_valid(1'b0),.coord_cancel_id('0),.coord_cancel_config('0),.coord_cancel_all(1'b0),
    .conv_range_base('{32'h1000,32'd0,32'd0,32'd0}),
    .conv_range_end('{33'h1300,33'd0,33'd0,33'd0}),.conv_busy(),
    .conv_error(conv_error),.rd_im2col(rd_im2col),.rd_wide_im2col(1'b1),.rd_p0(rd_p0),.rd_q0(rd_q0),
    .rd_group(32'd0),.rd_start(rd_start),.rd_tag(3'd1),.rd_start_ready(rd_start_ready),
    .rd_resource_ready(),.rd_response_tag(),.rd_finish_tag(),.rd_linear_read_mode(1'b0),
    .rd_base_addr(rd_base_addr),.rd_row_stride(32'd16),.rd_rows_to_read(rd_rows_to_read),
    .rd_valid_cols(rd_valid_cols),.rd_image_columns(5'd16),.rd_burst_len_m1(8'd0),
    .rd_slot_id(rd_slot_id),.rd_use_16bits(1'b0),.rd_lhs_zp(32'sd0),
    .rd_busy(rd_busy),.rd_done(rd_done),.rd_finish_beat(rd_finish_beat),.rd_error(rd_error),
    .wr_start(1'b0),.wr_base_addr('0),.wr_row_stride('0),.wr_rows_to_write('0),
    .wr_burst_len_m1('0),.wr_busy(),.wr_done(),.src_wdata('0),.src_wmask('0),
    .src_wvalid(1'b0),.src_wready(),
    .m_axi_arvalid(arvalid),.m_axi_arready(arready),.m_axi_araddr(araddr),.m_axi_arlen(arlen),
    .m_axi_arsize(arsize),.m_axi_arburst(arburst),.m_axi_rvalid(rvalid),.m_axi_rready(rready),
    .m_axi_rdata(rdata),.m_axi_rresp(rresp),.m_axi_rlast(rlast),
    .m_axi_awvalid(),.m_axi_awready(1'b0),.m_axi_awaddr(),.m_axi_awlen(),.m_axi_awsize(),
    .m_axi_awburst(),.m_axi_wvalid(),.m_axi_wready(1'b0),.m_axi_wdata(),.m_axi_wstrb(),
    .m_axi_wlast(),.m_axi_bvalid(1'b0),.m_axi_bready(),.m_axi_bresp(2'b00),
    .wr_slot(wr_slot),.wr_row(wr_row),.wr_col_base(wr_col_base),.wr_data(wr_data),
    .wr_valid(wr_valid),.wr_use_16bits(wr_use_16bits),.rd_raw_data(),.rd_raw_valid(),
    .rd_raw_row(),.rd_raw_col_base(),.wr_error()
  );
  axi_counted_memory #(.TRACK_BASE(32'h1000),.TRACK_BYTES(768)) mem (
    .clk(clk),.rst_n(rst_n),.allocation_base(32'h1000),.allocation_bytes(32'd768),
    .epoch(32'd1),.block_ar(block_ar),.arvalid(arvalid),.arready(arready),.araddr(araddr),
    .arlen(arlen),.arsize(arsize),.arburst(arburst),.rvalid(rvalid),.rready(rready),
    .rdata(rdata),.rresp(rresp),.rlast(rlast),.read_bytes(read_bytes),.ar_count(ar_count),.active(mem_active)
  );
  always @(posedge clk) if(rst_n) begin
    cycles++;
    if(rd_done) done_count++;
    if(dut.accept_image) begin
      accepted_images++;
      if(dut.image_command_valid && rd_slot_id<2) accepted_cycle[rd_slot_id]=cycles;
    end
    if(dut.frontend_i_tile_valid && dut.fe_tile_ready && dut.frontend_i_tile_slot<2)
      issue_cycle[dut.frontend_i_tile_slot]=cycles;
    if(dut.fe_matrix_output_valid) begin
      for(int lane=0;lane<4;lane++) if(wr_valid[lane]) begin
        int col,slot,expected;
        logic [31:0] address;
        logic signed [7:0] value;
        col=int'(wr_col_base)+lane;slot=int'(wr_slot);
        if(wr_row!=0 || col>=16 || slot>=2 || seen[slot][col] || !wr_use_16bits)
          $fatal(1,"invalid image output index");
        address=32'h1000+32'(slot*16+col);
        value=8'((address*32'd29)^(address>>4)^32'd1);
        expected=int'(value);
        if(int'($signed(wr_data[lane]))!=expected) $fatal(1,"image output mismatch at column %0d",col);
        seen[slot][col]=1;writes++;
        $display("DMA_IMAGE_VALUE slot=%0d col=%0d data=%0d",slot,col,expected);
      end
    end
  end
  initial begin
    cfg='0;cfg.input_base=32'h1000;cfg.input_h=1;cfg.input_w=48;cfg.input_c=16;
    cfg.group_c=16;cfg.kernel_h=1;cfg.kernel_w=1;cfg.output_h=1;cfg.output_w=48;
    cfg.stride_h=1;cfg.stride_w=1;cfg.dilation_h=1;cfg.dilation_w=1;
    repeat(5) @(negedge clk);rst_n=1;
    do @(negedge clk);while(!conv_cfg_ready);
    conv_cfg_valid=1;
    @(negedge clk);conv_cfg_valid=0;
    do @(negedge clk);while(!rd_start_ready);
    rd_im2col=0;rd_start=1;
    @(negedge clk);rd_start=0;
    do @(negedge clk);while(!dut.linear_finish);
    rd_im2col=1;rd_start=1;
    #1;
    if(!rd_start_ready || !dut.accept_image || !dut.linear_busy || !dut.linear_finish || !dut.fe_tile_ready)
      $fatal(1,"linear-finish image transition was not accepted");
    if(dut.frontend_i_tile_valid !== !(`IMAGE_CUT))
      $fatal(1,"unexpected direct descriptor timing");
    @(negedge clk);rd_start=0;
    if (`IMAGE_CUT && !dut.conv_pending) $fatal(1,"transition descriptor was not saved");
    wait(done_count>=2);
    repeat(4) @(negedge clk);
    if(rd_error || conv_error || writes!=16 || accepted_images!=1)
      $fatal(1,"incomplete image output or unexpected error");
    // 中止禁止接收，后续普通图像命令保持同周期发送。
    do @(negedge clk);while(!rd_start_ready);
    abort=1;rd_start=1;
    #1;if(dut.accept_image) $fatal(1,"aborted command was accepted");
    @(negedge clk);abort=0;rd_p0=1;rd_slot_id=1;
    #1;if(!dut.accept_image || !dut.frontend_i_tile_valid || dut.linear_busy)
      $fatal(1,"ordinary image command was delayed");
    @(negedge clk);rd_start=0;
    wait(done_count>=3);
    repeat(4) @(negedge clk);
    if(writes!=32 || accepted_images!=2 || rd_error || conv_error)
      $fatal(1,"second image result mismatch");
    // 无效描述符产生错误，随后重新接收配置。
    do @(negedge clk);while(!rd_start_ready);
    rd_rows_to_read=0;rd_start=1;
    @(negedge clk);rd_start=0;
    do @(negedge clk);while(!rd_done);
    if(!rd_error || !conv_error) $fatal(1,"invalid descriptor error missing");
    do @(negedge clk);while(!conv_cfg_ready);
    conv_cfg_valid=1;
    @(negedge clk);conv_cfg_valid=0;
    repeat(2) @(negedge clk);
    if(conv_error || writes!=32 || accepted_images!=3 || done_count!=4)
      $fatal(1,"configuration transition mismatch");
    if(issue_cycle[0]-accepted_cycle[0] != int'(`IMAGE_CUT) ||
       issue_cycle[1]-accepted_cycle[1] != 0)
      $fatal(1,"descriptor issue latency mismatch");
    $display("DMA_IMAGE_LATENCY transition=%0d ordinary=%0d",issue_cycle[0]-accepted_cycle[0],
             issue_cycle[1]-accepted_cycle[1]);
    $display("DMA_IMAGE_CUT_PASS candidate=%0d accepted=%0d writes=%0d done=%0d cycles=%0d",`IMAGE_CUT,accepted_images,writes,done_count,cycles);
    $finish;
  end
  initial begin #5000000;$fatal(1,"DMA image cut timeout");end
endmodule
