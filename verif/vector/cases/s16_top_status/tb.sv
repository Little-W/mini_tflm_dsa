`timescale 1ns/1ps
module s16_top_status_tb;
  logic clk=0,rst_n=0;
  always #5 clk=~clk;
  logic [15:0] awaddr=0,araddr=0;
  logic [31:0] wdata=0,rdata;logic [3:0] wstrb=0;
  logic awvalid=0,wvalid=0,bready=0,arvalid=0,rready=0;
  wire awready,wready,bvalid,arready,rvalid;wire [1:0] bresp,rresp;
  wire irq,npu_busy,ma,mar,mr,mrr,mrl,mwa,mwar,mw,mwr,mwl,mb,mbr;
  wire [31:0] maa,mwaa;wire [63:0] mrd,mwd;
  wire [7:0] mal,mwal,mws;wire [2:0] mas,mwas;wire [1:0] mab,mwab,mre,mbe;
  wire mem_bvalid,mem_bready;wire [1:0] mem_bresp;
  logic hold_b=0,b_error=0;
  logic [31:0] unused_ranges[4]='{default:'0};
  wire error_injected;longint unsigned read_bytes,input_read_bytes,read_requests,write_bytes;

  npu_axil_top #(.SIZE(16),.BUS_WIDTH(64),.VECTOR_PE_COUNT(8),.PS_FRAME_COUNT(16),
    .SHARED_BANK_BYTES(8192),.SHARED_BANK_COUNT(7),.ENABLE_CLOCK_GATING(1),
    .ENABLE_VECTOR_S16_SPATIAL(1),.OPERAND_CACHE_ENABLE(1)) dut (
    .clk(clk),.rst_n(rst_n),
    .s_axil_awaddr(awaddr),.s_axil_awprot(3'd0),.s_axil_awvalid(awvalid),.s_axil_awready(awready),
    .s_axil_wdata(wdata),.s_axil_wstrb(wstrb),.s_axil_wvalid(wvalid),.s_axil_wready(wready),
    .s_axil_bresp(bresp),.s_axil_bvalid(bvalid),.s_axil_bready(bready),
    .s_axil_araddr(araddr),.s_axil_arprot(3'd0),.s_axil_arvalid(arvalid),.s_axil_arready(arready),
    .s_axil_rdata(rdata),.s_axil_rresp(rresp),.s_axil_rvalid(rvalid),.s_axil_rready(rready),
    .m_axi_arvalid(ma),.m_axi_arready(mar),.m_axi_araddr(maa),.m_axi_arcache(),.m_axi_arprot(),.m_axi_arlock(),
    .m_axi_arburst(mab),.m_axi_arlen(mal),.m_axi_arsize(mas),
    .m_axi_rvalid(mr),.m_axi_rready(mrr),.m_axi_rdata(mrd),.m_axi_rresp(mre),.m_axi_rlast(mrl),
    .m_axi_awvalid(mwa),.m_axi_awready(mwar),.m_axi_awaddr(mwaa),.m_axi_awcache(),.m_axi_awprot(),.m_axi_awlock(),
    .m_axi_awburst(mwab),.m_axi_awlen(mwal),.m_axi_awsize(mwas),
    .m_axi_wvalid(mw),.m_axi_wready(mwr),.m_axi_wdata(mwd),.m_axi_wstrb(mws),.m_axi_wlast(mwl),
    .m_axi_bvalid(mb),.m_axi_bready(mbr),.m_axi_bresp(mbe),.irq(irq),.npu_busy(npu_busy));
  assign mb=mem_bvalid && !hold_b;
  assign mem_bready=mbr && !hold_b;
  assign mbe=b_error ? 2'b10 : mem_bresp;
  conv_test_axi_memory #(.WORDS(16384),.BUS_WIDTH(64)) memory (
    .clk(clk),.rst_n(rst_n),.new_job(1'b0),.protect_input(1'b0),.inject_error(1'b0),.inject_write_error(1'b0),
    .input_lo(32'd0),.input_hi(32'd0),.other_lo(unused_ranges),.other_hi(unused_ranges),
    .error_injected(error_injected),.read_bytes(read_bytes),.input_read_bytes(input_read_bytes),
    .read_requests(read_requests),.write_bytes(write_bytes),
    .arvalid(ma),.arready(mar),.araddr(maa),.arlen(mal),.arsize(mas),.arburst(mab),
    .rvalid(mr),.rready(mrr),.rdata(mrd),.rresp(mre),.rlast(mrl),
    .awvalid(mwa),.awready(mwar),.awaddr(mwaa),.awlen(mwal),.awsize(mwas),.awburst(mwab),
    .wvalid(mw),.wready(mwr),.wdata(mwd),.wstrb(mws),.wlast(mwl),
    .bvalid(mem_bvalid),.bready(mem_bready),.bresp(mem_bresp));
`include "s16_csr_tasks.svh"

  s16_top_assertions u_checks (
    .clk(clk),.rst_n(rst_n),.i_task_active(dut.s16_task_active),
    .i_start_fire(dut.npu_core_calc_start && dut.npu_sa_ready),.i_done_fire(dut.npu_done_fire),
    .i_terminal(dut.s16_terminal),.i_terminal_seen(dut.u_s16_status.terminal_seen),
    .i_abort_idle(dut.u_npu_top.abort_state==2'd0),.i_abort_done(dut.u_npu_top.abort_state==2'd3),
    .i_abort_pending(dut.u_npu_top.abort_pending),.i_core_reset_active(dut.s16_core_reset),
    .i_bvalid(mb),.i_bready(mbr),.i_bresp(mbe),.i_dma_bus_error(dut.u_npu_top.dma_bus_error),
    .i_task_fault(dut.u_npu_top.task_fault),.i_range_event(dut.s16_range_event),
    .i_range_task_match(dut.s16_task_active),.i_bus_event(dut.s16_bus_event),
    .i_bus_task_match(dut.s16_task_active),.i_range_seen(dut.u_s16_status.range_seen),
    .i_bus_seen(dut.u_s16_status.bus_seen),.i_dma_idle(dut.s16_dma_idle),.i_axi_idle(dut.npu_axi_idle),
    .i_bridge_idle(dut.s16_bridge_idle),.i_internal_idle(dut.s16_internal_idle),
    .i_storage_idle(dut.u_npu_top.vector_shared_store_o_idle),.i_core_gate_enable(dut.npu_clk_gate_en),
    .i_npu_busy(npu_busy),.i_status(dut.s16_status));

  int done_count=0,reset_count=0,core_edges=0,b_error_count=0;
  int start_count[3]='{default:0};
  always @(posedge dut.npu_core_clk) core_edges++;
  always @(posedge clk) if(rst_n) begin
    if(dut.npu_done_fire) done_count++;
    if(dut.s16_core_reset) reset_count++;
    if(mb && mbr && mbe[1]) b_error_count++;
    if(dut.u_npu_top.vector_start_fire) begin
      if(!dut.cfg_vector_s16_reg)$fatal(1,"expected S16 vector task");
      case(dut.cfg_vector_op_reg)
        0:start_count[0]++;
        2:start_count[1]++;
        7:start_count[2]++;
        default:$fatal(1,"unexpected vector operation");
      endcase
    end
  end
  function automatic logic [15:0] get16(input int address);
    return 16'(memory.mem[address>>2] >> (8*(address&3)));
  endfunction
  task automatic set_inputs(input bit linear);
    memory.mem['h1000>>2]=32'hffce0064;
    memory.mem['h2000>>2]=linear ? 32'h00030002 : 32'h00000302;
    memory.mem['h2ff8>>2]=32'h0001ff38;memory.mem['h2ffc>>2]=32'h00000001;
    memory.mem['h3000>>2]=32'hffffffe2;memory.mem['h3004>>2]=32'hffffffff;
    memory.mem['h4000>>2]=32'h40008000;memory.mem['h4004>>2]=32'h40000000;
    memory.mem['h5000>>2]=32'hffffffef;memory.mem['h5004>>2]=32'h00000001;
    memory.mem['h6ffc>>2]=32'ha5a5a5a5;memory.mem['h7000>>2]=32'ha5a5a5a5;
    memory.mem['h6000>>2]=32'ha5a5a5a5;
  endtask
  // 0: S16 depthwise, 1: S16 maximum pooling, 2: S16 linear DOT.
  task automatic configure(input int mode);
    set_inputs(mode==2);
    configure_s16_depthwise();
    if(mode==1)csr_write('h0b0,'h102);
    if(mode==2)begin csr_write('h018,'h6000);csr_write('h0b0,'h107);csr_write('h0b4,2);end
  endtask
  task automatic wait_irq;
    for(int t=0;t<200000 && !irq;t++)@(posedge clk);
    if(!irq)$fatal(1,"task completion timeout");
  endtask
  task automatic ack_and_check(input logic [31:0] expected_status);
    logic [31:0] value;
    csr_read('h114,value);if(value!==expected_status)$fatal(1,"detail %h expected %h",value,expected_status);
    csr_write('h004,4);if(irq)$fatal(1,"IRQ did not clear");
    csr_read('h114,value);if(value!==expected_status)$fatal(1,"detail changed after IRQ acknowledgement");
  endtask
  task automatic run_success(input int mode);
    logic [31:0] value;int old_done,old_start;
    configure(mode);old_done=done_count;old_start=start_count[mode];csr_write('h000,'h111);wait_irq();
    csr_read('h004,value);if(!value[2] || value[4:3]!=0)$fatal(1,"successful task error %h",value);
    if(done_count!=old_done+1 || start_count[mode]!=old_start+1)$fatal(1,"success start or completion count");
    if(mode==0 && (get16('h6ffe)!==16'h4000 || get16('h7000)!==16'hff4c))$fatal(1,"depthwise output");
    if(mode==1 && (get16('h6ffe)!==16'h0064 || get16('h7000)!==16'hffce))$fatal(1,"pool output");
    if(mode==2 && memory.mem['h6000>>2]!==32'd50)$fatal(1,"DOT output");
    ack_and_check(mode==2 ? 32'h0 : 32'ha);
  endtask
  task automatic run_b_error(input int mode,input bit inject_range,input bit inject_abort_fault);
    logic [31:0] value;int old_done,old_reset,old_errors,old_start;
    configure(mode);old_done=done_count;old_reset=reset_count;old_errors=b_error_count;old_start=start_count[mode];
    @(negedge clk);hold_b=1;b_error=1;
    csr_write('h000,'h111);
    for(int t=0;t<200000 && !mem_bvalid;t++)@(posedge clk);
    if(!mem_bvalid)$fatal(1,"mode %0d did not reach held B response",mode);
    repeat(12)begin @(posedge clk);if(irq || dut.npu_done_valid)$fatal(1,"completion before B response");end
    csr_read('h114,value);if(value!==0)$fatal(1,"status before response %h",value);
    csr_write('h000,'h111,2'b10);
    // 注入独立范围事件，用于检查当前任务中的两个错误事件保持。
    if(inject_range)begin
      @(negedge clk);force dut.u_npu_top.s16_range_error=1'b1;
      repeat(3)@(posedge clk);@(negedge clk);release dut.u_npu_top.s16_range_error;
    end
    // 测试台注入独立故障，请求真实顶层在 B 响应返回前进入中止流程。
    if(inject_abort_fault)begin
      @(negedge clk);force dut.u_npu_top.task_fault=1'b1;
      @(posedge clk);@(negedge clk);release dut.u_npu_top.task_fault;
      for(int t=0;t<1000 && !dut.u_npu_top.abort_pending;t++)@(posedge clk);
      if(!dut.u_npu_top.abort_pending)$fatal(1,"early abort did not begin");
      repeat(8)begin @(posedge clk);if(irq || dut.s16_status[3])$fatal(1,"abort completed before B response");end
    end
    @(negedge clk);hold_b=0;
    for(int t=0;t<200000 && b_error_count==old_errors;t++)@(posedge clk);
    if(b_error_count!=old_errors+1)$fatal(1,"error B was not accepted");
    @(negedge clk);b_error=0;wait_irq();
    csr_read('h004,value);if(!value[2] || value[4:3]!=2'b11)$fatal(1,"B error code %h",value);
    if(done_count!=old_done+1 || reset_count<=old_reset || start_count[mode]!=old_start+1)
      $fatal(1,"task start, abort or completion missing");
    ack_and_check(mode==2 ? 32'h0 : inject_range ? 32'h1f : 32'h1e);
    run_success(mode);
  endtask
  task automatic run_real_range_error;
    logic [31:0] value;
    configure(0);memory.mem['h2ff8>>2]=0;memory.mem['h2ffc>>2]=32'h00008000;
    csr_write('h000,'h111);wait_irq();csr_read('h004,value);
    if(!value[2] || value[4:3]==0)$fatal(1,"range error was not reported");
    ack_and_check(32'hb);
    run_success(0);
  endtask
  initial begin
    logic [31:0] value;int old_edges;
    for(int i=0;i<16384;i++)memory.mem[i]=32'ha5a5a5a5;
    repeat(8)@(posedge clk);@(negedge clk);rst_n=1;repeat(8)@(posedge clk);
    csr_read('h0f8,value);if(value!==0)$fatal(1,"capability unexpectedly enabled");
    run_b_error(0,0,0);run_b_error(0,0,1);run_b_error(1,0,1);run_b_error(2,0,1);
    run_b_error(0,1,1);run_real_range_error();
    for(int t=0;t<1000 && dut.npu_clk_gate_en;t++)@(posedge clk);
    if(dut.npu_clk_gate_en)$fatal(1,"core clock did not gate");
    old_edges=core_edges;repeat(8)@(posedge clk);
    if(core_edges!=old_edges)$fatal(1,"core clock continued after gating");
    csr_read('h114,value);if(value!==32'ha)$fatal(1,"status unavailable with gated clock");
    old_edges=core_edges;run_success(0);
    if(core_edges<=old_edges)$fatal(1,"core clock did not resume");
    @(negedge clk);rst_n=0;repeat(3)@(posedge clk);@(negedge clk);rst_n=1;repeat(8)@(posedge clk);
    csr_read('h114,value);if(value!==0 || irq)$fatal(1,"system reset did not clear status");
    $display("S16_TOP_STATUS_PASS modes=DW,POOL,DOT delayed_b=1 abort=1 irq=1 range=1 gate=1 recovery=1");
    $finish;
  end
  initial begin #20000000;$fatal(1,"system status test timeout");end
endmodule
