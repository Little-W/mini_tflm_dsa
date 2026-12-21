// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 统一输出处理流水线：
// ps_result_ring_bridge (Shared PS SRAM 统一结果池 + 并发水位线 + IS 循环转置 + 2-entry dw_tag 查表)
// -> vec_requant (主动窄 Fetch 7 级流水，DW 参数直装 ws_mul_q/ws_amt_q，可选 S16 门控与 VCE 标量旁路)
// -> requant_to_oa_packer (0-BRAM 1-beat 打包)
// -> oa_writer (GEMM + VCE 2D 统一写回与直连握手)
module npu_output_pipeline #(
    parameter int unsigned p_bus_width             = 32'd64,
    parameter int unsigned p_dim_count_width       = 32'd16,
    parameter int unsigned p_enable_is_mode        = 32'd1,
    parameter int unsigned p_enable_per_channel    = 32'd1,
    parameter bit          p_enable_s16            = 1'b1,
    parameter int unsigned p_reg_width             = 32'd32,
    parameter int unsigned p_requant_max_ia_reuse  = 32'd32,
    parameter int unsigned p_size                  = 32'd16,
    parameter int unsigned p_requant_compute_lanes = 32'd4,
    parameter bit          p_shared_ram_enabled    = 1'b1,
    parameter int unsigned p_ps_addr_width         = 32'd12,
    parameter int unsigned p_ring_rows             = 32'd64,
    localparam int unsigned p_bus_lane_cap         = (p_bus_width / 32'd8),
    localparam int unsigned p_eff_compute_lanes    =
        (p_requant_compute_lanes > p_bus_lane_cap) ? p_bus_lane_cap : p_requant_compute_lanes
) (
    input  wire logic clk,
    input  wire logic rst_n,

    // GEMM 最终累加结果输入
    input  wire logic signed [31:0] i_acc_data_out [p_size],
    input  wire logic i_acc_data_valid,
    input  wire logic i_acc_inplace_valid,
    input  wire logic [p_ps_addr_width-1:0] i_acc_inplace_addr,
    output wire o_inplace_busy,
    input  wire logic i_tile_calc_over,
    input  wire logic i_ps_capacity_fault,

    // Shared PS SRAM 仲裁端口（对接 npu_top u_ram）
    input  wire logic [p_ps_addr_width-1:0] i_ring_base_addr,
    input  wire logic i_ps_ram_rd_busy,
    input  wire logic i_ps_ram_wr_busy,
    output wire [3:0] o_ps_ram_wr_en,
    output wire [p_ps_addr_width-1:0] o_ps_ram_wr_addr [0:3],
    output wire [127:0] o_ps_ram_wr_data [0:3],
    output wire [3:0] o_ps_ram_rd_en,
    output wire [p_ps_addr_width-1:0] o_ps_ram_rd_addr [0:3],
    input  wire logic [127:0] i_ps_ram_rd_data [0:3],

    // 量化与写回配置
    input  wire logic signed [p_reg_width-1:0] i_act_max,
    input  wire logic signed [p_reg_width-1:0] i_act_min,
    input  wire logic i_cfg_dataflow_mode_eff,
    input  wire logic [p_reg_width-1:0] i_dst_row_stride_b,
    input  wire logic signed [p_reg_width-1:0] i_dst_zp,
    input  wire logic [31:0] i_exec_dst_base,
    input  wire logic i_exec_init_oa,
    input  wire logic i_exec_init_requant,
    input  wire logic [31:0] i_exec_k,
    input  wire logic [31:0] i_exec_m,
    input  wire logic signed [31:0] i_exec_q_mult,
    input  wire logic signed [31:0] i_exec_q_shift,
    input  wire logic [31:0] i_exec_stream_k,
    input  wire logic [31:0] i_exec_stream_m,
    input  wire logic [p_reg_width-1:0] i_ia_reuse_num_eff,
    input  wire logic i_is_mode,
    input  wire logic i_run_16x8,
    input  wire logic i_run_vector,
    input  wire logic i_use_per_channel_eff,
    input  wire logic [31:0] i_requant_group_rows,

    // VCE DW_CONV_2D 待量化输入与写回完成返回
    input  wire logic i_dw_quant_req_valid,
    output wire o_dw_quant_req_ready,
    input  wire logic i_dw_quant_req_tag,
    input  wire logic signed [31:0] i_dw_quant_accumulator [p_size],
    input  wire logic signed [31:0] i_dw_quant_multiplier [p_size],
    input  wire logic [5:0] i_dw_quant_right [p_size],
    input  wire logic [p_size-1:0] i_dw_quant_mask,
    input  wire logic signed [31:0] i_dw_quant_offset,
    input  wire logic signed [31:0] i_dw_quant_minimum,
    input  wire logic signed [31:0] i_dw_quant_maximum,
    input  wire logic [31:0] i_dw_quant_req_address,
    input  wire logic [4:0] i_dw_quant_req_count,
    output wire o_dw_quant_rsp_valid,
    output wire o_dw_quant_rsp_tag,
    input  wire logic i_vce_flush = 1'b0,
    output wire o_vce_idle,

    // 共享 S16 标量量化接口（lane 0 独享）
    input  wire logic i_s16_quant_valid,
    output wire o_s16_quant_ready,
    input  wire logic [4:0] i_s16_quant_tag,
    input  wire logic signed [63:0] i_s16_quant_acc,
    input  wire logic signed [31:0] i_s16_quant_multiplier,
    input  wire logic signed [6:0] i_s16_quant_shift,
    input  wire logic signed [15:0] i_s16_quant_min,
    input  wire logic signed [15:0] i_s16_quant_max,
    output wire o_s16_quant_valid,
    input  wire logic i_s16_quant_ready,
    output wire [4:0] o_s16_quant_tag,
    output wire signed [15:0] o_s16_quant_data,
    output wire o_s16_quant_error,
    input  wire logic i_s16_quant_flush,
    output wire o_s16_quant_idle,

    // VCE 标量旁路接口（与 GEMM/DW/S16 严格互斥，复用 vec_requant lane 0）
    input  wire logic               i_vec_scalar_en         = 1'b0,
    input  wire logic               i_vec_scalar_shift_only = 1'b0,
    input  wire logic signed [31:0] i_vec_scalar_value      = '0,
    input  wire logic signed [31:0] i_vec_scalar_multiplier = '0,
    input  wire logic [5:0]         i_vec_scalar_shift      = '0,
    input  wire logic               i_vec_scalar_sr_en      = 1'b0,
    input  wire logic [7:0]         i_vec_scalar_sr_rand8   = '0,
    input  wire logic signed [31:0] i_vec_scalar_offset     = '0,
    input  wire logic signed [31:0] i_vec_scalar_min        = '0,
    input  wire logic signed [31:0] i_vec_scalar_max        = '0,
    output wire signed [63:0]      o_vec_scalar_product,
    output wire signed [7:0]       o_vec_scalar_floor_s8,
    output wire signed [7:0]       o_vec_scalar_shift_rounded_s8,
    output wire signed [7:0]       o_vec_scalar_clamped_s8,

    // VCE 8 通道并行 ADD_S8 / ADD_S16 复用接口
    input  wire logic               i_vec_add_en            = 1'b0,
    input  wire logic               i_vec_add_valid         = 1'b0,
    input  wire logic               i_vec_add_s16           = 1'b0,
    input  wire logic signed [31:0] i_vec_add_value [p_eff_compute_lanes],
    input  wire logic signed [31:0] i_vec_add_multiplier    = 32'sd0,
    input  wire logic [5:0]         i_vec_add_shift         = 6'd0,
    input  wire logic signed [31:0] i_vec_add_offset        = 32'sd0,
    input  wire logic signed [31:0] i_vec_add_min           = 32'sd0,
    input  wire logic signed [31:0] i_vec_add_max           = 32'sd0,
    output wire signed [31:0]       o_vec_add_rounded [p_eff_compute_lanes],
    output wire signed [7:0]        o_vec_add_s8      [p_eff_compute_lanes],
    output wire signed [15:0]       o_vec_add_s16     [p_eff_compute_lanes],

    // 量化参数 DMA 读接口
    output wire o_load_quant_req,
    input  wire logic i_load_quant_granted,
    output wire o_quant_params_valid,
    output wire o_quant_dma_start,
    output wire [p_reg_width-1:0] o_quant_dma_base_addr,
    output wire [7:0] o_quant_dma_burst_len_m1,
    input  wire logic [p_bus_width-1:0] i_quant_dma_raw_data,
    input  wire logic i_quant_dma_raw_valid,

    // 反压与完成状态
    output wire o_requant_group_ready,
    output wire o_oa_calc_over,

    // OA DMA 写接口
    output wire o_write_oa_req,
    input  wire logic i_write_oa_granted,
    output wire o_oa_dma_start,
    output wire [p_reg_width-1:0] o_oa_dma_base_addr,
    output wire [p_reg_width-1:0] o_oa_dma_row_stride,
    output wire [p_reg_width-1:0] o_oa_dma_rows_to_write,
    output wire [7:0] o_oa_dma_burst_len_m1,
    output wire [p_bus_width-1:0] o_oa_dma_src_wdata,
    output wire [p_bus_width/8-1:0] o_oa_dma_src_wmask,
    output wire o_oa_dma_src_wvalid,
    input  wire logic i_oa_dma_src_wready,
    input  wire logic i_oa_dma_busy,
    input  wire logic i_oa_dma_done,

    // F1-A: Writeback Streaming Residual Fusion (Conv2D + ADD_S8)
    input  wire logic               i_fuse_add_en       = 1'b0,
    input  wire logic [31:0]        i_fuse_rhs_base     = 32'd0,
    input  wire logic signed [8:0]  i_fuse_in1_zp       = 9'sd0,
    input  wire logic signed [8:0]  i_fuse_in2_zp       = 9'sd0,
    input  wire logic signed [7:0]  i_fuse_out_zp       = 8'sd0,
    input  wire logic signed [7:0]  i_fuse_act_min      = -8'sd128,
    input  wire logic signed [7:0]  i_fuse_act_max      = 8'sd127,
    input  wire logic signed [31:0] i_fuse_in1_mult     = 32'sd0,
    input  wire logic signed [31:0] i_fuse_in2_mult     = 32'sd0,
    input  wire logic signed [31:0] i_fuse_out_mult     = 32'sd0,
    input  wire logic [5:0]         i_fuse_s0_shift     = 6'd0,
    input  wire logic [5:0]         i_fuse_s1_shift     = 6'd0,
    input  wire logic [5:0]         i_fuse_s2_shift     = 6'd0,
    output wire                     o_fuse_dw_rd_req,
    output wire                     o_fuse_dw_rd_start,
    input  wire logic               i_fuse_dw_rd_granted = 1'b0,
    output wire [31:0]              o_fuse_dw_rd_base_addr,
    output wire [31:0]              o_fuse_dw_rd_row_stride,
    output wire [31:0]              o_fuse_dw_rd_rows_to_read,
    output wire [31:0]              o_fuse_dw_rd_valid_cols,
    output wire [7:0]               o_fuse_dw_rd_burst_len_m1,
    input  wire logic               i_fuse_dw_rd_done    = 1'b0,
    input  wire logic               i_fuse_dw_rd_error   = 1'b0,
    input  wire logic [p_bus_width-1:0] i_fuse_dw_rd_raw_data = '0,
    input  wire logic               i_fuse_dw_rd_raw_valid = 1'b0
);
    // 默认收敛至 4-lane（与 npu_top REQUANT_COMPUTE_LANES=4 对齐），兼顾吞吐与写回通路面积：
    // 4-lane 下 ps_result_ring_bridge 自动关闭 2-line 4x8 IS 缓存，vec_requant 量化通道与 IS 参数 bank 减半。

    // 1-cycle FF isolates sticky ps_capacity_fault from cross-hierarchy clear/reset fanout
    logic ps_capacity_fault_q;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ps_capacity_fault_q <= 1'b0;
        end else begin
            ps_capacity_fault_q <= i_ps_capacity_fault;
        end
    end
    // S16 共享量化入口单级寄存切片：切断 abort_pending_out_q -> s16_dw_datapath -> vec_requant 跨模块长组合路径。
    logic               s16_req_vld_q;
    logic               s16_flush_q;
    logic [4:0]         s16_req_tag_q;
    logic signed [63:0] s16_req_acc_q;
    logic signed [31:0] s16_req_mul_q;
    logic signed [6:0]  s16_req_shift_q;
    logic signed [15:0] s16_req_min_q;
    logic signed [15:0] s16_req_max_q;
    logic               s16_req_rq_ready;
    logic               s16_req_rq_idle;
    wire logic          s16_req_accept_in = i_s16_quant_valid && !s16_req_vld_q && !i_s16_quant_flush;
    // S16 共享量化出口单级寄存切片：切断 abort_pending_out_q -> vector_subsystem -> i_s16_quant_ready -> vec_requant.lane_en 组合链。
    logic               s16_rsp_vld_q;
    logic [4:0]         s16_rsp_tag_q;
    logic signed [15:0] s16_rsp_data_q;
    logic               s16_rsp_err_q;
    logic               s16_rsp_rq_valid, s16_rsp_rq_error;
    logic [4:0]         s16_rsp_rq_tag;
    logic signed [15:0] s16_rsp_rq_data;

    assign o_s16_quant_ready = !s16_req_vld_q && !i_s16_quant_flush;
    assign o_s16_quant_idle  = s16_req_rq_idle && !s16_req_vld_q && !s16_flush_q && !s16_rsp_vld_q;
    assign o_s16_quant_valid = s16_rsp_vld_q;
    assign o_s16_quant_tag   = s16_rsp_tag_q;
    assign o_s16_quant_data  = s16_rsp_data_q;
    assign o_s16_quant_error = s16_rsp_err_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s16_rsp_vld_q <= 1'b0;
        end else if (i_s16_quant_flush || s16_flush_q) begin
            s16_rsp_vld_q <= 1'b0;
        end else if (!s16_rsp_vld_q) begin
            if (s16_rsp_rq_valid) s16_rsp_vld_q <= 1'b1;
        end else if (i_s16_quant_ready) begin
            s16_rsp_vld_q <= 1'b0;
        end
    end

    always_ff @(posedge clk) begin
        if (!s16_rsp_vld_q && s16_rsp_rq_valid) begin
            s16_rsp_tag_q  <= s16_rsp_rq_tag;
            s16_rsp_data_q <= s16_rsp_rq_data;
            s16_rsp_err_q  <= s16_rsp_rq_error;
        end
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s16_req_vld_q <= 1'b0;
            s16_flush_q   <= 1'b0;
        end else begin
            s16_flush_q <= i_s16_quant_flush;
            if (i_s16_quant_flush) begin
                s16_req_vld_q <= 1'b0;
            end else if (s16_req_vld_q && s16_req_rq_ready) begin
                s16_req_vld_q <= 1'b0;
            end else if (s16_req_accept_in) begin
                s16_req_vld_q <= 1'b1;
            end
        end
    end
    always_ff @(posedge clk) begin
        if (s16_req_accept_in) begin
            s16_req_tag_q   <= i_s16_quant_tag;
            s16_req_acc_q   <= i_s16_quant_acc;
            s16_req_mul_q   <= i_s16_quant_multiplier;
            s16_req_shift_q <= i_s16_quant_shift;
            s16_req_min_q   <= i_s16_quant_min;
            s16_req_max_q   <= i_s16_quant_max;
        end
    end

    wire logic requant_in_clear = i_exec_init_requant || ps_capacity_fault_q;
    wire logic requant_init_cfg = i_exec_init_requant && !i_run_vector;

`ifdef NPU_SIM_ASSERT
    assert property (@(posedge clk) disable iff (!rst_n)
        i_run_vector |-> !requant_init_cfg);
    assert property (@(posedge clk) disable iff (!rst_n)
        (!i_run_vector && i_exec_init_requant) |-> requant_init_cfg);
`endif

    // Bridge <-> vec_requant 主动 Fetch 互连
    logic                       fetch_avail, fetch_is_dw, fetch_req, fetch_row_done, fetch_grant;
    logic [4:0]                 fetch_dw_count;
    logic [3:0]                 fetch_row_sel;
    logic [2:0]                 fetch_batch_sel;
    logic                       fetch_rsp_valid, fetch_rsp_is_dw;
    logic signed [31:0]         fetch_rsp_data [p_eff_compute_lanes];
    logic                       dw_param_we, dw_param_wr_slot, dw_param_rd_slot;
    logic                       dw_meta_tag;
    logic [p_eff_compute_lanes-1:0] dw_meta_mask;
    logic signed [31:0]         dw_meta_offset, dw_meta_min, dw_meta_max;

    // vec_requant <-> requant_to_oa_packer 窄流互连
    logic                       rq_out_valid, rq_out_ready;
    logic signed [7:0]          rq_out_s8  [p_eff_compute_lanes];
    logic signed [15:0]         rq_out_s16 [p_eff_compute_lanes];
    logic [p_eff_compute_lanes-1:0] rq_out_mask;
    logic                       rq_out_s16_mode, rq_out_row_last, rq_out_half_lanes;
    logic                       rq_out_is_dw, rq_out_dw_tag;

    // requant_to_oa_packer <-> oa_writer 64-bit 直连握手 + 2-entry dw_tag 查表
    logic                       pk_out_valid, pk_out_ready;
    logic [p_bus_width-1:0]     pk_out_data;
    logic [p_bus_width/8-1:0]   pk_out_mask;
    logic                       pk_out_is_dw, pk_out_dw_tag;
    logic                       fetch_tile_done, rq_pipe_busy;
    logic                       fuse_hold_fetch;
    logic                       fuse_tile_ready;
    logic [31:0]                fuse_tile_offset, fuse_row_stride;
    logic [4:0]                 fuse_tile_rows, fuse_beats_per_row;
    logic                       fuse_out_valid, fuse_out_ready;
    logic [p_bus_width-1:0]     fuse_out_data;
    logic [p_bus_width/8-1:0]   fuse_out_mask;
    logic                       fuse_out_is_dw, fuse_out_dw_tag;
    logic                       fuse_vec_add_en, fuse_vec_add_valid;
    logic signed [31:0]         fuse_vec_add_value [p_eff_compute_lanes];
    logic signed [31:0]         vec_add_value_mux  [p_eff_compute_lanes];
    always_comb begin
        for (int i = 0; i < p_eff_compute_lanes; i++) begin
            vec_add_value_mux[i] = i_run_vector ? i_vec_add_value[i] : fuse_vec_add_value[i];
        end
    end
    logic signed [31:0]         fuse_vec_add_multiplier;
    logic [5:0]                 fuse_vec_add_shift;
    logic signed [31:0]         fuse_vec_add_offset, fuse_vec_add_min, fuse_vec_add_max;
    logic [31:0]                dw_lookup_addr;
    logic [4:0]                 dw_lookup_count;

    // 1. Shared PS SRAM 统一结果池与并发水位线桥接
    ps_result_ring_bridge #(
        .p_size               (p_size),
        .p_compute_lanes      (p_eff_compute_lanes),
        .p_ring_rows          (p_ring_rows),
        .p_shared_ram_enabled (p_shared_ram_enabled),
        .p_ps_addr_width      (p_ps_addr_width)
    ) u_ps_result_ring_bridge (
        .clk                  (clk),
        .rst_n                (rst_n),
        .i_clear              (requant_init_cfg),
        .i_is_mode            (i_is_mode),
        .i_ring_base_addr     (i_ring_base_addr),
        .i_gemm_valid         (i_acc_data_valid && !requant_in_clear),
        .i_gemm_tile_done     (i_tile_calc_over && i_acc_data_valid && !requant_in_clear),
        .i_gemm_data          (i_acc_data_out),
        .i_gemm_inplace_valid (i_acc_inplace_valid),
        .i_gemm_inplace_addr  (i_acc_inplace_addr),
        .o_inplace_busy       (o_inplace_busy),
        .i_group_rows         (i_requant_group_rows),
        .o_group_ready        (o_requant_group_ready),
        .i_dw_enable          (i_run_vector),
        .i_dw_valid           (i_dw_quant_req_valid),
        .o_dw_ready           (o_dw_quant_req_ready),
        .i_dw_tag             (i_dw_quant_req_tag),
        .i_dw_accumulator     (i_dw_quant_accumulator),
        .i_dw_mask            (i_dw_quant_mask),
        .i_dw_offset          (i_dw_quant_offset),
        .i_dw_minimum         (i_dw_quant_minimum),
        .i_dw_maximum         (i_dw_quant_maximum),
        .i_dw_address         (i_dw_quant_req_address),
        .i_dw_count           (i_dw_quant_req_count),
        .o_dw_param_we        (dw_param_we),
        .o_dw_param_wr_slot   (dw_param_wr_slot),
        .o_dw_param_rd_slot   (dw_param_rd_slot),
        .o_fetch_avail        (fetch_avail),
        .o_fetch_is_dw        (fetch_is_dw),
        .o_fetch_dw_count     (fetch_dw_count),
        .i_fetch_req          (fetch_req),
        .i_fetch_row_sel      (fetch_row_sel),
        .i_fetch_batch_sel    (fetch_batch_sel),
        .i_fetch_row_done     (fetch_row_done),
        .o_fetch_grant        (fetch_grant),
        .o_fetch_rsp_valid    (fetch_rsp_valid),
        .o_fetch_rsp_data     (fetch_rsp_data),
        .o_fetch_rsp_is_dw    (fetch_rsp_is_dw),
        .o_dw_meta_tag        (dw_meta_tag),
        .o_dw_meta_mask       (dw_meta_mask),
        .o_dw_meta_offset     (dw_meta_offset),
        .o_dw_meta_min        (dw_meta_min),
        .o_dw_meta_max        (dw_meta_max),
        .i_dw_lookup_tag      (pk_out_dw_tag),
        .o_dw_lookup_addr     (dw_lookup_addr),
        .o_dw_lookup_count    (dw_lookup_count),
        .i_ram_rd_busy        (i_ps_ram_rd_busy),
        .i_ram_wr_busy        (i_ps_ram_wr_busy),
        .o_ram_wr_en          (o_ps_ram_wr_en),
        .o_ram_wr_addr        (o_ps_ram_wr_addr),
        .o_ram_wr_data        (o_ps_ram_wr_data),
        .o_ram_rd_en          (o_ps_ram_rd_en),
        .o_ram_rd_addr        (o_ps_ram_rd_addr),
        .i_ram_rd_data        (i_ps_ram_rd_data)
    );

    // 2. 主动窄 Fetch 重量化流水线
    vec_requant #(
        .BUS_WIDTH          (p_bus_width),
        .VLEN               (p_size),
        .REG_WIDTH          (p_reg_width),
        .MAX_IA_REUSE       (p_requant_max_ia_reuse),
        .ENABLE_PER_CHANNEL (p_enable_per_channel),
        .ENABLE_IS_MODE     (p_enable_is_mode),
        .ENABLE_S16         (p_enable_s16),
        .p_compute_lanes    (p_eff_compute_lanes)
    ) u_vec_requant (
        .clk                           (clk),
        .rst_n                         (rst_n),
        .init_cfg                      (requant_init_cfg),
        .cfg_per_channel               (i_use_per_channel_eff),
        .cfg_dataflow_mode             (i_cfg_dataflow_mode_eff),
        .cfg_s16                       (i_run_16x8),
        .activation_min_in             (i_act_min),
        .activation_max_in             (i_act_max),
        .dst_offset_in                 (i_dst_zp),
        .multiplier_in                 (i_exec_q_mult),
        .shift_in                      (i_exec_q_shift),
        .k                             (i_exec_stream_k),
        .m                             (i_exec_stream_m),
        .ia_reuse_num_in               (i_ia_reuse_num_eff),
        .load_quant_req                (o_load_quant_req),
        .load_quant_granted            (i_load_quant_granted),
        .quant_params_valid            (o_quant_params_valid),
        .dma_start                     (o_quant_dma_start),
        .dma_base_addr                 (o_quant_dma_base_addr),
        .dma_burst_len_m1              (o_quant_dma_burst_len_m1),
        .dma_raw_data                  (i_quant_dma_raw_data),
        .dma_raw_valid                 (i_quant_dma_raw_valid),
        .i_fetch_avail                 (fetch_avail && !(i_fuse_add_en && !i_run_vector && fuse_hold_fetch)),
        .i_fetch_is_dw                 (fetch_is_dw),
        .i_fetch_dw_count              (fetch_dw_count),
        .o_fetch_req                   (fetch_req),
        .o_fetch_row_sel               (fetch_row_sel),
        .o_fetch_batch_sel             (fetch_batch_sel),
        .o_fetch_row_done              (fetch_row_done),
        .o_fetch_tile_done             (fetch_tile_done),
        .o_pipe_busy                   (rq_pipe_busy),
        .i_fetch_grant                 (fetch_grant),
        .i_fetch_rsp_valid             (fetch_rsp_valid),
        .i_fetch_rsp_data              (fetch_rsp_data),
        .i_fetch_rsp_is_dw             (fetch_rsp_is_dw),
        .i_dw_meta_tag                 (dw_meta_tag),
        .i_dw_meta_mask                (dw_meta_mask),
        .i_dw_meta_offset              (dw_meta_offset),
        .i_dw_meta_min                 (dw_meta_min),
        .i_dw_meta_max                 (dw_meta_max),
        .i_dw_param_we                 (dw_param_we),
        .i_dw_param_wr_slot            (dw_param_wr_slot),
        .i_dw_param_rd_slot            (dw_param_rd_slot),
        .i_dw_param_mul                (i_dw_quant_multiplier),
        .i_dw_param_right              (i_dw_quant_right),
        .i_dw_enable                   (i_run_vector),
        .i_s16_req_valid               (s16_req_vld_q && !s16_flush_q),
        .i_s16_flush                   (s16_flush_q),
        .o_s16_req_ready               (s16_req_rq_ready),
        .o_s16_idle                    (s16_req_rq_idle),
        .i_s16_req_tag                 (s16_req_tag_q),
        .i_s16_req_value               (s16_req_acc_q),
        .i_s16_req_multiplier          (s16_req_mul_q),
        .i_s16_req_shift               (s16_req_shift_q),
        .i_s16_req_minimum             (s16_req_min_q),
        .i_s16_req_maximum             (s16_req_max_q),
        .o_s16_rsp_valid               (s16_rsp_rq_valid),
        .i_s16_rsp_ready               (!s16_rsp_vld_q),
        .o_s16_rsp_tag                 (s16_rsp_rq_tag),
        .o_s16_rsp_data                (s16_rsp_rq_data),
        .o_s16_rsp_error               (s16_rsp_rq_error),
        .i_vec_scalar_en               (i_vec_scalar_en),
        .i_vec_scalar_shift_only       (i_vec_scalar_shift_only),
        .i_vec_scalar_value            (i_vec_scalar_value),
        .i_vec_scalar_multiplier       (i_vec_scalar_multiplier),
        .i_vec_scalar_shift            (i_vec_scalar_shift),
        .i_vec_scalar_sr_en            (i_vec_scalar_sr_en),
        .i_vec_scalar_sr_rand8         (i_vec_scalar_sr_rand8),
        .i_vec_scalar_offset           (i_vec_scalar_offset),
        .i_vec_scalar_min              (i_vec_scalar_min),
        .i_vec_scalar_max              (i_vec_scalar_max),
        .o_vec_scalar_product          (o_vec_scalar_product),
        .o_vec_scalar_floor_s8         (o_vec_scalar_floor_s8),
        .o_vec_scalar_shift_rounded_s8 (o_vec_scalar_shift_rounded_s8),
        .o_vec_scalar_clamped_s8       (o_vec_scalar_clamped_s8),
        .i_vec_add_en                  (i_run_vector ? i_vec_add_en : fuse_vec_add_en),
        .i_vec_add_valid               (i_run_vector ? i_vec_add_valid : fuse_vec_add_valid),
        .i_vec_add_s16                 (i_run_vector ? i_vec_add_s16 : 1'b0),
        .i_vec_add_value               (vec_add_value_mux),
        .i_vec_add_multiplier          (i_run_vector ? i_vec_add_multiplier : fuse_vec_add_multiplier),
        .i_vec_add_shift               (i_run_vector ? i_vec_add_shift : fuse_vec_add_shift),
        .i_vec_add_offset              (i_run_vector ? i_vec_add_offset : fuse_vec_add_offset),
        .i_vec_add_min                 (i_run_vector ? i_vec_add_min : fuse_vec_add_min),
        .i_vec_add_max                 (i_run_vector ? i_vec_add_max : fuse_vec_add_max),
        .o_vec_add_rounded             (o_vec_add_rounded),
        .o_out_valid                   (rq_out_valid),
        .i_out_ready                   (rq_out_ready),
        .o_out_s8                      (rq_out_s8),
        .o_out_s16                     (rq_out_s16),
        .o_out_mask                    (rq_out_mask),
        .o_out_s16_mode                (rq_out_s16_mode),
        .o_out_row_last                (rq_out_row_last),
        .o_out_is_dw                   (rq_out_is_dw),
        .o_out_dw_tag                  (rq_out_dw_tag),
        .o_out_half_lanes              (rq_out_half_lanes)
    );
    assign o_vec_add_s8  = rq_out_s8;
    assign o_vec_add_s16 = rq_out_s16;

    // 3. 0-BRAM 1-beat 打包与直连握手
    requant_to_oa_packer #(
        .p_bus_width     (p_bus_width),
        .p_compute_lanes (p_eff_compute_lanes)
    ) u_requant_to_oa_packer (
        .clk           (clk),
        .rst_n         (rst_n),
        .i_clear       (requant_init_cfg),
        .i_in_valid    (rq_out_valid),
        .o_in_ready    (rq_out_ready),
        .i_in_s8       (rq_out_s8),
        .i_in_s16      (rq_out_s16),
        .i_in_mask     (rq_out_mask),
        .i_in_s16_mode (rq_out_s16_mode),
        .i_in_row_last (rq_out_row_last),
        .i_in_is_dw      (rq_out_is_dw),
        .i_in_dw_tag     (rq_out_dw_tag),
        .i_in_half_lanes (rq_out_half_lanes),
        .o_out_valid   (pk_out_valid),
        .i_out_ready   (pk_out_ready),
        .o_out_data    (pk_out_data),
        .o_out_mask    (pk_out_mask),
        .o_out_is_dw   (pk_out_is_dw),
        .o_out_dw_tag  (pk_out_dw_tag)
    );

    // 4. 统一 OA 写回控制（GEMM + VCE 2D 写回）
    oa_writer #(
        .VLEN           (p_size),
        .REG_WIDTH      (p_reg_width),
        .BUS_WIDTH      (p_bus_width),
        .COUNT_WIDTH    (p_dim_count_width),
        .ENABLE_IS_MODE (p_enable_is_mode),
        .MAX_IA_REUSE   (p_requant_max_ia_reuse)
    ) u_oa_writer (
        .clk               (clk),
        .rst_n             (rst_n),
        .init_cfg          (i_exec_init_oa),
        .write_oa_req      (o_write_oa_req),
        .write_oa_granted  (i_write_oa_granted),
        .dst_base          (i_exec_dst_base),
        .dst_row_stride_b  (i_dst_row_stride_b),
        .k                 (i_exec_k),
        .m                 (i_exec_m),
        .ia_reuse_num      (i_ia_reuse_num_eff),
        .is_mode           (i_is_mode),
        .output_16bits     (i_run_16x8),
        .output_valid      (fuse_out_valid),
        .output_ready      (fuse_out_ready),
        .output_mask       (fuse_out_mask),
        .output_data       (fuse_out_data),
        .i_vce_mode        (i_run_vector),
        .i_vce_beat_valid  (fuse_out_valid && fuse_out_is_dw),
        .i_vce_addr        (dw_lookup_addr),
        .i_vce_cols        (dw_lookup_count),
        .i_vce_tag         (pk_out_dw_tag),
        .i_vce_flush       (i_vce_flush),
        .o_vce_idle        (o_vce_idle),
        .o_vce_wr_done     (o_dw_quant_rsp_valid),
        .o_vce_wr_tag      (o_dw_quant_rsp_tag),
        .dma_start         (o_oa_dma_start),
        .dma_base_addr     (o_oa_dma_base_addr),
        .dma_row_stride    (o_oa_dma_row_stride),
        .dma_rows_to_write (o_oa_dma_rows_to_write),
        .dma_burst_len_m1  (o_oa_dma_burst_len_m1),
        .dma_src_wdata     (o_oa_dma_src_wdata),
        .dma_src_wmask     (o_oa_dma_src_wmask),
        .dma_src_wvalid    (o_oa_dma_src_wvalid),
        .dma_src_wready    (i_oa_dma_src_wready),
        .dma_busy          (i_oa_dma_busy),
        .dma_done          (i_oa_dma_done),
        .o_fuse_tile_ready    (fuse_tile_ready),
        .o_fuse_tile_offset   (fuse_tile_offset),
        .o_fuse_row_stride    (fuse_row_stride),
        .o_fuse_tile_rows     (fuse_tile_rows),
        .o_fuse_beats_per_row (fuse_beats_per_row),
        .oa_calc_over      (o_oa_calc_over)
    );

    // 3b. Writeback Streaming Residual Fusion (Conv2D + ADD_S8)
    npu_fusion_add #(
        .p_bus_width     (p_bus_width),
        .p_compute_lanes (p_eff_compute_lanes)
    ) u_npu_fusion_add (
        .clk                  (clk),
        .rst_n                (rst_n),
        .i_init_oa            (i_exec_init_oa),
        .i_run_vector         (i_run_vector),
        .i_fuse_add_en        (i_fuse_add_en),
        .i_fuse_rhs_base      (i_fuse_rhs_base),
        .i_fuse_in1_zp        (i_fuse_in1_zp),
        .i_fuse_in2_zp        (i_fuse_in2_zp),
        .i_fuse_out_zp        (i_fuse_out_zp),
        .i_fuse_act_min       (i_fuse_act_min),
        .i_fuse_act_max       (i_fuse_act_max),
        .i_fuse_in1_mult      (i_fuse_in1_mult),
        .i_fuse_in2_mult      (i_fuse_in2_mult),
        .i_fuse_out_mult      (i_fuse_out_mult),
        .i_fuse_s0_shift      (i_fuse_s0_shift),
        .i_fuse_s1_shift      (i_fuse_s1_shift),
        .i_fuse_s2_shift      (i_fuse_s2_shift),
        .i_tile_ready         (fuse_tile_ready),
        .i_tile_offset        (fuse_tile_offset),
        .i_row_stride         (fuse_row_stride),
        .i_tile_rows          (fuse_tile_rows),
        .i_tile_beats_per_row (fuse_beats_per_row),
        .i_tile_fetch_last    (fetch_req && fetch_grant && !fetch_is_dw && fetch_tile_done),
        .i_rq_pipe_busy       (rq_pipe_busy),
        .o_fuse_hold_fetch    (fuse_hold_fetch),
        .i_in_valid           (pk_out_valid),
        .o_in_ready           (pk_out_ready),
        .i_in_data            (pk_out_data),
        .i_in_mask            (pk_out_mask),
        .i_in_is_dw           (pk_out_is_dw),
        .i_in_dw_tag          (pk_out_dw_tag),
        .o_out_valid          (fuse_out_valid),
        .i_out_ready          (fuse_out_ready),
        .o_out_data           (fuse_out_data),
        .o_out_mask           (fuse_out_mask),
        .o_out_is_dw          (fuse_out_is_dw),
        .o_out_dw_tag         (fuse_out_dw_tag),
        .o_dw_rd_req          (o_fuse_dw_rd_req),
        .o_dw_rd_start        (o_fuse_dw_rd_start),
        .i_dw_rd_granted      (i_fuse_dw_rd_granted),
        .o_dw_rd_base_addr    (o_fuse_dw_rd_base_addr),
        .o_dw_rd_row_stride   (o_fuse_dw_rd_row_stride),
        .o_dw_rd_rows_to_read (o_fuse_dw_rd_rows_to_read),
        .o_dw_rd_valid_cols   (o_fuse_dw_rd_valid_cols),
        .o_dw_rd_burst_len_m1 (o_fuse_dw_rd_burst_len_m1),
        .i_dw_rd_done         (i_fuse_dw_rd_done),
        .i_dw_rd_error        (i_fuse_dw_rd_error),
        .i_dw_rd_raw_data     (i_fuse_dw_rd_raw_data),
        .i_dw_rd_raw_valid    (i_fuse_dw_rd_raw_valid),
        .o_vec_add_en         (fuse_vec_add_en),
        .o_vec_add_valid      (fuse_vec_add_valid),
        .o_vec_add_value      (fuse_vec_add_value),
        .o_vec_add_multiplier (fuse_vec_add_multiplier),
        .o_vec_add_shift      (fuse_vec_add_shift),
        .o_vec_add_offset     (fuse_vec_add_offset),
        .o_vec_add_min        (fuse_vec_add_min),
        .o_vec_add_max        (fuse_vec_add_max),
        .i_vec_add_rounded    (o_vec_add_rounded),
        .i_vec_add_s8         (rq_out_s8)
    );

endmodule

`default_nettype wire
