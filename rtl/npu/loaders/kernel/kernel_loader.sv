// -----------------------------------------------------------------------------
// 模块文件: kernel_loader.sv
// 功能说明: 权重（Kernel）加载器顶层（集成控制、双缓冲与 ZO 扰动注入）
// -----------------------------------------------------------------------------

`default_nettype none
// 调度矩阵分块的 DMA 读取与后台预取，按阵列顺序发送已装载数据。
module kernel_loader #(
        parameter int unsigned DATA_WIDTH   = 8,
        parameter int unsigned SIZE         = 4,
        parameter int unsigned BUS_WIDTH    = 32,
        parameter int unsigned DMA_LANES    = BUS_WIDTH / 8,
        parameter int unsigned REG_WIDTH    = 32,
        parameter int unsigned COUNT_WIDTH     = REG_WIDTH,
        parameter int unsigned CACHE_BLOCKS    = 1,
        parameter int unsigned W_REUSE_NUM_MAX = 16
    ) (
    input wire                        clk, // 权重装载、预取和发送控制的工作时钟。
    input wire                        rst_n, // 低有效异步复位。
    input wire                        init_cfg, // 接收新任务配置并初始化当前装载请求。
    input wire                        cfg_command_mode, // 启用按命令确认需求和后台预取的管理方式。
    input wire                        cache_flush, // 清空缓存槽位并撤销当前预取和传输上下文。
    input wire                        prefetch_valid, // 待检查的预取分块描述符有效。
    input wire [REG_WIDTH-1:0]        prefetch_base_addr, // 预取分块的外部存储起始字节地址。
    input wire [REG_WIDTH-1:0]        prefetch_p0, // 预取分块的列位置或图像输出位置起点。
    input wire [REG_WIDTH-1:0]        prefetch_q0, // 预取分块的归约位置起点。
    input wire [REG_WIDTH-1:0]        prefetch_rows, // 预取 DMA 需要读取的行数。
    input wire [REG_WIDTH-1:0]        prefetch_valid_cols, // 预取 DMA 每行的有效归约元素数。
    output wire                        prefetch_idle, // 后台处理空闲且本周期没有接受装载授予。
    // 输入驻留卷积通过同一矩阵装载器读取图像展开得到的输入分块。
    input wire                        cfg_im2col, // 当前矩阵装载通过图像展开前端产生输入数据。
    input wire                        cfg_tile_packed, // 外部矩阵按完整分块连续存放。
    input wire [REG_WIDTH-1:0]        cfg_p0_base, // 图像展开输出位置的全局起点。
    input wire [REG_WIDTH-1:0]        cfg_q0_base, // 图像展开归约位置的全局起点。
    output wire                        load_weight_req, // 请求取得权重或图像展开数据的装载资源。
    input wire                        load_weight_granted, // 当前装载请求取得资源授予。
    input wire                        send_weight_trigger, // 请求将已准备分块发送到计算阵列。
    input wire [REG_WIDTH-1:0]        k, // 流式维度长度，WS 对应输出行数，IS 对应输出列数。
    input wire [REG_WIDTH-1:0]        n, // 当前装载矩阵的归约维度长度。
    input wire [REG_WIDTH-1:0]        m, // 驻留维度长度，WS 对应输出列数，IS 对应输出行数。
    input wire [REG_WIDTH-1:0]        rhs_base, // 当前装载矩阵的外部存储首地址。
    input wire [REG_WIDTH-1:0]        rhs_row_stride_b, // 相邻 DMA 行起点之间的字节跨度。
    input wire signed [REG_WIDTH-1:0] rhs_zp, // 装载数据需要扣除的有符号量化零点。
    input wire                        use_16bits, // DMA 按十六位元素读取矩阵。
    input wire [REG_WIDTH-1:0]        ia_reuse_num, // 一个流式操作数复用组包含的分块数。
    input wire [REG_WIDTH-1:0]        w_reuse_num, // 一个驻留操作数复用组包含的分块数。
    input wire [REG_WIDTH-1:0] row_groups, // 流式维度的分块组数，WS 对应输出行，IS 对应输出列。
    input wire [REG_WIDTH-1:0] col_groups, // 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。
    input wire [REG_WIDTH-1:0] col_tail_tiles, // 最后一个驻留维度分组的有效分块数。
        output wire                        ext_dma_start, // 启动已取得授予的外部读取传输。
    output wire                        ext_dma_im2col, // 当前 DMA 请求采用图像展开读取。
    output wire [REG_WIDTH-1:0]        ext_dma_p0, // 当前 DMA 分块的列位置或图像输出位置起点。
    output wire [REG_WIDTH-1:0]        ext_dma_q0, // 当前 DMA 分块的归约位置起点。
    output wire [REG_WIDTH-1:0]        ext_dma_group, // 当前 DMA 分块所属的流式维度复用组编号。
        output wire [REG_WIDTH-1:0]        ext_dma_base_addr, // 当前 DMA 读取的起始字节地址。
        output wire [REG_WIDTH-1:0]        ext_dma_row_stride, // 当前 DMA 相邻行起点之间的字节跨度。
        output wire [REG_WIDTH-1:0]        ext_dma_rows_to_read, // 当前 DMA 需要读取的行数。
        output wire [7:0]                  ext_dma_burst_len_m1, // 当前 DMA 每行传输的总线拍数减一。
        output wire                        ext_dma_slot_id, // 当前 DMA 返回数据应写入的逻辑槽号。
        output wire                        ext_dma_use_16bits, // 当前 DMA 读取十六位元素。
        output wire signed [REG_WIDTH-1:0] ext_dma_lhs_zp, // 当前 DMA 数据需要扣除的有符号零点。
        input wire                        ext_dma_busy, // 外部 DMA 仍在执行传输。
        input wire                        ext_dma_done, // 外部 DMA 当前读取传输完成。
        input wire                        ext_dma_wr_slot, // DMA 返回数据对应的逻辑槽号。
        input wire [$clog2(SIZE)-1:0]     ext_dma_wr_row, // DMA 返回数据的分块内行索引。
        input wire [$clog2(SIZE)-1:0]     ext_dma_wr_col_base, // DMA 返回数据在当前行内的起始元素索引。
        input wire signed [DATA_WIDTH-1:0] ext_dma_wr_data [DMA_LANES], // DMA 返回各通道的有符号矩阵元素。
        input wire                        ext_dma_wr_valid[DMA_LANES], // DMA 返回各通道的数据有效标志。
        output wire                        weight_sending_done, // 当前分块向计算阵列发送完成。
        output wire                        load_weight_done, // 当前需求分块通过 DMA 返回或缓存命中完成装载。
        output wire                        store_weight_req, // 当前权重向量需要写入计算阵列。
    output wire signed [DATA_WIDTH-1:0] weight_out [SIZE], // 按计算阵列输入顺序排列的权重向量。
    output wire                        weight_data_valid, // 队首需求分块已准备好，可接受发送触发。
    // 后台状态独立于当前授予，供顶层在末级合并同周期中止。
    output wire                        o_prefetch_quiescent, // 后台预取、传输及返回槽位均已空闲。
    // 供任务接收在后台空闲条件下判断当前需求请求。
    output wire                        o_admission_request, // 用于任务接收判断的当前需求装载请求。
    // LCV-QZO / ORCA-QZO Phase 0 权重在线 ±1 扰动接口（支持 64 维 Walsh-Hadamard 正交基）。
    input wire                   i_zo_perturb_en,
    input wire                   i_zo_seed_load,
    input wire                   i_zo_rwh_en,
    input wire [3:0]             i_zo_num_classes,
    input wire [5:0]             i_zo_h_idx,
    input wire                   i_zo_coord_en = 1'b0,
    input wire                   i_zo_mu_sel = 1'b0,
    input wire [SIZE-1:0]        i_zo_lfsr_z,
    output wire                        o_zo_lfsr_step
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic load_weight_req_int;
    assign load_weight_req = load_weight_req_int;
    logic weight_sending_done_int;
    assign weight_sending_done = weight_sending_done_int;
    logic store_weight_req_int;
    assign store_weight_req = store_weight_req_int;
    logic signed [DATA_WIDTH-1:0] weight_out_int [SIZE];
    assign weight_out = weight_out_int;


  typedef enum logic [1:0] {TOP_IDLE, TOP_INIT, TOP_RUN} top_state_t;

  top_state_t top_state;

  logic [REG_WIDTH-1:0] cfg_k, cfg_n, cfg_m;
  logic [REG_WIDTH-1:0] cfg_rhs_base, cfg_rhs_row_stride_b;
  logic signed [REG_WIDTH-1:0] cfg_rhs_zp;
  logic cfg_use_16bits;
  logic im2col_q;
  logic tile_packed_q;
  logic [REG_WIDTH-1:0] p0_base_q, q0_base_q;
  logic [REG_WIDTH-1:0] cfg_ia_reuse_num, cfg_w_reuse_num;

  logic cfg_valid;
  logic ctrl_all_done;

  logic                        dma_start;
  logic                        ctrl_load_req, ctrl_load_granted;
  logic ctrl_o_request_pending;
  logic ctrl_i_request_accept;
  logic managed_demand_available, unmanaged_demand_available;
  logic prefetch_available;
  // 需求接收独立完成，控制器状态更新只使用该接收结果。
  logic managed_demand_granted;
  logic                        ctrl_i_request_open;
  logic [REG_WIDTH-1:0]        dma_p0, dma_q0, dma_group;
  logic [REG_WIDTH-1:0]        dma_tile_base_addr;
  logic ctrl_o_descriptor_update;
  logic [REG_WIDTH-1:0]        dma_rows_to_read;
  logic [REG_WIDTH-1:0]        dma_row_stride_b;
  logic [REG_WIDTH-1:0]        dma_valid_cols;
  logic signed [REG_WIDTH-1:0] dma_rhs_zp;
  logic                        buf_load_start;
  logic                        buf_send_start;
  logic                        buf_load_ready;
  logic                        buf_load_slot;
  logic                        buf_load_commit, buf_load_commit_slot, buf_discard_ready, buf_discard_head;
  logic                        buf_weight_data_valid;
  logic                        buf_weight_sending_done;
  logic                        buf_store_weight_req;
  logic signed [DATA_WIDTH-1:0] buf_weight_out [SIZE];
      logic                        dma_done, raw_dma_done;
  logic                        row_emit_done_q;
      assign load_weight_done = dma_done;

  localparam int p_dimension_width = (SIZE < 1) ? 1 : $clog2(SIZE+1);
  // 任务静态字段（im2col/use16/tile_packed/row_stride/zp）提升至单份任务寄存，
  // rows/cols 收窄为 p_dimension_width（5-bit），大幅压缩 prefetch/active 描述符寄存器。
  typedef struct packed {
    logic [REG_WIDTH-1:0] base_addr, p0, q0;
    logic [COUNT_WIDTH-1:0] group;
    logic [p_dimension_width-1:0] rows, cols;
  } descriptor_t;
  typedef enum logic [1:0] {PF_EMPTY, PF_PENDING, PF_LOADING, PF_CACHED} prefetch_state_t;
  prefetch_state_t prefetch_state;
  descriptor_t ctrl_descriptor, candidate_descriptor, issue_descriptor, port_descriptor;
  logic port_use_active;
  descriptor_t prefetch_descriptor, active_descriptor;
  descriptor_t comparison_descriptor;
  logic command_mode_q, command_waiting, demand_confirmed, prefetch_window_open;
  logic transfer_active, transfer_prefetch, transfer_discard;
  logic managed_mode, prefetch_capture;
  logic comparison_equal;
  logic comparison_match_q, comparison_valid_q, comparison_ready;
  logic comparison_stored_ready;
  logic comparison_from_candidate_q;
  logic prefetch_candidate_valid, prefetch_check_pending;
  localparam int p_cand_fields_w = 3*REG_WIDTH + 2*p_dimension_width;
  logic [p_cand_fields_w-1:0] candidate_fields, candidate_fields_q;
  logic [p_cand_fields_w-1:0] candidate_equal_i_current, candidate_equal_i_saved;
  logic candidate_equal_o_equal;
  logic comparison_metadata_equal;
  // 各项比较独立完成，尾部尺寸的选择结果在最终汇合处参与判断。
  logic comparison_fixed_equal;
  logic comparison_group_equal;
  logic prefetch_static_mismatch_q;
  logic comparison_rows_equal, comparison_columns_equal;
  logic [REG_WIDTH-1:0] metadata_equal_i_current, metadata_equal_i_saved;
  logic column_equal_o_equal;
  logic row_equal_o_equal;
  logic address_equal_o_equal;
  logic demand_issue, prefetch_issue, demand_dma_start, prefetch_dma_start;
  logic cache_data_available, demand_data_available;
  logic managed_request_available, selected_request_available;
  logic managed_prefetch_available;
  logic selected_prefetch;
  logic request_permitted;
  logic managed_grant_ready, unmanaged_grant_ready;
  logic cache_hit_fire, cache_hit_done, discard_fire;
  logic [1:0] response_slots_active;
  logic response_accept;
  logic load_idle_i_request, load_idle_i_granted, load_idle_i_quiescent;
  logic load_idle_o_start, load_idle_o_idle;
  logic admission_o_request;
  logic [1:0][REG_WIDTH-1:0] position_i_a, position_i_b, position_sum;

  assign position_i_a[0] = dma_p0;
  assign position_i_a[1] = dma_q0;
  assign position_i_b[0] = p0_base_q;
  assign position_i_b[1] = q0_base_q;
  localparam int unsigned POS_SHIFT = (SIZE > 1) ? $clog2(SIZE) : 0;
  for (genvar dimension = 0; dimension < 2; dimension++) begin : g_descriptor_position
    if (POS_SHIFT > 0 && POS_SHIFT < REG_WIDTH) begin : g_aligned_add
      // dma_p0 / dma_q0 低 POS_SHIFT 位恒为零，仅加高位以缩减加法器宽度。
      assign position_sum[dimension] = {
          position_i_a[dimension][REG_WIDTH-1:POS_SHIFT] +
              position_i_b[dimension][REG_WIDTH-1:POS_SHIFT],
          position_i_b[dimension][POS_SHIFT-1:0]
      };
    end else begin : g_full_add
      assign position_sum[dimension] = position_i_a[dimension] + position_i_b[dimension];
    end
  end

  always_comb begin
    ctrl_descriptor = '0;
    ctrl_descriptor.base_addr = dma_tile_base_addr;
    ctrl_descriptor.p0 = position_sum[0];
    ctrl_descriptor.q0 = position_sum[1];
    ctrl_descriptor.group = COUNT_WIDTH'(dma_group);
    ctrl_descriptor.rows = p_dimension_width'(dma_rows_to_read);
    ctrl_descriptor.cols = p_dimension_width'(dma_valid_cols);
    candidate_descriptor = ctrl_descriptor;
    candidate_descriptor.base_addr = prefetch_base_addr;
    candidate_descriptor.p0 = prefetch_p0;
    candidate_descriptor.q0 = prefetch_q0;
    candidate_descriptor.group = '0;
    candidate_descriptor.rows = p_dimension_width'(prefetch_rows);
    candidate_descriptor.cols = p_dimension_width'(prefetch_valid_cols);
    issue_descriptor = prefetch_issue ? prefetch_descriptor : ctrl_descriptor;
    // 请求期间先选好待发描述符，授予只控制接收边沿。
    port_descriptor = port_use_active ? active_descriptor : issue_descriptor;
  end

  assign managed_mode = command_mode_q || prefetch_state != PF_EMPTY ||
      (transfer_active && transfer_prefetch);

  // 空闲状态比较新候选，已保存状态比较预取项；两个消费条件使用同一比较器。
  assign comparison_descriptor = (prefetch_state == PF_EMPTY) ?
      candidate_descriptor : prefetch_descriptor;
  // candidate_descriptor.group 恒为 0，prefetch_descriptor 仅从 candidate_descriptor 捕获，
  // 因此 comparison_descriptor.group 恒为 0，直接判零即可消除 32-bit 比较器与冗余分组比较。
  assign metadata_equal_i_current = REG_WIDTH'(ctrl_descriptor.group);
  assign metadata_equal_i_saved   = '0;
  assign comparison_group_equal   = (ctrl_descriptor.group == '0);
  assign comparison_fixed_equal = comparison_group_equal &&
      ((prefetch_state == PF_EMPTY) || !prefetch_static_mismatch_q);
  // 行列尾项独立比较，晚到的尾项选择不经过其他元数据的归并树。
  assign comparison_rows_equal = ctrl_descriptor.rows == comparison_descriptor.rows;
  assign comparison_columns_equal = ctrl_descriptor.cols == comparison_descriptor.cols;
  assign comparison_metadata_equal = comparison_fixed_equal && comparison_rows_equal && comparison_columns_equal;
  assign comparison_equal = comparison_metadata_equal && column_equal_o_equal &&
      row_equal_o_equal && address_equal_o_equal;

  // 比较结果与候选字段同拍保存；PF_EMPTY 捕获候选，非空态直接复用同一寄存器作为 prefetch_descriptor，省去 122 FF。
  assign candidate_fields = {prefetch_base_addr, prefetch_p0, prefetch_q0,
      p_dimension_width'(prefetch_rows), p_dimension_width'(prefetch_valid_cols)};
  always_ff @(posedge clk) begin
    if (prefetch_state == PF_EMPTY) begin
      candidate_fields_q <= candidate_fields;
    end
    comparison_match_q <= comparison_equal;
    comparison_from_candidate_q <= prefetch_state == PF_EMPTY;
  end
  always_comb begin
    prefetch_descriptor = '0;
    {prefetch_descriptor.base_addr, prefetch_descriptor.p0, prefetch_descriptor.q0,
     prefetch_descriptor.rows, prefetch_descriptor.cols} = candidate_fields_q;
    prefetch_descriptor.group = '0;
  end
  // 控制器输出和已保存描述符的改变均使上一周期比较结果失效。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) comparison_valid_q <= 1'b0;
    else comparison_valid_q <= !cache_flush && !init_cfg &&
        top_state != TOP_INIT && !ctrl_o_descriptor_update &&
        !prefetch_capture && !discard_fire && !cache_hit_fire;
  end
  assign comparison_ready = comparison_valid_q &&
      ((prefetch_state == PF_EMPTY) == comparison_from_candidate_q) &&
      (prefetch_state != PF_EMPTY || candidate_equal_o_equal);
  assign comparison_stored_ready = comparison_valid_q && !comparison_from_candidate_q;
  assign candidate_equal_i_current = candidate_fields;
  assign candidate_equal_i_saved = candidate_fields_q;

  kernel_candidate_equal #(.p_width(p_cand_fields_w)) u_candidate_equal (
      .i_current(candidate_equal_i_current), .i_saved(candidate_equal_i_saved),
      .o_equal(candidate_equal_o_equal)
  );

  // 复用已计算的 position_sum[0/1] 直接比较，避免重复 2 组 32-bit 无进位三元树。
  assign column_equal_o_equal = (position_sum[0] == comparison_descriptor.p0);
  assign row_equal_o_equal    = (position_sum[1] == comparison_descriptor.q0);
  assign address_equal_o_equal = (dma_tile_base_addr == comparison_descriptor.base_addr);
  // 控制器提供未发起的需求，槽位与模式资格在加载器接收处独立合并。
  assign ctrl_i_request_open = 1'b1;
  assign ctrl_load_req = ctrl_o_request_pending &&
      (managed_mode ? !demand_confirmed : buf_load_ready);
  assign managed_demand_available = ctrl_o_request_pending && !demand_confirmed;
  assign unmanaged_demand_available = ctrl_o_request_pending && buf_load_ready;
  assign cache_hit_fire = managed_mode && ctrl_load_req && comparison_stored_ready && comparison_match_q &&
      (prefetch_state == PF_CACHED || (prefetch_state == PF_LOADING && buf_load_commit)) &&
      !cache_flush && !init_cfg;
  assign discard_fire = managed_mode && ctrl_load_req && comparison_stored_ready && !comparison_match_q &&
      prefetch_state == PF_CACHED && buf_discard_ready && !transfer_active && !cache_flush;
  assign buf_discard_head = discard_fire;
  assign demand_issue = managed_mode && ctrl_load_req && !transfer_active && !ext_dma_busy &&
      buf_load_ready && (prefetch_state == PF_EMPTY || prefetch_state == PF_PENDING) &&
      !cache_flush && !init_cfg;
  // 预取窗口与需求接收分别检查，需求更新不经过预取选择的归并。
  assign prefetch_available = prefetch_state == PF_PENDING && !command_waiting &&
      !managed_demand_available && !transfer_active && !ext_dma_busy && buf_load_ready;
  assign managed_prefetch_available = prefetch_state == PF_PENDING && !command_waiting &&
      !ctrl_load_req && !transfer_active && !ext_dma_busy && buf_load_ready;
  // 槽位可写状态在末端参与请求资格，需求和预取状态独立准备。
  logic managed_request_eligible;
  assign managed_request_eligible = !transfer_active && !ext_dma_busy &&
      ((managed_demand_available && (prefetch_state == PF_EMPTY || prefetch_state == PF_PENDING)) ||
       (prefetch_state == PF_PENDING && !command_waiting && !managed_demand_available));
  assign managed_request_available = managed_request_eligible && buf_load_ready;
  // 受管传输活动期间不接受新请求，端口描述符可直接由活动状态选择。
  // 普通加载仍检查原请求资格，未知输入使用完整请求表达式。
  assign port_use_active = transfer_active &&
      (managed_mode || cache_flush || !unmanaged_demand_available);
  always_comb begin
    case (managed_mode)
      1'b0: begin
        selected_request_available = unmanaged_demand_available;
      end
      1'b1: begin
        selected_request_available = managed_request_available;
      end
      default: begin
        selected_request_available = managed_mode ?
            ((ctrl_load_req && demand_data_available) || managed_prefetch_available) : ctrl_load_req;
      end
    endcase
  end
  // 待发预取状态已包含管理模式资格，直接输出预取选择与发射信号。
  assign selected_prefetch = prefetch_available;
  assign prefetch_issue    = prefetch_available && !cache_flush && !init_cfg;
  assign request_permitted = !cache_flush && (!managed_mode || !init_cfg);
  always_comb begin
    load_weight_req_int = selected_request_available && request_permitted;
`ifndef SYNTHESIS
    // 未知模式继续使用接口选择的四态语义。
    if ((^managed_mode) === 1'bx) begin
      load_weight_req_int = !cache_flush &&
          (managed_mode ? (demand_issue || prefetch_issue) : ctrl_load_req);
    end
`endif
  end
  // 缓存命中和实际 DMA 授予先合并资格，配置与清除只参与末级接收选择。
  assign cache_data_available = comparison_stored_ready && comparison_match_q &&
      (prefetch_state == PF_CACHED || (prefetch_state == PF_LOADING && buf_load_commit));
  assign demand_data_available = !transfer_active && !ext_dma_busy && buf_load_ready &&
      (prefetch_state == PF_EMPTY || prefetch_state == PF_PENDING);
  assign managed_grant_ready = managed_mode && ctrl_load_req &&
      (cache_data_available || (load_weight_granted && demand_data_available));
  assign unmanaged_grant_ready = load_weight_granted && !managed_mode;
  assign ctrl_load_granted = !cache_flush &&
      (unmanaged_grant_ready || (managed_grant_ready && !init_cfg));
  assign managed_demand_granted = managed_demand_available &&
      (cache_data_available || (load_weight_granted && demand_data_available));
  // 已完成需求资格的接收事件直接驱动控制器，控制器仍保留原有配置和清除优先级。
  always_comb begin
    case (managed_mode)
      1'b0: ctrl_i_request_accept = !cache_flush && unmanaged_demand_available && load_weight_granted;
      1'b1: ctrl_i_request_accept = !cache_flush && !init_cfg && managed_demand_granted;
      default: ctrl_i_request_accept = ctrl_load_req && ctrl_load_granted;
    endcase
  end
  assign dma_start = load_idle_o_start;
  always_comb begin
    prefetch_dma_start = dma_start && selected_prefetch;
    demand_dma_start = dma_start && !selected_prefetch;
`ifndef SYNTHESIS
    // 控制输入含未知位时按逐级接收表达式传播四态结果。
    if ((^{dma_start, managed_mode, cache_flush, init_cfg}) === 1'bx) begin
      prefetch_dma_start = dma_start && managed_mode && prefetch_issue;
      demand_dma_start = dma_start && !prefetch_dma_start;
    end
`endif
  end
  assign buf_load_start = dma_start;
  assign response_accept = response_slots_active[ext_dma_wr_slot] && !cache_flush &&
      (!managed_mode || !transfer_discard);
  assign dma_done = cache_hit_done || (row_emit_done_q && !cache_flush &&
      (!managed_mode || (transfer_active && !transfer_prefetch)));
  assign weight_data_valid = buf_weight_data_valid && !cache_flush &&
      (!managed_mode || (demand_confirmed && !init_cfg));
  assign prefetch_candidate_valid = command_mode_q && (prefetch_window_open || buf_send_start) &&
      prefetch_valid && prefetch_state == PF_EMPTY && !cache_flush && !init_cfg &&
      prefetch_rows != 0 && prefetch_rows <= REG_WIDTH'(SIZE) &&
      prefetch_valid_cols != 0 && prefetch_valid_cols <= REG_WIDTH'(SIZE);
  assign prefetch_capture = prefetch_candidate_valid && comparison_ready && !comparison_match_q;
  // 新候选等待比较时占用预取窗口，调度器只在处理结束后观察空闲。
  // 有效候选已确定为空状态，稳定检查直接合并已保存的比较条件。
  assign prefetch_check_pending = prefetch_candidate_valid &&
      !(comparison_valid_q && comparison_from_candidate_q &&
        candidate_equal_o_equal && comparison_match_q);
  // 请求和后台空闲条件提前并行准备，授予信号只参与最后一级接收与空闲选择。
  assign load_idle_i_request = load_weight_req_int;
  assign load_idle_i_granted = load_weight_granted;
  assign load_idle_i_quiescent = prefetch_state != PF_PENDING && !transfer_active &&
      !prefetch_check_pending && !ext_dma_busy && response_slots_active == 0;
  assign prefetch_idle = load_idle_o_idle;
  assign o_prefetch_quiescent = load_idle_i_quiescent;
  // 后台空闲已排除待发预取和在途传输；仅空状态的控制请求可能占用当前授予。
  // 待发状态由同一空闲条件屏蔽，因此请求选择只需检查预取状态的高位。
  assign admission_o_request = !prefetch_state[1] && !cache_flush && ctrl_load_req &&
    (!command_mode_q || (buf_load_ready && !init_cfg));
  assign o_admission_request = admission_o_request;

  kernel_request_idle u_load_idle (
      .i_request(load_idle_i_request), .i_granted(load_idle_i_granted),
      .i_quiescent(load_idle_i_quiescent),
      .o_start(load_idle_o_start), .o_idle(load_idle_o_idle)
  );

  // Linear descriptors may overlap while their ordered responses target
  // separate buffer slots. Command prefetch still owns one transfer at a time.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      response_slots_active <= '0;
      cache_hit_done <= 1'b0;
    end else if (cache_flush) begin
      response_slots_active <= '0;
      cache_hit_done <= 1'b0;
    end else begin
      cache_hit_done <= cache_hit_fire;
      if (buf_load_commit) begin
        if (buf_load_commit_slot == 1'b0) response_slots_active[0] <= 1'b0;
        else response_slots_active[1] <= 1'b0;
      end
      if (dma_start) begin
        if (buf_load_slot == 1'b0) response_slots_active[0] <= 1'b1;
        else response_slots_active[1] <= 1'b1;
      end
    end
  end

  // 预取与传输状态标志保留异步复位；两个宽描述符在使用前均会重新捕获，去除异步复位以压缩 FDCE。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      prefetch_state <= PF_EMPTY;
      command_mode_q <= 1'b0;
      command_waiting <= 1'b0;
      demand_confirmed <= 1'b0;
      prefetch_window_open <= 1'b0;
      transfer_active <= 1'b0;
      transfer_prefetch <= 1'b0;
      transfer_discard <= 1'b0;
      prefetch_static_mismatch_q <= 1'b0;
    end else begin
      if (cache_flush) begin
        prefetch_state <= PF_EMPTY;
        command_mode_q <= 1'b0;
        command_waiting <= 1'b0;
        demand_confirmed <= 1'b0;
        prefetch_window_open <= 1'b0;
        transfer_discard <= transfer_active;
        prefetch_static_mismatch_q <= 1'b0;
      end else begin
        if (top_state == TOP_INIT && prefetch_state != PF_EMPTY) begin
          if ((use_16bits != cfg_use_16bits) || (cfg_tile_packed != tile_packed_q) ||
              (!cfg_tile_packed && (rhs_row_stride_b != cfg_rhs_row_stride_b)) ||
              (rhs_zp != cfg_rhs_zp)) begin
            prefetch_static_mismatch_q <= 1'b1;
          end
        end
        if (buf_send_start) begin
          demand_confirmed <= 1'b0;
          prefetch_window_open <= 1'b1;
        end
        if (prefetch_capture) begin
          prefetch_state <= PF_PENDING;
          prefetch_window_open <= 1'b0;
          prefetch_static_mismatch_q <= 1'b0;
        end
        if (prefetch_dma_start) prefetch_state <= PF_LOADING;
        if (buf_load_commit && transfer_active && transfer_prefetch)
          prefetch_state <= PF_CACHED;
        if (discard_fire) begin
          prefetch_state <= PF_EMPTY;
          prefetch_static_mismatch_q <= 1'b0;
        end
        if (demand_dma_start || cache_hit_fire) begin
          demand_confirmed <= 1'b1;
          command_waiting <= 1'b0;
          if (cache_hit_fire || prefetch_state == PF_PENDING) begin
            prefetch_state <= PF_EMPTY;
            prefetch_static_mismatch_q <= 1'b0;
          end
        end
        if (init_cfg) begin
          command_mode_q <= cfg_command_mode;
          command_waiting <= 1'b1;
          demand_confirmed <= 1'b0;
          prefetch_window_open <= 1'b0;
          if (prefetch_state != PF_EMPTY && (cfg_im2col != im2col_q)) begin
            prefetch_static_mismatch_q <= 1'b1;
          end
        end
      end
      if (dma_start && managed_mode) begin
        transfer_active <= 1'b1;
        transfer_prefetch <= prefetch_dma_start;
        transfer_discard <= 1'b0;
      end else if (transfer_active && (buf_load_commit ||
                   ((transfer_discard || cache_flush) && raw_dma_done))) begin
        transfer_active <= 1'b0;
        transfer_discard <= 1'b0;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (dma_start && managed_mode) begin
      active_descriptor <= issue_descriptor;
    end
  end

      logic                        dma_row_valid;
      logic [$clog2(SIZE)-1:0]     dma_row_idx;
      logic signed [DATA_WIDTH-1:0] dma_row_data [SIZE];
      localparam int BYTE_PER_BEAT = BUS_WIDTH / 8;
      logic [7:0]           dma_burst_len_m1;
  kernel_burst_encode #(
      .p_width(p_dimension_width), .p_size(SIZE), .p_bus_width(BUS_WIDTH)
  ) u_burst_encode (
      .i_columns(port_descriptor.cols),
      .i_use16(cfg_use_16bits),
      .i_tile_packed(tile_packed_q),
      .o_length_m1(dma_burst_len_m1)
  );

      assign ext_dma_start            = dma_start;
  assign ext_dma_im2col           = im2col_q;
  assign ext_dma_p0               = port_descriptor.p0;
  assign ext_dma_q0               = port_descriptor.q0;
  assign ext_dma_group            = REG_WIDTH'(port_descriptor.group);
      assign ext_dma_base_addr        = port_descriptor.base_addr;
      assign ext_dma_row_stride       = dma_row_stride_b;
      assign ext_dma_rows_to_read     = REG_WIDTH'(port_descriptor.rows);
      assign ext_dma_burst_len_m1     = dma_burst_len_m1;
      assign ext_dma_slot_id          = buf_load_slot;
      assign ext_dma_use_16bits       = cfg_use_16bits;
      assign ext_dma_lhs_zp           = dma_rhs_zp;

  always_ff @(posedge clk) begin
    if (init_cfg && !cache_flush) begin
      im2col_q <= cfg_im2col; p0_base_q <= cfg_p0_base; q0_base_q <= cfg_q0_base;
    end
  end

  // 顶层状态机与配置有效位保留异步复位；任务配置寄存器在 TOP_INIT 装载后再使用，去除异步复位。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      top_state <= TOP_IDLE;
      cfg_valid <= 1'b0;
    end else if (cache_flush) begin
      top_state <= TOP_IDLE;
      cfg_valid <= 1'b0;
    end else begin
      case (top_state)
        TOP_IDLE: begin
          cfg_valid <= 1'b0;
          if (init_cfg) begin
            top_state <= TOP_INIT;
          end
        end

        TOP_INIT: begin
          cfg_valid <= 1'b1;
          top_state <= TOP_RUN;
        end

        TOP_RUN: begin
          if (ctrl_all_done) begin
            cfg_valid <= 1'b0;
            top_state <= TOP_IDLE;
          end
        end
        default: begin
          cfg_valid <= 1'b0;
          top_state <= TOP_IDLE;
        end
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (!cache_flush && (top_state == TOP_INIT)) begin
      cfg_k                <= k;
      cfg_n                <= n;
      cfg_m                <= m;
      cfg_rhs_base         <= rhs_base;
      cfg_rhs_row_stride_b <= rhs_row_stride_b;
      cfg_rhs_zp           <= rhs_zp;
      cfg_use_16bits       <= use_16bits;
      tile_packed_q        <= cfg_tile_packed;
      cfg_ia_reuse_num     <= ia_reuse_num;
      cfg_w_reuse_num      <= w_reuse_num;
    end
  end

  kernel_loader_ctrl #(
    .SIZE           (SIZE),
    .REG_WIDTH      (REG_WIDTH),
    .COUNT_WIDTH    (COUNT_WIDTH),
    .W_REUSE_NUM_MAX(W_REUSE_NUM_MAX)
  ) u_ctrl (
    .clk                   (clk),
    .rst_n                 (rst_n),
    .clear                 (cache_flush),
    .cfg_valid             (cfg_valid),
    .cfg_k                 (cfg_k),
    .cfg_n                 (cfg_n),
    .cfg_m                 (cfg_m),
    .cfg_rhs_base          (cfg_rhs_base),
    .cfg_rhs_row_stride_b  (cfg_rhs_row_stride_b),
    .cfg_rhs_zp            (cfg_rhs_zp),
    .cfg_use_16bits        (cfg_use_16bits),
    .cfg_tile_packed       (tile_packed_q),
    .cfg_ia_reuse_num      (cfg_ia_reuse_num),
    .cfg_w_reuse_num       (cfg_w_reuse_num),
    .cfg_row_groups (row_groups),
    .cfg_col_groups (col_groups),
    .cfg_col_tail_tiles (col_tail_tiles),
    .load_weight_granted   (ctrl_i_request_accept),
    .send_weight_trigger    (send_weight_trigger),
    .buf_weight_data_valid  (weight_data_valid),
    .buf_weight_sending_done(weight_sending_done_int),
    .buf_load_ready          (ctrl_i_request_open),
    .load_done               (dma_done),
    .load_weight_req       (ctrl_o_request_pending),
    .dma_start             (),
    .dma_p0                (dma_p0),
    .dma_q0                (dma_q0),
    .dma_group             (dma_group),
    .dma_tile_base_addr    (dma_tile_base_addr),
    .o_column_group_base   (),
    .o_column_group_offset (),
    .o_address_group_base  (),
    .o_address_row_offset  (),
    .o_address_column_offset(),
    .o_descriptor_update(ctrl_o_descriptor_update),
    .dma_rows_to_read      (dma_rows_to_read),
    .dma_row_stride_b      (dma_row_stride_b),
    .dma_valid_cols        (dma_valid_cols),
    .dma_rhs_zp            (dma_rhs_zp),
    .buf_load_start        (),
    .buf_send_start        (buf_send_start),
    .ctrl_all_done         (ctrl_all_done)
  );

  logic signed [DATA_WIDTH-1:0] row_acc [SIZE];
  logic signed [DATA_WIDTH-1:0] row_acc_data [SIZE];
  logic row_finish_q;
  logic row_emit_valid_q;
  logic row_emit_slot_q;
  logic [$clog2(SIZE)-1:0] row_emit_idx_q;
  logic signed [DATA_WIDTH-1:0] row_emit_n [SIZE];
  logic [SIZE-1:0]              row_col_zero;
  logic [SIZE-1:0]              row_col_we;
  logic signed [DATA_WIDTH-1:0] row_col_din [SIZE];
  logic beat_valid;
  logic last_ext_beat;
  logic [p_dimension_width-1:0] ext_dma_valid_cols_r[2];
  logic [p_dimension_width-1:0] ext_dma_logical_cols_r[2];

  // 有效传输的最后一个元素决定整行完成：优先编码最高有效通道后仅用单组加法与比较。
  always_comb begin
    logic any_wr_valid;
    logic [p_dimension_width-1:0] max_lane_p1;
    any_wr_valid = 1'b0;
    max_lane_p1  = '0;
    for (int lane = 0; lane < DMA_LANES; lane++) begin
      if (ext_dma_wr_valid[lane]) begin
        any_wr_valid = 1'b1;
        max_lane_p1  = p_dimension_width'(lane + 1);
      end
    end
    beat_valid    = any_wr_valid && response_accept;
    last_ext_beat = beat_valid &&
        ((p_dimension_width'(ext_dma_wr_col_base) + max_lane_p1) >=
         ext_dma_valid_cols_r[ext_dma_wr_slot]);
  end

  // The buffer registers each assembled row before writing its RAM.
  // Completion uses the same register stage as the final row.
  assign dma_row_valid = row_emit_valid_q && !cache_flush;
  assign dma_row_idx   = row_emit_idx_q;
  assign raw_dma_done  = ext_dma_done;

  // ZO 扰动前移至 row_acc_data 之前，仅作用于 DMA_LANES（8 路）有效输入；LFSR 在末拍推进。
  localparam int p_col_idx_w = (SIZE > 1) ? $clog2(SIZE) : 1;
  logic [3:0] zo_cls_cnt_q;
  logic [1:0] zo_tile_cnt_q;
  logic [3:0] zo_eff_num_classes;
  logic       zo_h_tile_flip;

  // 本地寄存静态 ZO 配置信号，切断跨芯片控制布线长路径
  logic       zo_perturb_en_q;
  logic       zo_rwh_en_q;
  logic       zo_coord_en_q;
  logic       zo_mu_sel_q;
  logic [5:0] zo_h_idx_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) zo_perturb_en_q <= 1'b0;
    else zo_perturb_en_q <= i_zo_perturb_en;
  end

  always_ff @(posedge clk) begin
    zo_rwh_en_q   <= i_zo_rwh_en;
    zo_coord_en_q <= i_zo_coord_en;
    zo_mu_sel_q   <= i_zo_mu_sel;
    zo_h_idx_q    <= i_zo_h_idx;
  end

  assign o_zo_lfsr_step     = zo_perturb_en_q && last_ext_beat && !cache_flush;
  assign zo_eff_num_classes = (i_zo_num_classes == 4'd0) ? 4'd1 : i_zo_num_classes;
  assign zo_h_tile_flip     = ^(zo_h_idx_q[5:4] & zo_tile_cnt_q);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      zo_cls_cnt_q  <= 4'd0;
      zo_tile_cnt_q <= 2'd0;
    end else if (i_zo_seed_load) begin
      zo_cls_cnt_q  <= 4'd0;
      zo_tile_cnt_q <= 2'd0;
    end else if (o_zo_lfsr_step) begin
      if ((zo_cls_cnt_q + 4'd1) >= zo_eff_num_classes) begin
        zo_cls_cnt_q  <= 4'd0;
        zo_tile_cnt_q <= zo_tile_cnt_q + 2'd1;
      end else begin
        zo_cls_cnt_q  <= zo_cls_cnt_q + 4'd1;
      end
    end
  end

  wire [3:0] zo_coord_col_sel  = zo_h_idx_q[3:0];
  wire       zo_coord_tile_hit = (zo_tile_cnt_q == zo_h_idx_q[5:4]);

  function automatic logic signed [DATA_WIDTH-1:0] zo_perturb_elem(
    input logic signed [DATA_WIDTH-1:0] x_val,
    input logic [p_col_idx_w-1:0]       col_idx,
    input logic signed [DATA_WIDTH-1:0] coord_val
  );
    logic z_eff, ge_127, le_m127, is_sat, coord_hit;
    logic signed [8:0] x_s9, step_s9;
    logic signed [DATA_WIDTH-1:0] step_val, sat_val;
    z_eff = (zo_rwh_en_q && !zo_coord_en_q) ?
            (i_zo_lfsr_z[col_idx] ^ (^(zo_h_idx_q[3:0] & 4'(col_idx))) ^ zo_h_tile_flip) :
            i_zo_lfsr_z[col_idx];
    x_s9    = {x_val[7], x_val[7:0]};
    step_s9 = x_s9 + (z_eff ? 9'sd1 : -9'sd1);
    if (DATA_WIDTH > 8) begin
      localparam int p_hi_msb = (DATA_WIDTH > 8) ? (DATA_WIDTH - 2) : 7;
      ge_127  = !x_val[DATA_WIDTH-1] && ((|x_val[p_hi_msb:7]) || (&x_val[6:0]));
      le_m127 =  x_val[DATA_WIDTH-1] && ((~&x_val[p_hi_msb:7]) || (~|x_val[6:1]));
    end else begin
      ge_127  = !x_val[DATA_WIDTH-1] && (&x_val[6:0]);
      le_m127 =  x_val[DATA_WIDTH-1] && (~|x_val[6:1]);
    end
    step_val  = $signed(DATA_WIDTH'($signed(step_s9[7:0])));
    is_sat    = z_eff ? ge_127 : le_m127;
    sat_val   = z_eff ? $signed(DATA_WIDTH'(127)) : -$signed(DATA_WIDTH'(127));
    coord_hit = zo_coord_tile_hit && (4'(col_idx) == zo_coord_col_sel);
    if (zo_perturb_en_q) begin
      if (zo_coord_en_q) begin
        return coord_hit ? coord_val : x_val;
      end else begin
        return is_sat ? sat_val : step_val;
      end
    end else begin
      return x_val;
    end
  endfunction

  for (genvar c = 0; c < SIZE; c++) begin : g_dma_row_out
    assign dma_row_data[c] = row_acc_data[c];
  end

  if (DMA_LANES > 1 && (DMA_LANES & (DMA_LANES-1)) == 0) begin : g_rotated_rows
    localparam int p_lane_bits = $clog2(DMA_LANES);
    logic signed [DATA_WIDTH-1:0] rotated_data    [DMA_LANES];
    logic signed [DATA_WIDTH-1:0] rotated_data_zo [DMA_LANES];
    logic rotated_valid [DMA_LANES];
    logic row_clear;
    logic signed [DATA_WIDTH-1:0] zo_coord_val_shared;

    // 相隔一个总线通道组的列使用同一输入数据，只计算一组循环选择结果。
    assign row_clear = cache_flush || (managed_mode && transfer_discard);
    if (DMA_LANES == 8) begin : g_rotate_8_aligned4
      // axi_linear_block_dma 保证 DMA_LANES==8 时 ext_dma_wr_col_base[1:0]==2'b00，
      // 8:1 桶形旋转器等价折叠为按 ext_dma_wr_col_base[2] 选择的 2:1 复用器。
      for (genvar lane = 0; lane < 8; lane++) begin : g_rotate
        localparam int p_alt_lane = (lane + 4) % 8;
        assign rotated_data[lane]  = ext_dma_wr_col_base[2] ? ext_dma_wr_data[p_alt_lane]  : ext_dma_wr_data[lane];
        assign rotated_valid[lane] = ext_dma_wr_col_base[2] ? ext_dma_wr_valid[p_alt_lane] : ext_dma_wr_valid[lane];
      end
    end else begin : g_rotate_gen
      for (genvar lane = 0; lane < DMA_LANES; lane++) begin : g_rotate
        logic [p_lane_bits-1:0] source_lane;
        assign source_lane = p_lane_bits'(lane) - p_lane_bits'(ext_dma_wr_col_base);
        assign rotated_data[lane] = ext_dma_wr_data[source_lane];
        assign rotated_valid[lane] = ext_dma_wr_valid[source_lane];
      end
    end

    // v3.2 SC-BCGE+ 单列共享 ±mu 扰动与边界反射单元（直接从 8 路 rotated_data 选取目标列）
    always_comb begin
      logic signed [DATA_WIDTH-1:0] x_sel;
      logic signed [DATA_WIDTH:0]   x_ext, mu_ext, coord_add, coord_sub;
      logic z_sel, coord_hi_ovf, coord_lo_ovf, coord_eff_plus;
      x_sel = rotated_data[zo_coord_col_sel[p_lane_bits-1:0]];
      z_sel = i_zo_lfsr_z[zo_coord_col_sel[p_col_idx_w-1:0]];
      x_ext     = {x_sel[DATA_WIDTH-1], x_sel};
      mu_ext    = zo_mu_sel_q ? $signed((DATA_WIDTH+1)'(2)) : $signed((DATA_WIDTH+1)'(4));
      coord_add = x_ext + mu_ext;
      coord_sub = x_ext - mu_ext;
      coord_hi_ovf        = (coord_add > $signed((DATA_WIDTH+1)'(127)));
      coord_lo_ovf        = (coord_sub < -$signed((DATA_WIDTH+1)'(127)));
      coord_eff_plus      = z_sel ? !coord_hi_ovf : coord_lo_ovf;
      zo_coord_val_shared = coord_eff_plus ? coord_add[DATA_WIDTH-1:0] : coord_sub[DATA_WIDTH-1:0];
    end

    for (genvar lane = 0; lane < DMA_LANES; lane++) begin : g_zo_lane
      logic [p_col_idx_w-1:0] lane_col;
      if (SIZE > DMA_LANES) begin : g_col_hi
        localparam int p_hi_w = p_col_idx_w - p_lane_bits;
        wire [p_hi_w-1:0] col_hi = ext_dma_wr_col_base[p_col_idx_w-1:p_lane_bits] +
            ((p_lane_bits'(lane) < ext_dma_wr_col_base[p_lane_bits-1:0]) ? p_hi_w'(1) : p_hi_w'(0));
        assign lane_col = {col_hi, p_lane_bits'(lane)};
      end else begin : g_col_lo
        assign lane_col = p_col_idx_w'(lane);
      end
      assign rotated_data_zo[lane] = zo_perturb_elem(rotated_data[lane], lane_col, zo_coord_val_shared);
    end

    for (genvar column = 0; column < SIZE; column++) begin : g_column
      logic column_in_beat, column_update, column_logical;
      if (column < DMA_LANES) begin : g_first_group
        assign column_in_beat = int'(ext_dma_wr_col_base) <= column;
      end else begin : g_later_group
        assign column_in_beat = int'(ext_dma_wr_col_base) <= column &&
          int'(ext_dma_wr_col_base) > column-DMA_LANES;
      end
      // 每列只检查对应通道，返回资格与列范围并行形成。
      assign column_update = response_accept && column_in_beat &&
          rotated_valid[column % DMA_LANES] &&
          (p_dimension_width'(column) < ext_dma_valid_cols_r[ext_dma_wr_slot]);
      assign column_logical = (p_dimension_width'(column) < ext_dma_logical_cols_r[ext_dma_wr_slot]);
      // 将填零与保持逻辑映射至 row_acc_data 寄存器的同步复位 R 与时钟使能 CE，消除 256-bit 组合反馈复用树。
      assign row_col_zero[column] = column_update ? !column_logical : (row_clear || row_finish_q);
      assign row_col_we[column]   = column_update;
      assign row_col_din[column]  = rotated_data_zo[column % DMA_LANES];
      assign row_emit_n[column]   = '0;
    end
  end else begin : g_general_rows
    // 通道数为其他整数时，逐项更新对应列并保留相同的覆盖顺序。
    always_comb begin
      for (int c = 0; c < SIZE; c++) begin
        row_emit_n[c] = row_acc[c];
      end
      if (cache_flush || (managed_mode && transfer_discard)) begin
        for (int c = 0; c < SIZE; c++) begin
          row_emit_n[c] = '0;
        end
      end
      if (beat_valid) begin
        for (int i = 0; i < DMA_LANES; i++) begin
          automatic int col;
          automatic logic signed [DATA_WIDTH-1:0] x_sel_g, coord_val_g;
          automatic logic signed [DATA_WIDTH:0] x_ext_g, mu_ext_g, c_add_g, c_sub_g;
          automatic logic z_sel_g, hi_ovf_g, lo_ovf_g, eff_p_g;
          col = int'(ext_dma_wr_col_base) + i;
          if (ext_dma_wr_valid[i] && col < SIZE && p_dimension_width'(col) < ext_dma_valid_cols_r[ext_dma_wr_slot]) begin
            x_sel_g  = ext_dma_wr_data[i];
            z_sel_g  = i_zo_lfsr_z[p_col_idx_w'(col)];
            x_ext_g  = {x_sel_g[DATA_WIDTH-1], x_sel_g};
            mu_ext_g = zo_mu_sel_q ? $signed((DATA_WIDTH+1)'(2)) : $signed((DATA_WIDTH+1)'(4));
            c_add_g  = x_ext_g + mu_ext_g;
            c_sub_g  = x_ext_g - mu_ext_g;
            hi_ovf_g = (c_add_g > $signed((DATA_WIDTH+1)'(127)));
            lo_ovf_g = (c_sub_g < -$signed((DATA_WIDTH+1)'(127)));
            eff_p_g  = z_sel_g ? !hi_ovf_g : lo_ovf_g;
            coord_val_g = eff_p_g ? c_add_g[DATA_WIDTH-1:0] : c_sub_g[DATA_WIDTH-1:0];
            row_emit_n[col] = (p_dimension_width'(col) < ext_dma_logical_cols_r[ext_dma_wr_slot])
                ? zo_perturb_elem(ext_dma_wr_data[i], p_col_idx_w'(col), coord_val_g) : '0;
          end
        end
      end
      for (int c = 0; c < SIZE; c++) begin
        row_col_zero[c] = 1'b0;
        row_col_we[c]   = 1'b1;
        row_col_din[c]  = row_emit_n[c];
      end
    end
  end

  // 完整行与结束标志同拍保存，零反馈与下一周期的列更新共同选择。
  for (genvar column = 0; column < SIZE; column++) begin : g_row_feedback
    assign row_acc[column] = row_finish_q ? '0 : row_acc_data[column];
  end

  // row_finish_q 复位为 1，确保复位后首拍即通过 row_acc 清零行累积数据，消除 row_acc_data 异步复位。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      row_finish_q <= 1'b1;
      row_emit_valid_q <= 1'b0;
      row_emit_done_q <= 1'b0;
    end else begin
      row_finish_q <= last_ext_beat;
      row_emit_valid_q <= cache_flush ? 1'b0 : last_ext_beat;
      row_emit_done_q  <= cache_flush ? 1'b0 : (raw_dma_done && response_accept);
    end
  end

  always_ff @(posedge clk) begin
    if (last_ext_beat || (raw_dma_done && response_accept)) begin
      row_emit_slot_q <= ext_dma_wr_slot;
      row_emit_idx_q  <= ext_dma_wr_row;
    end
    if (dma_start) begin
      // 图像块保留完整行长度，归约尾部由零元素填充。
      ext_dma_valid_cols_r[buf_load_slot] <=
          (im2col_q || tile_packed_q) ? p_dimension_width'(SIZE) : port_descriptor.cols;
      ext_dma_logical_cols_r[buf_load_slot] <=
          im2col_q ? p_dimension_width'(SIZE) : port_descriptor.cols;
    end
  end

  // 独立按列生成同步复位+使能寄存器，确保综合器将 row_col_zero/row_col_we 直接映射至 FDRE 的 R/CE 端。
  for (genvar column = 0; column < SIZE; column++) begin : g_row_acc_ff
    always_ff @(posedge clk) begin
      if (row_col_zero[column]) begin
        row_acc_data[column] <= '0;
      end else if (row_col_we[column]) begin
        row_acc_data[column] <= row_col_din[column];
      end
    end
  end

  kernel_loader_buffer #(
    .DATA_WIDTH          (DATA_WIDTH),
    .SIZE                (SIZE),
    .p_external_lane_gate(1'b1)
  ) u_buf (
    .clk                 (clk),
    .rst_n               (rst_n),
    .cache_flush         (cache_flush),
    .discard_head        (buf_discard_head),
    .load_start          (buf_load_start),
    .load_slot_id        (buf_load_slot),
    .row_slot            (row_emit_slot_q),
    .done_slot           (row_emit_slot_q),
    .row_valid           (dma_row_valid),
    .row_idx             (dma_row_idx),
    .row_data            (dma_row_data),
    .load_done           (row_emit_done_q && !cache_flush),
    .send_start          (buf_send_start),
    .load_ready          (buf_load_ready),
    .load_commit         (buf_load_commit),
    .load_commit_slot    (buf_load_commit_slot),
    .discard_ready       (buf_discard_ready),
    .weight_data_valid   (buf_weight_data_valid),
    .weight_sending_done (buf_weight_sending_done),
    .store_weight_req    (buf_store_weight_req),
    .weight_out          (buf_weight_out)
  );

  // Keep the kernel RAM local to the loader.  The controller observes the
  // delayed done together with the delayed store request, so IA launch remains
  // ordered after the final weight-load beat.
  // 控制有效位保留异步复位与清空；weight_out_int 仅在 store_weight_req 有效时由阵列采样，去除复位以压缩 FDCE。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      weight_sending_done_int <= 1'b0;
      store_weight_req_int    <= 1'b0;
    end else if (cache_flush) begin
      weight_sending_done_int <= 1'b0;
      store_weight_req_int    <= 1'b0;
    end else begin
      weight_sending_done_int <= buf_weight_sending_done;
      store_weight_req_int    <= buf_store_weight_req;
    end
  end

  // 镜像 u_buf 的两槽有效行数与发送掩码，将尾行置零门控折叠进 weight_out_int 寄存器的同步复位端。
  logic [p_dimension_width-1:0] kl_load_valid_rows [2];
  logic [p_dimension_width-1:0] kl_slot_valid_rows [2];
  logic [p_dimension_width-1:0] kl_row_idx_p1, kl_row_count_nxt;
  logic                         kl_rd_slot;
  logic [SIZE-1:0]              kl_send_lane_valid_q;

  assign kl_row_idx_p1 = p_dimension_width'(dma_row_idx) + p_dimension_width'(1);
  assign kl_row_count_nxt = (dma_row_valid && (kl_row_idx_p1 > kl_load_valid_rows[row_emit_slot_q])) ?
      kl_row_idx_p1 : kl_load_valid_rows[row_emit_slot_q];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      kl_rd_slot           <= 1'b0;
      kl_send_lane_valid_q <= '0;
    end else if (cache_flush) begin
      kl_rd_slot           <= 1'b0;
      kl_send_lane_valid_q <= '0;
    end else begin
      if (buf_discard_head) begin
        kl_rd_slot <= ~kl_rd_slot;
      end else if (buf_send_start) begin
        kl_rd_slot <= ~kl_rd_slot;
        for (int c = 0; c < SIZE; c++) begin
          kl_send_lane_valid_q[c] <= p_dimension_width'(c) < kl_slot_valid_rows[kl_rd_slot];
        end
      end
    end
  end

  always_ff @(posedge clk) begin
    if (buf_load_start) begin
      kl_load_valid_rows[buf_load_slot] <= '0;
    end
    if (dma_row_valid) begin
      kl_load_valid_rows[row_emit_slot_q] <= kl_row_count_nxt;
    end
    if (row_emit_done_q && !cache_flush) begin
      kl_slot_valid_rows[row_emit_slot_q] <= kl_row_count_nxt;
    end
  end

  always_ff @(posedge clk) begin
    for (int c = 0; c < SIZE; c++) begin
      if (!kl_send_lane_valid_q[c]) begin
        weight_out_int[c] <= '0;
      end else begin
        weight_out_int[c] <= buf_weight_out[c];
      end
    end
  end

`ifdef NPU_SIM_ASSERT
  initial forever @(posedge clk) if (rst_n && !cache_flush) begin
    if (dma_start) begin
      assert ((!managed_mode || !transfer_active || buf_load_commit) && buf_load_ready &&
              (!response_slots_active[buf_load_slot] ||
               (buf_load_commit && buf_load_commit_slot == buf_load_slot)))
        else $fatal(1,"Kernel DMA starts before its destination is available");
    end
    if (cache_hit_fire) begin
      assert (comparison_equal && !dma_start)
        else $fatal(1,"Kernel cache hit issued a DMA transaction");
    end
    if (managed_mode && weight_data_valid)
      assert (demand_confirmed) else $fatal(1,"Kernel tile became visible before descriptor confirmation");
  end
`endif

endmodule

// ---- Folded from rtl/npu/loaders/kernel/kernel_loader_helpers.sv ----
// Consolidated single-caller domain helper modules (8 modules).

// --- kernel_request_idle.sv ---
// 同周期请求参与空闲判断，开始事件和后台空闲条件并行计算。
module kernel_request_idle (
    input wire i_request /* 当前客户端请求一次装载 */,
    input wire i_granted /* 共享 DMA 已授予当前请求 */,
    input wire i_quiescent /* 此前没有活动装载事务 */,
    output wire o_start /* 请求与授予同时成立的启动事件 */,
    output wire o_idle /* 当前没有活动事务且未接收新请求 */
);
    assign o_start = i_request && i_granted;
    assign o_idle = i_quiescent && !(i_request && i_granted);
endmodule

// --- kernel_candidate_equal.sv ---
// 比较两个定宽候选字段向量是否相等。
module kernel_candidate_equal #(
    parameter int p_width = 160
) (
    input wire [p_width-1:0] i_current /* 当前候选字段向量 */,
    input wire [p_width-1:0] i_saved /* 已保存候选字段向量 */,
    output wire o_equal /* 两组候选字段完全相等 */
);
    assign o_equal = (i_current == i_saved);
endmodule

// --- kernel_burst_encode.sv ---
// 输出 AXI 突发长度的低八位，独立完成列数与数据宽度的组合编码。
module kernel_burst_encode #(
    parameter int p_width = 32,
    parameter int p_size = 16,
    parameter int p_bus_width = 64
) (
    input wire [p_width-1:0] i_columns /* 本次读取的有效元素列数 */,
    input wire i_use16 /* 每个待读取元素占两个字节 */,
    input wire i_tile_packed /* 使用固定宽度的连续分块读取 */,
    output wire [7:0] o_length_m1 /* 每行 AXI 传输拍数减一的8 位编码 */
);
    localparam int p_elements_s8 = p_bus_width / 8;
    localparam int p_elements_s16 = p_bus_width / 16;
    localparam int p_shift_s8 = $clog2(p_elements_s8);
    localparam int p_shift_s16 = $clog2(p_elements_s16);
    logic [p_width-1:0] packed_beats;
    logic [7:0] column_length_m1;

    assign packed_beats = p_width'(p_size/p_elements_s8) << (i_use16 ? 1 : 0);
    if (p_width >= 8+p_shift_s8 && p_elements_s8 > 0 && p_elements_s16 > 0 &&
        (p_elements_s8 & (p_elements_s8-1)) == 0 &&
        (p_elements_s16 & (p_elements_s16-1)) == 0) begin : g_count_encoding
        logic [p_width-1:0] columns_m1;
        assign columns_m1 = i_columns - 1'b1;
        assign column_length_m1 = i_use16 ?
            8'(columns_m1 >> p_shift_s16) : 8'(columns_m1 >> p_shift_s8);
    end else begin : g_narrow_width
        logic [p_width-1:0] beats;
        assign beats = i_use16 ?
            ((i_columns+p_width'(p_elements_s16-1)) >> p_shift_s16) :
            ((i_columns+p_width'(p_elements_s8-1)) >> p_shift_s8);
        assign column_length_m1 = 8'(beats-1);
    end
    assign o_length_m1 = i_tile_packed ? 8'(packed_beats-1) :
        ((i_columns == '0) ? 8'd0 : column_length_m1);
endmodule

// --- kernel_completion_check.sv ---
// 检查本周期发送结束后是否已经覆盖全部加载结果。
module kernel_completion_check (
    input wire [1:0] i_pending_loads, // 已发出而尚未完成加载的分块数量
    input wire [1:0] i_pending_sends, // 已发出而尚未完成发送的分块数量
    input wire i_issued_zero, // 完整发出计数为零
    input wire i_issued_one, // 完整发出计数为一
    input wire i_all_loads_done, // 先前周期已经完成全部加载
    input wire i_all_loads_issued, // 全部加载请求已经发出
    input wire i_load_done, // 本周期完成一个分块加载
    output wire o_complete // 本周期发送结束后已经覆盖全部加载结果
);
    logic [1:0] remaining_sends, remaining_loads;
    logic sends_wrap, loads_wrap, load_count_reached, covers;

    assign remaining_sends = i_pending_sends - 2'd1;
    assign sends_wrap = (remaining_sends != 2'd0 && i_issued_zero) ||
        (remaining_sends == 2'd2 && i_issued_one);
    assign load_count_reached = (i_pending_loads == 2'd1) || (i_pending_loads == 2'd2 && i_issued_zero);
    assign remaining_loads = i_pending_loads - 2'(i_load_done);
    assign loads_wrap = (remaining_loads != 2'd0 && i_issued_zero) ||
        (remaining_loads == 2'd2 && i_issued_one);
    assign covers = (sends_wrap != loads_wrap) ? sends_wrap : (remaining_sends <= remaining_loads);
    assign o_complete = (i_all_loads_done || (i_load_done && i_all_loads_issued && load_count_reached)) && covers;
endmodule

// --- kernel_count_increment.sv ---
// 计算定宽计数值加一后的结果。
module kernel_count_increment #(
    parameter int unsigned p_width = 29
) (
    input wire [p_width-1:0] i_value, // 当前计数值
    output wire [p_width-1:0] o_next // 加一后的计数值
);
    assign o_next = i_value + p_width'(1);
endmodule

// --- kernel_column_select4.sv ---
// 根据二位索引选择四组权重列数据中的一组。
module kernel_column_select4 #(
    parameter int unsigned p_width = 16
) (
    input wire [1:0] i_select, // 候选数据选择条件
    input wire [p_width-1:0] i_data0, // 索引为零的权重列数据
    input wire [p_width-1:0] i_data1, // 索引为一的权重列数据
    input wire [p_width-1:0] i_data2, // 索引为二的权重列数据
    input wire [p_width-1:0] i_data3, // 索引为三的权重列数据
    output wire [p_width-1:0] o_data // 选择后的输出数据
);
    assign o_data = i_select[1] ? (i_select[0] ? i_data3 : i_data2) :
        (i_select[0] ? i_data1 : i_data0);
endmodule

// --- kernel_group_step.sv ---
// 计算权重列组步长与复用次数的完整定宽乘积。
module kernel_group_step #(
    parameter int unsigned p_width       = 32,
    parameter int unsigned p_count_width = 29,
    parameter int unsigned p_max_reuse   = 16
) (
    input wire [p_width-1:0] i_step, // 每个权重列组的地址步长
    input wire [p_count_width-1:0] i_reuse, // 权重列组复用次数
    output wire [p_width-1:0] o_product // 列组步长与复用次数之积
);
    localparam int unsigned p_max_sh = (p_max_reuse <= 1) ? 0 : $clog2(p_max_reuse);
    localparam int unsigned p_sh_w   = (p_max_sh <= 1) ? 1 : $clog2(p_max_sh + 1);
    logic [p_sh_w-1:0] shift_amount;
    logic [p_width-1:0] shifted_product;
    logic reuse_hi_zero;

    generate
        if (p_count_width > 11) begin : g_hi_zero
            assign reuse_hi_zero = (i_reuse[p_count_width-1:11] == '0);
        end else begin : g_no_hi_zero
            assign reuse_hi_zero = 1'b1;
        end
    endgenerate
    always_comb begin
        shift_amount = '0;
        if (reuse_hi_zero) begin
            case (11'(i_reuse))
                11'd2:    if (p_max_reuse >= 2)    shift_amount = p_sh_w'(1);
                11'd4:    if (p_max_reuse >= 4)    shift_amount = p_sh_w'(2);
                11'd8:    if (p_max_reuse >= 8)    shift_amount = p_sh_w'(3);
                11'd16:   if (p_max_reuse >= 16)   shift_amount = p_sh_w'(4);
                11'd32:   if (p_max_reuse >= 32)   shift_amount = p_sh_w'(5);
                11'd64:   if (p_max_reuse >= 64)   shift_amount = p_sh_w'(6);
                11'd128:  if (p_max_reuse >= 128)  shift_amount = p_sh_w'(7);
                11'd256:  if (p_max_reuse >= 256)  shift_amount = p_sh_w'(8);
                11'd512:  if (p_max_reuse >= 512)  shift_amount = p_sh_w'(9);
                11'd1024: if (p_max_reuse >= 1024) shift_amount = p_sh_w'(10);
                default: ;
            endcase
        end
    end

    assign shifted_product = i_step << shift_amount;

    generate
        if (p_max_reuse >= 25) begin : g_mul25
            wire logic select_twenty_five = reuse_hi_zero && (11'(i_reuse) == 11'd25);
            wire logic [p_width-1:0] product_twenty_five = (i_step << 4) + (i_step << 3) + i_step;
            assign o_product = select_twenty_five ? product_twenty_five : shifted_product;
        end else begin : g_no_mul25
            assign o_product = shifted_product;
        end
    endgenerate
endmodule

// --- kernel_traversal_count.sv ---
// 计算遍历列位置递增及分组、重复计数器的末端检测。
module kernel_traversal_count #(
    parameter int unsigned p_width = 29
) (
    input wire [p_width-1:0] i_column, // 当前列位置
    output wire [p_width-1:0] o_column_next, // 下一列位置
    input wire [p_width-1:0] i_group, // 当前列组索引
    input wire [p_width-1:0] i_group_limit, // 列组总数
    output wire o_group_last, // 当前是否为最后一个列组
    input wire [p_width-1:0] i_repeat, // 当前重复索引
    input wire [p_width-1:0] i_repeat_limit, // 重复总次数
    output wire o_repeat_last // 当前是否为最后一次重复
);
    assign o_column_next = i_column + p_width'(1);
    assign o_group_last  = (i_group >= i_group_limit) || ((i_group + p_width'(1)) == i_group_limit);
    assign o_repeat_last = (i_repeat >= i_repeat_limit) || ((i_repeat + p_width'(1)) == i_repeat_limit);
endmodule

`default_nettype wire
