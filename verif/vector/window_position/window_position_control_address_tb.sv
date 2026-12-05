`timescale 1ns/1ps
`default_nettype none
module window_position_control_address_tb;
  import vector_engine_pkg::*;
  import vector_engine_control_pkg::*;
  logic clk=0,rst_n=0,check_done=0,check_error=0,advance=0,checking=0;
  logic [31:0] count=0, fetch_position, position_next;
  logic dut_position_valid, legacy_valid, unused_equal;
  vector_engine_cfg_t cfg_value='0;
  logic req_ready=0;
  wire req_valid, request_advance, reference_req, unused_dma_conv_enable;
  wire reference_available=checking && legacy_valid && u_address.window_fetch_in_bounds;
  wire reference_idle=reference_available && !u_address.window_response_fault &&
      !u_address.input_reserved[0];
  wire reference_advance=(reference_req && req_ready) ||
      (checking && legacy_valid && !u_address.window_fetch_in_bounds);
  logic [8:0] kernel_count=1;
  state_t state_driver=IDLE;
  logic [31:0] last_saved;
  logic candidate_valid;
  logic candidate_initial,candidate_next;
  logic [33:0] zero_steps [8] = '{default:'0};
  logic [32:0] zero_range_end [4] = '{default:'0};
  logic zero_rd_valid [8] = '{default:1'b0};
  integer cycles=0;
  assign position_next=fetch_position+32'd1;
  vector_engine_control #(.p_tile(16),.p_pe_count(8),.p_bus_width(64),.p_window_lanes(8)) u_control (
    .clk(clk),.rst_n(rst_n),.i_start(1'b0),.i_cfg(cfg_value),.i_position_count({32'd0,count}),
    .i_kernel_count({55'd0,kernel_count}),.i_config_check_done(check_done),.i_config_check_error(check_error),
    .i_fetch_position_next(position_next),.i_window_fetch_advance(advance),.o_fetch_position(fetch_position),
    .o_fetch_position_valid(dut_position_valid),
    .i_s16_pool_active(1'b0),.i_s16_pool_allow(1'b0),.i_s16_pool_fault(1'b0),
    .i_s16_pool_done(1'b0),.i_s16_pool_backend_busy(1'b0),.i_done_ready(1'b0),
    .i_dma_cfg_ready(1'b0),.i_win_rsp_last(1'b0),.i_win_busy(1'b0),.i_storage_error(1'b0),
    .i_rd_granted(1'b0),.i_rd_done(1'b0),.i_rd_error(1'b0),.i_rd_raw_data(64'd0),
    .i_rd_raw_valid(1'b0),.i_wr_done(1'b0),.i_wr_error(1'b0),.i_channels(32'd0),
    .i_fetch_ox_next(16'd0),.i_ox_next(16'd0),.i_oy_next(16'd0),
    .i_channel_remaining(32'd0),.i_channel_next(16'd0),.i_channel_has_more(1'b0),
    .i_vector_next_active(5'd0),.i_vector_has_more(1'b0),.i_compute_group_last_q(1'b0),
    .i_pool_pixel_has_more_q(1'b0),.i_fetch_tap_offset_next(32'd0),
    .i_position_offset_next(32'd0),.i_pool_byte_offset_next(32'd0),.i_vector_offset_next(32'd0),
    .i_weight_row_last_fire(1'b0),.i_parameter_row_last_fire(1'b0),.i_parameter_three_rows(1'b0),
    .i_parameter_two_rows(1'b0),.i_weight_tap_nxt(9'd0),.i_weight_tap_after_next(9'd0),
    .i_tap_last_wide(1'b0),.i_tap_last_config(1'b0),.i_tap_last_zero(1'b0),
    .i_tap_last_increment(1'b0),.i_reduce_next(32'sd0),.i_param_bad(1'b0),
    .i_dw_in_bounds(1'b0),.i_output_last_column(16'd0),.i_global_pool(1'b0),
    .i_config_check_ready(1'b0),.i_dw_issue_fire(1'b0),.i_dw_group_last(1'b0),
    .i_dw_tap_advance(1'b0),.i_dw_snapshot_fire(1'b0),.i_dw_group_pending(1'b0),
    .i_dw_work_pending(1'b0),.i_writeback_ready(1'b0),.i_writeback_done(1'b0),
    .i_writeback_error(1'b0),.i_writeback_busy(1'b0),.i_avg_power_two(1'b0),.i_avg_done(1'b0),
    .i_input_bank_mask(2'd0),.i_input_ready(4'd0),.i_input_reserved(4'd0),
    .i_input_drain_ready(1'b0),.i_window_count_o_sum(32'd0),.i_window_response_fire(1'b0),
    .i_window_request_fire(1'b0),.i_window_response_fault(1'b0),.i_coordinate_step_o_value(zero_steps),
    .i_next_window_valid_q(1'b0),.i_next_window_x(34'sd0),.i_next_window_y(34'sd0),
    .i_kernel_column_end(1'b0),.i_padding_x_negative(16'd0),.i_padding_y_negative(16'd0),
    .i_soft_ready(1'b0),.i_soft_done(1'b0),.i_soft_error(2'd0),.i_soft_lut_req_valid(1'b0),
    .i_soft_lut_index(8'd0),.i_pool_next_elements(7'd0),.i_pool_next_pixels(7'd0),
    .i_pool_response_fire(1'b0),.i_pool_beat_count(4'd0),.i_pool_read_complete_saved(1'b0),
    .i_position_next(32'd0),.i_write_origin_next(32'd0),.i_serial_acc_read_data(32'sd0),
    .i_rounding_result(64'sd0),
    .o_ready(),.o_done_valid(),.o_error(),.o_dma_cfg_valid(),.o_rd_req(),.o_read_done_q(),
    .o_read_error_q(),.o_write_response_done_q(),.o_write_response_error_q(),.o_state(),
    .o_state_failed(),.o_state_compute_commit(),.o_state_pool_store(),.o_state_dw_execute(),
    .o_state_weight_read_phase(),.o_state_weight_zero_address(),.o_state_output_init(),
    .o_state_vector_init(),.o_state_dw_finish(),.o_window_fetch_phase(),.o_state_soft_lut_read(),
    .o_state_pool_read(),.o_load_kind(),.o_load_read_select(),.o_c(),.o_spatial(),.o_depthwise(),
    .o_binary_vector(),.o_add_s8(),.o_softmax_s8(),.o_byte_output(),.o_avg_pool(),.o_max_pool(),
    .o_min_pool(),.o_vector_max(),.o_vector_min(),.o_vector_hadamard(),.o_position(),
    .o_position_is_last(),.o_channel_base(),.o_active(),.o_active_lane_mask(),.o_taps(),
    .o_ox(),.o_oy(),.o_kx(),.o_kernel_last_column(),.o_tap(),.o_load_tap(),.o_valid_taps(),
    .o_vector_offset(),.o_compute_index(),.o_quant_index(),.o_reduce_index(),.o_compute_pool_group(),
    .o_fetch_tap_offset(),.o_position_offset(),.o_pool_byte_offset(),.o_weight_prefetch_q(),
    .o_tap_last_modulo(),.o_pe_op(),.o_add_stage(),.o_add_scaled_a(),.o_add_rounded(),.o_reduce_acc(),
    .o_input_y(),.o_input_x(),.o_input_origin_x(),.o_input_origin_y(),.o_write_origin(),.o_write_total(),
    .o_avg_negative(),.o_input_range_mode(),.o_read_bank(),.o_wf_bank(),.o_window_received(),
    .o_fetch_ox(),.o_fetch_x(),.o_fetch_y(),.o_fetch_origin_x(),.o_fetch_origin_y(),
    .o_soft_lut_index_q(),.o_soft_lut_data(),.o_pool_taps_remaining(),.o_pool_pixels(),
    .o_pool_received(),.o_pool_pixel(),.o_pool_elements(),.o_pool_input_index(),.o_pool_row_remaining()
  );
  vector_engine_address #(.p_tile(16),.p_pe_count(8),.p_bus_width(64),.p_window_lanes(8)) u_address (
    .clk(clk),.rst_n(rst_n),.i_position_count({32'd0,count}),.i_fetch_position(fetch_position),
    .i_fetch_position_valid(dut_position_valid),.i_start(1'b0),.i_dma_cfg_ready(1'b0),.i_cfg(cfg_value),.i_c(cfg_value),
    .i_state(CHECK),.i_spatial(1'b1),.i_depthwise(1'b1),.i_window_fetch_phase(checking),
    .i_fetch_x(34'sd0),.i_fetch_y(34'sd0),.i_active(5'd16),.i_wf_bank(2'd0),.i_read_bank(2'd0),
    .i_win_req_ready(req_ready),.i_win_rsp_valid(1'b0),.i_win_rsp_last(1'b0),.i_win_rsp_error(1'b0),
    .i_win_rsp_tag(2'd0),.i_win_rsp_mask(8'd0),.i_dw_issue_fire(1'b0),.i_dw_group_last(1'b0),
    .i_state_failed(1'b0),.i_state_compute_commit(1'b0),.i_window_write_pending(1'b0),
    .o_win_req_valid(req_valid),.o_window_fetch_advance(request_advance),.o_dma_conv_enable(unused_dma_conv_enable),
    .i_win_busy(1'b0),.i_weight_read_valid(1'b0),.i_ps_read_valid(1'b0),.i_rd_req(1'b0),
    .i_rd_granted(1'b0),.i_rd_busy(1'b0),.i_rd_done(1'b0),.i_rd_valid(zero_rd_valid),
    .i_rd_col_base(6'd0),.i_rd_raw_data(64'd0),.i_rd_raw_valid(1'b0),.i_wr_busy(1'b0),
    .i_read_done_q(1'b0),.i_state_soft_lut_read(1'b0),.i_state_pool_read(1'b0),
    .i_state_dw_execute(1'b0),.i_state_output_init(1'b0),.i_state_dw_finish(1'b0),
    .i_load_kind(LD_WEIGHT),.i_load_read_select(6'd0),.i_vector_hadamard(1'b0),
    .i_add_s8(1'b0),.i_binary_vector(1'b0),.i_softmax_s8(1'b0),.i_position(32'd0),
    .i_channel_base(16'd0),.i_taps(9'd0),.i_ox(16'd0),.i_kx(9'd0),
    .i_kernel_last_column(9'd0),.i_tap(9'd0),.i_valid_taps(9'd0),.i_vector_offset(32'd0),
    .i_compute_index(5'd0),.i_fetch_tap_offset(32'd0),.i_position_offset(32'd0),
    .i_pool_byte_offset(32'd0),.i_shared_weight_write_pending(1'b0),.i_tap_last_modulo(1'b0),
    .i_add_scaled_a(32'sd0),.i_add_rounded(64'sd0),.i_input_y(34'sd0),.i_input_x(34'sd0),
    .i_input_origin_x(34'sd0),.i_input_origin_y(34'sd0),.i_checked_range_end(zero_range_end),
    .i_config_check_done(1'b0),.i_dw_tap_advance(1'b0),.i_dw_snapshot_fire(1'b0),
    .i_dw_shared_inflight(2'd0),.i_writeback_busy(1'b0),.i_input_range_mode(1'b0),
    .i_window_received(32'd0),.i_fetch_ox(16'd0),.i_fetch_origin_x(34'sd0),
    .i_fetch_origin_y(34'sd0),.i_soft_lut_index_q(8'd0),.i_pool_taps_remaining(9'd0),
    .i_pool_pixels(7'd0),.i_pool_received(7'd0),.i_pool_pixel(7'd0),.i_pool_elements(7'd0),
    .i_pool_row_remaining(7'd0),
    .o_dma_range_enable(),.o_dma_conv_cfg(),.o_dma_range_base(),.o_dma_range_end(),
    .o_win_req_p0(),.o_win_req_q0(),.o_win_req_cols(),.o_win_req_tag(),.o_win_rsp_ready(),
    .o_rd_start(),.o_rd_im2col(),.o_rd_p0(),.o_rd_q0(),.o_rd_base_addr(),.o_rd_row_stride(),
    .o_rd_rows_to_read(),.o_rd_valid_cols(),.o_rd_burst_len_m1(),.o_rd_use_16bits(),.o_channels(),
    .o_fetch_ox_next(),.o_channel_remaining(),.o_channel_next(),.o_channel_has_more(),
    .o_vector_next_active(),.o_vector_has_more(),.o_compute_group_last_q(),.o_pool_pixel_has_more_q(),
    .o_fetch_position_next(),.o_fetch_tap_offset_next(),.o_position_offset_next(),
    .o_pool_byte_offset_next(),.o_vector_offset_next(),.o_add_input_sum(),.o_parameter_row_last_fire(),
    .o_parameter_three_rows(),.o_parameter_two_rows(),.o_param_bad(),.o_dw_in_bounds(),
    .o_output_last_column(),.o_global_pool(),.o_avg_power_two(),.o_avg_shift(),.o_input_bank_mask(),
    .o_input_ready(),.o_input_reserved(),.o_input_drain_ready(),.o_input_read_base(),.o_input_response_base(),
    .o_window_count_o_sum(),.o_window_response_fire(),.o_window_request_fire(),.o_window_response_fault(),
    .o_coordinate_step_o_value(),.o_next_window_valid_q(),.o_next_window_x(),.o_next_window_y(),
    .o_kernel_column_end(),.o_padding_x_negative(),.o_padding_y_negative(),.o_pool_next_elements(),
    .o_pool_next_pixels(),.o_pool_beat_count(),.o_pool_read_complete_saved(),.o_position_next(),.o_write_origin_next()
  );
  vector_window_request_qualify u_reference_qualify (
    .i_idle(reference_idle),.i_release_enabled(1'b0),.i_release(1'b0),.o_valid(reference_req));
  parallel_unsigned_compare #(.p_width(32)) u_legacy (
    .i_a(fetch_position),.i_b(count),.o_less(legacy_valid),.o_equal(unused_equal));
  always #5 clk=~clk;
  always_comb begin
    candidate_initial=|count;
    candidate_next=fetch_position!=last_saved;
    case (^count)
      1'b0,1'b1: ;
      default: candidate_initial=32'd0<count;
    endcase
    case (^{fetch_position,count})
      1'b0,1'b1: ;
      default: candidate_next=position_next<count;
    endcase
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin last_saved<=0;candidate_valid<=0;end
    else begin
      if (state_driver==CHECK_WAIT && check_done && !check_error) last_saved<=count-32'd1;
      if (advance && (u_control.fetch_tap+1==u_control.taps)) candidate_valid<=candidate_next;
      if (state_driver==TILE_INIT) candidate_valid<=candidate_initial;
    end
  end
  task automatic tick;
    @(posedge clk);#1;
    if (checking && (u_address.window_position_valid !== legacy_valid ||
                     dut_position_valid !== candidate_valid || req_valid !== reference_req ||
                     request_advance !== reference_advance))
      $fatal(1,"cycle=%0d count=%h position=%h old=%b new=%b",cycles,count,fetch_position,
          legacy_valid,u_address.window_position_valid);
    cycles++;
    @(negedge clk);
  endtask
  task automatic setup(input logic [31:0] positions,input logic [8:0] taps);
    checking=0;advance=0;count=positions;kernel_count=taps;
    state_driver=CHECK_WAIT;check_done=1;check_error=0;tick();
    check_done=0;state_driver=TILE_INIT;tick();
    state_driver=DW_EXECUTE;checking=1;
  endtask
  task automatic scan(input integer n,input bit stalls);
    for (int i=0;i<n;i++) begin
      req_ready=!stalls || $urandom_range(0,3)!=0;
      #1;advance=(reference_advance===1'b1);
      tick();
    end
    advance=0;
  endtask
  initial begin
    cfg_value.image.input_h=2;cfg_value.image.input_w=2;
    force u_control.state=state_driver;
    repeat(2) @(negedge clk);rst_n=1;
    setup(0,1);scan(8,0);
    setup(1,1);scan(8,0);
    setup(7,3);scan(100,1);
    setup(32'hffff_ffff,2);scan(200,0);
    checking=0;advance=0;
    force u_control.fetch_position=32'hffff_fffd;#1;release u_control.fetch_position;
    checking=1;scan(8,0);
    checking=0;advance=0;state_driver=FAILED;tick();
    state_driver=CHECK_WAIT;check_done=1;check_error=1;count=12;tick();
    check_done=0;check_error=0;setup(4,2);scan(40,1);
    setup(32'h0000_00x1,1);scan(4,0);
    checking=0;advance=0;state_driver=FAILED;tick();
    setup(3,1);scan(15,0);
    $display("WINDOW_POSITION_CONTROL_ADDRESS_PASS cycles=%0d",cycles);$finish;
  end
endmodule
`default_nettype wire
