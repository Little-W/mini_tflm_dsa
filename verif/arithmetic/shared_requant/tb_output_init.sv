module tb_output_init #(parameter int LANES = 2);
  localparam int N = 16;
  logic clk = 0, rst_n = 0, run_vector = 0, init = 0, flush = 0;
  logic s16_valid = 0, s16_ready, s16_rsp_valid, s16_rsp_ready = 0, s16_idle, s16_error;
  logic [4:0] s16_tag = 5'd9, s16_rsp_tag;
  logic signed [15:0] s16_data;
  logic dw_valid = 0, dw_ready, dw_rsp_valid, dw_rsp_tag, dw_cancelled;
  logic [1:0] dw_cancelled_mask;
  logic group_start = 0, group_ready, acc_valid = 0;
  logic signed [31:0] acc [N], bias [N], dw_acc [N], dw_multiplier [N];
  logic [5:0] dw_right [N];
  logic signed [7:0] result [N];
  logic signed [31:0] matrix_multiplier = 32'sh40000000, matrix_shift = 0;
  always #5 clk = !clk;

  npu_output_pipeline #(.p_size(N), .p_bus_width(64), .p_requant_compute_lanes(LANES),
      .p_requant_max_ia_reuse(1), .p_ia_reuse_num_max(1),
      .p_enable_per_channel(0), .p_enable_is_mode(0)) dut (
    .clk(clk), .rst_n(rst_n), .i_run_vector(run_vector), .i_exec_init_requant(init),
    .i_acc_data_out(acc), .i_acc_data_valid(acc_valid), .i_compute_bias_latched(bias),
    .i_act_max(32'sd127), .i_act_min(-32'sd128), .i_bias_base('0),
    .i_bias_group_scalar('0), .i_bias_sleep(1'b0), .i_bias_switch(1'b0),
    .i_cfg_dataflow_mode_eff(1'b0), .i_direct_output_cfg(1'b0),
    .i_dst_row_stride_b('0), .i_dst_zp('0),
    .i_dw_quant_accumulator(dw_acc), .i_dw_quant_mask('1),
    .i_dw_quant_maximum(32'sd127), .i_dw_quant_minimum(-32'sd128),
    .i_dw_quant_multiplier(dw_multiplier), .i_dw_quant_offset('0),
    .i_dw_quant_req_tag(1'b1), .i_dw_quant_req_valid(dw_valid), .i_dw_quant_right(dw_right),
    .o_dw_quant_req_ready(dw_ready), .o_dw_quant_cancelled(dw_cancelled),
    .o_dw_quant_cancelled_mask(dw_cancelled_mask), .o_dw_quant_rsp_tag(dw_rsp_tag),
    .o_dw_quant_rsp_valid(dw_rsp_valid), .i_requant_group_waiting(1'b0),
    .i_s16_quant_valid(s16_valid), .o_s16_quant_ready(s16_ready), .i_s16_quant_tag(s16_tag),
    .i_s16_quant_acc(64'sd42), .i_s16_quant_multiplier(32'sh40000000),
    .i_s16_quant_shift(7'sd1), .i_s16_quant_min(-16'sd32768), .i_s16_quant_max(16'sd32767),
    .o_s16_quant_valid(s16_rsp_valid), .i_s16_quant_ready(s16_rsp_ready),
    .o_s16_quant_tag(s16_rsp_tag), .o_s16_quant_data(s16_data), .o_s16_quant_error(s16_error),
    .i_s16_quant_flush(flush), .o_s16_quant_idle(s16_idle),
    .i_exec_dst_base('0), .i_exec_init_oa(1'b0), .i_exec_k(32'd1), .i_exec_m(32'd16),
    .i_exec_q_mult(matrix_multiplier), .i_exec_q_shift(matrix_shift),
    .i_exec_stream_k(32'd1), .i_exec_stream_m(32'd16), .i_frame_mode_q(1'b0),
    .i_ia_reuse_num_eff(32'd1), .i_init_cfg_ia(1'b0), .i_init_cfg_oa(1'b0),
    .i_is_bias_group_rows_target('0), .i_is_mode(1'b0), .i_load_quant_granted(1'b0),
    .i_oa_chunk_cols_pre('0), .i_oa_dma_busy(1'b0), .i_oa_dma_done(1'b0),
    .i_oa_dma_src_wready(1'b0), .i_oa_is_coalesce_pre(1'b0), .i_oa_ws_coalesce_pre(1'b0),
    .i_output_reserve_banks('0), .i_output_s16_ready_threshold('0),
    .i_output_s16_reserve_banks('0), .i_output_s8_ready_threshold('0),
    .i_output_pending(1'b1), .i_ps_capacity_fault(1'b0), .i_quant_dma_raw_data('0),
    .i_quant_dma_raw_valid(1'b0), .i_requant_group_rows(32'd1),
    .i_requant_group_start(group_start), .i_run_16x8(1'b0), .i_send_ia_trigger(1'b0),
    .i_tile_calc_over(1'b1), .i_use_per_channel_eff(1'b0), .i_write_oa_granted(1'b0),
    .i_ws_final_bias(1'b0), .o_direct_final_stream(), .o_fifo_full_flag(),
    .o_fifo_issue_full_flag(), .o_fifo_issue_blocked(), .o_is_bias_read_idx(),
    .o_load_quant_req(), .o_oa_calc_over(), .o_oa_dma_base_addr(), .o_oa_dma_burst_len_m1(),
    .o_oa_dma_row_stride(), .o_oa_dma_rows_to_read(), .o_oa_dma_src_wdata(),
    .o_oa_dma_src_wmask(), .o_oa_dma_src_wvalid(), .o_oa_dma_start(),
    .o_quant_dma_base_addr(), .o_quant_dma_burst_len_m1(), .o_quant_dma_lhs_zp(),
    .o_quant_dma_linear_read_mode(), .o_quant_dma_row_stride(), .o_quant_dma_rows_to_read(),
    .o_quant_dma_slot_id(), .o_quant_dma_start(), .o_quant_dma_use_16bits(),
    .o_quant_params_valid(), .o_requant_group_ready(group_ready), .o_requant_out(result), .o_write_oa_req()
  );

  initial begin
    for (int i = 0; i < N; i++) begin
      acc[i] = 0; bias[i] = 0; dw_acc[i] = i + 7;
      dw_multiplier[i] = 32'sh40000000; dw_right[i] = 30;
    end
    repeat (3) @(negedge clk);
    rst_n = 1; run_vector = 1; dw_valid = 1;
    do @(negedge clk); while (!dw_ready);
    @(posedge clk); #1; @(negedge clk); dw_valid = 0; init = 1;
    @(posedge clk); #1; @(negedge clk); init = 0;
    while (!dw_rsp_valid) begin
      if (dw_cancelled) $fatal(1, "S8 request cancelled by matrix initialization");
      @(negedge clk);
    end
    if (!dw_rsp_tag || dw_cancelled || result[0] !== 8'sd7 || result[1] !== 8'sd8)
      $fatal(1, "S8 result or tag mismatch");
    @(negedge clk); s16_valid = 1;
    do @(negedge clk); while (!s16_ready);
    @(posedge clk); #1; @(negedge clk); s16_valid = 0; init = 1;
    @(posedge clk); #1; @(negedge clk); init = 0;
    while (!s16_rsp_valid) @(negedge clk);
    repeat (3) begin
      if (s16_idle || !s16_rsp_valid || s16_rsp_tag != 5'd9 || s16_data != 16'sd42 || s16_error)
        $fatal(1, "S16 result or stall mismatch");
      @(negedge clk);
    end
    init = 1; @(posedge clk); #1; @(negedge clk); init = 0;
    if (!s16_rsp_valid || s16_rsp_tag != 5'd9 || s16_data != 16'sd42 || s16_idle)
      $fatal(1, "S16 response lost during matrix initialization");
    s16_rsp_ready = 1; @(posedge clk); #1; @(negedge clk); s16_rsp_ready = 0;
    if (!s16_idle) $fatal(1, "S16 did not become idle");
    s16_valid = 1; do @(negedge clk); while (!s16_ready);
    @(posedge clk); #1; @(negedge clk); s16_valid = 0; flush = 1;
    @(posedge clk); #1; @(negedge clk); flush = 0;
    if (!s16_idle || s16_rsp_valid) $fatal(1, "S16 flush failed");
    repeat (10) begin @(negedge clk); if (s16_rsp_valid) $fatal(1, "stale S16 response"); end
    run_vector = 0; matrix_multiplier = 32'sh40000000; matrix_shift = 1; init = 1;
    @(posedge clk); #1; @(negedge clk); init = 0;
    while (!group_ready) @(negedge clk);
    group_start = 1; @(posedge clk); #1; @(negedge clk); group_start = 0;
    acc[0] = 11; acc[1] = -12; acc_valid = 1;
    @(posedge clk); #1; @(negedge clk); acc_valid = 0;
    while (!dut.requant_out_valid) @(negedge clk);
    if (result[0] !== 8'sd11 || result[1] !== -8'sd12)
      $fatal(1, "matrix reinitialization result mismatch %0d %0d", result[0], result[1]);
    $display("OUTPUT_INIT_PASS lanes=%0d", LANES); $finish;
  end
  initial begin #20000; $fatal(1, "test timeout"); end
endmodule
