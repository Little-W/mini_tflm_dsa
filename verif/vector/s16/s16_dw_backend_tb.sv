`timescale 1ns/1ps
module s16_dw_backend_case #(parameter int BW=64) (input logic clk,rst_n,output logic finished);
  localparam int BYTES=BW/8;
  logic cfg=0,snapshot_valid=0,flush=0,inject_error=0,dma_error=0;
  logic [1023:0] snapshot;
  logic [4:0] count;
  logic [31:0] base;
  wire snapshot_ready,retired,busy,range_error,bus_error,store_error;
  wire [4:0] param_index;
  wire ps_write,ps_read,ps_rvalid;
  wire [11:0] ps_waddr,ps_raddr;
  wire [511:0] ps_wdata,ps_rdata;
  wire wr_req,wr_start,src_valid;
  wire [31:0] wr_base,wr_rows;
  wire [7:0] wr_len;
  wire [BW-1:0] src_data;
  wire [BYTES-1:0] src_mask;
  logic dma_busy=0,dma_done=0;
  logic [31:0] dma_base;
  int total_beats,beat_count,delay_count,cycle=0;
  wire granted=!dma_busy;
  wire source_ready=(cycle%4)!=0;
  wire dma_idle=!dma_busy && !wr_req;
  wire [3:0] mem_re,mem_we;
  wire [11:0] mem_ra[4],mem_wa[4];
  wire [127:0] mem_wdata[4],ia_data[2];
  logic [127:0] mem_rdata[4],memory[4][2];
  logic [7:0] actual[8192],expected[8192];
  assign ia_data[0]=0;assign ia_data[1]=0;
  s16_dw_backend #(.p_bus_width(BW)) dut (.clk(clk),.rst_n(rst_n),.i_enable(1'b1),.i_flush(flush),.i_dma_abort(1'b0),
    .i_storage_error(store_error),.i_snapshot_valid(snapshot_valid),.o_snapshot_ready(snapshot_ready),.i_snapshot_data(snapshot),
    .i_snapshot_count(count),.i_snapshot_address(base),.o_param_index(param_index),.i_param_multiplier(32'sh40000000),.i_param_shift(7'sd1),
    .i_activation_min(-16'sd32768),.i_activation_max(16'sd32767),.o_ps_write_en(ps_write),.o_ps_write_addr(ps_waddr),.o_ps_write_data(ps_wdata),
    .o_ps_read_en(ps_read),.o_ps_read_addr(ps_raddr),.i_ps_read_valid(ps_rvalid),.i_ps_read_data(ps_rdata),
    .o_dw_wr_req(wr_req),.i_dw_wr_granted(granted),.o_dw_wr_start(wr_start),.o_dw_wr_base(wr_base),.o_dw_wr_rows(wr_rows),
    .o_dw_wr_burst_len_m1(wr_len),.o_dw_src_wdata(src_data),.o_dw_src_wmask(src_mask),.o_dw_src_wvalid(src_valid),
    .i_dw_src_wready(source_ready),.i_dw_wr_busy(dma_busy),.i_dw_wr_done(dma_done),.i_dw_wr_error(dma_error),.i_dma_idle(dma_idle),
    .o_snapshot_retired(retired),.o_busy(busy),.o_range_error(range_error),.o_bus_error(bus_error));
  vector_shared_store #(.p_bank_bytes(8192),.p_total_bytes(57344),.p_addr_width(12),.p_bank_count_width(3)) store (
    .clk(clk),.rst_n(rst_n),.i_cfg_valid(cfg),.i_cfg_ia_banks(3'd1),.i_enable(1'b1),.i_flush(flush),.o_idle(),.o_error(store_error),
    .i_weight_read_en(1'b0),.i_weight_read_addr(12'd0),.o_weight_read_valid(),.o_weight_read_data(),
    .i_weight_write_en(1'b0),.i_weight_write_addr(12'd0),.i_weight_write_data(128'd0),.i_weight_write_mask(16'd0),
    .i_ps_read_en(ps_read),.i_ps_read_addr(ps_raddr),.o_ps_read_valid(ps_rvalid),.o_ps_read_data(ps_rdata),
    .i_ps_write_en(ps_write),.i_ps_write_addr(ps_waddr),.i_ps_write_data(ps_wdata),
    .o_ia_read_en(),.o_ia_write_en(),.o_ia_read_addr(),.o_ia_write_addr(),.i_ia_read_data(ia_data),
    .o_ia_write_data(),.o_ia_write_mask(),.o_ia_shared_write_data(),.o_ps_read_en(mem_re),.o_ps_write_en(mem_we),
    .o_ps_read_addr(mem_ra),.o_ps_write_addr(mem_wa),.i_ps_read_data(mem_rdata),.o_ps_write_data(mem_wdata));
  always @(posedge clk) begin
    cycle<=cycle+1;dma_done<=0;dma_error<=0;
    for(int i=0;i<4;i++) begin
      if(mem_we[i]) memory[i][mem_wa[i][0]]<=mem_wdata[i];
      if(mem_re[i]) mem_rdata[i]<=memory[i][mem_ra[i][0]];
    end
    if(wr_start) begin dma_busy<=1;dma_base<=wr_base;total_beats<=int'(wr_len)+1;beat_count<=0;delay_count<=-1;end
    if(dma_busy && src_valid && source_ready) begin
      for(int b=0;b<BYTES;b++) if(src_mask[b]) actual[dma_base+beat_count*BYTES+b]<=src_data[8*b+:8];
      beat_count<=beat_count+1;
      if(beat_count+1==total_beats) delay_count<=3;
    end
    if(dma_busy && delay_count>0) delay_count<=delay_count-1;
    if(dma_busy && delay_count==0) begin dma_busy<=0;dma_done<=1;dma_error<=inject_error;delay_count<=-1;end
  end
  initial begin
    finished=0;snapshot=0;count=0;base=0;total_beats=0;beat_count=0;delay_count=-1;
    wait(rst_n);@(negedge clk);cfg=1;@(negedge clk);cfg=0;
    for(int trial=0;trial<128;trial++) begin
      for(int i=0;i<8192;i++) begin actual[i]=8'h55;expected[i]=8'h55;end
      count=5'(1+trial%16);base=32'hff0+32'(2*(trial%8));
      for(int i=0;i<16;i++) begin
        snapshot[64*i+:64]=64'(-16000+trial*32+i);
        if(i<int'(count)) begin expected[base+2*i]=8'(-16000+trial*32+i);expected[base+2*i+1]=8'((-16000+trial*32+i)>>>8);end
      end
      snapshot_valid=1;do @(posedge clk);while(!snapshot_ready);
      @(negedge clk);snapshot_valid=0;
      wait(retired);@(negedge clk);
      if(range_error || bus_error) $fatal(1,"Unexpected backend error");
      for(int i=0;i<8192;i++) if(actual[i]!==expected[i]) $fatal(1,"Backend byte mismatch BW=%0d trial=%0d addr=%h",BW,trial,i);
    end
    snapshot=0;snapshot[63:0]=64'h0000800000000000;count=1;base=32'hff0;snapshot_valid=1;
    do @(posedge clk);while(!snapshot_ready);
    @(negedge clk);snapshot_valid=0;
    wait(range_error);wait(!busy);#1;
    if(retired || bus_error) $fatal(1,"Range error was not isolated");
    @(negedge clk);flush=1;@(negedge clk);flush=0;cfg=1;@(negedge clk);cfg=0;
    snapshot=0;inject_error=1;snapshot_valid=1;
    do @(posedge clk);while(!snapshot_ready);
    @(negedge clk);snapshot_valid=0;
    wait(bus_error);wait(!busy);#1;
    if(retired || range_error) $fatal(1,"DMA error was not isolated");
    $display("PASS S16 backend BW=%0d 128 snapshots, %0d cycles, delayed responses and separate errors",BW,cycle);finished=1;
  end
endmodule
module s16_dw_backend_tb;
  logic clk=0,rst_n=0;wire [1:0] finished;
  always #5 clk=~clk;
  s16_dw_backend_case #(.BW(32)) b32(clk,rst_n,finished[0]);
  s16_dw_backend_case #(.BW(64)) b64(clk,rst_n,finished[1]);
  initial begin repeat(3) @(negedge clk);rst_n=1;wait(&finished);$finish;end
endmodule
