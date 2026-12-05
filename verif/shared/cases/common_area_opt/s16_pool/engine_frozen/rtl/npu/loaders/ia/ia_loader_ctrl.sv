/*
 * IA 缓存调度与发送控制。
 * 管理缓存有效状态和使用状态，维护 L2、L1、权重与输入激活循环。
 * 计算矩阵块地址并生成加载请求，同时允许已就绪的数据组连续发射。
 * 当前矩阵块完成最后一次复用后释放存储位置，供后续加载使用。
 */

module ia_loader_ctrl #(
    parameter int unsigned DATA_WIDTH   = 16,
    parameter int unsigned SIZE         = 16,
    parameter int unsigned BUS_WIDTH    = 32,
    parameter int unsigned REG_WIDTH    = 32,
    parameter int unsigned COUNT_WIDTH  = REG_WIDTH,
    parameter int unsigned CACHE_BLOCKS = 4,
    parameter int unsigned COMPACT_S8 = 1,
    localparam int unsigned SLOT_BLOCKS =
        ((COMPACT_S8 != 0) && (DATA_WIDTH == 16)) ? 2 * CACHE_BLOCKS : CACHE_BLOCKS,
    parameter int unsigned PS_FRAME_COUNT = SIZE,
    parameter bit p_precomputed_packed_tiles = 1'b0,
    parameter bit p_precomputed_frame_rows = 1'b0,
    parameter bit p_precomputed_slot_mask = 1'b0,
    parameter bit p_indexed_slot_rows = 1'b0,
    parameter bit p_parallel_request_match = 1'b0
) (
    input  logic clk /* 工作时钟 */,
    input  logic rst_n /* 低有效复位 */,

    // ---- 来自 top：配置参数（已锁存）----
    input  logic                        cfg_compact = 1'b0 /* 输入缓存采用8 位紧凑存储 */,
    input  logic [31:0]                  cfg_cache_blocks = 32'd0 /* 当前任务可使用的物理输入缓存块数 */,
    input logic [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] cfg_slot_mask = '0 /* 预先计算的有效缓存槽号掩码 */,
    input  logic                        cfg_valid,       // 参数有效（INIT 状态）
    input  logic [REG_WIDTH-1:0]        cfg_k /* 当前流式矩阵的行数 */,
    input  logic [REG_WIDTH-1:0]        cfg_n /* 当前流式矩阵的归约长度 */,
    input  logic                        cfg_use_16bits /* 流式输入元素采用16 位格式 */,
    input  logic                        cfg_tile_packed = 1'b0 /* 输入矩阵采用连续分块布局 */,
    input  logic [REG_WIDTH-1:0]        cfg_packed_reduction = '0 /* 连续分块布局使用的完整归约长度 */,
    input  logic [REG_WIDTH-1:0]        cfg_packed_k_tiles = '0 /* 连续分块布局在归约方向上的矩阵块数 */,
    input  logic                        cfg_bias_by_row_mode /* 偏置按流式矩阵行号选择 */,
    input  logic                        cfg_bias_at_end = 1'b0 /* 最后一次归约阶段才加入偏置 */,
    input  logic [REG_WIDTH-1:0]        cfg_lhs_base /* 流式输入矩阵的首字节地址 */,
    input  logic [REG_WIDTH-1:0]        cfg_lhs_row_stride_b /* 流式输入相邻行的字节步长 */,
    input  logic signed [REG_WIDTH-1:0] cfg_lhs_zp /* 流式输入元素的有符号零点 */,
    input  logic [REG_WIDTH-1:0]        cfg_ia_reuse_num /* 当前输入分组复用的矩阵块数 */,  // R
    input  logic [REG_WIDTH-1:0]        cfg_w_reuse_num /* 当前驻留操作数分组复用的矩阵块数 */,   // W

    // ---- 派生参数（from top）----
    input  logic [REG_WIDTH-1:0]        horizontal_tile_num /* 归约方向的矩阵块总数 */,
    input  logic [REG_WIDTH-1:0]        vertical_tile_num /* 流式行方向的矩阵块总数 */,
    input  logic [REG_WIDTH-1:0]        l2_group_num /* 流式行方向的输入分组总数 */,
    input  logic [REG_WIDTH-1:0]        l1_per_l2 /* 每个输入分组包含的归约矩阵块数 */,
    input  logic [REG_WIDTH-1:0]        ia_reuse_num_act /* 经过有效容量限制后的输入复用块数 */,
    input  logic [REG_WIDTH-1:0]        output_col_tile_num /* 输出列方向的矩阵块总数 */,
    input  logic [REG_WIDTH-1:0]        w_groups_total /* 驻留操作数的分组总数 */,
    input  logic [REG_WIDTH-1:0]        w_group_last_width /* 最后一个驻留操作数分组的有效块数 */,
    input  logic [REG_WIDTH-1:0]        rsp_beats_per_row_normal /* 普通矩阵块每行返回的数据拍数 */,
    input  logic [REG_WIDTH-1:0]        rsp_beats_per_row_last /* 归约末尾矩阵块每行返回的数据拍数 */,
    input  logic [REG_WIDTH-1:0]        rsp_rows_last_tile /* 流式行末尾矩阵块的有效行数 */,
    input  logic [31:0]                 cfg_frame_rows_last = '0 /* 最后一个输入帧的有效行数 */,

    // ---- 顶层握手 ----
    input  logic                        init_start,     // 从 IDLE→INIT 的触发
    output logic                        load_ia_req /* 请求输入块 DMA 装载 */,
    output logic [REG_WIDTH-1:0] o_coord_next_group_p0 /* 下一组输出位置候选 */,
    output logic [REG_WIDTH-1:0] o_coord_next_l1 /* 下一组通道分块候选 */,
    input  logic                        load_ia_granted /* 输入块 DMA 装载请求已获授予 */,
    input  logic                        send_ia_trigger /* 启动已就绪输入分组的行输出 */,
    output logic                        ia_data_valid /* 当前输入分组已经就绪，可启动发送 */,
    output logic [31:0]                 ps_frame_rows /* 当前部分和帧的有效行数 */,
    output logic [31:0]                 ps_frame_id /* 当前部分和帧的槽号 */,
    output logic                        ps_frame_init /* 当前帧处于首次归约，初始化部分和 */,
    output logic                        ps_frame_final /* 当前帧处于最终归约，生成输出 */,
    output logic                        ia_sending_done /* 当前输入分组的全部行发送完成 */,
    output logic                        ia_l1_switch /* 当前输入复用分组边界切换 */,
    output logic                        bias_sleep /* 当前输入组无需读取初始化偏置 */,
    output logic                        bias_load_sleep /* 当前任务阶段暂停偏置装载 */,
    output logic                        bias_switch /* 切换当前偏置分组 */,
    output logic                        bias_last_loop /* 当前偏置分组进入最后一次复用 */,
    output logic                        all_done,       // 全部完成，回 IDLE

    // ---- tile_loader 接口 ----
    output logic                        tl_start /* 启动已获得 DMA 资格的矩阵块装载 */,
    output logic [REG_WIDTH-1:0]        tl_base_addr /* 待装载矩阵块的首字节地址 */,
    // Logical matrix coordinates, captured with tl_start. Shared block DMA
    // uses these for image-derived reads; the loader consumes ordinary blocks.
    output logic [REG_WIDTH-1:0]        tl_p0 /* 待装载矩阵块的起始逻辑行坐标 */,
    output logic [REG_WIDTH-1:0]        tl_q0 /* 待装载矩阵块的归约起点 */,
    output logic [REG_WIDTH-1:0]        tl_group /* 待装载矩阵块所属的调度分组编号 */,
    output logic [REG_WIDTH-1:0]        tl_row_stride /* 矩阵块相邻输入行的字节步长 */,
    output logic [REG_WIDTH-1:0]        tl_rows_to_read /* 矩阵块需要读取的有效行数 */,
    output logic [REG_WIDTH-1:0]        tl_valid_cols /* 矩阵块每行的有效元素数 */,
    output logic [7:0]                  tl_burst_len_m1 /* 矩阵块每行的 DMA 传输拍数减一 */,
    output logic [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] tl_slot_id /* 本次装载写入的输入缓存槽号 */,
    output logic                        tl_use_16bits /* 本次装载元素使用16 位格式 */,
    output logic signed [REG_WIDTH-1:0] tl_lhs_zp /* 本次装载元素使用的有符号零点 */,
    input  logic                        tl_busy /* DMA 矩阵块装载正在进行 */,
    input  logic                        tl_tile_done /* DMA 已完成整个矩阵块的装载 */,

    // Combinational request metadata permits cache lookup before DMA grant.
    output logic                        request_valid /* 用于提前缓存查询的装载候选有效 */,
    output logic [REG_WIDTH-1:0]        request_base_addr /* 装载候选的首字节地址 */,
    output logic [REG_WIDTH-1:0]        request_p0 /* 装载候选的起始逻辑行坐标 */,
    output logic [REG_WIDTH-1:0]        request_q0 /* 装载候选的归约起点 */,
    input  logic [REG_WIDTH-$clog2(SIZE)-1:0] request_q0_base = '0 /* 参与候选归约位置比较的基准块索引 */,
    input  logic [REG_WIDTH-$clog2(SIZE)-1:0] request_q0_target = '0 /* 参与候选归约位置比较的目标块索引 */,
    output logic                        request_q0_matches /* 候选归约位置与目标块索引相同 */,
    input  logic [$clog2(SIZE+1)-1:0]     request_rows_target = '0 /* 缓存候选记录的有效行数 */,
    output logic                        request_rows_matches /* 本次装载行数与缓存候选记录相同 */,
    output logic [REG_WIDTH-1:0]        request_group /* 装载候选所属的调度分组编号 */,
    output logic [REG_WIDTH-1:0]        request_rows /* 装载候选需要读取的有效行数 */,
    output logic [REG_WIDTH-1:0]        request_cols /* 装载候选每行的有效元素数 */,
    output logic [7:0]                  request_burst_len_m1 /* 装载候选每行的 DMA 传输拍数减一 */,
    output logic [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] request_slot /* 装载候选计划使用的缓存槽号 */,
    output logic coord_next_in_group /* 当前分组中完成本块后仍有下一输入块 */,
    output logic coord_next_group_valid /* 当前加载组之后存在可准备的下一组 */,
    output logic coord_context_change /* 预取或分组切换会改变后续候选上下文 */,

    // ---- cache_mgr 发送接口（L1组级别）----
    output logic                              cache_l1_start,       // L1组发送启动脉冲
    output logic [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]   cache_l1_slot_start,  // 起始 slot
    output logic [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]   cache_l1_slot_end,    // 终止 slot（含，支持回绕）
    output logic                              cache_l1_is_init,     // L1 组 is_init 标记
    output logic                              cache_l1_calc_done,   // L1 组 calc_done 标记
    output logic [$clog2(SIZE + 1)-1:0]       cache_slot_rows [SLOT_BLOCKS], // 每 slot 有效行数
    // 索引接口保留三个独立读地址，表数据由同一写端口更新。
    input logic [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]
        cache_row_index [3] = '{default:'0} /* 三个独立查询端口的输入缓存槽号 */,
    (* keep = p_indexed_slot_rows *) output logic [$clog2(SIZE+1)-1:0] cache_row_value [3] /* 三个查询槽号对应的有效行数 */,
    input  logic                              cache_tile_done,      // 单 tile 输出完成
    input  logic                              cache_l1_done         // L1 组全部输出完成
);

  // =====================================================================
  // 局部参数
  // =====================================================================
  localparam int LOG2_SIZE     = $clog2(SIZE);
  localparam int BYTE_PER_BEAT = BUS_WIDTH / 8;
  localparam int LOG2_BPB      = $clog2(BYTE_PER_BEAT);
  localparam int SLOT_W        = (SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS);
  localparam int LOAD_CNT_W    = $clog2(SLOT_BLOCKS + 1);
  localparam int W_CNT_W       = (PS_FRAME_COUNT <= 1) ? 1 : ($clog2(PS_FRAME_COUNT) + 1);
  localparam int ROW_CNT_W     = $clog2(SIZE + 1);
  localparam int CNT_W         = (COUNT_WIDTH < 1) ? 1 : COUNT_WIDTH;
  typedef logic [CNT_W-1:0] count_t;
`ifdef ASIC_SYNTHESIS
  localparam bit p_saved_load_boundary = 1'b0;
`elsif SYNTHESIS
`ifdef XILINX_FPGA
  localparam bit p_saved_load_boundary = 1'b1;
`else
  localparam bit p_saved_load_boundary = 1'b0;
`endif
`else
  localparam bit p_saved_load_boundary = 1'b0;
`endif
  wire [31:0] active_cache_blocks = cfg_cache_blocks == 0 ? 32'(CACHE_BLOCKS) : cfg_cache_blocks;
  // 上层可在配置边沿保存槽位掩码，所有运行阶段复用同一映射。
  wire [SLOT_W-1:0] slot_mask = p_precomputed_slot_mask ? cfg_slot_mask :
      ((COMPACT_S8 != 0) && (DATA_WIDTH == 16) && cfg_compact)
      ? SLOT_W'((active_cache_blocks << 1) - 1) : SLOT_W'(active_cache_blocks - 1);

  // =====================================================================
  // 状态机
  // =====================================================================
  typedef enum logic [2:0] {
    S_IDLE    = 3'b000,
    S_INIT    = 3'b001,
    S_LOAD    = 3'b010,  // 正在加载（可能同时发送）
    S_SEND    = 3'b011,  // 纯发送（当前无需再加载）
    S_DONE    = 3'b100
  } state_t;

  (* fsm_encoding = "sequential" *) state_t state;
  state_t state_nxt;

  // =====================================================================
  // IA 行步长按幂次复用数量或 25 倍生成，其他配置保留单组步长。
  // =====================================================================
  logic [REG_WIDTH-1:0] tile_row_step_b;
  logic [REG_WIDTH-1:0] l2_group_row_step_b;

  logic [REG_WIDTH-1:0] packed_k_tiles;

  // 上层可在配置接收边沿提前保存分块数；独立控制器保留本周期输入计算。
  if (p_precomputed_packed_tiles) begin : g_precomputed_packed_tiles
    assign packed_k_tiles = cfg_packed_k_tiles;
  end else begin : g_local_packed_tiles
    logic [REG_WIDTH-1:0] packed_reduction;
    logic unused_packed_tiles_carry;

    assign packed_reduction = (cfg_packed_reduction != '0) ? cfg_packed_reduction : cfg_n;
    assign {unused_packed_tiles_carry, packed_k_tiles} =
        {1'b0, (packed_reduction >> LOG2_SIZE)} +
        {1'b0, REG_WIDTH'((packed_reduction & REG_WIDTH'(SIZE - 1)) != '0)};
  end

  logic row_steps_i_enable, row_steps_i_tile_packed, row_steps_i_use_16bits;
  logic [REG_WIDTH-1:0] row_steps_i_reuse_num, row_steps_i_row_stride, row_steps_i_packed_tiles;
  logic [REG_WIDTH-1:0] row_steps_o_tile_step, row_steps_o_group_step;

  assign row_steps_i_enable = (state == S_IDLE) && init_start;
  assign row_steps_i_tile_packed = cfg_tile_packed;
  assign row_steps_i_use_16bits = cfg_use_16bits;
  assign row_steps_i_reuse_num = cfg_ia_reuse_num;
  assign row_steps_i_row_stride = cfg_lhs_row_stride_b;
  assign row_steps_i_packed_tiles = packed_k_tiles;
  assign tile_row_step_b = row_steps_o_tile_step;
  assign l2_group_row_step_b = row_steps_o_group_step;

  // 两组步长共用配置输入，在独立算术模块内保持原有接收边沿。
  ia_row_step_register #(.p_width(REG_WIDTH), .p_size(SIZE)) u_row_steps (
    .clk(clk), .rst_n(rst_n),
    .i_enable(row_steps_i_enable), .i_tile_packed(row_steps_i_tile_packed),
    .i_use_16bits(row_steps_i_use_16bits), .i_reuse_num(row_steps_i_reuse_num),
    .i_row_stride(row_steps_i_row_stride), .i_packed_tiles(row_steps_i_packed_tiles),
    .o_tile_step(row_steps_o_tile_step), .o_group_step(row_steps_o_group_step)
  );

  // =====================================================================
  // Cache Block 状态表
  // =====================================================================
  // valid: 数据已加载完毕，可供读取
  // busy:  正在被发送使用中（不可覆写）
  logic blk_valid [SLOT_BLOCKS];
  logic blk_busy  [SLOT_BLOCKS];

  // =====================================================================
  // 循环计数器
  // =====================================================================
  count_t l2_idx;
  count_t l1_idx;
  count_t l1_idx_next;
  count_t w_group_idx;
  logic [W_CNT_W-1:0] w_cnt;
  logic [LOAD_CNT_W-1:0] ia_idx;

  // =====================================================================
  // 加载跟踪
  // =====================================================================
  logic [LOAD_CNT_W-1:0] load_ia_cursor;    // 当前 L1 组中正在加载第几个 tile（0..r_cur-1）
  logic [LOAD_CNT_W-1:0] load_tiles_done;   // 当前 L1 组中已加载完成的 tile 数

  // slot 分配
  logic [SLOT_W-1:0] wr_slot_ptr;          // 下一个写入slot
  logic [SLOT_W-1:0] rd_slot_base;         // 当前 L1 组的读基地址

  // =====================================================================
  // Prefetch: 在最后一次 reuse 期间，提前加载下一 L1 组
  // =====================================================================
  logic is_final_l1_group;                  // 没有后续 L1 组可预取
  logic is_last_l2_group;
  logic is_last_w_group;
  logic is_last_l1_group;
  count_t l2_group_last_idx;
  count_t w_group_last_idx;
  count_t l1_last_idx;
  count_t last_col_tile_idx;
  logic [REG_WIDTH-1:0] last_col_valid_cols;
  count_t next_l1_idx;        // 下一 L1 组的列索引
  count_t next_w_group_idx;   // 下一输出列组索引
  logic                 next_group_advances_l2; // 下一 L1 组是否跨到新的 L2 行组
  logic                 next_group_is_last_l2;  // 下一 L1 组是否属于最后一个 L2 行组
  count_t next_r_cur;         // 下一组的 R 上界
  logic [REG_WIDTH-1:0] next_l2_row_base;   // 下一组的 L2 行基地址
  logic [REG_WIDTH-1:0] pf_tile_col_byte_offset; // 下一组列字节偏移
  logic can_prefetch;                       // 预取条件成立（组合）
  logic prefetch_active;                    // 预取模式已激活（寄存器）
  logic prefetch_entering;                  // 预取进入脉冲
  logic can_overlap_prefetch;                // 当前配置下 cache 可同时容纳当前组和下一组
  logic [SLOT_W-1:0] pf_rd_slot_base;       // 下一组的读基地址
  logic [LOAD_CNT_W-1:0] pf_r_target;         // 预取组的 R 上界，进入预取时锁存
  logic retirement_l1;                      // L1 组退休条件
  logic [LOAD_CNT_W-1:0] load_r_target;      // 当前加载的 R 目标
  logic [W_CNT_W-1:0] w_cur_r;
  count_t first_w_group_width;
  count_t next_w_group_width;
  logic                 load_l2_is_last;     // 当前加载批次是否为最后一个 L2 行组

  // =====================================================================
  // L1 连续输出控制
  // =====================================================================
  logic in_l1_output;              // L1 组输出进行中（l1_start 后 → cache_l1_done 前）
  logic [SLOT_W-1:0] next_rd_slot; // 下一个要发送的 slot（用于 blk_busy 管理）

  // =====================================================================
  // 派生计算
  // =====================================================================
  // 当前 L2 组的 R 上界
  count_t r_cur;
  assign r_cur = is_last_l2_group ? count_t'(ia_reuse_num_act) : count_t'(cfg_ia_reuse_num);

  logic [LOG2_SIZE-1:0] cfg_n_tail_cols;
  assign cfg_n_tail_cols = cfg_n[LOG2_SIZE-1:0];

  // W 上界（最后一个输出列组可能不足 cfg_w_reuse_num）
  count_t w_cur;
  assign w_cur = count_t'(w_cur_r);

  logic ia_iter_last;
  logic w_iter_last;
  logic ia_iter_last_narrow;
  logic w_iter_last_narrow;
  logic retirement_l1_guard;
  logic [LOAD_CNT_W-1:0] ia_idx_cnt;
  logic [LOAD_CNT_W-1:0] r_cur_cnt;
  logic [W_CNT_W-1:0] w_cnt_narrow;
  logic [W_CNT_W-1:0] w_cur_narrow;
  logic ia_iter_last_current;
  assign ia_idx_cnt = ia_idx[LOAD_CNT_W-1:0];
  assign r_cur_cnt = r_cur[LOAD_CNT_W-1:0];
  assign w_cnt_narrow = w_cnt[W_CNT_W-1:0];
  assign w_cur_narrow = w_cur[W_CNT_W-1:0];
  // 将迭代索引的加一比较按相邻位分组，完整保留模运算与四态传播。
  increment_equal #(.p_width(LOAD_CNT_W), .p_preserve_pairs(1'b1),
      .p_reduce_group_width(6)) u_ia_iteration_end (
    .i_a(ia_idx_cnt), .i_target(r_cur_cnt), .o_equal(ia_iter_last_current)
  );
  if (CNT_W >= LOAD_CNT_W) begin : g_parallel_iteration_end
    (* keep = 1 *) logic regular_last, tail_last;
    // 两个复用边界分别比较，尾组标志只在比较完成后选择单个位。
    increment_equal #(.p_width(LOAD_CNT_W), .p_preserve_pairs(1'b1),
      .p_reduce_group_width(6)) u_regular (
      .i_a(ia_idx_cnt),
      .i_target(LOAD_CNT_W'(count_t'(cfg_ia_reuse_num))), .o_equal(regular_last)
    );
    increment_equal #(.p_width(LOAD_CNT_W), .p_preserve_pairs(1'b1),
      .p_reduce_group_width(6)) u_tail (
      .i_a(ia_idx_cnt),
      .i_target(LOAD_CNT_W'(count_t'(ia_reuse_num_act))), .o_equal(tail_last)
    );
    always_comb begin
      ia_iter_last_narrow = ia_iter_last_current;
      case (is_last_l2_group)
        1'b0: ia_iter_last_narrow = regular_last;
        1'b1: ia_iter_last_narrow = tail_last;
        default: ;
      endcase
    end
  end else begin : g_direct_iteration_end
    assign ia_iter_last_narrow = ia_iter_last_current;
  end
  logic w_iter_last_parallel;
  increment_equal #(.p_width(W_CNT_W), .p_preserve_pairs(1'b1),
      .p_reduce_group_width(6)) u_w_iteration_end (
    .i_a(w_cnt_narrow), .i_target(w_cur_narrow), .o_equal(w_iter_last_parallel)
  );
  always_comb begin
    w_iter_last_narrow = ((w_cnt_narrow + W_CNT_W'(1)) == w_cur_narrow);
    case (^{w_cnt_narrow, w_cur_narrow})
      1'b0, 1'b1: w_iter_last_narrow = w_iter_last_parallel;
      default: ;
    endcase
  end
  assign ia_iter_last = ia_iter_last_narrow;
  assign w_iter_last  = w_iter_last_narrow;

  count_t l2_next_equal_i_a;
  count_t l2_next_equal_i_target;
  logic l2_next_equal_o_equal;

  count_t w_group_next_equal_i_a;
  count_t w_group_next_equal_i_target;
  logic w_group_next_equal_o_equal;

  // 相邻两位独立检查定宽加一关系，分组归并结果供循环和预取边界共用。
  assign l2_next_equal_i_a = l2_idx;
  assign l2_next_equal_i_target = l2_group_last_idx;
  increment_equal #(.p_width(CNT_W), .p_preserve_pairs(1'b1),
      .p_reduce_group_width(6)) u_l2_next_equal (
      .i_a(l2_next_equal_i_a),
      .i_target(l2_next_equal_i_target),
      .o_equal(l2_next_equal_o_equal)
  );

  assign w_group_next_equal_i_a = w_group_idx;
  assign w_group_next_equal_i_target = w_group_last_idx;
  increment_equal #(.p_width(CNT_W), .p_preserve_pairs(1'b1),
      .p_reduce_group_width(6)) u_w_group_next_equal (
      .i_a(w_group_next_equal_i_a),
      .i_target(w_group_next_equal_i_target),
      .o_equal(w_group_next_equal_o_equal)
  );

  always_comb begin
    first_w_group_width = (w_groups_total <= REG_WIDTH'(1))
                        ? count_t'(w_group_last_width)
                        : count_t'(cfg_w_reuse_num);
    if (first_w_group_width == '0)
      first_w_group_width = count_t'(1);

    if (is_last_w_group) begin
      next_w_group_width = (w_group_last_idx == '0)
                         ? count_t'(w_group_last_width)
                         : count_t'(cfg_w_reuse_num);
    end else if (w_group_next_equal_o_equal) begin
      next_w_group_width = count_t'(w_group_last_width);
    end else begin
      next_w_group_width = count_t'(cfg_w_reuse_num);
    end
    if (next_w_group_width == '0)
      next_w_group_width = count_t'(1);
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      w_cur_r <= W_CNT_W'(1);
    end else if (state == S_IDLE && init_start) begin
      w_cur_r <= W_CNT_W'(first_w_group_width);
    end else if ((state == S_SEND || state == S_LOAD) && cache_tile_done &&
                 ia_iter_last && w_iter_last && is_last_l1_group) begin
      w_cur_r <= W_CNT_W'(next_w_group_width);
    end
  end

  // 计数和末项索引形成完整模运算结果，在各自的更新边沿保存。
   count_t l2_group_last_value, w_group_last_value, last_column_value;
   count_t l1_index_advance, l1_next_index_advance, l2_tile_row_advance;
   logic [REG_WIDTH-1:0] load_cursor_p0_advance;
  assign l2_group_last_value = count_t'(l2_group_num - REG_WIDTH'(1));
  assign w_group_last_value = count_t'(w_groups_total - REG_WIDTH'(1));
  assign last_column_value = count_t'(horizontal_tile_num - REG_WIDTH'(1));
  assign l1_index_advance = l1_idx + 1;
  assign l1_next_index_advance = l1_idx_next + 1;

  // =====================================================================
  // Loop-boundary flags
  // =====================================================================
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l2_group_last_idx <= '0;
      w_group_last_idx  <= '0;
      l1_last_idx       <= '0;
      last_col_tile_idx <= '0;
      last_col_valid_cols <= REG_WIDTH'(SIZE);
      is_last_l2_group  <= 1'b1;
      is_last_w_group   <= 1'b1;
      is_last_l1_group  <= 1'b1;
    end else if (state == S_IDLE && init_start) begin
      l2_group_last_idx <= (l2_group_num <= REG_WIDTH'(1)) ? '0 : l2_group_last_value;
      w_group_last_idx  <= (w_groups_total <= REG_WIDTH'(1)) ? '0 : w_group_last_value;
      l1_last_idx       <= (l1_per_l2 <= REG_WIDTH'(1)) ? '0 : count_t'(l1_per_l2 - REG_WIDTH'(1));
      last_col_tile_idx <= (horizontal_tile_num <= REG_WIDTH'(1)) ? '0 : last_column_value;
      last_col_valid_cols <= (cfg_n_tail_cols == '0) ? REG_WIDTH'(SIZE) : REG_WIDTH'(cfg_n_tail_cols);
      is_last_l2_group  <= (l2_group_num <= REG_WIDTH'(1));
      is_last_w_group   <= (w_groups_total <= REG_WIDTH'(1));
      is_last_l1_group  <= (l1_per_l2 <= REG_WIDTH'(1));
    end else if (state == S_INIT) begin
      is_last_l2_group <= (l2_group_last_idx == '0);
      is_last_w_group  <= (w_group_last_idx == '0);
      is_last_l1_group <= (l1_last_idx == '0);
    end else if ((state == S_SEND || state == S_LOAD) && cache_tile_done &&
                 ia_iter_last && w_iter_last) begin
      if (!is_last_l1_group) begin
          is_last_l1_group <= (l1_idx_next == l1_last_idx);
      end else begin
        is_last_l1_group <= (l1_last_idx == '0);
        if (!is_last_w_group) begin
          is_last_w_group <= w_group_next_equal_o_equal;
        end else begin
          is_last_w_group <= (w_group_last_idx == '0);
          if (!is_last_l2_group) begin
            is_last_l2_group <= l2_next_equal_o_equal;
          end
        end
      end
    end
  end

  // tile 行列坐标
  count_t tile_row_idx;
  count_t tile_col_idx;
  count_t l2_tile_row_base;
  assign l2_tile_row_advance = l2_tile_row_base + count_t'(cfg_ia_reuse_num);
  always_comb begin
    tile_row_idx = l2_tile_row_base + count_t'(ia_idx);
    tile_col_idx = l1_idx;
  end

  logic is_last_col_tile, is_last_row_tile, is_first_tile;
  assign is_last_col_tile = (tile_col_idx == last_col_tile_idx);
  assign is_last_row_tile = (tile_row_idx == count_t'(vertical_tile_num - REG_WIDTH'(1)));
  // 首列标志与列计数器同时更新，部分和帧直接读取保存结果。

  logic load_is_last_row_tile;
  logic [LOAD_CNT_W-1:0] load_ia_cursor_cnt;
  logic [LOAD_CNT_W-1:0] load_tiles_done_cnt;
  logic [LOAD_CNT_W-1:0] load_r_target_cnt;
  assign load_ia_cursor_cnt = load_ia_cursor[LOAD_CNT_W-1:0];
  assign load_tiles_done_cnt = load_tiles_done[LOAD_CNT_W-1:0];
  assign load_r_target_cnt = load_r_target[LOAD_CNT_W-1:0];
  // 三种加载上界独立比较，预取和尾组选择在比较结果之后合并。
  logic [LOAD_CNT_W-1:0] load_last_equal_i_zero;
  logic [LOAD_CNT_W-1:0] load_last_equal_i_regular;
  logic [LOAD_CNT_W-1:0] load_last_equal_i_tail;
  logic [LOAD_CNT_W-1:0] load_last_equal_i_prefetch;
  logic load_last_equal_i_one;
  (* keep = p_saved_load_boundary *) logic load_last_equal_o_regular, load_last_equal_o_tail, load_last_equal_o_prefetch;
  assign load_last_equal_i_zero = '0;
  assign load_last_equal_i_regular = LOAD_CNT_W'(count_t'(cfg_ia_reuse_num));
  assign load_last_equal_i_tail = LOAD_CNT_W'(count_t'(ia_reuse_num_act));
  assign load_last_equal_i_prefetch = pf_r_target;
  assign load_last_equal_i_one = 1'b1;
  // 下一游标与当前游标在同一边沿保存，末项比较直接读取完整计数值。
  if (p_saved_load_boundary) begin : g_saved_load_boundary
    logic [LOAD_CNT_W-1:0] cursor_after_q;
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) cursor_after_q <= LOAD_CNT_W'(1);
      else if (retirement_l1 && !prefetch_active) cursor_after_q <= LOAD_CNT_W'(1);
      else if (state == S_INIT) cursor_after_q <= LOAD_CNT_W'(1);
      else if (prefetch_entering) cursor_after_q <= LOAD_CNT_W'(1);
      else if ((state == S_LOAD || state == S_SEND) && tl_tile_done)
        cursor_after_q <= load_ia_cursor_cnt + LOAD_CNT_W'(2);
    end
    localparam int p_boundary_groups = (LOAD_CNT_W + 2) / 3;
    logic [2:0][LOAD_CNT_W-1:0] boundary_limit;
    (* keep = 1 *) logic [2:0][p_boundary_groups-1:0] boundary_group_equal;
    assign boundary_limit = {load_last_equal_i_prefetch, load_last_equal_i_tail, load_last_equal_i_regular};
    // 每组独立比较三对计数位，运行模式只选择完整的边界结果。
    for (genvar source = 0; source < 3; source++) begin : g_source
      for (genvar group_index = 0; group_index < p_boundary_groups; group_index++) begin : g_group
        localparam int p_first = group_index * 3;
        localparam int p_width = LOAD_CNT_W - p_first < 3 ? LOAD_CNT_W - p_first : 3;
        assign boundary_group_equal[source][group_index] =
            cursor_after_q[p_first +: p_width] == boundary_limit[source][p_first +: p_width];
      end
    end
    assign load_last_equal_o_regular = &boundary_group_equal[0];
    assign load_last_equal_o_tail = &boundary_group_equal[1];
    assign load_last_equal_o_prefetch = &boundary_group_equal[2];
  end else begin : g_current_load_boundary
  add_equal #(.p_width(LOAD_CNT_W)) u_regular (
      .i_a(load_ia_cursor_cnt), .i_b(load_last_equal_i_zero),
      .i_target(load_last_equal_i_regular), .i_carry_in(load_last_equal_i_one),
      .o_equal(load_last_equal_o_regular)
  );
  add_equal #(.p_width(LOAD_CNT_W)) u_tail (
      .i_a(load_ia_cursor_cnt), .i_b(load_last_equal_i_zero),
      .i_target(load_last_equal_i_tail), .i_carry_in(load_last_equal_i_one),
      .o_equal(load_last_equal_o_tail)
  );
  add_equal #(.p_width(LOAD_CNT_W)) u_prefetch (
      .i_a(load_ia_cursor_cnt), .i_b(load_last_equal_i_zero),
      .i_target(load_last_equal_i_prefetch), .i_carry_in(load_last_equal_i_one),
      .o_equal(load_last_equal_o_prefetch)
  );
  end
  if (p_saved_load_boundary) begin : g_selected_load_boundary
    (* keep = 1 *) logic [2:0] selected_last;
    assign selected_last[0] = !prefetch_active && !is_last_l2_group && load_last_equal_o_regular;
    assign selected_last[1] = !prefetch_active && is_last_l2_group && load_last_equal_o_tail;
    assign selected_last[2] = prefetch_active && load_last_equal_o_prefetch;
    assign load_is_last_row_tile = load_l2_is_last && (|selected_last);
  end else begin : g_direct_load_boundary
    assign load_is_last_row_tile = load_l2_is_last &&
        (prefetch_active ? load_last_equal_o_prefetch :
         (is_last_l2_group ? load_last_equal_o_tail : load_last_equal_o_regular));
  end
  logic load_is_last_col_tile;
  assign load_is_last_col_tile = prefetch_active ?
    (next_l1_idx == last_col_tile_idx) :
    (tile_col_idx == last_col_tile_idx);

  // 有效行数
  logic [REG_WIDTH-1:0] send_valid_rows;
  assign send_valid_rows = is_last_row_tile ? rsp_rows_last_tile : REG_WIDTH'(SIZE);

  logic [REG_WIDTH-1:0] load_rows_cur;
  assign load_rows_cur = load_is_last_row_tile ? rsp_rows_last_tile : REG_WIDTH'(SIZE);

  logic [REG_WIDTH-1:0] load_cols_cur;
  assign load_cols_cur = load_is_last_col_tile ? last_col_valid_cols : REG_WIDTH'(SIZE);

  // 普通与末列突发长度独立完成减一，列边界只选择已完成的八位结果。
  logic [7:0] load_burst_len_m1, normal_burst_len_m1, last_burst_len_m1;
  ia_burst_decrement #(.p_width(REG_WIDTH)) u_normal_burst (
    .i_beats(rsp_beats_per_row_normal), .o_length(normal_burst_len_m1));
  ia_burst_decrement #(.p_width(REG_WIDTH)) u_last_burst (
    .i_beats(rsp_beats_per_row_last), .o_length(last_burst_len_m1));
  assign load_burst_len_m1 = cfg_tile_packed ?
    8'((SIZE / BYTE_PER_BEAT) * (cfg_use_16bits ? 2 : 1) - 1) :
    (load_is_last_col_tile ? last_burst_len_m1 : normal_burst_len_m1);

  // 当前读 slot = rd_slot_base + ia_idx
  logic [SLOT_W-1:0] current_rd_slot;
  assign current_rd_slot = (SLOT_BLOCKS <= 1) ? '0 : ((rd_slot_base + ia_idx[SLOT_W-1:0]) & slot_mask);

  // 下一个要发送的 slot（用于 blk_busy 管理）
  assign next_rd_slot = (SLOT_BLOCKS <= 1) ? '0 : ((rd_slot_base + SLOT_W'(ia_idx + 1)) & slot_mask);

  (* ram_style = "distributed" *) logic [ROW_CNT_W-1:0] slot_rows_reg [SLOT_BLOCKS];

  // =====================================================================
  // L2 行基地址
  // =====================================================================
  logic [REG_WIDTH-1:0] l2_row_base;
  logic                 l2_group_retire;

  logic [REG_WIDTH-1:0] l2_row_base_advanced;
  logic unused_l2_row_carry;
  parallel_prefix_add #(
    .p_width(REG_WIDTH), .p_group_width(4), .p_preserve_groups(1'b1),
    .p_carry_select_width(16)
  ) u_l2_row_advance (
    .i_a(l2_row_base), .i_b(l2_group_row_step_b), .i_carry(1'b0),
    .o_sum(l2_row_base_advanced), .o_carry(unused_l2_row_carry)
  );

  assign l2_group_retire = (state == S_SEND || state == S_LOAD) && cache_tile_done &&
                           ia_iter_last &&
                           w_iter_last &&
                           is_last_l1_group &&
                           is_last_w_group;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l2_row_base <= '0;
      l2_tile_row_base <= '0;
    end else if (state == S_IDLE && init_start) begin
      l2_row_base <= cfg_lhs_base;
      l2_tile_row_base <= '0;
    end else if (l2_group_retire) begin
      l2_row_base <= l2_row_base_advanced;
      l2_tile_row_base <= l2_tile_row_advance;
    end
  end

  // tile 基地址
  logic [REG_WIDTH-1:0] tile_col_byte_offset;
  assign tile_col_byte_offset = REG_WIDTH'(tile_col_idx) <<
      ((cfg_tile_packed ? 2*LOG2_SIZE : LOG2_SIZE) + (cfg_use_16bits ? 1 : 0));

  // prefetch 地址参数
  assign pf_tile_col_byte_offset = REG_WIDTH'(next_l1_idx) <<
      ((cfg_tile_packed ? 2*LOG2_SIZE : LOG2_SIZE) + (cfg_use_16bits ? 1 : 0));
  always_comb begin
    if (next_group_advances_l2)
      next_l2_row_base = l2_row_base_advanced;
    else
      next_l2_row_base = l2_row_base;
  end

   logic [REG_WIDTH-1:0] computed_tile_base;
   logic [REG_WIDTH-1:0] load_row_base_advanced;
  logic [REG_WIDTH-1:0] load_cursor_row_base;
  logic [REG_WIDTH-1:0] load_cursor_p0;
  assign load_cursor_p0_advance = load_cursor_p0 + REG_WIDTH'(SIZE);
  wire [REG_WIDTH-1:0] next_group_p0 =
      (REG_WIDTH'(l2_tile_row_base) +
       (next_group_advances_l2 ? cfg_ia_reuse_num : REG_WIDTH'(0))) << LOG2_SIZE;
  assign o_coord_next_group_p0 = next_group_p0;
  assign o_coord_next_l1 = REG_WIDTH'(next_l1_idx);
  assign load_row_base_advanced = load_cursor_row_base + tile_row_step_b;
  logic [REG_WIDTH-1:0] tile_base_i_base, tile_base_i_step, tile_base_o_address;
  assign tile_base_i_base = load_cursor_row_base;
  assign tile_base_i_step = prefetch_active ? pf_tile_col_byte_offset : tile_col_byte_offset;
  assign computed_tile_base = tile_base_o_address;

  // 选定列偏移后计算完整地址，部分和并行形成并保留低段进位。
  ia_address_add #(.p_width(REG_WIDTH)) u_tile_base (
    .i_base(tile_base_i_base), .i_step(tile_base_i_step), .o_address(tile_base_o_address)
  );

  // =====================================================================
  // 加载触发逻辑
  // =====================================================================
  // load_r_target: 当前加载目标 R（prefetch 时为下一组的 R）
  assign load_r_target = prefetch_active ? pf_r_target : LOAD_CNT_W'(r_cur);

  // 当前加载批次的所有 tile 都已加载完
  logic l1_load_complete;
  logic l1_load_complete_event;
  logic completion_count_ready;
  logic [2:0][LOAD_CNT_W-1:0] load_count_limits;
  logic [2:0] load_count_equal, load_count_next_equal;
  logic [LOAD_CNT_W-1:0] load_count_i_value;
  assign load_count_i_value = load_tiles_done_cnt;
  assign load_count_limits[0] = LOAD_CNT_W'(count_t'(cfg_ia_reuse_num));
  assign load_count_limits[1] = LOAD_CNT_W'(count_t'(ia_reuse_num_act));
  assign load_count_limits[2] = pf_r_target;
  // 普通组、尾组和预取组分别比较完整计数，分组选择只处理一位结果。
  for (genvar group_kind = 0; group_kind < 3; group_kind++) begin : g_load_count_match
    assign load_count_equal[group_kind] = load_count_i_value == load_count_limits[group_kind];
    increment_equal #(.p_width(LOAD_CNT_W), .p_preserve_pairs(1'b1),
        .p_reduce_group_width(6)) u_next_count (
        .i_a(load_count_i_value), .i_target(load_count_limits[group_kind]),
        .o_equal(load_count_next_equal[group_kind])
    );
  end
  always_comb begin
    l1_load_complete = load_tiles_done_cnt == load_r_target_cnt;
    completion_count_ready = (load_tiles_done_cnt + LOAD_CNT_W'(1)) == load_r_target_cnt;
    case (^{load_tiles_done_cnt, load_r_target_cnt, prefetch_active, is_last_l2_group})
      1'b0, 1'b1: begin
        if (prefetch_active) begin
          l1_load_complete = load_count_equal[2];
          completion_count_ready = load_count_next_equal[2];
        end else begin
          l1_load_complete = is_last_l2_group ? load_count_equal[1] : load_count_equal[0];
          completion_count_ready = is_last_l2_group ? load_count_next_equal[1] : load_count_next_equal[0];
        end
      end
      default: begin end
    endcase
  end
  assign l1_load_complete_event =
      ((state == S_LOAD) || (state == S_SEND && prefetch_active)) &&
      tl_tile_done && completion_count_ready;

  // 可以开始加载下一个 tile 的条件：
  //   1. tile_loader 空闲
  //   2. load_ia_cursor < load_r_target（还有 tile 需要加载）
  //   3. 目标 slot 空闲（!blk_busy 且 !blk_valid）
  //   4. 在 S_LOAD 状态，或在 S_SEND 且 prefetch 已激活
  //   5. 还没加载完所有 tile

  logic load_regular_pending, load_tail_pending, load_prefetch_pending;
  logic load_target_pending;
  // 各加载上界分别检查剩余请求，最后选择当前组，避免目标选择进入比较器。
  logic [2:0] load_cursor_less, unused_load_cursor_equal;
  logic [2:0][LOAD_CNT_W-1:0] load_pending_limits;
  assign load_pending_limits = {load_last_equal_i_prefetch, load_last_equal_i_tail, load_last_equal_i_regular};
  // 各组三位的大小关系独立计算，平衡归并后与相应计数完成标志共同形成请求资格。
  for (genvar limit_index = 0; limit_index < 3; limit_index++) begin : g_pending_compare
    parallel_unsigned_compare #(.p_width(LOAD_CNT_W), .p_preserve_groups(1'b1),
        .p_infer_arithmetic(1'b0), .p_preserve_equal_output(1'b0),
        .p_preserve_partial_less(1'b0)) u_compare (
        .i_a(load_ia_cursor_cnt), .i_b(load_pending_limits[limit_index]),
        .o_less(load_cursor_less[limit_index]), .o_equal(unused_load_cursor_equal[limit_index])
    );
  end
  assign load_regular_pending = load_cursor_less[0] && (load_tiles_done_cnt != load_last_equal_i_regular);
  assign load_tail_pending = load_cursor_less[1] && (load_tiles_done_cnt != load_last_equal_i_tail);
  assign load_prefetch_pending = load_cursor_less[2] && (load_tiles_done_cnt != load_last_equal_i_prefetch);
  assign load_target_pending = prefetch_active ? load_prefetch_pending :
      (is_last_l2_group ? load_tail_pending : load_regular_pending);
  logic can_start_load;
  logic load_state_active, load_slot_busy, load_slot_valid;
  assign load_state_active = (state == S_LOAD) || (state == S_SEND && prefetch_active);
  assign load_slot_busy = blk_busy[wr_slot_ptr];
  assign load_slot_valid = blk_valid[wr_slot_ptr];
  // 槽号选择独立完成后再合并加载条件，保留当周期请求许可。
  assign can_start_load = load_state_active && !tl_busy && load_target_pending &&
                              !load_slot_busy && !load_slot_valid;
  // 当前是否存在待加载工作（用于维持 req 握手）
  logic load_need_active;
  assign load_need_active = (state == S_INIT)
                         || (((state == S_LOAD) || (state == S_SEND && prefetch_active))
                             && !l1_load_complete);

  // =====================================================================
  // 发送就绪逻辑
  // =====================================================================
  // 当前 ia_idx 要发送的 slot 是否 valid
  logic send_group_ready_r;

  logic completion_eligible;
  logic group_ready_reference;
  logic [3:0] group_ready_cases;
  logic in_l1_output_after;
  logic [3:0][1:0] completion_candidates;
  logic [1:0] completion_qualified, completion_next;
  logic stream_ready_i_eligible, stream_ready_i_clear_output, stream_ready_i_output_active;
  logic stream_ready_i_send_trigger, stream_ready_i_current_valid, stream_ready_i_output_done;
  logic stream_ready_o_valid;
  (* keep = 1 *) logic data_stream_eligible;
  assign completion_eligible = load_state_active && completion_count_ready;

  function automatic logic group_readiness(
      input logic current_ready, // 已保存的分组就绪标志
      input logic initializing, // 当前周期清理初始化状态
      input logic retiring, // 当前输入组完成发送并退休
      input logic prefetch, // 当前正在预取下一组数据
      input logic complete, // 已保存计数表明当前装载完成
      input logic event_ready // 当周期完成事件使当前装载结束
  );
    group_readiness = current_ready;
    if (initializing) begin
      group_readiness = 1'b0;
    end else if (retiring) begin
      group_readiness = prefetch && (complete || event_ready);
    end else if (!prefetch && (complete || event_ready)) begin
      group_readiness = 1'b1;
    end
  endfunction

  // 装载事件到达前并行形成两种资格，事件仅选择当前周期的最终结果。
  always_comb begin
    group_ready_reference = group_readiness(send_group_ready_r, state == S_INIT,
        retirement_l1, prefetch_active, l1_load_complete, l1_load_complete_event);
    in_l1_output_after = in_l1_output;
    if (state == S_IDLE || state == S_INIT) begin
      in_l1_output_after = 1'b0;
    end else if (send_ia_trigger && ia_data_valid) begin
      in_l1_output_after = 1'b1;
    end else if (cache_l1_done) begin
      in_l1_output_after = 1'b0;
    end
    for (int event_case = 0; event_case < 4; event_case++) begin
      group_ready_cases[event_case] = group_readiness(send_group_ready_r, state == S_INIT,
          1'(event_case >> 1), prefetch_active, l1_load_complete,
          (event_case & 1) ? completion_eligible : 1'b0);
      completion_candidates[event_case] = {1'b0, group_ready_cases[event_case]};
    end
    completion_next = {
        (state_nxt == S_SEND || state_nxt == S_LOAD) && group_ready_reference && !in_l1_output_after,
        group_ready_reference};
    // 完成事件未知时保留条件语句对未知值的处理规则。
    case ({retirement_l1, tl_tile_done})
      2'b00, 2'b01, 2'b10, 2'b11:
          completion_next = {stream_ready_o_valid && completion_qualified[0], completion_qualified[0]};
      default: ;
    endcase
  end
  ia_completion_select u_completion_candidates (
      .i_events({retirement_l1, tl_tile_done}), .i_ready(completion_candidates),
      .o_ready(completion_qualified)
  );
  // 控制状态和输出活动并行形成发送许可，已选定的分组就绪条件在寄存器前合并。
  assign stream_ready_i_eligible = data_stream_eligible;
  assign stream_ready_i_clear_output = state == S_IDLE || state == S_INIT;
  assign stream_ready_i_output_active = in_l1_output;
  assign stream_ready_i_send_trigger = send_ia_trigger;
  assign stream_ready_i_current_valid = ia_data_valid;
  assign stream_ready_i_output_done = cache_l1_done;
  ia_data_ready_select u_stream_ready (
      .i_eligible(stream_ready_i_eligible), .i_clear_output(stream_ready_i_clear_output),
      .i_output_active(stream_ready_i_output_active), .i_send_trigger(stream_ready_i_send_trigger),
      .i_current_valid(stream_ready_i_current_valid), .i_output_done(stream_ready_i_output_done),
      .o_data_valid(stream_ready_o_valid)
  );
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      send_group_ready_r <= 1'b0;
    end else begin
      case (rst_n)
        1'b1: send_group_ready_r <= completion_next[0];
        default: begin
          if (state == S_INIT) begin
            send_group_ready_r <= 1'b0;
          end else if (retirement_l1) begin
            send_group_ready_r <= prefetch_active &&
                                  (l1_load_complete || l1_load_complete_event);
          end else if (!prefetch_active && (l1_load_complete || l1_load_complete_event)) begin
            send_group_ready_r <= 1'b1;
          end
        end
      endcase
    end
  end

  // =====================================================================
  // Prefetch 控制逻辑
  // =====================================================================
  // 是否为最后一个 L1 组（无后续组可预取）
  assign is_final_l1_group = is_last_l2_group &&
                             is_last_w_group &&
                             is_last_l1_group;

  // 下一 L1 组的列/L2 索引
  always_comb begin
    if (!is_last_l1_group) begin
      next_l1_idx = l1_idx_next;
      next_w_group_idx = w_group_idx;
    end else if (!is_last_w_group) begin
      next_l1_idx = '0;
      next_w_group_idx = w_group_idx + count_t'(1);
    end else begin
      next_l1_idx = '0;
      next_w_group_idx = '0;
    end
  end

  assign next_group_advances_l2 = is_last_l1_group && is_last_w_group;
  assign next_group_is_last_l2 = is_last_l2_group ? 1'b1 :
                                 (next_group_advances_l2 ?
                                  l2_next_equal_o_equal :
                                  1'b0);
  assign next_r_cur = next_group_is_last_l2 ? count_t'(ia_reuse_num_act) : count_t'(cfg_ia_reuse_num);

  // L1 组退休条件
  assign retirement_l1 = (state == S_SEND || state == S_LOAD) && cache_tile_done &&
                         ia_iter_last && w_iter_last;
  assign retirement_l1_guard = cache_tile_done &&
                               ia_iter_last_narrow &&
                               w_iter_last_narrow;

  // 缓冲区空余容量足以同时容纳当前组和下一组时，可从第一轮 W 复用起预取。
  // 合法配置要求 cfg_ia_reuse_num <= SLOT_BLOCKS/2；该条件只需在 init 锁存一次。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)
      can_overlap_prefetch <= 1'b0;
    else if (state == S_IDLE && init_start)
      can_overlap_prefetch <= (cfg_ia_reuse_num <= (REG_WIDTH'(slot_mask) + REG_WIDTH'(1)) / 2);
  end

  // 可以进入预取的条件：
  //   - can_overlap_prefetch 成立 → 立即预取（第一轮 W 复用起）
  //   - 否则回退到最后一轮 W 复用时再预取
  assign can_prefetch = (state == S_SEND) && !is_final_l1_group &&
                        (can_overlap_prefetch || w_iter_last);

  // 预取进入脉冲。只避开 L1 退休拍，保留同组 tile 完成拍的重叠预取机会。
  assign prefetch_entering = can_prefetch && !prefetch_active && !retirement_l1_guard;

  // prefetch_active 寄存器
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)
      prefetch_active <= 1'b0;
    else if (state == S_IDLE || state == S_INIT)
      prefetch_active <= 1'b0;
    else if (prefetch_entering)
      prefetch_active <= 1'b1;
    else if (retirement_l1)
      prefetch_active <= 1'b0;
  end

  // 预取进入时保存 wr_slot_ptr 作为下一组的读基地址
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)
      pf_rd_slot_base <= '0;
    else if (prefetch_entering)
      pf_rd_slot_base <= wr_slot_ptr;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)
      pf_r_target <= LOAD_CNT_W'(1);
    else if (state == S_IDLE || state == S_INIT)
      pf_r_target <= LOAD_CNT_W'(1);
    else if (prefetch_entering)
      pf_r_target <= LOAD_CNT_W'(next_r_cur);
  end

  // =====================================================================
  // 主 FSM 次态逻辑
  // =====================================================================
  logic last_send;  // 最后一个 tile 发送完成
  assign last_send = is_final_l1_group &&
                     w_iter_last &&
                     ia_iter_last;

  // 初始化周期清除分组就绪标志，数据有效只需判断加载与发送状态。
  // 完成判断直接形成发送资格，保持现有状态寄存器及接收边沿。
  always_comb begin
    data_stream_eligible = state_nxt == S_SEND || state_nxt == S_LOAD;
    case (^{state, load_ia_granted, cache_tile_done, last_send})
      1'b0, 1'b1: data_stream_eligible = (state == S_LOAD) ||
          (state == S_SEND && !(cache_tile_done && last_send));
      default: begin end
    endcase
  end

  // 状态与发送资格共同接收，所有资格条件使用同一边沿的更新值。
  always_ff @(posedge clk or negedge rst_n) begin : state_accept
    logic send_group_ready_nxt, in_l1_output_nxt;
    if (!rst_n) begin
      state <= S_IDLE;
      ia_data_valid <= 1'b0;
    end else begin
      state <= state_nxt;
      case (rst_n)
        1'b1: ia_data_valid <= completion_next[1];
        default: begin
          // 复位转换为未知值时，资格仍在该异步事件边沿按原有条件顺序采样。
          send_group_ready_nxt = send_group_ready_r;
          if (state == S_INIT) begin
            send_group_ready_nxt = 1'b0;
          end else if (retirement_l1) begin
            send_group_ready_nxt = prefetch_active &&
                                   (l1_load_complete || l1_load_complete_event);
          end else if (!prefetch_active && (l1_load_complete || l1_load_complete_event)) begin
            send_group_ready_nxt = 1'b1;
          end
          in_l1_output_nxt = in_l1_output;
          if (state == S_IDLE || state == S_INIT) begin
            in_l1_output_nxt = 1'b0;
          end else if (send_ia_trigger && ia_data_valid) begin
            in_l1_output_nxt = 1'b1;
          end else if (cache_l1_done) begin
            in_l1_output_nxt = 1'b0;
          end
          ia_data_valid <= (state_nxt == S_SEND || state_nxt == S_LOAD) &&
                            send_group_ready_nxt && !in_l1_output_nxt;
        end
      endcase
    end
  end

  always_comb begin
    state_nxt = state;
    case (state)
      S_IDLE: if (init_start) state_nxt = S_INIT;
      S_INIT: if (load_ia_granted) state_nxt = S_LOAD;

      S_LOAD: begin
        // 所有 tile 加载完且所有 tile 发送完 → 检查是否全部完成
        // （但在 overlap 模式下，发送和加载并行，所以需要在 S_SEND 中处理完成）
        // 当 L1 组加载完成且没有更多的发送：转到 S_SEND（纯发送模式）
        if (l1_load_complete)
          state_nxt = S_SEND;
      end

      S_SEND: begin
        if (cache_tile_done) begin
          if (last_send)
            state_nxt = S_DONE;
          // L1 组退休
          else if (ia_iter_last && w_iter_last) begin
            // 预取已完成全部下一组 tile → 跳过 S_LOAD 直接发送
            if (prefetch_active && l1_load_complete)
              state_nxt = S_SEND;
            else
              state_nxt = S_LOAD;
          end
          // 否则继续发送（同 L1 组内，cache_mgr 自主处理）
        end
      end

      S_DONE: state_nxt = S_IDLE;

      default: state_nxt = S_IDLE;
    endcase
  end

  assign all_done = (state == S_DONE);
  logic bias_switch_by_col;
  logic bias_switch_by_row;
  logic bias_switch_comb;
  logic bias_last_loop_comb;
  logic bias_switch_within_w_group;
  logic bias_switch_next_w_group;
  assign bias_switch_within_w_group =
      (cfg_bias_at_end ? is_last_l1_group : (l1_idx == '0)) && !w_iter_last;
  assign bias_switch_next_w_group   = cache_l1_calc_done && w_iter_last;
  assign bias_switch_by_col = cache_l1_done &&
                              ia_iter_last &&
                              (output_col_tile_num > REG_WIDTH'(1)) &&
                              (bias_switch_within_w_group || bias_switch_next_w_group) &&
                              !last_send;
  assign bias_switch_by_row = cache_l1_done && cache_l1_calc_done &&
                              w_iter_last &&
                              is_last_w_group &&
                              ia_iter_last &&
                              !is_last_l2_group;

  assign bias_sleep  = (state == S_IDLE) ? 1'b1 : ~cache_l1_is_init;
  assign bias_load_sleep = cfg_bias_at_end ?
      ((state == S_IDLE) || !cache_l1_calc_done) : bias_sleep;
  assign bias_switch_comb = cfg_bias_by_row_mode ? bias_switch_by_row : bias_switch_by_col;
  assign bias_last_loop_comb = (state != S_IDLE) && is_last_l2_group;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bias_switch    <= 1'b0;
      bias_last_loop <= 1'b0;
    end else begin
      bias_switch    <= bias_switch_comb;
      bias_last_loop <= bias_last_loop_comb;
    end
  end

  // =====================================================================
  // tile_loader 启动命令
  // =====================================================================
  // 仅在 req/granted 握手成功时，允许启动 tile_loader
  logic tl_start_r;
  logic can_issue_load;
  logic load_issue;
  logic [REG_WIDTH-1:0] tl_base_addr_r;
  logic [REG_WIDTH-1:0] tl_row_stride_r;
  logic [REG_WIDTH-1:0] tl_rows_to_read_r;
  logic [REG_WIDTH-1:0] tl_valid_cols_r;
  logic [7:0]           tl_burst_len_m1_r;
  logic [SLOT_W-1:0]    tl_slot_id_r;
  logic                 tl_use_16bits_r;
  logic signed [REG_WIDTH-1:0] tl_lhs_zp_r;
  assign can_issue_load = can_start_load && load_ia_req && load_ia_granted;
  assign load_issue = can_issue_load && !tl_start_r;
  assign request_valid = can_start_load && load_ia_req && !tl_start_r;
  assign request_base_addr = computed_tile_base;
  assign request_p0 = load_cursor_p0;
  assign request_q0 = REG_WIDTH'(prefetch_active ? next_l1_idx : tile_col_idx) << LOG2_SIZE;
  // 同组下一块的位置可在当前输入块装载期间提前准备。
  assign coord_next_in_group = 32'(load_ia_cursor) + 32'd1 < 32'(load_r_target);
  assign coord_next_group_valid = !is_final_l1_group && !prefetch_active;
  assign coord_context_change = prefetch_entering || retirement_l1;

  // 请求列总是按分块宽度移位；三个来源先比较高位，再选择完整比较结果。
  if (p_parallel_request_match) begin : g_request_q0_match
    localparam int unsigned p_coordinate_width = REG_WIDTH - LOG2_SIZE;
    (* keep = 1 *) logic current_equal, following_equal, first_equal;
    add_equal #(.p_width(p_coordinate_width), .p_preserve_bits(1'b1), .p_keep_groups(1'b1)) u_current_equal (
        .i_a(p_coordinate_width'(tile_col_idx)), .i_b(request_q0_base),
        .i_target(request_q0_target), .i_carry_in(1'b0), .o_equal(current_equal)
    );
    add_equal #(.p_width(p_coordinate_width), .p_preserve_bits(1'b1), .p_keep_groups(1'b1)) u_following_equal (
        .i_a(p_coordinate_width'(l1_idx_next)), .i_b(request_q0_base),
        .i_target(request_q0_target), .i_carry_in(1'b0), .o_equal(following_equal)
    );
    assign first_equal = request_q0_base == request_q0_target;
    assign request_q0_matches = prefetch_active ?
        (is_last_l1_group ? first_equal : following_equal) : current_equal;
  end else begin : g_unused_request_match
    assign request_q0_matches = 1'b0;
  end

  assign request_group = REG_WIDTH'(prefetch_active ? next_w_group_idx : w_group_idx);
  // 两种候选行数先并行比较，尾行选择只合并一位结果。
  if (p_saved_load_boundary) begin : g_parallel_rows_match
    localparam int p_row_groups = (ROW_CNT_W + 2) / 3;
    (* keep = 1 *) logic normal_equal, tail_equal;
    (* keep = 1 *) logic [p_row_groups-1:0] tail_group_equal;
    logic [ROW_CNT_W-1:0] tail_rows;
    assign tail_rows = ROW_CNT_W'(rsp_rows_last_tile);
    assign normal_equal = request_rows_target == ROW_CNT_W'(REG_WIDTH'(SIZE));
    for (genvar group_index = 0; group_index < p_row_groups; group_index++) begin : g_group
      localparam int p_first = group_index * 3;
      localparam int p_width = ROW_CNT_W - p_first < 3 ? ROW_CNT_W - p_first : 3;
      assign tail_group_equal[group_index] =
          request_rows_target[p_first +: p_width] == tail_rows[p_first +: p_width];
    end
    assign tail_equal = &tail_group_equal;
    assign request_rows_matches = load_is_last_row_tile ? tail_equal : normal_equal;
  end else begin : g_current_rows_match
    assign request_rows_matches = request_rows_target == load_rows_cur[ROW_CNT_W-1:0];
  end

  assign request_rows = load_rows_cur;
  assign request_cols = load_cols_cur;
  assign request_burst_len_m1 = load_burst_len_m1;
  assign request_slot = wr_slot_ptr;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tl_start_r        <= 1'b0;
      tl_base_addr_r    <= '0;
      tl_p0            <= '0;
      tl_q0            <= '0;
      tl_group         <= '0;
      tl_row_stride_r   <= '0;
      tl_rows_to_read_r <= '0;
      tl_valid_cols_r   <= '0;
      tl_burst_len_m1_r <= '0;
      tl_slot_id_r      <= '0;
      tl_use_16bits_r   <= 1'b0;
      tl_lhs_zp_r       <= '0;
    end else begin
      tl_start_r <= load_issue;
      tl_base_addr_r    <= computed_tile_base;
      tl_p0            <= load_cursor_p0;
      tl_q0            <= REG_WIDTH'(prefetch_active ? next_l1_idx : tile_col_idx) << LOG2_SIZE;
      tl_group         <= REG_WIDTH'(prefetch_active ? next_w_group_idx : w_group_idx);
      tl_row_stride_r   <= cfg_tile_packed ?
          (REG_WIDTH'(SIZE) << (cfg_use_16bits ? 1 : 0)) : cfg_lhs_row_stride_b;
      tl_rows_to_read_r <= load_rows_cur;
      tl_valid_cols_r   <= load_cols_cur;
      tl_burst_len_m1_r <= load_burst_len_m1;
      tl_slot_id_r      <= wr_slot_ptr;
      tl_use_16bits_r   <= cfg_use_16bits;
      tl_lhs_zp_r       <= cfg_lhs_zp;
    end
  end

  assign tl_start       = tl_start_r;
  assign tl_base_addr    = tl_base_addr_r;
  assign tl_row_stride   = tl_row_stride_r;
  assign tl_rows_to_read = tl_rows_to_read_r;
  assign tl_valid_cols   = tl_valid_cols_r;
  assign tl_burst_len_m1 = tl_burst_len_m1_r;
  assign tl_slot_id      = tl_slot_id_r;
  assign tl_use_16bits   = tl_use_16bits_r;
  assign tl_lhs_zp       = tl_lhs_zp_r;

  // =====================================================================
  // load_ia_cursor 与 load_tiles_done 管理
  // =====================================================================
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      load_ia_cursor      <= '0;
      load_tiles_done     <= '0;
      load_cursor_row_base <= '0;
      load_cursor_p0       <= '0;
      load_l2_is_last     <= 1'b1;
    end else begin
      // L1 组切换时重置（仅在非预取模式下；预取模式下计数器已切换到下一组）
      if (retirement_l1 && !prefetch_active) begin
        load_ia_cursor      <= '0;
        load_tiles_done     <= '0;
        load_cursor_row_base <= next_l2_row_base;
        load_cursor_p0       <= next_group_p0;
        load_l2_is_last     <= next_group_is_last_l2;
      end else if (state == S_INIT) begin
        load_ia_cursor      <= '0;
        load_tiles_done     <= '0;
        load_cursor_row_base <= cfg_lhs_base;
        load_cursor_p0       <= '0;
        load_l2_is_last     <= is_last_l2_group;
      end else if (prefetch_entering) begin
        // 进入预取模式：重置计数器，开始为下一组加载
        load_ia_cursor      <= '0;
        load_tiles_done     <= '0;
        load_cursor_row_base <= next_l2_row_base;
        load_cursor_p0       <= next_group_p0;
        load_l2_is_last     <= next_group_is_last_l2;
      end else if ((state == S_LOAD || state == S_SEND) && tl_tile_done) begin
        load_tiles_done     <= load_tiles_done + 1;
        load_ia_cursor      <= load_ia_cursor + 1;
        load_cursor_row_base <= load_row_base_advanced;
        load_cursor_p0       <= load_cursor_p0_advance;
      end
    end
  end

  // =====================================================================
  // slot 指针管理
  // =====================================================================
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_slot_ptr  <= '0;
      rd_slot_base <= '0;
    end else if (state == S_INIT) begin
      wr_slot_ptr  <= '0;
      rd_slot_base <= '0;
    end else begin
      // 写指针：每完成一个 tile 加载递增
      if (tl_tile_done)
        wr_slot_ptr <= (wr_slot_ptr + SLOT_W'(1)) & slot_mask;

      // 读基地址：L1 组退休时更新
      if (retirement_l1)
        rd_slot_base <= prefetch_active ? pf_rd_slot_base : wr_slot_ptr;
    end
  end

  always_ff @(posedge clk) begin
    if (tl_tile_done) begin
      slot_rows_reg[wr_slot_ptr] <= ROW_CNT_W'(tl_rows_to_read_r);
    end
  end

  // =====================================================================
  // Cache Block 状态表管理
  // =====================================================================
  for (genvar slot_index = 0; slot_index < SLOT_BLOCKS; slot_index++) begin : g_slot_state
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        blk_valid[slot_index] <= 1'b0;
        blk_busy[slot_index] <= 1'b0;
      end else if (state == S_INIT) begin
        blk_valid[slot_index] <= 1'b0;
        blk_busy[slot_index] <= 1'b0;
      end else begin
        if (tl_tile_done && tl_slot_id == SLOT_W'(slot_index))
          blk_valid[slot_index] <= 1'b1;
        if (cache_tile_done && w_iter_last && current_rd_slot == SLOT_W'(slot_index))
          blk_valid[slot_index] <= 1'b0;
        if (cache_l1_start && cache_l1_slot_start == SLOT_W'(slot_index))
          blk_busy[slot_index] <= 1'b1;
        if (cache_tile_done && current_rd_slot == SLOT_W'(slot_index))
          blk_busy[slot_index] <= 1'b0;
        if (cache_tile_done && !ia_iter_last && next_rd_slot == SLOT_W'(slot_index))
          blk_busy[slot_index] <= 1'b1;
      end
    end
  end

  // =====================================================================
  // 循环计数器管理
  // =====================================================================
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l2_idx <= '0;
      l1_idx <= '0;
      is_first_tile <= 1'b1;
      l1_idx_next <= count_t'(1);
      w_group_idx <= '0;
      w_cnt  <= '0;
      ia_idx <= '0;
    end else if (state == S_INIT) begin
      l2_idx <= '0;
      l1_idx <= '0;
      is_first_tile <= 1'b1;
      l1_idx_next <= count_t'(1);
      w_group_idx <= '0;
      w_cnt  <= '0;
      ia_idx <= '0;
    end else if ((state == S_SEND || state == S_LOAD) && cache_tile_done) begin
      // 最内层 ia_idx 递增
      if (!ia_iter_last) begin
        ia_idx <= ia_idx + 1;
      end else begin
        ia_idx <= '0;
        if (!w_iter_last) begin
          w_cnt <= w_cnt + 1;
        end else begin
          w_cnt <= '0;
          if (!is_last_l1_group) begin
            l1_idx <= l1_index_advance;
            is_first_tile <= &l1_idx;
            l1_idx_next <= l1_next_index_advance;
          end else begin
            l1_idx <= '0;
            is_first_tile <= 1'b1;
            l1_idx_next <= count_t'(1);
            if (!is_last_w_group) begin
              w_group_idx <= w_group_idx + 1;
            end else begin
              w_group_idx <= '0;
              if (!is_last_l2_group)
                l2_idx <= l2_idx + 1;
            end
          end
        end
      end
    end
  end

  // =====================================================================
  // cache_l1 信号生成
  // =====================================================================
  assign cache_l1_slot_start = rd_slot_base;
  assign cache_l1_slot_end   = (SLOT_BLOCKS <= 1) ? '0 : ((rd_slot_base + SLOT_W'(r_cur - 1)) & slot_mask);  // 自然回绕
  assign cache_l1_is_init    = is_first_tile;
  assign cache_l1_calc_done  = is_last_l1_group;

  // 一个完整 L1 组对应一个部分和帧，末组按实际尾部行数计算。
  if (p_precomputed_frame_rows) begin : g_ps_frame_rows_saved
    // 配置接收时已保存尾组行数；运行期间只选择本组对应的已保存结果。
    assign ps_frame_rows = is_last_l2_group ? cfg_frame_rows_last :
        (32'(count_t'(cfg_ia_reuse_num)) << LOG2_SIZE);
  end else if ((SIZE > 1) && ((SIZE & (SIZE-1)) == 0) && (LOG2_SIZE < 32)) begin : g_ps_frame_rows
    localparam int p_tile_count_width = 32-LOG2_SIZE;
    logic [p_tile_count_width-1:0] tiles_before_tail;
    logic [p_tile_count_width-1:0] tail_high;
    logic [p_tile_count_width-1:0] total_high;
    logic [31:0] tail_rows;
    logic [31:0] last_group_rows;
    logic unused_tile_borrow;
    logic unused_row_carry;

    // 完整分块的低位为零，尾部低位可直接连接，避免先减再加传播进位。
    assign {unused_tile_borrow, tiles_before_tail} =
        {1'b0, p_tile_count_width'(r_cur)} - (p_tile_count_width+1)'(1);
    assign tail_rows = 32'(rsp_rows_last_tile);
    assign tail_high = tail_rows[31:LOG2_SIZE];
    assign {unused_row_carry, total_high} = {1'b0, tiles_before_tail} + {1'b0, tail_high};
    assign last_group_rows = {total_high, tail_rows[LOG2_SIZE-1:0]};
    assign ps_frame_rows = is_last_l2_group ? last_group_rows : (32'(r_cur) << LOG2_SIZE);
  end else begin : g_ps_frame_rows_general
    assign ps_frame_rows = (32'(r_cur) << LOG2_SIZE) -
        (is_last_l2_group ? (32'(SIZE) - 32'(rsp_rows_last_tile)) : 32'd0);
  end
  assign ps_frame_id = 32'(w_cnt);
  assign ps_frame_init = is_first_tile;
  assign ps_frame_final = is_last_l1_group;

  // 三个异步读端口直接选择存储条目，写端口只在分块完成时更新。
  if (p_indexed_slot_rows) begin : g_indexed_rows
    for (genvar port_index = 0; port_index < 3; port_index++) begin : g_read
      assign cache_row_value[port_index] = slot_rows_reg[cache_row_index[port_index]];
    end
    assign cache_slot_rows = '{default:'0};
  end else begin : g_parallel_rows
    assign cache_row_value = '{default:'0};
    for (genvar slot_index = 0; slot_index < SLOT_BLOCKS; slot_index++) begin : g_slot
      assign cache_slot_rows[slot_index] = slot_rows_reg[slot_index];
    end
  end

  // =====================================================================
  // IA 发送资格
  // =====================================================================
  // 规则：L1 组的所有 R 个 slot 都已就绪 且 当前不在 L1 连续输出中。
  // 这样每个 reduction 阶段的同一组 IA 分块形态一致：要么整组连续输出，
  // 不会第一轮因只缓存到首块而 split、后一轮又变成 tall stream。


  // in_l1_output: send_ia_trigger 接受后置位，cache_l1_done 后清零
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)
      in_l1_output <= 1'b0;
    else if (state == S_IDLE || state == S_INIT)
      in_l1_output <= 1'b0;
    else if (send_ia_trigger && ia_data_valid)
      in_l1_output <= 1'b1;
    else if (cache_l1_done)
      in_l1_output <= 1'b0;
  end

  // cache_l1_start: 仅在外部 trigger 触发时发出（L1 组整体启动脉冲）
  // The cache emits complete rows for all r_cur tiles in this group.
  assign cache_l1_start = send_ia_trigger && ia_data_valid;

  // =====================================================================
  // ia_sending_done — 每个 L1 组全部输出完成时拉高一拍
  // =====================================================================
  assign ia_sending_done = cache_l1_done;

  // ia_l1_switch：当前 L1 组最后一次输出后的切换边界脉冲
  // 仅在后续还会输出新的 L1 组时拉高，避免把最终收尾组误当成切换点。
  logic has_next_l1_group;
  assign has_next_l1_group = !last_send;
  assign ia_l1_switch      = cache_l1_done && has_next_l1_group;

  // =====================================================================
  // load_ia_req 生成 — 懒加载策略
  // =====================================================================
  // 规则：load_ia_req 是电平握手，存在待加载工作时持续拉高。
  // 只有 req 与 granted 同时有效时，才允许触发 tile_loader。

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      load_ia_req <= 1'b0;
    end else begin
      if (state == S_IDLE)
        load_ia_req <= 1'b0;
      else if (load_need_active)
        load_ia_req <= 1'b1;
      else
        load_ia_req <= 1'b0;
    end
  end

endmodule
