`timescale 1ns/1ps
module tb_operand_bridge;
  parameter int DW=32;
  logic clk=0,rst_n=0,calc_start=0,stage2=0,conv=0,run_conv=0;
  always #5 clk=~clk;
  logic [31:0] stream_k[0:2],stream_m[0:2],ia_reuse[0:2],w_reuse[0:2];
  logic use16[0:2],use16x8[0:2];
  logic s_arvalid=0,s_arready,s_rvalid,s_rready=0,s_rlast;
  logic [31:0] s_araddr=0;logic [7:0] s_arlen=3;logic [2:0] s_arsize=2;
  logic [1:0] s_rresp;logic [DW-1:0] s_rdata;
  logic m_arvalid,m_arready=1,m_rvalid,m_rready,m_rlast;
  logic [31:0] m_araddr;logic [7:0] m_arlen;logic [2:0] m_arsize;
  logic [1:0] m_arburst,m_rresp;logic [DW-1:0] m_rdata;
  logic idle,memory_active=0,inject_error=0,memory_error=0;
  logic [31:0] memory_base;logic [7:0] memory_beat,memory_length;
  logic [2:0] memory_size;integer commands=0,generation=0,checks=0;
  npu_operand_cache_bridge #(.p_bus_width(DW),.p_operand_stream_bytes(256)) dut (
    .clk,.rst_n,.i_calc_start(calc_start),.i_sa_ready(1'b1),.i_cfg_stage2_fire(stage2),
    .i_cfg_conv_enable(conv),.i_cfg_vector_enable(1'b0),.i_cfg_lhs_tile_packed(1'b0),
    .i_cfg_rhs_tile_packed(1'b0),.i_run_conv(run_conv),.i_run_lhs_tile_packed(1'b0),
    .i_run_rhs_tile_packed(1'b0),.i_cfg_operand_fetch64(1'b0),.i_cfg_dataflow_mode_eff(1'b0),
    .i_cfg_ia_reuse_q(ia_reuse),.i_cfg_w_reuse_q(w_reuse),.i_cfg_stream_k_q(stream_k),
    .i_cfg_stream_m_q(stream_m),.i_cfg_use16_q(use16),.i_cfg_16x8_q(use16x8),
    .i_k(32'd16),.i_m(32'd16),.i_lhs_base(32'h1000),.i_rhs_base(32'h2000),
    .i_lhs_row_stride_b(32'd16),.i_rhs_col_stride_b(32'd16),
    .i_cache_axi_araddr(s_araddr),.i_cache_axi_arburst(2'b01),.i_cache_axi_arlen(s_arlen),
    .i_cache_axi_arsize(s_arsize),.i_cache_axi_arvalid(s_arvalid),.o_cache_axi_arready(s_arready),
    .i_cache_axi_rready(s_rready),.o_cache_axi_rvalid(s_rvalid),.o_cache_axi_rdata(s_rdata),
    .o_cache_axi_rlast(s_rlast),.o_cache_axi_rresp(s_rresp),
    .o_legacy_axi_araddr(m_araddr),.o_legacy_axi_arburst(m_arburst),.o_legacy_axi_arlen(m_arlen),
    .o_legacy_axi_arsize(m_arsize),.o_legacy_axi_arvalid(m_arvalid),.i_legacy_axi_arready(m_arready),
    .o_legacy_axi_rready(m_rready),.i_legacy_axi_rvalid(m_rvalid),.i_legacy_axi_rdata(m_rdata),
    .i_legacy_axi_rlast(m_rlast),.i_legacy_axi_rresp(m_rresp),.o_operand_cache_idle(idle));
  function automatic [DW-1:0] sample(input logic [31:0] address);
    return DW'({(32'hb713_5a91 ^ address ^ 32'(generation)),(32'h2468_ace0 ^ address ^ 32'(generation))});
  endfunction
  assign m_rvalid=memory_active;
  assign m_rdata=sample(memory_base+(32'(memory_beat)<<memory_size));
  assign m_rlast=memory_beat==memory_length;
  assign m_rresp=(memory_error && memory_beat==1) ? 2'b10 : 2'b00;
  always @(posedge clk) begin
    if(!rst_n) begin memory_active<=0;commands<=0;end
    else begin
      if(m_arvalid && m_arready) begin
        if(memory_active || m_arburst!=1) $fatal(1,"invalid memory command");
        memory_active<=1;memory_base<=m_araddr;memory_length<=m_arlen;
        memory_size<=m_arsize;memory_beat<=0;memory_error<=inject_error;commands<=commands+1;
      end
      if(m_rvalid && m_rready) begin
        if(m_rlast) memory_active<=0;else memory_beat<=memory_beat+1;
      end
    end
  end
  task automatic task_start(input int mode);
    int timeout=0;
    @(negedge clk);conv=(mode==1);run_conv=(mode==1);
    stream_k[2]=(mode==2) ? 16 : 32;stream_m[2]=(mode==2) ? 16 : 32;calc_start=1;
    @(negedge clk);calc_start=0;stage2=1;
    @(negedge clk);stage2=0;
    while(!dut.g_operand_cache.range_ready) begin @(negedge clk);if(timeout++>30)$fatal(1,"range timeout");end
    if(dut.g_operand_cache.single_group_bypass!==(mode!=0)) $fatal(1,"task path differs");
    checks++;
  endtask
  task automatic read_burst(input logic [31:0] address,input int expected_commands,input logic expect_error);
    int previous,received,timeout;logic [DW-1:0] held;logic [1:0] held_resp;logic held_last;
    previous=commands;received=0;timeout=0;
    @(negedge clk);s_araddr=address;s_arsize=DW==32 ? 2 : 3;s_arvalid=1;
    do begin @(posedge clk);if(timeout++>1000)$fatal(1,"request timeout");end while(!s_arready);
    @(negedge clk);s_arvalid=0;s_rready=0;timeout=0;
    do begin @(posedge clk);if(timeout++>1000)$fatal(1,"response timeout");end while(!s_rvalid);
    held=s_rdata;held_resp=s_rresp;held_last=s_rlast;
    repeat(3) begin @(posedge clk);if(!s_rvalid || s_rdata!==held || s_rresp!==held_resp || s_rlast!==held_last)
      $fatal(1,"response changed under backpressure");end
    @(negedge clk);s_rready=1;
    while(received<4) begin @(posedge clk);if(s_rvalid && s_rready) begin
      if(s_rdata!==sample(address+(32'(received)<<s_arsize)) ||
         s_rresp!==(expect_error && received==1 ? 2'b10 : 2'b00) || s_rlast!==(received==3))
        $fatal(1,"response differs beat=%0d",received);
      received++;
    end end
    @(negedge clk);s_rready=0;timeout=0;
    while(!idle || memory_active) begin @(negedge clk);if(timeout++>1000)$fatal(1,"drain timeout");end
    if(commands-previous!=expected_commands)$fatal(1,"unexpected memory commands");
    checks++;
  endtask
  initial begin
    for(int i=0;i<3;i++) begin stream_k[i]=32;stream_m[i]=32;ia_reuse[i]=1;w_reuse[i]=1;use16[i]=0;use16x8[i]=0;end
    repeat(4) @(negedge clk);rst_n=1;task_start(0);
    read_burst(32'h1010,1,0);read_burst(32'h1010,DW==32 ? 0 : 1,0);
    inject_error=1;read_burst(32'h1040,1,1);inject_error=0;read_burst(32'h1040,1,0);
    task_start(1);read_burst(32'h1010,1,0);read_burst(32'h1010,1,0);
    task_start(2);read_burst(32'h1010,1,0);read_burst(32'h1010,1,0);
    generation=1;task_start(0);read_burst(32'h1010,1,0);read_burst(32'h1010,DW==32 ? 0 : 1,0);
    $display("OPERAND_BRIDGE_PASS width=%0d checks=%0d commands=%0d",DW,checks,commands);$finish;
  end
  initial begin #1000000;$fatal(1,"test timeout");end
endmodule
