// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: ps_window_scheduler
// 功能说明:
//   部分和 (Partial-Sum) 物理输出帧窗口调度器。负责根据矩阵任务尺寸、窗口帧数、
//   复用行数与切片块数，动态调度物理部分和槽位，跟踪每一帧沿归约维度的执行进度，
//   处理存储背压恢复（提早排空保护帧）并提前生成下一帧预读参数 (lookahead)。
// 关键流水与面积/时序优化:
//   - 准备阶段 (PREPARING -> PREPARE_PARTS -> PREPARE_CAPS -> PREPARE_PRODUCTS -> PREPARE_TARGET):
//     并行计算行数比较与减一（避免最小化与减法串联），并使用位宽匹配的单路径行为级
//     算术表达式（无 4-state 影子组合树），兼顾低深度进位链与最小 LUT 占用。
//   - 执行与扫描阶段 (OPENING / SWEEPING / DRAINING):
//     采用 4 位分组并行优先级编码器 (ps_scheduler_priority) 与共享行地址加法器；
//     frame_k 通过已寄存的 active_q_next 整字回写，消除 28-bit 局部写回模式
//     (Vivado [Synth 8-7032]) 与第三异步读口。
// =============================================================================
module ps_window_scheduler #(
    parameter int unsigned SIZE            = 16, // 脉动阵列单边尺寸（2 的幂次）
    parameter int unsigned FRAME_COUNT     = 16, // 物理部分和帧槽总数
    parameter int unsigned MAX_REUSE_TILES = 0   // 最大复用块数上限（0 表示无界）
) (
    input wire clk,                                                        // 工作时钟
    input wire rst_n,                                                      // 低有效异步复位
    input wire start,                                                      // 接收当前矩阵任务并启动帧调度
    input wire [31:0] stream_rows,                                         // 流式操作数方向的总行数
    input wire [31:0] stationary_rows,                                     // 驻留操作数方向的总行数
    input wire [31:0] reduction,                                           // 矩阵任务的完整归约长度
    input wire [31:0] reuse_rows,                                          // 每个帧沿流式方向保留的矩阵块数
    input wire [31:0] window_frames,                                       // 窗口内允许同时保留的部分和帧数
    input wire [31:0] slice_tiles,                                         // 单条帧命令沿流式行方向处理的矩阵块数
    input wire [1:0]  config_error,                                        // 上层任务配置检查产生的错误码
    output wire             ready,                                               // 调度器空闲并可接收新任务
    output wire             done_valid,                                          // 任务完成状态有效
    input wire        done_ready,                                          // 上层可接收任务完成状态
    output wire [1:0]       err_code,                                            // 任务正常完成或配置/背压错误的状态码
    output wire             command_valid,                                       // 当前帧命令及其参数有效
    input wire        command_ready,                                       // 执行通路可接收当前帧命令
    input wire        command_pressure,                                    // 部分和存储背压信号，要求提前结束当前帧命令
    input wire        command_complete,                                    // 当前帧命令已完成数据处理
    output wire [((FRAME_COUNT > 1) ? $clog2(FRAME_COUNT) : 1)-1:0] frame_id,   // 当前帧命令使用的物理部分和槽号
    output wire [31:0]      p0,                                                  // 当前帧沿流式方向的起始行位置
    output wire [31:0]      q0,                                                  // 当前帧命令的归约起点
    output wire [31:0]      column0,                                             // 当前帧沿驻留方向的起始位置
    output wire [31:0]      rows,                                                // 当前帧沿流式方向的有效行数
    output wire [31:0]      cols,                                                // 当前帧沿驻留方向的有效行数
    output wire [31:0]      count_k,                                             // 当前帧命令处理的归约元素数
    output wire [31:0]      reserve_rows,                                        // 当前帧命令需要预留的部分和行数
    output wire             frame_init,                                          // 当前命令开始该帧的首次归约
    output wire             frame_final,                                         // 当前命令完成该帧的最终归约
    output wire             command_active,                                      // 当前帧命令已经接收且尚未完成
    output wire             lookahead_valid,                                     // 下一帧预读参数有效
    output wire [31:0]      lookahead_q0,                                        // 下一帧预读的归约起点
    output wire [31:0]      lookahead_column,                                    // 下一帧预读的驻留方向起始位置
    output wire [31:0]      lookahead_cols,                                      // 下一帧预读的驻留方向有效行数
    output wire [31:0]      lookahead_count_k                                    // 下一帧预读需要处理的归约元素数
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic [1:0] err_code_int;
    assign err_code = err_code_int;
    logic command_valid_int;
    assign command_valid = command_valid_int;
    logic [((FRAME_COUNT > 1) ? $clog2(FRAME_COUNT) : 1)-1:0] frame_id_int;
    assign frame_id = frame_id_int;
    logic [31:0] p0_int;
    assign p0 = p0_int;
    logic [31:0] q0_int;
    assign q0 = q0_int;
    logic [31:0] column0_int;
    assign column0 = column0_int;
    logic [31:0] rows_int;
    assign rows = rows_int;
    logic [31:0] cols_int;
    assign cols = cols_int;
    logic [31:0] count_k_int;
    assign count_k = count_k_int;
    logic frame_init_int;
    assign frame_init = frame_init_int;
    logic frame_final_int;
    assign frame_final = frame_final_int;
    logic command_active_int;
    assign command_active = command_active_int;
    logic [31:0] lookahead_q0_int;
    assign lookahead_q0 = lookahead_q0_int;
    logic [31:0] lookahead_column_int;
    assign lookahead_column = lookahead_column_int;
    logic [31:0] lookahead_cols_int;
    assign lookahead_cols = lookahead_cols_int;
    logic [31:0] lookahead_count_k_int;
    assign lookahead_count_k = lookahead_count_k_int;

    localparam int unsigned ID_W          = (FRAME_COUNT > 1) ? $clog2(FRAME_COUNT) : 1;
    localparam int unsigned SHIFT         = $clog2(SIZE);
    localparam int unsigned TILE_W        = 32 - SHIFT;
    localparam int unsigned ROW_PART_W    = (MAX_REUSE_TILES > 1) ? $clog2(MAX_REUSE_TILES) :
                                            ((MAX_REUSE_TILES == 1) ? 1 : TILE_W);
    localparam int unsigned ROW_COUNT_W   = (MAX_REUSE_TILES != 0) ? $clog2(MAX_REUSE_TILES * SIZE + 1) : 32;
    localparam int unsigned SLICE_SHIFT_W = (ROW_COUNT_W > 2) ? $clog2(ROW_COUNT_W) : 1;
    localparam int unsigned CAP_W         = ID_W + 1;
    localparam int unsigned PRODUCT_W     = 2 * CAP_W + 1;
    localparam int          PART_MATH_W   = (ROW_COUNT_W > (ROW_PART_W + 1)) ? ROW_COUNT_W : (ROW_PART_W + 1);
    localparam int          p_metadata_width = TILE_W + ROW_PART_W + ROW_COUNT_W;

    typedef enum logic [3:0] {
        IDLE, PREPARING, PREPARE_PARTS, PREPARE_CAPS,
        PREPARE_PRODUCTS, PREPARE_TARGET, OPENING, SWEEPING, DRAINING, COMPLETE
    } phase_t;
    phase_t phase;

    // -------------------------------------------------------------------------
    // 配置合法性检查
    // -------------------------------------------------------------------------
    logic incoming_window_oversized;
    logic incoming_reuse_oversized;
    logic incoming_dimensions_invalid, incoming_window_invalid;
    logic incoming_reuse_invalid, incoming_slice_invalid;

    assign incoming_window_oversized = window_frames > 32'(FRAME_COUNT);
    generate
        if (MAX_REUSE_TILES != 0) begin : g_reuse_bound
            assign incoming_reuse_oversized = reuse_rows > 32'(MAX_REUSE_TILES);
        end else begin : g_no_reuse_bound
            assign incoming_reuse_oversized = 1'b0;
        end
    endgenerate

    assign incoming_dimensions_invalid = (stream_rows == 32'd0) || (stationary_rows == 32'd0) || (reduction == 32'd0);
    assign incoming_window_invalid     = (window_frames == 32'd0) || incoming_window_oversized;
    assign incoming_reuse_invalid      = (reuse_rows == 32'd0) || ((reuse_rows >> (32 - SHIFT)) != 32'd0) ||
                                         ((MAX_REUSE_TILES != 0) && incoming_reuse_oversized);

    // -------------------------------------------------------------------------
    // 调度状态与算术信号声明
    // -------------------------------------------------------------------------
    logic [ROW_COUNT_W-1:0]   cfg_rows, cfg_slice_rows;
    logic [ID_W:0]            cfg_window;
    logic [TILE_W-1:0]        final_q0_tile, final_column0_tile;
    wire [31:0]               final_column0 = 32'(final_column0_tile) << SHIFT;
    logic [SHIFT:0]           final_k_count, final_column_count;
    logic [SLICE_SHIFT_W-1:0] slice_shift;
    logic                     sliced;
    logic                     next_part_is_last;
    logic [31:0]              row_base;
    logic [31:0]              stream_rows_remaining, next_stream_rows_remaining;
    logic                     row_group_complete;

    logic [31:0] stream_remaining_o_sum;
    logic [31:0] selected_row_offset, shared_row_sum, row_update_sum;

    logic [TILE_W:0]       next_column_tile, column_after_part;
    logic [ROW_PART_W:0]   next_row_part;
    logic [ROW_PART_W:0]   next_row_part_inc;
    logic                  next_row_part_is_last;
    logic [ROW_COUNT_W-1:0] next_slice_offset_q;
    logic [ID_W:0]       opened, target;
    logic [FRAME_COUNT-1:0] cursor_mask;
    logic [ID_W:0]       opened_after_init;
    logic [ID_W:0]       active_after_frame;
    logic [FRAME_COUNT-1:0] live;
    logic [TILE_W-1:0]   frame_k [FRAME_COUNT];

    logic                              frame_metadata_i_wr_en, frame_metadata_i_wr_mask;
    logic [ID_W-1:0]                   frame_metadata_i_wr_addr;
    logic [p_metadata_width-1:0]       frame_metadata_i_wr_data;
    logic [1:0]                        frame_metadata_i_rd_en;
    logic [1:0][ID_W-1:0]              frame_metadata_i_rd_addr;
    logic [1:0][p_metadata_width-1:0]  frame_metadata_o_rd_data;
    logic [TILE_W-1:0]                 selected_column, predicted_column;
    logic [ROW_PART_W-1:0]             selected_row_part;
    logic [ROW_COUNT_W-1:0]            selected_rows;
    logic                              protected_valid, resume_valid;
    logic [ID_W-1:0]                   protected_id, resume_id, active_id;
    logic                              active_init, active_final;
    logic [TILE_W-1:0]                 active_q0_tile, active_column_tile;
    logic [31:0]                       active_row;
    logic [ROW_COUNT_W-1:0]            active_rows;
    logic [TILE_W-1:0]                 active_q_next_tile;
    logic [31:0]                       reduction_last, stationary_rows_last;

    assign active_q_next_tile   = active_q0_tile + TILE_W'(1);
    assign reduction_last       = reduction - 32'd1;
    assign stationary_rows_last = stationary_rows - 32'd1;

    logic                              candidate_found;
    logic [ID_W-1:0]                   candidate_id, scanned_id, selected_id_q;
    logic [ID_W-1:0]                   scan_open_candidate, scan_protected_candidate;
    logic [ID_W-1:0]                   scan_after_candidate, scan_wrap_candidate;
    logic                              selected_id_valid, selected_init_q;
    logic [ROW_COUNT_W-1:0]            selected_initial_offset;
    logic [ROW_COUNT_W-1:0]            selected_slice_remaining;
    logic [31:0]                       initial_row_i_b, stored_row_i_b;
    logic                              candidate_init;
    logic                              command_buffer_valid;
    logic                              command_buffer_recoverable, command_buffer_opening;
    logic [ID_W-1:0]                   command_buffer_id;
    logic                              command_buffer_init, command_buffer_final;
    logic [31:0]                       command_buffer_row;
    logic [TILE_W-1:0]                 command_buffer_q_tile, command_buffer_column_tile;
    logic [ROW_COUNT_W-1:0]            command_buffer_rows;
    logic [SHIFT:0]                    command_buffer_cols, command_buffer_k;
    logic [TILE_W-1:0]                 candidate_q_tile, candidate_column_tile;
    logic [SHIFT:0]                    candidate_cols, candidate_k;
    logic                              candidate_final;
    logic                              candidate_final_match;
    logic [1:0]                        candidate_final_half;

    // 仅比较 TILE_W 位块索引（省去低 SHIFT 位恒零比较）
    localparam int TILE_HALF_LO = TILE_W / 2;
    localparam int TILE_HALF_HI = TILE_W - TILE_HALF_LO;
    parallel_equal #(.p_width(TILE_HALF_LO)) u_compare_lo (
        .i_a(candidate_q_tile[TILE_HALF_LO-1:0]),
        .i_b(final_q0_tile[TILE_HALF_LO-1:0]),
        .o_equal(candidate_final_half[0])
    );
    parallel_equal #(.p_width(TILE_HALF_HI)) u_compare_hi (
        .i_a(candidate_q_tile[TILE_W-1:TILE_HALF_LO]),
        .i_b(final_q0_tile[TILE_W-1:TILE_HALF_LO]),
        .o_equal(candidate_final_half[1])
    );
    assign candidate_final_match = &candidate_final_half;

    wire candidate_ready = candidate_found && selected_id_valid;
    logic [FRAME_COUNT-1:0] frame_open;
    logic [FRAME_COUNT-1:0] candidate_eligible, candidate_after_cursor;
    logic                   candidate_exists, candidate_after_exists;
    logic [FRAME_COUNT-1:0] candidate_live_after, candidate_open_after;
    logic [ID_W-1:0]        eligible_first_id, after_first_id;
    logic [TILE_W:0]        column_tiles, remaining_columns;
    logic [TILE_W:0]        incoming_column_tiles;
    logic [ROW_COUNT_W-1:0] current_rows;
    logic [ROW_PART_W:0]    group_parts;
    logic [31:0]            candidate_row;
    logic [ROW_COUNT_W-1:0] candidate_rows, initial_slice_rows;
    logic [SLICE_SHIFT_W-1:0] initial_slice_shift;

    // -------------------------------------------------------------------------
    // 单路径位宽匹配加减法与切片余量计算
    // -------------------------------------------------------------------------
    wire [ROW_COUNT_W-1:0] next_slice_offset    = next_slice_offset_q;
    wire [ROW_COUNT_W-1:0] next_slice_remaining = current_rows - next_slice_offset_q;

    assign stream_remaining_o_sum = stream_rows_remaining - 32'(current_rows);

    assign opened_after_init  = opened + (ID_W + 1)'(1);
    assign active_after_frame = {1'b0, active_id} + (ID_W + 1)'(1);

    assign next_row_part_inc = next_row_part + (ROW_PART_W + 1)'(1);

    parallel_equal #(.p_width(ROW_PART_W + 1)) u_next_part_last_eq (
        .i_a(next_row_part),
        .i_b(prepare_parts_minus1),
        .o_equal(next_row_part_is_last)
    );

    assign column_after_part = next_column_tile + (TILE_W + 1)'(1);

    // 互斥的行组推进与候选帧行地址共用同一 32 位加法器。
    assign initial_row_i_b     = 32'(selected_initial_offset);
    assign stored_row_i_b      = 32'(selected_row_part) << SHIFT;
    assign selected_row_offset = (phase == SWEEPING && !candidate_exists) ?
        32'(current_rows) : (selected_init_q ? initial_row_i_b : stored_row_i_b);

    assign shared_row_sum = row_base + selected_row_offset;
    assign row_update_sum = shared_row_sum;

    // -------------------------------------------------------------------------
    // 切片独热合法性检查
    // -------------------------------------------------------------------------
    generate
        if (MAX_REUSE_TILES > 0 && MAX_REUSE_TILES < 32'h80000000) begin : g_bounded_slice_check
            localparam int p_slice_bits  = $clog2(MAX_REUSE_TILES + 1);
            localparam int p_high_groups = (32 - p_slice_bits + 5) / 6;
            logic [p_high_groups-1:0] high_zero_groups;
            logic low_shape_valid;
            logic low_exceeds_reuse;

            for (genvar group_index = 0; group_index < p_high_groups; group_index++) begin : g_high_zero
                localparam int p_first = p_slice_bits + 6 * group_index;
                localparam int p_bits  = (32 - p_first < 6) ? (32 - p_first) : 6;
                zero_reduce #(.p_width(p_bits)) u_zero (
                    .i_value(slice_tiles[p_first +: p_bits]),
                    .o_zero(high_zero_groups[group_index])
                );
            end
            onehot_check #(
                .p_width(p_slice_bits), .p_allow_zero(1'b1)
            ) u_low_shape (
                .i_value(slice_tiles[p_slice_bits-1:0]),
                .o_valid(low_shape_valid)
            );
            assign low_exceeds_reuse      = slice_tiles[p_slice_bits-1:0] > reuse_rows[p_slice_bits-1:0];
            assign incoming_slice_invalid = !(&high_zero_groups) || !low_shape_valid || low_exceeds_reuse;
        end else begin : g_full_slice_check
            logic incoming_slice_oversized;
            logic slice_shape_o_valid;
            assign incoming_slice_oversized = (reuse_rows < slice_tiles);
            onehot_check #(.p_width(32), .p_allow_zero(1'b1)) u_slice_shape (
                .i_value(slice_tiles), .o_valid(slice_shape_o_valid)
            );
            assign incoming_slice_invalid = incoming_slice_oversized || !slice_shape_o_valid;
        end
    endgenerate

    // -------------------------------------------------------------------------
    // 准备阶段流水计算（并行比较 + 位宽匹配减一）
    // -------------------------------------------------------------------------
    logic [ROW_COUNT_W-1:0]  prepare_rows;
    logic [PART_MATH_W-1:0]  prepare_rows_last;
    logic [ROW_PART_W:0]     prepare_part_quotient;
    logic [ROW_PART_W:0]     prepare_part_rounded;
    logic [TILE_W:0]         prepare_remaining_columns;
    logic [ROW_PART_W:0]     prepare_parts;
    logic [ROW_PART_W:0]     prepare_parts_minus1;
    logic [CAP_W-1:0]        parts_cap, window_cap, remaining_cap, tail_cap;
    logic [CAP_W-1:0]        remaining_tail_cap;
    logic [PRODUCT_W-1:0]    window_product, available_product;
    logic [CAP_W-1:0]        next_target;

    // 并行执行 cfg_rows < stream_rows_remaining 与两路 ROW_COUNT_W 位减一，避免比较到减法串联。
    logic                   cfg_rows_lt_stream;
    logic [ROW_COUNT_W-1:0] cfg_rows_minus1;
    logic [ROW_COUNT_W-1:0] stream_rem_minus1;
    logic [ROW_COUNT_W-1:0] prepare_rows_next;
    logic [PART_MATH_W-1:0] prepare_rows_last_next;

    assign cfg_rows_lt_stream     = (32'(cfg_rows) < stream_rows_remaining);
    assign cfg_rows_minus1        = cfg_rows - ROW_COUNT_W'(1);
    assign stream_rem_minus1      = stream_rows_remaining[ROW_COUNT_W-1:0] - ROW_COUNT_W'(1);
    assign prepare_rows_next      = cfg_rows_lt_stream ? cfg_rows : stream_rows_remaining[ROW_COUNT_W-1:0];
    assign prepare_rows_last_next = cfg_rows_lt_stream ?
        PART_MATH_W'(cfg_rows_minus1) : PART_MATH_W'(stream_rem_minus1);

    generate
        if (SLICE_SHIFT_W >= 3 && PART_MATH_W >= 16) begin : g_fast_part_shift
            logic [PART_MATH_W-1:0] shift_coarse;
            always_comb begin
                case (3'(slice_shift[SLICE_SHIFT_W-1:2]))
                    3'd0: shift_coarse = prepare_rows_last;
                    3'd1: shift_coarse = prepare_rows_last >> 4;
                    3'd2: shift_coarse = prepare_rows_last >> 8;
                    3'd3: shift_coarse = prepare_rows_last >> 12;
                    3'd4: shift_coarse = prepare_rows_last >> 16;
                    3'd5: shift_coarse = prepare_rows_last >> 20;
                    3'd6: shift_coarse = prepare_rows_last >> 24;
                    default: shift_coarse = prepare_rows_last >> 28;
                endcase
            end
            always_comb begin
                case (slice_shift[1:0])
                    2'd0: prepare_part_quotient = (ROW_PART_W + 1)'(shift_coarse);
                    2'd1: prepare_part_quotient = (ROW_PART_W + 1)'(shift_coarse >> 1);
                    2'd2: prepare_part_quotient = (ROW_PART_W + 1)'(shift_coarse >> 2);
                    default: prepare_part_quotient = (ROW_PART_W + 1)'(shift_coarse >> 3);
                endcase
            end
        end else begin : g_plain_part_shift
            assign prepare_part_quotient = (ROW_PART_W + 1)'(prepare_rows_last >> slice_shift);
        end
    endgenerate

    generate
        if (ROW_PART_W >= 16) begin : g_split_part_round
            logic [15:0]            part_lo_inc;
            logic                   part_lo_carry;
            logic [ROW_PART_W-16:0] part_hi_inc;
            assign part_lo_inc   = prepare_part_quotient[15:0] + 16'd1;
            assign part_lo_carry = &prepare_part_quotient[15:0];
            assign part_hi_inc   = prepare_part_quotient[ROW_PART_W:16] + (ROW_PART_W - 15)'(1);
            assign prepare_part_rounded = {
                part_lo_carry ? part_hi_inc : prepare_part_quotient[ROW_PART_W:16],
                part_lo_inc
            };
        end else begin : g_plain_part_round
            assign prepare_part_rounded = prepare_part_quotient + (ROW_PART_W + 1)'(1);
        end
    endgenerate

    // 边界限幅判断（2 的幂次帧数采用高位或归约，通用配置采用 33 位比较避免 64 位宽比较器）。
    logic parts_ge_fc, window_ge_fc, rem_gt_fc, tail_ge_fc;
    logic row_group_eq;

    parallel_equal #(.p_width(32)) u_row_group_eq (
        .i_a(stream_rows_remaining),
        .i_b(32'(current_rows)),
        .o_equal(row_group_eq)
    );

    generate
        if (FRAME_COUNT == (1 << (CAP_W - 1))) begin : g_pow2_fc_cmp
            if (ROW_PART_W >= CAP_W - 1) begin : g_parts_ge_fc
                assign parts_ge_fc = |prepare_parts[ROW_PART_W : CAP_W - 1];
            end else begin : g_parts_lt_fc
                assign parts_ge_fc = 1'b0;
            end
            assign window_ge_fc = cfg_window[CAP_W - 1];
            if (TILE_W >= CAP_W) begin : g_rem_gt_fc
                assign rem_gt_fc = (|prepare_remaining_columns[TILE_W : CAP_W]) ||
                                   (prepare_remaining_columns[CAP_W - 1] && (|prepare_remaining_columns[CAP_W - 2 : 0]));
            end else begin : g_rem_gt_fc_fallback
                assign rem_gt_fc = (33'(prepare_remaining_columns) > 33'(FRAME_COUNT));
            end
        end else begin : g_general_fc_cmp
            assign parts_ge_fc  = (33'(prepare_parts) >= 33'(FRAME_COUNT));
            assign window_ge_fc = (cfg_window >= CAP_W'(FRAME_COUNT));
            assign rem_gt_fc    = (33'(prepare_remaining_columns) > 33'(FRAME_COUNT));
        end

        if (FRAME_COUNT == (1 << (CAP_W - 1)) && ROW_PART_W >= 16) begin : g_fast_tail_cmp
            logic [16:0]            tail_lo_sub;
            logic [ROW_PART_W-16:0] tail_hi_sub0;
            logic [ROW_PART_W-16:0] tail_hi_sub1;
            logic                   tail_lo_ge_fc;
            logic                   tail_hi_nz0;
            logic                   tail_hi_nz1;
            assign tail_lo_sub        = {1'b0, prepare_parts[15:0]} - {1'b0, next_row_part[15:0]};
            assign tail_hi_sub0       = prepare_parts[ROW_PART_W:16] - next_row_part[ROW_PART_W:16];
            assign tail_hi_sub1       = prepare_parts[ROW_PART_W:16] - next_row_part[ROW_PART_W:16] - (ROW_PART_W - 15)'(1);
            assign tail_lo_ge_fc      = |tail_lo_sub[15 : CAP_W - 1];
            assign tail_hi_nz0        = |tail_hi_sub0;
            assign tail_hi_nz1        = |tail_hi_sub1;
            assign tail_ge_fc         = tail_lo_ge_fc || (tail_lo_sub[16] ? tail_hi_nz1 : tail_hi_nz0);
            assign remaining_tail_cap = tail_lo_sub[CAP_W-1:0];
        end else begin : g_plain_tail_cmp
            wire [ROW_PART_W:0] remaining_tail = prepare_parts - next_row_part;
            if (FRAME_COUNT == (1 << (CAP_W - 1))) begin : g_pow2_tail
                if (ROW_PART_W >= CAP_W - 1) begin : g_tail_ge
                    assign tail_ge_fc = |remaining_tail[ROW_PART_W : CAP_W - 1];
                end else begin : g_tail_lt
                    assign tail_ge_fc = 1'b0;
                end
            end else begin : g_gen_tail
                assign tail_ge_fc = (33'(remaining_tail) >= 33'(FRAME_COUNT));
            end
            assign remaining_tail_cap = CAP_W'(remaining_tail);
        end
    endgenerate

    always_ff @(posedge clk) begin
        if (phase == PREPARING) begin
            prepare_rows              <= prepare_rows_next;
            prepare_rows_last       <= prepare_rows_last_next;
            prepare_remaining_columns <= remaining_columns;
            if (!sliced) begin
                prepare_parts        <= (ROW_PART_W + 1)'(1);
                prepare_parts_minus1 <= '0;
            end
        end
        if (phase == PREPARE_PARTS) begin
            prepare_parts        <= sliced ? prepare_part_rounded  : (ROW_PART_W + 1)'(1);
            prepare_parts_minus1 <= sliced ? prepare_part_quotient : '0;
        end
        if (phase == PREPARE_CAPS) begin
            next_stream_rows_remaining <= stream_remaining_o_sum;
            row_group_complete         <= row_group_eq;
            parts_cap     <= parts_ge_fc  ? CAP_W'(FRAME_COUNT) : CAP_W'(prepare_parts);
            window_cap    <= window_ge_fc ? CAP_W'(FRAME_COUNT) : CAP_W'(cfg_window);
            remaining_cap <= rem_gt_fc    ? CAP_W'(FRAME_COUNT) : (CAP_W'(prepare_remaining_columns) - CAP_W'(1));
            tail_cap      <= tail_ge_fc   ? CAP_W'(FRAME_COUNT) : remaining_tail_cap;
        end
        if (phase == PREPARE_PRODUCTS) begin
            window_product    <= PRODUCT_W'(window_cap) * PRODUCT_W'(parts_cap);
            available_product <= PRODUCT_W'(remaining_cap) * PRODUCT_W'(parts_cap) + PRODUCT_W'(tail_cap);
        end
    end

    always_comb begin
        next_target = CAP_W'(FRAME_COUNT);
        if (window_product < PRODUCT_W'(next_target))    next_target = CAP_W'(window_product);
        if (available_product < PRODUCT_W'(next_target)) next_target = CAP_W'(available_product);
    end

    // -------------------------------------------------------------------------
    // 列分块数计算与剩余列数减法
    // -------------------------------------------------------------------------
    generate
        if (SHIFT == 0) begin : g_single_column
            assign incoming_column_tiles = (TILE_W + 1)'(stationary_rows);
        end else begin : g_column_tiles
            logic [TILE_W:0] column_quotient, column_rounded;
            logic            column_round_up;
            assign column_quotient = (TILE_W + 1)'(stationary_rows >> SHIFT);
            assign column_round_up = |stationary_rows[SHIFT-1:0];

            assign column_rounded = column_quotient + (TILE_W + 1)'(column_round_up);
            assign incoming_column_tiles = (stationary_rows == 32'd0) ?
                ((TILE_W + 1)'(1) << TILE_W) : column_rounded;
        end
    endgenerate

    assign current_rows = prepare_rows;

    assign remaining_columns = column_tiles - next_column_tile;
    assign group_parts       = prepare_parts;
    assign reserve_rows      = (cfg_slice_rows < current_rows) ? 32'(cfg_slice_rows) : 32'(current_rows);
    assign ready             = (phase == IDLE);
    assign done_valid        = (phase == COMPLETE);

    // -------------------------------------------------------------------------
    // 候选帧筛选与并行优先级编码
    // -------------------------------------------------------------------------
    always_comb begin
        for (int unsigned frame_index = 0; frame_index < FRAME_COUNT; frame_index++) begin
            candidate_live_after[frame_index] = (active_id == ID_W'(frame_index)) ? !active_final : live[frame_index];
            candidate_open_after[frame_index] = active_init ? ((ID_W + 1)'(frame_index) < opened_after_init) : frame_open[frame_index];
        end
    end

    assign candidate_after_exists = |candidate_after_cursor;
    ps_scheduler_priority #(.p_frames(FRAME_COUNT), .p_id_width(ID_W)) u_eligible_priority (
        .i_eligible(candidate_eligible), .o_id(eligible_first_id)
    );
    ps_scheduler_priority #(.p_frames(FRAME_COUNT), .p_id_width(ID_W)) u_after_priority (
        .i_eligible(candidate_after_cursor), .o_id(after_first_id)
    );

    always_comb begin
        for (int unsigned i = 0; i < FRAME_COUNT; i++) begin
            candidate_eligible[i]     = live[i] && frame_open[i];
            candidate_after_cursor[i] = candidate_eligible[i] && cursor_mask[i];
        end
    end

    assign scan_open_candidate      = ID_W'(opened) & {ID_W{phase == OPENING}};
    assign scan_protected_candidate = protected_id  & {ID_W{phase == DRAINING && protected_valid}};
    assign scan_after_candidate     = after_first_id    & {ID_W{phase == SWEEPING && candidate_after_exists}};
    assign scan_wrap_candidate      = eligible_first_id & {ID_W{phase == SWEEPING && !candidate_after_exists}};
    assign scanned_id               = scan_open_candidate | scan_protected_candidate |
                                      scan_after_candidate | scan_wrap_candidate;

    always_comb begin
        initial_slice_shift = '0;
        for (int unsigned bit_index = 0; bit_index < ROW_COUNT_W - SHIFT; bit_index++) begin
            if (slice_tiles[bit_index]) begin
                initial_slice_shift |= SLICE_SHIFT_W'(SHIFT + bit_index);
            end
        end
        if (slice_tiles == 32'd0) begin
            initial_slice_shift = SLICE_SHIFT_W'(SHIFT);
        end
        initial_slice_rows = (slice_tiles == 32'd0) ? ROW_COUNT_W'(reuse_rows << SHIFT) : ROW_COUNT_W'(slice_tiles << SHIFT);

        candidate_found = 1'b0;
        candidate_id    = selected_id_q;
        candidate_init  = selected_init_q;

        if (phase == OPENING) begin
            candidate_found = (opened < target);
        end else if (phase == DRAINING && protected_valid) begin
            candidate_found = 1'b1;
        end else if (phase == SWEEPING) begin
            candidate_found = candidate_exists;
        end

        candidate_row    = shared_row_sum;
        candidate_rows   = candidate_init ?
            ((cfg_slice_rows < selected_slice_remaining) ? cfg_slice_rows : selected_slice_remaining) :
            selected_rows;
        candidate_q_tile      = candidate_init ? '0 : frame_k[candidate_id];
        candidate_column_tile = candidate_init ? TILE_W'(next_column_tile) : selected_column;
        candidate_final       = candidate_final_match;
        candidate_cols        = (candidate_column_tile == final_column0_tile) ? final_column_count : (SHIFT + 1)'(SIZE);
        candidate_k           = candidate_final ? final_k_count : (SHIFT + 1)'(SIZE);

        command_valid_int = command_buffer_valid && !command_active_int;
        frame_id_int      = command_buffer_id;
        frame_init_int    = command_buffer_init;
        p0_int            = command_buffer_row;
        rows_int          = 32'(command_buffer_rows);
        q0_int            = 32'(command_buffer_q_tile) << SHIFT;
        column0_int       = (command_active_int ? 32'(active_column_tile) : 32'(command_buffer_column_tile)) << SHIFT;
        cols_int          = 32'(command_buffer_cols);
        count_k_int       = 32'(command_buffer_k);
        frame_final_int   = command_buffer_final;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            command_buffer_valid <= 1'b0;
        end else if (command_valid_int && (command_ready || command_pressure)) begin
            command_buffer_valid <= 1'b0;
        end else if (!command_active_int && !command_buffer_valid && candidate_ready) begin
            command_buffer_valid <= 1'b1;
        end
    end

    always_ff @(posedge clk) begin
        if (!command_active_int && !command_buffer_valid && candidate_ready) begin
            command_buffer_recoverable <= !candidate_final && protected_valid && live[protected_id] &&
                (protected_id != candidate_id) && ((phase == OPENING) || (phase == SWEEPING));
            command_buffer_opening <= (phase == OPENING);
            command_buffer_id      <= candidate_id;
            command_buffer_init    <= candidate_init;
            command_buffer_final   <= candidate_final;
            command_buffer_row     <= candidate_row;
            command_buffer_rows    <= candidate_rows;
            command_buffer_q_tile      <= candidate_q_tile;
            command_buffer_column_tile <= candidate_column_tile;
            command_buffer_cols    <= candidate_cols;
            command_buffer_k       <= candidate_k;
        end
    end

    // -------------------------------------------------------------------------
    // 下一帧预读 (Lookahead) 流水线
    // -------------------------------------------------------------------------
    logic [3:0]             prediction_valid;
    logic                   prediction_request, prediction_reads_frame;
    logic [ID_W-1:0]        prediction_frame;
    logic [FRAME_COUNT-1:0] prediction_eligible, prediction_after_start;
    logic [FRAME_COUNT-1:0] prediction_eligible_q, prediction_after_start_q;
    logic [ID_W-1:0]        prediction_eligible_frame, prediction_after_frame;
    logic                   prediction_eligible_is_active, prediction_after_is_active;
    logic                   prediction_is_active;
    logic                   prediction_reads_frame_q [2];
    logic [TILE_W-1:0]      prediction_direct_q, prediction_direct_column;
    logic                   prediction_is_active_q;
    logic [ID_W-1:0]        prediction_frame_q;
    logic [TILE_W-1:0]      prediction_depth_q [3];
    logic [TILE_W-1:0]      prediction_column_q [3];
    logic [TILE_W-1:0]      lookahead_q0_tile_q, lookahead_column_tile_q;
    logic [SHIFT:0]         lookahead_cols_q, lookahead_count_k_q;

    assign lookahead_q0_int      = 32'(lookahead_q0_tile_q) << SHIFT;
    assign lookahead_column_int  = 32'(lookahead_column_tile_q) << SHIFT;
    assign lookahead_cols_int    = 32'(lookahead_cols_q);
    assign lookahead_count_k_int = 32'(lookahead_count_k_q);

    always_comb begin : select_lookahead
        prediction_request       = 1'b0;
        prediction_reads_frame   = 1'b0;
        prediction_eligible      = '0;
        prediction_after_start   = '0;
        prediction_direct_q      = '0;
        prediction_direct_column = '0;
        if (command_active_int) begin
            if (phase == OPENING && (opened_after_init < target)) begin
                prediction_request       = 1'b1;
                prediction_direct_column = next_part_is_last ? TILE_W'(column_after_part) : TILE_W'(next_column_tile);
            end else if (phase == DRAINING && !active_final) begin
                prediction_request       = 1'b1;
                prediction_direct_q      = active_q_next_tile;
                prediction_direct_column = active_column_tile;
            end else begin
                prediction_reads_frame = 1'b1;
                for (int unsigned i = 0; i < FRAME_COUNT; i++) begin
                    prediction_eligible[i] = candidate_live_after[i] &&
                        ((phase == OPENING) ? ((ID_W + 1)'(i) < opened_after_init) : ((ID_W + 1)'(i) < opened));
                    prediction_after_start[i] = prediction_eligible[i] &&
                        ((phase == OPENING) ||
                         ((phase == DRAINING) ? (!resume_valid || ((ID_W + 1)'(i) >= (ID_W + 1)'(resume_id))) :
                          ((active_after_frame == opened) || ((ID_W + 1)'(i) >= active_after_frame))));
                end
                prediction_request = |prediction_eligible;
            end
        end
    end

    ps_scheduler_priority #(.p_frames(FRAME_COUNT), .p_id_width(ID_W)) u_prediction_eligible (
        .i_eligible(prediction_eligible_q), .o_id(prediction_eligible_frame)
    );
    ps_scheduler_priority #(.p_frames(FRAME_COUNT), .p_id_width(ID_W)) u_prediction_after (
        .i_eligible(prediction_after_start_q), .o_id(prediction_after_frame)
    );
    assign prediction_eligible_is_active = (prediction_eligible_frame == active_id);
    assign prediction_after_is_active    = (prediction_after_frame    == active_id);

    assign prediction_frame     = (|prediction_after_start_q) ? prediction_after_frame     : prediction_eligible_frame;
    assign prediction_is_active = (|prediction_after_start_q) ? prediction_after_is_active : prediction_eligible_is_active;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prediction_valid <= '0;
        end else if (!command_active_int || command_complete) begin
            prediction_valid <= '0;
        end else begin
            prediction_valid <= {prediction_valid[2:0], prediction_request};
        end
    end
    assign lookahead_valid = prediction_valid[3] && command_active_int;

    always_ff @(posedge clk) begin
        if (prediction_request) begin
            prediction_eligible_q       <= prediction_eligible;
            prediction_after_start_q    <= prediction_after_start;
            prediction_reads_frame_q[0] <= prediction_reads_frame;
            prediction_depth_q[0]       <= prediction_direct_q;
            prediction_column_q[0]      <= prediction_direct_column;
        end
        if (prediction_valid[0]) begin
            prediction_frame_q          <= prediction_frame;
            prediction_reads_frame_q[1] <= prediction_reads_frame_q[0];
            prediction_is_active_q      <= prediction_is_active;
            prediction_depth_q[1]       <= prediction_depth_q[0];
            prediction_column_q[1]      <= prediction_column_q[0];
        end
        if (prediction_valid[1]) begin
            prediction_depth_q[2] <= prediction_reads_frame_q[1] ?
                (prediction_is_active_q ? active_q_next_tile : frame_k[prediction_frame_q]) :
                prediction_depth_q[1];
            prediction_column_q[2] <= prediction_reads_frame_q[1] ?
                (prediction_is_active_q ? active_column_tile : predicted_column) :
                prediction_column_q[1];
        end
        if (prediction_valid[2]) begin
            lookahead_q0_tile_q     <= prediction_depth_q[2];
            lookahead_column_tile_q <= prediction_column_q[2];
            lookahead_cols_q        <= (prediction_column_q[2] == final_column0_tile) ? final_column_count : (SHIFT + 1)'(SIZE);
            lookahead_count_k_q     <= (prediction_depth_q[2]  == final_q0_tile)      ? final_k_count      : (SHIFT + 1)'(SIZE);
        end
    end

    // -------------------------------------------------------------------------
    // 候选索引寄存与帧元数据存储
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            selected_id_valid <= 1'b0;
        end else if (!candidate_found || command_active_int ||
                     (command_valid_int && (command_ready || command_pressure))) begin
            selected_id_valid <= 1'b0;
        end else if (!selected_id_valid && candidate_found) begin
            selected_id_valid <= 1'b1;
        end
    end

    always_ff @(posedge clk) begin
        if (!command_active_int && !selected_id_valid && candidate_found) begin
            selected_id_q            <= scanned_id;
            selected_init_q          <= (phase == OPENING);
            selected_initial_offset  <= next_slice_offset;
            selected_slice_remaining <= next_slice_remaining;
        end
    end

    assign frame_metadata_i_wr_en   = command_active_int && command_complete && active_init;
    assign frame_metadata_i_wr_addr = active_id;
    assign frame_metadata_i_wr_mask = 1'b1;
    assign frame_metadata_i_wr_data = {
        active_column_tile,
        ROW_PART_W'((active_row - row_base) >> SHIFT),
        active_rows
    };
    assign frame_metadata_i_rd_en[0]   = !command_active_int && !selected_id_valid && candidate_found;
    assign frame_metadata_i_rd_en[1]   = prediction_valid[0];
    assign frame_metadata_i_rd_addr[0] = scanned_id;
    assign frame_metadata_i_rd_addr[1] = prediction_frame;
    assign {selected_column, selected_row_part, selected_rows} = frame_metadata_o_rd_data[0];
    assign predicted_column = frame_metadata_o_rd_data[1][p_metadata_width-1 -: TILE_W];

    regfile #(
        .p_data_width(p_metadata_width), .p_depth(FRAME_COUNT), .p_addr_width(ID_W),
        .p_write_unit(p_metadata_width), .p_read_ports(2), .p_sync_read(1'b1)
    ) u_frame_metadata (
        .clk(clk),
        .i_wr_en(frame_metadata_i_wr_en),
        .i_wr_addr(frame_metadata_i_wr_addr),
        .i_wr_data(frame_metadata_i_wr_data),
        .i_wr_mask(frame_metadata_i_wr_mask),
        .i_rd_en(frame_metadata_i_rd_en),
        .i_rd_addr(frame_metadata_i_rd_addr),
        .o_rd_data(frame_metadata_o_rd_data)
    );

    always_ff @(posedge clk) begin
        next_part_is_last <= next_row_part_is_last;
    end

    always_ff @(posedge clk) begin
        if (phase == IDLE && start) begin
            final_q0_tile      <= TILE_W'(reduction_last >> SHIFT);
            final_column0_tile <= TILE_W'(stationary_rows_last >> SHIFT);
            final_k_count      <= ((reduction & 32'(SIZE - 1)) == 32'd0) ?
                                  (SHIFT + 1)'(SIZE) : (SHIFT + 1)'(reduction & 32'(SIZE - 1));
            final_column_count <= ((stationary_rows & 32'(SIZE - 1)) == 32'd0) ?
                                  (SHIFT + 1)'(SIZE) : (SHIFT + 1)'(stationary_rows & 32'(SIZE - 1));
        end
    end

    // -------------------------------------------------------------------------
    // 主状态机与控制标志（仅保留 FSM/有效位/错误码异步复位，切除数据通路 FDCE）
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase              <= IDLE;
            opened             <= '0;
            target             <= '0;
            cursor_mask        <= '1;
            frame_open         <= '0;
            live               <= '0;
            protected_valid    <= 1'b0;
            resume_valid       <= 1'b0;
            candidate_exists   <= 1'b0;
            command_active_int <= 1'b0;
            err_code_int       <= '0;
        end else begin
            if (phase == IDLE && start) begin
                opened             <= '0;
                cursor_mask        <= '1;
                frame_open         <= '0;
                target             <= '0;
                live               <= '0;
                protected_valid    <= 1'b0;
                resume_valid       <= 1'b0;
                candidate_exists   <= 1'b0;
                command_active_int <= 1'b0;

                if (config_error != 2'b00 || incoming_dimensions_invalid || incoming_reuse_invalid ||
                    incoming_window_invalid || incoming_slice_invalid) begin
                    err_code_int <= (config_error != 2'b00) ? config_error : 2'b01;
                    phase        <= COMPLETE;
                end else begin
                    err_code_int <= '0;
                    phase        <= PREPARING;
                end
            end else if (phase == COMPLETE) begin
                if (done_ready) begin
                    phase <= IDLE;
                end
            end else if (command_active_int && command_complete) begin
                command_active_int <= 1'b0;

                if (active_init) begin
                    opened <= opened_after_init;
                    for (int unsigned frame_index = 0; frame_index < FRAME_COUNT; frame_index++) begin
                        frame_open[frame_index] <= ((ID_W + 1)'(frame_index) < opened_after_init);
                    end
                end
                for (int unsigned frame_index = 0; frame_index < FRAME_COUNT; frame_index++) begin
                    if (active_id == ID_W'(frame_index)) begin
                        live[frame_index] <= !active_final;
                    end
                end
                candidate_exists <= |(candidate_live_after & candidate_open_after);

                if (active_final) begin
                    if (protected_valid && (protected_id == active_id)) begin
                        protected_valid <= 1'b0;
                    end
                end else begin
                    protected_valid <= 1'b1;
                end

                if (phase == OPENING && (opened_after_init == target)) begin
                    phase       <= SWEEPING;
                    cursor_mask <= '1;
                end else if (phase == DRAINING && active_final) begin
                    phase <= SWEEPING;
                    for (int unsigned frame_index = 0; frame_index < FRAME_COUNT; frame_index++) begin
                        cursor_mask[frame_index] <= ((ID_W + 1)'(frame_index) >= (resume_valid ? (ID_W + 1)'(resume_id) : (ID_W + 1)'(0)));
                    end
                    resume_valid <= 1'b0;
                end else if (phase == SWEEPING) begin
                    for (int unsigned frame_index = 0; frame_index < FRAME_COUNT; frame_index++) begin
                        cursor_mask[frame_index] <= ((ID_W + 1)'(frame_index) >= ((active_after_frame == opened) ? (ID_W + 1)'(0) : active_after_frame));
                    end
                end
            end else if (phase == PREPARING) begin
                phase <= sliced ? PREPARE_PARTS : PREPARE_CAPS;
            end else if (phase == PREPARE_PARTS) begin
                phase <= PREPARE_CAPS;
            end else if (phase == PREPARE_CAPS) begin
                phase <= PREPARE_PRODUCTS;
            end else if (phase == PREPARE_PRODUCTS) begin
                phase <= PREPARE_TARGET;
            end else if (phase == PREPARE_TARGET) begin
                target <= next_target;
                phase  <= OPENING;
            end else if (phase == SWEEPING && !command_active_int && !candidate_exists) begin
                opened           <= '0;
                cursor_mask      <= '1;
                frame_open       <= '0;
                protected_valid  <= 1'b0;
                resume_valid     <= 1'b0;
                live             <= '0;
                candidate_exists <= 1'b0;
                if (next_column_tile == column_tiles) begin
                    target <= '0;
                    phase  <= row_group_complete ? COMPLETE : PREPARING;
                end else begin
                    target <= '0;
                    phase  <= PREPARING;
                end
            end else if (command_valid_int && command_pressure) begin
                if (command_buffer_recoverable) begin
                    if (command_buffer_opening) begin
                        target       <= opened;
                        resume_valid <= 1'b0;
                        cursor_mask  <= '1;
                        phase        <= SWEEPING;
                    end else begin
                        resume_valid <= 1'b1;
                        phase        <= DRAINING;
                    end
                end else begin
                    err_code_int <= 2'b10;
                    phase        <= COMPLETE;
                end
            end else if (command_valid_int && command_ready) begin
                command_active_int <= 1'b1;
            end
        end
    end

    // 配置载荷、行列索引与在途命令参数（均先写后读，无异步复位，削减 FDCE 与控制集）
    always_ff @(posedge clk) begin
        if (phase == IDLE && start) begin
            column_tiles          <= incoming_column_tiles;
            cfg_rows              <= ROW_COUNT_W'(reuse_rows << SHIFT);
            cfg_window            <= (ID_W + 1)'(window_frames);
            cfg_slice_rows        <= initial_slice_rows;
            slice_shift           <= initial_slice_shift;
            sliced                <= (slice_tiles != 32'd0);
            row_base              <= '0;
            next_column_tile      <= '0;
            next_row_part         <= '0;
            next_slice_offset_q   <= '0;
            stream_rows_remaining <= stream_rows;
        end else if (phase == COMPLETE) begin
        end else if (command_active_int && command_complete) begin
            if (active_init) begin
                if (next_row_part_is_last) begin
                    next_column_tile    <= column_after_part;
                    next_row_part       <= '0;
                    next_slice_offset_q <= '0;
                end else begin
                    next_row_part       <= next_row_part_inc;
                    next_slice_offset_q <= next_slice_offset_q + cfg_slice_rows;
                end
            end
            if (!active_final) begin
                protected_id <= active_id;
            end
        end else if (phase == PREPARING || phase == PREPARE_PARTS ||
                     phase == PREPARE_CAPS || phase == PREPARE_PRODUCTS ||
                     phase == PREPARE_TARGET) begin
        end else if (phase == SWEEPING && !command_active_int && !candidate_exists) begin
            if (next_column_tile == column_tiles) begin
                row_base              <= row_update_sum;
                stream_rows_remaining <= next_stream_rows_remaining;
                next_column_tile      <= '0;
                next_row_part         <= '0;
                next_slice_offset_q   <= '0;
            end
        end else if (command_valid_int && command_pressure) begin
            if (command_buffer_recoverable && !command_buffer_opening) begin
                resume_id <= command_buffer_id;
            end
        end else if (command_valid_int && command_ready) begin
            active_id          <= command_buffer_id;
            active_init        <= command_buffer_init;
            active_final       <= frame_final_int;
            active_q0_tile     <= command_buffer_q_tile;
            active_column_tile <= command_buffer_column_tile;
            active_row         <= p0_int;
            active_rows        <= command_buffer_rows;
        end
    end

    // 使用 active_q_next_tile 整字回写 frame_k，避免局部自保持写回引发 Vivado [Synth 8-7032]。
    always_ff @(posedge clk) begin
        if (command_active_int && command_complete) begin
            frame_k[active_id] <= active_q_next_tile;
        end
    end

`ifdef NPU_SIM_ASSERT
    logic [31:0] cfg_stream, cfg_reduction;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cfg_stream    <= '0;
            cfg_reduction <= '0;
        end else if (phase == IDLE && start) begin
            cfg_stream    <= stream_rows;
            cfg_reduction <= reduction;
        end
    end
    initial forever @(posedge clk) if (rst_n) begin
        if (command_complete) assert(command_active_int);
        if (command_valid_int && command_ready) begin
            assert(rows_int != 0 && cols_int != 0 && count_k_int != 0);
            assert(q0_int < cfg_reduction && column0_int < (final_column0 + 32'(final_column_count)) && p0_int < cfg_stream);
        end
    end
`endif
endmodule

// ---- Folded from rtl/npu/control/ps_scheduler_priority.sv ----
// =============================================================================
// 模块名: ps_scheduler_priority
// 功能说明:
//   从候选帧有效位向量 i_eligible 中按低位优先（最低有效索引优先）原则
//   编码输出首个可调度帧的编号 o_id；若全零则输出 0。
// 关键结构与时序优化:
//   - 采用 4 位分组并行优先级编码树：第 1 级每 4 位在单级 LUT4 内并行生成组存在
//     标志与组内索引，第 2 级在分组结果间并行合并输出，单路径无冗余 4-state 影子树。
// =============================================================================
module ps_scheduler_priority #(
    parameter int p_frames   = 16,                             // 候选帧总数
    parameter int p_id_width = (p_frames <= 1) ? 1 : $clog2(p_frames) // 帧编号位宽
) (
    input wire [p_frames-1:0]   i_eligible, // 各候选帧的可调度标记（低位优先）
    output wire [p_id_width-1:0] o_id        // 按低位优先顺序选中的候选帧编号
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic [p_id_width-1:0] o_id_int;
    assign o_id = o_id_int;

    localparam int p_group_width = 4;
    localparam int p_groups      = (p_frames + p_group_width - 1) / p_group_width;

    logic [p_groups-1:0]   group_any;
    logic [p_id_width-1:0] group_id [p_groups];
    logic [p_id_width-1:0] tree_id;

    // 第 1 级: 每 4 位并行计算组有效标志和组内最低有效索引（单级 LUT4）
    generate
        for (genvar g = 0; g < p_groups; g++) begin : g_group
            localparam int p_first = g * p_group_width;
            localparam int p_bits  = (p_frames - p_first < p_group_width) ?
                                     (p_frames - p_first) : p_group_width;
            logic [p_bits-1:0] g_vec;
            assign g_vec        = i_eligible[p_first +: p_bits];
            assign group_any[g] = |g_vec;

            always_comb begin
                group_id[g] = p_id_width'(p_first);
                for (int b = p_bits - 1; b >= 0; b--) begin
                    if (g_vec[b]) begin
                        group_id[g] = p_id_width'(p_first + b);
                    end
                end
            end
        end
    endgenerate

    // 第 2 级: 在分组结果间并行选择最低有效组（常见 <=16 帧仅 4 组，2 级 LUT 完成）
    always_comb begin
        tree_id = '0;
        for (int g = p_groups - 1; g >= 0; g--) begin
            if (group_any[g]) begin
                tree_id = group_id[g];
            end
        end
    end

    assign o_id_int = tree_id;
endmodule

`default_nettype wire
