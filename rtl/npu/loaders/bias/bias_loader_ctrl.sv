// 两个数据存储体保存偏置分组，命中时复用驻留数据，未命中时请求 DMA 装载。

`default_nettype none

module bias_loader_ctrl #(
    parameter int unsigned SIZE      = 8,
    parameter int unsigned BUS_WIDTH = 32,
    parameter int unsigned REG_WIDTH = 32,
    parameter int unsigned COUNT_WIDTH = REG_WIDTH,
    parameter int unsigned GROUP_BLOCKS_MAX = 1
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,

    input wire                 init_cfg /* 接收任务参数并初始化当前模块 */,
    input wire [REG_WIDTH-1:0] bias_base /* 偏置数组的首字节地址，零表示不使用偏置 */,
    input wire [REG_WIDTH-1:0] m /* 输出矩阵列数 */,
    input wire [REG_WIDTH-1:0] bias_step_blocks /* 每次偏置切换前进的偏置块数 */,
    input wire                 bias_switch /* 切换到下一偏置分组 */,
    input wire                 bias_last_loop /* 当前任务已进入最后一个偏置复用循环 */,

    output wire                 load_bias_req /* 请求共享 DMA 装载偏置分组 */,
    input wire                 load_bias_granted /* 偏置装载请求已获得共享 DMA 授予 */,

    input wire                 dma_done /* DMA 接口：本次块传输完成 */,
    input wire                 load_block_valid /* 缓冲区确认一个偏置块已经写入完成 */,
    input wire                 load_block_bank /* 已写入完成偏置块所属的存储体 */,

    output wire                 dma_start /* DMA 接口：启动本次块传输 */,
    output wire [REG_WIDTH-1:0] dma_base_addr /* DMA 接口：本次传输的首字节地址 */,
    output wire [REG_WIDTH-1:0] dma_rows_to_read /* DMA 接口：本次块传输的行数 */,
    output wire [7:0]           dma_burst_len_m1 /* DMA 接口：每行突发传输拍数减一 */,
    output wire [COUNT_WIDTH-1:0] dma_row_offset /* 当前 DMA 数据在目标偏置分组内的行偏移 */,
    output wire                 load_group_done /* 目标偏置分组的全部块装载完成 */,
    output wire                 load_bank /* 当前 DMA 装载写入的偏置存储体 */,

    output wire [COUNT_WIDTH-1:0] current_block_idx /* 当前正在使用的偏置分组起始块编号 */,
    output wire [COUNT_WIDTH-1:0] load_block_idx /* 当前正在装载的偏置块编号 */,
    output wire [COUNT_WIDTH-1:0] group_blocks_needed /* 当前偏置分组实际需要的块数 */,
    output wire [COUNT_WIDTH-1:0] o_current_block_idx_nxt /* 偏置分组切换后的起始块编号 */,
    output wire [COUNT_WIDTH-1:0] o_group_blocks_needed_nxt /* 下一偏置分组实际需要的块数 */,
    output wire [COUNT_WIDTH:0]   o_current_block_end_nxt /* 偏置分组切换后的末端块编号 */,
    output wire [COUNT_WIDTH-1:0] load_blocks_count /* 本次装载已完成的偏置块数 */,
    output wire                 active_bank /* 当前供阵列读取的偏置存储体 */,
    output wire                 switch_pending /* 等待目标偏置分组就绪的切换请求 */
);
  logic load_bias_req_int;
  logic dma_start_int;
  logic [REG_WIDTH-1:0] dma_base_addr_int;
  localparam int unsigned SIZE_SHIFT = $clog2(SIZE);
  localparam int unsigned BLOCK_ADDR_SHIFT = SIZE_SHIFT + 2;
  localparam int unsigned CNT_W = (COUNT_WIDTH < 1) ? 1 : COUNT_WIDTH;
  localparam int unsigned LOAD_CNT_BITS = $clog2(33'(GROUP_BLOCKS_MAX) + 33'd1);
  localparam int unsigned LOAD_CNT_W = (LOAD_CNT_BITS < 1) ? 1 :
      ((LOAD_CNT_BITS < CNT_W) ? LOAD_CNT_BITS : CNT_W);
  localparam int unsigned LAST_ELEM_W = $clog2(SIZE + 1);
  localparam int unsigned BUS_WORDS = (BUS_WIDTH / 32 > 0) ? (BUS_WIDTH / 32) : 1;
  localparam int unsigned BUS_WORD_SHIFT = (BUS_WORDS > 1) ? $clog2(BUS_WORDS) : 0;
  localparam bit BUS_WORDS_POW2 = (BUS_WORDS > 0) && ((BUS_WORDS & (BUS_WORDS - 1)) == 0);
  typedef logic [CNT_W-1:0] count_t;
  typedef logic [LOAD_CNT_W-1:0] load_count_t;
  typedef logic [LAST_ELEM_W-1:0] last_elem_t;

  load_count_t dma_rows_to_read_r;
  logic [7:0] dma_burst_len_m1_int;
  load_count_t dma_row_offset_r;
  logic load_bank_int;
  logic [COUNT_WIDTH-1:0] current_block_idx_int;
  logic [COUNT_WIDTH-1:0] load_block_idx_int;
  logic [COUNT_WIDTH-1:0] group_blocks_needed_int;
  logic [COUNT_WIDTH-1:0] o_current_block_idx_nxt_int;
  logic [COUNT_WIDTH-1:0] o_group_blocks_needed_nxt_int;
  logic [COUNT_WIDTH:0]   current_block_end_int;
  logic [COUNT_WIDTH:0]   prepared_group_end;
  logic [COUNT_WIDTH:0]   o_current_block_end_nxt_int;
  load_count_t load_blocks_count_r;
  logic active_bank_int;
  logic switch_pending_int;
  assign load_bias_req = load_bias_req_int;
  assign dma_start = dma_start_int;
  assign dma_base_addr = dma_base_addr_int;
  assign dma_rows_to_read = REG_WIDTH'(dma_rows_to_read_r);
  assign dma_burst_len_m1 = dma_burst_len_m1_int;
  assign dma_row_offset = count_t'(dma_row_offset_r);
  assign load_bank = load_bank_int;
  assign current_block_idx = current_block_idx_int;
  assign load_block_idx = load_block_idx_int;
  assign group_blocks_needed = group_blocks_needed_int;
  assign o_current_block_idx_nxt = o_current_block_idx_nxt_int;
  assign o_group_blocks_needed_nxt = o_group_blocks_needed_nxt_int;
  assign o_current_block_end_nxt = o_current_block_end_nxt_int;
  assign load_blocks_count = count_t'(load_blocks_count_r);
  assign active_bank = active_bank_int;
  assign switch_pending = switch_pending_int;

  typedef enum logic [3:0] {
    S_IDLE       = 4'd0,
    S_INIT_GEOM  = 4'd1,
    S_INIT_LAST  = 4'd2,
    S_INIT_MARK  = 4'd3,
    S_INIT_GROUP = 4'd4,
    S_CMD        = 4'd5,
    S_REQ        = 4'd6,
    S_LOAD       = 4'd7,
    S_WAIT       = 4'd8,
    S_NEXT_IDX   = 4'd9,
    S_NEXT_MARK  = 4'd10,
    S_NEXT_GROUP = 4'd11
  } state_t;

  (* fsm_encoding = "sequential" *) state_t state;

  logic [REG_WIDTH-1:0] cfg_bias_base;
  // 准备阶段先保存原始元素数，随后复用为分块数量。
  count_t geometry_count;
  last_elem_t last_block_elems;
  count_t step_blocks;
  count_t last_group_start_idx;
  logic                 current_is_last_group;
  logic                 bias_switch_d;
  logic                 tail_pending;
  count_t remaining_blocks;
  count_t prepared_group_blocks;
  load_count_t bounded_load_count_narrow;
  load_count_t load_tail_offset;
  count_t initial_num_blocks;
  logic load_window_last;
  logic [REG_WIDTH-1:0] tail_base_addr;

  // 各状态地址与计数加减法独立实现，消除状态选择多路器串入进位链的组合深度。
  count_t init_last_diff;
  logic [REG_WIDTH-1:0] cmd_base_addr_calc;
  logic [REG_WIDTH-1:0] req_tail_addr_calc;
  count_t next_block_idx_calc;
  count_t next_remaining_calc;
  logic [CNT_W:0] next_group_end_step_calc;

  assign init_last_diff           = geometry_count - step_blocks;
  assign cmd_base_addr_calc       = cfg_bias_base + (REG_WIDTH'(load_block_idx_int) << BLOCK_ADDR_SHIFT);
  assign req_tail_addr_calc       = dma_base_addr_int + (REG_WIDTH'(load_tail_offset) << BLOCK_ADDR_SHIFT);
  assign next_block_idx_calc      = current_block_idx_int + step_blocks;
  assign next_remaining_calc      = geometry_count - load_block_idx_int;
  assign next_group_end_step_calc = {1'b0, load_block_idx_int} + {1'b0, step_blocks};
  assign bounded_load_count_narrow = (remaining_blocks < count_t'(GROUP_BLOCKS_MAX)) ?
      load_count_t'(remaining_blocks) : load_count_t'(GROUP_BLOCKS_MAX);

  // 二次幂分块先取商再加低位非零标志，显式保留原计数宽度的回绕。
  if ((SIZE == (1 << SIZE_SHIFT)) && (CNT_W > SIZE_SHIFT)) begin : g_initial_blocks
    localparam int unsigned QUOTIENT_W = CNT_W - SIZE_SHIFT;
    logic [QUOTIENT_W-1:0] rounded_i_a, rounded_i_b, rounded_o_sum;
    logic rounded_i_carry, rounded_o_carry;
    assign rounded_i_a = QUOTIENT_W'(geometry_count >> SIZE_SHIFT);
    assign rounded_i_b = '0;
    assign rounded_i_carry = (geometry_count & count_t'(SIZE - 1)) != '0;
    assign {rounded_o_carry, rounded_o_sum} =
        {1'b0, rounded_i_a} + {1'b0, rounded_i_b} + {{QUOTIENT_W{1'b0}}, rounded_i_carry};
    assign initial_num_blocks = count_t'(rounded_o_sum);
  end else begin : g_initial_blocks_general
    assign initial_num_blocks = (geometry_count + count_t'(SIZE - 1)) >> SIZE_SHIFT;
  end

  logic bias_switch_rise;
  assign bias_switch_rise = bias_switch && !bias_switch_d;
  logic split_tail_group;
  generate
    if (GROUP_BLOCKS_MAX > 1) begin : g_split_tail_multi
      assign split_tail_group = load_window_last &&
                              (load_blocks_count_r > load_count_t'(1)) &&
                              (last_block_elems != last_elem_t'(SIZE));
    end else begin : g_split_tail_single
      assign split_tail_group = 1'b0;
    end
  endgenerate
  // 复用窄位宽减法器同时产生扣除尾块的行数与尾块行偏移，并共享尾块突发拍数编码。
  load_count_t load_blocks_count_m1;
  assign load_blocks_count_m1 = load_blocks_count_r - load_count_t'(1);
  logic [7:0] last_block_burst_len_m1;
  generate
    if (BUS_WORDS_POW2) begin : g_last_burst_pow2
      localparam int unsigned LAST_BURST_W = LAST_ELEM_W + 1;
      logic [LAST_BURST_W-1:0] last_block_beats;
      assign last_block_beats =
          (LAST_BURST_W'(last_block_elems) + LAST_BURST_W'(BUS_WORDS - 1)) >> BUS_WORD_SHIFT;
      assign last_block_burst_len_m1 = 8'(last_block_beats) - 8'd1;
    end else begin : g_last_burst_gen
      assign last_block_burst_len_m1 = 8'((32'(last_block_elems) + BUS_WORDS - 1) / BUS_WORDS - 1);
    end
  endgenerate
  assign load_group_done = dma_done && !tail_pending;

  // 控制器和驻留比较共用本边沿的分组位置，命中状态与分组寄存器同时更新。
  always_comb begin
    o_current_block_idx_nxt_int = current_block_idx_int;
    o_group_blocks_needed_nxt_int = group_blocks_needed_int;
    o_current_block_end_nxt_int = current_block_end_int;
    case (state)
      S_INIT_MARK: o_current_block_idx_nxt_int = '0;
      S_NEXT_MARK: o_current_block_idx_nxt_int = load_block_idx_int;
      S_INIT_GROUP, S_NEXT_GROUP: begin
        o_group_blocks_needed_nxt_int = prepared_group_blocks;
        o_current_block_end_nxt_int = prepared_group_end;
      end
      default: begin
      end
    endcase
  end

  // 状态机与握手/控制标志保留异步复位；配置、地址与分块索引寄存器均在 init_cfg 后装载，采用无复位寄存以压缩 FDCE。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state                 <= S_IDLE;
      current_is_last_group <= 1'b1;
      active_bank_int       <= 1'b0;
      load_bank_int         <= 1'b0;
      switch_pending_int    <= 1'b0;
      load_bias_req_int     <= 1'b0;
      dma_start_int         <= 1'b0;
      tail_pending          <= 1'b0;
      bias_switch_d         <= 1'b0;
      load_window_last      <= 1'b0;
    end else begin
      dma_start_int <= 1'b0;
      bias_switch_d <= bias_switch;

      if (init_cfg) begin
        current_is_last_group <= 1'b1;
        active_bank_int       <= 1'b0;
        load_bank_int         <= 1'b0;
        switch_pending_int    <= 1'b0;
        load_bias_req_int     <= 1'b0;
        tail_pending          <= 1'b0;
        load_window_last      <= 1'b0;
        state                 <= S_INIT_GEOM;
      end else begin
        case (state)
          S_IDLE: begin
            load_bias_req_int  <= 1'b0;
            switch_pending_int <= 1'b0;
          end

          S_INIT_GEOM: state <= S_INIT_LAST;
          S_INIT_LAST: state <= S_INIT_MARK;

          S_INIT_MARK: begin
            current_is_last_group <= (geometry_count == '0) ||
                                     (last_group_start_idx == '0);
            active_bank_int       <= 1'b0;
            load_bank_int         <= 1'b0;
            state                 <= S_INIT_GROUP;
          end

          S_INIT_GROUP: begin
            load_window_last <= geometry_count <= count_t'(GROUP_BLOCKS_MAX);
            state            <= S_CMD;
          end

          S_CMD: begin
            tail_pending <= split_tail_group;
            if (group_blocks_needed_int == '0) begin
              switch_pending_int <= 1'b0;
              load_bias_req_int  <= 1'b0;
              state              <= S_IDLE;
            end else if (load_block_valid) begin
              active_bank_int    <= load_block_bank;
              switch_pending_int <= 1'b0;
              load_bias_req_int  <= 1'b0;
              state              <= S_WAIT;
            end else begin
              switch_pending_int <= 1'b1;
              load_bias_req_int  <= 1'b1;
              state              <= S_REQ;
            end
          end

          S_REQ: begin
            load_bias_req_int <= 1'b1;
            if (load_bias_granted) begin
              load_bias_req_int <= 1'b0;
              dma_start_int     <= 1'b1;
              state             <= S_LOAD;
            end
          end

          S_LOAD: begin
            if (dma_done) begin
              if (tail_pending) begin
                tail_pending      <= 1'b0;
                load_bias_req_int <= 1'b1;
                state             <= S_REQ;
              end else begin
                active_bank_int    <= load_bank_int;
                switch_pending_int <= 1'b0;
                state              <= S_WAIT;
              end
            end
          end

          S_WAIT: begin
            if (bias_switch_rise) begin
              if (current_is_last_group && bias_last_loop) begin
                load_bias_req_int  <= 1'b0;
                switch_pending_int <= 1'b0;
                state              <= S_IDLE;
              end else begin
                switch_pending_int <= (geometry_count != '0);
                load_bank_int      <= ~active_bank_int;
                state              <= (geometry_count == '0) ? S_IDLE : S_NEXT_IDX;
              end
            end
          end

          S_NEXT_IDX: state <= S_NEXT_MARK;

          S_NEXT_MARK: begin
            current_is_last_group <= (geometry_count == '0) ||
                                     (load_block_idx_int >= last_group_start_idx);
            state                 <= S_NEXT_GROUP;
          end

          S_NEXT_GROUP: begin
            load_window_last <= remaining_blocks <= count_t'(GROUP_BLOCKS_MAX);
            state            <= S_CMD;
          end

          default: state <= S_IDLE;
        endcase
      end
    end
  end

  always_ff @(posedge clk) begin
    if (init_cfg) begin
      cfg_bias_base           <= bias_base;
      geometry_count          <= count_t'(m);
      last_block_elems        <= '0;
      step_blocks             <= (count_t'(bias_step_blocks) == '0) ? count_t'(1) :
                                 count_t'(bias_step_blocks);
      last_group_start_idx    <= '0;
      current_block_idx_int   <= '0;
      load_block_idx_int      <= '0;
      group_blocks_needed_int <= '0;
      load_blocks_count_r     <= '0;
      dma_base_addr_int       <= bias_base;
      dma_rows_to_read_r      <= '0;
      dma_burst_len_m1_int    <= '0;
      dma_row_offset_r        <= '0;
      remaining_blocks        <= '0;
      prepared_group_blocks   <= '0;
      current_block_end_int   <= '0;
      load_tail_offset        <= '0;
      tail_base_addr          <= '0;
    end else begin
      current_block_idx_int   <= o_current_block_idx_nxt_int;
      group_blocks_needed_int <= o_group_blocks_needed_nxt_int;
      current_block_end_int   <= o_current_block_end_nxt_int;
      case (state)
        S_INIT_GEOM: begin
          // 零基地址表示本次任务不使用偏置张量，准备结果保持零块。
          geometry_count   <= ((cfg_bias_base == '0) || (geometry_count == '0)) ? '0 :
                              initial_num_blocks;
          last_block_elems <= (geometry_count == '0) ? '0 :
                              (((geometry_count & count_t'(SIZE - 1)) == '0)
                                ? last_elem_t'(SIZE)
                                : last_elem_t'(geometry_count[SIZE_SHIFT-1:0]));
        end

        S_INIT_LAST: begin
          last_group_start_idx <= (geometry_count <= step_blocks) ? '0 :
                                  init_last_diff;
        end

        S_INIT_MARK: begin
          // 在分组标记边沿保存下一状态使用的块数。
          prepared_group_blocks <= (geometry_count == '0) ? '0 :
              ((last_group_start_idx == '0) ? geometry_count : step_blocks);
          load_block_idx_int    <= '0;
          remaining_blocks      <= geometry_count;
        end

        S_INIT_GROUP: begin
          load_blocks_count_r <= bounded_load_count_narrow;
          load_tail_offset    <= bounded_load_count_narrow - load_count_t'(1);
        end

        S_CMD: begin
          dma_base_addr_int  <= cmd_base_addr_calc;
          dma_rows_to_read_r <= split_tail_group ? load_blocks_count_m1 : load_blocks_count_r;
          dma_row_offset_r   <= '0;
          if (group_blocks_needed_int == '0) begin
            dma_burst_len_m1_int <= 8'd0;
          end else if ((load_blocks_count_r == load_count_t'(1)) && load_window_last) begin
            dma_burst_len_m1_int <= last_block_burst_len_m1;
          end else begin
            dma_burst_len_m1_int <= 8'((SIZE + BUS_WORDS - 1) / BUS_WORDS - 1);
          end
        end

        S_REQ: begin
          if (tail_pending) tail_base_addr <= req_tail_addr_calc;
        end

        S_LOAD: begin
          if (dma_done && tail_pending) begin
            // 尾部不足一块时单独请求，两次装载完成后才公开该驻留分组。
            dma_base_addr_int    <= tail_base_addr;
            dma_rows_to_read_r   <= load_count_t'(1);
            dma_burst_len_m1_int <= last_block_burst_len_m1;
            dma_row_offset_r     <= load_blocks_count_m1;
          end
        end

        S_NEXT_IDX: begin
          load_block_idx_int <= current_is_last_group ? '0 :
                                next_block_idx_calc;
        end

        S_NEXT_MARK: begin
          // 使用本边沿的剩余块数和末组条件准备下一组大小。
          prepared_group_blocks <= (geometry_count == '0) ? '0 :
              ((load_block_idx_int >= last_group_start_idx) ? next_remaining_calc : step_blocks);
          remaining_blocks      <= next_remaining_calc;
        end

        S_NEXT_GROUP: begin
          load_blocks_count_r <= bounded_load_count_narrow;
          load_tail_offset    <= bounded_load_count_narrow - load_count_t'(1);
        end

        default: ;
      endcase
    end
  end

  // 独立寄存器更新 prepared_group_end，避免与主状态机合并成深层多路选择器；init_cfg 后写入，无异步复位。
  logic next_mark_is_last;
  assign next_mark_is_last = (load_block_idx_int >= last_group_start_idx);
  always_ff @(posedge clk) begin
    if (init_cfg) begin
      prepared_group_end <= '0;
    end else if (state == S_INIT_MARK) begin
      prepared_group_end <= (geometry_count == '0) ? '0 :
          ((last_group_start_idx == '0) ? {1'b0, geometry_count} : {1'b0, step_blocks});
    end else if (state == S_NEXT_MARK) begin
      prepared_group_end <= next_mark_is_last ? {1'b0, geometry_count} : next_group_end_step_calc;
    end
  end

endmodule

`default_nettype wire
