// SPDX-License-Identifier: Apache-2.0
// 独立向量回归连接真实矩阵量化模块，逐周期检查共享请求与返回。
module vector_shared_quant_test #(
  parameter int TILE=16, BUS_WIDTH=64
) (
  input logic clk, rst_n,
  input logic quant_req_valid,
  output logic quant_req_ready,
  input logic quant_req_tag,
  input logic signed [31:0] quant_req_accumulator[TILE],
  input logic signed [31:0] quant_req_multiplier[TILE],
  input logic [5:0] quant_req_right[TILE],
  input logic [TILE-1:0] quant_req_mask,
  input logic signed [31:0] quant_req_offset, quant_req_minimum, quant_req_maximum,
  output logic quant_rsp_valid, quant_rsp_tag,
  output logic quant_rsp_cancelled,
  output logic [1:0] quant_rsp_cancelled_mask,
  output logic signed [7:0] quant_rsp_data[TILE]
  ,input logic s16_quant_req_valid
  ,output logic s16_quant_req_ready
  ,input logic [4:0] s16_quant_req_tag
  ,input logic signed [63:0] s16_quant_req_acc
  ,input logic signed [31:0] s16_quant_req_multiplier
  ,input logic signed [6:0] s16_quant_req_shift
  ,input logic signed [15:0] s16_quant_req_min,s16_quant_req_max
  ,output logic s16_quant_rsp_valid
  ,input logic s16_quant_rsp_ready
  ,output logic [4:0] s16_quant_rsp_tag
  ,output logic signed [15:0] s16_quant_rsp_data
  ,output logic s16_quant_rsp_error
  ,input logic s16_quant_flush
  ,output logic s16_quant_idle
);
  logic signed [31:0] matrix_data[TILE];
  logic matrix_valid;
  for (genvar lane=0;lane<TILE;lane++) assign matrix_data[lane]='0;

  vec_requant #(
    .BUS_WIDTH(BUS_WIDTH),.VLEN(TILE),.MAX_IA_REUSE(1),
    .ENABLE_PER_CHANNEL(1),.ENABLE_IS_MODE(1),.ENABLE_S16(1'b1),
    .p_compute_lanes(2),.p_input_rows(TILE)
  ) u_shared (
    .clk(clk),.rst_n(rst_n),.init_cfg(1'b0),
    .cfg_per_channel(1'b0),.cfg_dataflow_mode(1'b0),.cfg_s16(1'b0),
    .activation_min_in(-32'sd128),.activation_max_in(32'sd127),.dst_offset_in(32'sd0),
    .multiplier_in(32'sd0),.shift_in(32'sd0),.k(32'd0),.m(32'd0),.ia_reuse_num_in(32'd1),
    .load_quant_granted(1'b0),.dma_raw_data('0),.dma_raw_valid(1'b0),
    .load_quant_req(),.quant_params_valid(),.dma_start(),.dma_is_write(),.dma_linear_read_mode(),
    .dma_base_addr(),.dma_row_stride(),.dma_rows_to_read(),.dma_burst_len_m1(),.dma_slot_id(),.dma_use_16bits(),.dma_lhs_zp(),
    .i_group_start(1'b0),.i_group_waiting(1'b0),.i_group_rows(32'd0),
    .o_group_ready(),.out_tile_done(),.out_vec_s16(),.quant_multiplier_lane(),.quant_shift_lane(),
    .i_dw_enable(1'b1),.i_dw_valid(quant_req_valid),.o_dw_ready(quant_req_ready),
    .o_dw_cancelled(quant_rsp_cancelled),.o_dw_cancelled_mask(quant_rsp_cancelled_mask),
    .i_s16_req_valid(s16_quant_req_valid),.o_s16_req_ready(s16_quant_req_ready),
    .i_s16_req_tag(s16_quant_req_tag),.i_s16_req_value(s16_quant_req_acc),
    .i_s16_req_multiplier(s16_quant_req_multiplier),.i_s16_req_shift(s16_quant_req_shift),
    .i_s16_req_minimum(s16_quant_req_min),.i_s16_req_maximum(s16_quant_req_max),
    .o_s16_rsp_valid(s16_quant_rsp_valid),.i_s16_rsp_ready(s16_quant_rsp_ready),
    .o_s16_rsp_tag(s16_quant_rsp_tag),.o_s16_rsp_data(s16_quant_rsp_data),.o_s16_rsp_error(s16_quant_rsp_error),
    .i_s16_flush(s16_quant_flush),.o_s16_idle(s16_quant_idle),.o_s16_cancelled(),.o_s16_cancelled_tag(),.o_s16_cancelled_mask(),
    .i_dw_tag(quant_req_tag),.i_dw_accumulator(quant_req_accumulator),
    .i_dw_multiplier(quant_req_multiplier),.i_dw_right(quant_req_right),.i_dw_mask(quant_req_mask),
    .i_dw_offset(quant_req_offset),.i_dw_minimum(quant_req_minimum),.i_dw_maximum(quant_req_maximum),
    .o_dw_valid(quant_rsp_valid),.o_dw_tag(quant_rsp_tag),
    .in_valid(1'b0),.in_tile_done(1'b0),.in_vec_s32(matrix_data),
    .out_valid(matrix_valid),.out_vec_s8(quant_rsp_data)
  );
  always_ff @(posedge clk) if (rst_n) assert(!matrix_valid);
endmodule
