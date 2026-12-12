`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_bias_loader.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 将三十二位或六十四位 DMA 数据组装为每通道完整的六十四位有符号偏置。
module s16_bias_loader #(
  parameter int p_channels=16,
  parameter int p_bus_width=64,
  localparam int p_count_width=$clog2(p_channels+1)
) (
  input wire clk, rst_n, i_flush, i_start, i_bias_present,
  input wire [p_count_width-1:0] i_active,
  input wire i_valid,
  input wire [31:0] i_byte_offset,
  input wire [p_bus_width-1:0] i_data,
  input wire i_error,
  output wire o_ready, o_fault,
  output wire signed [63:0] o_bias[p_channels]
);

  logic signed [63:0] o_bias_int [p_channels];
  logic o_fault_int;
  localparam int p_idx_width = (p_channels <= 1) ? 1 : $clog2(p_channels);
  localparam int p_align_bits = $clog2(p_bus_width/8);

  logic armed, present;
  logic [p_count_width-1:0] active;
  logic [p_channels-1:0] low_seen, high_seen;
  logic [p_channels-1:0] seen_both, active_mask;
  logic all_seen, offset_ok, load_fire;
  logic [28:0] channel_index;
  logic [p_idx_width-1:0] ch_idx;
  logic [63:0] shared_wr_data64;
  logic [31:0] shared_wr_data32;

  assign channel_index = i_byte_offset[31:3];
  assign ch_idx = channel_index[p_idx_width-1:0];
  assign offset_ok = (i_byte_offset[p_align_bits-1:0] == '0) &&
                     (channel_index[28:p_count_width] == '0) &&
                     (channel_index[p_count_width-1:0] < active);
  assign load_fire = armed && present && i_valid && !o_fault_int && offset_ok;

  assign seen_both = (p_bus_width == 64) ? low_seen : (low_seen & high_seen);
  always_comb begin
    active_mask = '0;
    for (int n = 0; n < p_channels; n++) begin
      active_mask[n] = (p_count_width'(n) < active);
    end
    all_seen = ((seen_both & active_mask) == active_mask);
  end
  assign o_ready = armed && !o_fault_int && (!present || all_seen);

  // Share the clear-vs-data mux once across all p_channels banks so Vivado
  // does not replicate a 2:1 LUT mux in front of every bias FF.
  assign shared_wr_data64 = i_start ? 64'd0 : 64'(i_data);
  assign shared_wr_data32 = i_start ? 32'd0 : 32'(i_data);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      armed <= 1'b0;
      present <= 1'b0;
      active <= '0;
      low_seen <= '0;
      high_seen <= '0;
      o_fault_int <= 1'b0;
      for (int n = 0; n < p_channels; n++) o_bias_int[n] <= 64'sd0;
    end else if (i_flush) begin
      armed <= 1'b0;
      present <= 1'b0;
      active <= '0;
      low_seen <= '0;
      high_seen <= '0;
      o_fault_int <= 1'b0;
    end else begin
      if (i_start) begin
        armed <= 1'b1;
        present <= i_bias_present;
        active <= i_active;
        low_seen <= '0;
        high_seen <= '0;
        o_fault_int <= (i_active > p_count_width'(p_channels));
      end else if (armed && i_error) begin
        o_fault_int <= 1'b1;
      end else if (armed && present && i_valid && !o_fault_int) begin
        if (!offset_ok) begin
          o_fault_int <= 1'b1;
        end else begin
          if (p_bus_width == 64) begin
            low_seen[ch_idx] <= 1'b1;
          end else if (i_byte_offset[2]) begin
            high_seen[ch_idx] <= 1'b1;
          end else begin
            low_seen[ch_idx] <= 1'b1;
          end
        end
      end

      for (int n = 0; n < p_channels; n++) begin
        if (p_bus_width == 64) begin
          if (i_start || (load_fire && (ch_idx == p_idx_width'(n)))) begin
            o_bias_int[n] <= shared_wr_data64;
          end
        end else begin
          if (i_start || (load_fire && (ch_idx == p_idx_width'(n)) && !i_byte_offset[2])) begin
            o_bias_int[n][31:0] <= shared_wr_data32;
          end
          if (i_start || (load_fire && (ch_idx == p_idx_width'(n)) && i_byte_offset[2])) begin
            o_bias_int[n][63:32] <= shared_wr_data32;
          end
        end
      end
    end
  end

  assign o_bias = o_bias_int;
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
  input wire request_coalesce, // 允许与相邻地址的待写结果合并。
  input wire request_last, // 该请求为当前结果序列的最后一项。
  input wire flush, // 将当前已缓存的结果发送到写入器。
  output wire busy /* 仍有待发送结果或在途写事务。 */, done /* 当前结果序列的写回完成。 */, error /* 当前结果序列发生写回错误。 */,
  output wire wr_req /* 向共享 DMA 仲裁器请求写入资源。 */, wr_start /* 在获得授权后启动本次写事务。 */,
  input wire wr_granted, // 共享 DMA 仲裁器授予写入资源。
  output wire [31:0] wr_base_addr /* 当前写事务的起始字节地址。 */, wr_rows_to_write /* 当前写事务需要输出的行数。 */,
  output wire [7:0] wr_burst_len_m1, // 当前写事务突发拍数减一。
  output wire [BUS_WIDTH-1:0] src_wdata, // 当前待发送的总线数据。
  output wire [BUS_WIDTH/8-1:0] src_wmask, // 当前总线数据的有效字节掩码。
  output wire src_wvalid, // 当前待发送的总线数据有效。
  input wire src_wready /* 下游写入器允许接收本拍数据。 */, wr_done /* 下游写入器完成当前事务。 */, wr_error /* 下游写入器报告当前事务错误。 */
);
  //! 0. 内部定义
  //! ----------------


  logic [BUS_WIDTH/8-1:0] src_wmask_int;
  localparam int BUS_BYTES = BUS_WIDTH/8;
  localparam int BUS_SHIFT = $clog2(BUS_BYTES);
  localparam int CAPACITY = 4*TILE;
  localparam int GROUP_COUNT = (CAPACITY+BUS_BYTES-1)/BUS_BYTES;
  localparam int ROW_WIDTH = GROUP_COUNT<=1 ? 1 : $clog2(GROUP_COUNT);
  localparam int BANK_DEPTH = 1 << (ROW_WIDTH+1);
  localparam int ARITH_WIDTH = COUNT_WIDTH>BUS_SHIFT ? COUNT_WIDTH+1 : BUS_SHIFT+2;
  typedef enum logic [1:0] {IDLE, REQUEST, DATA, RESPONSE} state_t;
  state_t c_st, n_st;
  logic pending_slot, payload_slot;
  logic [31:0] pending_address, payload_address;
  logic [32:0] pending_end_address;
  logic [32:0] request_end_address;
  logic [COUNT_WIDTH-1:0] pending_bytes, total_bytes, written_bytes;
  logic pending_last;
  logic [7:0] payload_burst_length;
  logic [ROW_WIDTH:0] beats_remaining;
  logic [BUS_BYTES-1:0] first_mask, last_mask, final_mask;
  logic [BUS_SHIFT-1:0] final_count;
  logic [BUS_SHIFT-1:0] lane_offset, first_bank;
  logic [COUNT_WIDTH:0] appended_bytes;
  logic append_compatible, append_fits, append_allowed;
  logic request_prepared, prepared_compatible, prepared_fits;
  logic publish_fire, request_fire, data_fire;
  logic copy_active, copy_word_fire, copy_cancel, copy_last;
  logic [ROW_WIDTH-1:0] copy_source_q, copy_row_q;
  logic [BUS_SHIFT-1:0] copy_offset_q;
  logic [ROW_WIDTH-1:0] source_group, destination_row;
  logic [BUS_SHIFT-1:0] destination_offset;
  logic [ARITH_WIDTH-1:0] copy_remaining, remaining, available, beat_bytes, pending_span;
  logic [BUS_SHIFT:0] copy_count;
  logic [BUS_WIDTH-1:0] source_word, bank_word;
  logic [BUS_WIDTH-1:0] store_rotation [0:BUS_SHIFT];
  logic [BUS_WIDTH-1:0] output_rotation [0:BUS_SHIFT];
  logic [ROW_WIDTH-1:0] read_row [BUS_BYTES];
  logic read_enable;

  //! 1. 接收资格与传输数量
  //! ------------------------

  assign request_end_address = {1'b0, request_address} + 33'(request_bytes);
  assign appended_bytes = {1'b0, pending_bytes} + {1'b0, request_bytes};
  assign append_compatible = pending_bytes==0 ||
      (request_coalesce && (!p_coalesce_bytes_only || request_byte_output) &&
       !pending_end_address[32] && request_address==pending_end_address[31:0]);
  assign append_fits = appended_bytes <= (COUNT_WIDTH+1)'(CAPACITY);
  assign copy_cancel = copy_active && (!request_valid || flush);
  assign publish_fire = (c_st==IDLE || (c_st==RESPONSE && wr_done && !wr_error)) &&
      pending_bytes!=0 && (!copy_active || copy_cancel) &&
      (pending_last || flush || pending_bytes==COUNT_WIDTH'(CAPACITY) ||
       (request_valid && request_prepared && (!prepared_compatible || !prepared_fits)));
  assign append_allowed = request_prepared && !flush && !pending_last &&
      prepared_compatible && prepared_fits && !publish_fire;
  assign source_group = copy_active ? copy_source_q : '0;
  assign destination_row = copy_active ? copy_row_q : ROW_WIDTH'(pending_bytes >> BUS_SHIFT);
  assign destination_offset = copy_active ? copy_offset_q : BUS_SHIFT'(pending_bytes);
  assign copy_remaining = ARITH_WIDTH'(request_bytes) -
      (ARITH_WIDTH'(source_group) << BUS_SHIFT);
  assign copy_count = copy_remaining > ARITH_WIDTH'(BUS_BYTES) ?
      (BUS_SHIFT+1)'(BUS_BYTES) : (BUS_SHIFT+1)'(copy_remaining);
  assign copy_last = copy_remaining <= ARITH_WIDTH'(BUS_BYTES);
  assign copy_word_fire = request_valid && append_allowed;
  // 最后一个总线字存入银行时确认请求，生产方在此之前保存地址、长度和数据。
  assign request_ready = append_allowed && copy_last;
  assign request_fire = request_valid && request_ready;
  assign data_fire = c_st==DATA && src_wready;
  assign remaining = ARITH_WIDTH'(total_bytes) - ARITH_WIDTH'(written_bytes);
  assign available = ARITH_WIDTH'(BUS_BYTES) - ARITH_WIDTH'(lane_offset);
  assign beat_bytes = remaining<available ? remaining : available;
  assign pending_span = ARITH_WIDTH'(pending_address[BUS_SHIFT-1:0]) +
      ARITH_WIDTH'(pending_bytes) + ARITH_WIDTH'(BUS_BYTES-1);
  assign read_enable = publish_fire || (data_fire && remaining>available);

  //! 2. 按银行保存与读取数据
  //! --------------------------

  // 源地址的低位为固定通道号，每个银行只选择当前组中的一个字节。
  for (genvar bank=0; bank<BUS_BYTES; bank++) begin : g_source_bank
    logic [7:0] word_group [1<<ROW_WIDTH];
    logic [7:0] byte_group [1<<ROW_WIDTH];
    logic [7:0] source_bytes [1<<ROW_WIDTH];
    for (genvar group=0; group<(1<<ROW_WIDTH); group++) begin : g_group
      localparam int INDEX = group*BUS_BYTES+bank;
      if (INDEX<CAPACITY) begin : g_word
        assign word_group[group] = result_words[8*INDEX+:8];
      end else begin : g_word_padding
        assign word_group[group] = '0;
      end
      if (INDEX<TILE) begin : g_byte
        assign byte_group[group] = result_words[32*INDEX+:8];
      end else begin : g_byte_padding
        assign byte_group[group] = '0;
      end
      // 固定分组内选择输出格式，再按源组号读取，保留未知选择的逐位传播。
      assign source_bytes[group] = request_byte_output ? byte_group[group] : word_group[group];
    end
    assign source_word[8*bank+:8] = source_bytes[source_group];
  end
  assign store_rotation[0] = source_word;
  for (genvar stage=0; stage<BUS_SHIFT; stage++) begin : g_store_rotation
    localparam int SHIFT_BITS = 8*(1<<stage);
    assign store_rotation[stage+1] = destination_offset[stage] ?
        {store_rotation[stage][BUS_WIDTH-SHIFT_BITS-1:0],
         store_rotation[stage][BUS_WIDTH-1:BUS_WIDTH-SHIFT_BITS]} : store_rotation[stage];
  end
  for (genvar bank=0; bank<BUS_BYTES; bank++) begin : g_storage_bank
    logic [BUS_SHIFT-1:0] source_lane;
    logic [ROW_WIDTH-1:0] write_row, next_read_row;
    logic [ROW_WIDTH:0] write_address, read_address;
    logic write_enable;
    logic [7:0] read_data;
    logic [7:0] memory [0:BANK_DEPTH-1];

    logic write_row_wrap, first_read_wrap;
    if (bank < BUS_BYTES - 1) begin : g_bank_wrap
      assign write_row_wrap  = BUS_SHIFT'(bank) < destination_offset;
      assign first_read_wrap = BUS_SHIFT'(bank) < first_bank;
    end else begin : g_bank_no_wrap
      assign write_row_wrap  = 1'b0;
      assign first_read_wrap = 1'b0;
    end
    assign source_lane = BUS_SHIFT'(bank) - destination_offset;
    assign write_row = destination_row + ROW_WIDTH'(write_row_wrap);
    assign write_address = {pending_slot, write_row};
    assign write_enable = copy_word_fire && {1'b0, source_lane}<copy_count;
    assign next_read_row = written_bytes==0 && first_bank!=0 ?
        ROW_WIDTH'(first_read_wrap) : read_row[bank]+ROW_WIDTH'(1);
    assign read_address = publish_fire ? {pending_slot, {ROW_WIDTH{1'b0}}} :
        {payload_slot, next_read_row};
    always_ff @(posedge clk) begin
      if (write_enable) memory[write_address] <= store_rotation[BUS_SHIFT][8*bank+:8];
      if (read_enable) read_data <= memory[read_address];
    end
    assign bank_word[8*bank+:8] = read_data;
    always_ff @(posedge clk) begin
      if (publish_fire) read_row[bank] <= '0;
      else if (data_fire && remaining>available) read_row[bank] <= next_read_row;
    end
  end

  //! 3. 更新接收与事务状态
  //! ------------------------

  // 请求保持有效期间先保存地址连续性与容量检查，复制循环只使用寄存结果。
  // 提交或发布会改变待发缓冲的边界，随后为下一项请求重新计算接收资格。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) request_prepared <= 1'b0;
    else if (flush || !request_valid || request_fire || publish_fire)
      request_prepared <= 1'b0;
    else if (!request_prepared) request_prepared <= 1'b1;
  end
  always_ff @(posedge clk) begin
    if (!request_prepared && request_valid && !flush && !publish_fire) begin
      prepared_compatible <= append_compatible;
      prepared_fits <= append_fits;
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      copy_active <= 1'b0;
      copy_source_q <= '0;
      copy_row_q <= '0;
      copy_offset_q <= '0;
    end else if (copy_cancel || publish_fire) begin
      copy_active <= 1'b0;
    end else if (copy_word_fire) begin
      copy_active <= !copy_last;
      copy_source_q <= source_group + ROW_WIDTH'(1);
      copy_row_q <= destination_row + ROW_WIDTH'(1);
      copy_offset_q <= destination_offset;
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pending_slot <= 1'b0;
      pending_address <= '0;
      pending_end_address <= '0;
      pending_bytes <= '0;
      pending_last <= 1'b0;
    end else if (publish_fire) begin
      pending_slot <= !pending_slot;
      pending_bytes <= '0;
      pending_last <= 1'b0;
    end else if (request_fire) begin
      if (pending_bytes==0) pending_address <= request_address;
      pending_end_address <= request_end_address;
      pending_bytes <= appended_bytes[COUNT_WIDTH-1:0];
      pending_last <= request_last || !request_coalesce || (p_coalesce_bytes_only && !request_byte_output);
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) c_st <= IDLE;
    else c_st <= n_st;
  end
  always_comb begin
    n_st = c_st;
    case (c_st)
      IDLE: if (publish_fire) n_st = REQUEST;
      REQUEST: if (wr_granted) n_st = DATA;
      DATA: if (data_fire && remaining<=available) n_st = RESPONSE;
      RESPONSE: if (wr_done) n_st = publish_fire ? REQUEST : IDLE;
      default: n_st = IDLE;
    endcase
  end
  always_ff @(posedge clk) begin
    if (publish_fire) begin
      payload_slot <= pending_slot;
      payload_address <= {pending_address[31:BUS_SHIFT], {BUS_SHIFT{1'b0}}};
      payload_burst_length <= 8'((pending_span >> BUS_SHIFT)-1'b1);
      beats_remaining <= (ROW_WIDTH+1)'(pending_span >> BUS_SHIFT);
      src_wmask_int <= first_mask;
      last_mask <= final_mask;
      total_bytes <= pending_bytes;
      written_bytes <= '0;
      lane_offset <= pending_address[BUS_SHIFT-1:0];
      first_bank <= BUS_SHIFT'(0)-pending_address[BUS_SHIFT-1:0];
    end else if (data_fire) begin
      written_bytes <= written_bytes + COUNT_WIDTH'(beat_bytes);
      lane_offset <= '0;
      beats_remaining <= beats_remaining - (ROW_WIDTH+1)'(1);
      src_wmask_int <= beats_remaining==(ROW_WIDTH+1)'(2) ? last_mask : '1;
    end
  end

  //! 4. 输出与握手
  //! ----------------

  assign output_rotation[0] = bank_word;
  for (genvar stage=0; stage<BUS_SHIFT; stage++) begin : g_output_rotation
    localparam int SHIFT_BITS = 8*(1<<stage);
    assign output_rotation[stage+1] = first_bank[stage] ?
        {output_rotation[stage][SHIFT_BITS-1:0], output_rotation[stage][BUS_WIDTH-1:SHIFT_BITS]} :
        output_rotation[stage];
  end
  assign src_wdata = output_rotation[BUS_SHIFT];
  assign src_wvalid = c_st==DATA;
  assign final_count = pending_address[BUS_SHIFT-1:0] + BUS_SHIFT'(pending_bytes);
  for (genvar lane=0; lane<BUS_BYTES; lane++) begin : g_byte_mask
    logic [BUS_SHIFT-1:0] distance;
    assign distance = BUS_SHIFT'(lane)-pending_address[BUS_SHIFT-1:0];
    logic lane_ge_start, lane_lt_final;
    if (lane < BUS_BYTES - 1) begin : g_lane_cmp
      assign lane_ge_start = BUS_SHIFT'(lane) >= pending_address[BUS_SHIFT-1:0];
      assign lane_lt_final = BUS_SHIFT'(lane) < final_count;
    end else begin : g_lane_last_cmp
      assign lane_ge_start = 1'b1;
      assign lane_lt_final = 1'b0;
    end
    assign first_mask[lane] = lane_ge_start &&
        ARITH_WIDTH'(pending_bytes)>ARITH_WIDTH'(distance);
    assign final_mask[lane] = final_count==0 || lane_lt_final;
  end
  assign busy = c_st!=IDLE || pending_bytes!=0 || copy_active || request_prepared;
  assign done = c_st==RESPONSE && wr_done;
  assign error = done && wr_error;
  assign wr_req = c_st==REQUEST;
  assign wr_start = wr_req && wr_granted;
  assign wr_base_addr = payload_address;
  assign wr_rows_to_write = 32'd1;
  assign wr_burst_len_m1 = payload_burst_length;

`ifdef NPU_SIM_ASSERT
  initial begin
    assert(TILE>=1 && BUS_BYTES>=4 && (BUS_BYTES&(BUS_BYTES-1))==0);
    assert(COUNT_WIDTH>0 && COUNT_WIDTH<=16);
  end
  always @(posedge clk) if (rst_n) begin
    assert(!(publish_fire && copy_word_fire));
    if (copy_word_fire) assert(appended_bytes<=(COUNT_WIDTH+1)'(CAPACITY));
    if (request_fire) assert(request_prepared && copy_last);
    if (request_prepared && request_valid && !flush) begin
      assert(prepared_compatible == append_compatible);
      assert(prepared_fits == append_fits);
    end
    if (c_st!=IDLE && pending_bytes!=0) assert(payload_slot!=pending_slot);
    if (data_fire) begin
      assert(beat_bytes!=0);
      assert(beats_remaining!=0);
      for (int lane=0;lane<BUS_BYTES;lane++) begin
        assert(src_wmask_int[lane] == (BUS_SHIFT'(lane)>=lane_offset &&
            remaining>ARITH_WIDTH'(BUS_SHIFT'(lane)-lane_offset)));
      end
    end
  end
`endif

  assign src_wmask = src_wmask_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/vector_subsystem.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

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
  input wire [1:0] i_zo_vpu_mode = 2'b00,
  input wire i_zo_seed_load = 1'b0,
  input wire i_zo_rwh_en = 1'b0,
  input wire i_zo_sr_en = 1'b0,
  input wire i_zo_ema_nodecay = 1'b0,
  input wire i_zo_cls_en = 1'b0,
  input wire [3:0] i_zo_target_cls = 4'd0,
  input wire [3:0] i_zo_num_classes = 4'd0,
  input wire [5:0] i_zo_h_idx = 6'd0,
  input wire signed [7:0] i_zo_diff_i8 = 8'sd0,
  input wire signed [15:0] i_zo_neg_lr_q8 = 16'sd0,
  input wire [p_tile-1:0] i_zo_lfsr_z = '0,
  input wire [7:0] i_zo_sr_rand8 = 8'd0,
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
  input wire signed [63:0] i_vec_scalar_product          = '0,
  input wire signed [33:0] i_vec_scalar_comb_rounded     = '0,
  input wire signed [7:0]  i_vec_scalar_floor_s8         = '0,
  input wire signed [7:0]  i_vec_scalar_shift_rounded_s8 = '0,
  input wire signed [7:0]  i_vec_scalar_clamped_s8       = '0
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
