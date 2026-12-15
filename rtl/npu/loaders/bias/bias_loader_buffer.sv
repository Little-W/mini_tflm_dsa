// -----------------------------------------------------------------------------
// 模块文件: bias_loader_buffer.sv
// 功能说明: 偏置加载器片上双体驻留缓冲与读出选择单元
// -----------------------------------------------------------------------------
`default_nettype none

/*
 * 保存两组偏置数据，维护驻留范围并提供向量和标量读取。
 * ============================================================
 */

module bias_loader_buffer #(
    parameter int unsigned SIZE       = 8,
    parameter int unsigned DATA_WIDTH = 32,
    parameter int unsigned DMA_DATA_WIDTH = 8,
    parameter int unsigned BUS_WIDTH  = 32,
    parameter int unsigned REG_WIDTH  = 32,
    parameter int unsigned COUNT_WIDTH = REG_WIDTH,
    parameter int unsigned GROUP_BLOCKS_MAX = 1
) (
    input wire clk, // 偏置存储与读取控制的工作时钟。
    input wire rst_n, // 低有效异步复位。

    input wire                 init_cfg, // 清除两组偏置的驻留状态并初始化读取上下文。
    input wire                 load_start, // 开始向指定存储体装载一组偏置。
    input wire                 load_bank, // 当前装载使用的存储体编号。
    input wire [COUNT_WIDTH-1:0] load_block_idx, // 当前装载范围的起始偏置块索引。
    input wire [COUNT_WIDTH-1:0] load_blocks_count, // 当前装载范围包含的偏置块数。
    input wire [COUNT_WIDTH-1:0] group_blocks_needed, // 当前请求需要连续驻留的偏置块数。
    input wire                 load_word_valid [BUS_WIDTH/8], // DMA 返回各字节通道的写入有效标志。
    input wire [REG_WIDTH-1:0] load_word_row, // DMA 返回数据所属的偏置块行号。
    input wire [$clog2(SIZE * (DATA_WIDTH / 8))-1:0] load_word_col_base, // DMA 返回数据在当前偏置行内的起始字节位置。
    input wire signed [DMA_DATA_WIDTH-1:0] load_word_data [BUS_WIDTH/8], // DMA 返回各通道的偏置字节数据。
    input wire                 load_done, // 当前偏置装载传输完成。

    input wire                 active_bank, // 当前执行使用的偏置存储体编号。
    input wire [COUNT_WIDTH-1:0] current_block_idx, // 当前执行分组的起始偏置块索引。
    input wire [COUNT_WIDTH-1:0] i_current_block_idx_nxt, // 下一周期当前分组的起始偏置块索引。
    input wire [COUNT_WIDTH-1:0] i_group_blocks_needed_nxt, // 下一周期当前分组需要驻留的偏置块数。
    input wire [COUNT_WIDTH:0]   i_current_block_end_nxt, // 下一周期当前分组的末端偏置块索引。

    input wire                 is_mode, // 选择输入驻留模式的逐行标量偏置读取。
    input wire                 group_read_start, // 保存当前分组的标量读取基址和存储体。
    input wire [$clog2(GROUP_BLOCKS_MAX * SIZE)-1:0] group_read_idx, // 当前分组内的标量偏置元素索引。
    output wire                 bias_valid, // 当前执行所需偏置已经驻留且读取结果可用。
    output wire                 load_block_valid, // 待装载的完整偏置范围已经驻留。
    output wire                 load_block_bank, // 已驻留装载范围所在的存储体编号。
    output wire signed [DATA_WIDTH-1:0] data_out [SIZE], // 权重驻留模式下当前块的偏置向量。
    output wire signed [DATA_WIDTH-1:0] group_data_scalar // 输入驻留模式下同步读出的标量偏置。
);

  localparam int GROUP_ELEMS = GROUP_BLOCKS_MAX * SIZE;
  localparam int CNT_W = (COUNT_WIDTH < 1) ? 1 : COUNT_WIDTH;
  localparam int RAM_WIDTH = 64;
  localparam int RAM_BYTES = RAM_WIDTH / 8;
  localparam int RAM_BYTE_SHIFT = $clog2(RAM_BYTES);
  localparam int WORDS_PER_READ = RAM_WIDTH / DATA_WIDTH;
  localparam int READS_PER_BLOCK = (SIZE + WORDS_PER_READ - 1) / WORDS_PER_READ;
  localparam int BANK_WORDS = GROUP_BLOCKS_MAX * READS_PER_BLOCK;
  localparam int BANK_ADDR_W = (BANK_WORDS > 1) ? $clog2(BANK_WORDS) : 1;
  localparam int RAM_ADDR_W = BANK_ADDR_W + 1;
  localparam int READ_INDEX_W = (READS_PER_BLOCK > 1) ? $clog2(READS_PER_BLOCK) : 1;
  localparam int READ_COUNT_W = $clog2(READS_PER_BLOCK + 1);
  localparam int WORD_INDEX_W = (WORDS_PER_READ > 1) ? $clog2(WORDS_PER_READ) : 1;
  localparam int GROUP_ADDR_W = $clog2(GROUP_ELEMS);
  localparam int BLOCK_ADDR_W = (GROUP_BLOCKS_MAX > 1) ? $clog2(GROUP_BLOCKS_MAX) : 1;
  localparam int COL_BASE_W = $clog2(SIZE * (DATA_WIDTH / 8));
  localparam bit SIZE_IS_POW2 = (SIZE > 0) && ((SIZE & (SIZE - 1)) == 0);
  localparam bit WORDS_PER_READ_POW2 = (WORDS_PER_READ > 0) &&
      ((WORDS_PER_READ & (WORDS_PER_READ - 1)) == 0);
  localparam bit READS_PER_BLOCK_POW2 = (READS_PER_BLOCK > 0) &&
      ((READS_PER_BLOCK & (READS_PER_BLOCK - 1)) == 0);
  localparam bit GROUP_BLOCKS_POW2 = (GROUP_BLOCKS_MAX > 0) &&
      ((GROUP_BLOCKS_MAX & (GROUP_BLOCKS_MAX - 1)) == 0);

  logic                         bank_loaded [2];
  logic [CNT_W-1:0]             bank_block_idx [2];
  // 接收装载命令时保存扩展一位的末端位置，读取驻留判断直接使用该位置。
  logic [CNT_W:0] bank_end_q [2];
  logic [CNT_W:0] bank_end_o_sum;
  logic unused_inputs;
  // 完整存储体末端包含扩展位，单级加法计算装载末端。
  assign bank_end_o_sum = {1'b0, load_block_idx} + {1'b0, load_blocks_count};

  logic                         load_bank_q;
  logic                         load_word_valid_q [BUS_WIDTH/8];
  logic [BANK_ADDR_W-1:0]       load_row_index_q;
  logic                         load_row_high_zero_q;
  logic [COL_BASE_W-1:0]        load_word_col_base_q;
  logic signed [DMA_DATA_WIDTH-1:0] load_word_data_q [BUS_WIDTH/8];
  logic                         load_done_q;

  assign unused_inputs = (^{group_blocks_needed, current_block_idx, load_word_col_base_q, i_group_blocks_needed_nxt});

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      load_bank_q          <= 1'b0;
      load_row_index_q     <= '0;
      load_row_high_zero_q <= 1'b1;
      load_word_col_base_q <= '0;
      load_done_q          <= 1'b0;
      for (int i = 0; i < BUS_WIDTH/8; i++) begin
        load_word_valid_q[i] <= 1'b0;
        load_word_data_q[i]  <= '0;
      end
    end else begin
      load_bank_q          <= load_bank;
      if (GROUP_BLOCKS_MAX == 1) begin
        load_row_index_q     <= '0;
        load_row_high_zero_q <= 1'b1;
      end else begin
        load_row_index_q     <= BANK_ADDR_W'(load_word_row);
        load_row_high_zero_q <= (load_word_row >> BANK_ADDR_W) == '0;
      end
      load_word_col_base_q <= load_word_col_base;
      load_done_q          <= load_done;
      for (int i = 0; i < BUS_WIDTH/8; i++) begin
        load_word_valid_q[i] <= load_word_valid[i] && !load_start && !init_cfg;
        load_word_data_q[i]  <= load_word_data[i];
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int b = 0; b < 2; b++) begin
        bank_loaded[b]    <= 1'b0;
        bank_block_idx[b] <= '0;
        bank_end_q[b]     <= '0;
      end
    end else if (init_cfg) begin
      for (int b = 0; b < 2; b++) begin
        bank_loaded[b]    <= 1'b0;
        bank_block_idx[b] <= '0;
        bank_end_q[b]     <= '0;
      end
    end else begin
      if (load_start) begin
        bank_loaded[load_bank]    <= 1'b0;
        bank_block_idx[load_bank] <= load_block_idx;
        bank_end_q[load_bank]     <= bank_end_o_sum;
      end else if (load_done_q) begin
        bank_loaded[load_bank_q] <= 1'b1;
      end
    end
  end

  //! 1. Residency and Read Context
  //! -----------------------------

  localparam int RANGE_WIDTH = CNT_W + 1;
  logic resident_current;
  logic [1:0] resident_by_bank;
  logic [BLOCK_ADDR_W-1:0] current_block_offset;
  logic [GROUP_ADDR_W-1:0] current_word_base;
  logic [GROUP_ADDR_W-1:0] scalar_word_base;
  logic scalar_bank;
  logic [GROUP_ADDR_W-1:0] scalar_cont_word;
  logic [WORD_INDEX_W-1:0] scalar_half_q;
  logic [WORD_INDEX_W-1:0] scalar_start_word_half;
  logic [WORD_INDEX_W-1:0] scalar_cont_word_half;
  logic [WORD_INDEX_W-1:0] scalar_word_half;
  logic [BANK_ADDR_W-1:0]  scalar_start_word_addr;
  logic [BANK_ADDR_W-1:0]  scalar_cont_word_addr;
  logic [RAM_ADDR_W-1:0]   scalar_start_ram_addr;
  logic [RAM_ADDR_W-1:0]   scalar_cont_ram_addr;
  logic [RAM_ADDR_W-1:0]   ws_ram_addr;
  logic                    rd_coll_scalar_start;
  logic                    rd_coll_scalar_cont;
  logic                    rd_coll_ws;
  logic                    rd_collision;
  logic [BANK_ADDR_W-1:0]  ws_first_addr;
  logic [BANK_ADDR_W-1:0]  ws_next_addr;
  logic [RAM_ADDR_W-1:0]   read_address;
  logic                    read_enable;
  logic [RAM_WIDTH-1:0]    read_data;
  logic [BANK_ADDR_W-1:0]  write_col_word;
  logic [BANK_ADDR_W-1:0]  write_row_base;
  logic [BANK_ADDR_W-1:0]  write_bank_addr;
  logic [RAM_ADDR_W-1:0]   write_address;
  logic [RAM_WIDTH-1:0]    write_data;
  logic [RAM_BYTES-1:0]    write_enable;
  logic                    write_row_valid;
  logic                    write_global_en;
  logic                    ws_cache_valid;
  logic                    ws_cache_bank;
  logic [BLOCK_ADDR_W-1:0] ws_cache_block;
  logic                    ws_cache_hit;
  logic                    ws_loading;
  logic                    ws_busy;
  logic [READ_COUNT_W-1:0] ws_issue_count;
  logic                    ws_read_start;
  logic                    ws_read_issue;
  logic                    ws_response_valid;
  logic [READ_INDEX_W-1:0] ws_response_index;
  logic [READ_INDEX_W-1:0] ws_issue_index;
  logic [RAM_WIDTH-1:0]    ws_cache_pair [READS_PER_BLOCK];
  logic [RAM_WIDTH-1:0]    ws_cache_update_data;
  logic                    ws_cache_en_base;
  logic                    ws_load_row0_en;
  logic                    ws_resp_en;

  // 下一分组的范围在寄存器输入前完成比较，装载命中和当前驻留复用同一组同步范围结果。
  // 使用显式 conditional generate 消除 Vivado Synth 8-10643 / 8-10744 隐式 generate 告警。
  generate
    if (1'b1) begin : g_registered_current
      (* max_fanout = 64 *) logic [1:0] resident_bank;
      logic [RANGE_WIDTH-1:0] shared_request_end;
      assign shared_request_end = i_current_block_end_nxt;
      for (genvar b = 0; b < 2; b++) begin : g_bank
        logic range_overflow;
        logic bank_loaded_nxt;
        logic resident_qualify_i_clear, resident_qualify_i_loaded;
        logic resident_qualify_i_below_start, resident_qualify_i_above_end;
        logic resident_qualify_o_valid;
        logic range_start_o_less;

        // 下一分组的范围在本边沿前完成比较，存储体选择在边沿后使用当前控制状态。
        assign range_overflow = (shared_request_end > bank_end_q[b]);
        // 新装载先撤销对应存储体的有效状态；完成通知仅在没有新装载时生效。
        assign bank_loaded_nxt = load_start ?
            (bank_loaded[b] && (load_bank != 1'(b))) :
            (bank_loaded[b] || (load_done_q && (load_bank_q == 1'(b))));
        assign range_start_o_less = (i_current_block_idx_nxt < bank_block_idx[b]);
        // 初始化和完整范围结果在寄存器输入处共同形成驻留资格。
        assign resident_qualify_i_clear       = init_cfg;
        assign resident_qualify_i_loaded      = bank_loaded_nxt;
        assign resident_qualify_i_below_start = range_start_o_less;
        assign resident_qualify_i_above_end   = range_overflow;
        bias_resident_qualify u_resident_qualify (
            .i_clear(resident_qualify_i_clear), .i_loaded(resident_qualify_i_loaded),
            .i_below_start(resident_qualify_i_below_start),
            .i_above_end(resident_qualify_i_above_end), .o_valid(resident_qualify_o_valid)
        );
        always_ff @(posedge clk or negedge rst_n) begin
          if (!rst_n) begin
            resident_bank[b] <= 1'b0;
          end else begin
            resident_bank[b] <= resident_qualify_o_valid;
          end
        end
      end
      assign resident_current = resident_bank[active_bank];
      assign resident_by_bank = resident_bank;
      assign load_block_valid = |resident_bank;
      assign load_block_bank  = !resident_bank[0];
    end
  endgenerate

  logic [1:0][BLOCK_ADDR_W-1:0] cache_bank_block;
  generate
    for (genvar bank = 0; bank < 2; bank++) begin : g_cache_bank_block
      assign cache_bank_block[bank] = BLOCK_ADDR_W'(bank_block_idx[bank]);
    end
  endgenerate

  // 仅取低 BLOCK_ADDR_W 位执行模减，避免 CNT_W 位全宽减法器后再截断。
  assign current_block_offset = BLOCK_ADDR_W'(current_block_idx) - cache_bank_block[active_bank];
  generate
    if (SIZE_IS_POW2) begin : g_cur_word_base_pow2
      assign current_word_base = GROUP_ADDR_W'(current_block_offset) << $clog2(SIZE);
    end else begin : g_cur_word_base_gen
      assign current_word_base = GROUP_ADDR_W'(current_block_offset) * GROUP_ADDR_W'(SIZE);
    end
  endgenerate

  // 存储体范围和向量缓存命中并行准备，当前执行编号只选择完整读取资格。
  bias_bank_readiness #(.p_block_width(BLOCK_ADDR_W)) u_bank_readiness (
      .i_bank_block(cache_bank_block), .i_current_block(BLOCK_ADDR_W'(current_block_idx)),
      .i_cache_block(ws_cache_block), .i_resident(resident_by_bank),
      .i_cache_valid(ws_cache_valid), .i_cache_bank(ws_cache_bank),
      .i_active_bank(active_bank), .i_is_mode(is_mode),
      .o_cache_hit(ws_cache_hit), .o_bias_valid(bias_valid)
  );

  // 执行分组的读取上下文独立保存，后台预取不会改写当前标量读取位置。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      scalar_word_base <= '0;
      scalar_bank      <= 1'b0;
    end else if (init_cfg) begin
      scalar_word_base <= '0;
      scalar_bank      <= 1'b0;
    end else if (group_read_start) begin
      scalar_word_base <= current_word_base;
      scalar_bank      <= active_bank;
    end
  end
  assign scalar_cont_word = scalar_word_base + group_read_idx;

  //! 2. Synchronous Storage
  //! ----------------------

  // 低位保存物理地址计算所需的模值，高位零标志保留完整行号的范围资格。
  generate
    if (GROUP_BLOCKS_MAX == 1) begin : g_write_row_single
      assign write_row_valid = 1'b1;
    end else if (GROUP_BLOCKS_POW2 && (BANK_ADDR_W > BLOCK_ADDR_W)) begin : g_write_row_pow2
      assign write_row_valid = load_row_high_zero_q &&
          (load_row_index_q[BANK_ADDR_W-1:BLOCK_ADDR_W] == '0);
    end else begin : g_write_row_gen
      assign write_row_valid = load_row_high_zero_q &&
          ({1'b0, load_row_index_q} < (BANK_ADDR_W + 1)'(GROUP_BLOCKS_MAX));
    end
  endgenerate

  // 物理写地址按 BANK_ADDR_W 位宽计算，2 的幂步长直接用移位/拼接消除 32 位乘除。
  generate
    if (COL_BASE_W > RAM_BYTE_SHIFT) begin : g_write_col_slice
      assign write_col_word = BANK_ADDR_W'(load_word_col_base_q[COL_BASE_W-1:RAM_BYTE_SHIFT]);
    end else begin : g_write_col_zero
      assign write_col_word = '0;
    end

    if (READS_PER_BLOCK_POW2) begin : g_write_addr_pow2
      assign write_row_base = (READS_PER_BLOCK > 1) ?
          (load_row_index_q << READ_INDEX_W) : load_row_index_q;
      if (SIZE_IS_POW2 && (READS_PER_BLOCK > 1)) begin : g_write_addr_or
        assign write_bank_addr = write_row_base | write_col_word;
      end else begin : g_write_addr_add
        assign write_bank_addr = write_row_base + write_col_word;
      end
    end else begin : g_write_addr_gen
      assign write_row_base  = load_row_index_q * BANK_ADDR_W'(READS_PER_BLOCK);
      assign write_bank_addr = write_row_base + write_col_word;
    end
  endgenerate
  assign write_address   = {load_bank_q, write_bank_addr};
  assign write_global_en = !init_cfg && !load_start && write_row_valid;

  generate
    for (genvar byte_i = 0; byte_i < RAM_BYTES; byte_i++) begin : gen_write_byte
      assign write_data[byte_i*8 +: 8] = load_word_data_q[byte_i % (BUS_WIDTH/8)][7:0];
      if (BUS_WIDTH >= RAM_WIDTH) begin : gen_full_bus
        assign write_enable[byte_i] = write_global_en && load_word_valid_q[byte_i];
      end else begin : gen_narrow_bus
        assign write_enable[byte_i] = write_global_en &&
            load_word_valid_q[byte_i % (BUS_WIDTH/8)] &&
            (load_word_col_base_q[RAM_BYTE_SHIFT-1:$clog2(BUS_WIDTH/8)] ==
             (RAM_BYTE_SHIFT-$clog2(BUS_WIDTH/8))'(byte_i / (BUS_WIDTH/8)));
      end
    end
  endgenerate

  // 两个 bank 分别承担装载和执行，按字节写入并同步读取。
  // 三路候选读地址与写地址并行比较，再由 is_mode/group_read_start 在末级单 LUT 选择同址抑制，
  // 避免 group_read_start 经过地址选择后再串行进入存储器内部地址比较器压迫 BRAM ENARDEN 建立时间。
  logic storage_i_wr_en, storage_i_rd_en;
  logic [RAM_ADDR_W-1:0] storage_i_wr_addr, storage_i_rd_addr;
  logic [RAM_WIDTH-1:0]  storage_i_wr_data, storage_o_rd_data;
  logic [RAM_BYTES-1:0]  storage_i_wr_mask;
  assign storage_i_wr_en      = |write_enable;
  assign storage_i_wr_addr    = write_address;
  assign storage_i_wr_data    = write_data;
  assign storage_i_wr_mask    = write_enable;
  assign rd_coll_scalar_start = storage_i_wr_en && (scalar_start_ram_addr == write_address);
  assign rd_coll_scalar_cont  = storage_i_wr_en && (scalar_cont_ram_addr == write_address);
  assign rd_coll_ws           = storage_i_wr_en && (ws_ram_addr == write_address);
  assign rd_collision         = is_mode ?
      (group_read_start ? rd_coll_scalar_start : rd_coll_scalar_cont) : rd_coll_ws;
  assign storage_i_rd_en      = read_enable && !rd_collision;
  assign storage_i_rd_addr    = read_address;
  assign read_data            = storage_o_rd_data;
  regfile #(
      .p_data_width(RAM_WIDTH), .p_depth(2*(1<<BANK_ADDR_W)),
      .p_addr_width(RAM_ADDR_W), .p_write_unit(8), .p_no_change_collision(1'b0)
  ) u_storage (
      .clk(clk), .i_wr_en(storage_i_wr_en), .i_wr_addr(storage_i_wr_addr),
      .i_wr_data(storage_i_wr_data), .i_wr_mask(storage_i_wr_mask),
      .i_rd_en(storage_i_rd_en), .i_rd_addr(storage_i_rd_addr), .o_rd_data(storage_o_rd_data)
  );

  assign ws_read_start = !is_mode && resident_current && !ws_cache_hit &&
      !ws_busy && !ws_loading;
  assign ws_read_issue = !is_mode && (ws_read_start ||
      (ws_busy && (ws_issue_count < READ_COUNT_W'(READS_PER_BLOCK))));
  assign ws_issue_index = ws_read_start ? '0 : READ_INDEX_W'(ws_issue_count);
  assign read_enable    = !init_cfg && (is_mode || ws_read_issue);

  // 2 的幂字宽/步长使用纯位切片与拼接，避免综合器展开宽位除法与乘法。
  generate
    if (WORDS_PER_READ_POW2) begin : g_scalar_div_pow2
      if (WORDS_PER_READ > 1) begin : g_scalar_shift
        assign scalar_start_word_addr = BANK_ADDR_W'(current_word_base >> WORD_INDEX_W);
        assign scalar_start_word_half = current_word_base[WORD_INDEX_W-1:0];
        assign scalar_cont_word_addr  = BANK_ADDR_W'(scalar_cont_word >> WORD_INDEX_W);
        assign scalar_cont_word_half  = scalar_cont_word[WORD_INDEX_W-1:0];
      end else begin : g_scalar_direct
        assign scalar_start_word_addr = BANK_ADDR_W'(current_word_base);
        assign scalar_start_word_half = '0;
        assign scalar_cont_word_addr  = BANK_ADDR_W'(scalar_cont_word);
        assign scalar_cont_word_half  = '0;
      end
    end else begin : g_scalar_div_gen
      assign scalar_start_word_addr = BANK_ADDR_W'(current_word_base / GROUP_ADDR_W'(WORDS_PER_READ));
      assign scalar_start_word_half = WORD_INDEX_W'(current_word_base % GROUP_ADDR_W'(WORDS_PER_READ));
      assign scalar_cont_word_addr  = BANK_ADDR_W'(scalar_cont_word / GROUP_ADDR_W'(WORDS_PER_READ));
      assign scalar_cont_word_half  = WORD_INDEX_W'(scalar_cont_word % GROUP_ADDR_W'(WORDS_PER_READ));
    end
    assign scalar_word_half = group_read_start ? scalar_start_word_half : scalar_cont_word_half;

    if (READS_PER_BLOCK_POW2) begin : g_ws_addr_pow2
      if (READS_PER_BLOCK > 1) begin : g_ws_addr_shift
        assign ws_first_addr = BANK_ADDR_W'(current_block_offset) << READ_INDEX_W;
        // ws_read_base 始终等于 ws_cache_block << READ_INDEX_W，直接复用 ws_cache_block 拼接并省去额外寄存器。
        if (BANK_ADDR_W > READ_INDEX_W) begin : g_ws_next_concat
          assign ws_next_addr = {ws_cache_block[BANK_ADDR_W-READ_INDEX_W-1:0], ws_issue_index};
        end else begin : g_ws_next_low
          assign ws_next_addr = BANK_ADDR_W'(ws_issue_index);
        end
      end else begin : g_ws_addr_single
        assign ws_first_addr = BANK_ADDR_W'(current_block_offset);
        assign ws_next_addr  = BANK_ADDR_W'(ws_cache_block);
      end
    end else begin : g_ws_addr_gen
      logic [BANK_ADDR_W-1:0] ws_read_base_q;
      assign ws_first_addr = BANK_ADDR_W'(current_block_offset) * BANK_ADDR_W'(READS_PER_BLOCK);
      always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          ws_read_base_q <= '0;
        end else if (init_cfg) begin
          ws_read_base_q <= '0;
        end else if (!(load_start && !is_mode) && !(ws_loading && load_done_q) && ws_read_start) begin
          ws_read_base_q <= ws_first_addr;
        end
      end
      assign ws_next_addr = BANK_ADDR_W'(ws_read_base_q + BANK_ADDR_W'(ws_issue_index));
    end
  endgenerate

  // 首次读取直接选择块起点，后续地址独立递增，资格判断只选择最终地址。
  assign scalar_start_ram_addr = {active_bank, scalar_start_word_addr};
  assign scalar_cont_ram_addr  = {scalar_bank, scalar_cont_word_addr};
  assign ws_ram_addr           = ws_read_start ?
      {active_bank, ws_first_addr} : {ws_cache_bank, ws_next_addr};
  assign read_address = is_mode ?
      (group_read_start ? scalar_start_ram_addr : scalar_cont_ram_addr) : ws_ram_addr;
  always_ff @(posedge clk) begin
    if (is_mode && !init_cfg)
      scalar_half_q <= scalar_word_half;
  end

  //! 3. WS Vector Preparation
  //! ------------------------

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ws_cache_valid    <= 1'b0;
      ws_cache_bank     <= 1'b0;
      ws_cache_block    <= '0;
      ws_loading        <= 1'b0;
      ws_busy           <= 1'b0;
      ws_issue_count    <= '0;
      ws_response_valid <= 1'b0;
      ws_response_index <= '0;
    end else if (init_cfg) begin
      ws_cache_valid    <= 1'b0;
      ws_cache_bank     <= 1'b0;
      ws_cache_block    <= '0;
      ws_loading        <= 1'b0;
      ws_busy           <= 1'b0;
      ws_issue_count    <= '0;
      ws_response_valid <= 1'b0;
      ws_response_index <= '0;
    end else begin
      ws_response_valid <= ws_read_issue;
      if (ws_read_issue) ws_response_index <= ws_issue_index;
      if (load_start && !is_mode) begin
        ws_cache_valid    <= 1'b0;
        ws_cache_bank     <= load_bank;
        ws_cache_block    <= '0;
        ws_loading        <= 1'b1;
        ws_busy           <= 1'b0;
        ws_response_valid <= 1'b0;
      end else if (ws_loading && load_done_q) begin
        ws_cache_valid <= 1'b1;
        ws_loading     <= 1'b0;
      end else if (ws_read_start) begin
        ws_cache_valid <= 1'b0;
        ws_cache_bank  <= active_bank;
        ws_cache_block <= current_block_offset;
        ws_busy        <= 1'b1;
        ws_issue_count <= READ_COUNT_W'(1);
      end else if (ws_read_issue) begin
        ws_issue_count <= ws_issue_count + READ_COUNT_W'(1);
      end
      if (ws_response_valid &&
          (ws_response_index == READ_INDEX_W'(READS_PER_BLOCK - 1))) begin
        ws_cache_valid <= 1'b1;
        ws_busy        <= 1'b0;
      end
    end
  end

  // DMA 装载与存储返回分别占用准备阶段，共享公共预译码使能以削减重复控制逻辑。
  assign ws_cache_update_data = ws_loading ? write_data : read_data;
  assign ws_cache_en_base     = !init_cfg && !load_start && !is_mode;
  assign ws_load_row0_en      = ws_cache_en_base && ws_loading &&
                                load_row_high_zero_q && (load_row_index_q == '0);
  assign ws_resp_en           = ws_cache_en_base && ws_response_valid;

  generate
    for (genvar pair_i = 0; pair_i < READS_PER_BLOCK; pair_i++) begin : gen_ws_pair
      logic pair_load_hit;
      logic pair_resp_hit;
      assign pair_load_hit = ws_load_row0_en &&
                             (write_address[BANK_ADDR_W-1:0] == BANK_ADDR_W'(pair_i));
      assign pair_resp_hit = ws_resp_en &&
                             (ws_response_index == READ_INDEX_W'(pair_i));
      for (genvar byte_i = 0; byte_i < RAM_BYTES; byte_i++) begin : gen_ws_byte
        always_ff @(posedge clk) begin
          if ((pair_load_hit && write_enable[byte_i]) || pair_resp_hit) begin
            ws_cache_pair[pair_i][byte_i*8 +: 8] <= ws_cache_update_data[byte_i*8 +: 8];
          end
        end
      end
    end

    for (genvar lane = 0; lane < SIZE; lane++) begin : gen_ws_lane
      assign data_out[lane] = $signed(ws_cache_pair[lane / WORDS_PER_READ]
          [(lane % WORDS_PER_READ)*DATA_WIDTH +: DATA_WIDTH]);
    end
  endgenerate
  assign group_data_scalar = $signed(read_data[scalar_half_q*DATA_WIDTH +: DATA_WIDTH]);

endmodule

`default_nettype wire
