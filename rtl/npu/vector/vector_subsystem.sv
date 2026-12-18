// -----------------------------------------------------------------------------
// 模块文件: vector_subsystem.sv
// 功能说明: NPU 向量子系统顶层（集成向量引擎、S16 DW/池化与 AXI/SRAM 桥接）
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_bias_loader.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 将三十二位或六十四位 DMA 数据组装为每通道完整的六十四位有符号偏置。
module s16_bias_loader #(
  parameter int p_channels=16,
  parameter int p_bus_width=64,
  parameter bit p_indexed_read=1'b0,
  localparam int p_count_width=$clog2(p_channels+1),
  localparam int p_idx_width = (p_channels <= 1) ? 1 : $clog2(p_channels)
) (
  input wire clk, rst_n, i_flush, i_start, i_bias_present,
  input wire [p_count_width-1:0] i_active,
  input wire i_valid,
  input wire [31:0] i_byte_offset,
  input wire [p_bus_width-1:0] i_data,
  input wire i_error,
  input wire [p_idx_width-1:0] i_rd_index,
  output wire o_ready, o_fault,
  output wire signed [63:0] o_rd_bias,
  output wire signed [63:0] o_bias[p_channels]
);

  logic o_fault_int;
  localparam int p_align_bits = $clog2(p_bus_width/8);

  logic armed, present;
  logic [p_count_width-1:0] active;
  logic [p_channels-1:0] low_seen, high_seen;
  logic [p_channels-1:0] seen_both, active_mask_q, start_active_mask;
  logic all_seen, offset_ok, load_fire;
  logic [28:0] channel_index;
  logic [p_idx_width-1:0] ch_idx;

  assign channel_index = i_byte_offset[31:3];
  assign ch_idx = channel_index[p_idx_width-1:0];
  assign offset_ok = (i_byte_offset[p_align_bits-1:0] == '0) &&
                     (channel_index[28:p_count_width] == '0) &&
                     (channel_index[p_count_width-1:0] < active);
  assign load_fire = armed && present && i_valid && !o_fault_int && offset_ok;

  assign seen_both = (p_bus_width == 64) ? low_seen : (low_seen & high_seen);
  always_comb begin
    start_active_mask = '0;
    for (int n = 0; n < p_channels; n++) begin
      start_active_mask[n] = (p_count_width'(n) < i_active);
    end
    all_seen = ((seen_both & active_mask_q) == active_mask_q);
  end
  assign o_ready = armed && !o_fault_int && (!present || all_seen);


  // 仅使能与故障控制位保留异步复位，消除 1,078 个偏置与掩码 FDCE 复位扇出。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      armed <= 1'b0;
      o_fault_int <= 1'b0;
    end else if (i_flush) begin
      armed <= 1'b0;
      o_fault_int <= 1'b0;
    end else begin
      if (i_start) begin
        armed <= 1'b1;
        o_fault_int <= (i_active > p_count_width'(p_channels));
      end else if (armed && i_error) begin
        o_fault_int <= 1'b1;
      end else if (armed && present && i_valid && !o_fault_int && !offset_ok) begin
        o_fault_int <= 1'b1;
      end
    end
  end

  // 通道配置、接收掩码与 16×64 位偏置缓存均在 i_start 时同步清零/装载，无需异步复位。
  always_ff @(posedge clk) begin
    if (!i_flush) begin
      if (i_start) begin
        present <= i_bias_present;
        active <= i_active;
        active_mask_q <= start_active_mask;
        low_seen <= '0;
        high_seen <= '0;
      end else if (load_fire) begin
        if (p_bus_width == 64) begin
          low_seen[ch_idx] <= 1'b1;
        end else if (i_byte_offset[2]) begin
          high_seen[ch_idx] <= 1'b1;
        end else begin
          low_seen[ch_idx] <= 1'b1;
        end
      end

    end
  end

  // 单写口无复位数组（p_indexed_read=1 时仅保留单异步读口，自动推断为 16x64 分布式 RAM）。
  generate
    if (p_bus_width == 64) begin : g_bias_mem64
      logic signed [63:0] bias_mem [p_channels];
      always_ff @(posedge clk) begin
        if (!i_flush && !i_start && load_fire) begin
          bias_mem[ch_idx] <= $signed(64'(i_data));
        end
      end
      if (p_indexed_read) begin : g_idx_rd
        assign o_rd_bias = (present && low_seen[i_rd_index]) ? bias_mem[i_rd_index] : 64'sd0;
        for (genvar n = 0; n < p_channels; n++) begin : g_bias_zero
          assign o_bias[n] = 64'sd0;
        end
      end else begin : g_par_rd
        assign o_rd_bias = (present && low_seen[i_rd_index]) ? bias_mem[i_rd_index] : 64'sd0;
        for (genvar n = 0; n < p_channels; n++) begin : g_bias_out
          assign o_bias[n] = (present && low_seen[n]) ? bias_mem[n] : 64'sd0;
        end
      end
    end else begin : g_bias_mem32
      logic [31:0] bias_mem_lo [p_channels];
      logic [31:0] bias_mem_hi [p_channels];
      always_ff @(posedge clk) begin
        if (!i_flush && !i_start && load_fire && !i_byte_offset[2]) begin
          bias_mem_lo[ch_idx] <= 32'(i_data);
        end
        if (!i_flush && !i_start && load_fire && i_byte_offset[2]) begin
          bias_mem_hi[ch_idx] <= 32'(i_data);
        end
      end
      if (p_indexed_read) begin : g_idx_rd
        assign o_rd_bias = $signed({(present && high_seen[i_rd_index]) ? bias_mem_hi[i_rd_index] : 32'd0,
                                    (present && low_seen[i_rd_index])  ? bias_mem_lo[i_rd_index] : 32'd0});
        for (genvar n = 0; n < p_channels; n++) begin : g_bias_zero
          assign o_bias[n] = 64'sd0;
        end
      end else begin : g_par_rd
        assign o_rd_bias = $signed({(present && high_seen[i_rd_index]) ? bias_mem_hi[i_rd_index] : 32'd0,
                                    (present && low_seen[i_rd_index])  ? bias_mem_lo[i_rd_index] : 32'd0});
        for (genvar n = 0; n < p_channels; n++) begin : g_bias_out
          assign o_bias[n] = $signed({(present && high_seen[n]) ? bias_mem_hi[n] : 32'd0,
                                      (present && low_seen[n])  ? bias_mem_lo[n] : 32'd0});
        end
      end
    end
  endgenerate

  assign o_fault = o_fault_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/writeback/vector_banked_writeback.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 按总线字接收结果，两个字节银行组分别保存待发数据与当前事务。
module vector_banked_writeback #(
  parameter int TILE = 16,
  parameter int BUS_WIDTH = 64,
  parameter int COUNT_WIDTH = $clog2(4*TILE+1),
  parameter bit p_coalesce_bytes_only = 1'b1
) (
  input wire clk /* 模块工作时钟。 */, rst_n /* 低有效复位输入。 */,
  input wire request_valid, // 本次向量结果写回请求有效。
  output wire request_ready, // 能够接收本次向量结果及写回描述符。
  input wire [31:0] request_address, // 本次结果的目标字节地址。
  input wire [COUNT_WIDTH-1:0] request_bytes, // 本次结果包含的有效字节数。
  input wire request_byte_output, // 每个三十二位结果仅输出其低八位。
  input wire [32*TILE-1:0] result_words, // 按通道排列的三十二位计算结果。
  input wire request_coalesce, // 保留接口兼容（唯一调用方恒设 0）。
  input wire request_last, // 保留接口兼容（唯一调用方恒设 1）。
  input wire flush, // 冲刷未接收请求。
  output wire busy /* 仍有在途写事务。 */, done /* 当前写回事务完成。 */, error /* 当前写回事务错误。 */,
  output wire wr_req /* 向共享 DMA 仲裁器请求写入资源。 */, wr_start /* 在获得授权后启动本次写事务。 */,
  input wire wr_granted, // 共享 DMA 仲裁器授予写入资源。
  output wire [31:0] wr_base_addr /* 当前写事务的起始字节地址。 */, wr_rows_to_write /* 当前写事务需要输出的行数。 */,
  output wire [7:0] wr_burst_len_m1, // 当前写事务突发拍数减一。
  output wire [BUS_WIDTH-1:0] src_wdata, // 当前待发送的总线数据。
  output wire [BUS_WIDTH/8-1:0] src_wmask, // 当前总线数据的有效字节掩码。
  output wire src_wvalid, // 当前待发送的总线数据有效。
  input wire src_wready /* 下游写入器允许接收本拍数据。 */, wr_done /* 下游写入器完成当前事务。 */, wr_error /* 下游写入器报告当前事务错误。 */
);
  // 单深直出写回：去除冗余的 coalesce 与双缓冲银行状态机，
  // 仅保留单拍打包移位缓冲与固定对齐窗口，大幅降低 LUT/FF 与控制扇出。
  localparam int BUS_BYTES   = BUS_WIDTH / 8;
  localparam int BUS_SHIFT   = $clog2(BUS_BYTES);
  localparam int CAPACITY    = 4 * TILE;
  localparam int GROUP_COUNT = (CAPACITY + BUS_BYTES - 1) / BUS_BYTES;
  localparam int ROW_WIDTH   = (GROUP_COUNT <= 1) ? 1 : $clog2(GROUP_COUNT);
  localparam int ARITH_WIDTH = (COUNT_WIDTH > BUS_SHIFT) ? (COUNT_WIDTH + 1) : (BUS_SHIFT + 2);

  typedef enum logic [1:0] {IDLE, REQUEST, DATA, RESPONSE} state_t;
  state_t c_st, n_st;

  logic [8*CAPACITY-1:0] payload_buf_q;
  logic [BUS_WIDTH-1:0]  prev_word_q;
  logic [31:0]           payload_address_q;
  logic [7:0]            payload_burst_len_q;
  logic [ROW_WIDTH:0]    beats_remaining_q;
  logic [ROW_WIDTH:0]    beat_idx_q;
  logic [BUS_SHIFT-1:0]  start_offset_q;
  logic [BUS_BYTES-1:0]  src_wmask_q;
  logic [BUS_BYTES-1:0]  last_mask_q;

  wire logic [BUS_SHIFT-1:0] req_offset  = request_address[BUS_SHIFT-1:0];
  wire logic [ARITH_WIDTH-1:0] req_span  = ARITH_WIDTH'(req_offset) +
                                           ARITH_WIDTH'(request_bytes) +
                                           ARITH_WIDTH'(BUS_BYTES - 1);
  wire logic [BUS_SHIFT-1:0] final_count = req_offset + BUS_SHIFT'(request_bytes);

  logic [BUS_BYTES-1:0] first_mask;
  logic [BUS_BYTES-1:0] final_mask;
  for (genvar lane = 0; lane < BUS_BYTES; lane++) begin : g_byte_mask
    logic [BUS_SHIFT-1:0] distance;
    assign distance = BUS_SHIFT'(lane) - req_offset;
    if (lane == BUS_BYTES - 1) begin : g_first_last
      assign first_mask[lane] = (ARITH_WIDTH'(request_bytes) > ARITH_WIDTH'(distance));
    end else begin : g_first_mid
      assign first_mask[lane] = ({1'b0, BUS_SHIFT'(lane)} >= {1'b0, req_offset}) &&
          (ARITH_WIDTH'(request_bytes) > ARITH_WIDTH'(distance));
    end
    if (lane == 0) begin : g_final_zero
      assign final_mask[lane] = 1'b1;
    end else if (lane == BUS_BYTES - 1) begin : g_final_last
      assign final_mask[lane] = (final_count == '0);
    end else begin : g_final_mid
      assign final_mask[lane] = (final_count == '0) || ({1'b0, BUS_SHIFT'(lane)} < {1'b0, final_count});
    end
  end

  // 将输入结果按字节或字模式打包为紧凑字节向量。
  logic [8*CAPACITY-1:0] packed_payload;
  for (genvar idx = 0; idx < CAPACITY; idx++) begin : g_pack_payload
    if (idx < TILE) begin : g_low_bytes
      assign packed_payload[8*idx +: 8] = request_byte_output ?
          result_words[32*idx +: 8] : result_words[8*idx +: 8];
    end else begin : g_high_bytes
      assign packed_payload[8*idx +: 8] = result_words[8*idx +: 8];
    end
  end

  wire logic request_fire = request_valid && request_ready && (request_bytes != '0);
  wire logic data_fire    = (c_st == DATA) && src_wready;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) c_st <= IDLE;
    else        c_st <= n_st;
  end

  always_comb begin
    n_st = c_st;
    case (c_st)
      IDLE:     if (request_fire) n_st = REQUEST;
      REQUEST:  if (wr_granted)   n_st = DATA;
      DATA:     if (data_fire && (beats_remaining_q == (ROW_WIDTH+1)'(1))) n_st = RESPONSE;
      RESPONSE: if (wr_done)      n_st = IDLE;
      default:  n_st = IDLE;
    endcase
  end

  wire logic [BUS_WIDTH-1:0] curr_word = (beat_idx_q >= (ROW_WIDTH+1)'(GROUP_COUNT)) ?
      '0 : payload_buf_q[BUS_WIDTH * beat_idx_q[ROW_WIDTH-1:0] +: BUS_WIDTH];

  always_ff @(posedge clk) begin
    if (request_fire) begin
      payload_buf_q       <= packed_payload;
      prev_word_q         <= '0;
      payload_address_q   <= {request_address[31:BUS_SHIFT], {BUS_SHIFT{1'b0}}};
      payload_burst_len_q <= 8'((req_span >> BUS_SHIFT) - 1'b1);
      beats_remaining_q   <= (ROW_WIDTH+1)'(req_span >> BUS_SHIFT);
      beat_idx_q          <= '0;
      start_offset_q      <= req_offset;
      src_wmask_q         <= first_mask;
      last_mask_q         <= final_mask;
    end else if (data_fire) begin
      prev_word_q         <= curr_word;
      beats_remaining_q   <= beats_remaining_q - (ROW_WIDTH+1)'(1);
      beat_idx_q          <= beat_idx_q + (ROW_WIDTH+1)'(1);
      src_wmask_q         <= (beats_remaining_q == (ROW_WIDTH+1)'(2)) ? last_mask_q : '1;
    end
  end

  // 从双字滑窗 {curr_word, prev_word} 按起始字节偏移显式 8 路截取对齐输出拍。
  logic [BUS_WIDTH-1:0] aligned_wdata;
  generate
    if (BUS_WIDTH == 64) begin : g_align_64
      always_comb begin
        case (start_offset_q)
          3'd0: aligned_wdata = curr_word;
          3'd1: aligned_wdata = {curr_word[55:0], prev_word_q[63:56]};
          3'd2: aligned_wdata = {curr_word[47:0], prev_word_q[63:48]};
          3'd3: aligned_wdata = {curr_word[39:0], prev_word_q[63:40]};
          3'd4: aligned_wdata = {curr_word[31:0], prev_word_q[63:32]};
          3'd5: aligned_wdata = {curr_word[23:0], prev_word_q[63:24]};
          3'd6: aligned_wdata = {curr_word[15:0], prev_word_q[63:16]};
          default: aligned_wdata = {curr_word[7:0], prev_word_q[63:8]};
        endcase
      end
    end else begin : g_align_generic
      wire logic [2*BUS_WIDTH-1:0] align_window = {curr_word, prev_word_q};
      wire logic [BUS_SHIFT:0]     slice_byte   = (BUS_SHIFT+1)'(BUS_BYTES) - {1'b0, start_offset_q};
      always_comb begin
        for (int lane = 0; lane < BUS_BYTES; lane++) begin
          aligned_wdata[8*lane +: 8] = align_window[8*(int'(slice_byte) + lane) +: 8];
        end
      end
    end
  endgenerate

  assign request_ready    = (c_st == IDLE) && !flush;
  assign busy             = (c_st != IDLE);
  assign done             = (c_st == RESPONSE) && wr_done;
  assign error            = done && wr_error;
  assign wr_req           = (c_st == REQUEST);
  assign wr_start         = wr_req && wr_granted;
  assign wr_base_addr     = payload_address_q;
  assign wr_rows_to_write = 32'd1;
  assign wr_burst_len_m1  = payload_burst_len_q;
  assign src_wdata        = aligned_wdata;
  assign src_wmask        = src_wmask_q;
  assign src_wvalid       = (c_st == DATA);

  wire _unused_wb_legacy = &{1'b0, request_coalesce, request_last, p_coalesce_bytes_only};
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/vector_subsystem.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 向量子系统：统一封装 vector_engine、s16_bias_loader、s16_dw_backend、
// S16 偏置字节偏移计数 FSM（rst_n 域）、s16_ps_drain_ready 延迟拍（core_rst_n 域）
// 以及 S8/S16 部分和 SRAM 与 DMA 写回复用逻辑。

// ============================================================================
// 模块名称: vector_add_s8_burst
// 功能概述: 面向 ASIC 面积/时序与 FPGA 深度协同优化的 64-bit AXI / 4 通道对齐 ADD_S8 突发单元。
//           采用 8 拍（64 字节 = 16 组 × 4 通道）突发读写 + 8 组子批无气泡交错发射，原地复用
//           buf_a 存放输出、仅保留 8 项 32-bit 累加缓冲 buf_acc，并在第 6 拍预读 buf_acc 寄存
//           切断「读多路器 -> 32-bit 加法器 -> 写回」关键路径，兼顾极小 ASIC 面积与极浅时序深度。
// ============================================================================
module vector_add_s8_burst #(
  parameter int p_bus_width = 64,
  parameter int p_add_lanes = 4
) (
  input  wire                                       clk,
  input  wire                                       rst_n,
  input  wire                                       i_start,
  input  wire vector_engine_pkg::vector_engine_cfg_t i_cfg,
  output wire                                       o_ready,
  output wire                                       o_done_valid,
  input  wire                                       i_done_ready,
  output wire [1:0]                                 o_error,

  output wire                                       o_dma_cfg_valid,
  input  wire                                       i_dma_cfg_ready,

  output wire                                       o_rd_req,
  output wire                                       o_rd_start,
  input  wire                                       i_rd_granted,
  output wire [31:0]                                o_rd_base_addr,
  output wire [31:0]                                o_rd_row_stride,
  output wire [31:0]                                o_rd_rows_to_read,
  output wire [31:0]                                o_rd_valid_cols,
  output wire [7:0]                                 o_rd_burst_len_m1,
  output wire                                       o_rd_use_16bits,
  input  wire                                       i_rd_done,
  input  wire                                       i_rd_error,
  input  wire [p_bus_width-1:0]                     i_rd_raw_data,
  input  wire                                       i_rd_raw_valid,

  output wire                                       o_wr_req,
  output wire                                       o_wr_start,
  input  wire                                       i_wr_granted,
  output wire [31:0]                                o_wr_base_addr,
  output wire [31:0]                                o_wr_rows_to_write,
  output wire [7:0]                                 o_wr_burst_len_m1,
  output wire [p_bus_width-1:0]                     o_src_wdata,
  output wire [p_bus_width/8-1:0]                   o_src_wmask,
  output wire                                       o_src_wvalid,
  input  wire                                       i_src_wready,
  input  wire                                       i_wr_done,
  input  wire                                       i_wr_error,

  output wire                                       o_vec_add_en,
  output wire                                       o_vec_add_valid,
  output wire                                       o_vec_add_s16,
  output wire signed [31:0]                         o_vec_add_value [p_add_lanes],
  output wire signed [31:0]                         o_vec_add_multiplier,
  output wire [5:0]                                 o_vec_add_shift,
  output wire signed [31:0]                         o_vec_add_offset,
  output wire signed [31:0]                         o_vec_add_min,
  output wire signed [31:0]                         o_vec_add_max,
  input  wire signed [31:0]                         i_vec_add_rounded [p_add_lanes],
  input  wire signed [7:0]                          i_vec_add_s8      [p_add_lanes]
);
  localparam int CHUNK_BEATS = 8;
  localparam int SUB_GROUPS  = 8;

  typedef enum logic [3:0] {
    ST_IDLE     = 4'd0,
    ST_CFG      = 4'd1,
    ST_PREP     = 4'd2,
    ST_RD_A_REQ = 4'd3,
    ST_RD_A_WT  = 4'd4,
    ST_RD_B_REQ = 4'd5,
    ST_RD_B_WT  = 4'd6,
    ST_RUN      = 4'd7,
    ST_DRAIN    = 4'd8,
    ST_WR_REQ   = 4'd9,
    ST_WR_DATA  = 4'd10,
    ST_WR_WT    = 4'd11,
    ST_DONE     = 4'd12
  } st_t;

  st_t st_q;
  logic [31:0] cur_a_q, cur_b_q, cur_o_q;
  logic [28:0] rem_beats_q;
  logic [1:0]  err_q;

  // 仅锁存 ADD_S8 实际需要的标量配置字段
  logic signed [31:0] mul_s0_q, mul_s1_q, mul_s2_q;
  logic signed [8:0]  in1_off_q, in2_off_q;
  logic signed [7:0]  out_off_q, act_min_q, act_max_q;
  logic [5:0]         s0_shift_q, s1_shift_q, s2_shift_q;

  // 8 拍块参数与 2×8 组子批交错调度状态
  logic [3:0]  n_beats_q;
  logic [4:0]  n_groups_q;
  logic [3:0]  beat_q;
  logic        sb_q;       // 当前子批号 0..1（每批 8 组 = 32B）
  logic [1:0]  phase_q;    // 0: S0, 1: S1, 2: S2
  logic [2:0]  slot_q;     // 子批内组号 0..7

  // 8 级轻量流水线跟踪移位寄存器（对齐 vec_requant 7 拍 rounded / 8 拍 s8 延迟）
  logic [7:0]  pipe_vld_q;
  logic [1:0]  pipe_ph_q   [0:7];
  logic        pipe_sb_q   [0:7];
  logic [2:0]  pipe_slot_q [0:7];

  // 极致紧凑缓存：buf_a(8x64b) 原地复用为输出缓冲，buf_b(8x64b)，buf_acc(8x128b 1D 展平映射 RAM32M)
  // 单读口复用 buf_a，削减重复读多路器与 1024b 累加器触发器。
  logic [31:0]                buf_a_lo [0:CHUNK_BEATS-1];
  logic [31:0]                buf_a_hi [0:CHUNK_BEATS-1];
  logic [31:0]                buf_b_lo [0:CHUNK_BEATS-1];
  logic [31:0]                buf_b_hi [0:CHUNK_BEATS-1];
  logic [p_add_lanes*32-1:0]  buf_acc  [0:SUB_GROUPS-1];
  // 提前 1 拍预读 buf_acc[pipe_slot_q[5]]，彻底切断 RAM/MUX -> 32-bit 加法器关键路径
  logic signed [31:0]         acc_wb_rd_q [p_add_lanes];

  // 1 拍 vec_requant 输出边界寄存器（与 vector_engine 严格一致；偏移缩窄至 8-bit 有符号）
  logic               vec_add_en_q;
  logic               vec_add_valid_q;
  logic signed [31:0] vec_add_value_q [p_add_lanes];
  logic signed [31:0] vec_add_mul_q;
  logic [5:0]         vec_add_shift_q;
  logic signed [7:0]  vec_add_offset_q;

  // 4KB 边界与剩余拍数裁剪（仅在末 64B 做 3-bit 减法，极浅组合深度）
  logic [3:0] a_room_c, b_room_c, o_room_c, ab_room_c, min_room_c;
  logic [3:0] n_beats_c;
  always_comb begin
    a_room_c   = (&cur_a_q[11:6]) ? (4'd8 - {1'b0, cur_a_q[5:3]}) : 4'd8;
    b_room_c   = (&cur_b_q[11:6]) ? (4'd8 - {1'b0, cur_b_q[5:3]}) : 4'd8;
    o_room_c   = (&cur_o_q[11:6]) ? (4'd8 - {1'b0, cur_o_q[5:3]}) : 4'd8;
    ab_room_c  = (a_room_c < b_room_c) ? a_room_c : b_room_c;
    min_room_c = (ab_room_c < o_room_c) ? ab_room_c : o_room_c;
    n_beats_c  = (!(|rem_beats_q[28:4]) && (rem_beats_q[3:0] < min_room_c)) ?
                 rem_beats_q[3:0] : min_room_c;
  end

  // ST_RUN 发射与 ST_RUN/ST_DRAIN 写回控制
  wire in_run      = (st_q == ST_RUN);
  wire in_active   = (st_q == ST_RUN) || (st_q == ST_DRAIN);
  wire [3:0] grp_idx    = {sb_q, slot_q};
  wire grp_in_rng       = ({1'b0, grp_idx} < n_groups_q);
  wire launch_s0        = in_run && (phase_q == 2'd0) && grp_in_rng;
  wire launch_s1        = in_run && (phase_q == 2'd1) && grp_in_rng;
  wire launch_s2        = in_run && (phase_q == 2'd2) && grp_in_rng;
  wire launch_any       = launch_s0 || launch_s1 || launch_s2;

  wire wb_s0 = in_active && pipe_vld_q[6] && (pipe_ph_q[6] == 2'd0);
  wire wb_s1 = in_active && pipe_vld_q[6] && (pipe_ph_q[6] == 2'd1);
  wire wb_s2 = in_active && pipe_vld_q[7] && (pipe_ph_q[7] == 2'd2);

  wire [2:0]  rd_beat_idx = {sb_q, slot_q[2:1]};
  // ST_WR_DATA 与 ST_RUN 互斥，合并 buf_a 读地址为单一读口
  wire [2:0]  buf_a_raddr = (st_q == ST_WR_DATA) ? beat_q[2:0] : rd_beat_idx;
  wire [31:0] buf_a_lo_rd = buf_a_lo[buf_a_raddr];
  wire [31:0] buf_a_hi_rd = buf_a_hi[buf_a_raddr];
  wire [31:0] raw_a_half  = slot_q[0] ? buf_a_hi_rd : buf_a_lo_rd;
  wire [31:0] raw_b_half  = slot_q[0] ? buf_b_hi[rd_beat_idx] : buf_b_lo[rd_beat_idx];
  wire [2:0]  wb_s2_beat  = {pipe_sb_q[7], pipe_slot_q[7][2:1]};
  wire        wb_s2_hi    = pipe_slot_q[7][0];
  wire [2:0]  wb_acc_idx  = pipe_slot_q[6];
  wire [2:0]  pre_acc_idx = pipe_slot_q[5];

  wire [p_add_lanes*32-1:0] acc_rd_vec  = buf_acc[slot_q];
  wire [p_add_lanes*32-1:0] acc_pre_vec = buf_acc[pre_acc_idx];
  wire                      wb_acc_en   = wb_s0 || wb_s1;
  logic [p_add_lanes*32-1:0] wb_acc_data;

  logic signed [31:0] add_val_d [p_add_lanes];
  logic [31:0]        wb_out_half;

  for (genvar lane = 0; lane < p_add_lanes; lane++) begin : g_burst_lanes
    wire signed [7:0]  a_byte   = $signed(raw_a_half[8*lane +: 8]);
    wire signed [7:0]  b_byte   = $signed(raw_b_half[8*lane +: 8]);
    // S0 与 S1 阶段互斥，每通道复用单一 9 位偏移加法器并把 32 位 3:1 多路器缩为 2:1。
    wire signed [7:0]  ab_byte  = (phase_q == 2'd0) ? a_byte : b_byte;
    wire signed [8:0]  ab_off_i = (phase_q == 2'd0) ? in1_off_q : in2_off_q;
    wire signed [8:0]  ab_off   = $signed({ab_byte[7], ab_byte}) + ab_off_i;
    wire signed [31:0] acc_rd   = $signed(acc_rd_vec[32*lane +: 32]);
    assign add_val_d[lane] = phase_q[1] ? acc_rd : {{23{ab_off[8]}}, ab_off};
    assign wb_acc_data[32*lane +: 32] = wb_s0 ? i_vec_add_rounded[lane]
                                              : (acc_wb_rd_q[lane] + i_vec_add_rounded[lane]);
    assign wb_out_half[8*lane +: 8] = i_vec_add_s8[lane];
    assign o_vec_add_value[lane]    = vec_add_value_q[lane];
  end

  wire [7:0] burst_len_m1 = {4'd0, n_beats_q} - 8'd1;

  // DMA 与顶层端口输出
  assign o_ready            = (st_q == ST_IDLE);
  assign o_done_valid       = (st_q == ST_DONE);
  assign o_error            = err_q;
  assign o_dma_cfg_valid    = (st_q == ST_CFG);

  assign o_rd_req           = (st_q == ST_RD_A_REQ) || (st_q == ST_RD_B_REQ);
  assign o_rd_start         = o_rd_req && i_rd_granted;
  assign o_rd_base_addr     = (st_q == ST_RD_A_REQ) ? cur_a_q : cur_b_q;
  assign o_rd_row_stride    = {25'd0, n_beats_q, 3'b000};
  assign o_rd_rows_to_read  = 32'd1;
  assign o_rd_valid_cols    = {25'd0, n_beats_q, 3'b000};
  assign o_rd_burst_len_m1  = burst_len_m1;
  assign o_rd_use_16bits    = 1'b0;

  assign o_wr_req           = (st_q == ST_WR_REQ);
  assign o_wr_start         = o_wr_req && i_wr_granted;
  assign o_wr_base_addr     = cur_o_q;
  assign o_wr_rows_to_write = 32'd1;
  assign o_wr_burst_len_m1  = burst_len_m1;
  assign o_src_wdata        = {buf_a_hi_rd, buf_a_lo_rd};
  assign o_src_wmask        = {(p_bus_width/8){1'b1}};
  assign o_src_wvalid       = (st_q == ST_WR_DATA);

  assign o_vec_add_en         = vec_add_en_q;
  assign o_vec_add_valid      = vec_add_valid_q;
  assign o_vec_add_s16        = 1'b0;
  assign o_vec_add_multiplier = vec_add_mul_q;
  assign o_vec_add_shift      = vec_add_shift_q;
  assign o_vec_add_offset     = {{24{vec_add_offset_q[7]}}, vec_add_offset_q};
  assign o_vec_add_min        = {{24{act_min_q[7]}}, act_min_q};
  assign o_vec_add_max        = {{24{act_max_q[7]}}, act_max_q};

  // 子批结束判断（最多 2 个子批：sb=0 覆盖 0..7，sb=1 覆盖 8..15）
  wire last_sb = sb_q || (n_groups_q <= 5'd8);

  // 仅对控制状态机与有效标志保留异步复位，消除 280+ 纯数据/配置寄存器的 FDCE 与复位扇出
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q            <= ST_IDLE;
      err_q           <= 2'b00;
      vec_add_en_q    <= 1'b0;
      vec_add_valid_q <= 1'b0;
      pipe_vld_q      <= 8'd0;
    end else begin
      vec_add_en_q    <= in_run || ((st_q == ST_DRAIN) && (|pipe_vld_q[6:0]));
      vec_add_valid_q <= launch_any;
      pipe_vld_q      <= in_active ? {pipe_vld_q[6:0], launch_any} : 8'd0;

      case (st_q)
        ST_IDLE: begin
          if (i_start) begin
            err_q <= 2'b00;
            st_q  <= ST_CFG;
          end
        end

        ST_CFG: begin
          if (i_dma_cfg_ready) begin
            st_q <= ST_PREP;
          end
        end

        ST_PREP: begin
          st_q <= ST_RD_A_REQ;
        end

        ST_RD_A_REQ: begin
          if (i_rd_granted) begin
            st_q <= ST_RD_A_WT;
          end
        end

        ST_RD_A_WT: begin
          if (i_rd_done) begin
            if (i_rd_error) begin
              err_q <= 2'b10;
              st_q  <= ST_DONE;
            end else begin
              st_q <= ST_RD_B_REQ;
            end
          end
        end

        ST_RD_B_REQ: begin
          if (i_rd_granted) begin
            st_q <= ST_RD_B_WT;
          end
        end

        ST_RD_B_WT: begin
          if (i_rd_done) begin
            if (i_rd_error) begin
              err_q <= 2'b10;
              st_q  <= ST_DONE;
            end else begin
              pipe_vld_q <= 8'd0;
              st_q       <= ST_RUN;
            end
          end
        end

        ST_RUN: begin
          if ((slot_q == 3'd7) && (phase_q == 2'd2) && last_sb) begin
            st_q <= ST_DRAIN;
          end
        end

        ST_DRAIN: begin
          if (pipe_vld_q[6:0] == 7'd0) begin
            st_q <= ST_WR_REQ;
          end
        end

        ST_WR_REQ: begin
          if (i_wr_granted) begin
            st_q <= ST_WR_DATA;
          end
        end

        ST_WR_DATA: begin
          if (i_src_wready && ((beat_q + 4'd1) == n_beats_q)) begin
            st_q <= ST_WR_WT;
          end
        end

        ST_WR_WT: begin
          if (i_wr_done) begin
            if (i_wr_error) begin
              err_q <= 2'b10;
              st_q  <= ST_DONE;
            end else if (rem_beats_q <= {25'd0, n_beats_q}) begin
              st_q  <= ST_DONE;
            end else begin
              st_q  <= ST_PREP;
            end
          end
        end

        ST_DONE: begin
          if (i_done_ready) begin
            st_q <= ST_IDLE;
          end
        end

        default: st_q <= ST_IDLE;
      endcase
    end
  end

  // 纯数据/配置/计数器与紧凑型缓存写端口（无异步复位，ASIC 省面积、FPGA 映射 FDRE/RAM32M）
  always_ff @(posedge clk) begin
    if ((st_q == ST_IDLE) && i_start) begin
      cur_a_q     <= i_cfg.input_base;
      cur_b_q     <= i_cfg.rhs_base;
      cur_o_q     <= i_cfg.output_base;
      rem_beats_q <= i_cfg.length[31:3];
      mul_s0_q    <= i_cfg.add.input1_multiplier;
      mul_s1_q    <= i_cfg.add.input2_multiplier;
      mul_s2_q    <= i_cfg.add.output_multiplier;
      in1_off_q   <= i_cfg.add.input1_offset[8:0];
      in2_off_q   <= i_cfg.add.input2_offset[8:0];
      out_off_q   <= i_cfg.output_offset[7:0];
      act_min_q   <= i_cfg.activation_min[7:0];
      act_max_q   <= i_cfg.activation_max[7:0];
      s0_shift_q  <= 6'(31 - i_cfg.add.input1_shift - i_cfg.add.left_shift);
      s1_shift_q  <= 6'(31 - i_cfg.add.input2_shift - i_cfg.add.left_shift);
      s2_shift_q  <= 6'(31 - i_cfg.add.output_shift);
    end else if ((st_q == ST_WR_WT) && i_wr_done && !i_wr_error && (rem_beats_q > {25'd0, n_beats_q})) begin
      cur_a_q     <= cur_a_q + {25'd0, n_beats_q, 3'b000};
      cur_b_q     <= cur_b_q + {25'd0, n_beats_q, 3'b000};
      cur_o_q     <= cur_o_q + {25'd0, n_beats_q, 3'b000};
      rem_beats_q <= rem_beats_q - {25'd0, n_beats_q};
    end

    if (st_q == ST_PREP) begin
      n_beats_q  <= n_beats_c;
      n_groups_q <= {n_beats_c, 1'b0};
    end

    if (((st_q == ST_RD_A_REQ) && i_rd_granted) ||
        ((st_q == ST_RD_B_REQ) && i_rd_granted) ||
        ((st_q == ST_DRAIN) && (pipe_vld_q[6:0] == 7'd0)) ||
        ((st_q == ST_WR_REQ) && i_wr_granted)) begin
      beat_q <= 4'd0;
    end else if ((((st_q == ST_RD_A_WT) || (st_q == ST_RD_B_WT)) && i_rd_raw_valid) ||
                 ((st_q == ST_WR_DATA) && i_src_wready && ((beat_q + 4'd1) != n_beats_q))) begin
      beat_q <= beat_q + 4'd1;
    end

    if ((st_q == ST_RD_B_WT) && i_rd_done && !i_rd_error) begin
      sb_q    <= 1'b0;
      phase_q <= 2'd0;
      slot_q  <= 3'd0;
    end else if (st_q == ST_RUN) begin
      if (slot_q == 3'd7) begin
        slot_q <= 3'd0;
        if (phase_q == 2'd2) begin
          phase_q <= 2'd0;
          if (!last_sb) begin
            sb_q <= 1'b1;
          end
        end else begin
          phase_q <= phase_q + 2'd1;
        end
      end else begin
        slot_q <= slot_q + 3'd1;
      end
    end

    if ((st_q == ST_RD_A_WT) && i_rd_raw_valid) begin
      buf_a_lo[beat_q[2:0]] <= i_rd_raw_data[31:0];
      buf_a_hi[beat_q[2:0]] <= i_rd_raw_data[63:32];
    end else if (wb_s2) begin
      if (!wb_s2_hi) begin
        buf_a_lo[wb_s2_beat] <= wb_out_half;
      end else begin
        buf_a_hi[wb_s2_beat] <= wb_out_half;
      end
    end

    if ((st_q == ST_RD_B_WT) && i_rd_raw_valid) begin
      buf_b_lo[beat_q[2:0]] <= i_rd_raw_data[31:0];
      buf_b_hi[beat_q[2:0]] <= i_rd_raw_data[63:32];
    end

    if (in_active) begin
      pipe_ph_q[0]   <= phase_q;
      pipe_sb_q[0]   <= sb_q;
      pipe_slot_q[0] <= slot_q;
      for (int p = 1; p < 8; p++) begin
        pipe_ph_q[p]   <= pipe_ph_q[p-1];
        pipe_sb_q[p]   <= pipe_sb_q[p-1];
        pipe_slot_q[p] <= pipe_slot_q[p-1];
      end
      // 提前 1 拍预读 buf_acc[pipe_slot_q[5]]，消除 wb_s1 路径上的 RAM 读延迟
      for (int lane_i = 0; lane_i < p_add_lanes; lane_i++) begin
        acc_wb_rd_q[lane_i] <= $signed(acc_pre_vec[32*lane_i +: 32]);
      end
    end

    if (in_run) begin
      vec_add_mul_q    <= (phase_q == 2'd0) ? mul_s0_q :
                          (phase_q == 2'd1) ? mul_s1_q : mul_s2_q;
      vec_add_shift_q  <= (phase_q == 2'd0) ? s0_shift_q :
                          (phase_q == 2'd1) ? s1_shift_q : s2_shift_q;
      vec_add_offset_q <= (phase_q == 2'd2) ? out_off_q : 8'sd0;
      for (int lane_i = 0; lane_i < p_add_lanes; lane_i++) begin
        vec_add_value_q[lane_i] <= add_val_d[lane_i];
      end
    end

    if (wb_acc_en) begin
      buf_acc[wb_acc_idx] <= wb_acc_data;
    end
  end
endmodule

module vector_subsystem #(
  parameter bit p_vector_capable = 1'b1,
  parameter int p_tile = 16,
  parameter int p_bus_width = 64,
  parameter int p_dma_size = 4 * p_tile,
  parameter int p_ia_data_width = 16,
  parameter int p_pe_count = (p_tile < 16) ? p_tile : 16,
  parameter int p_add_lanes = p_pe_count,
  parameter int p_window_lanes = (p_pe_count >= 16) ? 16 : (p_bus_width / 8),
  parameter bit p_shared_storage_enable = 1'b0,
  parameter int p_shared_storage_addr_width = 12,
  parameter int p_max_taps = 49,
  parameter int p_pool_max_taps = 256,
  parameter bit p_enable_s16_spatial = 1'b1,
  parameter int p_s16_channels = 16,
  parameter bit p_use_external_scalar_requant = 1'b1,
  parameter bit ENABLE_ADD_S8_BURST = 1'b0
) (
  input wire clk,
  input wire rst_n,
  input wire core_rst_n,

  // 配置、启停与状态接口
  input wire i_start,
  input wire vector_engine_pkg::vector_engine_cfg_t i_cfg,
  input wire i_done_ready,
  input wire i_task_done_fire,
  input wire i_s16_spatial_allowed,
  input wire i_run_vector,
  input wire i_abort_pending,
  input wire i_dma_idle,
  input wire i_dma_bus_error,
  input wire i_raw_storage_error,
  input wire i_ps_store_idle,
  input wire i_ps_ram_active,
  output wire o_ready,
  output wire o_done_valid,
  output wire [1:0] o_error,
  output wire o_s16_any,
  output wire o_s16_drain_busy,
  output wire o_s16_range_event,
  output wire o_s16_bus_event,
  output wire o_s16_bridge_idle,

  // 共享 S16 标量量化器接口（对接 npu_output_pipeline）
  output wire o_s16_quant_req_valid,
  input wire i_s16_quant_req_ready,
  output wire [4:0] o_s16_quant_req_tag,
  output wire signed [63:0] o_s16_quant_req_acc,
  output wire signed [31:0] o_s16_quant_req_multiplier,
  output wire signed [6:0] o_s16_quant_req_shift,
  output wire signed [15:0] o_s16_quant_req_min,
  output wire signed [15:0] o_s16_quant_req_max,
  input wire i_s16_quant_rsp_valid,
  output wire o_s16_quant_rsp_ready,
  input wire [4:0] i_s16_quant_rsp_tag,
  input wire signed [15:0] i_s16_quant_rsp_data,
  input wire i_s16_quant_rsp_error,
  output wire o_s16_quant_flush,
  input wire i_s16_quant_idle,

  // 并行 DW 量化器接口（对接 npu_output_pipeline）
  output wire o_dw_quant_req_valid,
  input wire i_dw_quant_req_ready,
  output wire o_dw_quant_req_tag,
  output wire signed [31:0] o_dw_quant_req_accumulator [p_tile],
  output wire signed [31:0] o_dw_quant_req_multiplier [p_tile],
  output wire [5:0] o_dw_quant_req_right [p_tile],
  output wire [p_tile-1:0] o_dw_quant_req_mask,
  output wire signed [31:0] o_dw_quant_req_offset,
  output wire signed [31:0] o_dw_quant_req_minimum,
  output wire signed [31:0] o_dw_quant_req_maximum,
  output wire [31:0] o_dw_quant_req_address,
  output wire [4:0] o_dw_quant_req_count,
  input wire i_dw_quant_rsp_valid,
  input wire i_dw_quant_rsp_tag,

  // 统一权重与部分和 SRAM 接口（对接 vector_shared_store）
  output wire o_weight_read_en,
  output wire [p_shared_storage_addr_width-1:0] o_weight_read_addr,
  input wire i_weight_read_valid,
  input wire [127:0] i_weight_read_data,
  output wire o_weight_write_en,
  output wire [p_shared_storage_addr_width-1:0] o_weight_write_addr,
  output wire [127:0] o_weight_write_data,
  output wire [15:0] o_weight_write_mask,
  output wire o_ps_read_en,
  output wire [p_shared_storage_addr_width-1:0] o_ps_read_addr,
  input wire i_ps_read_valid,
  input wire [511:0] i_ps_read_data,
  output wire o_ps_write_en,
  output wire [p_shared_storage_addr_width-1:0] o_ps_write_addr,
  output wire [511:0] o_ps_write_data,

  // 统一 DMA 配置接口
  output wire o_dma_cfg_valid,
  input wire i_dma_cfg_ready,
  output wire o_dma_conv_enable,
  output wire o_dma_range_enable,
  output wire conv_im2col_pkg::conv_cfg_t o_dma_conv_cfg,
  output wire [31:0] o_dma_range_base [4],
  output wire [32:0] o_dma_range_end [4],

  // 统一 Window 读取接口
  output wire o_win_req_valid,
  input wire i_win_req_ready,
  output wire [31:0] o_win_req_p0,
  output wire [31:0] o_win_req_q0,
  output wire [$clog2(p_tile+1)-1:0] o_win_req_cols,
  output wire [1:0] o_win_req_tag,
  input wire i_win_rsp_valid,
  output wire o_win_rsp_ready,
  input wire [1:0] i_win_rsp_tag,
  input wire [$clog2(p_tile)-1:0] i_win_rsp_col,
  input wire signed [15:0] i_win_rsp_data [p_window_lanes],
  input wire [p_window_lanes-1:0] i_win_rsp_mask,
  input wire i_win_rsp_last,
  input wire i_win_rsp_error,
  input wire i_win_busy,

  // 统一 DMA 读接口
  output wire o_dw_rd_req,
  output wire o_dw_rd_start,
  input wire i_dw_rd_granted,
  output wire [31:0] o_dw_rd_base_addr,
  output wire [31:0] o_dw_rd_row_stride,
  output wire [31:0] o_dw_rd_rows_to_read,
  output wire [31:0] o_dw_rd_valid_cols,
  output wire [7:0] o_dw_rd_burst_len_m1,
  output wire o_dw_rd_use_16bits,
  input wire i_dw_rd_busy,
  input wire i_dw_rd_done,
  input wire i_dw_rd_error,
  input wire signed [p_ia_data_width-1:0] i_dw_rd_data [p_bus_width/8],
  input wire i_dw_rd_valid [p_bus_width/8],
  input wire [$clog2(p_dma_size)-1:0] i_dw_rd_col_base,
  input wire [p_bus_width-1:0] i_dw_rd_raw_data,
  input wire i_dw_rd_raw_valid,

  // 统一 DMA 写接口
  output wire o_dw_wr_req,
  output wire o_dw_wr_start,
  input wire i_dw_wr_granted,
  output wire [31:0] o_dw_wr_base_addr,
  output wire [31:0] o_dw_wr_rows_to_write,
  output wire [7:0] o_dw_wr_burst_len_m1,
  output wire [p_bus_width-1:0] o_dw_src_wdata,
  output wire [p_bus_width/8-1:0] o_dw_src_wmask,
  output wire o_dw_src_wvalid,
  input wire i_dw_src_wready,
  input wire i_dw_wr_busy,
  input wire i_dw_wr_done,
  input wire i_dw_wr_error,

  // LCV-QZO / ORCA-QZO 复用接口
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
  input wire [p_tile-1:0] i_zo_lfsr_z,
  input wire [7:0] i_zo_sr_rand8,
  output wire o_zo_lfsr_step,
  output wire [4:0] o_zo_clz_k,
  output wire [31:0] o_zo_l1_abs_acc,
  output wire o_vec_scalar_en,
  output wire o_vec_scalar_shift_only,
  output wire signed [31:0]      o_vec_scalar_value,
  output wire signed [31:0]      o_vec_scalar_multiplier,
  output wire [5:0]              o_vec_scalar_shift,
  output wire o_vec_scalar_sr_en,
  output wire [7:0]              o_vec_scalar_sr_rand8,
  output wire signed [31:0]      o_vec_scalar_offset,
  output wire signed [31:0]      o_vec_scalar_min,
  output wire signed [31:0]      o_vec_scalar_max,
  input wire signed [63:0] i_vec_scalar_product,
  input wire signed [7:0]  i_vec_scalar_floor_s8,
  input wire signed [7:0]  i_vec_scalar_shift_rounded_s8,
  input wire signed [7:0]  i_vec_scalar_clamped_s8,
  output wire o_vec_add_en,
  output wire o_vec_add_valid,
  output wire o_vec_add_s16,
  output wire signed [31:0] o_vec_add_value [p_add_lanes],
  output wire signed [31:0] o_vec_add_multiplier,
  output wire [5:0]         o_vec_add_shift,
  output wire signed [31:0] o_vec_add_offset,
  output wire signed [31:0] o_vec_add_min,
  output wire signed [31:0] o_vec_add_max,
  input wire signed [31:0]  i_vec_add_rounded [p_add_lanes],
  input wire signed [7:0]   i_vec_add_s8      [p_add_lanes],
  input wire signed [15:0]  i_vec_add_s16     [p_add_lanes]
);
  localparam int p_bus_bytes = p_bus_width / 8;

  // S16 模式与偏置加载状态（p_enable_s16_spatial 门控）
  logic s16_dw_mode_q;
  logic s16_pool_mode_q;
  logic s16_bias_absent_q;
  logic [8:0] s16_bias_offset_q;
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
  logic signed [31:0] s16_snapshot_word;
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
      logic [7:0] s16_bias_expected_q;
      logic s16_ps_ram_recent_q;
      // 16 通道×8B 最大偏移为 128B，采用 9 位饱和偏移计数器（上限 256B）替代 32 位加/比较器。
      wire [8:0] s16_bias_offset_next = s16_bias_offset_q[8] ?
          s16_bias_offset_q : (s16_bias_offset_q + 9'(p_bus_bytes));

      // 寄存 s16 后端粘滞错误反馈，切断 abort_pending -> s16_backend -> vec_requant -> engine_storage_error -> shared_storage 组合链。
      always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
          s16_backend_error_q <= 1'b0;
        end else begin
          s16_backend_error_q <= s16_any && (s16_range_error || s16_bus_error);
        end
      end

      // 任务类型与偏置控制标志保留异步复位（rst_n 域）。
      always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          s16_dw_mode_q           <= 1'b0;
          s16_pool_mode_q         <= 1'b0;
          s16_bias_absent_q       <= 1'b1;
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
            s16_bias_done_q         <= 1'b0;
            s16_bias_length_fault_q <= 1'b0;
            s16_bias_active_q       <= 1'b1;
          end else if (s16_bias_valid && s16_bias_active_q) begin
            if (s16_bias_offset_next > {1'b0, s16_bias_expected_q}) begin
              s16_bias_length_fault_q <= 1'b1;
            end
          end

          if (s16_bias_done_event) begin
            s16_bias_active_q <= 1'b0;
            if (s16_bias_error ||
                ((s16_bias_valid ? s16_bias_offset_next : s16_bias_offset_q) != {1'b0, s16_bias_expected_q})) begin
              s16_bias_length_fault_q <= 1'b1;
            end else begin
              s16_bias_done_q <= 1'b1;
            end
          end else if (i_abort_pending && i_dma_idle) begin
            s16_bias_active_q <= 1'b0;
          end
        end
      end

      // 偏置字节偏移与期望字节数在 s16_bias_start 时同步装载，无需异步复位。
      always_ff @(posedge clk) begin
        if (s16_bias_start) begin
          s16_bias_offset_q   <= 9'd0;
          s16_bias_expected_q <= {s16_snapshot_count, 3'b000};
        end else if (s16_bias_valid && s16_bias_active_q) begin
          s16_bias_offset_q <= s16_bias_offset_next;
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

      // vector_engine 在 p_defer_bias_add=1 时忽略 i_s16_bias，仅后端按单通道索引读取 s16_loaded_bias。
      assign s16_bias_data = '0;
    end else begin : g_no_s16_ctrl_regs
      assign s16_dw_mode_q           = 1'b0;
      assign s16_pool_mode_q         = 1'b0;
      assign s16_bias_absent_q       = 1'b1;
      assign s16_bias_offset_q       = 9'd0;
      assign s16_bias_done_q         = 1'b0;
      assign s16_bias_length_fault_q = 1'b0;
      assign s16_bias_active_q       = 1'b0;
      assign s16_backend_error_q     = 1'b0;
      assign s16_ps_drain_ready_q    = 1'b0;
      assign s16_bias_data           = '0;
    end
  endgenerate

  // S8 与 S16 均已采用直出快照寄存，不再经由共享 PS SRAM 往返读写，消除 512-bit 写数据多路器。
  assign o_ps_read_en    = 1'b0;
  assign o_ps_write_en   = 1'b0;
  assign o_ps_read_addr  = '0;
  assign o_ps_write_addr = '0;
  assign o_ps_write_data = '0;
  wire _unused_ps_mux = &{1'b0, backend_ps_read_en, backend_ps_write_en, backend_ps_read_addr,
      backend_ps_write_addr, backend_ps_write_data, engine_ps_read_en, engine_ps_write_en, engine_ps_write_data};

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
      logic               backend_quant_req_valid;
      logic               backend_quant_req_ready;
      logic signed [63:0] backend_quant_req_acc;
      logic [4:0]         backend_quant_req_tag;
      logic signed [31:0] backend_quant_req_multiplier;
      logic signed [6:0]  backend_quant_req_shift;
      logic signed [15:0] backend_quant_req_min, backend_quant_req_max;
      logic               backend_quant_flush;
      logic signed [63:0] s16_rd_bias;

      s16_bias_loader #(
        .p_channels     (p_s16_channels),
        .p_bus_width    (p_bus_width),
        .p_indexed_read (1'b1)
      ) u_s16_bias (
        .clk            (clk),
        .rst_n          (core_rst_n),
        .i_flush        (s16_flush),
        .i_start        (s16_bias_start),
        .i_bias_present (1'b1),
        .i_active       (s16_snapshot_count),
        .i_valid        (s16_bias_valid),
        .i_byte_offset  ({23'd0, s16_bias_offset_q}),
        .i_data         (i_dw_rd_raw_data),
        .i_error        (s16_bias_done_event && s16_bias_error),
        .i_rd_index     (backend_quant_req_tag[3:0]),
        .o_ready        (s16_bias_ready),
        .o_fault        (s16_bias_fault),
        .o_rd_bias      (s16_rd_bias),
        .o_bias         (s16_loaded_bias)
      );

      // 延迟 64 位偏置累加并单级寄存出口：切断 channel_reg -> 64-bit CARRY4 -> vec_requant 跨模块关键路径。
      wire signed [63:0]  backend_quant_req_acc_sum = backend_quant_req_acc +
          (s16_bias_absent_q ? 64'sd0 : s16_rd_bias);

      logic               s16_qreq_valid_q;
      logic [4:0]         s16_qreq_tag_q;
      logic signed [63:0] s16_qreq_acc_q;
      logic signed [31:0] s16_qreq_mul_q;
      logic signed [6:0]  s16_qreq_shift_q;
      logic signed [15:0] s16_qreq_min_q, s16_qreq_max_q;

      assign backend_quant_req_ready = !s16_qreq_valid_q || i_s16_quant_req_ready;
      always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
          s16_qreq_valid_q <= 1'b0;
        end else if (backend_quant_flush) begin
          s16_qreq_valid_q <= 1'b0;
        end else if (backend_quant_req_ready) begin
          s16_qreq_valid_q <= backend_quant_req_valid;
        end
      end
      always_ff @(posedge clk) begin
        if (backend_quant_req_valid && backend_quant_req_ready) begin
          s16_qreq_tag_q   <= backend_quant_req_tag;
          s16_qreq_acc_q   <= backend_quant_req_acc_sum;
          s16_qreq_mul_q   <= backend_quant_req_multiplier;
          s16_qreq_shift_q <= backend_quant_req_shift;
          s16_qreq_min_q   <= backend_quant_req_min;
          s16_qreq_max_q   <= backend_quant_req_max;
        end
      end

      assign o_s16_quant_req_valid      = s16_qreq_valid_q;
      assign o_s16_quant_req_tag        = s16_qreq_tag_q;
      assign o_s16_quant_req_acc        = s16_qreq_acc_q;
      assign o_s16_quant_req_multiplier = s16_qreq_mul_q;
      assign o_s16_quant_req_shift      = s16_qreq_shift_q;
      assign o_s16_quant_req_min        = s16_qreq_min_q;
      assign o_s16_quant_req_max        = s16_qreq_max_q;
      assign o_s16_quant_flush          = backend_quant_flush;

      s16_dw_backend #(
        .p_bus_width      (p_bus_width),
        .p_addr_width     (p_shared_storage_addr_width),
        .p_channels       (p_s16_channels),
        .p_defer_bias_add (1'b1)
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
        .i_snapshot_word        (s16_snapshot_word),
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
        .o_quant_req_valid      (backend_quant_req_valid),
        .i_quant_req_ready      (backend_quant_req_ready),
        .o_quant_req_tag        (backend_quant_req_tag),
        .o_quant_req_acc        (backend_quant_req_acc),
        .o_quant_req_multiplier (backend_quant_req_multiplier),
        .o_quant_req_shift      (backend_quant_req_shift),
        .o_quant_req_min        (backend_quant_req_min),
        .o_quant_req_max        (backend_quant_req_max),
        .i_quant_rsp_valid      (i_s16_quant_rsp_valid),
        .o_quant_rsp_ready      (o_s16_quant_rsp_ready),
        .i_quant_rsp_tag        (i_s16_quant_rsp_tag),
        .i_quant_rsp_data       (i_s16_quant_rsp_data),
        .i_quant_rsp_error      (i_s16_quant_rsp_error),
        .o_quant_flush          (backend_quant_flush),
        .i_quant_idle           (i_s16_quant_idle && !s16_qreq_valid_q),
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
        s16_snapshot_data, s16_snapshot_word, s16_snapshot_valid, s16_snapshot_count, s16_snapshot_address,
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

      logic eng_ready, eng_done_valid, eng_dma_cfg_valid, eng_dma_conv_en, eng_dma_range_en;
      logic [1:0] eng_error;
      logic eng_rd_req, eng_rd_start, eng_rd_use_16bits;
      logic [31:0] eng_rd_base_addr, eng_rd_row_stride, eng_rd_rows_to_read, eng_rd_valid_cols;
      logic [7:0] eng_rd_burst_len_m1;
      logic eng_wr_req, eng_wr_start, eng_src_wvalid;
      logic [31:0] eng_wr_base_addr, eng_wr_rows_to_write;
      logic [7:0] eng_wr_burst_len_m1;
      logic [p_bus_width-1:0] eng_src_wdata;
      logic [p_bus_bytes-1:0] eng_src_wmask;
      logic eng_vec_add_en, eng_vec_add_valid, eng_vec_add_s16;
      logic signed [31:0] eng_vec_add_value [p_add_lanes];
      logic signed [31:0] eng_vec_add_multiplier, eng_vec_add_offset, eng_vec_add_min, eng_vec_add_max;
      logic [5:0] eng_vec_add_shift;
      logic add_burst_eligible_q;
      logic ab_ready;

      if (ENABLE_ADD_S8_BURST) begin : g_add_s8_burst
      // 64-bit AXI / 4 通道对齐 ADD_S8 突发快路径资格判定（不满足时 100% 透传原 vector_engine）
      // 采用 21-bit |O-A|、|O-B| >= len 的紧凑充分判据（限定 <16MB 张量与非高位地址），
      // 相比 3 组 30-bit 加法 + 4 组 30-bit 比较，ASIC 组合面积减半、深度显著降低。
      wire addb_len_ok   = (i_cfg.length[31:24] == 8'd0) && (|i_cfg.length[23:4]) && (i_cfg.length[2:0] == 3'd0);
      wire addb_no_ovf   = !(&i_cfg.input_base[31:24]) && !(&i_cfg.rhs_base[31:24]) && !(&i_cfg.output_base[31:24]);
      // 单次高位差与有符号 22 位差替代重复加/减/比较器，减少 4 个 8 位加法器与 2 个 21 位比较器。
      wire [7:0]  addb_oa_hi_diff = i_cfg.output_base[31:24] - i_cfg.input_base[31:24];
      wire [7:0]  addb_ob_hi_diff = i_cfg.output_base[31:24] - i_cfg.rhs_base[31:24];
      wire        addb_oa_same    = (addb_oa_hi_diff == 8'd0);
      wire        addb_ob_same    = (addb_ob_hi_diff == 8'd0);
      wire [21:0] addb_oa_diff    = {1'b0, i_cfg.output_base[23:3]} - {1'b0, i_cfg.input_base[23:3]};
      wire [21:0] addb_ob_diff    = {1'b0, i_cfg.output_base[23:3]} - {1'b0, i_cfg.rhs_base[23:3]};
      wire [20:0] addb_oa_abs     = addb_oa_diff[21] ? (-addb_oa_diff[20:0]) : addb_oa_diff[20:0];
      wire [20:0] addb_ob_abs     = addb_ob_diff[21] ? (-addb_ob_diff[20:0]) : addb_ob_diff[20:0];
      wire addb_no_olp = (((addb_oa_hi_diff != 8'd0) && (addb_oa_hi_diff != 8'd1) && (addb_oa_hi_diff != 8'hFF)) ||
                          (addb_oa_same && (addb_oa_abs >= i_cfg.length[23:3]))) &&
                         (((addb_ob_hi_diff != 8'd0) && (addb_ob_hi_diff != 8'd1) && (addb_ob_hi_diff != 8'hFF)) ||
                          (addb_ob_same && (addb_ob_abs >= i_cfg.length[23:3])));
      wire addb_s1_ok  = ((!(|i_cfg.add.input1_shift[31:5])) && (i_cfg.add.input1_shift[4:0] == 5'd0)) ||
                         ((&i_cfg.add.input1_shift[31:5]) && (|i_cfg.add.input1_shift[4:0]));
      wire addb_s2_ok  = ((!(|i_cfg.add.input2_shift[31:5])) && (i_cfg.add.input2_shift[4:0] == 5'd0)) ||
                         ((&i_cfg.add.input2_shift[31:5]) && (|i_cfg.add.input2_shift[4:0]));
      wire addb_so_ok  = ((!(|i_cfg.add.output_shift[31:5])) && (i_cfg.add.output_shift[4:0] != 5'd31)) ||
                         ((&i_cfg.add.output_shift[31:5]) && (|i_cfg.add.output_shift[4:0]));
      wire addb_ls_ok  = !(|i_cfg.add.left_shift[31:5]) && (i_cfg.add.left_shift[4:0] <= 5'd22);
      wire addb_o1_ok  = (i_cfg.add.input1_offset[31:7] == 25'd0) || (&i_cfg.add.input1_offset[31:7]) || (i_cfg.add.input1_offset == 32'sd128);
      wire addb_o2_ok  = (i_cfg.add.input2_offset[31:7] == 25'd0) || (&i_cfg.add.input2_offset[31:7]) || (i_cfg.add.input2_offset == 32'sd128);
      wire addb_oo_ok  = (i_cfg.output_offset[31:7] == 25'd0) || (&i_cfg.output_offset[31:7]);
      wire addb_amin_ok = (i_cfg.activation_min[31:7] == 25'd0) || (&i_cfg.activation_min[31:7]);
      wire addb_amax_ok = (i_cfg.activation_max[31:7] == 25'd0) || (&i_cfg.activation_max[31:7]);
      wire addb_act_ok  = addb_amin_ok && addb_amax_ok && ($signed(i_cfg.activation_min[7:0]) <= $signed(i_cfg.activation_max[7:0]));
      wire addb_params_ok =
          !i_cfg.add.input1_multiplier[31] &&
          !i_cfg.add.input2_multiplier[31] &&
          !i_cfg.add.output_multiplier[31] &&
          addb_s1_ok && addb_s2_ok && addb_so_ok && addb_ls_ok &&
          addb_o1_ok && addb_o2_ok && addb_oo_ok && addb_act_ok;
      wire add_burst_eligible = (p_bus_width == 64) && (p_add_lanes == 4) &&
          (i_zo_vpu_mode == 2'b00) &&
          (i_cfg.op == vector_engine_pkg::ADD_S8) && !i_cfg.vector_s16 &&
          (i_cfg.input_base[2:0] == 3'd0) && (i_cfg.rhs_base[2:0] == 3'd0) && (i_cfg.output_base[2:0] == 3'd0) &&
          addb_len_ok && addb_no_ovf && addb_no_olp && addb_params_ok;

      // 逐拍寄存 ADD_S8 突发资格判定（MMIO 配置在 i_start 前稳定，零额外周期切断 20 级启动级联）
      always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
          add_burst_eligible_q <= 1'b0;
        end else begin
          add_burst_eligible_q <= add_burst_eligible;
        end
      end

      logic add_burst_active_q;
      logic ab_done_valid, ab_dma_cfg_valid;
      logic [1:0] ab_error;
      logic ab_rd_req, ab_rd_start, ab_rd_use_16bits;
      logic [31:0] ab_rd_base_addr, ab_rd_row_stride, ab_rd_rows_to_read, ab_rd_valid_cols;
      logic [7:0] ab_rd_burst_len_m1;
      logic ab_wr_req, ab_wr_start, ab_src_wvalid;
      logic [31:0] ab_wr_base_addr, ab_wr_rows_to_write;
      logic [7:0] ab_wr_burst_len_m1;
      logic [p_bus_width-1:0] ab_src_wdata;
      logic [p_bus_bytes-1:0] ab_src_wmask;
      logic ab_vec_add_en, ab_vec_add_valid, ab_vec_add_s16;
      logic signed [31:0] ab_vec_add_value [p_add_lanes];
      logic signed [31:0] ab_vec_add_multiplier, ab_vec_add_offset, ab_vec_add_min, ab_vec_add_max;
      logic [5:0] ab_vec_add_shift;

      always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
          add_burst_active_q <= 1'b0;
        end else if (i_start && eng_ready && ab_ready && add_burst_eligible_q) begin
          add_burst_active_q <= 1'b1;
        end else if (add_burst_active_q && ab_done_valid && i_done_ready) begin
          add_burst_active_q <= 1'b0;
        end
      end

      vector_add_s8_burst #(
        .p_bus_width (p_bus_width),
        .p_add_lanes (p_add_lanes)
      ) u_add_s8_burst (
        .clk                  (clk),
        .rst_n                (core_rst_n),
        .i_start              (i_start && eng_ready && add_burst_eligible_q),
        .i_cfg                (i_cfg),
        .o_ready              (ab_ready),
        .o_done_valid         (ab_done_valid),
        .i_done_ready         (i_done_ready),
        .o_error              (ab_error),
        .o_dma_cfg_valid      (ab_dma_cfg_valid),
        .i_dma_cfg_ready      (dma_cfg_ready_eff),
        .o_rd_req             (ab_rd_req),
        .o_rd_start           (ab_rd_start),
        .i_rd_granted         (i_dw_rd_granted),
        .o_rd_base_addr       (ab_rd_base_addr),
        .o_rd_row_stride      (ab_rd_row_stride),
        .o_rd_rows_to_read    (ab_rd_rows_to_read),
        .o_rd_valid_cols      (ab_rd_valid_cols),
        .o_rd_burst_len_m1    (ab_rd_burst_len_m1),
        .o_rd_use_16bits      (ab_rd_use_16bits),
        .i_rd_done            (i_dw_rd_done),
        .i_rd_error           (i_dw_rd_error),
        .i_rd_raw_data        (i_dw_rd_raw_data),
        .i_rd_raw_valid       (i_dw_rd_raw_valid),
        .o_wr_req             (ab_wr_req),
        .o_wr_start           (ab_wr_start),
        .i_wr_granted         (i_dw_wr_granted),
        .o_wr_base_addr       (ab_wr_base_addr),
        .o_wr_rows_to_write   (ab_wr_rows_to_write),
        .o_wr_burst_len_m1    (ab_wr_burst_len_m1),
        .o_src_wdata          (ab_src_wdata),
        .o_src_wmask          (ab_src_wmask),
        .o_src_wvalid         (ab_src_wvalid),
        .i_src_wready         (i_dw_src_wready),
        .i_wr_done            (i_dw_wr_done),
        .i_wr_error           (i_dw_wr_error),
        .o_vec_add_en         (ab_vec_add_en),
        .o_vec_add_valid      (ab_vec_add_valid),
        .o_vec_add_s16        (ab_vec_add_s16),
        .o_vec_add_value      (ab_vec_add_value),
        .o_vec_add_multiplier (ab_vec_add_multiplier),
        .o_vec_add_shift      (ab_vec_add_shift),
        .o_vec_add_offset     (ab_vec_add_offset),
        .o_vec_add_min        (ab_vec_add_min),
        .o_vec_add_max        (ab_vec_add_max),
        .i_vec_add_rounded    (i_vec_add_rounded),
        .i_vec_add_s8         (i_vec_add_s8)
      );

      assign o_ready                 = eng_ready && ab_ready;
      assign o_done_valid            = add_burst_active_q ? ab_done_valid : eng_done_valid;
      assign o_error                 = add_burst_active_q ? ab_error : eng_error;
      assign o_dma_cfg_valid         = add_burst_active_q ? ab_dma_cfg_valid : eng_dma_cfg_valid;
      assign o_dma_conv_enable       = add_burst_active_q ? 1'b0 : eng_dma_conv_en;
      assign o_dma_range_enable      = add_burst_active_q ? 1'b0 : eng_dma_range_en;
      assign o_dw_rd_req             = add_burst_active_q ? ab_rd_req : eng_rd_req;
      assign o_dw_rd_start           = add_burst_active_q ? ab_rd_start : eng_rd_start;
      assign o_dw_rd_base_addr       = add_burst_active_q ? ab_rd_base_addr : eng_rd_base_addr;
      assign o_dw_rd_row_stride      = add_burst_active_q ? ab_rd_row_stride : eng_rd_row_stride;
      assign o_dw_rd_rows_to_read    = add_burst_active_q ? ab_rd_rows_to_read : eng_rd_rows_to_read;
      assign o_dw_rd_valid_cols      = add_burst_active_q ? ab_rd_valid_cols : eng_rd_valid_cols;
      assign o_dw_rd_burst_len_m1    = add_burst_active_q ? ab_rd_burst_len_m1 : eng_rd_burst_len_m1;
      assign o_dw_rd_use_16bits      = add_burst_active_q ? ab_rd_use_16bits : eng_rd_use_16bits;
      assign engine_wr_req           = add_burst_active_q ? ab_wr_req : eng_wr_req;
      assign engine_wr_start         = add_burst_active_q ? ab_wr_start : eng_wr_start;
      assign engine_wr_base_addr     = add_burst_active_q ? ab_wr_base_addr : eng_wr_base_addr;
      assign engine_wr_rows_to_write = add_burst_active_q ? ab_wr_rows_to_write : eng_wr_rows_to_write;
      assign engine_wr_burst_len_m1  = add_burst_active_q ? ab_wr_burst_len_m1 : eng_wr_burst_len_m1;
      assign engine_src_wdata        = add_burst_active_q ? ab_src_wdata : eng_src_wdata;
      assign engine_src_wmask        = add_burst_active_q ? ab_src_wmask : eng_src_wmask;
      assign engine_src_wvalid       = add_burst_active_q ? ab_src_wvalid : eng_src_wvalid;
      assign o_vec_add_en            = add_burst_active_q ? ab_vec_add_en : eng_vec_add_en;
      assign o_vec_add_valid         = add_burst_active_q ? ab_vec_add_valid : eng_vec_add_valid;
      assign o_vec_add_s16           = add_burst_active_q ? ab_vec_add_s16 : eng_vec_add_s16;
      assign o_vec_add_multiplier    = add_burst_active_q ? ab_vec_add_multiplier : eng_vec_add_multiplier;
      assign o_vec_add_shift         = add_burst_active_q ? ab_vec_add_shift : eng_vec_add_shift;
      assign o_vec_add_offset        = add_burst_active_q ? ab_vec_add_offset : eng_vec_add_offset;
      assign o_vec_add_min           = add_burst_active_q ? ab_vec_add_min : eng_vec_add_min;
      assign o_vec_add_max           = add_burst_active_q ? ab_vec_add_max : eng_vec_add_max;
      for (genvar lane = 0; lane < p_add_lanes; lane++) begin : g_vec_add_mux
        assign o_vec_add_value[lane] = add_burst_active_q ? ab_vec_add_value[lane] : eng_vec_add_value[lane];
      end
      end else begin : g_no_add_s8_burst
        assign add_burst_eligible_q    = 1'b0;
        assign ab_ready                = 1'b1;
        assign o_ready                 = eng_ready;
        assign o_done_valid            = eng_done_valid;
        assign o_error                 = eng_error;
        assign o_dma_cfg_valid         = eng_dma_cfg_valid;
        assign o_dma_conv_enable       = eng_dma_conv_en;
        assign o_dma_range_enable      = eng_dma_range_en;
        assign o_dw_rd_req             = eng_rd_req;
        assign o_dw_rd_start           = eng_rd_start;
        assign o_dw_rd_base_addr       = eng_rd_base_addr;
        assign o_dw_rd_row_stride      = eng_rd_row_stride;
        assign o_dw_rd_rows_to_read    = eng_rd_rows_to_read;
        assign o_dw_rd_valid_cols      = eng_rd_valid_cols;
        assign o_dw_rd_burst_len_m1    = eng_rd_burst_len_m1;
        assign o_dw_rd_use_16bits      = eng_rd_use_16bits;
        assign engine_wr_req           = eng_wr_req;
        assign engine_wr_start         = eng_wr_start;
        assign engine_wr_base_addr     = eng_wr_base_addr;
        assign engine_wr_rows_to_write = eng_wr_rows_to_write;
        assign engine_wr_burst_len_m1  = eng_wr_burst_len_m1;
        assign engine_src_wdata        = eng_src_wdata;
        assign engine_src_wmask        = eng_src_wmask;
        assign engine_src_wvalid       = eng_src_wvalid;
        assign o_vec_add_en            = eng_vec_add_en;
        assign o_vec_add_valid         = eng_vec_add_valid;
        assign o_vec_add_s16           = eng_vec_add_s16;
        assign o_vec_add_multiplier    = eng_vec_add_multiplier;
        assign o_vec_add_shift         = eng_vec_add_shift;
        assign o_vec_add_offset        = eng_vec_add_offset;
        assign o_vec_add_min           = eng_vec_add_min;
        assign o_vec_add_max           = eng_vec_add_max;
        for (genvar lane = 0; lane < p_add_lanes; lane++) begin : g_vec_add_direct
          assign o_vec_add_value[lane] = eng_vec_add_value[lane];
        end
      end

      vector_engine #(
        .BUS_WIDTH                 (p_bus_width),
        .TILE                      (p_tile),
        .DMA_SIZE                  (p_dma_size),
        .WINDOW_LANES              (p_window_lanes),
        .SHARED_STORAGE_ENABLE     (p_shared_storage_enable),
        .SHARED_STORAGE_ADDR_WIDTH (p_shared_storage_addr_width),
        .PE_COUNT                  (p_pe_count),
        .ADD_LANES                 (p_add_lanes),
        .MAX_TAPS                  (p_max_taps),
        .POOL_MAX_TAPS             (p_pool_max_taps),
        .p_use_external_scalar_requant (p_use_external_scalar_requant),
        .p_defer_bias_add              (p_enable_s16_spatial)
      ) u_engine (
        .clk                      (clk),
        .rst_n                    (core_rst_n),
        .start                    (i_start && ab_ready && !add_burst_eligible_q),
        .cfg                      (i_cfg),
        .ready                    (eng_ready),
        .done_valid               (eng_done_valid),
        .done_ready               (i_done_ready),
        .error                    (eng_error),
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
        .o_s16_snapshot_word      (s16_snapshot_word),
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
        .dma_cfg_valid            (eng_dma_cfg_valid),
        .dma_cfg_ready            (dma_cfg_ready_eff),
        .dma_conv_enable          (eng_dma_conv_en),
        .dma_range_enable         (eng_dma_range_en),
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
        .rd_req                   (eng_rd_req),
        .rd_start                 (eng_rd_start),
        .rd_granted               (i_dw_rd_granted),
        .rd_base_addr             (eng_rd_base_addr),
        .rd_row_stride            (eng_rd_row_stride),
        .rd_rows_to_read          (eng_rd_rows_to_read),
        .rd_valid_cols            (eng_rd_valid_cols),
        .rd_burst_len_m1          (eng_rd_burst_len_m1),
        .rd_use_16bits            (eng_rd_use_16bits),
        .rd_busy                  (i_dw_rd_busy),
        .rd_done                  (i_dw_rd_done),
        .rd_error                 (i_dw_rd_error),
        .rd_data                  (dw_rd_data_s16),
        .rd_valid                 (i_dw_rd_valid),
        .rd_col_base              (i_dw_rd_col_base),
        .rd_raw_data              (i_dw_rd_raw_data),
        .rd_raw_valid             (i_dw_rd_raw_valid),
        .wr_req                   (eng_wr_req),
        .wr_start                 (eng_wr_start),
        .wr_granted               (i_dw_wr_granted),
        .wr_base_addr             (eng_wr_base_addr),
        .wr_rows_to_write         (eng_wr_rows_to_write),
        .wr_burst_len_m1          (eng_wr_burst_len_m1),
        .src_wdata                (eng_src_wdata),
        .src_wmask                (eng_src_wmask),
        .src_wvalid               (eng_src_wvalid),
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
        .i_scalar_rsp_floor_s8         (i_vec_scalar_floor_s8),
        .i_scalar_rsp_shift_rounded_s8 (i_vec_scalar_shift_rounded_s8),
        .i_scalar_rsp_clamped_s8       (i_vec_scalar_clamped_s8),
        .o_vec_add_en                  (eng_vec_add_en),
        .o_vec_add_valid               (eng_vec_add_valid),
        .o_vec_add_s16                 (eng_vec_add_s16),
        .o_vec_add_value               (eng_vec_add_value),
        .o_vec_add_multiplier          (eng_vec_add_multiplier),
        .o_vec_add_shift               (eng_vec_add_shift),
        .o_vec_add_offset              (eng_vec_add_offset),
        .o_vec_add_min                 (eng_vec_add_min),
        .o_vec_add_max                 (eng_vec_add_max),
        .i_vec_add_rounded             (i_vec_add_rounded),
        .i_vec_add_s8                  (i_vec_add_s8),
        .i_vec_add_s16                 (i_vec_add_s16)
      );
    end else begin : g_no_vector_engine
      assign o_vec_add_en         = 1'b0;
      assign o_vec_add_valid      = 1'b0;
      assign o_vec_add_s16        = 1'b0;
      assign o_vec_add_multiplier = '0;
      assign o_vec_add_shift      = '0;
      assign o_vec_add_offset     = '0;
      assign o_vec_add_min        = '0;
      assign o_vec_add_max        = '0;
      for (genvar lane = 0; lane < p_add_lanes; lane++) begin : g_no_vec_add_val
        assign o_vec_add_value[lane] = '0;
      end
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
      assign s16_snapshot_word      = '0;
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
