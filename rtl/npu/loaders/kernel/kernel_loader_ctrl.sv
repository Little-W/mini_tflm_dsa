// -----------------------------------------------------------------------------
// 模块文件: kernel_loader_ctrl.sv
// 功能说明: 权重加载器分块遍历与 DMA 预取控制单元
// -----------------------------------------------------------------------------

`default_nettype none
// 按复用分组遍历矩阵分块，生成 DMA 描述符并控制装载与发送顺序。
module kernel_loader_ctrl #(
    parameter int unsigned SIZE            = 4,
    parameter int unsigned REG_WIDTH       = 32,
    parameter int unsigned COUNT_WIDTH     = REG_WIDTH,
    parameter int unsigned W_REUSE_NUM_MAX = 16
) (
    input  wire logic                        clk, // 分块调度与地址控制的工作时钟。
    input  wire logic                        rst_n, // 低有效异步复位。
    input  wire logic                        clear, // 清除当前分块调度和装载状态。
    input  wire logic                        cfg_valid, // 新任务的装载配置有效。
    input  wire logic [REG_WIDTH-1:0]        cfg_k, // 流式维度长度，WS 对应输出行数，IS 对应输出列数。
    input  wire logic [REG_WIDTH-1:0]        cfg_n, // 装载矩阵的归约维度长度。
    input  wire logic [REG_WIDTH-1:0]        cfg_m, // 驻留维度长度，WS 对应输出列数，IS 对应输出行数。
    input  wire logic [REG_WIDTH-1:0]        cfg_rhs_base, // 装载矩阵的外部存储首地址。
    input  wire logic [REG_WIDTH-1:0]        cfg_rhs_row_stride_b, // 相邻 DMA 行起点之间的字节跨度。
    input  wire logic signed [REG_WIDTH-1:0] cfg_rhs_zp, // 装载元素需要扣除的有符号量化零点。
    input  wire logic                        cfg_use_16bits, // 按十六位元素计算地址和传输跨度。
    input  wire logic                        cfg_tile_packed, // 外部矩阵按完整分块连续存放。
    input  wire logic [REG_WIDTH-1:0]        cfg_ia_reuse_num, // 一个流式操作数复用组包含的分块数。
    input  wire logic [REG_WIDTH-1:0]        cfg_w_reuse_num, // 一个驻留操作数复用组包含的分块数。
    input wire logic [REG_WIDTH-1:0] cfg_row_groups, // 流式维度的分块组数，WS 对应输出行，IS 对应输出列。
    input wire logic [REG_WIDTH-1:0] cfg_col_groups, // 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。
    input wire logic [REG_WIDTH-1:0] cfg_col_tail_tiles, // 最后一个驻留维度分组的有效分块数。
    input  wire logic                        load_weight_granted, // 当前装载请求取得资源授予。
    input  wire logic                        send_weight_trigger, // 外部请求启动队首权重发送。
    input  wire logic                        buf_weight_data_valid, // 权重缓冲区已有可发送分块。
    input  wire logic                        buf_weight_sending_done, // 权重缓冲区完成当前分块发送。
    input  wire logic                        buf_load_ready, // 权重缓冲区可接受下一分块装载。
    input  wire logic                        load_done, // 当前需求分块装载完成。
    output wire                        load_weight_req, // 当前调度项请求装载权重。
    output wire                        dma_start, // 当前装载请求被授予并启动 DMA。
    output wire [REG_WIDTH-1:0]        dma_p0, // 当前分块的列位置或图像输出位置起点。
    output wire [REG_WIDTH-1:0]        dma_q0, // 当前分块的归约位置起点。
    output wire [REG_WIDTH-1:0]        dma_group, // 当前 DMA 分块所属的流式维度复用组编号。
    output wire [REG_WIDTH-1:0]        dma_tile_base_addr, // 当前分块的 DMA 起始字节地址。
    output wire [REG_WIDTH-1:0]        o_column_group_base, // 当前列复用组的起始元素位置。
    output wire [REG_WIDTH-1:0]        o_column_group_offset, // 当前分块相对列复用组的元素偏移。
    output wire [REG_WIDTH-1:0]        o_address_group_base, // 当前列复用组的起始字节地址。
    output wire [REG_WIDTH-1:0]        o_address_row_offset, // 当前归约行分块的字节地址偏移。
    output wire [REG_WIDTH-1:0]        o_address_column_offset, // 当前列分块在复用组内的字节地址偏移。
    output wire                       o_descriptor_update, // 当前边沿需要更新分块描述符。
    output wire [REG_WIDTH-1:0]        dma_rows_to_read, // 当前 DMA 需要读取的矩阵列数或图像位置数。
    output wire [REG_WIDTH-1:0]        dma_row_stride_b, // 当前 DMA 相邻行起点之间的字节跨度。
    output wire signed [REG_WIDTH-1:0] dma_rhs_zp, // 当前 DMA 元素需要扣除的有符号零点。
    output wire                        buf_load_start, // 通知权重缓冲区预留装载槽位。
    output wire                        buf_send_start, // 通知权重缓冲区开始发送队首分块。
    output wire [REG_WIDTH-1:0]        dma_valid_cols, // 当前 DMA 每行的有效归约元素数。
    output wire                        ctrl_all_done // 当前任务的装载和发送调度全部完成。
);
  logic load_weight_req_int;
  logic dma_start_int;
  logic [REG_WIDTH-1:0] dma_p0_int;
  logic [REG_WIDTH-1:0] dma_q0_int;
  logic [REG_WIDTH-1:0] dma_group_int;
  logic [REG_WIDTH-1:0] dma_tile_base_addr_int;
  logic [REG_WIDTH-1:0] dma_rows_to_read_int;
  logic [REG_WIDTH-1:0] dma_row_stride_b_int;
  logic signed [REG_WIDTH-1:0] dma_rhs_zp_int;
  logic buf_load_start_int;
  logic buf_send_start_int;
  logic [REG_WIDTH-1:0] dma_valid_cols_int;
  logic ctrl_all_done_int;
  assign load_weight_req = load_weight_req_int;
  assign dma_start = dma_start_int;
  assign dma_p0 = dma_p0_int;
  assign dma_q0 = dma_q0_int;
  assign dma_group = dma_group_int;
  assign dma_tile_base_addr = dma_tile_base_addr_int;
  assign dma_rows_to_read = dma_rows_to_read_int;
  assign dma_row_stride_b = dma_row_stride_b_int;
  assign dma_rhs_zp = dma_rhs_zp_int;
  assign buf_load_start = buf_load_start_int;
  assign buf_send_start = buf_send_start_int;
  assign dma_valid_cols = dma_valid_cols_int;
  assign ctrl_all_done = ctrl_all_done_int;


  localparam int unsigned SIZE_SHIFT = $clog2(SIZE);
  localparam int unsigned CNT_W = (COUNT_WIDTH < 1) ? 1 : COUNT_WIDTH;
  localparam int unsigned ROW_CNT_W = $clog2(SIZE + 1);
  localparam int unsigned REUSE_W   = (W_REUSE_NUM_MAX <= 1) ? 1 : $clog2(W_REUSE_NUM_MAX + 1);
  typedef logic [CNT_W-1:0]     count_t;
  typedef logic [ROW_CNT_W-1:0] row_count_t;
  typedef logic [REUSE_W-1:0]   reuse_t;
  // 任务总数覆盖三个遍历维度的乘积，计数宽度保留每个维度的完整范围。
  localparam int unsigned TOTAL_CNT_W = 3 * CNT_W;
  typedef logic [TOTAL_CNT_W-1:0] total_count_t;

  typedef enum logic [1:0] {S_IDLE, S_INIT, S_RUN, S_DONE} state_t;

  state_t state;
  logic load_pending_q;

  count_t tile_rows_total;
  count_t tile_cols_total;
  count_t l2_groups_total;
  count_t repeat_total;
  reuse_t current_group_width;
  row_count_t valid_n_rows;
  row_count_t valid_m_cols;
  logic [REG_WIDTH-1:0] elem_bytes;
  reuse_t w_reuse_norm;
  count_t ia_reuse_norm;
  count_t cfg_tile_rows_total;
  count_t cfg_tile_cols_total;
  count_t cfg_output_row_tiles_total;
  count_t cfg_l2_groups_total;
  count_t cfg_repeat_total;
  row_count_t last_n_rows;
  row_count_t last_m_cols;
  row_count_t cfg_last_n_rows;
  row_count_t cfg_last_m_cols;
  reuse_t cfg_group_tail_cols;
  reuse_t cfg_last_group_width;
  reuse_t first_group_width, first_tile_width, first_reuse_width;

  count_t load_tile_row;
  count_t load_repeat;
  count_t load_col_in_group;
  reuse_t rem_col_q;
  count_t rem_row_q;
  count_t rem_l2_q;
  count_t rem_repeat_q;
  count_t group_base_col;
  count_t column_position_q;
  count_t load_tile_col;
  logic [1:0] pending_loads;
  logic [1:0] pending_sends;
  logic                 load_complete;
  logic                 all_loads_done;
  logic                 all_loads_issued;
  logic [1:0]           issued_sat_q;
  logic                 last_col_in_group;
  logic                 last_tile_row;
  logic                 last_l2_group;
  logic                 last_repeat;
  logic                 final_load_done;
  logic                 sending_completes_task;
  logic issued_zero, issued_one;
  logic load_count_reached;
  reuse_t w_reuse_total;
  logic [REG_WIDTH-1:0] base_addr_reg;
  logic [REG_WIDTH-1:0] col_addr_step;
  logic [REG_WIDTH-1:0] row_addr_step;
  logic [REG_WIDTH-1:0] group_addr_step_q;
  logic [REG_WIDTH-1:0] group_base_addr;
  logic [REG_WIDTH-1:0] row_addr_offset;
  logic [REG_WIDTH-1:0] col_addr_offset;
  logic [REG_WIDTH-1:0] cfg_col_addr_step;
  logic [REG_WIDTH-1:0] cfg_row_addr_step;
  logic [REG_WIDTH-1:0] group_addr_step_next;
  localparam int unsigned STEP_HI_W = (REG_WIDTH > SIZE_SHIFT) ? (REG_WIDTH - SIZE_SHIFT) : 1;
  logic [STEP_HI_W-1:0] group_step_i_step, group_step_o_product;
  reuse_t group_step_i_reuse;

  // col_addr_step 与 group_addr_step_q 低 SIZE_SHIFT 位恒为零，仅对高位做步长乘法与地址累加。
  wire [REG_WIDTH-1:0] col_addr_step_aligned =
      {col_addr_step[REG_WIDTH-1:SIZE_SHIFT], {SIZE_SHIFT{1'b0}}};
  wire [REG_WIDTH-1:0] group_addr_step_aligned =
      {group_addr_step_q[REG_WIDTH-1:SIZE_SHIFT], {SIZE_SHIFT{1'b0}}};
  assign group_step_i_step = col_addr_step[REG_WIDTH-1:SIZE_SHIFT];
  assign group_step_i_reuse = w_reuse_total;
  assign group_addr_step_next = {group_step_o_product, {SIZE_SHIFT{1'b0}}};
  kernel_group_step #(
      .p_width(STEP_HI_W),
      .p_count_width(REUSE_W),
      .p_max_reuse(W_REUSE_NUM_MAX)
  ) u_group_step (
      .i_step(group_step_i_step), .i_reuse(group_step_i_reuse),
      .o_product(group_step_o_product)
  );

  reuse_t last_group_width;
  reuse_t following_group_width;
  count_t tile_cols_total_m1;
  reuse_t first_group_width_q;
  logic first_group_single_next;
  logic first_group_single_q;
  logic current_group_single_q;
  logic w_reuse_single_q;
  logic last_group_single_q;
  logic tile_rows_single_q;
  logic l2_single_q;
  logic last_l2_saved_q;
  logic last_repeat_saved_q;
  logic l2_two_ahead_equal;
  logic repeat_two_ahead_equal;
  logic row_last_equal_o_equal;
  logic last_row_saved_q;
  logic row_two_ahead_equal;
  logic column_last_equal_o_equal;

  // 列位置与组内索引同时更新，描述符坐标直接读取定宽列位置状态。
  assign last_l2_group = last_l2_saved_q;
  assign last_repeat = last_repeat_saved_q;
  assign load_tile_col = column_position_q;

  logic [REG_WIDTH-1:0] dma_address_next;
  logic [REG_WIDTH-1:0] row_base_address_q, dma_address_q;
  // 列/行/组地址步进在 dma_start_int 拍严格互斥，共享单一 32-bit 加法器消除 2 组 32-bit 加法器与多路复用树。
  logic [REG_WIDTH-1:0] addr_add_a, addr_add_b, addr_add_sum;
  assign addr_add_a = !last_col_in_group ? dma_address_q :
                      !last_tile_row     ? row_base_address_q :
                                           group_base_addr;
  assign addr_add_b = !last_col_in_group ? col_addr_step_aligned :
                      !last_tile_row     ? cfg_row_addr_step :
                                           group_addr_step_aligned;
  assign addr_add_sum = addr_add_a + addr_add_b;
  assign dma_address_next = dma_address_q;

  // 4 个剩余计数器递减同样严格互斥，共享单一 CNT_W-bit 减一器。
  count_t rem_dec_in, rem_dec_out;
  assign rem_dec_in = !last_col_in_group ? count_t'(rem_col_q) :
                      !last_tile_row     ? rem_row_q :
                      !last_l2_group     ? rem_l2_q  :
                                           rem_repeat_q;
  assign rem_dec_out = rem_dec_in - count_t'(1);

  // S_RUN 的 4 路索引递增严格互斥，共享单一 CNT_W-bit 加法器。
  count_t idx_add_a, idx_add_b, idx_add_sum;
  assign idx_add_a = !last_col_in_group ? column_position_q :
                     !last_tile_row     ? load_tile_row :
                     !last_l2_group     ? group_base_col :
                                          load_repeat;
  assign idx_add_b = (!last_col_in_group || !last_tile_row || last_l2_group) ?
                     count_t'(1) : count_t'(current_group_width);
  assign idx_add_sum = idx_add_a + idx_add_b;
  count_t tile_cols_total_m1_fast;
  assign tile_cols_total_m1_fast = tile_cols_total - count_t'(1);
  logic last_col_saved_q;
  logic column_two_ahead_equal;
  logic first_group_below_limit, following_group_below_limit;
  logic [2:0][REG_WIDTH-1:0] cfg_dimension, cfg_rounded_fast, cfg_rounded;
  logic [2:0] unused_cfg_round_carry;
  count_t cfg_normalized_tiles [2];
  logic [1:0] cfg_single_tile;
  row_count_t normalized_n_rows, normalized_m_cols;
  localparam row_count_t p_full_valid_count = row_count_t'(SIZE) == 0 ? row_count_t'(1) : row_count_t'(SIZE);

  assign cfg_dimension[0] = cfg_n;
  assign cfg_dimension[1] = cfg_m;
  assign cfg_dimension[2] = cfg_k;
  // 配置维度先计算完整模宽的向上取整分子，再选择固定右移位数。
  for (genvar dimension = 0; dimension < 3; dimension++) begin : g_cfg_round
    assign cfg_rounded_fast[dimension] = '0;
    assign unused_cfg_round_carry[dimension] = 1'b0;
    assign cfg_rounded[dimension] = cfg_dimension[dimension] +
        REG_WIDTH'(count_t'(SIZE)) - REG_WIDTH'(1);
  end
  // 归约维度和驻留维度按完整块数与余数组合取整，零计数统一映射为一个分块。
  // 最高块数回绕与输入零值的最低结果位直接形成，独立于高位递增的传播路径。
  for (genvar dimension = 0; dimension < 2; dimension++) begin : g_cfg_normalized_tiles
    if (SIZE > 1 && SIZE <= 1024 && (SIZE & (SIZE-1)) == 0 &&
        SIZE_SHIFT < REG_WIDTH && CNT_W > SIZE_SHIFT) begin : g_power_of_two
      localparam int p_full_width = REG_WIDTH - SIZE_SHIFT;
      localparam int p_tile_width = CNT_W < p_full_width ? CNT_W : p_full_width;
      logic [p_tile_width-1:0] full_tiles;
      logic partial_tile;
      logic [p_tile_width:0] increment_output;
      logic [p_tile_width-1:0] normalized_tiles;
      assign full_tiles = cfg_dimension[dimension][SIZE_SHIFT +: p_tile_width];
      assign partial_tile = |cfg_dimension[dimension][SIZE_SHIFT-1:0];
      kernel_count_increment #(.p_width(p_tile_width+1)) u_round_tiles (
          .i_value({full_tiles, partial_tile}), .o_next(increment_output)
      );
      assign normalized_tiles[0] = (full_tiles[0] ^ partial_tile) ||
          (full_tiles == '0) || (&full_tiles);
      if (p_tile_width > 1) begin : g_upper_tiles
        assign normalized_tiles[p_tile_width-1:1] = increment_output[p_tile_width:2];
      end
      assign cfg_normalized_tiles[dimension] = count_t'(normalized_tiles);
      assign cfg_single_tile[dimension] = (full_tiles == '0) ||
          (full_tiles == p_tile_width'(1) && !partial_tile) || ((&full_tiles) && partial_tile);
    end else begin : g_general
      always_comb begin
        cfg_normalized_tiles[dimension] = divide_rounded_pow2(cfg_rounded[dimension], count_t'(SIZE));
        if (cfg_normalized_tiles[dimension] == 0) cfg_normalized_tiles[dimension] = count_t'(1);
        cfg_single_tile[dimension] = cfg_normalized_tiles[dimension] == count_t'(1);
      end
    end
  end
  assign column_two_ahead_equal = (rem_col_q == reuse_t'(2));
  assign row_two_ahead_equal    = (rem_row_q == count_t'(2));
  assign last_tile_row = last_row_saved_q;
  assign row_last_equal_o_equal = last_row_saved_q;
  assign l2_two_ahead_equal     = (rem_l2_q == count_t'(2));
  assign repeat_two_ahead_equal = (rem_repeat_q == count_t'(2));

  assign first_group_below_limit = (tile_cols_total < count_t'(w_reuse_total));
  assign following_group_below_limit = !l2_two_ahead_equal;

  function automatic count_t divide_rounded_pow2(input logic [REG_WIDTH-1:0] biased,
                                                input count_t pow2);
    begin
      unique case (pow2)
        count_t'(1):    divide_rounded_pow2 = count_t'(biased);
        count_t'(2):    divide_rounded_pow2 = count_t'(biased >> 1);
        count_t'(4):    divide_rounded_pow2 = count_t'(biased >> 2);
        count_t'(8):    divide_rounded_pow2 = count_t'(biased >> 3);
        count_t'(16):   divide_rounded_pow2 = count_t'(biased >> 4);
        count_t'(32):   divide_rounded_pow2 = count_t'(biased >> 5);
        count_t'(64):   divide_rounded_pow2 = count_t'(biased >> 6);
        count_t'(128):  divide_rounded_pow2 = count_t'(biased >> 7);
        count_t'(256):  divide_rounded_pow2 = count_t'(biased >> 8);
        count_t'(512):  divide_rounded_pow2 = count_t'(biased >> 9);
        count_t'(1024): divide_rounded_pow2 = count_t'(biased >> 10);
        default:        divide_rounded_pow2 = count_t'(biased);
      endcase
    end
  endfunction

  always_comb begin
    ia_reuse_norm = (cfg_ia_reuse_num == 0) ? count_t'(1) : count_t'(cfg_ia_reuse_num);
    w_reuse_norm  = (cfg_w_reuse_num[REUSE_W-1:0] == '0) ? reuse_t'(1) : cfg_w_reuse_num[REUSE_W-1:0];

    cfg_tile_rows_total        = cfg_normalized_tiles[0];
    cfg_tile_cols_total        = cfg_normalized_tiles[1];
    cfg_output_row_tiles_total = divide_rounded_pow2(cfg_rounded[2], count_t'(SIZE));
    cfg_l2_groups_total = count_t'(cfg_col_groups);
    cfg_repeat_total = count_t'(cfg_row_groups);
    if (cfg_l2_groups_total == 0) cfg_l2_groups_total = count_t'(1);
    if (cfg_repeat_total == 0) cfg_repeat_total = count_t'(1);

    cfg_last_n_rows = row_count_t'(cfg_n & REG_WIDTH'(SIZE - 1));
    cfg_last_m_cols = row_count_t'(cfg_m & REG_WIDTH'(SIZE - 1));
    if (cfg_last_n_rows == '0) cfg_last_n_rows = row_count_t'(SIZE);
    if (cfg_last_m_cols == '0) cfg_last_m_cols = row_count_t'(SIZE);

    cfg_group_tail_cols = cfg_col_tail_tiles[REUSE_W-1:0];
    cfg_last_group_width = cfg_col_tail_tiles[REUSE_W-1:0];

    first_tile_width = tile_cols_total[REUSE_W-1:0];
    first_reuse_width = w_reuse_total;
    if (first_tile_width == '0) first_tile_width = reuse_t'(1);
    if (first_reuse_width == '0) first_reuse_width = reuse_t'(1);
    if (first_group_below_limit) begin
      first_group_width = first_tile_width;
    end else begin
      first_group_width = first_reuse_width;
    end
    // Algebraic identity: min(tile_cols_total, w_reuse_total) <= 1 <=> (tile_cols_total <= 1) || (w_reuse_total <= 1).
    first_group_single_next = (tile_cols_total <= count_t'(1)) || (w_reuse_total <= reuse_t'(1));

    if (!following_group_below_limit) begin
      following_group_width = last_group_width;
    end else begin
      following_group_width = w_reuse_total;
    end

    // 尾项的零值规范化独立完成，晚到的尾部资格只选择完整有效行列数。
    normalized_n_rows = last_n_rows;
    normalized_m_cols = last_m_cols;
    if (normalized_n_rows == '0) normalized_n_rows = row_count_t'(1);
    if (normalized_m_cols == '0) normalized_m_cols = row_count_t'(1);
    case (row_last_equal_o_equal)
      1'b0: valid_n_rows = p_full_valid_count;
      1'b1: valid_n_rows = normalized_n_rows;
      default: begin
        valid_n_rows = row_last_equal_o_equal ? last_n_rows : row_count_t'(SIZE);
        if (valid_n_rows == '0) valid_n_rows = row_count_t'(1);
      end
    endcase
    case (column_last_equal_o_equal)
      1'b0: valid_m_cols = p_full_valid_count;
      1'b1: valid_m_cols = normalized_m_cols;
      default: begin
        valid_m_cols = column_last_equal_o_equal ? last_m_cols : row_count_t'(SIZE);
        if (valid_m_cols == '0) valid_m_cols = row_count_t'(1);
      end
    endcase
    elem_bytes = cfg_use_16bits ? REG_WIDTH'(2) : REG_WIDTH'(1);

    cfg_col_addr_step = cfg_tile_packed ?
        (REG_WIDTH'(cfg_tile_rows_total) << (2*SIZE_SHIFT + (cfg_use_16bits ? 1 : 0))) :
        (cfg_rhs_row_stride_b << SIZE_SHIFT);
    cfg_row_addr_step = REG_WIDTH'(1) <<
        ((cfg_tile_packed ? 2*SIZE_SHIFT : SIZE_SHIFT) + (cfg_use_16bits ? 1 : 0));
    // group_addr_step_next 由 u_group_step (kernel_group_step) 唯一驱动。

    last_col_in_group = last_col_saved_q;
    final_load_done = load_done && all_loads_issued && load_count_reached;

    load_complete = all_loads_done;


    load_weight_req_int = !clear && load_pending_q && buf_load_ready;
    dma_start_int       = load_weight_req_int && load_weight_granted;
    buf_load_start_int  = dma_start_int;
    buf_send_start_int  = !clear && (state == S_RUN) && send_weight_trigger && buf_weight_data_valid;
    ctrl_all_done_int   = !clear && (state == S_DONE);

    // 权重按列展开，每个 DMA 行对应一个输出列，行内读取连续归约元素。
    // 输入驻留模式复用相同装载顺序，输出位置替代输出通道索引。
    dma_p0_int            = REG_WIDTH'(load_tile_col) << SIZE_SHIFT;
    dma_q0_int            = REG_WIDTH'(load_tile_row) << SIZE_SHIFT;
    dma_group_int         = REG_WIDTH'(load_repeat);
    dma_tile_base_addr_int = dma_address_next;
    dma_rows_to_read_int   = REG_WIDTH'(valid_m_cols);
    dma_row_stride_b_int   = cfg_tile_packed ?
        (REG_WIDTH'(SIZE) << (cfg_use_16bits ? 1 : 0)) : cfg_rhs_row_stride_b;
    dma_rhs_zp_int         = cfg_rhs_zp;
    dma_valid_cols_int     = REG_WIDTH'(valid_n_rows);
  end

  // 描述符比较使用独立寄存操作数，地址输出继续保留完整和值。
  assign o_column_group_base = REG_WIDTH'(group_base_col) << SIZE_SHIFT;
  assign o_column_group_offset = '0;
  assign o_address_group_base = group_base_addr;
  assign o_address_row_offset = '0;
  assign o_address_column_offset = '0;
  // 描述符仅在配置接收、初始化和请求接受边沿更新。
  assign o_descriptor_update = clear || (state == S_IDLE && cfg_valid) ||
      (state == S_INIT) || dma_start_int;

  // 尾部分块直接比较当前列位置与预计算的末列索引。
  assign column_last_equal_o_equal = (column_position_q == tile_cols_total_m1);

  logic advance_row, advance_group, advance_repeat;
  // 行、分组和重复次数的更新资格独立准备，请求接收只控制寄存使能。
  always_comb begin
    advance_row = 1'b0;
    advance_group = 1'b0;
    advance_repeat = 1'b0;
    if (!last_col_in_group) begin
    end else begin
      advance_row = 1'b1;
      if (!last_tile_row) begin
      end else begin
        advance_group = 1'b1;
        if (!last_l2_group) begin
        end else if (!last_repeat) begin
          advance_repeat = 1'b1;
        end
      end
    end
  end

  // 控制状态机与单比特边界标志保留异步复位（仅 ~25 个 FDCE）
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state                  <= S_IDLE;
      load_pending_q         <= 1'b0;
      pending_loads          <= '0;
      pending_sends          <= '0;
      all_loads_done         <= 1'b0;
      all_loads_issued       <= 1'b0;
      issued_sat_q           <= 2'd0;
      last_col_saved_q       <= 1'b1;
      last_row_saved_q       <= 1'b1;
      last_l2_saved_q        <= 1'b1;
      last_repeat_saved_q    <= 1'b1;
      l2_single_q            <= 1'b1;
      tile_rows_single_q     <= 1'b1;
      first_group_single_q   <= 1'b1;
      current_group_single_q <= 1'b1;
      w_reuse_single_q       <= 1'b1;
      last_group_single_q    <= 1'b0;
    end else if (clear) begin
      state            <= S_IDLE;
      load_pending_q   <= 1'b0;
      all_loads_done   <= 1'b0;
      all_loads_issued <= 1'b0;
    end else begin
      case (state)
        S_IDLE: begin
          load_pending_q <= 1'b0;
          if (cfg_valid) begin
            pending_loads    <= '0;
            pending_sends    <= '0;
            all_loads_done   <= 1'b0;
            all_loads_issued <= 1'b0;
            issued_sat_q     <= 2'd0;
            last_col_saved_q <= 1'b1;
            last_row_saved_q <= cfg_single_tile[0];
            state            <= S_INIT;
          end
        end

        S_INIT: begin
          current_group_single_q <= first_group_single_next;
          first_group_single_q   <= first_group_single_next;
          last_col_saved_q       <= first_group_single_next;
          tile_rows_single_q     <= (tile_rows_total == count_t'(1));
          l2_single_q            <= (l2_groups_total == count_t'(1));
          last_l2_saved_q        <= (l2_groups_total == count_t'(1));
          last_repeat_saved_q    <= (repeat_total == count_t'(1));
          w_reuse_single_q       <= (w_reuse_total <= reuse_t'(1));
          last_group_single_q    <= (last_group_width <= reuse_t'(1));
          state                  <= S_RUN;
          load_pending_q         <= !all_loads_issued;
        end

        S_RUN: begin
          case ({dma_start_int, load_done})
            2'b10: pending_loads <= pending_loads + 2'd1;
            2'b01: pending_loads <= pending_loads - 2'd1;
            default: ;
          endcase
          case ({dma_start_int, buf_weight_sending_done})
            2'b10: pending_sends <= pending_sends + 2'd1;
            2'b01: pending_sends <= pending_sends - 2'd1;
            default: ;
          endcase
          if (load_done && final_load_done) begin
            all_loads_done <= 1'b1;
          end
          if (dma_start_int) begin
            if (issued_sat_q != 2'd2) issued_sat_q <= issued_sat_q + 2'd1;
            if (last_col_in_group && last_tile_row && last_l2_group && last_repeat) begin
              all_loads_issued <= 1'b1;
              load_pending_q   <= 1'b0;
            end
            if (!last_col_in_group) begin
              last_col_saved_q <= column_two_ahead_equal;
            end else begin
              last_col_saved_q <= current_group_single_q;
            end
            if (advance_row) begin
              last_row_saved_q <= (!last_tile_row) ? row_two_ahead_equal : tile_rows_single_q;
            end
            if (advance_group) begin
              if (!last_l2_group) begin
                last_l2_saved_q        <= l2_two_ahead_equal;
                current_group_single_q <= following_group_below_limit ? w_reuse_single_q : last_group_single_q;
                last_col_saved_q       <= following_group_below_limit ? w_reuse_single_q : last_group_single_q;
              end else begin
                last_l2_saved_q        <= l2_single_q;
                current_group_single_q <= first_group_single_q;
                last_col_saved_q       <= first_group_single_q;
              end
            end
            if (advance_repeat) begin
              last_repeat_saved_q <= repeat_two_ahead_equal;
            end
          end
          if (buf_weight_sending_done && sending_completes_task) begin
            state          <= S_DONE;
            load_pending_q <= 1'b0;
          end
        end

        S_DONE: begin
          load_pending_q <= 1'b0;
          if (!cfg_valid) begin
            state <= S_IDLE;
          end
        end

        default: begin
          state          <= S_IDLE;
          load_pending_q <= 1'b0;
        end
      endcase
    end
  end

  // 地址、步长与遍历计数寄存器均在 S_IDLE/S_INIT 初始化，去除异步复位消除 1000+ FDCE 与控制集分裂
  always_ff @(posedge clk) begin
    if (!clear) begin
      case (state)
        S_IDLE: begin
          if (cfg_valid) begin
            load_tile_row       <= '0;
            load_repeat         <= '0;
            tile_rows_total     <= cfg_tile_rows_total;
            tile_cols_total     <= cfg_tile_cols_total;
            l2_groups_total     <= cfg_l2_groups_total;
            repeat_total        <= cfg_repeat_total;
            last_group_width    <= cfg_last_group_width;
            last_n_rows         <= cfg_last_n_rows;
            last_m_cols         <= cfg_last_m_cols;
            current_group_width <= reuse_t'(1);
            w_reuse_total       <= w_reuse_norm;
            base_addr_reg       <= cfg_rhs_base;
            col_addr_step       <= cfg_col_addr_step;
            group_base_col      <= '0;
            column_position_q   <= '0;
            group_base_addr     <= cfg_rhs_base;
            row_base_address_q  <= cfg_rhs_base;
            dma_address_q       <= cfg_rhs_base;
          end
        end

        S_INIT: begin
          group_addr_step_q      <= group_addr_step_next;
          current_group_width    <= first_group_width;
          first_group_width_q    <= first_group_width;
          tile_cols_total_m1     <= tile_cols_total_m1_fast;
          rem_col_q              <= first_group_width;
          rem_row_q              <= tile_rows_total;
          rem_l2_q               <= l2_groups_total;
          rem_repeat_q           <= repeat_total;
          group_base_addr        <= base_addr_reg;
          column_position_q      <= '0;
          row_base_address_q     <= base_addr_reg;
          dma_address_q          <= base_addr_reg;
        end

        S_RUN: begin
          if (dma_start_int) begin
            if (!last_col_in_group) begin
              rem_col_q         <= rem_dec_out[REUSE_W-1:0];
              column_position_q <= idx_add_sum;
              dma_address_q     <= addr_add_sum;
            end else begin
              rem_col_q         <= current_group_width;
              column_position_q <= group_base_col;
            end
            if (advance_row) begin
              if (!last_tile_row) begin
                load_tile_row      <= idx_add_sum;
                rem_row_q          <= rem_dec_out;
                row_base_address_q <= addr_add_sum;
                dma_address_q      <= addr_add_sum;
              end else begin
                load_tile_row   <= '0;
                rem_row_q       <= tile_rows_total;
              end
            end
            if (advance_group) begin
              if (!last_l2_group) begin
                rem_l2_q               <= rem_dec_out;
                rem_col_q              <= following_group_width;
                group_base_col         <= idx_add_sum;
                column_position_q      <= idx_add_sum;
                current_group_width    <= following_group_width;
                group_base_addr        <= addr_add_sum;
                row_base_address_q     <= addr_add_sum;
                dma_address_q          <= addr_add_sum;
              end else begin
                rem_l2_q               <= l2_groups_total;
                rem_col_q              <= first_group_width_q;
                group_base_col         <= '0;
                column_position_q      <= '0;
                current_group_width    <= first_group_width_q;
                group_base_addr        <= base_addr_reg;
                row_base_address_q     <= base_addr_reg;
                dma_address_q          <= base_addr_reg;
              end
            end
            if (advance_repeat) begin
              load_repeat  <= idx_add_sum;
              rem_repeat_q <= rem_dec_out;
            end
          end
        end

        default: ;
      endcase
    end
  end

  // 已发出总数保留完整模宽；加载与发送数量由有界差值表示。
  assign issued_zero = (issued_sat_q == 2'd0);
  assign issued_one  = (issued_sat_q == 2'd1);
  assign load_count_reached = pending_loads == 1 || (pending_loads == 2 && issued_zero);
  kernel_completion_check u_completion (
      .i_pending_loads(pending_loads), .i_pending_sends(pending_sends),
      .i_issued_zero(issued_zero), .i_issued_one(issued_one),
      .i_all_loads_done(all_loads_done), .i_all_loads_issued(all_loads_issued),
      .i_load_done(load_done), .o_complete(sending_completes_task)
  );

endmodule

`default_nettype wire
