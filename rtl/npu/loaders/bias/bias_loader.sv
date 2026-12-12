/*
 * bias_loader — 顶层汇聚
 * ============================================================
 * 复用 npu_top 的共享 AXI block_dma 做一维块读取，ctrl 负责顺序/切换，buffer 负责 bank 存储。
 * 每个 bias block 采用一次 burst 连续读取，避免单 beat 访问开销。
 * IS 模式下的偏置组内读索引在模块内部自治追踪，无需经由输出流水线折返。
 */
`default_nettype none

module bias_loader #(
    parameter int unsigned SIZE       = 8,
    parameter int unsigned DATA_WIDTH = 32,
    parameter int unsigned DMA_DATA_WIDTH = 8,
    parameter int unsigned BUS_WIDTH  = 32,
    parameter int unsigned REG_WIDTH  = 32,
    parameter int unsigned COUNT_WIDTH = REG_WIDTH,
    parameter int unsigned GROUP_BLOCKS_MAX = 1
) (
    input  wire logic clk /* 工作时钟 */,
    input  wire logic rst_n /* 低有效复位 */,

    input  wire logic                 init_cfg /* 接收任务参数并初始化当前模块 */,
    input  wire logic [REG_WIDTH-1:0] bias_base /* 偏置数组的首字节地址，零表示不使用偏置 */,
    input  wire logic [REG_WIDTH-1:0] m /* 输出矩阵列数（IS 模式下为驻留维长度） */,
    input  wire logic [REG_WIDTH-1:0] bias_step_blocks /* 每次偏置切换前进的偏置块数 */,
    input  wire logic                 bias_switch /* 切换到下一偏置分组 */,
    input  wire logic                 bias_last_loop /* 当前任务已进入最后一个偏置复用循环 */,
    input  wire logic                 ia_row_valid = 1'b0 /* IS 模式推进组内偏置读索引的有效行脉冲（已门控 bias_sleep） */,
    input  wire logic                 send_ia_trigger = 1'b0 /* IS 模式启动新偏置组读取的触发脉冲（已门控 bias_sleep） */,

    output logic load_bias_req /* 请求共享 DMA 装载偏置分组 */,
    input  wire logic load_bias_granted /* 偏置装载请求已获得共享 DMA 授予 */,

    output logic                         bias_valid /* 当前并行偏置向量已经就绪 */,
    output logic                         bias_group_valid /* 当前整组偏置已驻留并可读取 */,
    output logic                         load_bias_done /* 当前偏置分组装载完成 */,
    input  wire logic                    is_mode = 1'b0 /* 偏置采用输入驻留数据流的读取方式 */,
    output logic signed [DATA_WIDTH-1:0] data_out  [SIZE] /* 提供给阵列的并行有符号偏置向量 */,
    output logic signed [DATA_WIDTH-1:0] group_data_scalar /* 按分组索引同步读出的单个偏置值 */,

    // ---- 共享 AXI block_dma 客户端接口（仅保留非常量有效信号） ----
    output logic                 ext_dma_start /* 共享 DMA 接口：启动本次块传输 */,
    output logic [REG_WIDTH-1:0] ext_dma_base_addr /* 共享 DMA 接口：本次传输的首字节地址 */,
    output logic [REG_WIDTH-1:0] ext_dma_rows_to_read /* 共享 DMA 接口：本次块传输的行数 */,
    output logic [7:0]           ext_dma_burst_len_m1 /* 共享 DMA 接口：每行突发传输拍数减一 */,
    input  wire logic            ext_dma_done /* 共享 DMA 接口：本次块传输完成 */,
    input  wire logic [$clog2(SIZE * (DATA_WIDTH / 8))-1:0] ext_dma_wr_row /* 共享 DMA 接口：返回数据在矩阵块内的行号 */,
    input  wire logic [$clog2(SIZE * (DATA_WIDTH / 8))-1:0] ext_dma_wr_col_base /* 共享 DMA 接口：返回数据首通道在矩阵块内的列号 */,
    input  wire logic signed [DMA_DATA_WIDTH-1:0] ext_dma_wr_data  [BUS_WIDTH/8] /* 共享 DMA 接口：写入缓存的解包元素数组 */,
    input  wire logic              ext_dma_wr_valid [BUS_WIDTH/8] /* 共享 DMA 接口：解包元素各通道的写入有效标记 */
);

    localparam int unsigned DMA_SIZE = SIZE * (DATA_WIDTH / 8);
    localparam int unsigned CNT_W = (COUNT_WIDTH < 1) ? 1 : COUNT_WIDTH;
    localparam int unsigned p_size_shift = $clog2(SIZE);
    localparam int unsigned p_is_bias_max_rows = GROUP_BLOCKS_MAX * SIZE;
    localparam int unsigned p_is_bias_row_w = (p_is_bias_max_rows <= 1) ? 1 : $clog2(p_is_bias_max_rows);
    localparam int unsigned p_is_bias_valid_w = $clog2(p_is_bias_max_rows + 1);
    localparam int unsigned p_bias_compare_width = (REG_WIDTH > p_is_bias_valid_w) ? REG_WIDTH : p_is_bias_valid_w;
    localparam int unsigned p_bias_count_bits = (p_is_bias_valid_w < REG_WIDTH) ? p_is_bias_valid_w : REG_WIDTH;
    localparam int unsigned p_bias_mask_groups = (p_bias_count_bits + 3) / 4;
    localparam int unsigned p_bias_high_groups = (REG_WIDTH > p_bias_count_bits) ?
        ((REG_WIDTH - p_bias_count_bits + 3) / 4) : 0;

    typedef logic [CNT_W-1:0] count_t;

    logic                               ctrl_dma_start;
    logic        [       REG_WIDTH-1:0] ctrl_dma_base_addr;
    logic        [       REG_WIDTH-1:0] ctrl_dma_rows_to_read;
    logic        [                 7:0] ctrl_dma_burst_len_m1;
    count_t                             ctrl_dma_row_offset;
    logic                               ctrl_load_group_done;
    logic                               ctrl_load_bank;
    count_t                             ctrl_current_block_idx;
    count_t                             ctrl_load_block_idx;
    count_t                             ctrl_group_blocks_needed;
    count_t                             ctrl_o_current_block_idx_nxt;
    count_t                             ctrl_o_group_blocks_needed_nxt;
    count_t                             buffer_i_current_block_idx_nxt;
    count_t                             buffer_i_group_blocks_needed_nxt;
    count_t                             ctrl_load_blocks_count;
    logic                               ctrl_active_bank;
    logic                               ctrl_switch_pending;
    logic                               ctrl_load_block_valid;
    logic                               ctrl_load_block_bank;
    logic                               buffer_bias_valid;
    logic signed [DATA_WIDTH-1:0]       buffer_data_out [SIZE];
    logic signed [DATA_WIDTH-1:0]       buffer_group_data_scalar;

    logic                               dma_done;
    assign buffer_i_current_block_idx_nxt = ctrl_o_current_block_idx_nxt;
    assign buffer_i_group_blocks_needed_nxt = ctrl_o_group_blocks_needed_nxt;
    assign load_bias_done = ctrl_load_group_done;

    logic        [$clog2(DMA_SIZE)-1:0] dma_wr_row;
    logic        [$clog2(DMA_SIZE)-1:0] dma_wr_col_base;
    logic signed [                 7:0] dma_wr_data  [BUS_WIDTH/8];
    logic                               dma_wr_valid [BUS_WIDTH/8];

    assign ext_dma_start        = ctrl_dma_start;
    assign ext_dma_base_addr    = ctrl_dma_base_addr;
    assign ext_dma_rows_to_read = ctrl_dma_rows_to_read;
    assign ext_dma_burst_len_m1 = ctrl_dma_burst_len_m1;

    // -------------------------------------------------------------------------
    // IS 模式偏置组内读索引自治追踪（原 npu_output_pipeline 追踪逻辑归位）
    // -------------------------------------------------------------------------
    logic [p_is_bias_valid_w-1:0] is_bias_group_rows_target;
    logic [REG_WIDTH-1:0]         is_bias_group_rows_target_ext;
    logic [REG_WIDTH-1:0]         is_bias_exec_m_ext;
    logic [REG_WIDTH-1:0]         is_bias_target_mask_ext;
    logic [REG_WIDTH-1:0]         is_bias_full_group_base;
    logic [p_bias_count_bits:0]   is_bias_low_difference;
    logic [p_bias_mask_groups-1:0] is_bias_mask_group_zero;
    logic [(p_bias_high_groups > 0 ? p_bias_high_groups : 1)-1:0] is_bias_high_group_zero;
    logic                         is_bias_rows_less, is_bias_rows_equal, is_bias_rows_fit;
    logic [REG_WIDTH-1:0]         is_bias_tail_rows_raw;
    logic [p_is_bias_valid_w-1:0] is_bias_tail_rows_calc;
    logic [REG_WIDTH-1:0]         is_bias_last_group_base_calc;
    logic [p_is_bias_valid_w-1:0] is_bias_first_rows_valid;
    logic [REG_WIDTH-1:0]         is_bias_group_base;
    logic [REG_WIDTH-1:0]         is_bias_last_group_base;
    logic [p_is_bias_valid_w-1:0] is_bias_last_rows;
    logic [p_is_bias_valid_w-1:0] is_bias_rows_valid;
    logic [p_is_bias_valid_w-1:0] is_bias_rows_valid_pending;
    logic [REG_WIDTH-1:0]         is_bias_advance_sum;
    logic                         is_bias_next_less, is_bias_next_equal;
    logic                         is_bias_current_less, is_bias_current_equal;
    logic [REG_WIDTH-1:0]         is_bias_group_base_plus;
    logic                         is_bias_group_wrap_step;
    logic [REG_WIDTH-1:0]         is_bias_group_base_step;
    logic                         is_bias_group_step_is_last;
    logic [p_is_bias_valid_w-1:0] is_bias_rows_valid_step;
    logic [p_is_bias_row_w-1:0]   is_bias_row_idx;
    logic [p_is_bias_row_w-1:0]   is_bias_read_idx;
    logic [p_is_bias_row_w-1:0]   is_bias_row_increment;
    logic [p_is_bias_valid_w:0]   is_bias_row_distance;
    logic                         is_bias_row_wrap;
    logic [p_is_bias_row_w-1:0]   is_bias_row_step;
    logic [p_is_bias_row_w-1:0]   is_bias_row_next;
    logic                         group_read_start_int;

    assign is_bias_group_rows_target = p_is_bias_valid_w'(bias_step_blocks << p_size_shift);
    assign is_bias_group_rows_target_ext = REG_WIDTH'(is_bias_group_rows_target);
    assign is_bias_rows_fit = is_bias_rows_less || is_bias_rows_equal;

    unsigned_compare #(.p_width(p_bias_compare_width)) u_bias_rows_bound (
        .i_a(p_bias_compare_width'(m)),
        .i_b(p_bias_compare_width'(is_bias_group_rows_target_ext)),
        .o_less(is_bias_rows_less), .o_equal(is_bias_rows_equal)
    );

    assign is_bias_exec_m_ext = REG_WIDTH'(m);
    for (genvar group = 0; group < p_bias_mask_groups; group++) begin : g_bias_mask_zero
        localparam int unsigned p_first = 4 * group;
        localparam int unsigned p_bits = (p_bias_count_bits - p_first < 4) ? p_bias_count_bits - p_first : 4;
        assign is_bias_mask_group_zero[group] = ~|is_bias_group_rows_target_ext[p_first +: p_bits];
    end
    for (genvar group = 0; group < p_bias_high_groups; group++) begin : g_bias_high_zero
        localparam int unsigned p_first = p_bias_count_bits + 4 * group;
        localparam int unsigned p_bits = (REG_WIDTH - p_first < 4) ? REG_WIDTH - p_first : 4;
        assign is_bias_high_group_zero[group] = ~|is_bias_exec_m_ext[p_first +: p_bits];
    end
    if (p_bias_high_groups == 0) begin : g_bias_no_high_bits
        assign is_bias_high_group_zero = '1;
    end

`ifdef SYNTHESIS
    logic is_bias_target_zero;
    npu_output_bias_mask #(.p_width(p_bias_count_bits)) u_bias_target_mask (
        .i_target(is_bias_group_rows_target_ext[p_bias_count_bits-1:0]),
        .o_mask(is_bias_target_mask_ext[p_bias_count_bits-1:0]),
        .o_zero(is_bias_target_zero)
    );
    if (REG_WIDTH > p_bias_count_bits) begin : g_bias_mask_high
        assign is_bias_target_mask_ext[REG_WIDTH-1:p_bias_count_bits] =
            {(REG_WIDTH - p_bias_count_bits){is_bias_target_zero}};
    end
`else
    for (genvar bit_idx = 0; bit_idx < p_bias_count_bits; bit_idx++) begin : g_bias_mask_low
        if (bit_idx == 0) begin : g_first
            assign is_bias_target_mask_ext[bit_idx] = ~is_bias_group_rows_target_ext[bit_idx];
        end else if (bit_idx < 4) begin : g_low
            assign is_bias_target_mask_ext[bit_idx] = is_bias_group_rows_target_ext[bit_idx] ^
                (~|is_bias_group_rows_target_ext[bit_idx-1:0]);
        end else if (bit_idx % 4 == 0) begin : g_boundary
            assign is_bias_target_mask_ext[bit_idx] = is_bias_group_rows_target_ext[bit_idx] ^
                (&is_bias_mask_group_zero[bit_idx/4-1:0]);
        end else begin : g_later
            assign is_bias_target_mask_ext[bit_idx] = is_bias_group_rows_target_ext[bit_idx] ^
                ((&is_bias_mask_group_zero[bit_idx/4-1:0]) &&
                 (~|is_bias_group_rows_target_ext[4*(bit_idx/4) +: bit_idx%4]));
        end
    end
    if (REG_WIDTH > p_bias_count_bits) begin : g_bias_mask_high
        assign is_bias_target_mask_ext[REG_WIDTH-1:p_bias_count_bits] =
            {(REG_WIDTH - p_bias_count_bits){is_bias_group_rows_target_ext == REG_WIDTH'(0)}};
    end
`endif

    assign is_bias_low_difference =
        {1'b0, is_bias_exec_m_ext[p_bias_count_bits-1:0]} -
        {1'b0, is_bias_group_rows_target_ext[p_bias_count_bits-1:0]};
    assign is_bias_full_group_base[p_bias_count_bits-1:0] =
        is_bias_low_difference[p_bias_count_bits-1:0];

    for (genvar group = p_bias_count_bits; group < REG_WIDTH; group += 8) begin : g_bias_high
        localparam int unsigned p_bits = (REG_WIDTH - group < 8) ? REG_WIDTH - group : 8;
        logic [p_bits-1:0] decremented;
        logic borrow;
        logic low_nibble_zero;
        if (p_bits > 4) begin : g_low_nibble
            assign low_nibble_zero = ~|is_bias_exec_m_ext[group +: 4];
        end else begin : g_short_group
            assign low_nibble_zero = 1'b0;
        end
        for (genvar bit_idx = 0; bit_idx < p_bits; bit_idx++) begin : g_bit
            if (bit_idx == 0) begin : g_first
                assign decremented[bit_idx] = ~is_bias_exec_m_ext[group+bit_idx];
            end else if (bit_idx <= 4) begin : g_low
                assign decremented[bit_idx] = is_bias_exec_m_ext[group+bit_idx] ^
                    (~|is_bias_exec_m_ext[group +: bit_idx]);
            end else begin : g_high
                assign decremented[bit_idx] = is_bias_exec_m_ext[group+bit_idx] ^
                    (low_nibble_zero && (~|is_bias_exec_m_ext[group+4 +: bit_idx-4]));
            end
        end
        if (group == p_bias_count_bits) begin : g_first_borrow
            assign borrow = is_bias_low_difference[p_bias_count_bits];
        end else begin : g_later_borrow
            assign borrow = is_bias_low_difference[p_bias_count_bits] &&
                (&is_bias_high_group_zero[(group-p_bias_count_bits)/4-1:0]);
        end
        assign is_bias_full_group_base[group +: p_bits] = borrow ?
            decremented : is_bias_exec_m_ext[group +: p_bits];
    end

    assign is_bias_tail_rows_raw = m & is_bias_target_mask_ext;
    assign is_bias_tail_rows_calc = (is_bias_tail_rows_raw == '0)
        ? is_bias_group_rows_target
        : is_bias_tail_rows_raw[p_is_bias_valid_w-1:0];

`ifdef SYNTHESIS
    assign is_bias_last_group_base_calc[p_bias_count_bits-1:0] = is_bias_rows_fit ? '0 :
        (is_bias_tail_rows_raw == '0) ? is_bias_full_group_base[p_bias_count_bits-1:0] :
        (is_bias_exec_m_ext[p_bias_count_bits-1:0] &
         ~p_bias_count_bits'(p_is_bias_valid_w'(is_bias_target_mask_ext)));
    if (REG_WIDTH > p_bias_count_bits) begin : g_bias_last_high
        localparam int unsigned p_high_width = REG_WIDTH - p_bias_count_bits;
        logic [p_high_width-1:0] decremented;
        logic unused_high_zero;
        logic decrement_selected;
        npu_output_bias_mask #(.p_width(p_high_width)) u_decrement (
            .i_target(is_bias_exec_m_ext[REG_WIDTH-1:p_bias_count_bits]),
            .o_mask(decremented), .o_zero(unused_high_zero)
        );
        assign decrement_selected = (is_bias_tail_rows_raw == '0) &&
            is_bias_low_difference[p_bias_count_bits];
        assign is_bias_last_group_base_calc[REG_WIDTH-1:p_bias_count_bits] =
            is_bias_rows_fit ? '0 : decrement_selected ? decremented :
            is_bias_exec_m_ext[REG_WIDTH-1:p_bias_count_bits];
    end
`else
    assign is_bias_last_group_base_calc = is_bias_rows_fit ? REG_WIDTH'(0) :
        (is_bias_tail_rows_raw == REG_WIDTH'(0)) ? is_bias_full_group_base :
        (is_bias_exec_m_ext & ~REG_WIDTH'(p_is_bias_valid_w'(is_bias_target_mask_ext)));
`endif

    assign is_bias_first_rows_valid = (m == '0) ? p_is_bias_valid_w'(1) :
        !is_bias_rows_fit ? is_bias_group_rows_target : m[p_is_bias_valid_w-1:0];

    npu_output_bias_advance #(
        .p_width(REG_WIDTH), .p_count_width(p_is_bias_valid_w)
    ) u_bias_advance (
        .i_base(is_bias_group_base), .i_rows(is_bias_rows_valid),
        .i_bound(is_bias_last_group_base), .o_sum(is_bias_advance_sum),
        .o_less(is_bias_next_less), .o_equal(is_bias_next_equal)
    );
    assign is_bias_group_base_plus = is_bias_advance_sum;

    unsigned_compare #(.p_width(REG_WIDTH)) u_bias_current_bound (
        .i_a(is_bias_group_base), .i_b(is_bias_last_group_base),
        .o_less(is_bias_current_less), .o_equal(is_bias_current_equal)
    );

    assign is_bias_group_wrap_step = !is_bias_current_less;
    assign is_bias_group_base_step = is_bias_group_wrap_step ? REG_WIDTH'(0) : is_bias_group_base_plus;
    assign is_bias_group_step_is_last = is_bias_group_wrap_step ?
        (is_bias_last_group_base == REG_WIDTH'(0)) : !is_bias_next_less;
    assign is_bias_rows_valid_step = is_bias_group_step_is_last ? is_bias_last_rows : is_bias_group_rows_target;

    always_comb begin
        is_bias_read_idx = is_bias_row_idx;
        if (is_mode && ia_row_valid) begin
            if (is_bias_row_wrap)
                is_bias_read_idx = '0;
            else
                is_bias_read_idx = is_bias_row_idx + 1'b1;
        end
        if (init_cfg)
            is_bias_read_idx = '0;
    end

    assign is_bias_row_increment = is_bias_row_idx + p_is_bias_row_w'(1);
    assign is_bias_row_distance = {1'b0, is_bias_rows_valid} +
        ~((p_is_bias_valid_w + 1)'(is_bias_row_idx));
    assign is_bias_row_wrap = (is_bias_rows_valid <= p_is_bias_valid_w'(1)) ||
        is_bias_row_distance[p_is_bias_valid_w] || (is_bias_row_distance == '0);
    assign is_bias_row_step = (is_mode && ia_row_valid) ?
        (is_bias_row_wrap ? p_is_bias_row_w'(0) : is_bias_row_increment) : is_bias_row_idx;

    npu_output_bias_row_select #(.p_width(p_is_bias_row_w)) u_bias_row_select (
        .i_step(is_bias_row_step), .i_init(init_cfg), .i_mode(is_mode),
        .i_start(send_ia_trigger), .i_sleep(1'b0), .o_next(is_bias_row_next)
    );

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) is_bias_row_idx <= '0;
        else is_bias_row_idx <= is_bias_row_next;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            is_bias_group_base <= '0;
            is_bias_last_group_base <= '0;
            is_bias_last_rows <= p_is_bias_valid_w'(1);
            is_bias_rows_valid <= p_is_bias_valid_w'(1);
            is_bias_rows_valid_pending <= p_is_bias_valid_w'(1);
        end else begin
            if (init_cfg) begin
                is_bias_group_base <= '0;
                is_bias_last_group_base <= is_bias_last_group_base_calc;
                is_bias_last_rows <= is_bias_tail_rows_calc;
                is_bias_rows_valid <= p_is_bias_valid_w'(1);
                is_bias_rows_valid_pending <= is_bias_first_rows_valid;
            end else begin
                if (is_mode && bias_switch) begin
                    is_bias_group_base <= is_bias_group_base_step;
                    is_bias_rows_valid_pending <= is_bias_rows_valid_step;
                end
                if (is_mode && send_ia_trigger) begin
                    is_bias_rows_valid <= is_bias_rows_valid_pending;
                end
            end
        end
    end

    assign group_read_start_int = is_mode && send_ia_trigger;

    bias_loader_ctrl #(
        .BUS_WIDTH(BUS_WIDTH),
        .SIZE     (SIZE),
        .REG_WIDTH(REG_WIDTH),
        .COUNT_WIDTH(COUNT_WIDTH),
        .GROUP_BLOCKS_MAX(GROUP_BLOCKS_MAX)
    ) u_ctrl (
        .clk              (clk),
        .rst_n            (rst_n),
        .init_cfg         (init_cfg),
        .bias_base        (bias_base),
        .m                (m),
        .bias_step_blocks (bias_step_blocks),
        .bias_switch      (bias_switch),
        .bias_last_loop   (bias_last_loop),
        .load_bias_req    (load_bias_req),
        .load_bias_granted(load_bias_granted),
        .dma_done         (dma_done),
        .load_block_valid (ctrl_load_block_valid),
        .load_block_bank  (ctrl_load_block_bank),
        .dma_start        (ctrl_dma_start),
        .dma_base_addr    (ctrl_dma_base_addr),
        .dma_rows_to_read (ctrl_dma_rows_to_read),
        .dma_burst_len_m1 (ctrl_dma_burst_len_m1),
        .dma_row_offset   (ctrl_dma_row_offset),
        .load_group_done  (ctrl_load_group_done),
        .load_bank        (ctrl_load_bank),
        .current_block_idx(ctrl_current_block_idx),
        .load_block_idx   (ctrl_load_block_idx),
        .group_blocks_needed(ctrl_group_blocks_needed),
        .o_current_block_idx_nxt(ctrl_o_current_block_idx_nxt),
        .o_group_blocks_needed_nxt(ctrl_o_group_blocks_needed_nxt),
        .load_blocks_count(ctrl_load_blocks_count),
        .active_bank      (ctrl_active_bank),
        .switch_pending   (ctrl_switch_pending)
    );

    assign dma_done        = ext_dma_done;
    assign dma_wr_row      = ext_dma_wr_row;
    assign dma_wr_col_base = ext_dma_wr_col_base;

    generate
        for (genvar dma_i = 0; dma_i < BUS_WIDTH/8; dma_i++) begin : gen_ext_wr
            assign dma_wr_data[dma_i]  = ext_dma_wr_data[dma_i];
            assign dma_wr_valid[dma_i] = ext_dma_wr_valid[dma_i];
        end
    endgenerate

    wire [REG_WIDTH-1:0] load_word_row =
        REG_WIDTH'(dma_wr_row) + REG_WIDTH'(ctrl_dma_row_offset);

    bias_loader_buffer #(
        .BUS_WIDTH(BUS_WIDTH),
        .SIZE           (SIZE),
        .DATA_WIDTH     (DATA_WIDTH),
        .DMA_DATA_WIDTH (DMA_DATA_WIDTH),
        .REG_WIDTH      (REG_WIDTH),
        .COUNT_WIDTH    (COUNT_WIDTH),
        .GROUP_BLOCKS_MAX(GROUP_BLOCKS_MAX),
        .p_share_load_index(1'b1),
        .p_register_current_range(1'b1)
    ) u_buffer (
        .clk               (clk),
        .rst_n             (rst_n),
        .init_cfg          (init_cfg),
        .load_start        (ctrl_dma_start && (ctrl_dma_row_offset == '0)),
        .load_bank         (ctrl_load_bank),
        .load_block_idx    (ctrl_load_block_idx),
        .load_blocks_count (ctrl_load_blocks_count),
        .group_blocks_needed(ctrl_group_blocks_needed),
        .load_word_valid   (dma_wr_valid),
        .load_word_row     (load_word_row),
        .load_word_col_base(dma_wr_col_base),
        .load_word_data    (dma_wr_data),
        .load_done         (ctrl_load_group_done),
        .active_bank       (ctrl_active_bank),
        .current_block_idx (ctrl_current_block_idx),
        .i_current_block_idx_nxt(buffer_i_current_block_idx_nxt),
        .i_group_blocks_needed_nxt(buffer_i_group_blocks_needed_nxt),
        .is_mode           (is_mode),
        .group_read_start  (group_read_start_int),
        .group_read_idx    (is_bias_read_idx),
        .bias_valid        (buffer_bias_valid),
        .load_block_valid  (ctrl_load_block_valid),
        .load_block_bank   (ctrl_load_block_bank),
        .data_out          (buffer_data_out),
        .group_data_scalar (buffer_group_data_scalar)
    );

    assign bias_valid        = buffer_bias_valid;
    assign bias_group_valid  = buffer_bias_valid && !ctrl_switch_pending;
    assign group_data_scalar = buffer_group_data_scalar;

    generate
        for (genvar out_i = 0; out_i < SIZE; out_i++) begin : gen_data_out
            assign data_out[out_i] = buffer_data_out[out_i];
        end
    endgenerate

endmodule

`default_nettype wire
