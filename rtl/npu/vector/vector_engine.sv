// -----------------------------------------------------------------------------
// 模块文件: vector_engine.sv
// 功能说明: 16-PE 向量计算引擎核（集成控制、地址、操作数存储与数据通路）
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_dw_issue_control.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 依据深度卷积状态和后级就绪情况，确认操作数发射与快照接收。
module s16_dw_issue_control (
  input wire i_s16_active, i_issue_candidate, i_issue_ready, i_initialized,
  input wire i_execute, i_tap_in_bounds, i_group_last, i_finish,
  input wire i_snapshot_pending, i_snapshot_valid, i_backend_ready, i_accum_error,
  output wire o_issue_fire, o_tap_advance, o_snapshot_fire
);
  assign o_issue_fire=i_issue_candidate && (!i_s16_active || (i_initialized && i_issue_ready));
  assign o_tap_advance=i_execute && (!i_s16_active || i_initialized) &&
      (!i_tap_in_bounds || (o_issue_fire && i_group_last));
  assign o_snapshot_fire=i_finish && !i_snapshot_pending &&
      (!i_s16_active || (i_initialized && i_snapshot_valid && i_backend_ready && !i_accum_error));
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/vector_reduce_alu.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 串行归约在同一周期完成 INT32 加法或极值选择。
module vector_reduce_alu (
  input wire clk, // 保留的时钟接口。
  input wire signed [31:0] i_lhs, // 当前已累计的三十二位有符号归约值。
  input wire signed [31:0] i_rhs, // 本周期加入归约的三十二位有符号操作数。
  input wire i_max, // 选择较大值归约。
  input wire i_min, // 选择较小值归约，同时有效时优先于较大值选择。
  output wire signed [31:0] o_result // 按当前模式求和或选择极值得到的归约结果。
);

  logic signed [31:0] o_result_int;
  logic [31:0] sum_o_sum;
  logic lhs_lt_rhs;

  // 复用单份原生 32 位有符号比较器与原生 32 位加法器，充分映射进位链并节省 LUT。
  assign lhs_lt_rhs = (i_lhs < i_rhs);
  assign sum_o_sum  = $unsigned(i_lhs) + $unsigned(i_rhs);

  // 同时请求极大值与极小值时，极小值操作优先；加法按 INT32 保留低 32 位。
  always_comb begin
    o_result_int = $signed(sum_o_sum);
    if (i_min) begin
      o_result_int = lhs_lt_rhs ? i_lhs : i_rhs;
    end else if (i_max) begin
      o_result_int = lhs_lt_rhs ? i_rhs : i_lhs;
    end
  end

  assign o_result = o_result_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/vector_engine.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 向量引擎顶层：连接任务控制、地址计算、操作数存储、运算单元和结果写回。
// 支持向量归约、逐元素运算、量化加法、深度卷积、池化及 Softmax。
// 各子模块保留独立的接收与返回周期，任务完成前接收全部已发出的存储响应。
module vector_engine #(
  parameter int TILE = 16,
  parameter int BUS_WIDTH = 32,
  parameter int DMA_SIZE = 4*TILE,
  parameter int PE_COUNT = (TILE < 16) ? TILE : 16,
  parameter int ADD_LANES = PE_COUNT,
  parameter int WINDOW_LANES = (PE_COUNT >= 16) ? 16 : (BUS_WIDTH / 8),
  parameter bit SHARED_STORAGE_ENABLE = 1'b0,
  parameter int SHARED_STORAGE_ADDR_WIDTH = 12,
  parameter int MAX_TAPS = 49,
  parameter int POOL_MAX_TAPS = 256,
  parameter bit p_use_external_scalar_requant = 1'b1,
  parameter bit p_defer_bias_add = 1'b0
) (
  input wire clk, // 向量引擎工作时钟
  input wire rst_n, // 低有效异步复位
  input wire start, // 提交新的向量任务
  input wire vector_engine_pkg::vector_engine_cfg_t cfg, // 提交任务的完整运算配置
  output wire ready, // 允许接收新任务
  output wire done_valid, // 任务完成信息有效
  input wire done_ready, // 接收任务完成信息
  output wire [1:0] error, // 任务完成时的错误分类

  output wire dma_cfg_valid, // DMA 配置请求有效
  input wire dma_cfg_ready, // DMA 已准备接收配置
  output wire dma_conv_enable, // 启用卷积窗口读取
  output wire dma_range_enable, // 启用地址范围检查
  output wire conv_im2col_pkg::conv_cfg_t dma_conv_cfg, // 卷积窗口几何和地址配置
  output wire [31:0] dma_range_base [4], // 四个可访问地址区间的起点
  output wire [32:0] dma_range_end [4], // 四个可访问地址区间的扩展末端

  output wire win_req_valid, // 窗口读取请求有效
  input wire win_req_ready, // 窗口读取请求可接收
  output wire [31:0] win_req_p0, // 窗口请求的输出空间起点
  output wire [31:0] win_req_q0, // 窗口请求的归约维起点
  output wire [$clog2(TILE+1)-1:0] win_req_cols, // 窗口请求的有效通道数量
  output wire [1:0] win_req_tag, // 窗口请求使用的输入存储编号
  input wire win_rsp_valid, // 窗口响应数据有效
  output wire win_rsp_ready, // 引擎允许接收窗口响应
  input wire [1:0] win_rsp_tag, // 窗口响应对应的输入存储编号
  input wire [$clog2(TILE)-1:0] win_rsp_col, // 窗口响应的起始列编号
  input wire signed [15:0] win_rsp_data[WINDOW_LANES], // 并行返回的有符号输入元素
  input wire [WINDOW_LANES-1:0] win_rsp_mask, // 各返回通道的数据有效标志
  input wire win_rsp_last, // 当前窗口请求的最后一次响应
  input wire win_rsp_error, // 当前窗口请求发生读取错误
  input wire win_busy, // 窗口读取模块仍有未完成请求

  // DW 请求预留结果缓冲，矩阵量化流水按标签返回全部有效通道。
  output wire quant_req_valid, // 共享量化请求有效
  input wire quant_req_ready, // 共享量化流水允许接收请求
  output wire quant_req_tag, // 共享量化结果存储编号
  output wire signed [31:0] quant_req_accumulator[TILE], // 各通道待量化的累加结果
  output wire signed [31:0] quant_req_multiplier[TILE], // 各通道的量化乘数
  output wire [5:0] quant_req_right[TILE], // 各通道的量化右移位数
  output wire [TILE-1:0] quant_req_mask, // 本次共享量化的有效通道
  output wire signed [31:0] quant_req_offset, // 共享量化的输出零点偏移
  output wire signed [31:0] quant_req_minimum, // 共享量化的激活下限
  output wire signed [31:0] quant_req_maximum, // 共享量化的激活上限
  output wire [31:0] quant_req_address, // 共享量化写回目标字节地址
  output wire [4:0] quant_req_count, // 共享量化有效通道数量
  input wire quant_rsp_valid, // 共享量化返回数据有效
  input wire quant_rsp_tag, // 共享量化返回结果的存储编号

  // 权重地址以 16 字节为单位，部分和地址以 64 字节为单位；读取在下一周期返回。
  output wire o_weight_read_en, // 共享权重存储读取使能
  output wire [SHARED_STORAGE_ADDR_WIDTH-1:0] o_weight_read_addr, // 以十六字节为单位的权重读取地址
  input wire i_weight_read_valid, // 共享权重读取返回有效
  input wire [127:0] i_weight_read_data, // 共享权重读取返回的数据
  output wire o_weight_write_en, // 共享权重存储写入使能
  output wire [SHARED_STORAGE_ADDR_WIDTH-1:0] o_weight_write_addr, // 以十六字节为单位的权重写入地址
  output wire [127:0] o_weight_write_data, // 共享权重存储写入数据
  output wire [15:0] o_weight_write_mask, // 共享权重写入的逐字节有效掩码
  output wire o_ps_read_en, // 共享累加存储读取使能
  input wire i_ps_read_valid, // 共享累加读取返回有效
  input wire [511:0] i_ps_read_data, // 共享累加读取返回的数据
  output wire o_ps_write_en, // 共享累加存储写入使能
  output wire [511:0] o_ps_write_data, // 共享累加存储写入数据
  input wire i_storage_error, // 共享存储访问错误

  output wire rd_req, // 申请 DMA 读取通道
  output wire rd_start, // 启动已授权的 DMA 读取
  input wire rd_granted, // DMA 读取通道已授权
  output wire [31:0] rd_base_addr, // 线性读取的字节起始地址
  output wire [31:0] rd_row_stride, // 相邻读取行的字节地址步长
  output wire [31:0] rd_rows_to_read, // 本次读取的行数
  output wire [31:0] rd_valid_cols, // 每行需要保留的有效列数
  output wire [7:0] rd_burst_len_m1, // 读取突发长度减一
  output wire rd_use_16bits, // 输入元素采用十六位格式
  input wire rd_busy, // DMA 读取仍在进行
  input wire rd_done, // DMA 读取事务完成
  input wire rd_error, // DMA 读取事务发生错误
  input wire signed [15:0] rd_data [BUS_WIDTH/8], // DMA 返回的并行有符号元素
  input wire rd_valid [BUS_WIDTH/8], // 各 DMA 返回元素的有效标志
  input wire [$clog2(DMA_SIZE)-1:0] rd_col_base, // DMA 返回数据的起始列位置
  input wire [BUS_WIDTH-1:0] rd_raw_data, // DMA 返回的原始总线数据
  input wire rd_raw_valid, // DMA 原始总线数据有效

  output wire wr_req, // 申请 DMA 写入通道
  output wire wr_start, // 启动已授权的 DMA 写入
  input wire wr_granted, // DMA 写入通道已授权
  output wire [31:0] wr_base_addr, // 结果写入的字节起始地址
  output wire [31:0] wr_rows_to_write, // 本次结果写入的行数
  output wire [7:0] wr_burst_len_m1, // 结果写入突发长度减一
  output wire [BUS_WIDTH-1:0] src_wdata, // 交给 DMA 的结果总线数据
  output wire [BUS_WIDTH/8-1:0] src_wmask, // 结果总线的逐字节写入掩码
  output wire src_wvalid, // 结果总线数据有效
  input wire src_wready, // DMA 允许接收结果数据
  input wire wr_busy, // DMA 写入仍在进行
  input wire wr_done, // DMA 写入事务完成
  input wire wr_error, // DMA 写入事务发生错误
  input wire [1023:0] i_s16_bias, // S16 深度卷积十六通道六十四位偏置输入
  input wire i_s16_bias_ready, // S16 偏置缓存数据已就绪
  input wire i_s16_snapshot_ready, // S16 后端可接收深度卷积累加快照
  input wire i_s16_snapshot_retired, // S16 后端已退役当前深度卷积快照
  input wire i_s16_backend_busy, // S16 深度卷积写回后端仍在处理
  input wire [4:0] i_s16_param_index, // S16 后端查询的通道量化参数索引
  output wire o_s16_snapshot_valid, // S16 深度卷积累加快照输出有效
  output wire [1023:0] o_s16_snapshot_data, // S16 深度卷积十六通道六十四位累加快照数据
  output wire [4:0] o_s16_snapshot_count, // S16 深度卷积快照有效通道数
  output wire [31:0] o_s16_snapshot_address, // S16 深度卷积快照写回起始字节地址
  output wire o_s16_accum_error, // S16 深度卷积累加器溢出错误标志
  output wire o_s16_range_event, // S16 深度卷积溢出或量化参数越界事件
  output wire o_s16_failed, // S16 任务进入错误失败状态标志
  output wire o_s16_pool_fault, // S16 空间池化路径故障标志
  output wire signed [31:0] o_s16_param_multiplier, // S16 后端查询通道的三十二位量化乘数
  output wire signed [6:0] o_s16_param_shift, // S16 后端查询通道的有符号移位参数
  output wire signed [15:0] o_s16_activation_min, // S16 路径十六位激活下限
  output wire signed [15:0] o_s16_activation_max, // S16 路径十六位激活上限
  output wire o_s16_bias_load_start, // S16 偏置 DMA 读取启动脉冲
  output wire o_s16_bias_load_valid, // S16 偏置 DMA 原始返回数据有效
  output wire o_s16_bias_load_done, // S16 偏置 DMA 读取完成脉冲
  output wire o_s16_bias_load_error, // S16 偏置 DMA 读取错误标志
  input wire i_s16_pool_start_ready, // S16 池化写回后端可接收新像素启动
  input wire i_s16_pool_data_ready, // S16 池化写回后端可接收输出数据
  input wire i_s16_pool_write_done, // S16 池化写回事务完成标志
  input wire i_s16_pool_write_error, // S16 池化写回事务错误标志
  input wire i_s16_pool_write_busy, // S16 池化写回后端仍在处理
  output wire o_s16_pool_start, // S16 池化输出像素写回启动脉冲
  output wire [31:0] o_s16_pool_address, // S16 池化当前像素写回起始字节地址
  output wire [4:0] o_s16_pool_count, // S16 池化当前像素有效通道数
  output wire o_s16_pool_valid, // S16 池化十六位结果数据有效
  output wire [4:0] o_s16_pool_channel, // S16 池化当前输出通道编号
  output wire signed [15:0] o_s16_pool_data, // S16 池化当前通道十六位有符号结果
  output wire o_s16_pool_cancel, // S16 池化写回后端取消脉冲
  // LCV-QZO / ORCA-QZO Phase 1 (EMA + CLZ24) & Phase 2 (Weight Update + SR) 复用接口
  input wire [1:0] i_zo_vpu_mode,
  input wire i_zo_seed_load,
  input wire i_zo_rwh_en,
  input wire i_zo_sr_en,
  input wire i_zo_ema_nodecay,
  input wire i_zo_cls_en,
  input wire [3:0] i_zo_target_cls,
  input wire [3:0] i_zo_num_classes,
  input wire [5:0] i_zo_h_idx,
  input wire signed [7:0] i_zo_diff_i8,
  input wire signed [15:0] i_zo_neg_lr_q8,
  input wire [TILE-1:0] i_zo_lfsr_z,
  input wire [7:0] i_zo_sr_rand8,
  output wire o_zo_lfsr_step,
  output wire [4:0] o_zo_clz_k,
  output wire [31:0] o_zo_l1_abs_acc,
  // 共享 vec_requant lane 0 标量旁路接口（p_use_external_scalar_requant=1 时复用）
  output wire o_scalar_req_en,
  output wire o_scalar_req_shift_only,
  output wire signed [31:0]      o_scalar_req_value,
  output wire signed [31:0]      o_scalar_req_multiplier,
  output wire [5:0]              o_scalar_req_shift,
  output wire o_scalar_req_sr_en,
  output wire [7:0]              o_scalar_req_sr_rand8,
  output wire signed [31:0]      o_scalar_req_offset,
  output wire signed [31:0]      o_scalar_req_min,
  output wire signed [31:0]      o_scalar_req_max,
  input wire signed [63:0] i_scalar_rsp_product,
  input wire signed [7:0]  i_scalar_rsp_floor_s8,
  input wire signed [7:0]  i_scalar_rsp_shift_rounded_s8,
  input wire signed [7:0]  i_scalar_rsp_clamped_s8,
  // 共享 vec_requant 8 通道并行 ADD_S8 / ADD_S16 接口
  output wire o_vec_add_en,
  output wire o_vec_add_valid,
  output wire o_vec_add_s16,
  output wire signed [31:0] o_vec_add_value [ADD_LANES],
  output wire signed [31:0] o_vec_add_multiplier,
  output wire [5:0]         o_vec_add_shift,
  output wire signed [31:0] o_vec_add_offset,
  output wire signed [31:0] o_vec_add_min,
  output wire signed [31:0] o_vec_add_max,
  input wire signed [31:0]  i_vec_add_rounded [ADD_LANES],
  input wire signed [7:0]   i_vec_add_s8      [ADD_LANES],
  input wire signed [15:0]  i_vec_add_s16     [ADD_LANES]
);
  import vector_engine_pkg::*;
  import vector_engine_control_pkg::*;
  localparam int BUS_BYTES=BUS_WIDTH/8;
  localparam int BUS_SHIFT=$clog2(BUS_BYTES);
  localparam int ACTIVE_COUNT_W = $clog2(TILE + 1);
  localparam int TAP_LIMIT = MAX_TAPS > POOL_MAX_TAPS ? MAX_TAPS : POOL_MAX_TAPS;
  localparam int TAP_COUNT_W = $clog2(TAP_LIMIT + 1);
  localparam int TILE_INDEX_W = $clog2(TILE + PE_COUNT + 1);
  localparam int INPUT_INDEX_W = $clog2(DMA_SIZE);
  localparam bit p_input_bank_storage = TILE==16 && PE_COUNT==8 && DMA_SIZE==64 &&
      BUS_WIDTH==64 && WINDOW_LANES==8;
  localparam int POOL_GROUP_COUNT=(TILE+PE_COUNT-1)/PE_COUNT;
  localparam int AVG_SCALE_BITS = 8+$clog2(POOL_MAX_TAPS+1);
  localparam int ADD_INDEX_WIDTH=$clog2(TILE)>0 ? $clog2(TILE) : 1;
  localparam int POOL_SUM_WIDTH=8+$clog2(POOL_MAX_TAPS);
  logic s16_dw_active;
  logic s16_pool_active,s16_pool_allow,s16_pool_fault,s16_pool_done,s16_pool_backend_busy;
  logic s16_init_pending,s16_initialized,s16_initialize;

  logic read_done_q;
  logic read_error_q;
  logic write_response_done_q;
  logic write_response_error_q;
  state_t state;
  logic state_failed;
  logic state_compute_commit;
  logic state_pool_store;
  logic state_dw_execute;
  logic state_weight_read_phase;
  logic state_weight_zero_address;
  logic state_output_init;
  logic state_vector_init;
  logic state_dw_finish;
  logic window_fetch_phase;
  logic state_soft_lut_read;
  logic state_pool_read;
  load_t load_kind;
  logic [5:0] load_read_select;
  vector_engine_cfg_t c;
  logic spatial;
  logic depthwise;
  logic binary_vector;
  logic add_s8;
  logic softmax_s8;
  logic byte_output;
  logic avg_pool;
  logic max_pool;
  logic min_pool;
  logic vector_max;
  logic vector_min;
  logic vector_hadamard;
  logic zo_ema, zo_upd;
  logic signed [15:0] add_input_saved16;
  logic [TILE-1:0] zo_z_tile_q;
  logic [31:0] zo_l1_abs_acc_q;
  logic signed [15:0] zo_m_cur, zo_m_new;
  logic signed [16:0] zo_m_decay, zo_m_delta, zo_m_sum;
  logic [15:0] zo_m_abs;
  logic zo_ema_write_en;
  logic [TILE_INDEX_W-1:0] zo_ema_write_index;
  logic signed [15:0] zo_ema_write_data;
  logic [31:0] channels;
  logic [31:0] position;
  logic position_is_last;
  logic [15:0] channel_base;
  logic [ACTIVE_COUNT_W-1:0] active;
  logic [TILE-1:0] active_lane_mask;
  logic [TAP_COUNT_W-1:0] taps;
  logic [15:0] ox;
  logic [15:0] oy;
  logic [15:0] fetch_ox_next;
  logic [15:0] ox_next;
  logic [15:0] oy_next;
  logic [TAP_COUNT_W-1:0] kx;
  logic [TAP_COUNT_W-1:0] kernel_last_column;
  logic [TAP_COUNT_W-1:0] tap;
  logic [TAP_COUNT_W-1:0] load_tap;
  logic [TAP_COUNT_W-1:0] valid_taps;
  logic [31:0] vector_offset;
  logic [31:0] channel_remaining;
  logic [15:0] channel_next;
  logic channel_has_more;
  logic [ACTIVE_COUNT_W-1:0] vector_next_active;
  logic vector_has_more;
  logic [TILE_INDEX_W-1:0] compute_index;
  logic [TILE_INDEX_W-1:0] quant_index;
  logic [TILE_INDEX_W-1:0] reduce_index;
  logic [POOL_GROUP_COUNT-1:0] compute_pool_group;
  logic compute_group_last_q;
  logic pool_pixel_has_more_q;
  logic [31:0] fetch_tap_offset;
  logic [31:0] position_offset;
  logic [31:0] pool_byte_offset;
  logic [31:0] fetch_position_next;
  logic [31:0] fetch_tap_offset_next;
  logic [31:0] position_offset_next;
  logic [31:0] pool_byte_offset_next;
  logic [31:0] vector_offset_next;
  logic signed [15:0] input_buf [DMA_SIZE];
  logic signed [15:0] rhs_buf [TILE];
  logic [7:0] input_softmax_data;
  logic [7:0] add_input_saved;
  logic weight_row_last_fire;
  logic parameter_row_last_fire;
  logic parameter_three_rows;
  logic parameter_two_rows;
  logic weight_data_ready;
  logic shared_weight_write_pending;
  logic [TAP_COUNT_W-1:0] weight_tap_nxt;
  logic [TAP_COUNT_W-1:0] weight_tap_after_next;
  logic [TAP_COUNT_W-1:0] weight_prefetch_q;
  logic tap_last_wide;
  logic tap_last_modulo;
  logic tap_last_config;
  logic tap_last_zero;
  logic tap_last_increment;
  logic signed [31:0] acc_buf [TILE];
  logic [TILE-1:0] result_write_enable;
  logic [7:0] result_write_data [TILE];
  logic [2:0] pe_op;
  logic pe_operand_en;
  logic signed [15:0] pe_a [PE_COUNT];
  logic signed [15:0] pe_b [PE_COUNT];
  logic signed [31:0] pe_acc [PE_COUNT];
  logic signed [31:0] pe_result [PE_COUNT];
  logic [4:0] add_vec_step;
  logic signed [31:0] add_operand;
  logic add_vec_acc_we;
  logic [TILE_INDEX_W-1:0] add_vec_wb_base;
  logic signed [31:0] add_vec_acc_wdata [ADD_LANES];
  logic signed [31:0] reduce_acc;
  logic signed [31:0] reduce_next;
  logic signed [17:0] input_y;
  logic signed [17:0] input_x;
  logic signed [17:0] input_origin_x;
  logic signed [17:0] input_origin_y;
  logic param_bad;
  logic dw_in_bounds;
  logic [15:0] output_last_column;
  logic [32:0] checked_range_end [4];
  logic global_pool;
  wire [31:0] checked_kernel_count;
  wire [31:0] checked_position_count;
  wire [63:0] kernel_count;
  wire [63:0] position_count;
  logic config_check_ready;
  logic config_check_done;
  logic config_check_error;
  logic [7:0] serial_clamped_q;
  logic dw_issue_fire;
  logic dw_commit_vld;
  logic dw_group_last;
  logic dw_tap_advance;
  logic [TILE_INDEX_W-1:0] dw_commit_index;
  logic dw_snapshot_fire;
  logic dw_fold_fire;
  logic dw_finish_pending_q;
  logic [31:0] dw_finish_addr_q;
  logic [TAP_COUNT_W-1:0] dw_finish_taps_q;
  logic signed [31:0] dw_snapshot_pool_mult_q;
  logic [5:0] dw_snapshot_pool_shift_q;
  logic signed [31:0] dw_param_multiplier [TILE];
  logic [5:0] dw_param_right [TILE];
  logic dw_fold_stall;
  logic dw_snapshot_vld;
  logic signed [31:0] dw_snapshot_value [TILE];
  logic dw_quant_start;
  logic dw_quant_last_issue;
  logic dw_snapshot_data_ready;
  logic [31:0] dw_snapshot_address;
  logic dw_quant_next_slot;
  logic [1:0] dw_result_reserved;
  logic dw_quant_complete;
  logic dw_group_pending;
  logic dw_work_pending;
  logic dw_shared_fire;
  logic [1:0] dw_shared_inflight;
  logic writeback_request_valid;
  logic writeback_request_last;
  logic [31:0] writeback_request_address;
  logic [$clog2(4*TILE+1)-1:0] writeback_request_bytes;
  logic [31:0] write_origin;
  logic [31:0] write_total;
  wire writeback_ready;
  wire writeback_busy_raw;
  wire writeback_done;
  wire writeback_error;
  logic writeback_sink_ready;
  logic writeback_metadata_valid;
  logic writeback_metadata_last;
  logic writeback_metadata_capture;
  logic writeback_sink_fire;
  logic writeback_accept_pending;
  logic [31:0] writeback_metadata_address;
  logic [$clog2(4*TILE+1)-1:0] writeback_metadata_bytes;
  logic writeback_busy;
  wire [32*TILE-1:0] writeback_words;
  logic avg_negative;
  logic avg_power_two;
  logic avg_done;
  logic [5:0] avg_shift;
  logic [AVG_SCALE_BITS:0] avg_reciprocal_data;
  logic [AVG_SCALE_BITS-1:0] avg_numerator_q;
  logic [7:0] avg_estimate_q;
  logic [7:0] avg_quotient_q;
  logic [7:0] avg_magnitude_q;
  logic signed [8:0] avg_signed_q;
  logic [AVG_SCALE_BITS:0] avg_check_q;
  logic signed [AVG_SCALE_BITS+1:0] avg_residual_q;
  logic [TAP_COUNT_W-1:0] avg_remainder_q;
  logic [TAP_COUNT_W:0] avg_twice_remainder;
  logic [3:0] avg_phase;
  logic [31:0] avg_input_magnitude;
  logic avg_overestimate;
  logic input_range_mode;
  logic [1:0] read_bank;
  logic [1:0] wf_bank;
  logic [1:0] input_bank_mask;
  logic [3:0] input_ready;
  logic [3:0] input_reserved;
  logic input_drain_ready;
  logic [INPUT_INDEX_W-1:0] input_read_base;
  logic [INPUT_INDEX_W-1:0] input_response_base;
  logic [4:0] window_received;
  logic [4:0] window_count_o_sum;
  logic window_response_fire;
  logic window_request_fire;
  logic window_fetch_advance;
  logic window_response_fault;
  logic window_write_pending;
  logic [31:0] fetch_position;
  logic fetch_position_valid;
  logic [15:0] fetch_ox;
  logic signed [17:0] fetch_x;
  logic signed [17:0] fetch_y;
  logic signed [17:0] fetch_origin_x;
  logic signed [17:0] fetch_origin_y;
  logic [17:0] coordinate_step_o_value [8];
  logic [1:0] fetch_step_sel;
  logic next_window_valid_q;
  logic signed [17:0] next_window_x;
  logic signed [17:0] next_window_y;
  wire kernel_column_end;
  logic [15:0] padding_x_negative;
  logic [15:0] padding_y_negative;
  logic soft_ready;
  logic soft_done;
  logic soft_exp_we;
  logic soft_out_we;
  logic [1:0] soft_error;
  logic [$clog2(TILE)-1:0] soft_input_index;
  logic [$clog2(TILE)-1:0] soft_exp_index;
  logic [$clog2(TILE)-1:0] soft_out_index;
  logic soft_lut_req_valid;
  logic soft_lut_req_ready;
  logic soft_lut_rsp_valid;
  logic [7:0] soft_lut_index;
  logic [7:0] soft_lut_index_q;
  logic [31:0] soft_lut_data;
  logic signed [31:0] soft_mul_a;
  logic signed [31:0] soft_mul_b;
  logic signed [7:0] soft_out_data;
  logic soft_exp_write_valid;
  logic soft_out_write_valid;
  logic [$clog2(TILE)-1:0] soft_exp_write_index;
  logic [$clog2(TILE)-1:0] soft_out_write_index;
  logic signed [31:0] multiplier_a;
  logic signed [31:0] multiplier_b;
  logic signed [63:0] multiplier_product;
  logic [TAP_COUNT_W-1:0] pool_taps_remaining;
  logic [INPUT_INDEX_W:0] pool_pixels;
  logic [INPUT_INDEX_W:0] pool_received;
  logic [INPUT_INDEX_W:0] pool_pixel;
  logic [INPUT_INDEX_W:0] pool_elements;
  logic [INPUT_INDEX_W:0] pool_next_elements;
  logic [INPUT_INDEX_W:0] pool_next_pixels;
  logic [INPUT_INDEX_W:0] pool_input_index;
  logic [INPUT_INDEX_W:0] pool_row_remaining;
  wire pool_response_fire;
  logic [BUS_SHIFT:0] pool_beat_count;
  logic pool_read_complete_saved;
  logic [31:0] position_next;
  logic [31:0] write_origin_next;
  logic [31:0] s16_write_address;
  wire signed [15:0] input_lane [PE_COUNT];
  wire signed [15:0] rhs_lane [PE_COUNT];
  wire signed [7:0] weight_lane [PE_COUNT];
  wire signed [31:0] accum_lane [PE_COUNT];
  logic [TILE_INDEX_W-1:0] serial_acc_read_index;
  logic signed [31:0] serial_acc_read_data;
  logic signed [31:0] softmax_i_exp_rdata;
  logic signed [31:0] reduce_alu_i_lhs;
  logic signed [31:0] reduce_alu_i_rhs;
  logic signed [31:0] reduce_rhs_q;
  logic reduce_alu_i_max;
  logic reduce_alu_i_min;
  wire signed [POOL_SUM_WIDTH-1:0] avg_pool_sum;
  logic signed [POOL_SUM_WIDTH-1:0] avg_sum_q;
  logic [POOL_SUM_WIDTH-1:0] avg_negated_sum;
  logic signed [AVG_SCALE_BITS+1:0] avg_residual_next;
  wire [POOL_SUM_WIDTH-1:0] avg_unsigned_magnitude;
  logic signed [31:0] params_o_multiplier;
  logic [5:0] params_o_right_shift;
  wire [5:0] rounding_amount;
  wire signed [7:0]  avg_clamped_s8;
  logic result_background_write;
  logic [TILE_INDEX_W-1:0] result_background_index;
  logic result_serial_write;
  logic [TILE_INDEX_W-1:0] result_serial_index;
  logic [7:0] result_serial_data;
  logic [7:0] result_common_data;
  logic result_byte_pending;
  logic [TILE_INDEX_W-1:0] result_byte_index;
  logic [7:0] result_byte_data;
  logic [7:0] pool_lane_value [PE_COUNT];
  logic signed [31:0] activation_cfg_output_offset;
  logic [1:0][31:0] activation_cfg_bounds;

  assign s16_dw_active = depthwise && c.vector_s16 && TILE==16 && PE_COUNT==8;
  assign s16_initialize=s16_dw_active && (state_output_init || s16_init_pending) && i_s16_bias_ready;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin s16_init_pending<=0;s16_initialized<=0;end
    else if (state==CHECK || state==TILE_INIT || state_failed) begin s16_init_pending<=0;s16_initialized<=0;end
    else if (s16_dw_active && state_output_init) begin
      s16_init_pending<=!i_s16_bias_ready;s16_initialized<=i_s16_bias_ready;
    end else if (s16_initialize) begin s16_init_pending<=0;s16_initialized<=1;end
  end
  assign o_s16_bias_load_start=s16_dw_active && state==LOAD_REQ && load_kind==LD_BIAS && rd_granted;
  assign o_s16_bias_load_valid=s16_dw_active && state==LOAD_WAIT && load_kind==LD_BIAS && rd_raw_valid;
  assign o_s16_bias_load_done=s16_dw_active && state==LOAD_WAIT && load_kind==LD_BIAS && rd_done;
  assign o_s16_bias_load_error=rd_error;
  assign o_s16_range_event = o_s16_accum_error || (s16_dw_active && param_bad);
  assign o_s16_failed = state_failed;
  assign o_s16_pool_fault = s16_pool_active && s16_pool_fault;

  vector_engine_control #(
    .p_tile(TILE),
    .p_bus_width(BUS_WIDTH),
    .p_dma_size(DMA_SIZE),
    .p_pe_count(PE_COUNT),
    .p_add_lanes(ADD_LANES),
    .p_window_lanes(WINDOW_LANES),
    .p_shared_storage_enable(SHARED_STORAGE_ENABLE),
    .p_shared_storage_addr_width(SHARED_STORAGE_ADDR_WIDTH),
    .p_max_taps(MAX_TAPS),
    .p_pool_max_taps(POOL_MAX_TAPS)
  ) u_control (
    .clk(clk),
    .rst_n(rst_n),
    .i_start(start),
    .i_cfg(cfg),
    .i_zo_vpu_mode(i_zo_vpu_mode),
    .o_zo_ema(zo_ema),
    .o_zo_upd(zo_upd),
    .o_fetch_step_sel(fetch_step_sel),
    .i_s16_pool_active(s16_pool_active),.i_s16_pool_allow(s16_pool_allow),
    .i_s16_pool_fault(s16_pool_fault),.i_s16_pool_done(s16_pool_done),.i_s16_pool_backend_busy(s16_pool_backend_busy),
    .o_ready(ready),
    .o_done_valid(done_valid),
    .i_done_ready(done_ready),
    .o_error(error),
    .o_dma_cfg_valid(dma_cfg_valid),
    .i_dma_cfg_ready(dma_cfg_ready),
    .i_win_rsp_last(win_rsp_last),
    .i_win_busy(win_busy),
    .i_storage_error(i_storage_error),
    .o_rd_req(rd_req),
    .i_rd_granted(rd_granted),
    .i_rd_done(rd_done),
    .i_rd_error(rd_error),
    .i_rd_raw_data(rd_raw_data),
    .i_rd_raw_valid(rd_raw_valid),
    .i_wr_done(wr_done),
    .i_wr_error(wr_error),
    .o_read_done_q(read_done_q),
    .o_read_error_q(read_error_q),
    .o_write_response_done_q(write_response_done_q),
    .o_write_response_error_q(write_response_error_q),
    .o_state(state),
    .o_state_failed(state_failed),
    .o_state_compute_commit(state_compute_commit),
    .o_state_pool_store(state_pool_store),
    .o_state_dw_execute(state_dw_execute),
    .o_state_weight_read_phase(state_weight_read_phase),
    .o_state_weight_zero_address(state_weight_zero_address),
    .o_state_output_init(state_output_init),
    .o_state_vector_init(state_vector_init),
    .o_state_dw_finish(state_dw_finish),
    .o_dw_fold_fire(dw_fold_fire),
    .o_window_fetch_phase(window_fetch_phase),
    .o_state_soft_lut_read(state_soft_lut_read),
    .o_state_pool_read(state_pool_read),
    .o_load_kind(load_kind),
    .o_load_read_select(load_read_select),
    .o_c(c),
    .o_spatial(spatial),
    .o_depthwise(depthwise),
    .o_binary_vector(binary_vector),
    .o_add_s8(add_s8),
    .o_softmax_s8(softmax_s8),
    .o_byte_output(byte_output),
    .o_avg_pool(avg_pool),
    .o_max_pool(max_pool),
    .o_min_pool(min_pool),
    .o_vector_max(vector_max),
    .o_vector_min(vector_min),
    .o_vector_hadamard(vector_hadamard),
    .i_channels(channels),
    .o_position(position),
    .o_position_is_last(position_is_last),
    .o_channel_base(channel_base),
    .o_active(active),
    .o_active_lane_mask(active_lane_mask),
    .o_taps(taps),
    .o_ox(ox),
    .o_oy(oy),
    .i_fetch_ox_next(fetch_ox_next),
    .i_ox_next(ox_next),
    .i_oy_next(oy_next),
    .o_kx(kx),
    .o_kernel_last_column(kernel_last_column),
    .o_tap(tap),
    .o_load_tap(load_tap),
    .o_valid_taps(valid_taps),
    .o_vector_offset(vector_offset),
    .i_channel_remaining(channel_remaining),
    .i_channel_next(channel_next),
    .i_channel_has_more(channel_has_more),
    .i_vector_next_active(vector_next_active),
    .i_vector_has_more(vector_has_more),
    .o_compute_index(compute_index),
    .o_quant_index(quant_index),
    .o_reduce_index(reduce_index),
    .o_compute_pool_group(compute_pool_group),
    .i_compute_group_last_q(compute_group_last_q),
    .i_pool_pixel_has_more_q(pool_pixel_has_more_q),
    .o_fetch_tap_offset(fetch_tap_offset),
    .o_position_offset(position_offset),
    .o_pool_byte_offset(pool_byte_offset),
    .i_fetch_position_next(fetch_position_next),
    .i_fetch_tap_offset_next(fetch_tap_offset_next),
    .i_position_offset_next(position_offset_next),
    .i_pool_byte_offset_next(pool_byte_offset_next),
    .i_vector_offset_next(vector_offset_next),
    .i_weight_row_last_fire(weight_row_last_fire),
    .i_parameter_row_last_fire(parameter_row_last_fire),
    .i_parameter_three_rows(parameter_three_rows),
    .i_parameter_two_rows(parameter_two_rows),
    .i_weight_tap_nxt(weight_tap_nxt),
    .i_weight_tap_after_next(weight_tap_after_next),
    .o_weight_prefetch_q(weight_prefetch_q),
    .i_tap_last_wide(tap_last_wide),
    .o_tap_last_modulo(tap_last_modulo),
    .i_tap_last_config(tap_last_config),
    .i_tap_last_zero(tap_last_zero),
    .i_tap_last_increment(tap_last_increment),
    .o_pe_op(pe_op),
    .o_add_vec_step(add_vec_step),
    .o_reduce_acc(reduce_acc),
    .i_reduce_next(reduce_next),
    .o_input_y(input_y),
    .o_input_x(input_x),
    .o_input_origin_x(input_origin_x),
    .o_input_origin_y(input_origin_y),
    .i_param_bad(param_bad),
    .i_dw_in_bounds(dw_in_bounds),
    .i_output_last_column(output_last_column),
    .i_global_pool(global_pool),
    .i_kernel_count(kernel_count),
    .i_position_count(position_count),
    .i_config_check_ready(config_check_ready),
    .i_config_check_done(config_check_done),
    .i_config_check_error(config_check_error),
    .i_dw_issue_fire(dw_issue_fire),
    .i_dw_group_last(dw_group_last),
    .i_dw_tap_advance(dw_tap_advance),
    .i_dw_snapshot_fire(dw_snapshot_fire),
    .i_dw_group_pending(dw_group_pending),
    .i_dw_work_pending(dw_work_pending),
    .o_write_origin(write_origin),
    .o_write_total(write_total),
    .i_writeback_ready(writeback_ready),
    .i_writeback_done(writeback_done),
    .i_writeback_error(writeback_error),
    .i_writeback_busy(writeback_busy),
    .o_avg_negative(avg_negative),
    .i_avg_power_two(avg_power_two),
    .i_avg_done(avg_done),
    .o_input_range_mode(input_range_mode),
    .o_read_bank(read_bank),
    .o_wf_bank(wf_bank),
    .i_input_bank_mask(input_bank_mask),
    .i_input_ready(input_ready),
    .i_input_reserved(input_reserved),
    .i_input_drain_ready(input_drain_ready && (!s16_dw_active || !i_s16_backend_busy)),
    .o_window_received(window_received),
    .i_window_count_o_sum(window_count_o_sum),
    .i_window_response_fire(window_response_fire),
    .i_window_request_fire(window_request_fire),
    .i_window_fetch_advance(window_fetch_advance),
    .i_window_response_fault(window_response_fault),
    .o_fetch_position(fetch_position),
    .o_fetch_position_valid(fetch_position_valid),
    .o_fetch_ox(fetch_ox),
    .o_fetch_x(fetch_x),
    .o_fetch_y(fetch_y),
    .o_fetch_origin_x(fetch_origin_x),
    .o_fetch_origin_y(fetch_origin_y),
    .i_coordinate_step_o_value(coordinate_step_o_value),
    .i_next_window_valid_q(next_window_valid_q),
    .i_next_window_x(next_window_x),
    .i_next_window_y(next_window_y),
    .i_kernel_column_end(kernel_column_end),
    .i_padding_x_negative(padding_x_negative),
    .i_padding_y_negative(padding_y_negative),
    .i_soft_ready(soft_ready),
    .i_soft_done(soft_done),
    .i_soft_error(soft_error),
    .i_soft_lut_req_valid(soft_lut_req_valid),
    .i_soft_lut_index(soft_lut_index),
    .o_soft_lut_index_q(soft_lut_index_q),
    .o_soft_lut_data(soft_lut_data),
    .o_pool_taps_remaining(pool_taps_remaining),
    .o_pool_pixels(pool_pixels),
    .o_pool_received(pool_received),
    .o_pool_pixel(pool_pixel),
    .o_pool_elements(pool_elements),
    .i_pool_next_elements(pool_next_elements),
    .i_pool_next_pixels(pool_next_pixels),
    .o_pool_input_index(pool_input_index),
    .o_pool_row_remaining(pool_row_remaining),
    .i_pool_response_fire(pool_response_fire),
    .i_pool_beat_count(pool_beat_count),
    .i_pool_read_complete_saved(pool_read_complete_saved),
    .i_position_next(position_next),
    .i_write_origin_next(write_origin_next),
    .i_serial_acc_read_data(serial_acc_read_data)
  );
  vector_engine_address #(
    .p_registered_read_phase(1'b1),
    .p_tile(TILE),
    .p_bus_width(BUS_WIDTH),
    .p_dma_size(DMA_SIZE),
    .p_pe_count(PE_COUNT),
    .p_window_lanes(WINDOW_LANES),
    .p_shared_storage_enable(SHARED_STORAGE_ENABLE),
    .p_shared_storage_addr_width(SHARED_STORAGE_ADDR_WIDTH),
    .p_max_taps(MAX_TAPS),
    .p_pool_max_taps(POOL_MAX_TAPS)
  ) u_address (
    .clk(clk),
    .rst_n(rst_n),
    .i_start(start),
    .i_cfg(cfg),
    .i_zo_ema(zo_ema),
    .i_zo_upd(zo_upd),
    .i_dma_cfg_ready(dma_cfg_ready),
    .o_dma_conv_enable(dma_conv_enable),
    .o_dma_range_enable(dma_range_enable),
    .o_dma_conv_cfg(dma_conv_cfg),
    .o_dma_range_base(dma_range_base),
    .o_dma_range_end(dma_range_end),
    .o_win_req_valid(win_req_valid),
    .i_win_req_ready(win_req_ready),
    .o_win_req_p0(win_req_p0),
    .o_win_req_q0(win_req_q0),
    .o_win_req_cols(win_req_cols),
    .o_win_req_tag(win_req_tag),
    .i_win_rsp_valid(win_rsp_valid),
    .o_win_rsp_ready(win_rsp_ready),
    .i_win_rsp_tag(win_rsp_tag),
    .i_win_rsp_mask(win_rsp_mask),
    .i_win_rsp_last(win_rsp_last),
    .i_win_rsp_error(win_rsp_error),
    .i_win_busy(win_busy),
    .i_weight_read_valid(i_weight_read_valid),
    .i_ps_read_valid(i_ps_read_valid),
    .i_rd_req(rd_req),
    .o_rd_start(rd_start),
    .i_rd_granted(rd_granted),
    .o_rd_base_addr(rd_base_addr),
    .o_rd_row_stride(rd_row_stride),
    .o_rd_rows_to_read(rd_rows_to_read),
    .o_rd_valid_cols(rd_valid_cols),
    .o_rd_burst_len_m1(rd_burst_len_m1),
    .o_rd_use_16bits(rd_use_16bits),
    .i_rd_busy(rd_busy),
    .i_rd_done(rd_done),
    .i_rd_valid(rd_valid),
    .i_rd_col_base(rd_col_base),
    .i_rd_raw_data(rd_raw_data),
    .i_rd_raw_valid(rd_raw_valid),
    .i_wr_busy(wr_busy),
    .i_read_done_q(read_done_q),
    .i_state(state),
    .i_state_failed(state_failed),
    .i_state_compute_commit(state_compute_commit),
    .i_state_dw_execute(state_dw_execute),
    .i_state_output_init(state_output_init),
    .i_state_dw_finish(state_dw_finish),
    .i_window_fetch_phase(window_fetch_phase),
    .i_state_soft_lut_read(state_soft_lut_read),
    .i_state_pool_read(state_pool_read),
    .i_load_kind(load_kind),
    .i_load_read_select(load_read_select),
    .i_c(c),
    .i_spatial(spatial),
    .i_depthwise(depthwise),
    .i_vector_hadamard(vector_hadamard),
    .i_add_s8(add_s8),
    .i_binary_vector(binary_vector),
    .i_softmax_s8(softmax_s8),
    .o_channels(channels),
    .i_position(position),
    .i_channel_base(channel_base),
    .i_active(active),
    .i_taps(taps),
    .i_ox(ox),
    .o_fetch_ox_next(fetch_ox_next),
    .i_kx(kx),
    .i_kernel_last_column(kernel_last_column),
    .i_tap(tap),
    .i_valid_taps(valid_taps),
    .i_vector_offset(vector_offset),
    .o_channel_remaining(channel_remaining),
    .o_channel_next(channel_next),
    .o_channel_has_more(channel_has_more),
    .o_vector_next_active(vector_next_active),
    .o_vector_has_more(vector_has_more),
    .i_compute_index(compute_index),
    .o_compute_group_last_q(compute_group_last_q),
    .o_pool_pixel_has_more_q(pool_pixel_has_more_q),
    .i_fetch_tap_offset(fetch_tap_offset),
    .i_position_offset(position_offset),
    .i_pool_byte_offset(pool_byte_offset),
    .o_fetch_position_next(fetch_position_next),
    .o_fetch_tap_offset_next(fetch_tap_offset_next),
    .o_position_offset_next(position_offset_next),
    .o_pool_byte_offset_next(pool_byte_offset_next),
    .o_vector_offset_next(vector_offset_next),
    .o_parameter_row_last_fire(parameter_row_last_fire),
    .o_parameter_three_rows(parameter_three_rows),
    .o_parameter_two_rows(parameter_two_rows),
    .i_shared_weight_write_pending(shared_weight_write_pending),
    .i_tap_last_modulo(tap_last_modulo),
    .i_input_y(input_y),
    .i_input_x(input_x),
    .i_input_origin_x(input_origin_x),
    .i_input_origin_y(input_origin_y),
    .o_param_bad(param_bad),
    .o_dw_in_bounds(dw_in_bounds),
    .o_output_last_column(output_last_column),
    .i_checked_range_end(checked_range_end),
    .o_global_pool(global_pool),
    .i_position_count(position_count),
    .i_config_check_done(config_check_done),
    .i_dw_issue_fire(dw_issue_fire),
    .i_dw_group_last(dw_group_last),
    .i_dw_tap_advance(dw_tap_advance),
    .i_dw_snapshot_fire(dw_snapshot_fire),
    .i_dw_fold_fire(dw_fold_fire),
    .i_dw_shared_inflight(dw_shared_inflight),
    .i_writeback_busy(writeback_busy),
    .o_avg_power_two(avg_power_two),
    .o_avg_shift(avg_shift),
    .i_input_range_mode(input_range_mode),
    .i_read_bank(read_bank),
    .i_wf_bank(wf_bank),
    .o_input_bank_mask(input_bank_mask),
    .o_input_ready(input_ready),
    .o_input_reserved(input_reserved),
    .o_input_drain_ready(input_drain_ready),
    .o_input_read_base(input_read_base),
    .o_input_response_base(input_response_base),
    .i_window_received(window_received),
    .o_window_count_o_sum(window_count_o_sum),
    .o_window_response_fire(window_response_fire),
    .o_window_request_fire(window_request_fire),
    .o_window_fetch_advance(window_fetch_advance),
    .o_window_response_fault(window_response_fault),
    .i_window_write_pending(window_write_pending),
    .i_fetch_position(fetch_position),
    .i_fetch_position_valid(fetch_position_valid),
    .i_fetch_ox(fetch_ox),
    .i_fetch_x(fetch_x),
    .i_fetch_y(fetch_y),
    .i_fetch_origin_x(fetch_origin_x),
    .i_fetch_origin_y(fetch_origin_y),
    .o_coordinate_step_o_value(coordinate_step_o_value),
    .o_next_window_valid_q(next_window_valid_q),
    .o_next_window_x(next_window_x),
    .o_next_window_y(next_window_y),
    .o_kernel_column_end(kernel_column_end),
    .o_padding_x_negative(padding_x_negative),
    .o_padding_y_negative(padding_y_negative),
    .i_soft_lut_index_q(soft_lut_index_q),
    .i_pool_taps_remaining(pool_taps_remaining),
    .i_pool_pixels(pool_pixels),
    .i_pool_received(pool_received),
    .i_pool_pixel(pool_pixel),
    .i_pool_elements(pool_elements),
    .o_pool_next_elements(pool_next_elements),
    .o_pool_next_pixels(pool_next_pixels),
    .i_pool_row_remaining(pool_row_remaining),
    .o_pool_beat_count(pool_beat_count),
    .o_pool_read_complete_saved(pool_read_complete_saved),
    .o_position_next(position_next),
    .o_write_origin_next(write_origin_next),
    .i_fetch_step_sel(fetch_step_sel)
  );
  vector_engine_operand_store #(
    .p_tile(TILE),
    .p_bus_width(BUS_WIDTH),
    .p_dma_size(DMA_SIZE),
    .p_pe_count(PE_COUNT),
    .p_add_lanes(ADD_LANES),
    .p_window_lanes(WINDOW_LANES),
    .p_shared_storage_enable(SHARED_STORAGE_ENABLE),
    .p_shared_storage_addr_width(SHARED_STORAGE_ADDR_WIDTH),
    .p_max_taps(MAX_TAPS),
    .p_pool_max_taps(POOL_MAX_TAPS)
  ) u_operand_store (
    .clk(clk),
    .rst_n(rst_n),
    .i_win_rsp_col(win_rsp_col),
    .i_win_rsp_data(win_rsp_data),
    .i_win_rsp_mask(win_rsp_mask),
    .i_zo_ema(zo_ema),
    .i_zo_upd(zo_upd),
    .i_zo_ema_write_en(zo_ema_write_en),
    .i_zo_ema_write_index(zo_ema_write_index),
    .i_zo_ema_write_data(zo_ema_write_data),
    .i_soft_exp_write_en(soft_exp_write_valid),
    .i_soft_exp_write_index(soft_exp_write_index),
    .i_soft_exp_write_data($signed(soft_lut_data)),
    .o_add_input_saved16(add_input_saved16),
    .o_quant_req_multiplier(dw_param_multiplier),
    .o_quant_req_right(dw_param_right),
    .o_weight_read_en(o_weight_read_en),
    .o_weight_read_addr(o_weight_read_addr),
    .i_weight_read_valid(i_weight_read_valid),
    .i_weight_read_data(i_weight_read_data),
    .o_weight_write_en(o_weight_write_en),
    .o_weight_write_addr(o_weight_write_addr),
    .o_weight_write_data(o_weight_write_data),
    .o_weight_write_mask(o_weight_write_mask),
    .i_storage_error(i_storage_error),
    .i_rd_data(rd_data),
    .i_rd_valid(rd_valid),
    .i_rd_col_base(rd_col_base),
    .i_rd_raw_data(rd_raw_data),
    .i_rd_raw_valid(rd_raw_valid),
    .i_read_done_q(read_done_q),
    .i_state(state),
    .i_state_failed(state_failed),
    .i_state_compute_commit(state_compute_commit),
    .i_state_weight_read_phase(state_weight_read_phase),
    .i_state_weight_zero_address(state_weight_zero_address),
    .i_state_output_init(state_output_init),
    .i_state_vector_init(state_vector_init),
    .i_load_kind(load_kind),
    .i_c(c),
    .i_spatial(spatial),
    .i_depthwise(depthwise),
    .i_add_s8(add_s8),
    .i_softmax_s8(softmax_s8),
    .i_max_pool(max_pool),
    .i_min_pool(min_pool),
    .i_vector_max(vector_max),
    .i_vector_min(vector_min),
    .i_vector_hadamard(vector_hadamard),
    .i_active(active),
    .i_active_lane_mask(active_lane_mask),
    .i_taps(taps),
    .i_tap(tap),
    .i_load_tap(load_tap),
    .i_compute_index(compute_index),
    .i_compute_group_last_q(compute_group_last_q),
    .o_input_buf(input_buf),
    .o_rhs_buf(rhs_buf),
    .o_input_softmax_data(input_softmax_data),
    .o_add_input_saved(add_input_saved),
    .o_weight_row_last_fire(weight_row_last_fire),
    .o_weight_data_ready(weight_data_ready),
    .o_shared_weight_write_pending(shared_weight_write_pending),
    .o_weight_tap_nxt(weight_tap_nxt),
    .o_weight_tap_after_next(weight_tap_after_next),
    .i_weight_prefetch_q(weight_prefetch_q),
    .o_tap_last_wide(tap_last_wide),
    .i_tap_last_modulo(tap_last_modulo),
    .o_tap_last_config(tap_last_config),
    .o_tap_last_zero(tap_last_zero),
    .o_tap_last_increment(tap_last_increment),
    .o_acc_buf(acc_buf),
    .i_result_write_enable(result_write_enable),
    .i_result_write_data(result_write_data),
    .i_pe_result(pe_result),
    .i_add_vec_acc_we(add_vec_acc_we),
    .i_add_vec_wb_base(add_vec_wb_base),
    .i_add_vec_acc_wdata(add_vec_acc_wdata),
    .i_global_pool(global_pool),
    .i_kernel_count(kernel_count),
    .i_q_issue(s16_dw_active ? TILE_INDEX_W'(i_s16_param_index) : '0),
    .i_dw_commit_vld(dw_commit_vld),
    .i_dw_tap_advance(dw_tap_advance),
    .i_dw_commit_index(dw_commit_index),
    .i_dw_snapshot_fire(dw_snapshot_fire),
    .i_writeback_busy(writeback_busy),
    .i_input_read_base(input_read_base),
    .i_input_response_base(input_response_base),
    .i_window_response_fire(window_response_fire),
    .o_window_write_pending(window_write_pending),
    .i_soft_input_index(soft_input_index),
    .i_pool_received(pool_received),
    .i_pool_elements(pool_elements),
    .i_pool_input_index(pool_input_index),
    .i_pool_response_fire(pool_response_fire),
    .i_pool_beat_count(pool_beat_count),
    .o_input_lane(input_lane),
    .o_rhs_lane(rhs_lane),
    .o_weight_lane(weight_lane),
    .o_accum_lane(accum_lane),
    .o_params_o_multiplier(params_o_multiplier),
    .o_params_o_right_shift(params_o_right_shift)
  );

  // 完成与错误在接口边界共同保存，数据仍在各自有效周期写入存储。
  // 初始化、提交、池化写入和失败资格与状态同时保存，直接控制数据选择及排空。
  // 有效通道数及逐通道资格共同保存，各数据端口直接读取这些寄存结果。
  assign ox_next = ox + 16'd1;
  assign oy_next = oy + 16'd1;
  // PE 组的选择资格与下标同时保存，结果写入直接使用对应组的寄存标志。

  assign kernel_count = {32'd0,checked_kernel_count};
  assign position_count = {32'd0,checked_position_count};
  vector_config_check #(.TILE(TILE),.PE_COUNT(PE_COUNT),.MAX_TAPS(MAX_TAPS),.POOL_MAX_TAPS(POOL_MAX_TAPS)) u_config_check (
    .clk,.rst_n,.start(state==CHECK),.cfg(c),.ready(config_check_ready),
    .i_input_range(global_pool),
    .i_zo_vpu_mode(zo_ema ? 2'b01 : zo_upd ? 2'b10 : 2'b00),
    .done(config_check_done),.error(config_check_error),
    .kernel_count(checked_kernel_count),.position_count(checked_position_count),
    .o_read_end(checked_range_end));
  // DW 前台每周期发射一组操作数，提交下标独立保存，连续卷积位置转发累加结果。
  for (genvar word_index=0;word_index<TILE;word_index++) begin : g_writeback_word
    wire [31:0] word_value = word_index==0 && !byte_output && !vector_hadamard ?
        reduce_acc : acc_buf[word_index];
    // ZO_EMA 写回最多 2*TILE 字节（TILE/2 个 32 位字），高半字无需门控清零。
    if (word_index < TILE/2) begin : g_zo_ema_pack
      wire [31:0] zo_ema_word = {acc_buf[2*word_index+1][15:0], acc_buf[2*word_index][15:0]};
      assign writeback_words[32*word_index+:32] = (zo_ema || (add_s8 && c.vector_s16)) ? zo_ema_word : word_value;
    end else begin : g_normal_only
      assign writeback_words[32*word_index+:32] = word_value;
    end
  end
  // DW_CONV_2D S8 统一由 npu_output_pipeline -> oa_writer 写回，旁路 vector_banked_writeback。
  assign writeback_request_valid   = depthwise ? 1'b0 : (state == WRITE_PREP);
  assign writeback_request_address = write_origin;
  assign writeback_request_bytes   = $clog2(4*TILE+1)'(write_total);
  assign writeback_request_last    = 1'b1;
  // 地址、长度与槽位共同保存；接收事件寄存后再释放源存储。
  // 等待接收确认期间保持原结果，写回端只接收一次当前请求。
  assign writeback_metadata_capture = writeback_request_valid &&
      !writeback_metadata_valid && !writeback_accept_pending;
  assign writeback_sink_fire = writeback_metadata_valid && writeback_sink_ready;
  assign writeback_ready = writeback_accept_pending;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) writeback_accept_pending <= 1'b0;
    else writeback_accept_pending <= writeback_sink_fire;
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) writeback_metadata_valid <= 1'b0;
    else if (state==CHECK || state_failed || writeback_sink_fire)
      writeback_metadata_valid <= 1'b0;
    else if (writeback_metadata_capture) writeback_metadata_valid <= 1'b1;
  end
  assign writeback_metadata_last = writeback_request_last;
  always_ff @(posedge clk) begin
    if (writeback_metadata_capture) begin
      writeback_metadata_address <= writeback_request_address;
      writeback_metadata_bytes <= writeback_request_bytes;
    end
  end
  // 请求有效时提前保存占用状态，完成后的空闲状态在下一周期提供给控制逻辑。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) writeback_busy <= 1'b0;
    else writeback_busy <= writeback_busy_raw || writeback_request_valid;
  end
  // 引擎仅合并连续 DW 字节结果，完整数据字使用独立写事务。
  vector_banked_writeback #(.TILE(TILE),.BUS_WIDTH(BUS_WIDTH),.p_coalesce_bytes_only(1'b1)) u_writeback (
    .clk,.rst_n,.request_valid(writeback_metadata_valid),.request_ready(writeback_sink_ready),
    .request_address(writeback_metadata_address),.request_bytes(writeback_metadata_bytes),
    .request_byte_output(byte_output),.result_words(writeback_words),
    .request_coalesce(1'b0),
    .request_last(writeback_metadata_last),
    .flush(state_failed),
    .busy(writeback_busy_raw),.done(writeback_done),.error(writeback_error),
    .wr_req,.wr_start,.wr_granted,.wr_base_addr,.wr_rows_to_write,
    .wr_burst_len_m1,.src_wdata,.src_wmask,.src_wvalid,.src_wready,.wr_done(write_response_done_q),.wr_error(write_response_error_q));
  assign pool_response_fire = state==POOL_LOAD_WAIT && rd_valid[0];

  // 并行 ADD_S8 / ADD_S16 直接复用 vec_requant 的 ADD_LANES 路 requant_compute_lane（支持 4/8 通道自动适配）。
  localparam int ADD_GROUPS = TILE / ADD_LANES;
  localparam bit ADD_LANES_POW2 = (ADD_LANES > 0) && ((ADD_LANES & (ADD_LANES - 1)) == 0);
  localparam int ADD_LANE_SHIFT = (ADD_LANES > 1) ? $clog2(ADD_LANES) : 0;
  localparam bit PE_COUNT_POW2  = (PE_COUNT > 0) && ((PE_COUNT & (PE_COUNT - 1)) == 0);
  wire add_s16 = add_s8 && c.vector_s16;
  wire [ACTIVE_COUNT_W-1:0] add_active_m1 = active - ACTIVE_COUNT_W'(1);
  wire [4:0] add_last_grp = ADD_LANES_POW2 ?
      5'(add_active_m1 >> ADD_LANE_SHIFT) :
      5'(add_active_m1 / ACTIVE_COUNT_W'(ADD_LANES));
  wire add_in_mult = add_s8 && (state == ADD_MULT);
  wire [4:0] add_done_step = 5'(16 + ADD_GROUPS) + add_last_grp;

  // 在 vector_engine -> vec_requant 边界插入 1 拍输出寄存器，彻底切断 active_reg -> RAMD32 -> DSP48E1/A 跨模块组合链。
  wire add_launch_s0 = (add_vec_step <= add_last_grp);
  wire add_launch_s1 = (add_vec_step >= 5'(ADD_GROUPS)) && (add_vec_step <= (5'(ADD_GROUPS) + add_last_grp));
  wire add_launch_s2 = (add_vec_step >= 5'(8 + ADD_GROUPS)) && (add_vec_step <= (5'(8 + ADD_GROUPS) + add_last_grp));
  wire add_wb_s0     = (add_vec_step >= 5'd7) && (add_vec_step <= (5'd7 + add_last_grp));
  wire add_wb_s1     = (add_vec_step >= 5'(7 + ADD_GROUPS)) && (add_vec_step <= (5'(7 + ADD_GROUPS) + add_last_grp));
  wire add_wb_s2     = (add_vec_step >= 5'(16 + ADD_GROUPS)) && (add_vec_step <= (5'(16 + ADD_GROUPS) + add_last_grp));

  wire [4:0] add_s0_grp    = add_vec_step;
  wire [4:0] add_s1_grp    = add_vec_step - 5'(ADD_GROUPS);
  wire [4:0] add_wb_s1_grp = add_vec_step - 5'(7 + ADD_GROUPS);
  // add_wb_s1 仅写入 1 拍直通寄存器 wb_sum_q 供下一拍 add_launch_s2 消费，无需回写 acc_buf。
  wire [4:0] add_wb_grp    = add_wb_s0 ? (add_vec_step - 5'd7) :
                                         (add_vec_step - 5'(16 + ADD_GROUPS));

  wire add_launch_any_d = add_in_mult && (add_launch_s0 || add_launch_s1 || add_launch_s2);
  wire signed [31:0] add_mul_d = add_launch_s0 ? c.add.input1_multiplier :
                                 add_launch_s1 ? c.add.input2_multiplier : c.add.output_multiplier;
  wire [5:0] add_shift_d       = add_launch_s0 ? 6'(31 - c.add.input1_shift - c.add.left_shift) :
                                 add_launch_s1 ? 6'(31 - c.add.input2_shift - c.add.left_shift) :
                                                 6'(31 - c.add.output_shift);
  wire signed [31:0] add_offset_d = (add_launch_s2 && !add_s16) ? c.output_offset : 32'sd0;
  logic signed [31:0] add_value_d [ADD_LANES];

  logic               vec_add_en_q;
  logic               vec_add_valid_q;
  logic               vec_add_s16_q;
  logic signed [31:0] vec_add_value_q [ADD_LANES];
  logic signed [31:0] vec_add_multiplier_q;
  logic [5:0]         vec_add_shift_q;
  logic signed [31:0] vec_add_offset_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      vec_add_en_q    <= 1'b0;
      vec_add_valid_q <= 1'b0;
    end else begin
      vec_add_en_q    <= add_in_mult && (add_vec_step != add_done_step);
      vec_add_valid_q <= add_launch_any_d;
    end
  end

  always_ff @(posedge clk) begin
    if (add_in_mult) begin
      vec_add_s16_q        <= add_s16;
      vec_add_multiplier_q <= add_mul_d;
      vec_add_shift_q      <= add_shift_d;
      vec_add_offset_q     <= add_offset_d;
      for (int lane_i = 0; lane_i < ADD_LANES; lane_i++) begin
        vec_add_value_q[lane_i] <= add_value_d[lane_i];
      end
    end
  end

  assign o_vec_add_en         = vec_add_en_q;
  assign o_vec_add_valid      = vec_add_valid_q;
  assign o_vec_add_s16        = vec_add_s16_q;
  assign o_vec_add_multiplier = vec_add_multiplier_q;
  assign o_vec_add_shift      = vec_add_shift_q;
  assign o_vec_add_offset     = vec_add_offset_q;
  assign o_vec_add_min        = c.activation_min;
  assign o_vec_add_max        = c.activation_max;
  assign add_vec_acc_we       = add_in_mult && (add_wb_s0 || add_wb_s2);
  assign add_vec_wb_base      = ADD_LANES_POW2 ?
      (TILE_INDEX_W'(add_wb_grp) << ADD_LANE_SHIFT) :
      TILE_INDEX_W'(add_wb_grp * 5'(ADD_LANES));

  localparam int ADD_GRP_W = (ADD_GROUPS <= 1) ? 1 : $clog2(ADD_GROUPS);
  wire [ADD_GRP_W-1:0] add_s1_grp_sel    = add_s1_grp[ADD_GRP_W-1:0];
  wire [ADD_GRP_W-1:0] add_wb_s1_grp_sel = add_wb_s1_grp[ADD_GRP_W-1:0];
  for (genvar lane = 0; lane < ADD_LANES; lane++) begin : g_vec_add_lanes
    logic signed [15:0] rhs_grp_slice [ADD_GROUPS];
    logic signed [31:0] acc_grp_slice [ADD_GROUPS];
    for (genvar grp = 0; grp < ADD_GROUPS; grp++) begin : g_add_grp_slice
      assign rhs_grp_slice[grp] = rhs_buf[grp * ADD_LANES + lane];
      assign acc_grp_slice[grp] = acc_buf[grp * ADD_LANES + lane];
    end
    wire [4:0] lhs_elem_idx = ADD_LANES_POW2 ?
        ((add_s0_grp << ADD_LANE_SHIFT) + 5'(lane)) :
        (add_s0_grp * 5'(ADD_LANES) + 5'(lane));
    wire [$clog2(PE_COUNT)-1:0] lhs_pe_idx = PE_COUNT_POW2 ?
        lhs_elem_idx[$clog2(PE_COUNT)-1:0] :
        $clog2(PE_COUNT)'(lhs_elem_idx % 5'(PE_COUNT));
    wire signed [15:0] lhs_raw   = input_lane[lhs_pe_idx];
    wire signed [15:0] rhs_raw   = rhs_grp_slice[add_s1_grp_sel];
    wire signed [31:0] acc_wb_s1 = acc_grp_slice[add_wb_s1_grp_sel];
    // add_wb_s1 求和结果直接寄存供下一拍 add_launch_s2 消费，省去 2 路 8:1×32-bit acc_s2 多路器并移出 acc_buf 写路径。
    logic signed [31:0] wb_sum_q;
    wire signed [31:0] wb_sum = acc_wb_s1 + i_vec_add_rounded[lane];
    always_ff @(posedge clk) begin
      if (add_in_mult && add_wb_s1) wb_sum_q <= wb_sum;
    end
    // s0 与 s1 互斥，共享单 9-bit 偏移加法器。
    wire signed [15:0] raw_s01   = add_launch_s0 ? lhs_raw : rhs_raw;
    wire signed [8:0]  off_s01   = add_launch_s0 ? $signed(c.add.input1_offset[8:0]) : $signed(c.add.input2_offset[8:0]);
    wire signed [8:0]  sum_s8    = $signed({raw_s01[7], raw_s01[7:0]}) + off_s01;
    wire signed [31:0] s01_val   = add_s16 ? {{16{raw_s01[15]}}, raw_s01} : {{23{sum_s8[8]}}, sum_s8};
    assign add_value_d[lane]     = (add_launch_s0 || add_launch_s1) ? s01_val : wb_sum_q;
    assign o_vec_add_value[lane] = vec_add_value_q[lane];
    assign add_vec_acc_wdata[lane] = add_wb_s2 ?
        (add_s16 ? {16'd0, i_vec_add_s16[lane]} : {24'd0, i_vec_add_s8[lane]}) : i_vec_add_rounded[lane];
  end
  assign dw_group_last = compute_index + TILE_INDEX_W'(PE_COUNT) >= TILE_INDEX_W'(active);
  // 在 DW_EXECUTE 且 s16_initialized 为高时，s16_initialize 与快照请求恒为零；
  // 局部化发射就绪判断以切断 i_s16_bias_ready 到窗口预取与池化覆盖检查的伪关键路径。
  logic s16_issue_ready_local;
  assign s16_issue_ready_local = (TILE == 16 && PE_COUNT == 8) ?
      (rst_n && !state_failed && (state != CHECK) &&
       ((compute_index == '0) || (compute_index == TILE_INDEX_W'(8)))) : 1'b0;
  // 4-lane 倒数乘法平均池化查找表（复用 vec_requant 乘法器，0 额外 DSP，奇数与 2^k 窗口 0-LSB 精确）
  function automatic logic signed [31:0] avg_odd_recip_lut(input logic [6:0] idx);
    case (idx)
      7'd  0: avg_odd_recip_lut = 32'sh40000000; // N=  1, S=30
      7'd  1: avg_odd_recip_lut = 32'sh2aaaaaab; // N=  3, S=31
      7'd  2: avg_odd_recip_lut = 32'sh33333333; // N=  5, S=32
      7'd  3: avg_odd_recip_lut = 32'sh24924925; // N=  7, S=32
      7'd  4: avg_odd_recip_lut = 32'sh38e38e39; // N=  9, S=33
      7'd  5: avg_odd_recip_lut = 32'sh2e8ba2e9; // N= 11, S=33
      7'd  6: avg_odd_recip_lut = 32'sh27627627; // N= 13, S=33
      7'd  7: avg_odd_recip_lut = 32'sh22222222; // N= 15, S=33
      7'd  8: avg_odd_recip_lut = 32'sh3c3c3c3c; // N= 17, S=34
      7'd  9: avg_odd_recip_lut = 32'sh35e50d79; // N= 19, S=34
      7'd 10: avg_odd_recip_lut = 32'sh30c30c31; // N= 21, S=34
      7'd 11: avg_odd_recip_lut = 32'sh2c8590b2; // N= 23, S=34
      7'd 12: avg_odd_recip_lut = 32'sh28f5c28f; // N= 25, S=34
      7'd 13: avg_odd_recip_lut = 32'sh25ed097b; // N= 27, S=34
      7'd 14: avg_odd_recip_lut = 32'sh234f72c2; // N= 29, S=34
      7'd 15: avg_odd_recip_lut = 32'sh21084211; // N= 31, S=34
      7'd 16: avg_odd_recip_lut = 32'sh3e0f83e1; // N= 33, S=35
      7'd 17: avg_odd_recip_lut = 32'sh3a83a83b; // N= 35, S=35
      7'd 18: avg_odd_recip_lut = 32'sh3759f22a; // N= 37, S=35
      7'd 19: avg_odd_recip_lut = 32'sh34834835; // N= 39, S=35
      7'd 20: avg_odd_recip_lut = 32'sh31f3831f; // N= 41, S=35
      7'd 21: avg_odd_recip_lut = 32'sh2fa0be83; // N= 43, S=35
      7'd 22: avg_odd_recip_lut = 32'sh2d82d82e; // N= 45, S=35
      7'd 23: avg_odd_recip_lut = 32'sh2b931057; // N= 47, S=35
      7'd 24: avg_odd_recip_lut = 32'sh29cbc14e; // N= 49, S=35
      7'd 25: avg_odd_recip_lut = 32'sh28282828; // N= 51, S=35
      7'd 26: avg_odd_recip_lut = 32'sh26a439f6; // N= 53, S=35
      7'd 27: avg_odd_recip_lut = 32'sh253c8254; // N= 55, S=35
      7'd 28: avg_odd_recip_lut = 32'sh23ee08fc; // N= 57, S=35
      7'd 29: avg_odd_recip_lut = 32'sh22b63cbf; // N= 59, S=35
      7'd 30: avg_odd_recip_lut = 32'sh2192e29f; // N= 61, S=35
      7'd 31: avg_odd_recip_lut = 32'sh20820821; // N= 63, S=35
      7'd 32: avg_odd_recip_lut = 32'sh3f03f03f; // N= 65, S=36
      7'd 33: avg_odd_recip_lut = 32'sh3d226358; // N= 67, S=36
      7'd 34: avg_odd_recip_lut = 32'sh3b5cc0ed; // N= 69, S=36
      7'd 35: avg_odd_recip_lut = 32'sh39b0ad12; // N= 71, S=36
      7'd 36: avg_odd_recip_lut = 32'sh381c0e07; // N= 73, S=36
      7'd 37: avg_odd_recip_lut = 32'sh369d036a; // N= 75, S=36
      7'd 38: avg_odd_recip_lut = 32'sh3531dec1; // N= 77, S=36
      7'd 39: avg_odd_recip_lut = 32'sh33d91d2a; // N= 79, S=36
      7'd 40: avg_odd_recip_lut = 32'sh329161fa; // N= 81, S=36
      7'd 41: avg_odd_recip_lut = 32'sh3159721f; // N= 83, S=36
      7'd 42: avg_odd_recip_lut = 32'sh30303030; // N= 85, S=36
      7'd 43: avg_odd_recip_lut = 32'sh2f149903; // N= 87, S=36
      7'd 44: avg_odd_recip_lut = 32'sh2e05c0b8; // N= 89, S=36
      7'd 45: avg_odd_recip_lut = 32'sh2d02d02d; // N= 91, S=36
      7'd 46: avg_odd_recip_lut = 32'sh2c0b02c1; // N= 93, S=36
      7'd 47: avg_odd_recip_lut = 32'sh2b1da461; // N= 95, S=36
      7'd 48: avg_odd_recip_lut = 32'sh2a3a0fd6; // N= 97, S=36
      7'd 49: avg_odd_recip_lut = 32'sh295fad41; // N= 99, S=36
      7'd 50: avg_odd_recip_lut = 32'sh288df0cb; // N=101, S=36
      7'd 51: avg_odd_recip_lut = 32'sh27c4597a; // N=103, S=36
      7'd 52: avg_odd_recip_lut = 32'sh27027027; // N=105, S=36
      7'd 53: avg_odd_recip_lut = 32'sh2647c694; // N=107, S=36
      7'd 54: avg_odd_recip_lut = 32'sh2593f69b; // N=109, S=36
      7'd 55: avg_odd_recip_lut = 32'sh24e6a171; // N=111, S=36
      7'd 56: avg_odd_recip_lut = 32'sh243f6f02; // N=113, S=36
      7'd 57: avg_odd_recip_lut = 32'sh239e0d5b; // N=115, S=36
      7'd 58: avg_odd_recip_lut = 32'sh23023023; // N=117, S=36
      7'd 59: avg_odd_recip_lut = 32'sh226b9022; // N=119, S=36
      7'd 60: avg_odd_recip_lut = 32'sh21d9ead8; // N=121, S=36
      7'd 61: avg_odd_recip_lut = 32'sh214d0215; // N=123, S=36
      7'd 62: avg_odd_recip_lut = 32'sh20c49ba6; // N=125, S=36
      7'd 63: avg_odd_recip_lut = 32'sh20408102; // N=127, S=36
      7'd 64: avg_odd_recip_lut = 32'sh3f80fe04; // N=129, S=37
      7'd 65: avg_odd_recip_lut = 32'sh3e88cb3d; // N=131, S=37
      7'd 66: avg_odd_recip_lut = 32'sh3d980f66; // N=133, S=37
      7'd 67: avg_odd_recip_lut = 32'sh3cae7592; // N=135, S=37
      7'd 68: avg_odd_recip_lut = 32'sh3bcbadc8; // N=137, S=37
      7'd 69: avg_odd_recip_lut = 32'sh3aef6ca9; // N=139, S=37
      7'd 70: avg_odd_recip_lut = 32'sh3a196b1f; // N=141, S=37
      7'd 71: avg_odd_recip_lut = 32'sh3949660b; // N=143, S=37
      7'd 72: avg_odd_recip_lut = 32'sh387f1e04; // N=145, S=37
      7'd 73: avg_odd_recip_lut = 32'sh37ba5713; // N=147, S=37
      7'd 74: avg_odd_recip_lut = 32'sh36fad87c; // N=149, S=37
      7'd 75: avg_odd_recip_lut = 32'sh36406c81; // N=151, S=37
      7'd 76: avg_odd_recip_lut = 32'sh358ae036; // N=153, S=37
      7'd 77: avg_odd_recip_lut = 32'sh34da034e; // N=155, S=37
      7'd 78: avg_odd_recip_lut = 32'sh342da7f3; // N=157, S=37
      7'd 79: avg_odd_recip_lut = 32'sh3385a29e; // N=159, S=37
      7'd 80: avg_odd_recip_lut = 32'sh32e1c9f0; // N=161, S=37
      7'd 81: avg_odd_recip_lut = 32'sh3241f694; // N=163, S=37
      7'd 82: avg_odd_recip_lut = 32'sh31a6031a; // N=165, S=37
      7'd 83: avg_odd_recip_lut = 32'sh310dcbe1; // N=167, S=37
      7'd 84: avg_odd_recip_lut = 32'sh30792ef5; // N=169, S=37
      7'd 85: avg_odd_recip_lut = 32'sh2fe80bfa; // N=171, S=37
      7'd 86: avg_odd_recip_lut = 32'sh2f5a4412; // N=173, S=37
      7'd 87: avg_odd_recip_lut = 32'sh2ecfb9c8; // N=175, S=37
      7'd 88: avg_odd_recip_lut = 32'sh2e4850ff; // N=177, S=37
      7'd 89: avg_odd_recip_lut = 32'sh2dc3eed7; // N=179, S=37
      7'd 90: avg_odd_recip_lut = 32'sh2d4279a3; // N=181, S=37
      7'd 91: avg_odd_recip_lut = 32'sh2cc3d8d5; // N=183, S=37
      7'd 92: avg_odd_recip_lut = 32'sh2c47f4ee; // N=185, S=37
      7'd 93: avg_odd_recip_lut = 32'sh2bceb772; // N=187, S=37
      7'd 94: avg_odd_recip_lut = 32'sh2b580ad6; // N=189, S=37
      7'd 95: avg_odd_recip_lut = 32'sh2ae3da79; // N=191, S=37
      7'd 96: avg_odd_recip_lut = 32'sh2a721292; // N=193, S=37
      7'd 97: avg_odd_recip_lut = 32'sh2a02a02a; // N=195, S=37
      7'd 98: avg_odd_recip_lut = 32'sh2995710e; // N=197, S=37
      7'd 99: avg_odd_recip_lut = 32'sh292a73c7; // N=199, S=37
      7'd100: avg_odd_recip_lut = 32'sh28c19790; // N=201, S=37
      7'd101: avg_odd_recip_lut = 32'sh285acc4c; // N=203, S=37
      7'd102: avg_odd_recip_lut = 32'sh27f6027f; // N=205, S=37
      7'd103: avg_odd_recip_lut = 32'sh27932b49; // N=207, S=37
      7'd104: avg_odd_recip_lut = 32'sh27323858; // N=209, S=37
      7'd105: avg_odd_recip_lut = 32'sh26d31be8; // N=211, S=37
      7'd106: avg_odd_recip_lut = 32'sh2675c8b7; // N=213, S=37
      7'd107: avg_odd_recip_lut = 32'sh261a3202; // N=215, S=37
      7'd108: avg_odd_recip_lut = 32'sh25c04b81; // N=217, S=37
      7'd109: avg_odd_recip_lut = 32'sh2568095a; // N=219, S=37
      7'd110: avg_odd_recip_lut = 32'sh25116025; // N=221, S=37
      7'd111: avg_odd_recip_lut = 32'sh24bc44e1; // N=223, S=37
      7'd112: avg_odd_recip_lut = 32'sh2468acf1; // N=225, S=37
      7'd113: avg_odd_recip_lut = 32'sh24168e19; // N=227, S=37
      7'd114: avg_odd_recip_lut = 32'sh23c5de76; // N=229, S=37
      7'd115: avg_odd_recip_lut = 32'sh23769481; // N=231, S=37
      7'd116: avg_odd_recip_lut = 32'sh2328a701; // N=233, S=37
      7'd117: avg_odd_recip_lut = 32'sh22dc0d13; // N=235, S=37
      7'd118: avg_odd_recip_lut = 32'sh2290be1c; // N=237, S=37
      7'd119: avg_odd_recip_lut = 32'sh2246b1cf; // N=239, S=37
      7'd120: avg_odd_recip_lut = 32'sh21fde022; // N=241, S=37
      7'd121: avg_odd_recip_lut = 32'sh21b64151; // N=243, S=37
      7'd122: avg_odd_recip_lut = 32'sh216fcdd8; // N=245, S=37
      7'd123: avg_odd_recip_lut = 32'sh212a7e72; // N=247, S=37
      7'd124: avg_odd_recip_lut = 32'sh20e64c15; // N=249, S=37
      7'd125: avg_odd_recip_lut = 32'sh20a32ff0; // N=251, S=37
      7'd126: avg_odd_recip_lut = 32'sh2061236a; // N=253, S=37
      7'd127: avg_odd_recip_lut = 32'sh20202020; // N=255, S=37
      default: avg_odd_recip_lut = 32'sh40000000;
    endcase
  endfunction

  function automatic logic [3:0] taps_floor_log2(input logic [8:0] n);
    if (n[8])      taps_floor_log2 = 4'd8;
    else if (n[7]) taps_floor_log2 = 4'd7;
    else if (n[6]) taps_floor_log2 = 4'd6;
    else if (n[5]) taps_floor_log2 = 4'd5;
    else if (n[4]) taps_floor_log2 = 4'd4;
    else if (n[3]) taps_floor_log2 = 4'd3;
    else if (n[2]) taps_floor_log2 = 4'd2;
    else if (n[1]) taps_floor_log2 = 4'd1;
    else           taps_floor_log2 = 4'd0;
  endfunction

  function automatic logic [3:0] taps_ctz9(input logic [8:0] n);
    if (n[0])      taps_ctz9 = 4'd0;
    else if (n[1]) taps_ctz9 = 4'd1;
    else if (n[2]) taps_ctz9 = 4'd2;
    else if (n[3]) taps_ctz9 = 4'd3;
    else if (n[4]) taps_ctz9 = 4'd4;
    else if (n[5]) taps_ctz9 = 4'd5;
    else if (n[6]) taps_ctz9 = 4'd6;
    else if (n[7]) taps_ctz9 = 4'd7;
    else           taps_ctz9 = 4'd8;
  endfunction

  wire [TAP_COUNT_W-1:0] dw_valid_taps_after = dw_in_bounds ? (valid_taps + TAP_COUNT_W'(1)) : valid_taps;
  wire [TAP_COUNT_W-1:0] dw_snap_taps = dw_finish_pending_q ? dw_finish_taps_q : valid_taps;
  wire [8:0] dw_snap_taps_9 = 9'(dw_snap_taps);
  wire [3:0] dw_snap_taps_log2 = taps_floor_log2(dw_snap_taps_9);
  // 统一将 N in [1..256] 分解为 N = 2^k * N_odd，复用唯一一张 128 项 avg_odd_recip_lut
  // 同时服务 S8 空间 avg-pool 量化乘法与串行 AVG_START 倒数初值估算（0-LSB 等价）。
  wire [3:0] dw_snap_taps_ctz = taps_ctz9(dw_snap_taps_9);
  wire [8:0] dw_snap_taps_odd = dw_snap_taps_9 >> dw_snap_taps_ctz;
  wire signed [31:0] dw_snap_odd_recip = avg_odd_recip_lut(dw_snap_taps_odd[7:1]);
  wire signed [31:0] dw_snap_pool_mult_next = avg_pool ? dw_snap_odd_recip : 32'sh40000000;
  wire [5:0] dw_snap_pool_shift_next = avg_pool ? (6'd30 + {2'b00, dw_snap_taps_log2}) : 6'd30;
  // AVG_SCALE_BITS<=30，固定移去低 (30-AVG_SCALE_BITS) 位后仅对高位执行 0..8 位移位。
  localparam int AVG_RECIP_DROP = 30 - AVG_SCALE_BITS;
  wire [AVG_SCALE_BITS:0] avg_recip_top = $unsigned(dw_snap_odd_recip[30:AVG_RECIP_DROP]);
  wire [AVG_SCALE_BITS:0] avg_recip_scaled = avg_recip_top >> dw_snap_taps_log2;
  // AVG_START 的前一拍已保持分母，同步读取结果在原乘法采样边沿消费。
  always_ff @(posedge clk) begin
    avg_reciprocal_data <= (dw_snap_taps_9 == 9'd0) ? '0 :
        (avg_recip_scaled + (AVG_SCALE_BITS+1)'(1));
  end

  assign dw_fold_stall = dw_finish_pending_q && dw_snapshot_vld;
  s16_dw_issue_control u_s16_issue_control (
    .i_s16_active(s16_dw_active),
    .i_issue_candidate(state_dw_execute && !dw_fold_stall && !window_response_fault && dw_in_bounds && input_ready[read_bank] && (!depthwise || weight_data_ready)),
    .i_issue_ready(s16_issue_ready_local),.i_initialized(s16_initialized),.i_execute(state_dw_execute && !dw_fold_stall),
    .i_tap_in_bounds(dw_in_bounds),.i_group_last(dw_group_last),.i_finish(state_dw_finish || dw_finish_pending_q),.i_snapshot_pending(dw_snapshot_vld),
    .i_snapshot_valid(o_s16_snapshot_valid),.i_backend_ready(i_s16_snapshot_ready),.i_accum_error(o_s16_accum_error),
    .o_issue_fire(dw_issue_fire),.o_tap_advance(dw_tap_advance),.o_snapshot_fire(dw_snapshot_fire));
  // 最后一个通道组的 PE 结果可在完成边沿直接写入快照。
  assign quant_req_valid = !s16_dw_active && dw_snapshot_vld && dw_snapshot_data_ready &&
      !dw_result_reserved[dw_quant_next_slot] && !state_failed;
  assign quant_req_tag = dw_quant_next_slot;
  for (genvar lane = 0; lane < TILE; lane++) begin : g_quant_req_param_mux
    assign quant_req_multiplier[lane] = depthwise ? dw_param_multiplier[lane] : dw_snapshot_pool_mult_q;
    assign quant_req_right[lane]      = depthwise ? dw_param_right[lane]      : dw_snapshot_pool_shift_q;
  end
  assign quant_req_offset = depthwise ? c.output_offset : 32'sd0;
  assign quant_req_minimum = c.activation_min;
  assign quant_req_maximum = c.activation_max;
  assign quant_req_address = dw_snapshot_address;
  assign quant_req_count   = 5'(active);
  for (genvar lane=0;lane<TILE;lane++) begin : g_quant_request_mask
    assign quant_req_mask[lane] = active_lane_mask[lane];
  end
  assign dw_shared_fire = quant_req_valid && quant_req_ready;
  assign dw_quant_start = !s16_dw_active && dw_shared_fire;
  assign dw_quant_last_issue = s16_dw_active ? (i_s16_snapshot_retired && dw_snapshot_vld) : dw_shared_fire;
  assign dw_quant_complete = !s16_dw_active && quant_rsp_valid;
  assign dw_group_pending = dw_snapshot_vld || dw_finish_pending_q || (s16_dw_active && i_s16_backend_busy);
  assign dw_work_pending = dw_group_pending || (|dw_result_reserved) || (dw_shared_inflight!=0);
  assign pe_operand_en = dw_issue_fire || ((state == EXECUTE) && ((!vector_hadamard) || !writeback_busy) &&
      (!s16_pool_active || s16_pool_allow));
  for (genvar lane=0;lane<PE_COUNT;lane++) begin : g_operand_select
    wire enabled = (TILE == 2*PE_COUNT && (PE_COUNT & (PE_COUNT-1)) == 0) ?
        (compute_index[$clog2(PE_COUNT)] ? active_lane_mask[PE_COUNT+lane] : active_lane_mask[lane]) :
        ((TILE_INDEX_W+1)'(compute_index)+(TILE_INDEX_W+1)'(lane)<(TILE_INDEX_W+1)'(active));
    assign pe_a[lane]=enabled ? input_lane[lane] : 16'sd0;
    // 无效通道的 a 和 acc 已为零，各运算结果与 b 的取值无关。
    assign pe_b[lane]=depthwise ? 16'($signed(weight_lane[lane])) : rhs_lane[lane];
    // 同一通道连续发射时使用上一拍乘加结果，折叠快照拍直接注入 S8 池化/无偏置初值（吸收进既有 6 输入 LUT6）。
    // 逐元素乘法的零累加值由 PE 在操作数接收边沿选择。
    wire pe_dw_snap_pool = dw_snapshot_fire && !c.vector_s16 && (!depthwise || (c.bias_base == 32'd0));
    wire signed [31:0] pe_dw_snap_pool_val = $signed({{25{max_pool}}, {7{min_pool}}});
    wire pe_acc_fwd = (depthwise || (spatial && !c.vector_s16)) && !dw_finish_pending_q && dw_commit_vld && (dw_commit_index == compute_index);
    assign pe_acc[lane] = !enabled ? 32'sd0 :
        pe_dw_snap_pool ? pe_dw_snap_pool_val :
        pe_acc_fwd ? pe_result[lane] : accum_lane[lane];
  end
  // 操作码与操作数共同等待写出允许，在统一 PE 内保存并计算。
  for (genvar lane = 0; lane < PE_COUNT; lane++) begin : g_pe
    logic pe_i_en;
    logic [2:0] pe_i_op;
    logic signed [15:0] pe_i_a;
    logic signed [15:0] pe_i_b;
    logic signed [31:0] pe_i_acc;
    logic signed [31:0] pe_o_result;

    assign pe_i_en = pe_operand_en;
    assign pe_i_op = pe_op;
    assign pe_i_a = pe_a[lane];
    assign pe_i_b = pe_b[lane];
    assign pe_i_acc = pe_acc[lane];
    assign pe_result[lane] = pe_o_result;
    vector_pe #(.ENABLE_EXTENDED_MULTIPLY(1'b0)) u_pe (
      .clk(clk), .i_en(pe_i_en), .i_op(pe_i_op), .i_a(pe_i_a), .i_b(pe_i_b),
      .i_acc(pe_i_acc), .o_result(pe_o_result)
    );
  end

  if (TILE==16 && PE_COUNT==8) begin : g_s16_depthwise
    logic snapshot_overflow,snapshot_pending,snapshot_valid_internal;
    // 写回启动前保存当前输出位置的地址。
    always_ff @(posedge clk) s16_write_address <= write_origin_next;
    if (p_defer_bias_add) begin : g_shared_pe_accum
      // 复用既有 8 路 vector_pe DSP48E1 乘加器与 16 通道 acc_buf，消除冗余的
      // s16_dw_vector_accum_grouped（省去 8 个 DSP48E1、1,728 FF 与 16 个 64 位加法器）。
      // 仅记录发射拍的累加值符号与乘积符号，在提交拍精确判定 32 位有符号累加溢出。
      logic [7:0] s16_pe_acc_sign_q;
      logic [7:0] s16_pe_prod_sign_q;
      logic [7:0] s16_pe_lane_ovf;
      logic       s16_overflow_sticky_q;
      always_ff @(posedge clk) begin
        if (dw_issue_fire && s16_dw_active) begin
          for (int lane = 0; lane < 8; lane++) begin
            s16_pe_acc_sign_q[lane]  <= pe_acc[lane][31];
            s16_pe_prod_sign_q[lane] <= pe_a[lane][15] ^ pe_b[lane][7];
          end
        end
      end
      for (genvar lane = 0; lane < 8; lane++) begin : g_s16_ovf
        assign s16_pe_lane_ovf[lane] =
            (s16_pe_acc_sign_q[lane] == s16_pe_prod_sign_q[lane]) &&
            (pe_result[lane][31] != s16_pe_acc_sign_q[lane]);
      end
      always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          s16_overflow_sticky_q <= 1'b0;
        end else if ((state == CHECK) || state_failed || state_output_init ||
                     s16_initialize || dw_snapshot_fire) begin
          s16_overflow_sticky_q <= 1'b0;
        end else if (dw_commit_vld && s16_dw_active && (|s16_pe_lane_ovf)) begin
          s16_overflow_sticky_q <= 1'b1;
        end
      end
      assign snapshot_pending = dw_commit_vld;
      assign snapshot_overflow = s16_overflow_sticky_q;
      // s16_initialized 与 s16_init_pending 严格互斥，且 state_dw_finish 与 state_output_init 互斥，
      // 故 s16_initialized && state_dw_finish 成立时 s16_initialize 恒为 0；移除冗余 !s16_initialize 切断 s16_bias -> dw_snapshot_fire 伪路径。
      assign snapshot_valid_internal = rst_n && !state_failed && (state != CHECK) &&
          s16_dw_active && s16_initialized && state_dw_finish &&
          !dw_snapshot_vld && !dw_commit_vld;
      for (genvar ch = 0; ch < 16; ch++) begin : g_s16_snap_out
        assign o_s16_snapshot_data[64*ch +: 64] = {{32{acc_buf[ch][31]}}, acc_buf[ch]};
      end
      wire _unused_s16_bias_defer = &{1'b0, i_s16_bias};
    end else begin : g_dedicated_accum
      logic [127:0] activation_data;
      logic [63:0] weight_data;
      logic [7:0] lane_mask;
      for (genvar lane=0;lane<8;lane++) begin : g_lane
        assign activation_data[16*lane+:16]=pe_a[lane];
        assign weight_data[8*lane+:8]=pe_b[lane][7:0];
        assign lane_mask[lane]=g_operand_select[lane].enabled;
      end
      s16_dw_vector_accum_grouped u_accumulator (
        .clk(clk),.rst_n(rst_n),.i_flush(state==CHECK || state_failed),
        .i_initialize(s16_initialize),.i_bias(i_s16_bias),
        .i_issue_valid(dw_issue_fire && s16_dw_active),.o_issue_ready(),
        .i_issue_base(5'(compute_index)),.i_issue_mask(lane_mask),.i_activation(activation_data),.i_weight(weight_data),
        .i_snapshot_request(s16_dw_active && s16_initialized && state_dw_finish && !dw_snapshot_vld && !snapshot_pending),.o_snapshot_valid(snapshot_valid_internal),
        .i_snapshot_ready(i_s16_snapshot_ready && !snapshot_overflow),.o_snapshot_data(o_s16_snapshot_data),
        .o_pending(snapshot_pending),.o_snapshot_overflow(snapshot_overflow));
    end
    assign o_s16_accum_error=s16_dw_active && snapshot_overflow;
    assign o_s16_snapshot_valid=snapshot_valid_internal && !snapshot_overflow && !state_failed;
    assign o_s16_snapshot_count=5'(active);
    assign o_s16_snapshot_address=s16_write_address;
    assign o_s16_param_multiplier=params_o_multiplier;
    assign o_s16_param_shift=7'sd31-$signed({1'b0,params_o_right_shift});
    assign o_s16_activation_min=c.activation_min[15:0];
    assign o_s16_activation_max=c.activation_max[15:0];
  end else begin : g_s16_unsupported
    assign s16_write_address='0;
    assign o_s16_snapshot_valid=1'b0;
    assign o_s16_snapshot_data='0;
    assign o_s16_snapshot_count='0;
    assign o_s16_snapshot_address='0;
    assign o_s16_accum_error=1'b0;
    assign o_s16_param_multiplier='0;
    assign o_s16_param_shift='0;
    assign o_s16_activation_min='0;
    assign o_s16_activation_max='0;
  end
  logic [3:0] s16_pool_acc_read_index;
  if (TILE==16 && PE_COUNT==8) begin : g_s16_spatial_pool
    logic finish_ready, finish_started, result_valid, result_error;
    logic control_fault;
    logic [4:0] result_tag;
    logic signed [15:0] result_data;
    wire request_finish = s16_pool_active && state==QUANT_INIT && valid_taps!=0 &&
        !finish_started && i_s16_pool_start_ready;
    assign s16_pool_active = !depthwise && (avg_pool || max_pool) && c.vector_s16;
    assign s16_pool_fault = control_fault || (result_valid && result_error) ||
        (i_s16_pool_write_done && i_s16_pool_write_error);
    assign s16_pool_done = i_s16_pool_write_done && !i_s16_pool_write_error;
    assign s16_pool_backend_busy = i_s16_pool_write_busy;
    assign o_s16_pool_start = request_finish && finish_ready;
    assign o_s16_pool_address = s16_write_address;
    assign o_s16_pool_count = 5'(active);
    assign o_s16_pool_valid = result_valid && !result_error;
    assign o_s16_pool_channel = {1'b0,result_tag[3:0]};
    assign o_s16_pool_data = result_data;
    assign o_s16_pool_cancel = s16_pool_active && state_failed;
    always_ff @(posedge clk or negedge rst_n) begin
      if(!rst_n) finish_started<=1'b0;
      else if(state==CHECK || state==TILE_INIT || state==OUTPUT_INIT || state_failed) finish_started<=1'b0;
      else if(o_s16_pool_start) finish_started<=1'b1;
    end
    s16_spatial_pool_control #(.p_channels(TILE),.p_window_lanes(WINDOW_LANES),
        .p_max_taps(POOL_MAX_TAPS),.p_count_width(TAP_COUNT_W),.p_dividers(1)) u_pool_control (
      .clk(clk),.rst_n(rst_n),.i_enable(1'b1),.i_flush(state==CHECK || state==TILE_INIT || state_failed),
      .i_task_active(s16_pool_active),.i_global_pool(global_pool),.o_software_fallback(),
      .i_request_fire(s16_pool_active && win_req_valid && win_req_ready),.i_request_slot(win_req_tag),
      .i_request_position(win_req_p0),.i_request_active(active_lane_mask),
      .i_response_fire(win_rsp_valid && win_rsp_ready),.i_response_slot(win_rsp_tag),
      .i_response_column(32'(win_rsp_col)),.i_response_mask(win_rsp_mask),.i_response_last(win_rsp_last),
      .i_response_error(win_rsp_error),.i_consume_fire(state_compute_commit && compute_group_last_q),
      .i_consume_slot(read_bank),.i_consume_position(position),.o_consume_allow(s16_pool_allow),
      .o_task_error(control_fault),.i_finish_start_valid(request_finish),.o_finish_start_ready(finish_ready),
      .i_finish_active(active_lane_mask),.i_average(avg_pool),.i_valid_taps(valid_taps),
      .i_activation_min(c.activation_min[15:0]),.i_activation_max(c.activation_max[15:0]),
      .i_window_tag(1'b0),.o_acc_read_index(s16_pool_acc_read_index),.i_acc_read_data(serial_acc_read_data),
      .o_valid(result_valid),.i_ready(i_s16_pool_data_ready),.o_data(result_data),.o_tag(result_tag),
      .o_last(),.o_error(result_error),.o_busy());
  end else begin : g_s16_pool_unsupported
    assign s16_pool_acc_read_index=4'd0;
    assign s16_pool_active=1'b0;
    assign s16_pool_allow=1'b0;
    assign s16_pool_fault=1'b0;
    assign s16_pool_done=1'b0;
    assign s16_pool_backend_busy=1'b0;
    assign o_s16_pool_start=1'b0;
    assign o_s16_pool_address='0;
    assign o_s16_pool_count='0;
    assign o_s16_pool_valid=1'b0;
    assign o_s16_pool_channel='0;
    assign o_s16_pool_data='0;
    assign o_s16_pool_cancel=1'b0;
  end

  // LCV-QZO / ORCA-QZO Phase 1 (ZO_EMA: RWH + 无衰减微批累积 + 按类掩码) 与 Phase 2 (SR) 控制
  logic [3:0] zo_cls_cnt_q;
  logic [1:0] zo_tile_cnt_q;
  logic [3:0] zo_eff_num_classes;
  logic       zo_h_tile_flip;
  logic       zo_tile_load_pulse;
  logic       zo_chunk_active;
  logic       zo_chunk_active_q;
  logic       zo_sr_step_pulse;
  logic       zo_l1_pipe_valid_q;
  logic [15:0] zo_l1_pipe_abs_q;
  logic [TILE-1:0] zo_rwh_z_tile;

  assign zo_eff_num_classes = (i_zo_num_classes == 4'd0) ? 4'd1 : i_zo_num_classes;
  assign zo_h_tile_flip     = ^(i_zo_h_idx[5:4] & zo_tile_cnt_q);
  assign zo_tile_load_pulse = (zo_ema || zo_upd) && (state == LOAD_VERIFY) && (load_kind == LD_A);
  assign zo_chunk_active    = !i_zo_cls_en || (zo_cls_cnt_q == i_zo_target_cls);
  assign zo_sr_step_pulse   = zo_upd && i_zo_sr_en && zo_chunk_active_q &&
                              (state == ADD_STORE) && !writeback_busy;
  assign o_zo_lfsr_step     = (zo_ema && (state == LOAD_VERIFY) && (load_kind == LD_A)) ||
                              zo_sr_step_pulse;

  always_comb begin
    for (int lane = 0; lane < TILE; lane++) begin
      zo_rwh_z_tile[lane] = i_zo_rwh_en ?
                            (i_zo_lfsr_z[lane] ^ (^(i_zo_h_idx[3:0] & 4'(lane))) ^ zo_h_tile_flip) :
                            i_zo_lfsr_z[lane];
    end
  end

  logic signed [15:0] zo_m_cur_q;
  logic signed [16:0] zo_m_sum_q;
  logic signed [15:0] zo_m_cur_eff;
  logic signed [16:0] zo_m_sum_eff;

  always_comb begin
    zo_m_cur   = p_input_bank_storage ? add_input_saved16 : input_buf[INPUT_INDEX_W'(compute_index[$clog2(TILE)-1:0])];
    zo_m_decay = i_zo_ema_nodecay ?
                 $signed({zo_m_cur[15], zo_m_cur}) :
                 ($signed({zo_m_cur[15], zo_m_cur}) - $signed({{4{zo_m_cur[15]}}, zo_m_cur[15:3]}));
    // 直接按符号位执行单级加/减，消除前置取反 CARRY4 链。
    zo_m_delta = $signed({{9{i_zo_diff_i8[7]}}, i_zo_diff_i8});
    zo_m_sum   = zo_z_tile_q[compute_index[$clog2(TILE)-1:0]] ?
                 (zo_m_decay + zo_m_delta) : (zo_m_decay - zo_m_delta);
    // 非 bank 存储模式在 EXECUTE 拍预计算并寄存 zo_m_sum_q/zo_m_cur_q，EXECUTE_COMMIT 拍仅做限幅与绝对值，零额外周期。
    zo_m_cur_eff = p_input_bank_storage ? zo_m_cur : zo_m_cur_q;
    zo_m_sum_eff = p_input_bank_storage ? zo_m_sum : zo_m_sum_q;
    if (!zo_chunk_active_q) begin
      zo_m_new = zo_m_cur_eff;
    end else if (zo_m_sum_eff > 17'sd32767) begin
      zo_m_new = 16'sd32767;
    end else if (zo_m_sum_eff < -17'sd32767) begin
      zo_m_new = -16'sd32767;
    end else begin
      zo_m_new = zo_m_sum_eff[15:0];
    end
    zo_m_abs   = zo_m_new[15] ? $unsigned(-zo_m_new) : $unsigned(zo_m_new);
    zo_ema_write_en    = zo_ema && (state == EXECUTE_COMMIT);
    zo_ema_write_index = compute_index;
    zo_ema_write_data  = zo_m_new;
  end

  always_ff @(posedge clk) begin
    if (zo_ema && (state == EXECUTE)) begin
      zo_m_cur_q <= zo_m_cur;
      zo_m_sum_q <= zo_m_sum;
    end
  end
  // 仅对流水有效位与对外可见 L1 范数累加输出保留异步复位。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      zo_l1_pipe_valid_q <= 1'b0;
      zo_l1_abs_acc_q    <= 32'd0;
    end else if (i_zo_seed_load) begin
      zo_l1_pipe_valid_q <= 1'b0;
      zo_l1_abs_acc_q    <= 32'd0;
    end else begin
      // 两级流水累加 L1 范数（Stage 1 寄存 zo_m_abs，Stage 2 累加至 zo_l1_abs_acc_q），
      // 彻底打断 decay/delta -> clamp -> abs -> 32-bit acc 三级串联进位链；
      // EXECUTE_COMMIT 后经 WRITE_PREP -> VECTOR_NEXT -> DONE 至少 4 拍，末项在 o_done 前自动排空。
      zo_l1_pipe_valid_q <= zo_ema_write_en && zo_chunk_active_q;
      if (zo_l1_pipe_valid_q) begin
        zo_l1_abs_acc_q <= zo_l1_abs_acc_q + {16'd0, zo_l1_pipe_abs_q};
      end
    end
  end

  // ZO 块计数器、掩码与绝对值流水寄存器均在 IDLE/加载边沿同步初始化，无需异步复位。
  always_ff @(posedge clk) begin
    if (i_zo_seed_load || (state == IDLE)) begin
      zo_cls_cnt_q  <= 4'd0;
      zo_tile_cnt_q <= 2'd0;
    end else if (zo_tile_load_pulse) begin
      if ((zo_cls_cnt_q + 4'd1) >= zo_eff_num_classes) begin
        zo_cls_cnt_q  <= 4'd0;
        zo_tile_cnt_q <= zo_tile_cnt_q + 2'd1;
      end else begin
        zo_cls_cnt_q  <= zo_cls_cnt_q + 4'd1;
      end
    end
    if (zo_tile_load_pulse) begin
      zo_chunk_active_q <= zo_chunk_active;
      if (zo_ema) zo_z_tile_q <= zo_rwh_z_tile;
    end
    if (!i_zo_seed_load && zo_ema_write_en && zo_chunk_active_q) begin
      zo_l1_pipe_abs_q <= zo_m_abs;
    end
  end
  zo_clz24 u_zo_clz24 (.i_val(zo_l1_abs_acc_q[29:6]), .o_clz(o_zo_clz_k));
  assign o_zo_l1_abs_acc = zo_l1_abs_acc_q;

  always_ff @(posedge clk) begin
    if(state==LOAD_WAIT && load_kind==LD_B && read_done_q && zo_upd)
      add_operand<=32'($signed(p_input_bank_storage ? add_input_saved16 : input_buf[0]));
    else if(state==ADD_STORE && !writeback_busy && compute_index+1<active && zo_upd)
      add_operand<=32'($signed(p_input_bank_storage ? add_input_saved16 : input_buf[INPUT_INDEX_W'(compute_index+1'b1)]));
  end

  // 标量量化、平均池化、向量归约与 Softmax 指数读取互斥，共用单一 acc_buf 16:1 32位读多路器。
  always_comb begin
    if (s16_pool_active) begin
      serial_acc_read_index = TILE_INDEX_W'(s16_pool_acc_read_index);
    end else if (softmax_s8) begin
      serial_acc_read_index = TILE_INDEX_W'(soft_exp_index);
    end else if (!spatial) begin
      serial_acc_read_index = state == VECTOR_REDUCE ?
          reduce_index + TILE_INDEX_W'(1) : '0;
    end else begin
      serial_acc_read_index = quant_index;
    end
  end
  assign serial_acc_read_data = acc_buf[serial_acc_read_index[$clog2(TILE)-1:0]];
  // softmax_s8 期间 acc_buf 处于空闲，复用同一串行读口省去整套 16:1×32位 MUX。
  assign softmax_i_exp_rdata = serial_acc_read_data;

  assign reduce_alu_i_lhs = reduce_acc;
  // 归约期间缓冲区保持稳定，提前一拍同步读取并保存完整 INT32 操作数，无需异步复位。
  assign reduce_alu_i_rhs = reduce_rhs_q;
  always_ff @(posedge clk) begin
    if (state == VECTOR_NEXT && !vector_has_more && !vector_hadamard && !add_s8)
      reduce_rhs_q <= serial_acc_read_data;
    else if (state == VECTOR_REDUCE && 32'(reduce_index) + 1 < TILE)
      reduce_rhs_q <= serial_acc_read_data;
  end
  assign reduce_alu_i_max = vector_max;
  assign reduce_alu_i_min = vector_min;
  // 当前索引在本周期提供操作数，加法与有符号极值比较共用归约单元。
  vector_reduce_alu u_reduce_alu (
    .clk(clk), .i_lhs(reduce_alu_i_lhs), .i_rhs(reduce_alu_i_rhs),
    .i_max(reduce_alu_i_max), .i_min(reduce_alu_i_min), .o_result(reduce_next)
  );
  assign avg_pool_sum = avg_sum_q;
  assign avg_negated_sum = $unsigned(-avg_pool_sum);
  assign avg_residual_next = $signed({2'b00,avg_numerator_q}) - $signed({1'b0,avg_check_q});
  assign avg_unsigned_magnitude = avg_pool_sum<0 ?
      avg_negated_sum : $unsigned(avg_pool_sum);
  assign avg_input_magnitude=32'(avg_unsigned_magnitude);
  assign avg_overestimate=avg_residual_q[AVG_SCALE_BITS+1];
  assign avg_twice_remainder={avg_remainder_q,1'b0};
  localparam logic [3:0] AVG_PHASE_EST  = 4'd2;
  localparam logic [3:0] AVG_PHASE_CHK  = 4'd6;
  localparam logic [3:0] AVG_PHASE_RES  = 4'd7;
  localparam logic [3:0] AVG_PHASE_QUO  = 4'd8;
  localparam logic [3:0] AVG_PHASE_MAG  = 4'd9;
  localparam logic [3:0] AVG_PHASE_SGN  = 4'd10;
  localparam logic [3:0] AVG_PHASE_CLMP = 4'd11;
  localparam logic [3:0] AVG_PHASE_DONE = 4'd12;

  assign avg_done = (state == AVG_WAIT) && (avg_phase == AVG_PHASE_DONE);
  always_ff @(posedge clk) begin
    // 累加项在 QUANT_INIT 保存，下一周期准备绝对值并启动倒数乘法。
    if (state==QUANT_INIT && avg_pool)
      avg_sum_q<=serial_acc_read_data[POOL_SUM_WIDTH-1:0];
    if (state==AVG_START && !avg_power_two) begin
      avg_numerator_q<=AVG_SCALE_BITS'(avg_input_magnitude);
      avg_phase<=0;
    end else if (state==AVG_WAIT) begin
      if (avg_phase==AVG_PHASE_EST) avg_estimate_q<=8'(multiplier_product >> AVG_SCALE_BITS);
      if (avg_phase==AVG_PHASE_CHK) avg_check_q<=(AVG_SCALE_BITS+1)'(multiplier_product);
      if (avg_phase==AVG_PHASE_RES) avg_residual_q<=avg_residual_next;
      // 向上取整的倒数可使商增加一；修正后的余数小于 valid_taps，
      // 因而可由 TAP_COUNT_W 位完整保存。
      if (avg_phase==AVG_PHASE_QUO) begin
        avg_quotient_q<=avg_estimate_q-8'(avg_overestimate);
        avg_remainder_q<=TAP_COUNT_W'(avg_residual_q)+
            (avg_overestimate ? valid_taps : TAP_COUNT_W'(0));
      end
      if (avg_phase==AVG_PHASE_MAG) begin
        avg_magnitude_q<=avg_quotient_q+8'(
            avg_twice_remainder>{1'b0,valid_taps} ||
            (avg_twice_remainder=={1'b0,valid_taps} && avg_quotient_q[0]));
      end
      // 符号恢复与激活范围比较分处两个寄存阶段，保存完整九位结果。
      if (avg_phase==AVG_PHASE_SGN) begin
        avg_signed_q <= avg_negative ? -$signed({1'b0,avg_magnitude_q}) :
            $signed({1'b0,avg_magnitude_q});
      end
      avg_phase<=avg_phase+1'b1;
    end
  end

  assign multiplier_a=avg_pool ?
      (state==AVG_START ? $signed(32'(avg_input_magnitude)) : $signed({24'd0,avg_estimate_q})) :
      zo_upd ? (zo_chunk_active_q ? add_operand : 32'sd0) :
      softmax_s8 ? soft_mul_a : 32'sd0;
  assign multiplier_b=avg_pool ?
      (state==AVG_START ? $signed(32'(avg_reciprocal_data)) : $signed(32'(valid_taps))) :
      zo_upd ? $signed({{16{i_zo_neg_lr_q8[15]}}, i_zo_neg_lr_q8}) :
      softmax_s8 ? soft_mul_b : 32'sd0;

  assign soft_lut_req_ready=state==SOFT_LUT_REQ && rd_granted;
  assign soft_lut_rsp_valid=state==SOFT_LUT_WAIT && read_done_q;
  vector_softmax #(.MAX_DEPTH(TILE),.MULTIPLIER_LATENCY(3),
      .INPUT_REGISTERED(p_input_bank_storage)) u_softmax (
    .clk,.rst_n,.start(state==SOFT_START && !writeback_busy),.depth({16'd0,c.length[15:0]}),.ready(soft_ready),.done(soft_done),.error(soft_error),
    .input_index(soft_input_index),.input_data(p_input_bank_storage ? input_softmax_data : 8'(input_buf[32'(soft_input_index)])),
    .lut_req_valid(soft_lut_req_valid),.lut_req_ready(soft_lut_req_ready),.lut_index(soft_lut_index),
    .lut_rsp_valid(soft_lut_rsp_valid),.lut_rsp_data(soft_lut_data),.lut_rsp_error(read_error_q),
    .exp_we(soft_exp_we),.exp_index(soft_exp_index),.exp_rdata(softmax_i_exp_rdata),
    .out_we(soft_out_we),.out_index(soft_out_index),.out_data(soft_out_data),
    .mul_a(soft_mul_a),.mul_b(soft_mul_b),.mul_product(multiplier_product)
  );

  // 指数与输出字节的写入资格及下标先保存一拍，数据由已有结果寄存器保持。
  // 下一边沿提交存储，后续归一化和写回准备使用完整结果。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      soft_exp_write_valid <= 1'b0;
      soft_out_write_valid <= 1'b0;
    end else begin
      soft_exp_write_valid <= softmax_s8 && soft_exp_we;
      soft_out_write_valid <= softmax_s8 && soft_out_we;
    end
  end
  always_ff @(posedge clk) begin
    if (softmax_s8 && soft_exp_we) begin
      soft_exp_write_index <= soft_exp_index;
    end
    if (softmax_s8 && soft_out_we) begin
      soft_out_write_index <= soft_out_index;
    end
  end

  // 标量舍入与激活配置（内部独立路径与外部 vec_requant lane 0 旁路共用）
  // 外部标量量化器直接消费 o_scalar_req_* 端口。
  assign rounding_amount = zo_upd ? ({1'b0, o_zo_clz_k} + 6'd8) : avg_shift;
  // ZO_UPD 期间 compute_index 在 ADD_MULT 至 ADD_CLAMP 保持稳定，提前一拍寄存 rhs_buf 读取值以切断跨模块限幅路径。
  logic [7:0] zo_upd_rhs_q;
  always_ff @(posedge clk) begin
    zo_upd_rhs_q <= rhs_buf[compute_index[$clog2(TILE)-1:0]][7:0];
  end
  assign activation_cfg_output_offset = zo_upd ?
      $signed({{24{zo_upd_rhs_q[7]}}, zo_upd_rhs_q}) :
      c.output_offset;
  assign activation_cfg_bounds[0] = zo_upd ? -32'sd127 : c.activation_min;
  assign activation_cfg_bounds[1] = zo_upd ?  32'sd127 : c.activation_max;

  wire avg_serial_state = (state == AVG_START) || (state == AVG_WAIT) ||
      (state == AVG_POWER_DELAY) || (state == AVG_POWER_CLAMP) || (state == AVG_POWER_STORE);
  assign o_scalar_req_en         = !depthwise &&
      ((avg_pool && avg_serial_state) || softmax_s8 || zo_upd) && (state != IDLE);
  assign o_scalar_req_shift_only = avg_pool && avg_power_two;
  assign o_scalar_req_value      = o_scalar_req_shift_only ? serial_acc_read_data : multiplier_a;
  assign o_scalar_req_multiplier = multiplier_b;
  assign o_scalar_req_shift      = rounding_amount;
  assign o_scalar_req_sr_en      = zo_upd && i_zo_sr_en && zo_chunk_active_q;
  assign o_scalar_req_sr_rand8   = i_zo_sr_rand8;
  assign o_scalar_req_offset     = activation_cfg_output_offset;
  assign o_scalar_req_min        = activation_cfg_bounds[0];
  assign o_scalar_req_max        = activation_cfg_bounds[1];

  // 外部标量量化响应直连，并合并 avg_power 与 avg_div 互斥状态的 9 位限幅比较器。
  wire logic signed [8:0] avg_clamp_in = (state == AVG_POWER_CLAMP) ?
      {i_scalar_rsp_floor_s8[7], i_scalar_rsp_floor_s8} : avg_signed_q;
  wire logic signed [8:0] avg_clamp_min = {activation_cfg_bounds[0][7], activation_cfg_bounds[0][7:0]};
  wire logic signed [8:0] avg_clamp_max = {activation_cfg_bounds[1][7], activation_cfg_bounds[1][7:0]};
  wire logic avg_clamp_below = (avg_clamp_in < avg_clamp_min);
  wire logic avg_clamp_above = (state == AVG_POWER_CLAMP) ?
      (avg_clamp_in >= avg_clamp_max) : (avg_clamp_in > avg_clamp_max);

  assign avg_clamped_s8 =
      avg_clamp_below ? activation_cfg_bounds[0][7:0] :
      avg_clamp_above ? activation_cfg_bounds[1][7:0] :
      ((state == AVG_POWER_CLAMP) ? i_scalar_rsp_shift_rounded_s8 : avg_signed_q[7:0]);

  assign multiplier_product = i_scalar_rsp_product;

  wire logic _unused_scalar_ext = &{1'b0, p_use_external_scalar_requant};

  // 标量限幅先保存字节结果，存储写使能仅选择已经完成的数值。
  always_ff @(posedge clk) begin
    if (state == ADD_CLAMP) serial_clamped_q <= i_scalar_rsp_clamped_s8;
    else if ((state == AVG_POWER_CLAMP) || (state == AVG_WAIT && avg_phase == AVG_PHASE_CLMP))
      serial_clamped_q <= avg_clamped_s8;
  end

  // 串行结果共用字节数据选择，每个存储项仅保留地址使能和并行结果选择。
  assign result_background_write = soft_out_write_valid;
  assign result_background_index = TILE_INDEX_W'(soft_out_write_index);
  always_comb begin
    result_serial_write = 1'b0;
    result_serial_index = '0;
    result_serial_data = '0;
    case (state)
      ADD_STORE: begin
        result_serial_write = !writeback_busy && compute_index<TILE_INDEX_W'(active);
        result_serial_index = compute_index;
        result_serial_data = serial_clamped_q;
      end
      AVG_POWER_STORE: begin
        result_serial_write = 1'b1;
        result_serial_index = quant_index;
        result_serial_data = serial_clamped_q;
      end
      AVG_WAIT: begin
        result_serial_write = avg_done;
        result_serial_index = quant_index;
        result_serial_data = serial_clamped_q;
      end
      default: ;
    endcase
  end
  // 字节写入来源互斥，各存储项共用已按写使能选择的数据。
  assign result_common_data = ({8{soft_out_write_valid}} & soft_out_data) |
      ({8{result_serial_write}} & result_serial_data);
  // 串行字节的地址、数据和有效位同拍保存，下一边沿写入累加存储。
  // 输出元数据在最后一个字节提交时准备，写回模块随后读取完整结果。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) result_byte_pending <= 1'b0;
    else if (state_failed) result_byte_pending <= 1'b0;
    else result_byte_pending <= result_background_write || result_serial_write;
  end
  always_ff @(posedge clk) begin
    result_byte_index <= result_serial_write ? result_serial_index : result_background_index;
    result_byte_data <= result_common_data;
  end
  // 极值池化按 PE 组提交，读取选择器与计算通道共用。
  // 每个通道保留一个八位限幅器，当前组全部字节在同一边沿写入。
  for (genvar lane=0;lane<PE_COUNT;lane++) begin : g_pool_lane_clamp
    wire [7:0] value = accum_lane[lane][7:0];
    wire [8:0] minimum_difference, maximum_difference;
    // 九位补码差值包含八位输入的完整数值范围，符号位直接给出次序。
    assign minimum_difference = {value[7],value} - {c.activation_min[7],c.activation_min[7:0]};
    assign maximum_difference = {c.activation_max[7],c.activation_max[7:0]} - {value[7],value};
    assign pool_lane_value[lane] = minimum_difference[8] ? c.activation_min[7:0] :
        maximum_difference[8] ? c.activation_max[7:0] : value;
  end
  for (genvar entry=0;entry<TILE;entry++) begin : g_result_write
    localparam int LANE_INDEX = entry % PE_COUNT;
    localparam int GROUP_BASE = entry - LANE_INDEX;
    logic write_enable;
    logic [7:0] write_value;
    logic byte_selected, pool_selected;
    logic [7:0] pool_value;
    assign byte_selected = result_byte_pending && result_byte_index == TILE_INDEX_W'(entry);
    assign pool_selected = state_pool_store && active_lane_mask[entry] &&
        compute_pool_group[GROUP_BASE/PE_COUNT];
    assign pool_value = pool_lane_value[LANE_INDEX];
    assign write_enable = byte_selected || pool_selected;
    assign write_value = ({8{result_byte_pending}} & result_byte_data) | ({8{pool_selected}} & pool_value);
    assign result_write_enable[entry] = write_enable;
    assign result_write_data[entry] = write_value;
  end

  // 已提交通道读取累加存储，当前返回的通道组直接读取 PE 结果。
  for (genvar entry=0;entry<TILE;entry++) begin : g_snapshot_value
    localparam int p_lane_index = entry % PE_COUNT;
    localparam int p_group_base = entry - p_lane_index;
    logic result_selected;
    assign result_selected = dw_commit_vld && active_lane_mask[entry] &&
        dw_commit_index == TILE_INDEX_W'(p_group_base);
    assign dw_snapshot_value[entry] = result_selected ? pe_result[p_lane_index] : acc_buf[entry];
  end
  // 完成的像素保存到独立存储行，同一边沿将累加存储初始化为下一像素的偏置。
  // 量化读取快照期间，PE 继续累加下一像素。
  if (SHARED_STORAGE_ENABLE) begin : g_shared_snapshot
    // 直接复用已有的 512-bit 快照寄存器直出给共享量化器，取消冗余的 PS SRAM 回环读写与 512-bit 写数据扇出。
    logic signed [31:0] dw_snapshot [TILE];
    wire dw_s8_snapshot_fire = (state_dw_finish || dw_finish_pending_q) && !dw_snapshot_vld && !s16_dw_active;
    assign dw_snapshot_data_ready = 1'b1;
    assign quant_req_accumulator  = dw_snapshot;
    assign o_ps_read_en           = 1'b0;
    assign o_ps_write_en          = 1'b0;
    assign o_ps_write_data        = '0;
    for (genvar entry = 0; entry < TILE; entry++) begin : g_channel
      always_ff @(posedge clk) begin
        if (dw_s8_snapshot_fire) dw_snapshot[entry] <= dw_snapshot_value[entry];
      end
    end
    wire _unused_ps_read_shared = &{1'b0, i_ps_read_valid, i_ps_read_data};
  end else begin : g_private_snapshot
    logic signed [31:0] dw_snapshot[TILE];
    assign dw_snapshot_data_ready = 1'b1;
    assign quant_req_accumulator = dw_snapshot;
    assign o_ps_read_en = 1'b0;
    assign o_ps_write_en = 1'b0;
    assign o_ps_write_data = '0;
    for (genvar entry=0;entry<TILE;entry++) begin : g_channel
      always_ff @(posedge clk) begin
        if (dw_snapshot_fire) dw_snapshot[entry] <= dw_snapshot_value[entry];
      end
    end
  end

  // 两组 DW 共享量化槽位仅对有效位与槽位预留标志保留异步复位，写回完成后由 quant_rsp_valid / quant_rsp_tag 释放。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dw_commit_vld       <= 1'b0;
      dw_finish_pending_q <= 1'b0;
      dw_snapshot_vld     <= 1'b0;
      dw_quant_next_slot  <= 1'b0;
      dw_result_reserved  <= '0;
    end else if ((state == CHECK) || state_failed) begin
      dw_commit_vld       <= 1'b0;
      dw_finish_pending_q <= 1'b0;
      dw_snapshot_vld     <= 1'b0;
      dw_quant_next_slot  <= 1'b0;
      dw_result_reserved  <= '0;
    end else begin
      dw_commit_vld <= dw_issue_fire || ((state == EXECUTE) && global_pool && !c.vector_s16);
      if (dw_fold_fire) begin
        dw_finish_pending_q <= 1'b1;
      end else if (dw_snapshot_fire) begin
        dw_finish_pending_q <= 1'b0;
      end
      if (dw_snapshot_fire) begin
        dw_snapshot_vld <= 1'b1;
      end
      if (dw_quant_last_issue) begin
        dw_snapshot_vld <= 1'b0;
      end
      if (dw_quant_start) begin
        dw_result_reserved[dw_quant_next_slot] <= 1'b1;
        dw_quant_next_slot                     <= !dw_quant_next_slot;
      end
      if (dw_quant_complete) begin
        dw_result_reserved[quant_rsp_tag] <= 1'b0;
      end
    end
  end

  // 提交索引、写回地址与池化倒数参数在有效置位同拍同步锁存，无需异步复位。
  always_ff @(posedge clk) begin
    if (!((state == CHECK) || state_failed)) begin
      if (dw_issue_fire || ((state == EXECUTE) && global_pool && !c.vector_s16)) begin
        dw_commit_index <= compute_index;
      end
      if (dw_fold_fire) begin
        dw_finish_addr_q <= write_origin_next;
        dw_finish_taps_q <= dw_valid_taps_after;
      end
      if (dw_snapshot_fire) begin
        dw_snapshot_address      <= dw_finish_pending_q ? dw_finish_addr_q : write_origin_next;
        dw_snapshot_pool_mult_q  <= dw_snap_pool_mult_next;
        dw_snapshot_pool_shift_q <= dw_snap_pool_shift_next;
      end
    end
  end

  // 错误处理仍等待共享流水中的已接收请求返回，随后才允许切换任务。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) dw_shared_inflight <= '0;
    else if (state==CHECK) dw_shared_inflight <= '0;
    else begin
      case ({dw_shared_fire, quant_rsp_valid})
        2'b10: dw_shared_inflight <= dw_shared_inflight + 1'b1;
        2'b01: dw_shared_inflight <= dw_shared_inflight - 1'b1;
        default: ;
      endcase
    end
  end

endmodule

`default_nettype wire
