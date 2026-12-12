// SPDX-License-Identifier: Apache-2.0
// =============================================================================
// 模块名称：vector_writeback
// 功能说明：向量结果写回合并与总线对齐发送模块。
//           接收向量计算单元输出的 32 位通道结果（支持完整 32 位字模式与低 8 位
//           字节打包模式），在本地待写队列中按连续字节地址合并突发，并在满足发布
//           条件后向共享 DMA 仲裁器申请写通道，按总线宽度逐拍旋转对齐并生成字节
//           写掩码输出。
//           关键优化设计：
//           1. 将待写队列与在途载荷改为扁平打包向量，消除综合器按多端口存储展开
//              生成的大量逐字节写多路器；
//           2. 通用合并路径采用基 4（每级 4:1 LUT6）桶形移位器，并将字节模式超界
//              零填充复用 ge_pending[entry - TILE] 下沉至待写寄存器同步清零端，
//              消除 byte_end 加法器与 48 组独立比较器；
//           3. 以单寄存器 remaining_q 与寄存首拍可用字节数 avail_q 替代原有减法-
//              比较-加回链，将末拍判定与控制路径关键组合逻辑深度压降至 <= 7 级；
//           4. 读出端以偏置索引 group_m1_q 符号位直接表征有效，消除 8 组减 1 进位
//              链，并以基 4/基 2 旋转树驱动总线对齐输出。
// =============================================================================
`default_nettype none

module vector_writeback #(
  parameter int TILE                  = 16,
  parameter int BUS_WIDTH             = 64,
  localparam int COUNT_WIDTH           = $clog2(4 * TILE + 1),
  parameter bit p_coalesce_bytes_only = 1'b0
) (
  input  wire logic                     clk,                 // 模块工作时钟
  input  wire logic                     rst_n,               // 低有效异步复位输入
  input  wire logic                     request_valid,       // 本次向量结果写回请求有效
  output logic                          request_ready,       // 能够接收本次向量结果及写回描述符
  input  wire logic [31:0]              request_address,     // 本次结果的目标字节地址
  input  wire logic [COUNT_WIDTH-1:0]   request_bytes,       // 本次结果包含的有效字节数
  input  wire logic                     request_byte_output, // 每个 32 位结果仅输出其低 8 位
  input  wire logic [32*TILE-1:0]       result_words,        // 按通道排列的 32 位计算结果
  input  wire logic                     request_coalesce = 1'b0, // 允许与相邻地址的待写结果合并
  input  wire logic                     request_last     = 1'b1, // 该请求为当前结果序列的最后一项
  input  wire logic                     flush            = 1'b0, // 将当前已缓存的结果立即发布至写入器
  output logic                          busy,                // 仍有待发送结果或在途写事务
  output logic                          done,                // 当前结果序列的写回完成脉冲
  output logic                          error,               // 当前结果序列发生写回错误脉冲
  output logic                          wr_req,              // 向共享 DMA 仲裁器请求写入资源
  output logic                          wr_start,            // 在获得授权后启动本次写事务
  input  wire logic                     wr_granted,          // 共享 DMA 仲裁器授予写入资源
  output logic      [31:0]              wr_base_addr,        // 当前写事务的对齐起始字节地址
  output logic      [31:0]              wr_row_stride,       // 当前写事务相邻行的字节间隔（固定 0）
  output logic      [31:0]              wr_rows_to_write,    // 当前写事务需要输出的行数（固定 1）
  output logic      [7:0]               wr_burst_len_m1,     // 当前写事务突发拍数减一
  output logic      [BUS_WIDTH-1:0]     src_wdata,           // 当前待发送的总线写数据
  output logic      [BUS_WIDTH/8-1:0]   src_wmask,           // 当前总线写数据的有效字节掩码
  output logic                          src_wvalid,          // 当前待发送的总线写数据有效
  input  wire logic                     src_wready,          // 下游写入器允许接收本拍数据
  input  wire logic                     wr_done,             // 下游写入器完成当前写事务
  input  wire logic                     wr_error             // 下游写入器报告当前写事务错误
);
  //! 0. 常量、队列存储与事务状态
  //! -----------------------------
  localparam int BUS_BYTES          = BUS_WIDTH / 8;
  localparam int BUS_SHIFT          = $clog2(BUS_BYTES);
  localparam int CAPACITY           = 4 * TILE;
  localparam int SHIFT_BITS         = $clog2(CAPACITY);
  localparam int PAYLOAD_GROUPS     = (CAPACITY + BUS_BYTES - 1) / BUS_BYTES;
  localparam int PAYLOAD_GROUP_BITS = (PAYLOAD_GROUPS <= 1) ? 1 : $clog2(PAYLOAD_GROUPS);
  localparam int GROUP_M1_WIDTH     = PAYLOAD_GROUP_BITS + 1;
  localparam int AVAIL_WIDTH        = BUS_SHIFT + 1;
  localparam int ARITH_WIDTH        = (COUNT_WIDTH > BUS_SHIFT) ? (COUNT_WIDTH + 1) : (BUS_SHIFT + 2);
  localparam int ROT_STAGES         = (BUS_SHIFT <= 1) ? 1 : ((BUS_SHIFT + 1) / 2);

  typedef enum logic [1:0] {IDLE, REQUEST, DATA, RESPONSE} state_t;
  state_t c_st, n_st;

  logic [31:0]                         base_address, pending_address;
  logic [COUNT_WIDTH-1:0]              remaining_q, pending_bytes;
  logic [AVAIL_WIDTH-1:0]              avail_q;
  logic [BUS_SHIFT-1:0]                lane_offset, first_bank;
  logic [7:0]                          burst_length;
  logic [BUS_BYTES*GROUP_M1_WIDTH-1:0] group_m1_q;
  logic [8*CAPACITY-1:0]               pending_data, payload_data;
  logic [8*CAPACITY-1:0]               request_aligned_data;
  logic [CAPACITY-1:0]                 ge_pending;
  logic                                pending_last, append_compatible, append_fits;
  logic                                request_fire, publish_fire, data_fire;
  logic                                can_publish_state, last_beat;
  logic [COUNT_WIDTH:0]                appended_bytes;
  logic [32:0]                         pending_end_address;
  (* keep = 1 *) logic [3:0]           append_address_byte_equal;
  logic [ARITH_WIDTH-1:0]              pending_span;
  logic [BUS_WIDTH-1:0]                bank_bytes;
  logic [BUS_WIDTH-1:0]                rotation_stage [ROT_STAGES + 1];

  //! 1. 追加条件判定、事件生成与输入数据对齐
  //! -----------------------------------------
  assign appended_bytes = {1'b0, pending_bytes} + {1'b0, request_bytes};

  // 各字节独立比较连续地址，最后仅归并四个字节比较结果。
  generate
    for (genvar part = 0; part < 4; part++) begin : g_append_address_compare
      assign append_address_byte_equal[part] =
          (request_address[part * 8 +: 8] == pending_end_address[part * 8 +: 8]);
    end
  endgenerate

  assign append_compatible = (pending_bytes == '0) ||
      (request_coalesce && (!p_coalesce_bytes_only || request_byte_output) &&
       !pending_end_address[32] && (&append_address_byte_equal));
  assign append_fits       = (appended_bytes <= (COUNT_WIDTH + 1)'(CAPACITY));
  assign can_publish_state = (c_st == IDLE) || ((c_st == RESPONSE) && wr_done && !wr_error);

  // 满队列、末尾标记、主动 flush 或地址不连续时尽早将待写数据发布进入写事务。
  assign publish_fire = can_publish_state && (pending_bytes != '0) &&
      (pending_last || flush || (pending_bytes == COUNT_WIDTH'(CAPACITY)) ||
       (request_valid && (!append_compatible || !append_fits)));

  assign request_ready = !pending_last && append_compatible && append_fits &&
      !(can_publish_state && (pending_bytes != '0) &&
        (flush || (pending_bytes == COUNT_WIDTH'(CAPACITY))));

  assign request_fire = request_valid && request_ready;
  assign data_fire    = (c_st == DATA) && src_wready;
  assign last_beat    = (ARITH_WIDTH'(remaining_q) <= ARITH_WIDTH'(avail_q));
  assign pending_span = ARITH_WIDTH'(pending_address[BUS_SHIFT-1:0]) +
      ARITH_WIDTH'(pending_bytes) + ARITH_WIDTH'(BUS_BYTES - 1);

  // 按合并模式构造对齐后的请求字节流；通用模式采用基 4 移位树，零填充延迟至寄存器清零端。
  generate
    if (p_coalesce_bytes_only && ((TILE & (TILE - 1)) == 0)) begin : g_byte_coalescing
      localparam int TILE_SHIFT   = $clog2(TILE);
      localparam int B_ROT_STAGES = (TILE_SHIFT <= 1) ? 1 : ((TILE_SHIFT + 1) / 2);
      logic [8*TILE-1:0] byte_rotation [0:B_ROT_STAGES];

      for (genvar lane = 0; lane < TILE; lane++) begin : g_lane
        assign byte_rotation[0][8 * lane +: 8] = result_words[32 * lane +: 8];
      end

      for (genvar stage = 0; stage < B_ROT_STAGES; stage++) begin : g_rotation
        localparam int BIT_LO = 2 * stage;
        localparam int STRIDE = 1 << BIT_LO;
        if ((BIT_LO + 1) < TILE_SHIFT) begin : g_radix4
          logic [1:0] rot_sel;
          assign rot_sel = pending_bytes[BIT_LO +: 2];
          for (genvar lane = 0; lane < TILE; lane++) begin : g_lane_r4
            localparam int SRC0 = lane;
            localparam int SRC1 = (lane + TILE - STRIDE) % TILE;
            localparam int SRC2 = (lane + TILE - 2 * STRIDE) % TILE;
            localparam int SRC3 = (lane + TILE - 3 * STRIDE) % TILE;
            logic [7:0] sel_byte;
            always_comb begin
              case (rot_sel)
                2'd0:    sel_byte = byte_rotation[stage][8 * SRC0 +: 8];
                2'd1:    sel_byte = byte_rotation[stage][8 * SRC1 +: 8];
                2'd2:    sel_byte = byte_rotation[stage][8 * SRC2 +: 8];
                default: sel_byte = byte_rotation[stage][8 * SRC3 +: 8];
              endcase
            end
            assign byte_rotation[stage + 1][8 * lane +: 8] = sel_byte;
          end
        end else begin : g_radix2
          localparam int SHIFT_BITS_L = 8 * STRIDE;
          assign byte_rotation[stage + 1] = pending_bytes[BIT_LO] ?
              {byte_rotation[stage][8 * TILE - SHIFT_BITS_L - 1:0],
               byte_rotation[stage][8 * TILE - 1:8 * TILE - SHIFT_BITS_L]} :
              byte_rotation[stage];
        end
      end

      for (genvar entry = 0; entry < CAPACITY; entry++) begin : g_entry
        assign request_aligned_data[8 * entry +: 8] = !request_byte_output ?
            result_words[8 * entry +: 8] :
            byte_rotation[B_ROT_STAGES][8 * (entry % TILE) +: 8];
      end
    end else begin : g_general_coalescing
      localparam int R4_STAGES = (SHIFT_BITS <= 1) ? 1 : ((SHIFT_BITS + 1) / 2);
      logic [8*CAPACITY-1:0] request_shift [0:R4_STAGES];

      // 仅对 1..TILE-1 字节做 byte/word 选择；第 0 字节与高字节直通，越界清零交由同步复位。
      for (genvar entry = 0; entry < CAPACITY; entry++) begin : g_request_byte
        if ((entry > 0) && (entry < TILE)) begin : g_byte_output
          assign request_shift[0][8 * entry +: 8] = request_byte_output ?
              result_words[32 * entry +: 8] : result_words[8 * entry +: 8];
        end else begin : g_word_output
          assign request_shift[0][8 * entry +: 8] = result_words[8 * entry +: 8];
        end
      end

      // 基 4 桶形左移：每级按 pending_bytes 的 2 位执行 4:1 选择，低于移位量的位置不会写入。
      for (genvar stage = 0; stage < R4_STAGES; stage++) begin : g_request_shift
        localparam int BIT_LO = 2 * stage;
        localparam int STRIDE = 1 << BIT_LO;
        if ((BIT_LO + 1) < SHIFT_BITS) begin : g_radix4
          logic [1:0] sh_sel;
          assign sh_sel = pending_bytes[BIT_LO +: 2];
          for (genvar entry = 0; entry < CAPACITY; entry++) begin : g_entry
            if (entry < STRIDE) begin : g_passthrough
              assign request_shift[stage + 1][8 * entry +: 8] = request_shift[stage][8 * entry +: 8];
            end else begin : g_mux4
              logic [7:0] d0, d1, d2, d3;
              assign d0 = request_shift[stage][8 * entry +: 8];
              assign d1 = request_shift[stage][8 * (entry - STRIDE) +: 8];
              assign d2 = (entry >= 2 * STRIDE) ? request_shift[stage][8 * (entry - 2 * STRIDE) +: 8] : d0;
              assign d3 = (entry >= 3 * STRIDE) ? request_shift[stage][8 * (entry - 3 * STRIDE) +: 8] : d0;
              logic [7:0] sel_byte;
              always_comb begin
                case (sh_sel)
                  2'd0:    sel_byte = d0;
                  2'd1:    sel_byte = d1;
                  2'd2:    sel_byte = d2;
                  default: sel_byte = d3;
                endcase
              end
              assign request_shift[stage + 1][8 * entry +: 8] = sel_byte;
            end
          end
        end else begin : g_radix2
          for (genvar entry = 0; entry < CAPACITY; entry++) begin : g_entry
            if (entry >= STRIDE) begin : g_in_range
              assign request_shift[stage + 1][8 * entry +: 8] = pending_bytes[BIT_LO] ?
                  request_shift[stage][8 * (entry - STRIDE) +: 8] :
                  request_shift[stage][8 * entry +: 8];
            end else begin : g_unused_position
              assign request_shift[stage + 1][8 * entry +: 8] = request_shift[stage][8 * entry +: 8];
            end
          end
        end
      end

      assign request_aligned_data = request_shift[R4_STAGES];
    end
  endgenerate

  //! 2. 队列存储与写事务状态机
  //! ---------------------------
  // 统一计算 entry >= pending_bytes，高字节同步清零直接复用 ge_pending[entry - TILE]。
  generate
    for (genvar entry = 0; entry < CAPACITY; entry++) begin : g_ge_pending
      assign ge_pending[entry] = (COUNT_WIDTH'(entry) >= pending_bytes);
    end
  endgenerate

  // 待写队列与在途载荷分开寄存，写出停顿期间在途数据保持稳定。
  generate
    for (genvar entry = 0; entry < CAPACITY; entry++) begin : g_payload_storage
      logic entry_write_en;
      assign entry_write_en = request_fire && ge_pending[entry] &&
                              ((COUNT_WIDTH + 1)'(entry) < appended_bytes);

      if (entry < TILE) begin : g_low_byte
        always_ff @(posedge clk) begin
          if (entry_write_en) begin
            pending_data[8 * entry +: 8] <= request_aligned_data[8 * entry +: 8];
          end
          if (publish_fire) begin
            payload_data[8 * entry +: 8] <= pending_data[8 * entry +: 8];
          end
        end
      end else begin : g_high_byte
        // 字节输出模式下 entry >= pending_bytes + TILE 等价于 ge_pending[entry - TILE]。
        logic entry_zero_clear;
        assign entry_zero_clear = entry_write_en && request_byte_output &&
                                  ge_pending[entry - TILE];
        always_ff @(posedge clk) begin
          if (entry_zero_clear) begin
            pending_data[8 * entry +: 8] <= 8'd0;
          end else if (entry_write_en) begin
            pending_data[8 * entry +: 8] <= request_aligned_data[8 * entry +: 8];
          end
          if (publish_fire) begin
            payload_data[8 * entry +: 8] <= pending_data[8 * entry +: 8];
          end
        end
      end
    end
  endgenerate

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pending_bytes       <= '0;
      pending_last        <= 1'b0;
      pending_address     <= '0;
      pending_end_address <= '0;
    end else if (publish_fire) begin
      pending_bytes <= '0;
      pending_last  <= 1'b0;
    end else if (request_fire) begin
      if (pending_bytes == '0) begin
        pending_address <= request_address;
      end
      // 接收时记录下一连续字节地址，后续追加检查直接比较已保存的末地址。
      pending_end_address <= {1'b0, request_address} + 33'(request_bytes);
      pending_bytes       <= appended_bytes[COUNT_WIDTH-1:0];
      pending_last        <= request_last || !request_coalesce ||
                             (p_coalesce_bytes_only && !request_byte_output);
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      c_st <= IDLE;
    end else begin
      c_st <= n_st;
    end
  end

  always_comb begin
    n_st = c_st;
    case (c_st)
      IDLE: begin
        if (publish_fire) begin
          n_st = REQUEST;
        end
      end
      REQUEST: begin
        if (wr_granted) begin
          n_st = DATA;
        end
      end
      DATA: begin
        if (data_fire && last_beat) begin
          n_st = RESPONSE;
        end
      end
      RESPONSE: begin
        if (wr_done) begin
          n_st = publish_fire ? REQUEST : IDLE;
        end
      end
      default: begin
        n_st = IDLE;
      end
    endcase
  end

  always_ff @(posedge clk) begin
    if (publish_fire) begin
      base_address <= {pending_address[31:BUS_SHIFT], {BUS_SHIFT{1'b0}}};
      burst_length <= 8'((pending_span >> BUS_SHIFT) - 1'b1);
      remaining_q  <= pending_bytes;
      lane_offset  <= pending_address[BUS_SHIFT-1:0];
      avail_q      <= AVAIL_WIDTH'(BUS_BYTES) - AVAIL_WIDTH'(pending_address[BUS_SHIFT-1:0]);
      first_bank   <= BUS_SHIFT'(0) - pending_address[BUS_SHIFT-1:0];
    end else if (data_fire) begin
      remaining_q <= last_beat ? '0 : (remaining_q - COUNT_WIDTH'(avail_q));
      lane_offset <= '0;
      avail_q     <= AVAIL_WIDTH'(BUS_BYTES);
    end
  end

  generate
    for (genvar bank = 0; bank < BUS_BYTES; bank++) begin : g_byte_bank
      logic [7:0]                   payload_slice [PAYLOAD_GROUPS];
      logic [GROUP_M1_WIDTH-1:0]    group_m1_bank;
      logic                         group_valid;
      logic                         init_valid;

      for (genvar grp = 0; grp < PAYLOAD_GROUPS; grp++) begin : g_group
        localparam int PAYLOAD_INDEX = grp * BUS_BYTES + bank;
        if (PAYLOAD_INDEX < CAPACITY) begin : g_payload
          assign payload_slice[grp] = payload_data[8 * PAYLOAD_INDEX +: 8];
        end else begin : g_padding
          assign payload_slice[grp] = 8'd0;
        end
      end

      assign group_m1_bank = group_m1_q[bank * GROUP_M1_WIDTH +: GROUP_M1_WIDTH];
      assign group_valid   = !group_m1_bank[GROUP_M1_WIDTH-1] &&
                             (int'(group_m1_bank[PAYLOAD_GROUP_BITS-1:0]) < PAYLOAD_GROUPS);
      assign bank_bytes[8 * bank +: 8] = group_valid ?
          payload_slice[group_m1_bank[PAYLOAD_GROUP_BITS-1:0]] : 8'd0;

      assign init_valid =
          (BUS_SHIFT + 1)'(pending_address[BUS_SHIFT-1:0]) < (BUS_SHIFT + 1)'(BUS_BYTES - bank);

      always_ff @(posedge clk) begin
        if (publish_fire) begin
          group_m1_q[bank * GROUP_M1_WIDTH +: GROUP_M1_WIDTH] <=
              init_valid ? GROUP_M1_WIDTH'(0) : {GROUP_M1_WIDTH{1'b1}};
        end else if (data_fire) begin
          group_m1_q[bank * GROUP_M1_WIDTH +: GROUP_M1_WIDTH] <=
              group_m1_bank + GROUP_M1_WIDTH'(1);
        end
      end
    end
  endgenerate

  //! 3. 总线数据旋转对齐、掩码与完成状态输出
  //! -----------------------------------------
  assign rotation_stage[0] = bank_bytes;
  generate
    for (genvar stage = 0; stage < ROT_STAGES; stage++) begin : g_rotation
      localparam int BIT_LO = 2 * stage;
      localparam int STRIDE = 1 << BIT_LO;
      if ((BIT_LO + 1) < BUS_SHIFT) begin : g_radix4
        logic [1:0] rot_sel;
        assign rot_sel = first_bank[BIT_LO +: 2];
        for (genvar lane = 0; lane < BUS_BYTES; lane++) begin : g_lane_r4
          localparam int SRC0 = lane;
          localparam int SRC1 = (lane + STRIDE) % BUS_BYTES;
          localparam int SRC2 = (lane + 2 * STRIDE) % BUS_BYTES;
          localparam int SRC3 = (lane + 3 * STRIDE) % BUS_BYTES;
          logic [7:0] sel_byte;
          always_comb begin
            case (rot_sel)
              2'd0:    sel_byte = rotation_stage[stage][8 * SRC0 +: 8];
              2'd1:    sel_byte = rotation_stage[stage][8 * SRC1 +: 8];
              2'd2:    sel_byte = rotation_stage[stage][8 * SRC2 +: 8];
              default: sel_byte = rotation_stage[stage][8 * SRC3 +: 8];
            endcase
          end
          assign rotation_stage[stage + 1][8 * lane +: 8] = sel_byte;
        end
      end else begin : g_radix2
        localparam int SHIFT_BITS_L = 8 * STRIDE;
        assign rotation_stage[stage + 1] = first_bank[BIT_LO] ?
            {rotation_stage[stage][SHIFT_BITS_L - 1:0],
             rotation_stage[stage][BUS_WIDTH - 1:SHIFT_BITS_L]} :
            rotation_stage[stage];
      end
    end
  endgenerate

  assign busy             = (c_st != IDLE) || (pending_bytes != '0);
  assign done             = (c_st == RESPONSE) && wr_done;
  assign error            = done && wr_error;
  assign wr_req           = (c_st == REQUEST);
  assign wr_start         = wr_req && wr_granted;
  assign wr_base_addr     = base_address;
  assign wr_row_stride    = 32'd0;
  assign wr_rows_to_write = 32'd1;
  assign wr_burst_len_m1  = burst_length;
  assign src_wvalid       = (c_st == DATA);
  assign src_wdata        = rotation_stage[ROT_STAGES];

  generate
    for (genvar lane = 0; lane < BUS_BYTES; lane++) begin : g_write_mask
      logic [BUS_SHIFT-1:0] byte_distance;
      // 每个字节通道直接比较剩余字节数与距首字节的距离，独立生成写掩码。
      assign byte_distance   = BUS_SHIFT'(lane) - lane_offset;
      assign src_wmask[lane] = (BUS_SHIFT'(lane) >= lane_offset) &&
                               (ARITH_WIDTH'(remaining_q) > ARITH_WIDTH'(byte_distance));
    end
  endgenerate
endmodule

`default_nettype wire
