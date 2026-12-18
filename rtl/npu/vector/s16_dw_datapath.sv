// -----------------------------------------------------------------------------
// 模块文件: s16_dw_datapath.sv
// 功能说明: S16 深度可分离卷积（Depthwise）乘加与写回打包数据通路
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_shared_nmsis_param_path.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 依序读取双行快照，向共享量化流水提交带槽位和通道标识的请求。
module s16_shared_nmsis_param_path #(parameter int p_addr_width=12, parameter bit p_defer_bias_add=1'b0) (
  input wire clk, rst_n, i_enable, i_flush, i_storage_error, i_snapshot_valid,
  output wire o_snapshot_ready,
  input wire i_snapshot_slot,
  input wire [4:0] i_snapshot_count,
  input wire [1023:0] i_snapshot_data,
  input wire signed [31:0] i_snapshot_word,
  output wire [3:0] o_param_index,
  input wire signed [31:0] i_param_multiplier,
  input wire signed [6:0] i_param_shift,
  input wire signed [15:0] i_activation_min, i_activation_max,
  output wire o_ps_write_en,
  output wire [p_addr_width-1:0] o_ps_write_addr,
  output wire [511:0] o_ps_write_data,
  output wire o_ps_read_en,
  output wire [p_addr_width-1:0] o_ps_read_addr,
  input wire i_ps_read_valid, i_ps_drain_ready,
  input wire [511:0] i_ps_read_data,
  output wire o_quant_req_valid,
  input wire i_quant_req_ready,
  output wire [4:0] o_quant_req_tag,
  output wire signed [63:0] o_quant_req_acc,
  output wire signed [31:0] o_quant_req_multiplier,
  output wire signed [6:0] o_quant_req_shift,
  output wire signed [15:0] o_quant_req_min, o_quant_req_max,
  input wire i_quant_rsp_valid,
  output wire o_quant_rsp_ready,
  input wire [4:0] i_quant_rsp_tag,
  input wire signed [15:0] i_quant_rsp_data,
  input wire i_quant_rsp_error,
  output wire o_quant_flush,
  input wire i_quant_idle,
  output wire o_result_valid,
  input wire i_result_ready,
  output wire [4:0] o_result_tag,
  output wire signed [15:0] o_result,
  output wire o_busy, o_fault, o_range_fault, o_storage_fault
);
  logic snapshot_busy, snapshot_ready_internal, snapshot_allowed, stream_valid, cancel;
  logic slot_saved;
  logic [1:0] slot_reserved;
  logic [4:0] slot_count[2];
  logic [3:0] channel;
  logic signed [63:0] acc;
  logic snapshot_fault, quant_fault;
  assign o_fault = snapshot_fault || o_range_fault;
  assign o_range_fault = !i_flush && (quant_fault || (i_quant_rsp_valid && i_quant_rsp_error));
  assign o_storage_fault = snapshot_fault || i_storage_error;
  assign cancel = i_flush || i_storage_error || snapshot_fault || quant_fault;
  assign snapshot_allowed = !slot_reserved[i_snapshot_slot] && !cancel;
  assign o_snapshot_ready = snapshot_ready_internal && snapshot_allowed;
  assign o_param_index = channel;
  assign o_quant_req_valid = stream_valid && !cancel;
  assign o_quant_req_tag = {slot_saved,channel};
  assign o_quant_req_acc = acc;
  assign o_quant_req_multiplier = i_param_multiplier;
  assign o_quant_req_shift = i_param_shift;
  assign o_quant_req_min = i_activation_min;
  assign o_quant_req_max = i_activation_max;
  assign o_quant_rsp_ready = !cancel && (i_result_ready || (i_quant_rsp_valid && i_quant_rsp_error));
  assign o_quant_flush = cancel;
  assign o_result_valid = i_quant_rsp_valid && !i_quant_rsp_error && !cancel;
  assign o_result_tag = i_quant_rsp_tag;
  assign o_result = i_quant_rsp_data;
  assign o_busy = snapshot_busy || !i_quant_idle || (|slot_reserved);
  // 槽位计数与当前槽位编号在快照握手时同步写入，无需异步复位。
  always_ff @(posedge clk) begin
    if (!cancel && i_snapshot_valid && o_snapshot_ready) begin
      slot_count[i_snapshot_slot] <= i_snapshot_count;
      slot_saved <= i_snapshot_slot;
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      slot_reserved <= '0;
    end else if (cancel) begin
      slot_reserved <= '0;
    end else begin
      if (i_snapshot_valid && o_snapshot_ready) begin
        slot_reserved[i_snapshot_slot] <= 1'b1;
      end
      if (o_result_valid && i_result_ready && {1'b0, o_result_tag[3:0]} + 5'd1 == slot_count[o_result_tag[4]])
        slot_reserved[o_result_tag[4]] <= 1'b0;
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) quant_fault <= 1'b0;
    else if (i_flush) quant_fault <= 1'b0;
    else if (i_quant_rsp_valid && i_quant_rsp_error) quant_fault <= 1'b1;
  end
  s16_snapshot_store #(.p_addr_width(p_addr_width), .p_defer_bias_add(p_defer_bias_add)) u_snapshot (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush || quant_fault || (i_quant_rsp_valid && i_quant_rsp_error)),
    .i_storage_error(i_storage_error),.i_snapshot_valid(i_snapshot_valid && snapshot_allowed),.o_snapshot_ready(snapshot_ready_internal),
    .i_snapshot_count(i_snapshot_count),.i_snapshot_data(i_snapshot_data),.i_snapshot_word(i_snapshot_word),
    .o_ps_write_en(o_ps_write_en),.o_ps_write_addr(o_ps_write_addr),.o_ps_write_data(o_ps_write_data),
    .o_ps_read_en(o_ps_read_en),.o_ps_read_addr(o_ps_read_addr),.i_ps_read_valid(i_ps_read_valid),.i_ps_read_data(i_ps_read_data),
    .i_ps_drain_ready(i_ps_drain_ready),.o_quant_valid(stream_valid),.i_quant_ready(i_quant_req_ready && !cancel),
    .o_quant_channel(channel),.o_quant_acc(acc),.o_busy(snapshot_busy),.o_fault(snapshot_fault));
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_snapshot_store.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 将十六通道六十四位快照分两行保存，并按通道顺序返回量化输入。
// 写使能、写地址与写数据均由本地寄存器直接驱动，切断 state_failed -> 共享存储 BRAM WEA 的组合关键路径。
module s16_snapshot_store #(parameter int p_addr_width=12, parameter bit p_defer_bias_add=1'b0) (
  input wire clk, rst_n, i_enable, i_flush, i_storage_error, i_snapshot_valid,
  output wire o_snapshot_ready,
  input wire [4:0] i_snapshot_count,
  input wire [1023:0] i_snapshot_data,
  input wire signed [31:0] i_snapshot_word,
  output wire o_ps_write_en,
  output wire [p_addr_width-1:0] o_ps_write_addr,
  output wire [511:0] o_ps_write_data,
  output wire o_ps_read_en,
  output wire [p_addr_width-1:0] o_ps_read_addr,
  input wire i_ps_read_valid,
  input wire [511:0] i_ps_read_data,
  input wire i_ps_drain_ready,
  output wire o_quant_valid,
  input wire i_quant_ready,
  output wire [3:0] o_quant_channel,
  output wire signed [63:0] o_quant_acc,
  output wire o_busy, o_fault
);
  // 单深直出缓存：直接寄存 16 通道快照并逐通道输出至共享量化流水；
  // 启用 p_defer_bias_add 时仅保存 16×32 位纯乘积累加值（节省 512 FF 并减半 16:1 MUX），
  // 64 位偏置在单通道出队口由单一 64 位加法器延迟累加。
  logic o_fault_int;
  typedef enum logic {IDLE, STREAM} state_t;
  state_t state;
  logic [3:0] channel;
  logic [4:0] channel_count;

  assign o_snapshot_ready = (state == IDLE) && i_enable && i_ps_drain_ready && !i_flush &&
      !i_storage_error && !o_fault_int && (i_snapshot_count != 5'd0) && (i_snapshot_count <= 5'd16);
  assign o_ps_write_en   = 1'b0;
  assign o_ps_write_addr = '0;
  assign o_ps_write_data = '0;
  assign o_ps_read_en    = 1'b0;
  assign o_ps_read_addr  = '0;
  assign o_quant_valid   = (state == STREAM) && i_enable && !i_flush && !i_storage_error && !o_fault_int;
  assign o_quant_channel = channel;
  assign o_busy          = (state != IDLE) || !i_ps_drain_ready;

  wire _unused_ps_read = &{1'b0, i_ps_read_valid, i_ps_read_data};

  generate
    if (p_defer_bias_add) begin : g_defer_buf32
      // 复用 vector_engine 共享 dw_snapshot[16] 寄存器阵列，经 32 位单通道读口直出，消除 512 FF 重复快照与 1024-bit 总线。
      assign o_quant_acc = {{32{i_snapshot_word[31]}}, i_snapshot_word};
      wire _unused_snap_data = &{1'b0, i_snapshot_data};
    end else begin : g_full_buf64
      logic [1023:0] snapshot_buf_q;
      always_ff @(posedge clk) begin
        if (!i_flush && !i_storage_error && !o_fault_int) begin
          if (state == IDLE && i_snapshot_valid && o_snapshot_ready) begin
            snapshot_buf_q <= i_snapshot_data;
          end
        end
      end
      assign o_quant_acc = $signed(snapshot_buf_q[64 * channel +: 64]);
      wire _unused_snap_word = &{1'b0, i_snapshot_word};
    end
  endgenerate

  // 控制状态与故障标志保留异步低电平复位。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state       <= IDLE;
      o_fault_int <= 1'b0;
    end else if (i_flush) begin
      state       <= IDLE;
      o_fault_int <= 1'b0;
    end else if (i_storage_error) begin
      state       <= IDLE;
      o_fault_int <= 1'b1;
    end else if (!o_fault_int) begin
      case (state)
        IDLE: if (i_snapshot_valid && o_snapshot_ready) begin
          state <= STREAM;
        end
        STREAM: if (o_quant_valid && i_quant_ready) begin
          if ({1'b0, channel} + 5'd1 == channel_count) begin
            state <= IDLE;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end

  // 通道计数器与通道总数在快照握手时同步初始化，独立于异步复位块。
  always_ff @(posedge clk) begin
    if (!i_flush && !i_storage_error && !o_fault_int) begin
      if (state == IDLE && i_snapshot_valid && o_snapshot_ready) begin
        channel_count <= i_snapshot_count;
        channel       <= 4'd0;
      end else if (state == STREAM && o_quant_valid && i_quant_ready) begin
        channel <= ({1'b0, channel} + 5'd1 == channel_count) ? 4'd0 : (channel + 4'd1);
      end
    end
  end

  assign o_fault = o_fault_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_output_packer.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 将按通道顺序产生的十六位结果合并为带字节使能的对齐总线数据拍。
module s16_output_packer #(
  parameter int p_bus_width=64, p_channels=16,
  parameter bit p_skip_end_check=1'b0,
  localparam int p_count_width=$clog2(p_channels+1)
) (
  input wire clk, rst_n, i_flush, i_start,
  input wire [31:0] i_base,
  input wire [p_count_width-1:0] i_count,
  input wire i_data_valid,
  output wire o_data_ready,
  input wire [p_count_width-1:0] i_channel,
  input wire signed [15:0] i_data,
  output wire o_write_valid,
  input wire i_write_ready,
  output wire [31:0] o_write_addr,
  output wire [p_bus_width-1:0] o_write_data,
  output wire [p_bus_width/8-1:0] o_write_mask,
  output wire o_write_last, o_fault
);

  logic o_fault_int;
  localparam int p_bytes=p_bus_width/8;
  localparam int p_lane_bits=$clog2(p_bytes);
  logic active, pending, pending_last;
  // 仅保存拍内半字偏移（16-bit 对齐，低位恒为 0）与对齐字地址高位。
  localparam int p_hw_bits = (p_lane_bits > 1) ? (p_lane_bits - 1) : 1;
  logic [p_hw_bits-1:0] next_hw_offset;
`ifdef NPU_SIM_ASSERT
  logic [31:p_lane_bits] beat_addr_word;
`endif
  logic [p_count_width-1:0] count_saved, next_channel;
  logic [p_bus_width-1:0] beat_data;
  logic [p_bytes-1:0] beat_mask;
  logic [32:0] end_address;
  logic end_overflow;
  wire start_bad = i_base[0] || (i_count == '0) || (i_count > p_count_width'(p_channels)) || end_overflow;
  wire [p_count_width-1:0] next_ch_plus1 = next_channel + 1'b1;
  wire is_last_ch = (next_ch_plus1 == count_saved);
  generate
    if (p_skip_end_check) begin : g_no_end_check
      assign end_address  = 33'd0;
      assign end_overflow = 1'b0;
      wire _unused_end_addr = &{1'b0, end_address};
    end else begin : g_end_check
      assign end_address  = {1'b0,i_base}+(33'(i_count)<<1);
      assign end_overflow = end_address[32] && (|end_address[31:0]);
    end
  endgenerate
  assign o_data_ready=active && !pending && !o_fault_int && !i_flush;
  assign o_write_valid=pending && !o_fault_int && !i_flush;
`ifdef NPU_SIM_ASSERT
  assign o_write_addr={beat_addr_word, {p_lane_bits{1'b0}}};
`else
  assign o_write_addr=32'd0;
  wire _unused_packer_base_hi = &{1'b0, i_base[31:p_lane_bits]};
`endif
  assign o_write_data=beat_data;
  assign o_write_mask=beat_mask;
  assign o_write_last=pending_last;

  // 仅激活、待写与故障控制标志保留异步复位。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      active <= 1'b0;
      pending <= 1'b0;
      o_fault_int <= 1'b0;
    end else if (i_flush) begin
      active <= 1'b0;
      pending <= 1'b0;
      o_fault_int <= 1'b0;
    end else begin
      if (i_start && !active && !pending) begin
        o_fault_int <= start_bad;
        active <= !start_bad;
      end else begin
        if (o_write_valid && i_write_ready) begin
          pending <= 1'b0;
          if (pending_last) active <= 1'b0;
        end
        if (i_data_valid && o_data_ready) begin
          if (i_channel != next_channel) begin
            o_fault_int <= 1'b1;
            active <= 1'b0;
          end else if (is_last_ch || (next_hw_offset == p_hw_bits'((p_bytes / 2) - 1))) begin
            pending <= 1'b1;
          end
        end
      end
    end
  end

  // 地址、通道计数、数据拍与字节掩码在启动时同步初始化，无需异步复位。
  always_ff @(posedge clk) begin
    if (!i_flush) begin
      if (i_start && !active && !pending) begin
        next_hw_offset <= i_base[p_lane_bits-1:1];
`ifdef NPU_SIM_ASSERT
        beat_addr_word <= i_base[31:p_lane_bits];
`endif
        count_saved <= i_count;
        next_channel <= '0;
        pending_last <= 1'b0;
      end else begin
        if (o_write_valid && i_write_ready) begin
`ifdef NPU_SIM_ASSERT
          beat_addr_word <= beat_addr_word + 1'b1;
`endif
          pending_last <= 1'b0;
        end
        if (i_data_valid && o_data_ready && (i_channel == next_channel)) begin
          next_hw_offset <= next_hw_offset + p_hw_bits'(1);
          next_channel <= next_ch_plus1;
          if (is_last_ch || (next_hw_offset == p_hw_bits'((p_bytes / 2) - 1))) begin
            pending_last <= is_last_ch;
          end
        end
      end
    end
  end

  generate
    if (p_bus_width == 64) begin : g_pack_64
      always_ff @(posedge clk) begin
        if (!i_flush) begin
          if ((i_start && !active && !pending) || (o_write_valid && i_write_ready)) begin
            beat_data <= '0;
            beat_mask <= '0;
          end else if (i_data_valid && o_data_ready && (i_channel == next_channel)) begin
            case (next_hw_offset)
              2'd0: begin beat_data[15:0]  <= i_data; beat_mask[1:0] <= 2'b11; end
              2'd1: begin beat_data[31:16] <= i_data; beat_mask[3:2] <= 2'b11; end
              2'd2: begin beat_data[47:32] <= i_data; beat_mask[5:4] <= 2'b11; end
              default: begin beat_data[63:48] <= i_data; beat_mask[7:6] <= 2'b11; end
            endcase
          end
        end
      end
    end else begin : g_pack_generic
      always_ff @(posedge clk) begin
        if (!i_flush) begin
          if ((i_start && !active && !pending) || (o_write_valid && i_write_ready)) begin
            beat_data <= '0;
            beat_mask <= '0;
          end else if (i_data_valid && o_data_ready && (i_channel == next_channel)) begin
            beat_data[16 * next_hw_offset +: 16] <= i_data;
            beat_mask[2 * next_hw_offset +: 2] <= 2'b11;
          end
        end
      end
    end
  endgenerate

  assign o_fault = o_fault_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_output_dma_bridge.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 将十六位结果打包并通过共享 DMA 写出，取消后排空已经提交的事务。
module s16_output_dma_bridge #(
  parameter int p_bus_width=64, p_channels=16,
  localparam int p_bytes=p_bus_width/8, p_count_width=$clog2(p_channels+1), p_offset_width=$clog2(p_bytes)
) (
  input wire clk, rst_n, i_flush, i_dma_abort, i_start,
  output wire o_start_ready,
  input wire [31:0] i_base,
  input wire [p_count_width-1:0] i_count,
  input wire i_data_valid,
  output wire o_data_ready,
  input wire [p_count_width-1:0] i_channel,
  input wire signed [15:0] i_data,
  output wire o_dw_wr_req,
  input wire i_dw_wr_granted,
  output wire o_dw_wr_start,
  output wire [31:0] o_dw_wr_base, o_dw_wr_rows,
  output wire [7:0] o_dw_wr_burst_len_m1,
  output wire [p_bus_width-1:0] o_dw_src_wdata,
  output wire [p_bytes-1:0] o_dw_src_wmask,
  output wire o_dw_src_wvalid,
  input wire i_dw_src_wready, i_dw_wr_busy, i_dw_wr_done, i_dw_wr_error, i_dma_idle,
  output wire o_done, o_error, o_cancelled
);

  logic o_cancelled_int;
  logic o_done_int;
  logic o_error_int;
  typedef enum logic [1:0] {IDLE, REQUEST, TRANSFER, DRAIN} state_t;
  state_t state;
  logic [31:p_offset_width] base_saved_word;
  wire [31:0] base_saved = {base_saved_word, {p_offset_width{1'b0}}};
  logic [7:0] total_beats, sent_beats;
  logic error_saved,cancel_saved,cancel_pending,packer_flush_pending;
  logic write_response_seen;
  logic packer_ready,packer_valid,packer_last,packer_fault;
  logic [31:0] packer_addr;
  logic [p_bus_width-1:0] packer_data;
  logic [p_bytes-1:0] packer_mask;
  logic cancel_data,packer_flush;
  logic [32:0] input_end;
  logic [p_count_width+p_offset_width+1:0] span_bytes;
  assign input_end={1'b0,i_base}+(33'(i_count)<<1);
  assign span_bytes=(p_count_width+p_offset_width+2)'(i_base[p_offset_width-1:0])+
                    ((p_count_width+p_offset_width+2)'(i_count)<<1);
  assign o_start_ready=(state==IDLE) && !i_flush && !i_dma_abort;
  assign o_dw_wr_req=(state==REQUEST || state==TRANSFER) && !i_dma_abort;
  assign o_dw_wr_start=(state==REQUEST) && i_dw_wr_granted && !i_flush && !i_dma_abort;
  assign o_dw_wr_base=base_saved;
  assign o_dw_wr_rows=32'd1;
  assign o_dw_wr_burst_len_m1=total_beats-8'd1;
  assign cancel_data=cancel_saved || packer_fault || ((i_flush || cancel_pending) && !packer_valid);
  assign packer_flush=packer_flush_pending;
  assign o_data_ready=(state==TRANSFER) && !cancel_data && !cancel_pending && !i_flush && !i_dma_abort && packer_ready;
  assign o_dw_src_wvalid=(state==TRANSFER) && (cancel_data ? sent_beats<total_beats : packer_valid);
  assign o_dw_src_wdata=cancel_data ? '0 : packer_data;
  assign o_dw_src_wmask=cancel_data ? '0 : packer_mask;
  wire start_bad_bridge = i_base[0] || (i_count == '0) || (i_count > p_count_width'(p_channels)) ||
      (input_end[32] && (|input_end[31:0]));
  s16_output_packer #(.p_bus_width(p_bus_width),.p_channels(p_channels),.p_skip_end_check(1'b1)) u_packer (
    .clk(clk),.rst_n(rst_n),.i_flush(packer_flush),.i_start(i_start && o_start_ready && !start_bad_bridge),
    .i_base(i_base),.i_count(i_count),.i_data_valid(i_data_valid && state==TRANSFER && !cancel_pending && !i_flush && !i_dma_abort),
    .o_data_ready(packer_ready),.i_channel(i_channel),.i_data(i_data),
    .o_write_valid(packer_valid),.i_write_ready(i_dw_src_wready && !cancel_data),
    .o_write_addr(packer_addr),.o_write_data(packer_data),.o_write_mask(packer_mask),
    .o_write_last(packer_last),.o_fault(packer_fault));
  // 仅状态机与控制/完成/错误标志保留异步复位。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= IDLE;
      error_saved <= 1'b0;
      cancel_saved <= 1'b0;
      cancel_pending <= 1'b0;
      packer_flush_pending <= 1'b0;
      write_response_seen <= 1'b0;
      o_done_int <= 1'b0;
      o_error_int <= 1'b0;
      o_cancelled_int <= 1'b0;
    end else begin
      o_done_int <= 1'b0;
      packer_flush_pending <= 1'b0;
      case (state)
        IDLE: if (i_start && o_start_ready) begin
          error_saved <= 1'b0;
          cancel_saved <= 1'b0;
          cancel_pending <= 1'b0;
          write_response_seen <= 1'b0;
          o_error_int <= 1'b0;
          o_cancelled_int <= 1'b0;
          if (start_bad_bridge) begin
            error_saved <= 1'b1;
            state <= DRAIN;
          end else begin
            state <= REQUEST;
          end
        end
        REQUEST: begin
          if (i_flush || i_dma_abort) begin
            cancel_saved <= 1'b1;
            packer_flush_pending <= 1'b1;
            state <= DRAIN;
          end else if (o_dw_wr_start) begin
            state <= TRANSFER;
          end
        end
        TRANSFER: begin
          if (i_dma_abort) begin
            cancel_saved <= 1'b1;
            cancel_pending <= 1'b0;
            packer_flush_pending <= 1'b1;
          end else if (i_flush || cancel_pending) begin
            if (packer_valid && !i_dw_src_wready) cancel_pending <= 1'b1;
            else begin
              cancel_saved <= 1'b1;
              cancel_pending <= 1'b0;
              packer_flush_pending <= 1'b1;
            end
          end
          if (packer_fault) error_saved <= 1'b1;
`ifdef NPU_SIM_ASSERT
          if (o_dw_src_wvalid && i_dw_src_wready) begin
            if (!cancel_data && (packer_addr != base_saved + (32'(sent_beats) * p_bytes) ||
                packer_last != (sent_beats + 8'd1 == total_beats))) begin
              error_saved <= 1'b1;
              cancel_saved <= 1'b1;
              packer_flush_pending <= 1'b1;
            end
          end
`endif
          if (i_dma_abort) state <= DRAIN;
          else if (i_dw_wr_done) begin
            case ({i_dw_wr_error, sent_beats == total_beats, i_flush, i_dma_abort,
                   packer_fault, cancel_saved, cancel_pending})
              7'b0100000: write_response_seen <= 1'b1;
              default: write_response_seen <= 1'b0;
            endcase
            if (i_dw_wr_error || sent_beats != total_beats) error_saved <= 1'b1;
            state <= DRAIN;
          end
        end
        DRAIN: begin
          if (i_flush || i_dma_abort) cancel_saved <= 1'b1;
          if (!i_dw_wr_busy && (i_dma_idle ||
              (write_response_seen && !error_saved && !cancel_saved && !cancel_pending && !i_flush && !i_dma_abort))) begin
            o_done_int <= 1'b1;
            o_error_int <= error_saved;
            o_cancelled_int <= cancel_saved || i_flush || i_dma_abort;
            state <= IDLE;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end

  // 基址与拍数计数器在 IDLE 启动时同步装载，无需异步复位。
  always_ff @(posedge clk) begin
    if (state == IDLE && i_start && o_start_ready) begin
      base_saved_word <= i_base[31:p_offset_width];
      total_beats <= 8'((32'(span_bytes) + p_bytes - 1) / p_bytes);
      sent_beats <= 8'd0;
    end else if (state == TRANSFER && o_dw_src_wvalid && i_dw_src_wready) begin
      sent_beats <= sent_beats + 8'd1;
    end
  end

`ifndef NPU_SIM_ASSERT
  wire _unused_packer_dbg = &{1'b0, packer_addr, packer_last};
`endif
  assign o_cancelled = o_cancelled_int;
  assign o_done = o_done_int;
  assign o_error = o_error_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_dw_vector_accum_grouped.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

module s16_dw_vector_accum_grouped (
  input wire clk,
  input wire rst_n,
  input wire i_flush,
  input wire i_initialize,
  input wire [1023:0] i_bias,
  input wire i_issue_valid,
  output wire o_issue_ready,
  input wire [4:0]    i_issue_base,
  input wire [7:0]    i_issue_mask,
  input wire [127:0]  i_activation,
  input wire [63:0]   i_weight,
  input wire i_snapshot_request,
  output wire o_snapshot_valid,
  input wire i_snapshot_ready,
  output wire [1023:0]      o_snapshot_data,
  output wire o_pending,
  output wire o_snapshot_overflow
);

  //! 0. Helper
  //! ---------

  localparam int unsigned p_lane_count  = 8;
  localparam int unsigned p_group_count = 2 * p_lane_count;
  logic signed [31:0] accum [p_group_count];
  logic signed [15:0] pending_act [p_lane_count];
  logic signed [7:0]  pending_wgt [p_lane_count];
  logic signed [23:0] pending_product [p_lane_count];
  logic signed [31:0] pending_accum_base [p_lane_count];
  logic signed [32:0] pending_mac_sum [p_lane_count];
  logic signed [63:0] bias [p_group_count];
  logic signed [63:0] snapshot_sum [p_group_count];
  logic signed [31:0] snapshot_accum [p_group_count];

  logic [p_lane_count-1:0] lane_overflow;
  logic [p_lane_count-1:0] pending_mask;

  logic legal_base;
  logic issue_ready;
  logic issue_fire;
  logic snapshot_valid;
  logic snapshot_fire;
  logic pending;
  logic pending_group;
  logic overflow_sticky;

  //! 1. Input Decode
  //! ---------------

  assign legal_base = (i_issue_base == 5'd0) || (i_issue_base == 5'd8);
  assign issue_ready = rst_n && !i_flush && !i_initialize &&
                       !i_snapshot_request && legal_base;
  assign issue_fire = i_issue_valid && issue_ready;

  assign snapshot_valid = rst_n && !i_flush && !i_initialize &&
                          i_snapshot_request && !pending;
  assign snapshot_fire = snapshot_valid && i_snapshot_ready;

  // 在发射边沿仅寄存激活与权重操作数（可被打包进 DSP48E1 AREG/BREG），
  // 乘加与溢出检查在 pending 周期基于已提交的 accum 完成，消除 BRAM -> DSP 组合路径。
  for (genvar lane = 0; lane < p_lane_count; lane++) begin : g_lane
    assign pending_product[lane] = pending_act[lane] * pending_wgt[lane];
    assign pending_accum_base[lane] = pending_group ?
        accum[lane + p_lane_count] : accum[lane];
    assign pending_mac_sum[lane] =
        {{1{pending_accum_base[lane][31]}}, pending_accum_base[lane]} +
        {{9{pending_product[lane][23]}}, pending_product[lane]};
    assign lane_overflow[lane] = pending && pending_mask[lane] &&
        (pending_mac_sum[lane][32] != pending_mac_sum[lane][31]);
  end

  //! 2. Register Update
  //! ------------------

  for (genvar lane = 0; lane < p_lane_count; lane++) begin : g_accumulator_update
    always_ff @(posedge clk) begin
      if (!i_flush) begin
        if (i_initialize || snapshot_fire) begin
          bias[lane] <= $signed(i_bias[64 * lane +: 64]);
          bias[lane + p_lane_count] <=
              $signed(i_bias[64 * (lane + p_lane_count) +: 64]);
          accum[lane] <= 32'sd0;
          accum[lane + p_lane_count] <= 32'sd0;
        end else if (pending && pending_mask[lane]) begin
          if (pending_group) begin
            accum[lane + p_lane_count] <= pending_mac_sum[lane][31:0];
          end else begin
            accum[lane] <= pending_mac_sum[lane][31:0];
          end
        end
      end
    end
  end

  // 无异步复位操作数与通道掩码寄存器，便于综合直接吸收到 DSP48E1 AREG/BREG。
  always_ff @(posedge clk) begin
    if (issue_fire) begin
      pending_group <= i_issue_base[3];
      pending_mask  <= i_issue_mask;
      for (int lane = 0; lane < p_lane_count; lane++) begin
        pending_act[lane] <= $signed(i_activation[16 * lane +: 16]);
        pending_wgt[lane] <= $signed(i_weight[8 * lane +: 8]);
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pending         <= 1'b0;
      overflow_sticky <= 1'b0;
    end else if (i_flush || i_initialize || snapshot_fire) begin
      pending         <= 1'b0;
      overflow_sticky <= 1'b0;
    end else begin
      if (|lane_overflow) begin
        overflow_sticky <= 1'b1;
      end
      pending <= issue_fire;
    end
  end

  //! 3. Output Generation
  //! --------------------

  assign o_issue_ready = issue_ready;
  assign o_snapshot_valid = snapshot_valid;
  assign o_pending = pending;
  // 快照仅在 pending 排空后有效，溢出与快照数据直接取已提交寄存器，
  // 彻底断开 DSP48E1 -> lane_overflow -> 共享存储写使能/状态寄存器的跨模块组合关键路径。
  assign o_snapshot_overflow = overflow_sticky;

  for (genvar lane = 0; lane < p_lane_count; lane++) begin : g_snapshot_output
    assign snapshot_accum[lane] = accum[lane];
    assign snapshot_accum[lane + p_lane_count] = accum[lane + p_lane_count];

    assign snapshot_sum[lane] = bias[lane] +
        {{32{snapshot_accum[lane][31]}}, snapshot_accum[lane]};
    assign snapshot_sum[lane + p_lane_count] =
        bias[lane + p_lane_count] +
        {{32{snapshot_accum[lane + p_lane_count][31]}},
         snapshot_accum[lane + p_lane_count]};
    assign o_snapshot_data[64 * lane +: 64] = snapshot_sum[lane];
    assign o_snapshot_data[64 * (lane + p_lane_count) +: 64] =
        snapshot_sum[lane + p_lane_count];
  end

endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_dw_backend.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 使用共享部分和存储、公共量化流水和DMA写回处理空间结果。
module s16_dw_backend #(parameter int p_bus_width=64, p_addr_width=12, p_channels=16, parameter bit p_defer_bias_add=1'b0) (
  input wire clk, rst_n, i_enable, i_flush, i_dma_abort, i_storage_error,
  input wire i_pool_mode, i_pool_start,
  output wire o_pool_start_ready,
  input wire [31:0] i_pool_address,
  input wire [4:0] i_pool_count,
  input wire i_pool_data_valid,
  output wire o_pool_data_ready,
  input wire [4:0] i_pool_channel,
  input wire signed [15:0] i_pool_data,
  input wire i_pool_cancel,
  output wire o_pool_write_done, o_pool_write_error, o_pool_write_busy,
  input wire i_snapshot_valid,
  output wire o_snapshot_ready,
  input wire [1023:0] i_snapshot_data,
  input wire signed [31:0] i_snapshot_word,
  input wire [4:0] i_snapshot_count,
  input wire [31:0] i_snapshot_address,
  output wire [4:0] o_param_index,
  input wire signed [31:0] i_param_multiplier,
  input wire signed [6:0] i_param_shift,
  input wire signed [15:0] i_activation_min, i_activation_max,
  output wire o_ps_write_en,
  output wire [p_addr_width-1:0] o_ps_write_addr,
  output wire [511:0] o_ps_write_data,
  output wire o_ps_read_en,
  output wire [p_addr_width-1:0] o_ps_read_addr,
  input wire i_ps_read_valid, i_ps_drain_ready,
  input wire [511:0] i_ps_read_data,
  output wire o_quant_req_valid,
  input wire i_quant_req_ready,
  output wire [4:0] o_quant_req_tag,
  output wire signed [63:0] o_quant_req_acc,
  output wire signed [31:0] o_quant_req_multiplier,
  output wire signed [6:0] o_quant_req_shift,
  output wire signed [15:0] o_quant_req_min, o_quant_req_max,
  input wire i_quant_rsp_valid,
  output wire o_quant_rsp_ready,
  input wire [4:0] i_quant_rsp_tag,
  input wire signed [15:0] i_quant_rsp_data,
  input wire i_quant_rsp_error,
  output wire o_quant_flush,
  input wire i_quant_idle,
  output wire o_dw_wr_req,
  input wire i_dw_wr_granted,
  output wire o_dw_wr_start,
  output wire [31:0] o_dw_wr_base, o_dw_wr_rows,
  output wire [7:0] o_dw_wr_burst_len_m1,
  output wire [p_bus_width-1:0] o_dw_src_wdata,
  output wire [p_bus_width/8-1:0] o_dw_src_wmask,
  output wire o_dw_src_wvalid,
  input wire i_dw_src_wready, i_dw_wr_busy, i_dw_wr_done, i_dw_wr_error, i_dma_idle,
  output wire o_snapshot_retired, o_busy, o_range_error, o_bus_error
);
  logic snapshot_ready_internal,slot,quant_valid,quant_ready,quant_busy,quant_fault;
  logic quant_range_fault,quant_storage_fault,bridge_ready,bridge_done,bridge_error,bridge_cancelled;
  logic [3:0] param_index;
  logic [4:0] quant_tag;
  logic signed [15:0] quant_result;
  logic inflight,pool_inflight,bridge_owner_pool,range_saved,bus_saved,bridge_data_ready;
  logic pool_start_fire,dw_start_fire;
  logic snapshot_ready_next, snapshot_ready_q;
  assign snapshot_ready_next = snapshot_ready_internal && bridge_ready && !inflight && !pool_inflight && !i_pool_mode &&
      !i_flush && !i_dma_abort && !o_range_error && !o_bus_error;
  // 寄存输出快照就绪信号，隔离 s16_dw_backend 到 vector_engine / shared_storage 的长组合链。
  assign o_snapshot_ready = snapshot_ready_q && !i_flush && !i_dma_abort;
  assign o_pool_start_ready=i_pool_mode && bridge_ready && !inflight && !pool_inflight && !i_flush &&
      !i_dma_abort && !i_pool_cancel && !o_range_error && !o_bus_error;
  assign pool_start_fire=i_pool_start && o_pool_start_ready;
  assign dw_start_fire=i_snapshot_valid && o_snapshot_ready;
  assign quant_ready=!bridge_owner_pool && bridge_data_ready;
  assign o_pool_data_ready=bridge_owner_pool && pool_inflight && bridge_data_ready;
  assign o_pool_write_done=bridge_done && bridge_owner_pool;
  assign o_pool_write_error=bridge_owner_pool && (bridge_error || bridge_cancelled);
  assign o_pool_write_busy=pool_inflight;
  assign o_param_index={1'b0,param_index};
  assign o_busy=inflight || pool_inflight || quant_busy;
  assign o_range_error=range_saved || quant_range_fault;
  assign o_bus_error=bus_saved || quant_storage_fault || (bridge_done && bridge_error);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      slot<=0;inflight<=0;pool_inflight<=0;bridge_owner_pool<=0;range_saved<=0;bus_saved<=0;snapshot_ready_q<=0;
    end else if (i_flush) begin
      if (bridge_done) begin inflight<=0;pool_inflight<=0;end
      range_saved<=0;bus_saved<=0;snapshot_ready_q<=0;
    end else begin
      if (dw_start_fire) begin slot<=!slot;inflight<=1;bridge_owner_pool<=0;end
      if (pool_start_fire) begin pool_inflight<=1;bridge_owner_pool<=1;end
      if (quant_range_fault) range_saved<=1;
      if (quant_storage_fault || (bridge_done && bridge_error)) bus_saved<=1;
      if (bridge_done) begin inflight<=0;pool_inflight<=0;end
      snapshot_ready_q <= (dw_start_fire || pool_start_fire) ? 1'b0 : snapshot_ready_next;
    end
  end
  assign o_snapshot_retired=bridge_done && !bridge_owner_pool && !bridge_error && !bridge_cancelled && !o_range_error && !o_bus_error;
  s16_shared_nmsis_param_path #(.p_addr_width(p_addr_width), .p_defer_bias_add(p_defer_bias_add)) u_quant (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush || (bridge_done && (bridge_error || bridge_cancelled))),
    .i_storage_error(i_storage_error),.i_snapshot_valid(i_snapshot_valid && o_snapshot_ready),
    .o_snapshot_ready(snapshot_ready_internal),.i_snapshot_slot(slot),.i_snapshot_count(i_snapshot_count),.i_snapshot_data(i_snapshot_data),.i_snapshot_word(i_snapshot_word),
    .o_param_index(param_index),.i_param_multiplier(i_param_multiplier),.i_param_shift(i_param_shift),
    .i_activation_min(i_activation_min),.i_activation_max(i_activation_max),
    .o_ps_write_en(o_ps_write_en),.o_ps_write_addr(o_ps_write_addr),.o_ps_write_data(o_ps_write_data),
    .o_ps_read_en(o_ps_read_en),.o_ps_read_addr(o_ps_read_addr),.i_ps_read_valid(i_ps_read_valid),.i_ps_read_data(i_ps_read_data),
    .i_ps_drain_ready(i_ps_drain_ready),.o_quant_req_valid(o_quant_req_valid),.i_quant_req_ready(i_quant_req_ready),
    .o_quant_req_tag(o_quant_req_tag),.o_quant_req_acc(o_quant_req_acc),.o_quant_req_multiplier(o_quant_req_multiplier),
    .o_quant_req_shift(o_quant_req_shift),.o_quant_req_min(o_quant_req_min),.o_quant_req_max(o_quant_req_max),
    .i_quant_rsp_valid(i_quant_rsp_valid),.o_quant_rsp_ready(o_quant_rsp_ready),.i_quant_rsp_tag(i_quant_rsp_tag),
    .i_quant_rsp_data(i_quant_rsp_data),.i_quant_rsp_error(i_quant_rsp_error),.o_quant_flush(o_quant_flush),.i_quant_idle(i_quant_idle),
    .o_result_valid(quant_valid),.i_result_ready(quant_ready),.o_result_tag(quant_tag),.o_result(quant_result),
    .o_busy(quant_busy),.o_fault(quant_fault),.o_range_fault(quant_range_fault),.o_storage_fault(quant_storage_fault));
  s16_output_dma_bridge #(.p_bus_width(p_bus_width), .p_channels(p_channels)) u_write (
    .clk(clk),.rst_n(rst_n),.i_flush(i_flush || i_storage_error || (bridge_owner_pool ? i_pool_cancel : quant_fault)),.i_dma_abort(i_dma_abort),
    .i_start(dw_start_fire || pool_start_fire),.o_start_ready(bridge_ready),
    .i_base(i_pool_mode ? i_pool_address : i_snapshot_address),.i_count(i_pool_mode ? i_pool_count : i_snapshot_count),
    .i_data_valid(bridge_owner_pool ? i_pool_data_valid : quant_valid),.o_data_ready(bridge_data_ready),
    .i_channel(bridge_owner_pool ? i_pool_channel : {1'b0,quant_tag[3:0]}),.i_data(bridge_owner_pool ? i_pool_data : quant_result),
    .o_dw_wr_req(o_dw_wr_req),.i_dw_wr_granted(i_dw_wr_granted),.o_dw_wr_start(o_dw_wr_start),.o_dw_wr_base(o_dw_wr_base),
    .o_dw_wr_rows(o_dw_wr_rows),.o_dw_wr_burst_len_m1(o_dw_wr_burst_len_m1),.o_dw_src_wdata(o_dw_src_wdata),
    .o_dw_src_wmask(o_dw_src_wmask),.o_dw_src_wvalid(o_dw_src_wvalid),.i_dw_src_wready(i_dw_src_wready),
    .i_dw_wr_busy(i_dw_wr_busy),.i_dw_wr_done(i_dw_wr_done),.i_dw_wr_error(i_dw_wr_error),.i_dma_idle(i_dma_idle),
    .o_done(bridge_done),.o_error(bridge_error),.o_cancelled(bridge_cancelled));
endmodule

`default_nettype wire
