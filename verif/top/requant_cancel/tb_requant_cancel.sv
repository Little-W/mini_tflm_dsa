`timescale 1ns/1ps
module tb_requant_cancel #(parameter int LANES=2);
  logic clk, rst_n=0, run_vector=0, init_req=0;
  logic s16_valid=0, s16_ready, s16_flush=0, s16_idle, s16_rsp_valid, s16_rsp_ready=0, s16_error;
  logic [4:0] s16_tag=0, s16_rsp_tag;
  logic signed [63:0] s16_value=0;
  logic signed [15:0] s16_data;
  logic signed [31:0] mult=32'sh40000000, shift=32'sd1;
  logic signed [31:0] zero_vector [16];
  logic signed [31:0] acc_vector [16], dw_acc [16];
  logic signed [31:0] dw_multiplier [16];
  logic [5:0] dw_right [16];
  logic dw_valid=0, dw_ready, dw_rsp_valid, dw_rsp_tag, dw_cancelled;
  logic [1:0] dw_cancelled_mask;
  logic acc_valid=0, group_start=0, group_ready;
  logic signed [7:0] result [16];
  initial clk=0;
  always #5 clk=~clk;
  always @(posedge clk) begin
    if (run_vector && (s16_valid || s16_rsp_valid || init_req || !s16_idle)) begin
      $display("PRE t=%0t rst=%b init=%b flush=%b ready=%b valid=%b fire=%b accept=%b count=%0d response=%b busy=%b",
          $time,dut.u_vec_requant.rst_n,dut.u_vec_requant.init_cfg,dut.u_vec_requant.i_s16_flush,
          dut.u_vec_requant.i_s16_rsp_ready,dut.u_vec_requant.o_s16_rsp_valid,dut.u_vec_requant.s16_response_fire,
          dut.u_vec_requant.s16_accept,dut.u_vec_requant.s16_count_q,dut.u_vec_requant.s16_response_q,dut.u_vec_requant.s16_busy_q);
      #1;
      $display("POST t=%0t rst=%b init=%b flush=%b ready=%b valid=%b fire=%b accept=%b count=%0d response=%b busy=%b",
          $time,dut.u_vec_requant.rst_n,dut.u_vec_requant.init_cfg,dut.u_vec_requant.i_s16_flush,
          dut.u_vec_requant.i_s16_rsp_ready,dut.u_vec_requant.o_s16_rsp_valid,dut.u_vec_requant.s16_response_fire,
          dut.u_vec_requant.s16_accept,dut.u_vec_requant.s16_count_q,dut.u_vec_requant.s16_response_q,dut.u_vec_requant.s16_busy_q);
    end
  end

  npu_output_pipeline #(.p_size(16), .p_requant_compute_lanes(LANES),
      .p_enable_is_mode(0), .p_enable_per_channel(0),
      .p_requant_max_ia_reuse(1), .p_ia_reuse_num_max(1)) dut (
    .clk(clk), .rst_n(rst_n), .i_run_vector(run_vector), .i_exec_init_requant(init_req),
    .i_exec_q_mult(mult), .i_exec_q_shift(shift), .i_act_min(-32'sd128), .i_act_max(32'sd127),
    .i_dst_zp(32'sd0), .i_exec_k(32'd16), .i_exec_m(32'd16), .i_exec_stream_k(32'd16),
    .i_exec_stream_m(32'd16), .i_ia_reuse_num_eff(32'd1),
    .i_s16_quant_valid(s16_valid), .o_s16_quant_ready(s16_ready), .i_s16_quant_tag(s16_tag),
    .i_s16_quant_acc(s16_value), .i_s16_quant_multiplier(32'sh40000000), .i_s16_quant_shift(7'sd1),
    .i_s16_quant_min(-16'sd32768), .i_s16_quant_max(16'sd32767),
    .o_s16_quant_valid(s16_rsp_valid), .i_s16_quant_ready(s16_rsp_ready),
    .o_s16_quant_tag(s16_rsp_tag), .o_s16_quant_data(s16_data), .o_s16_quant_error(s16_error),
    .i_s16_quant_flush(s16_flush), .o_s16_quant_idle(s16_idle),
    .i_acc_data_out(acc_vector), .i_acc_data_valid(acc_valid), .i_compute_bias_latched(zero_vector),
    .i_dw_quant_accumulator(dw_acc), .i_dw_quant_multiplier(dw_multiplier), .i_dw_quant_right(dw_right),
    .i_dw_quant_mask('1), .i_dw_quant_maximum(32'sd127), .i_dw_quant_minimum(-32'sd128),
    .i_dw_quant_offset('0), .i_dw_quant_req_tag(1'b1), .i_dw_quant_req_valid(dw_valid),
    .o_dw_quant_req_ready(dw_ready), .o_dw_quant_rsp_valid(dw_rsp_valid), .o_dw_quant_rsp_tag(dw_rsp_tag),
    .o_dw_quant_cancelled(dw_cancelled), .o_dw_quant_cancelled_mask(dw_cancelled_mask),
    .i_requant_group_waiting(1'b0), .i_requant_group_rows(32'd1), .i_requant_group_start(group_start),
    .o_requant_group_ready(group_ready), .o_requant_out(result),
    .i_bias_base('0), .i_bias_group_scalar('0), .i_bias_sleep(1'b0), .i_bias_switch(1'b0),
    .i_cfg_dataflow_mode_eff(1'b0), .i_direct_output_cfg(1'b0), .i_dst_row_stride_b('0),
    .i_exec_dst_base('0), .i_exec_init_oa(1'b0), .i_frame_mode_q(1'b0),
    .i_init_cfg_ia(1'b0), .i_init_cfg_oa(1'b0), .i_is_bias_group_rows_target('0), .i_is_mode(1'b0),
    .i_load_quant_granted(1'b0), .i_oa_chunk_cols_pre('0), .i_oa_dma_busy(1'b0), .i_oa_dma_done(1'b0),
    .i_oa_dma_src_wready(1'b0), .i_oa_is_coalesce_pre(1'b0), .i_oa_ws_coalesce_pre(1'b0),
    .i_output_reserve_banks('0), .i_output_s16_ready_threshold('0), .i_output_s16_reserve_banks('0),
    .i_output_s8_ready_threshold('0), .i_output_pending(1'b1), .i_ps_capacity_fault(1'b0),
    .i_quant_dma_raw_data('0), .i_quant_dma_raw_valid(1'b0), .i_run_16x8(1'b0),
    .i_send_ia_trigger(1'b0), .i_tile_calc_over(1'b1), .i_use_per_channel_eff(1'b0),
    .i_write_oa_granted(1'b0), .i_ws_final_bias(1'b0),
    .o_direct_final_stream(), .o_fifo_full_flag(), .o_fifo_issue_full_flag(), .o_fifo_issue_blocked(),
    .o_is_bias_read_idx(), .o_load_quant_req(), .o_oa_calc_over(), .o_oa_dma_base_addr(),
    .o_oa_dma_burst_len_m1(), .o_oa_dma_row_stride(), .o_oa_dma_rows_to_read(), .o_oa_dma_src_wdata(),
    .o_oa_dma_src_wmask(), .o_oa_dma_src_wvalid(), .o_oa_dma_start(), .o_quant_dma_base_addr(),
    .o_quant_dma_burst_len_m1(), .o_quant_dma_lhs_zp(), .o_quant_dma_linear_read_mode(),
    .o_quant_dma_row_stride(), .o_quant_dma_rows_to_read(), .o_quant_dma_slot_id(), .o_quant_dma_start(),
    .o_quant_dma_use_16bits(), .o_quant_params_valid(), .o_write_oa_req()
  );

  task automatic cycle;
    @(posedge clk); #1; @(negedge clk);
  endtask
  task automatic submit(input logic [4:0] tag, input logic signed [63:0] value);
    s16_valid=1; s16_tag=tag; s16_value=value;
    while (!s16_ready) cycle();
    cycle(); s16_valid=0;
  endtask
  initial begin
    for (int i=0;i<16;i++) begin
      zero_vector[i]=0; acc_vector[i]=0; dw_acc[i]=i+7;
      dw_multiplier[i]=32'sh40000000; dw_right[i]=30;
    end
    repeat (3) cycle(); rst_n=1; s16_rsp_ready=0;
    cycle();
    if (dut.u_vec_requant.i_s16_rsp_ready !== 1'b0 ||
        dut.u_vec_requant.i_dw_mask !== 16'hffff ||
        dut.u_vec_requant.i_s16_req_multiplier !== 32'sh40000000 ||
        dut.u_vec_requant.i_s16_req_shift !== 7'sd1 || dut.u_vec_requant.cfg_s16 !== 1'b0)
      $fatal(1,"共享量化器输入连接值不正确");
    // 矩阵任务接收配置，向量任务保留该配置并完成带背压的请求。
    init_req=1; cycle(); init_req=0;
    if (dut.u_vec_requant.pt_multiplier_r!==mult || dut.u_vec_requant.pt_shift_r!==shift)
      $fatal(1,"矩阵初始化参数未保存");
    // 向量任务接收边沿同时出现矩阵初始化请求。
    mult=32'sh20000000; shift=32'sd2; run_vector=1; init_req=1; cycle(); init_req=0;
    if (dut.u_vec_requant.pt_multiplier_r!==32'sh40000000)
      $fatal(1,"向量任务开始时矩阵初始化改变了参数");
    dw_valid=1; while (!dw_ready) cycle(); cycle(); dw_valid=0;
    init_req=1; cycle(); init_req=0;
    while (!dw_rsp_valid) begin
      if (dw_cancelled || |dw_cancelled_mask) $fatal(1,"初始化取消了在途S8请求");
      cycle();
    end
    if (!dw_rsp_tag || dw_cancelled || |dw_cancelled_mask || result[0]!==8'sd7 || result[1]!==8'sd8)
      $fatal(1,"S8响应数据或标签错误");
    cycle();
    submit(5'd3,64'sd12);
    init_req=1; cycle(); init_req=0;
    if (dut.u_vec_requant.pt_multiplier_r!==32'sh40000000 || dut.u_vec_requant.pt_shift_r!==32'sd1)
      $fatal(1,"向量任务期间矩阵初始化改变了参数");
    while (!s16_rsp_valid) cycle();
    $display("S16_BEFORE_INIT valid=%b ready=%b tag=%0d data=%0d idle=%b vector=%b effective_init=%b flush=%b count=%0d",
        s16_rsp_valid,s16_rsp_ready,s16_rsp_tag,s16_data,s16_idle,run_vector,dut.requant_init_cfg,s16_flush,dut.u_vec_requant.s16_count_q);
    init_req=1; cycle(); init_req=0;
    $display("S16_AFTER_INIT valid=%b ready=%b tag=%0d data=%0d idle=%b vector=%b effective_init=%b flush=%b count=%0d cancelled=%b",
        s16_rsp_valid,s16_rsp_ready,s16_rsp_tag,s16_data,s16_idle,run_vector,dut.requant_init_cfg,s16_flush,dut.u_vec_requant.s16_count_q,dut.u_vec_requant.o_s16_cancelled);
    repeat (3) begin
      if (!s16_rsp_valid || s16_rsp_tag!==5'd3 || s16_data!==16'sd12 || s16_error || s16_idle)
        $fatal(1,"背压检查失败 valid=%0b tag=%0d data=%0d error=%0b idle=%0b",s16_rsp_valid,s16_rsp_tag,s16_data,s16_error,s16_idle);
      cycle();
    end
    s16_rsp_ready=1; cycle(); s16_rsp_ready=0;
    if (!s16_idle) $fatal(1,"响应接收后未排空");
    submit(5'd7,64'sd22); s16_flush=1; cycle(); s16_flush=0;
    if (!s16_idle || s16_rsp_valid) $fatal(1,"flush后未排空");
    repeat (20) begin cycle(); if (s16_rsp_valid) $fatal(1,"flush后出现残留响应"); end
    // 向量结束后切换到矩阵任务，下一次配置应被接收。
    run_vector=0; init_req=1; cycle(); init_req=0;
    if (dut.u_vec_requant.pt_multiplier_r!==mult || dut.u_vec_requant.pt_shift_r!==shift)
      $fatal(1,"任务切换后的矩阵配置未保存");
    while (!group_ready) cycle();
    group_start=1; cycle(); group_start=0;
    acc_vector[0]=11; acc_vector[1]=-12; acc_valid=1; cycle(); acc_valid=0;
    while (!dut.requant_out_valid) cycle();
    if (result[0]!==8'sd11 || result[1]!==-8'sd12)
      $fatal(1,"矩阵重新配置后的量化结果错误");
    $display("REQUANT_CANCEL_PASS lanes=%0d",LANES); $finish;
  end
  initial begin #100000; $fatal(1,"测试超时"); end
endmodule
