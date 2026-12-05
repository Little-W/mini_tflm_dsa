`timescale 1ns/1ps
module tb_concurrent_geometry;
  import conv_im2col_pkg::*;
  logic clk=0,rst_n=0,cfg_valid=0,cfg_ready,tile_valid=0,tile_ready;
  conv_cfg_t cfg;
  logic [31:0] tile_p0=0,tile_q0=0;
  logic [4:0] tile_rows=4,tile_cols=0;
  logic [2:0] tile_slot=0,wr_slot;
  logic wr_valid,wr_ready,wr_last,tile_done,tile_error,error,busy;
  logic [3:0] wr_row,wr_col;
  logic signed [15:0] wr_data[4];
  logic [3:0] wr_mask;
  logic arvalid,arready,rvalid,rready,rlast;
  logic [31:0] araddr,rdata;
  logic [7:0] arlen;
  logic [2:0] arsize;
  logic [1:0] arburst,rresp;
  logic mem_active,block_ar=0;
  longint unsigned read_bytes,ar_count;
  int completed=0,writes=0,stall_cycles=0,starts_during_stall=0;
  int early_descriptors=0,future_requests=0,lookahead_requests=0;
  bit seen[3][4][16];
  bit seen_lookahead[4][4],lookahead_phase=0;
  logic [31:0] rng=32'h23456789;
  always #5 clk=~clk;

  conv_im2col_frontend #(.SIZE(16),.SLOT_W(3),.LANES(4),.CACHE_SETS(8),
      .CACHE_WAYS(2),.LINE_BYTES(16),.REGISTER_DESCRIPTOR(1),
      .REGISTER_ROW_ADDRESS(1),.CACHE_RESPONSE_DEPTH(4)) dut (
    .clk(clk),.rst_n(rst_n),.cfg_valid(cfg_valid),.cfg_ready(cfg_ready),.cfg(cfg),
    .cfg_sched_r(32'd1),.cfg_sched_groups(32'd1),
    .coord_hint_valid(1'b0),.coord_hint_ready(),.coord_hint_ready_early(),
    .coord_hint_id('0),.coord_hint_config('0),.coord_hint_p0('0),.coord_hint_q0('0),
    .coord_final_valid(1'b0),.coord_final_ready(),.coord_final_id('0),
    .coord_final_config('0),.coord_final_fields('0),.coord_cancel_valid(1'b0),
    .coord_cancel_id('0),.coord_cancel_config('0),.coord_cancel_all(1'b0),
    .tile_valid(tile_valid),.tile_ready(tile_ready),.tile_p0(tile_p0),.tile_q0(tile_q0),
    .tile_rows(tile_rows),.tile_cols(tile_cols),.tile_slot(tile_slot),.tile_group(32'd0),
    .tile_narrow(1'b0),.wr_valid(wr_valid),.wr_ready(wr_ready),.wr_slot(wr_slot),
    .wr_row(wr_row),.wr_col(wr_col),.wr_data(wr_data),.wr_mask(wr_mask),.wr_last(wr_last),
    .tile_done(tile_done),.tile_error(tile_error),.error(error),.busy(busy),
    .arvalid(arvalid),.arready(arready),.araddr(araddr),.arlen(arlen),.arsize(arsize),
    .arburst(arburst),.rvalid(rvalid),.rready(rready),.rdata(rdata),.rresp(rresp),.rlast(rlast)
  );
  axi_counted_memory #(.TRACK_BASE(32'h1000),.TRACK_BYTES(768)) mem (
    .clk(clk),.rst_n(rst_n),.allocation_base(32'h1000),.allocation_bytes(32'd768),
    .epoch(32'd1),.block_ar(block_ar),.arvalid(arvalid),.arready(arready),.araddr(araddr),
    .arlen(arlen),.arsize(arsize),.arburst(arburst),.rvalid(rvalid),.rready(rready),
    .rdata(rdata),.rresp(rresp),.rlast(rlast),.read_bytes(read_bytes),.ar_count(ar_count),.active(mem_active)
  );
  always @(posedge clk) begin
    if (!rst_n) begin wr_ready<=0;rng<=32'h23456789;end
    else begin
      rng<={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
      wr_ready<=rng[0] || rng[4];
      if(dut.rank_stage_valid && !dut.cache_port_ready) begin
        stall_cycles++;
        if(dut.pred_start) starts_during_stall++;
      end
      if(tile_valid && tile_ready && busy) early_descriptors++;
      if(dut.u_request_pipeline.future_issue && dut.u_request_pipeline.capture_ready) future_requests++;
      if(dut.u_request_pipeline.lookahead_issue && dut.u_request_pipeline.capture_ready) lookahead_requests++;
      if(tile_error || error) $fatal(1,"frontend reported an error");
      if(tile_done) completed++;
      if(wr_valid && wr_ready) begin
        for(int lane=0;lane<4;lane++) if(wr_mask[lane]) begin
          int col,idx,row,expected;
          logic [31:0] address;
          logic signed [7:0] value;
          col=int'(wr_col)+lane;idx=int'(wr_slot);row=int'(wr_row);
          if(lookahead_phase) begin
            if(row>=4 || idx!=0 || col>=4 || seen_lookahead[row][col])
              $fatal(1,"invalid or repeated lookahead output position");
            address=32'h1000+32'(row*4+col);
            seen_lookahead[row][col]=1;
          end else begin
            if(row>=4 || idx>=3 || col>=16 || seen[idx][row][col])
              $fatal(1,"invalid or repeated output position");
            address=32'h1000+32'(idx*256+row*16+col);
            seen[idx][row][col]=1;
          end
          value=8'((address*32'd29)^(address>>4)^32'd1);
          expected=int'(value);
          if(int'($signed(wr_data[lane]))!=expected)
            $fatal(1,"output mismatch slot=%0d col=%0d",idx,col);
          writes++;
        end
      end
    end
  end
  task automatic submit(input int index);
    @(negedge clk);tile_p0=32'(index*16);tile_slot=3'(index);tile_valid=1;
    do @(posedge clk);while(!tile_ready);
    @(negedge clk);tile_valid=0;
  endtask
  initial begin
    cfg='0;cfg.windowed=1'b0;cfg.input_base=32'h1000;cfg.input_h=1;cfg.input_w=48;cfg.input_c=16;
    cfg.group_c=16;cfg.kernel_h=1;cfg.kernel_w=1;cfg.output_h=1;cfg.output_w=48;
    cfg.stride_h=1;cfg.stride_w=1;cfg.dilation_h=1;cfg.dilation_w=1;
    repeat(5) @(negedge clk);rst_n=1;
    @(negedge clk);cfg_valid=1;
    do @(posedge clk);while(!cfg_ready);
    @(negedge clk);cfg_valid=0;
    fork
      begin submit(0);submit(1);submit(2);end
      begin
        wait(dut.rank_stage_valid && dut.rank_request.address[31:4]==28'h0000110);
        @(negedge clk);
        force dut.u_cache.g_window.u_window.u_request_path.req_ready=1'b0;
        force dut.u_cache.g_window.u_window.req_valid=1'b0;
        repeat(80) @(negedge clk);
        release dut.u_cache.g_window.u_window.req_valid;
        release dut.u_cache.g_window.u_window.u_request_path.req_ready;
      end
    join
    wait(completed==3);
    wait(!busy && cfg_ready);
    @(negedge clk);lookahead_phase=1;cfg.input_c=4;cfg.group_c=4;cfg_valid=1;
    do @(posedge clk);while(!cfg_ready);
    @(negedge clk);cfg_valid=0;tile_cols=4;
    submit(0);
    wait(completed==4);
    repeat(4) @(negedge clk);
    if(writes!=208 || stall_cycles==0 || early_descriptors==0 ||
       (future_requests==0 && lookahead_requests==0))
      $fatal(1,"incomplete output or coverage: writes=%0d stall=%0d early=%0d future=%0d lookahead=%0d",
             writes,stall_cycles,early_descriptors,future_requests,lookahead_requests);
    $display("CONCURRENT_GEOMETRY_PASS tiles=%0d writes=%0d stall_cycles=%0d starts_during_stall=%0d early_descriptors=%0d future_requests=%0d lookahead_requests=%0d",completed,writes,stall_cycles,starts_during_stall,early_descriptors,future_requests,lookahead_requests);
    $finish;
  end
  initial begin #5000000;$fatal(1,"concurrent geometry timeout");end
endmodule
