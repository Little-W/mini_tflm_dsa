// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 向量子系统：统一封装 vector_engine、s16_bias_loader、s16_dw_backend、
// S16 偏置字节偏移计数 FSM（rst_n 域）、s16_ps_drain_ready 延迟拍（core_rst_n 域）
// 以及 S8/S16 部分和 SRAM 与 DMA 写回复用逻辑。
module vector_subsystem #(
  parameter bit p_vector_capable = 1'b1,
  parameter int p_tile = 16,
  parameter int p_bus_width = 64,
  parameter int p_dma_size = 4 * p_tile,
  parameter int p_ia_data_width = 16,
  parameter int p_pe_count = (p_tile < 16) ? p_tile : 16,
  parameter int p_window_lanes = (p_pe_count >= 16) ? 16 : (p_bus_width / 8),
  parameter bit p_shared_storage_enable = 1'b0,
  parameter int p_shared_storage_addr_width = 12,
  parameter int p_max_taps = 49,
  parameter int p_pool_max_taps = 256,
  parameter bit p_enable_s16_spatial = 1'b1,
  parameter int p_s16_channels = 16,
  parameter bit p_use_external_scalar_requant = 1'b0
) (
  input  wire logic clk,
  input  wire logic rst_n,
  input  wire logic core_rst_n,

  // 配置、启停与状态接口
  input  wire logic i_start,
  input  wire vector_engine_pkg::vector_engine_cfg_t i_cfg,
  input  wire logic i_done_ready,
  input  wire logic i_task_done_fire,
  input  wire logic i_s16_spatial_allowed,
  input  wire logic i_run_vector,
  input  wire logic i_abort_pending,
  input  wire logic i_dma_idle,
  input  wire logic i_dma_bus_error,
  input  wire logic i_raw_storage_error,
  input  wire logic i_ps_store_idle,
  input  wire logic i_ps_ram_active,
  output logic o_ready,
  output logic o_done_valid,
  output logic [1:0] o_error,
  output logic o_s16_any,
  output logic o_s16_drain_busy,
  output logic o_s16_range_event,
  output logic o_s16_bus_event,
  output logic o_s16_bridge_idle,

  // 共享 S16 标量量化器接口（对接 npu_output_pipeline）
  output logic o_s16_quant_req_valid,
  input  wire logic i_s16_quant_req_ready,
  output logic [4:0] o_s16_quant_req_tag,
  output logic signed [63:0] o_s16_quant_req_acc,
  output logic signed [31:0] o_s16_quant_req_multiplier,
  output logic signed [6:0] o_s16_quant_req_shift,
  output logic signed [15:0] o_s16_quant_req_min,
  output logic signed [15:0] o_s16_quant_req_max,
  input  wire logic i_s16_quant_rsp_valid,
  output logic o_s16_quant_rsp_ready,
  input  wire logic [4:0] i_s16_quant_rsp_tag,
  input  wire logic signed [15:0] i_s16_quant_rsp_data,
  input  wire logic i_s16_quant_rsp_error,
  output logic o_s16_quant_flush,
  input  wire logic i_s16_quant_idle,

  // 并行 DW 量化器接口（对接 npu_output_pipeline）
  output logic o_dw_quant_req_valid,
  input  wire logic i_dw_quant_req_ready,
  output logic o_dw_quant_req_tag,
  output logic signed [31:0] o_dw_quant_req_accumulator [p_tile],
  output logic signed [31:0] o_dw_quant_req_multiplier [p_tile],
  output logic [5:0] o_dw_quant_req_right [p_tile],
  output logic [p_tile-1:0] o_dw_quant_req_mask,
  output logic signed [31:0] o_dw_quant_req_offset,
  output logic signed [31:0] o_dw_quant_req_minimum,
  output logic signed [31:0] o_dw_quant_req_maximum,
  output logic [31:0] o_dw_quant_req_address,
  output logic [4:0] o_dw_quant_req_count,
  input  wire logic i_dw_quant_rsp_valid,
  input  wire logic i_dw_quant_rsp_tag,

  // 统一权重与部分和 SRAM 接口（对接 vector_shared_store）
  output logic o_weight_read_en,
  output logic [p_shared_storage_addr_width-1:0] o_weight_read_addr,
  input  wire logic i_weight_read_valid,
  input  wire logic [127:0] i_weight_read_data,
  output logic o_weight_write_en,
  output logic [p_shared_storage_addr_width-1:0] o_weight_write_addr,
  output logic [127:0] o_weight_write_data,
  output logic [15:0] o_weight_write_mask,
  output logic o_ps_read_en,
  output logic [p_shared_storage_addr_width-1:0] o_ps_read_addr,
  input  wire logic i_ps_read_valid,
  input  wire logic [511:0] i_ps_read_data,
  output logic o_ps_write_en,
  output logic [p_shared_storage_addr_width-1:0] o_ps_write_addr,
  output logic [511:0] o_ps_write_data,

  // 统一 DMA 配置接口
  output logic o_dma_cfg_valid,
  input  wire logic i_dma_cfg_ready,
  output logic o_dma_conv_enable,
  output logic o_dma_range_enable,
  output conv_im2col_pkg::conv_cfg_t o_dma_conv_cfg,
  output logic [31:0] o_dma_range_base [4],
  output logic [32:0] o_dma_range_end [4],

  // 统一 Window 读取接口
  output logic o_win_req_valid,
  input  wire logic i_win_req_ready,
  output logic [31:0] o_win_req_p0,
  output logic [31:0] o_win_req_q0,
  output logic [$clog2(p_tile+1)-1:0] o_win_req_cols,
  output logic [1:0] o_win_req_tag,
  input  wire logic i_win_rsp_valid,
  output logic o_win_rsp_ready,
  input  wire logic [1:0] i_win_rsp_tag,
  input  wire logic [$clog2(p_tile)-1:0] i_win_rsp_col,
  input  wire logic signed [15:0] i_win_rsp_data [p_window_lanes],
  input  wire logic [p_window_lanes-1:0] i_win_rsp_mask,
  input  wire logic i_win_rsp_last,
  input  wire logic i_win_rsp_error,
  input  wire logic i_win_busy,

  // 统一 DMA 读接口
  output logic o_dw_rd_req,
  output logic o_dw_rd_start,
  input  wire logic i_dw_rd_granted,
  output logic [31:0] o_dw_rd_base_addr,
  output logic [31:0] o_dw_rd_row_stride,
  output logic [31:0] o_dw_rd_rows_to_read,
  output logic [31:0] o_dw_rd_valid_cols,
  output logic [7:0] o_dw_rd_burst_len_m1,
  output logic o_dw_rd_use_16bits,
  input  wire logic i_dw_rd_busy,
  input  wire logic i_dw_rd_done,
  input  wire logic i_dw_rd_error,
  input  wire logic signed [p_ia_data_width-1:0] i_dw_rd_data [p_bus_width/8],
  input  wire logic i_dw_rd_valid [p_bus_width/8],
  input  wire logic [$clog2(p_dma_size)-1:0] i_dw_rd_col_base,
  input  wire logic [p_bus_width-1:0] i_dw_rd_raw_data,
  input  wire logic i_dw_rd_raw_valid,

  // 统一 DMA 写接口
  output logic o_dw_wr_req,
  output logic o_dw_wr_start,
  input  wire logic i_dw_wr_granted,
  output logic [31:0] o_dw_wr_base_addr,
  output logic [31:0] o_dw_wr_rows_to_write,
  output logic [7:0] o_dw_wr_burst_len_m1,
  output logic [p_bus_width-1:0] o_dw_src_wdata,
  output logic [p_bus_width/8-1:0] o_dw_src_wmask,
  output logic o_dw_src_wvalid,
  input  wire logic i_dw_src_wready,
  input  wire logic i_dw_wr_busy,
  input  wire logic i_dw_wr_done,
  input  wire logic i_dw_wr_error,

  // LCV-QZO / ORCA-QZO 复用接口
  input  wire logic [1:0] i_zo_vpu_mode = 2'b00,
  input  wire logic i_zo_seed_load = 1'b0,
  input  wire logic i_zo_rwh_en = 1'b0,
  input  wire logic i_zo_sr_en = 1'b0,
  input  wire logic i_zo_ema_nodecay = 1'b0,
  input  wire logic i_zo_cls_en = 1'b0,
  input  wire logic [3:0] i_zo_target_cls = 4'd0,
  input  wire logic [3:0] i_zo_num_classes = 4'd0,
  input  wire logic [5:0] i_zo_h_idx = 6'd0,
  input  wire logic signed [7:0] i_zo_diff_i8 = 8'sd0,
  input  wire logic signed [15:0] i_zo_neg_lr_q8 = 16'sd0,
  input  wire logic [p_tile-1:0] i_zo_lfsr_z = '0,
  input  wire logic [7:0] i_zo_sr_rand8 = 8'd0,
  output logic o_zo_lfsr_step,
  output logic [4:0] o_zo_clz_k,
  output logic [31:0] o_zo_l1_abs_acc,
  output logic                    o_vec_scalar_en,
  output logic                    o_vec_scalar_shift_only,
  output logic signed [31:0]      o_vec_scalar_value,
  output logic signed [31:0]      o_vec_scalar_multiplier,
  output logic [5:0]              o_vec_scalar_shift,
  output logic                    o_vec_scalar_sr_en,
  output logic [7:0]              o_vec_scalar_sr_rand8,
  output logic signed [31:0]      o_vec_scalar_offset,
  output logic signed [31:0]      o_vec_scalar_min,
  output logic signed [31:0]      o_vec_scalar_max,
  input  wire logic signed [63:0] i_vec_scalar_product          = '0,
  input  wire logic signed [33:0] i_vec_scalar_comb_rounded     = '0,
  input  wire logic signed [7:0]  i_vec_scalar_floor_s8         = '0,
  input  wire logic signed [7:0]  i_vec_scalar_shift_rounded_s8 = '0,
  input  wire logic signed [7:0]  i_vec_scalar_clamped_s8       = '0
);
  localparam int p_bus_bytes = p_bus_width / 8;

  // S16 模式与偏置加载状态（p_enable_s16_spatial 门控）
  logic s16_dw_mode_q;
  logic s16_pool_mode_q;
  logic s16_bias_absent_q;
  logic [31:0] s16_bias_offset_q;
  logic s16_bias_done_q;
  logic s16_bias_length_fault_q;
  logic s16_bias_active_q;
  logic s16_any;

  // S16 后端粘滞错误与部分和排空延迟拍（p_enable_s16_spatial 门控）
  logic s16_backend_error_q;
  logic s16_ps_drain_ready_q;

  // 子模块互联信号
  logic s16_range_error;
  logic s16_bus_error;
  logic s16_accum_error;
  logic s16_engine_range_event;
  logic s16_engine_failed;
  logic s16_pool_fault;
  logic s16_backend_busy;
  logic s16_pool_write_busy;
  logic s16_bias_fault;
  logic s16_bias_ready;
  logic s16_bias_start;
  logic s16_bias_valid;
  logic s16_bias_done_event;
  logic s16_bias_error;
  logic signed [63:0] s16_loaded_bias [16];
  logic [1023:0] s16_bias_data;
  logic [1023:0] s16_snapshot_data;
  logic s16_snapshot_valid;
  logic s16_snapshot_ready;
  logic s16_snapshot_retired;
  logic [4:0] s16_snapshot_count;
  logic [4:0] s16_param_index;
  logic [31:0] s16_snapshot_address;
  logic signed [31:0] s16_param_multiplier;
  logic signed [6:0] s16_param_shift;
  logic signed [15:0] s16_activation_min;
  logic signed [15:0] s16_activation_max;
  logic s16_pool_start;
  logic s16_pool_start_ready;
  logic s16_pool_valid;
  logic s16_pool_data_ready;
  logic s16_pool_cancel;
  logic s16_pool_write_done;
  logic s16_pool_write_error;
  logic [31:0] s16_pool_address;
  logic [4:0] s16_pool_count;
  logic [4:0] s16_pool_channel;
  logic signed [15:0] s16_pool_data;

  // S8 / S16 PS SRAM 与 DMA 写回分路信号
  logic engine_ps_read_en;
  logic engine_ps_write_en;
  logic [511:0] engine_ps_write_data;
  logic backend_ps_read_en;
  logic backend_ps_write_en;
  logic [p_shared_storage_addr_width-1:0] backend_ps_read_addr;
  logic [p_shared_storage_addr_width-1:0] backend_ps_write_addr;
  logic [511:0] backend_ps_write_data;

  logic engine_wr_req;
  logic engine_wr_start;
  logic [31:0] engine_wr_base_addr;
  logic [31:0] engine_wr_rows_to_write;
  logic [7:0] engine_wr_burst_len_m1;
  logic [p_bus_width-1:0] engine_src_wdata;
  logic [p_bus_bytes-1:0] engine_src_wmask;
  logic engine_src_wvalid;

  logic backend_wr_req;
  logic backend_wr_start;
  logic [31:0] backend_wr_base_addr;
  logic [31:0] backend_wr_rows_to_write;
  logic [7:0] backend_wr_burst_len_m1;
  logic [p_bus_width-1:0] backend_src_wdata;
  logic [p_bus_bytes-1:0] backend_src_wmask;
  logic backend_src_wvalid;

  logic engine_storage_error;
  logic s16_flush;
  logic s16_bias_ready_eff;
  logic dma_cfg_ready_eff;
  logic signed [15:0] dw_rd_data_s16 [p_bus_bytes];

  assign s16_any = s16_dw_mode_q || s16_pool_mode_q;
  assign s16_flush = s16_engine_failed || i_abort_pending;
  assign s16_bias_ready_eff = s16_bias_absent_q ||
      (s16_bias_ready && s16_bias_done_q && !s16_bias_fault && !s16_bias_length_fault_q);
  assign dma_cfg_ready_eff = i_dma_cfg_ready && i_run_vector;

`ifdef NPU_SIM_ASSERT
  // 已接收的十六位任务在共享量化流水排空前保持向量任务标志。
  assert property (@(posedge clk) disable iff (!rst_n)
      (s16_any && !i_s16_quant_idle) |-> i_run_vector);
`endif

  assign engine_storage_error = i_raw_storage_error ||
      (s16_any && s16_backend_error_q) ||
      (s16_dw_mode_q && (s16_accum_error || s16_bias_fault || s16_bias_length_fault_q));

  assign o_s16_any = s16_any;
  assign o_s16_drain_busy = s16_any && (s16_backend_busy || s16_pool_write_busy || s16_bias_active_q);
  assign o_s16_range_event = s16_any && (s16_engine_range_event || s16_range_error);
  assign o_s16_bus_event = s16_any && (i_dma_bus_error || i_raw_storage_error || s16_bus_error ||
      s16_bias_fault || s16_bias_length_fault_q || s16_pool_fault);
  assign o_s16_bridge_idle = !s16_backend_busy && !s16_pool_write_busy && !s16_bias_active_q;

  generate
    if (p_enable_s16_spatial) begin : g_s16_ctrl_regs
      logic [31:0] s16_bias_expected_q;
      logic s16_ps_ram_recent_q;

      // 寄存 s16 后端粘滞错误反馈，切断 abort_pending -> s16_backend -> vec_requant -> engine_storage_error -> shared_storage 组合链。
      always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
          s16_backend_error_q <= 1'b0;
        end else begin
          s16_backend_error_q <= s16_any && (s16_range_error || s16_bus_error);
        end
      end

      // 任务类型在启动时保存，偏置字节偏移随 DMA 数据拍推进（rst_n 域）。
      always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          s16_dw_mode_q           <= 1'b0;
          s16_pool_mode_q         <= 1'b0;
          s16_bias_absent_q       <= 1'b1;
          s16_bias_offset_q       <= 32'd0;
          s16_bias_expected_q     <= 32'd0;
          s16_bias_done_q         <= 1'b0;
          s16_bias_length_fault_q <= 1'b0;
          s16_bias_active_q       <= 1'b0;
        end else begin
          if (i_start) begin
            s16_dw_mode_q <= i_s16_spatial_allowed && i_cfg.vector_s16 &&
                (i_cfg.op == vector_engine_pkg::DW_S8);
            s16_pool_mode_q <= i_s16_spatial_allowed && i_cfg.vector_s16 &&
                ((i_cfg.op == vector_engine_pkg::AVGPOOL_S8) ||
                 (i_cfg.op == vector_engine_pkg::MAXPOOL_S8));
            s16_bias_absent_q       <= (i_cfg.bias_base == 32'd0);
            s16_bias_length_fault_q <= 1'b0;
            s16_bias_active_q       <= 1'b0;
            s16_bias_done_q         <= 1'b0;
          end else if (i_task_done_fire) begin
            s16_dw_mode_q   <= 1'b0;
            s16_pool_mode_q <= 1'b0;
          end

          if (s16_bias_start) begin
            s16_bias_offset_q       <= 32'd0;
            s16_bias_expected_q     <= {24'd0, s16_snapshot_count, 3'b000};
            s16_bias_done_q         <= 1'b0;
            s16_bias_length_fault_q <= 1'b0;
            s16_bias_active_q       <= 1'b1;
          end else if (s16_bias_valid && s16_bias_active_q) begin
            s16_bias_offset_q <= s16_bias_offset_q + 32'(p_bus_bytes);
            if ((s16_bias_offset_q + 32'(p_bus_bytes)) > s16_bias_expected_q) begin
              s16_bias_length_fault_q <= 1'b1;
            end
          end

          if (s16_bias_done_event) begin
            s16_bias_active_q <= 1'b0;
            if (s16_bias_error ||
                ((s16_bias_offset_q + (s16_bias_valid ? 32'(p_bus_bytes) : 32'd0)) != s16_bias_expected_q)) begin
              s16_bias_length_fault_q <= 1'b1;
            end else begin
              s16_bias_done_q <= 1'b1;
            end
          end else if (i_abort_pending && i_dma_idle) begin
            s16_bias_active_q <= 1'b0;
          end
        end
      end

      // 对部分和存储的空闲状态寄存，避免形成组合反馈（core_rst_n 域）。
      always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
          s16_ps_drain_ready_q <= 1'b0;
          s16_ps_ram_recent_q  <= 1'b0;
        end else begin
          s16_ps_ram_recent_q  <= i_ps_ram_active;
          s16_ps_drain_ready_q <= i_ps_store_idle && !s16_ps_ram_recent_q && !i_ps_ram_active &&
              !o_ps_read_en && !o_ps_write_en;
        end
      end

      for (genvar s16_lane = 0; s16_lane < 16; s16_lane++) begin : g_s16_bias_data
        assign s16_bias_data[64*s16_lane +: 64] = s16_bias_absent_q ? 64'd0 : s16_loaded_bias[s16_lane];
      end
    end else begin : g_no_s16_ctrl_regs
      assign s16_dw_mode_q           = 1'b0;
      assign s16_pool_mode_q         = 1'b0;
      assign s16_bias_absent_q       = 1'b1;
      assign s16_bias_offset_q       = 32'd0;
      assign s16_bias_done_q         = 1'b0;
      assign s16_bias_length_fault_q = 1'b0;
      assign s16_bias_active_q       = 1'b0;
      assign s16_backend_error_q     = 1'b0;
      assign s16_ps_drain_ready_q    = 1'b0;
      assign s16_bias_data           = '0;
    end
  endgenerate

  // S8 / S16 PS SRAM 复用
  assign o_ps_read_en    = s16_dw_mode_q ? backend_ps_read_en    : engine_ps_read_en;
  assign o_ps_write_en   = s16_dw_mode_q ? backend_ps_write_en   : engine_ps_write_en;
  assign o_ps_read_addr  = s16_dw_mode_q ? backend_ps_read_addr  : '0;
  assign o_ps_write_addr = s16_dw_mode_q ? backend_ps_write_addr : '0;
  assign o_ps_write_data = s16_dw_mode_q ? backend_ps_write_data : engine_ps_write_data;

  // S8 / S16 DMA 写回复用
  assign o_dw_wr_req           = s16_any ? backend_wr_req           : engine_wr_req;
  assign o_dw_wr_start         = s16_any ? backend_wr_start         : engine_wr_start;
  assign o_dw_wr_base_addr     = s16_any ? backend_wr_base_addr     : engine_wr_base_addr;
  assign o_dw_wr_rows_to_write = s16_any ? backend_wr_rows_to_write : engine_wr_rows_to_write;
  assign o_dw_wr_burst_len_m1  = s16_any ? backend_wr_burst_len_m1  : engine_wr_burst_len_m1;
  assign o_dw_src_wdata        = s16_any ? backend_src_wdata        : engine_src_wdata;
  assign o_dw_src_wmask        = s16_any ? backend_src_wmask        : engine_src_wmask;
  assign o_dw_src_wvalid       = s16_any ? backend_src_wvalid       : engine_src_wvalid;

  generate
    if (p_enable_s16_spatial) begin : g_s16_spatial
      s16_bias_loader #(
        .p_channels  (p_s16_channels),
        .p_bus_width (p_bus_width)
      ) u_s16_bias (
        .clk            (clk),
        .rst_n          (core_rst_n),
        .i_flush        (s16_flush),
        .i_start        (s16_bias_start),
        .i_bias_present (1'b1),
        .i_active       (s16_snapshot_count),
        .i_valid        (s16_bias_valid),
        .i_byte_offset  (s16_bias_offset_q),
        .i_data         (i_dw_rd_raw_data),
        .i_error        (s16_bias_done_event && s16_bias_error),
        .o_ready        (s16_bias_ready),
        .o_fault        (s16_bias_fault),
        .o_bias         (s16_loaded_bias)
      );

      s16_dw_backend #(
        .p_bus_width  (p_bus_width),
        .p_addr_width (p_shared_storage_addr_width),
        .p_channels   (p_s16_channels)
      ) u_s16_backend (
        .clk                    (clk),
        .rst_n                  (core_rst_n),
        .i_enable               (s16_dw_mode_q),
        .i_flush                (s16_flush),
        .i_dma_abort            (i_abort_pending),
        .i_storage_error        (i_raw_storage_error),
        .i_pool_mode            (s16_pool_mode_q),
        .i_pool_start           (s16_pool_start),
        .o_pool_start_ready     (s16_pool_start_ready),
        .i_pool_address         (s16_pool_address),
        .i_pool_count           (s16_pool_count),
        .i_pool_data_valid      (s16_pool_valid),
        .o_pool_data_ready      (s16_pool_data_ready),
        .i_pool_channel         (s16_pool_channel),
        .i_pool_data            (s16_pool_data),
        .i_pool_cancel          (s16_pool_cancel),
        .o_pool_write_done      (s16_pool_write_done),
        .o_pool_write_error     (s16_pool_write_error),
        .o_pool_write_busy      (s16_pool_write_busy),
        .i_snapshot_valid       (s16_snapshot_valid),
        .o_snapshot_ready       (s16_snapshot_ready),
        .i_snapshot_data        (s16_snapshot_data),
        .i_snapshot_count       (s16_snapshot_count),
        .i_snapshot_address     (s16_snapshot_address),
        .o_param_index          (s16_param_index),
        .i_param_multiplier     (s16_param_multiplier),
        .i_param_shift          (s16_param_shift),
        .i_activation_min       (s16_activation_min),
        .i_activation_max       (s16_activation_max),
        .o_ps_write_en          (backend_ps_write_en),
        .o_ps_write_addr        (backend_ps_write_addr),
        .o_ps_write_data        (backend_ps_write_data),
        .o_ps_read_en           (backend_ps_read_en),
        .o_ps_read_addr         (backend_ps_read_addr),
        .i_ps_read_valid        (i_ps_read_valid),
        .i_ps_read_data         (i_ps_read_data),
        .i_ps_drain_ready       (s16_ps_drain_ready_q),
        .o_quant_req_valid      (o_s16_quant_req_valid),
        .i_quant_req_ready      (i_s16_quant_req_ready),
        .o_quant_req_tag        (o_s16_quant_req_tag),
        .o_quant_req_acc        (o_s16_quant_req_acc),
        .o_quant_req_multiplier (o_s16_quant_req_multiplier),
        .o_quant_req_shift      (o_s16_quant_req_shift),
        .o_quant_req_min        (o_s16_quant_req_min),
        .o_quant_req_max        (o_s16_quant_req_max),
        .i_quant_rsp_valid      (i_s16_quant_rsp_valid),
        .o_quant_rsp_ready      (o_s16_quant_rsp_ready),
        .i_quant_rsp_tag        (i_s16_quant_rsp_tag),
        .i_quant_rsp_data       (i_s16_quant_rsp_data),
        .i_quant_rsp_error      (i_s16_quant_rsp_error),
        .o_quant_flush          (o_s16_quant_flush),
        .i_quant_idle           (i_s16_quant_idle),
        .o_dw_wr_req            (backend_wr_req),
        .i_dw_wr_granted        (i_dw_wr_granted),
        .o_dw_wr_start          (backend_wr_start),
        .o_dw_wr_base           (backend_wr_base_addr),
        .o_dw_wr_rows           (backend_wr_rows_to_write),
        .o_dw_wr_burst_len_m1   (backend_wr_burst_len_m1),
        .o_dw_src_wdata         (backend_src_wdata),
        .o_dw_src_wmask         (backend_src_wmask),
        .o_dw_src_wvalid        (backend_src_wvalid),
        .i_dw_src_wready        (i_dw_src_wready),
        .i_dw_wr_busy           (i_dw_wr_busy),
        .i_dw_wr_done           (i_dw_wr_done),
        .i_dw_wr_error          (i_dw_wr_error),
        .i_dma_idle             (i_dma_idle),
        .o_snapshot_retired     (s16_snapshot_retired),
        .o_busy                 (s16_backend_busy),
        .o_range_error          (s16_range_error),
        .o_bus_error            (s16_bus_error)
      );
    end else begin : g_no_s16_spatial
      assign s16_bias_ready             = 1'b0;
      assign s16_bias_fault             = 1'b0;
      for (genvar lane = 0; lane < 16; lane++) begin : g_zero_bias
        assign s16_loaded_bias[lane]    = 64'sd0;
      end
      assign s16_pool_start_ready       = 1'b0;
      assign s16_pool_data_ready        = 1'b0;
      assign s16_pool_write_done        = 1'b0;
      assign s16_pool_write_error       = 1'b0;
      assign s16_pool_write_busy        = 1'b0;
      assign s16_snapshot_ready         = 1'b0;
      assign s16_param_index            = 5'd0;
      assign backend_ps_write_en        = 1'b0;
      assign backend_ps_write_addr      = '0;
      assign backend_ps_write_data      = '0;
      assign backend_ps_read_en         = 1'b0;
      assign backend_ps_read_addr       = '0;
      assign o_s16_quant_req_valid      = 1'b0;
      assign o_s16_quant_req_tag        = 5'd0;
      assign o_s16_quant_req_acc        = 64'sd0;
      assign o_s16_quant_req_multiplier = 32'sd0;
      assign o_s16_quant_req_shift      = 7'sd0;
      assign o_s16_quant_req_min        = 16'sd0;
      assign o_s16_quant_req_max        = 16'sd0;
      assign o_s16_quant_rsp_ready      = 1'b0;
      assign o_s16_quant_flush          = 1'b0;
      assign backend_wr_req             = 1'b0;
      assign backend_wr_start           = 1'b0;
      assign backend_wr_base_addr       = 32'd0;
      assign backend_wr_rows_to_write   = 32'd0;
      assign backend_wr_burst_len_m1    = 8'd0;
      assign backend_src_wdata          = '0;
      assign backend_src_wmask          = '0;
      assign backend_src_wvalid         = 1'b0;
      assign s16_snapshot_retired       = 1'b0;
      assign s16_backend_busy           = 1'b0;
      assign s16_range_error            = 1'b0;
      assign s16_bus_error              = 1'b0;
      logic unused_no_s16_sigs;
      assign unused_no_s16_sigs = &{1'b0,
        rst_n, i_s16_spatial_allowed, i_task_done_fire, i_abort_pending,
        i_ps_store_idle, i_ps_ram_active, i_dma_idle,
        i_s16_quant_req_ready, i_s16_quant_rsp_valid, i_s16_quant_rsp_tag,
        i_s16_quant_rsp_data, i_s16_quant_rsp_error, i_s16_quant_idle,
        s16_flush, s16_bias_start, s16_bias_valid, s16_bias_done_event, s16_bias_error,
        s16_snapshot_data, s16_snapshot_valid, s16_snapshot_count, s16_snapshot_address,
        s16_param_multiplier, s16_param_shift, s16_activation_min, s16_activation_max,
        s16_pool_start, s16_pool_valid, s16_pool_cancel, s16_pool_address,
        s16_pool_count, s16_pool_channel, s16_pool_data, s16_ps_drain_ready_q,
        s16_bias_offset_q, s16_loaded_bias[0][0]
      };
    end
  endgenerate

  generate
    if (p_vector_capable) begin : g_vector_engine
      for (genvar lane = 0; lane < p_bus_bytes; lane++) begin : g_data
        assign dw_rd_data_s16[lane] = 16'($signed(i_dw_rd_data[lane]));
      end

      vector_engine #(
        .BUS_WIDTH                 (p_bus_width),
        .TILE                      (p_tile),
        .DMA_SIZE                  (p_dma_size),
        .WINDOW_LANES              (p_window_lanes),
        .SHARED_STORAGE_ENABLE     (p_shared_storage_enable),
        .SHARED_STORAGE_ADDR_WIDTH (p_shared_storage_addr_width),
        .PE_COUNT                  (p_pe_count),
        .MAX_TAPS                  (p_max_taps),
        .POOL_MAX_TAPS             (p_pool_max_taps),
        .p_use_external_scalar_requant (p_use_external_scalar_requant)
      ) u_engine (
        .clk                      (clk),
        .rst_n                    (core_rst_n),
        .start                    (i_start),
        .cfg                      (i_cfg),
        .ready                    (o_ready),
        .done_valid               (o_done_valid),
        .done_ready               (i_done_ready),
        .error                    (o_error),
        .o_weight_read_en         (o_weight_read_en),
        .o_weight_read_addr       (o_weight_read_addr),
        .i_weight_read_valid      (i_weight_read_valid),
        .i_weight_read_data       (i_weight_read_data),
        .o_weight_write_en        (o_weight_write_en),
        .o_weight_write_addr      (o_weight_write_addr),
        .o_weight_write_data      (o_weight_write_data),
        .o_weight_write_mask      (o_weight_write_mask),
        .o_ps_read_en             (engine_ps_read_en),
        .i_ps_read_valid          (i_ps_read_valid),
        .i_ps_read_data           (i_ps_read_data),
        .o_ps_write_en            (engine_ps_write_en),
        .o_ps_write_data          (engine_ps_write_data),
        .i_storage_error          (engine_storage_error),
        .i_s16_bias               (s16_bias_data),
        .i_s16_bias_ready         (s16_bias_ready_eff),
        .i_s16_snapshot_ready     (s16_snapshot_ready),
        .i_s16_snapshot_retired   (s16_snapshot_retired),
        .i_s16_backend_busy       (s16_backend_busy),
        .i_s16_param_index        (s16_param_index),
        .o_s16_snapshot_valid     (s16_snapshot_valid),
        .o_s16_snapshot_data      (s16_snapshot_data),
        .o_s16_snapshot_count     (s16_snapshot_count),
        .o_s16_snapshot_address   (s16_snapshot_address),
        .o_s16_accum_error        (s16_accum_error),
        .o_s16_range_event        (s16_engine_range_event),
        .o_s16_failed             (s16_engine_failed),
        .o_s16_pool_fault         (s16_pool_fault),
        .o_s16_param_multiplier   (s16_param_multiplier),
        .o_s16_param_shift        (s16_param_shift),
        .o_s16_activation_min     (s16_activation_min),
        .o_s16_activation_max     (s16_activation_max),
        .o_s16_bias_load_start    (s16_bias_start),
        .o_s16_bias_load_valid    (s16_bias_valid),
        .o_s16_bias_load_done     (s16_bias_done_event),
        .o_s16_bias_load_error    (s16_bias_error),
        .i_s16_pool_start_ready   (s16_pool_start_ready),
        .i_s16_pool_data_ready    (s16_pool_data_ready),
        .i_s16_pool_write_done    (s16_pool_write_done),
        .i_s16_pool_write_error   (s16_pool_write_error),
        .i_s16_pool_write_busy    (s16_pool_write_busy),
        .o_s16_pool_start         (s16_pool_start),
        .o_s16_pool_address       (s16_pool_address),
        .o_s16_pool_count         (s16_pool_count),
        .o_s16_pool_valid         (s16_pool_valid),
        .o_s16_pool_channel       (s16_pool_channel),
        .o_s16_pool_data          (s16_pool_data),
        .o_s16_pool_cancel        (s16_pool_cancel),
        .dma_cfg_valid            (o_dma_cfg_valid),
        .dma_cfg_ready            (dma_cfg_ready_eff),
        .dma_conv_enable          (o_dma_conv_enable),
        .dma_range_enable         (o_dma_range_enable),
        .dma_conv_cfg             (o_dma_conv_cfg),
        .dma_range_base           (o_dma_range_base),
        .dma_range_end            (o_dma_range_end),
        .win_req_valid            (o_win_req_valid),
        .win_req_ready            (i_win_req_ready),
        .win_req_p0               (o_win_req_p0),
        .win_req_q0               (o_win_req_q0),
        .win_req_cols             (o_win_req_cols),
        .win_req_tag              (o_win_req_tag),
        .win_rsp_valid            (i_win_rsp_valid),
        .win_rsp_ready            (o_win_rsp_ready),
        .win_rsp_tag              (i_win_rsp_tag),
        .win_rsp_col              (i_win_rsp_col),
        .win_rsp_data             (i_win_rsp_data),
        .win_rsp_mask             (i_win_rsp_mask),
        .win_rsp_last             (i_win_rsp_last),
        .win_rsp_error            (i_win_rsp_error),
        .win_busy                 (i_win_busy),
        .quant_req_valid          (o_dw_quant_req_valid),
        .quant_req_ready          (i_dw_quant_req_ready),
        .quant_req_tag            (o_dw_quant_req_tag),
        .quant_req_accumulator    (o_dw_quant_req_accumulator),
        .quant_req_multiplier     (o_dw_quant_req_multiplier),
        .quant_req_right          (o_dw_quant_req_right),
        .quant_req_mask           (o_dw_quant_req_mask),
        .quant_req_offset         (o_dw_quant_req_offset),
        .quant_req_minimum        (o_dw_quant_req_minimum),
        .quant_req_maximum        (o_dw_quant_req_maximum),
        .quant_req_address        (o_dw_quant_req_address),
        .quant_req_count          (o_dw_quant_req_count),
        .quant_rsp_valid          (i_dw_quant_rsp_valid),
        .quant_rsp_tag            (i_dw_quant_rsp_tag),
        .rd_req                   (o_dw_rd_req),
        .rd_start                 (o_dw_rd_start),
        .rd_granted               (i_dw_rd_granted),
        .rd_base_addr             (o_dw_rd_base_addr),
        .rd_row_stride            (o_dw_rd_row_stride),
        .rd_rows_to_read          (o_dw_rd_rows_to_read),
        .rd_valid_cols            (o_dw_rd_valid_cols),
        .rd_burst_len_m1          (o_dw_rd_burst_len_m1),
        .rd_use_16bits            (o_dw_rd_use_16bits),
        .rd_busy                  (i_dw_rd_busy),
        .rd_done                  (i_dw_rd_done),
        .rd_error                 (i_dw_rd_error),
        .rd_data                  (dw_rd_data_s16),
        .rd_valid                 (i_dw_rd_valid),
        .rd_col_base              (i_dw_rd_col_base),
        .rd_raw_data              (i_dw_rd_raw_data),
        .rd_raw_valid             (i_dw_rd_raw_valid),
        .wr_req                   (engine_wr_req),
        .wr_start                 (engine_wr_start),
        .wr_granted               (i_dw_wr_granted),
        .wr_base_addr             (engine_wr_base_addr),
        .wr_rows_to_write         (engine_wr_rows_to_write),
        .wr_burst_len_m1          (engine_wr_burst_len_m1),
        .src_wdata                (engine_src_wdata),
        .src_wmask                (engine_src_wmask),
        .src_wvalid               (engine_src_wvalid),
        .src_wready               (i_dw_src_wready),
        .wr_busy                  (i_dw_wr_busy),
        .wr_done                  (i_dw_wr_done),
        .wr_error                 (i_dw_wr_error),
        .i_zo_vpu_mode            (i_zo_vpu_mode),
        .i_zo_seed_load           (i_zo_seed_load),
        .i_zo_rwh_en              (i_zo_rwh_en),
        .i_zo_sr_en               (i_zo_sr_en),
        .i_zo_ema_nodecay         (i_zo_ema_nodecay),
        .i_zo_cls_en              (i_zo_cls_en),
        .i_zo_target_cls          (i_zo_target_cls),
        .i_zo_num_classes         (i_zo_num_classes),
        .i_zo_h_idx               (i_zo_h_idx),
        .i_zo_diff_i8             (i_zo_diff_i8),
        .i_zo_neg_lr_q8           (i_zo_neg_lr_q8),
        .i_zo_lfsr_z              (i_zo_lfsr_z),
        .i_zo_sr_rand8            (i_zo_sr_rand8),
        .o_zo_lfsr_step           (o_zo_lfsr_step),
        .o_zo_clz_k               (o_zo_clz_k),
        .o_zo_l1_abs_acc          (o_zo_l1_abs_acc),
        .o_scalar_req_en          (o_vec_scalar_en),
        .o_scalar_req_shift_only  (o_vec_scalar_shift_only),
        .o_scalar_req_value       (o_vec_scalar_value),
        .o_scalar_req_multiplier  (o_vec_scalar_multiplier),
        .o_scalar_req_shift       (o_vec_scalar_shift),
        .o_scalar_req_sr_en       (o_vec_scalar_sr_en),
        .o_scalar_req_sr_rand8    (o_vec_scalar_sr_rand8),
        .o_scalar_req_offset      (o_vec_scalar_offset),
        .o_scalar_req_min         (o_vec_scalar_min),
        .o_scalar_req_max         (o_vec_scalar_max),
        .i_scalar_rsp_product          (i_vec_scalar_product),
        .i_scalar_rsp_comb_rounded     (i_vec_scalar_comb_rounded),
        .i_scalar_rsp_floor_s8         (i_vec_scalar_floor_s8),
        .i_scalar_rsp_shift_rounded_s8 (i_vec_scalar_shift_rounded_s8),
        .i_scalar_rsp_clamped_s8       (i_vec_scalar_clamped_s8)
      );
    end else begin : g_no_vector_engine
      assign o_vec_scalar_en         = 1'b0;
      assign o_vec_scalar_shift_only = 1'b0;
      assign o_vec_scalar_value      = '0;
      assign o_vec_scalar_multiplier = '0;
      assign o_vec_scalar_shift      = '0;
      assign o_vec_scalar_sr_en      = 1'b0;
      assign o_vec_scalar_sr_rand8   = '0;
      assign o_vec_scalar_offset     = '0;
      assign o_vec_scalar_min        = '0;
      assign o_vec_scalar_max        = '0;
      assign o_zo_lfsr_step         = 1'b0;
      assign o_zo_clz_k             = 5'd23;
      assign o_zo_l1_abs_acc        = 32'd0;
      assign o_weight_read_en       = 1'b0;
      assign o_weight_read_addr     = '0;
      assign o_weight_write_en      = 1'b0;
      assign o_weight_write_addr    = '0;
      assign o_weight_write_data    = '0;
      assign o_weight_write_mask    = '0;
      assign engine_ps_read_en      = 1'b0;
      assign engine_ps_write_en     = 1'b0;
      assign engine_ps_write_data   = '0;
      assign s16_snapshot_valid     = 1'b0;
      assign s16_snapshot_data      = '0;
      assign s16_snapshot_count     = '0;
      assign s16_snapshot_address   = '0;
      assign s16_accum_error        = 1'b0;
      assign s16_engine_range_event = 1'b0;
      assign s16_engine_failed      = 1'b0;
      assign s16_pool_fault         = 1'b0;
      assign s16_param_multiplier   = '0;
      assign s16_param_shift        = '0;
      assign s16_activation_min     = '0;
      assign s16_activation_max     = '0;
      assign s16_bias_start         = 1'b0;
      assign s16_bias_valid         = 1'b0;
      assign s16_bias_done_event    = 1'b0;
      assign s16_bias_error         = 1'b0;
      assign s16_pool_start         = 1'b0;
      assign s16_pool_address       = '0;
      assign s16_pool_count         = '0;
      assign s16_pool_valid         = 1'b0;
      assign s16_pool_channel       = '0;
      assign s16_pool_data          = '0;
      assign s16_pool_cancel        = 1'b0;
      assign o_ready                = 1'b1;
      assign o_done_valid           = 1'b0;
      assign o_error                = 2'b01;
      assign o_dma_cfg_valid        = 1'b0;
      assign o_dma_conv_enable      = 1'b0;
      assign o_dma_range_enable     = 1'b0;
      assign o_dma_conv_cfg         = '0;
      for (genvar r = 0; r < 4; r++) begin : g_ranges
        assign o_dma_range_base[r] = '0;
        assign o_dma_range_end[r]  = '0;
      end
      assign o_win_req_valid        = 1'b0;
      assign o_win_req_p0           = '0;
      assign o_win_req_q0           = '0;
      assign o_win_req_cols         = '0;
      assign o_win_req_tag          = '0;
      assign o_win_rsp_ready        = 1'b1;
      assign o_dw_rd_req            = 1'b0;
      assign o_dw_rd_start          = 1'b0;
      assign o_dw_rd_use_16bits     = 1'b0;
      assign o_dw_rd_base_addr      = '0;
      assign o_dw_rd_row_stride     = '0;
      assign o_dw_rd_rows_to_read   = '0;
      assign o_dw_rd_valid_cols     = '0;
      assign o_dw_rd_burst_len_m1   = '0;
      assign engine_wr_req          = 1'b0;
      assign engine_wr_start        = 1'b0;
      assign engine_wr_base_addr    = '0;
      assign engine_wr_rows_to_write = '0;
      assign engine_wr_burst_len_m1 = '0;
      assign engine_src_wdata       = '0;
      assign engine_src_wmask       = '0;
      assign engine_src_wvalid      = 1'b0;
      assign o_dw_quant_req_valid   = 1'b0;
      assign o_dw_quant_req_tag     = 1'b0;
      assign o_dw_quant_req_mask    = '0;
      assign o_dw_quant_req_offset  = '0;
      assign o_dw_quant_req_minimum = '0;
      assign o_dw_quant_req_maximum = '0;
      assign o_dw_quant_req_address = '0;
      assign o_dw_quant_req_count   = '0;
      for (genvar lane = 0; lane < p_tile; lane++) begin : g_quant_zero
        assign o_dw_quant_req_accumulator[lane] = '0;
        assign o_dw_quant_req_multiplier[lane]  = '0;
        assign o_dw_quant_req_right[lane]       = '0;
      end
    end
  endgenerate
endmodule

`default_nettype wire
