// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: ps_window_scheduler
// 功能说明:
//   部分和 (Partial-Sum) 物理输出帧窗口调度器。负责根据矩阵任务尺寸、窗口帧数、
//   复用行数与切片块数，动态调度物理部分和槽位，跟踪每一帧沿归约维度的执行进度，
//   处理存储背压恢复（提早排空保护帧）并提前生成下一帧预读参数 (lookahead)。
// 关键流水与时序优化:
//   - 准备阶段 (PREPARING -> PREPARE_PARTS -> PREPARE_CAPS -> PREPARE_PRODUCTS -> PREPARE_TARGET):
//     并行计算行数比较与减一（避免最小化与减法串联），并通过 5 段进位选择加减法与
//     4 位分组并行增量器压缩关键路径。
//   - 执行与扫描阶段 (OPENING / SWEEPING / DRAINING):
//     采用 4 位分组并行优先级编码器 (ps_scheduler_priority) 与并行比较器，将
//     next_row_part 递增判末、行地址共享加法、切片余量计算与帧资格判断的组合深度
//     压缩至 9 级以内，同时精简冗余比较器与前缀树以降低 LUT 占用。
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
    input wire [31:0] slice_tiles = 32'd0,                                 // 单条帧命令沿流式行方向处理的矩阵块数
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
    // 可复用低深度组合算术辅助函数（纯行为级，无原语例化）
    // -------------------------------------------------------------------------

    // 5 段（4×7 位 + 1×4 位）进位选择 32 位加法器，每段仅需 2 级 CARRY4，用于压缩关键减法深度。
    function automatic logic [31:0] fast_add32_5seg(
        input logic [31:0] a,
        input logic [31:0] b,
        input logic        cin
    );
        logic [6:0] s0_0, s0_1, s1_1, s0_2, s1_2, s0_3, s1_3;
        logic [3:0] s0_4, s1_4;
        logic       c0_0, c0_1, c1_1, c0_2, c1_2, c0_3, c1_3;
        logic [8:0] t0, t1, t2, t3;
        logic [4:0] t4;
        logic       cin1, cin2, cin3, cin4;
        begin
            t0   = {1'b0, a[6:0], cin} + {1'b0, b[6:0], cin};
            c0_0 = t0[8]; s0_0 = t0[7:1];

            {c0_1, s0_1} = {1'b0, a[13:7]}  + {1'b0, b[13:7]};
            t1           = {1'b0, a[13:7],  1'b1} + {1'b0, b[13:7],  1'b1};
            c1_1 = t1[8]; s1_1 = t1[7:1];

            {c0_2, s0_2} = {1'b0, a[20:14]} + {1'b0, b[20:14]};
            t2           = {1'b0, a[20:14], 1'b1} + {1'b0, b[20:14], 1'b1};
            c1_2 = t2[8]; s1_2 = t2[7:1];

            {c0_3, s0_3} = {1'b0, a[27:21]} + {1'b0, b[27:21]};
            t3           = {1'b0, a[27:21], 1'b1} + {1'b0, b[27:21], 1'b1};
            c1_3 = t3[8]; s1_3 = t3[7:1];

            s0_4 = a[31:28] + b[31:28];
            t4   = {a[31:28], 1'b1} + {b[31:28], 1'b1};
            s1_4 = t4[4:1];

            cin1 = c0_0;
            cin2 = c0_1 | (c1_1 & c0_0);
            cin3 = c0_2 | (c1_2 & c0_1) | (c1_2 & c1_1 & c0_0);
            cin4 = c0_3 | (c1_3 & c0_2) | (c1_3 & c1_2 & c0_1) | (c1_3 & c1_2 & c1_1 & c0_0);

            fast_add32_5seg = {
                cin4 ? s1_4 : s0_4,
                cin3 ? s1_3 : s0_3,
                cin2 ? s1_2 : s0_2,
                cin1 ? s1_1 : s0_1,
                s0_0
            };
        end
    endfunction

    // 2 段（16+16 位）进位选择 32 位加法器，用于非最关键路径以节省 LUT。
    function automatic logic [31:0] fast_add32_2seg(
        input logic [31:0] a,
        input logic [31:0] b,
        input logic        cin
    );
        logic [17:0] t_lo;
        logic [16:0] t_hi1;
        logic [15:0] s_lo, s_hi0, s_hi1;
        logic        c_lo;
        begin
            t_lo  = {1'b0, a[15:0], cin} + {1'b0, b[15:0], cin};
            c_lo  = t_lo[17];
            s_lo  = t_lo[16:1];
            s_hi0 = a[31:16] + b[31:16];
            t_hi1 = {a[31:16], 1'b1} + {b[31:16], 1'b1};
            s_hi1 = t_hi1[16:1];
            fast_add32_2seg = {c_lo ? s_hi1 : s_hi0, s_lo};
        end
    endfunction

    // 无符号 32 位最小值（操作数已寄存，直接综合为低级数进位链比较器以节省 LUT）。
    function automatic logic [31:0] minimum(input logic [31:0] a, input logic [31:0] b);
        begin
            return (a < b) ? a : b;
        end
    endfunction

    // -------------------------------------------------------------------------
    // 配置合法性检查
    // -------------------------------------------------------------------------
    logic incoming_window_oversized;
    logic incoming_reuse_oversized;
    logic incoming_slice_oversized;
    logic unused_slice_equal;
    (* keep = "true" *) logic incoming_dimensions_invalid, incoming_window_invalid;
    (* keep = "true" *) logic incoming_reuse_invalid, incoming_slice_invalid;

    assign incoming_window_oversized = window_frames > 32'(FRAME_COUNT);
    generate
        if (MAX_REUSE_TILES != 0) begin : g_reuse_bound
            assign incoming_reuse_oversized = reuse_rows > 32'(MAX_REUSE_TILES);
        end else begin : g_no_reuse_bound
            assign incoming_reuse_oversized = 1'b0;
        end
    endgenerate

    assign incoming_slice_oversized = (reuse_rows < slice_tiles);
    assign unused_slice_equal       = 1'b0;

    assign incoming_dimensions_invalid = (stream_rows == 32'd0) || (stationary_rows == 32'd0) || (reduction == 32'd0);
    assign incoming_window_invalid     = (window_frames == 32'd0) || incoming_window_oversized;
    assign incoming_reuse_invalid      = (reuse_rows == 32'd0) || ((reuse_rows >> (32 - SHIFT)) != 32'd0) ||
                                         ((MAX_REUSE_TILES != 0) && incoming_reuse_oversized);

    // -------------------------------------------------------------------------
    // 调度状态与算术信号声明
    // -------------------------------------------------------------------------
    logic [ROW_COUNT_W-1:0]   cfg_rows, cfg_slice_rows;
    logic [ID_W:0]            cfg_window;
    logic [31:0]              final_q0, final_column0;
    logic [SHIFT:0]           final_k_count, final_column_count;
    logic [SLICE_SHIFT_W-1:0] slice_shift;
    logic                     sliced;
    logic                     next_part_is_last;
    logic [31:0]              row_base;
    logic [31:0]              stream_rows_remaining, next_stream_rows_remaining;
    logic                     row_group_complete;

    logic [31:0] stream_remaining_o_sum;
    logic [31:0] selected_row_offset, shared_row_sum, row_update_sum;

    logic [TILE_W:0]     next_column_tile, column_after_part;
    logic [ROW_PART_W:0] next_row_part;
    logic [ROW_PART_W:0] next_row_part_inc;
    logic                next_row_part_is_last;
    logic [ID_W:0]       opened, target;
    logic [FRAME_COUNT-1:0] cursor_mask;
    logic [ID_W:0]       opened_after_init;
    logic [ID_W:0]       active_after_frame;
    logic [FRAME_COUNT-1:0] live;
    logic [TILE_W-1:0]   frame_k [FRAME_COUNT];
    logic [TILE_W-1:0]   active_frame_k, frame_k_after_command;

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
    logic [31:0]                       active_q0, active_column, active_row, active_rows;
    logic [31:0]                       active_q_next, reduction_last, stationary_rows_last;

    assign active_q_next        = active_q0 + 32'(SIZE);
    assign reduction_last       = reduction - 32'd1;
    assign stationary_rows_last = stationary_rows - 32'd1;

    logic                              candidate_found;
    logic [ID_W-1:0]                   candidate_id, scanned_id, scanned_reference, selected_id_q;
    (* keep = 1 *) logic [ID_W-1:0]    scan_open_candidate, scan_protected_candidate;
    (* keep = 1 *) logic [ID_W-1:0]    scan_after_candidate, scan_wrap_candidate;
    logic                              selected_id_valid, selected_init_q;
    logic [ROW_COUNT_W-1:0]            selected_initial_offset;
    logic [ROW_COUNT_W-1:0]            selected_slice_remaining;
    logic [31:0]                       initial_row_i_b, stored_row_i_b;
    logic                              candidate_init;
    logic                              command_buffer_valid;
    logic                              command_buffer_recoverable, command_buffer_opening;
    logic [ID_W-1:0]                   command_buffer_id;
    logic                              command_buffer_init, command_buffer_final;
    logic [31:0]                       command_buffer_row, command_buffer_q, command_buffer_column;
    logic [ROW_COUNT_W-1:0]            command_buffer_rows;
    logic [SHIFT:0]                    command_buffer_cols, command_buffer_k;
    logic [31:0]                       candidate_q, candidate_column;
    logic [SHIFT:0]                    candidate_cols, candidate_k;
    logic                              candidate_final;
    logic                              candidate_final_match;
    logic [1:0]                        candidate_final_half;

    for (genvar half_index = 0; half_index < 2; half_index++) begin : g_candidate_final
        parallel_equal #(.p_width(16)) u_compare (
            .i_a(candidate_q[16*half_index +: 16]),
            .i_b(final_q0[16*half_index +: 16]),
            .o_equal(candidate_final_half[half_index])
        );
    end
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
    logic [31:0]            candidate_row, candidate_rows, initial_slice_rows;
    logic [SLICE_SHIFT_W-1:0] initial_slice_shift;

    // -------------------------------------------------------------------------
    // 快速加减法与切片余量计算（5 段进位选择）
    // -------------------------------------------------------------------------
    wire [ROW_COUNT_W-1:0] next_slice_offset = ROW_COUNT_W'(next_row_part) << slice_shift;
    logic [31:0]           next_slice_remaining_32;
    wire [ROW_COUNT_W-1:0] next_slice_remaining = next_slice_remaining_32[ROW_COUNT_W-1:0];

    always_comb begin
        next_slice_remaining_32 = fast_add32_5seg(32'(current_rows), ~32'(next_slice_offset), 1'b1);
`ifndef SYNTHESIS
        case (^{current_rows, next_slice_offset})
            1'b0, 1'b1: begin end
            default:    next_slice_remaining_32 = 32'(current_rows) - 32'(next_slice_offset);
        endcase
`endif
    end

    assign stream_remaining_o_sum = stream_rows_remaining - 32'(current_rows);

    // 帧计数加一仅 ID_W+1 位（常见 5 位），直接映射单级 LUT5，避免 keep 引发串行链。
    assign opened_after_init[0] = ~opened[0];
    for (genvar open_bit = 1; open_bit <= ID_W; open_bit++) begin : g_opened_increment
        assign opened_after_init[open_bit] = opened[open_bit] ^ (&opened[open_bit-1:0]);
    end

    assign active_after_frame[0] = ~active_id[0];
    for (genvar active_bit = 1; active_bit < ID_W; active_bit++) begin : g_active_increment
        assign active_after_frame[active_bit] = active_id[active_bit] ^ (&active_id[active_bit-1:0]);
    end
    assign active_after_frame[ID_W] = &active_id;

    // next_row_part + 1 采用 5 位分组并行递增（保留 6 路组全一节点，将深度压缩至 3 级 LUT）。
    logic [31:0]       next_row_part_32;
    (* keep = 1 *) logic [5:0] nrp_grp_all1;
    logic [6:0]        nrp_grp_cin;
    logic [31:0]       next_row_part_inc_32;
    assign next_row_part_32 = 32'(next_row_part);
    for (genvar g = 0; g < 6; g++) begin : g_nrp_all1
        assign nrp_grp_all1[g] = &next_row_part_32[5*g +: 5];
    end
    assign nrp_grp_cin[0] = 1'b1;
    assign nrp_grp_cin[1] = nrp_grp_all1[0];
    assign nrp_grp_cin[2] = &nrp_grp_all1[1:0];
    assign nrp_grp_cin[3] = &nrp_grp_all1[2:0];
    assign nrp_grp_cin[4] = &nrp_grp_all1[3:0];
    assign nrp_grp_cin[5] = &nrp_grp_all1[4:0];
    assign nrp_grp_cin[6] = &nrp_grp_all1[5:0];
    always_comb begin
        for (int g = 0; g < 6; g++) begin
            next_row_part_inc_32[5*g+0] = next_row_part_32[5*g+0] ^ nrp_grp_cin[g];
            next_row_part_inc_32[5*g+1] = next_row_part_32[5*g+1] ^ (next_row_part_32[5*g+0] & nrp_grp_cin[g]);
            next_row_part_inc_32[5*g+2] = next_row_part_32[5*g+2] ^ (&next_row_part_32[5*g +: 2] & nrp_grp_cin[g]);
            next_row_part_inc_32[5*g+3] = next_row_part_32[5*g+3] ^ (&next_row_part_32[5*g +: 3] & nrp_grp_cin[g]);
            next_row_part_inc_32[5*g+4] = next_row_part_32[5*g+4] ^ (&next_row_part_32[5*g +: 4] & nrp_grp_cin[g]);
        end
        next_row_part_inc_32[30] = next_row_part_32[30] ^ nrp_grp_cin[6];
        next_row_part_inc_32[31] = next_row_part_32[31] ^ (next_row_part_32[30] & nrp_grp_cin[6]);
`ifndef SYNTHESIS
        case (^next_row_part)
            1'b0, 1'b1: begin end
            default:    next_row_part_inc_32 = 32'(next_row_part) + 32'd1;
        endcase
`endif
    end
    assign next_row_part_inc = next_row_part_inc_32[ROW_PART_W:0];

    parallel_equal #(.p_width(ROW_PART_W + 1)) u_next_part_last_eq (
        .i_a(next_row_part_inc),
        .i_b(group_parts),
        .o_equal(next_row_part_is_last)
    );

    // 列计数器采用 5 位分组并行递增（消除 8 位进位链串接）。
    logic [31:0]       next_column_tile_32;
    (* keep = 1 *) logic [5:0] col_grp_all1;
    logic [6:0]        col_grp_cin;
    logic [31:0]       column_after_part_32;
    assign next_column_tile_32 = 32'(next_column_tile);
    for (genvar g = 0; g < 6; g++) begin : g_col_all1
        assign col_grp_all1[g] = &next_column_tile_32[5*g +: 5];
    end
    assign col_grp_cin = {&col_grp_all1[5:0], &col_grp_all1[4:0], &col_grp_all1[3:0],
                          &col_grp_all1[2:0], &col_grp_all1[1:0], col_grp_all1[0], 1'b1};
    always_comb begin
        for (int g = 0; g < 6; g++) begin
            column_after_part_32[5*g+0] = next_column_tile_32[5*g+0] ^ col_grp_cin[g];
            column_after_part_32[5*g+1] = next_column_tile_32[5*g+1] ^ (next_column_tile_32[5*g+0] & col_grp_cin[g]);
            column_after_part_32[5*g+2] = next_column_tile_32[5*g+2] ^ (&next_column_tile_32[5*g +: 2] & col_grp_cin[g]);
            column_after_part_32[5*g+3] = next_column_tile_32[5*g+3] ^ (&next_column_tile_32[5*g +: 3] & col_grp_cin[g]);
            column_after_part_32[5*g+4] = next_column_tile_32[5*g+4] ^ (&next_column_tile_32[5*g +: 4] & col_grp_cin[g]);
        end
        column_after_part_32[30] = next_column_tile_32[30] ^ col_grp_cin[6];
        column_after_part_32[31] = next_column_tile_32[31] ^ (next_column_tile_32[30] & col_grp_cin[6]);
`ifndef SYNTHESIS
        case (^next_column_tile)
            1'b0, 1'b1: begin end
            default:    column_after_part_32 = 32'(next_column_tile) + 32'd1;
        endcase
`endif
    end
    assign column_after_part = column_after_part_32[TILE_W:0];

    assign active_frame_k = frame_k[active_id];
    // 两段（低 14 位 + 高位）并行递增，将 RAM32M 读-加-写回环路深度压缩至 <= 7 级。
    localparam int unsigned FK_LO_W = (TILE_W > 14) ? 14 : TILE_W;
    localparam int unsigned FK_HI_W = (TILE_W > 14) ? (TILE_W - 14) : 1;
    logic [FK_LO_W-1:0] fk_lo_inc;
    logic               fk_lo_all1;
    assign fk_lo_inc  = active_frame_k[FK_LO_W-1:0] + FK_LO_W'(1);
    assign fk_lo_all1 = &active_frame_k[FK_LO_W-1:0];
    generate
        if (TILE_W > 14) begin : g_fk_two_seg
            logic [FK_HI_W-1:0] fk_hi_inc;
            assign fk_hi_inc = active_frame_k[TILE_W-1:FK_LO_W] + FK_HI_W'(1);
            assign frame_k_after_command = {
                fk_lo_all1 ? fk_hi_inc : active_frame_k[TILE_W-1:FK_LO_W],
                fk_lo_inc
            };
        end else begin : g_fk_one_seg
            assign frame_k_after_command = fk_lo_inc;
        end
    endgenerate

    // 互斥的行组推进与候选帧行地址共用同一 2 段进位选择加法器。
    assign initial_row_i_b     = 32'(selected_initial_offset);
    assign stored_row_i_b      = 32'(selected_row_part) << SHIFT;
    assign selected_row_offset = (phase == SWEEPING && !candidate_exists) ?
        32'(current_rows) : (selected_init_q ? initial_row_i_b : stored_row_i_b);

    assign shared_row_sum = fast_add32_2seg(row_base, selected_row_offset, 1'b0);

    always_comb begin
        row_update_sum = shared_row_sum;
`ifndef SYNTHESIS
        case (^{row_base, current_rows})
            1'b0, 1'b1: row_update_sum = shared_row_sum;
            default:    row_update_sum = row_base + 32'(current_rows);
        endcase
`endif
    end

    // -------------------------------------------------------------------------
    // 切片独热合法性检查
    // -------------------------------------------------------------------------
    generate
        if (MAX_REUSE_TILES > 0 && MAX_REUSE_TILES < 32'h80000000) begin : g_bounded_slice_check
            localparam int p_slice_bits  = $clog2(MAX_REUSE_TILES + 1);
            localparam int p_high_groups = (32 - p_slice_bits + 5) / 6;
            (* keep = 1 *) logic [p_high_groups-1:0] high_zero_groups;
            logic low_shape_valid;
            logic low_exceeds_reuse;
            logic slice_invalid_binary;

            for (genvar group_index = 0; group_index < p_high_groups; group_index++) begin : g_high_zero
                localparam int p_first = p_slice_bits + 6 * group_index;
                localparam int p_bits  = (32 - p_first < 6) ? (32 - p_first) : 6;
                zero_reduce #(.p_width(p_bits)) u_zero (
                    .i_value(slice_tiles[p_first +: p_bits]),
                    .o_zero(high_zero_groups[group_index])
                );
            end
            (* keep_hierarchy = "yes" *) onehot_check #(
                .p_width(p_slice_bits), .p_allow_zero(1'b1)
            ) u_low_shape (
                .i_value(slice_tiles[p_slice_bits-1:0]),
                .o_valid(low_shape_valid)
            );
            assign low_exceeds_reuse    = slice_tiles[p_slice_bits-1:0] > reuse_rows[p_slice_bits-1:0];
            assign slice_invalid_binary = !(&high_zero_groups) || !low_shape_valid || low_exceeds_reuse;
`ifndef SYNTHESIS
            logic slice_shape_o_valid;
            onehot_check #(.p_width(32), .p_allow_zero(1'b1)) u_slice_shape (
                .i_value(slice_tiles), .o_valid(slice_shape_o_valid)
            );
            always_comb begin
                incoming_slice_invalid = incoming_slice_oversized || !slice_shape_o_valid;
                case (^{slice_tiles, reuse_rows})
                    1'b0, 1'b1: incoming_slice_invalid = slice_invalid_binary;
                    default: ;
                endcase
            end
`else
            assign incoming_slice_invalid = slice_invalid_binary;
`endif
        end else begin : g_full_slice_check
            logic slice_shape_o_valid;
            onehot_check #(.p_width(32), .p_allow_zero(1'b1)) u_slice_shape (
                .i_value(slice_tiles), .o_valid(slice_shape_o_valid)
            );
            assign incoming_slice_invalid = incoming_slice_oversized || !slice_shape_o_valid;
        end
    endgenerate

    // -------------------------------------------------------------------------
    // 准备阶段流水计算（并行比较 + 并行减一 + 进位选择尾数减法）
    // -------------------------------------------------------------------------
    logic [ROW_COUNT_W-1:0]  prepare_rows;
    logic [PART_MATH_W-1:0]  prepare_rows_last;
    logic [PART_MATH_W-1:0]  prepare_part_quotient, prepare_part_rounded;
    logic [TILE_W:0]         prepare_remaining_columns;
    logic [ROW_PART_W:0]     prepare_parts;
    logic [CAP_W-1:0]        parts_cap, window_cap, remaining_cap, tail_cap;
    logic [PRODUCT_W-1:0]    window_product, available_product;
    logic [CAP_W-1:0]        next_target;

    logic [31:0]             remaining_tail_32;
    wire  [ROW_PART_W:0]     remaining_tail = remaining_tail_32[ROW_PART_W:0];

    always_comb begin
        remaining_tail_32 = fast_add32_2seg(32'(prepare_parts), ~32'(next_row_part), 1'b1);
`ifndef SYNTHESIS
        case (^{prepare_parts, next_row_part})
            1'b0, 1'b1: begin end
            default:    remaining_tail_32 = 32'(prepare_parts) - 32'(next_row_part);
        endcase
`endif
    end

    // 并行执行 cfg_rows < stream_rows_remaining 与两路 5 位分组减一，消除比较到减法串行链。
    logic        cfg_rows_lt_stream;
    logic [31:0] cfg_rows_32;
    logic [31:0] cfg_rows_minus1_32;
    logic [31:0] stream_rem_minus1_32;
    logic [ROW_COUNT_W-1:0] prepare_rows_next;
    logic [PART_MATH_W-1:0] prepare_rows_last_next;

    assign cfg_rows_32          = 32'(cfg_rows);
    assign cfg_rows_lt_stream   = (cfg_rows_32 < stream_rows_remaining);
    logic [15:0] stream_rem_lo_m1, stream_rem_hi_m1;
    logic        stream_rem_lo_zero;
    assign cfg_rows_minus1_32   = cfg_rows_32 - 32'd1;
    assign stream_rem_lo_m1     = stream_rows_remaining[15:0] - 16'd1;
    assign stream_rem_hi_m1     = stream_rows_remaining[31:16] - 16'd1;
    assign stream_rem_lo_zero   = (stream_rows_remaining[15:0] == 16'd0);
    assign stream_rem_minus1_32 = {
        stream_rem_lo_zero ? stream_rem_hi_m1 : stream_rows_remaining[31:16],
        stream_rem_lo_m1
    };

    always_comb begin

        prepare_rows_next      = cfg_rows_lt_stream ? cfg_rows : ROW_COUNT_W'(stream_rows_remaining);
        prepare_rows_last_next = cfg_rows_lt_stream ?
            PART_MATH_W'(cfg_rows_minus1_32[ROW_COUNT_W-1:0]) :
            PART_MATH_W'(stream_rem_minus1_32[ROW_COUNT_W-1:0]);
`ifndef SYNTHESIS
        case (^{cfg_rows, stream_rows_remaining})
            1'b0, 1'b1: begin end
            default: begin
                prepare_rows_next      = ROW_COUNT_W'(minimum(32'(cfg_rows), stream_rows_remaining));
                prepare_rows_last_next = PART_MATH_W'(prepare_rows_next) - PART_MATH_W'(1);
            end
        endcase
`endif
    end

    // 切片块数向上取整采用 5 位分组并行加一。
    logic [31:0]       prepare_part_q_32;
    (* keep = 1 *) logic [5:0] ppr_grp_all1;
    logic [6:0]        ppr_grp_cin;
    logic [31:0]       prepare_part_rounded_32;
    assign prepare_part_quotient = prepare_rows_last >> slice_shift;
    assign prepare_part_q_32     = 32'(prepare_part_quotient);
    for (genvar g = 0; g < 6; g++) begin : g_ppr_all1
        assign ppr_grp_all1[g] = &prepare_part_q_32[5*g +: 5];
    end
    assign ppr_grp_cin = {&ppr_grp_all1[5:0], &ppr_grp_all1[4:0], &ppr_grp_all1[3:0],
                          &ppr_grp_all1[2:0], &ppr_grp_all1[1:0], ppr_grp_all1[0], 1'b1};
    always_comb begin
        for (int g = 0; g < 6; g++) begin
            prepare_part_rounded_32[5*g+0] = prepare_part_q_32[5*g+0] ^ ppr_grp_cin[g];
            prepare_part_rounded_32[5*g+1] = prepare_part_q_32[5*g+1] ^ (prepare_part_q_32[5*g+0] & ppr_grp_cin[g]);
            prepare_part_rounded_32[5*g+2] = prepare_part_q_32[5*g+2] ^ (&prepare_part_q_32[5*g +: 2] & ppr_grp_cin[g]);
            prepare_part_rounded_32[5*g+3] = prepare_part_q_32[5*g+3] ^ (&prepare_part_q_32[5*g +: 3] & ppr_grp_cin[g]);
            prepare_part_rounded_32[5*g+4] = prepare_part_q_32[5*g+4] ^ (&prepare_part_q_32[5*g +: 4] & ppr_grp_cin[g]);
        end
        prepare_part_rounded_32[30] = prepare_part_q_32[30] ^ ppr_grp_cin[6];
        prepare_part_rounded_32[31] = prepare_part_q_32[31] ^ (prepare_part_q_32[30] & ppr_grp_cin[6]);
`ifndef SYNTHESIS
        case (^prepare_part_quotient)
            1'b0, 1'b1: begin end
            default:    prepare_part_rounded_32 = 32'(prepare_part_quotient) + 32'd1;
        endcase
`endif
    end
    assign prepare_part_rounded = prepare_part_rounded_32[PART_MATH_W-1:0];

    // 边界限幅判断（避免 64 位宽比较器）。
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
                assign tail_ge_fc  = |remaining_tail[ROW_PART_W : CAP_W - 1];
            end else begin : g_parts_lt_fc
                assign parts_ge_fc = 1'b0;
                assign tail_ge_fc  = 1'b0;
            end
            assign window_ge_fc = cfg_window[CAP_W - 1];
            if (TILE_W >= CAP_W) begin : g_rem_gt_fc
                assign rem_gt_fc = (|prepare_remaining_columns[TILE_W : CAP_W]) ||
                                   (prepare_remaining_columns[CAP_W - 1] && (|prepare_remaining_columns[CAP_W - 2 : 0]));
            end else begin : g_rem_gt_fc_fallback
                assign rem_gt_fc = (64'(prepare_remaining_columns) > 64'(FRAME_COUNT));
            end
        end else begin : g_general_fc_cmp
            assign parts_ge_fc  = (64'(prepare_parts) >= 64'(FRAME_COUNT));
            assign tail_ge_fc   = (64'(remaining_tail) >= 64'(FRAME_COUNT));
            assign window_ge_fc = (64'(cfg_window) >= 64'(FRAME_COUNT));
            assign rem_gt_fc    = (64'(prepare_remaining_columns) > 64'(FRAME_COUNT));
        end
    endgenerate

    always_ff @(posedge clk) begin
        if (phase == PREPARING) begin
            prepare_rows              <= prepare_rows_next;
            prepare_rows_last       <= prepare_rows_last_next;
            prepare_remaining_columns <= remaining_columns;
            if (!sliced) begin
                prepare_parts <= (ROW_PART_W + 1)'(1);
            end
        end
        if (phase == PREPARE_PARTS) begin
            prepare_parts <= sliced ? (ROW_PART_W + 1)'(prepare_part_rounded) : (ROW_PART_W + 1)'(1);
        end
        if (phase == PREPARE_CAPS) begin
            next_stream_rows_remaining <= stream_remaining_o_sum;
            row_group_complete         <= row_group_eq;
            parts_cap     <= parts_ge_fc  ? CAP_W'(FRAME_COUNT) : CAP_W'(prepare_parts);
            window_cap    <= window_ge_fc ? CAP_W'(FRAME_COUNT) : CAP_W'(cfg_window);
            remaining_cap <= rem_gt_fc    ? CAP_W'(FRAME_COUNT) : (CAP_W'(prepare_remaining_columns) - CAP_W'(1));
            tail_cap      <= tail_ge_fc   ? CAP_W'(FRAME_COUNT) : CAP_W'(remaining_tail);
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
    assign reserve_rows      = minimum(32'(cfg_slice_rows), 32'(current_rows));
    assign ready             = (phase == IDLE);
    assign done_valid        = (phase == COMPLETE);

    // -------------------------------------------------------------------------
    // 候选帧筛选与并行优先级编码
    // -------------------------------------------------------------------------
    always_comb begin
        candidate_live_after            = live;
        candidate_live_after[active_id] = !active_final;
        candidate_open_after            = frame_open;
        if (active_init) begin
            for (int unsigned frame_index = 0; frame_index < FRAME_COUNT; frame_index++) begin
                candidate_open_after[frame_index] = (32'(frame_index) < 32'(opened_after_init));
            end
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
        initial_slice_rows = (slice_tiles == 32'd0) ? (reuse_rows << SHIFT) : (slice_tiles << SHIFT);

        candidate_found   = 1'b0;
        candidate_id      = selected_id_q;
        scanned_reference = '0;
        candidate_init    = selected_init_q;

        if (phase == OPENING) begin
            candidate_found   = (opened < target);
            scanned_reference = ID_W'(opened);
        end else if (phase == DRAINING && protected_valid) begin
            candidate_found   = 1'b1;
            scanned_reference = protected_id;
        end else if (phase == SWEEPING) begin
            candidate_found   = candidate_exists;
            scanned_reference = candidate_after_exists ? after_first_id : eligible_first_id;
        end

        scanned_id = scan_open_candidate | scan_protected_candidate |
                     scan_after_candidate | scan_wrap_candidate;
`ifndef SYNTHESIS
        case (^{phase, protected_valid, candidate_after_exists, opened,
                protected_id, after_first_id, eligible_first_id})
            1'b0, 1'b1: begin end
            default:    scanned_id = scanned_reference;
        endcase
`endif

        candidate_row = shared_row_sum;
`ifndef SYNTHESIS
        case (^{row_base, initial_row_i_b, stored_row_i_b, candidate_init})
            1'b0, 1'b1: begin end
            default:    candidate_row = candidate_init ? (row_base + initial_row_i_b) : (row_base + stored_row_i_b);
        endcase
`endif

        candidate_rows   = candidate_init ? minimum(32'(cfg_slice_rows), 32'(selected_slice_remaining)) : 32'(selected_rows);
        candidate_q      = candidate_init ? 32'd0 : (32'(frame_k[candidate_id]) << SHIFT);
        candidate_column = candidate_init ? (32'(next_column_tile) << SHIFT) : (32'(selected_column) << SHIFT);
        candidate_final  = candidate_final_match;
        candidate_cols   = (candidate_column == final_column0) ? final_column_count : (SHIFT + 1)'(SIZE);
        candidate_k      = candidate_final ? final_k_count : (SHIFT + 1)'(SIZE);

        command_valid_int = command_buffer_valid && !command_active_int;
        frame_id_int      = command_buffer_id;
        frame_init_int    = command_buffer_init;
        p0_int            = command_buffer_row;
        rows_int          = 32'(command_buffer_rows);
        q0_int            = command_buffer_q;
        column0_int       = command_active_int ? active_column : command_buffer_column;
        cols_int          = 32'(command_buffer_cols);
        count_k_int       = 32'(command_buffer_k);
        frame_final_int   = command_buffer_final;
`ifndef SYNTHESIS
        if ((^command_active_int) === 1'bx) begin
            frame_id_int    = command_active_int ? active_id    : command_buffer_id;
            frame_init_int  = command_active_int ? active_init  : command_buffer_init;
            p0_int          = command_active_int ? active_row   : command_buffer_row;
            rows_int        = command_active_int ? active_rows  : 32'(command_buffer_rows);
            q0_int          = command_active_int ? active_q0    : command_buffer_q;
            frame_final_int = command_active_int ? active_final : command_buffer_final;
        end
`endif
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
            command_buffer_rows    <= ROW_COUNT_W'(candidate_rows);
            command_buffer_q       <= candidate_q;
            command_buffer_column  <= candidate_column;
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
    logic [FRAME_COUNT-1:0] prediction_selection_q;
    logic [FRAME_COUNT-1:0] prediction_eligible, prediction_after_start;
    logic [FRAME_COUNT-1:0] prediction_eligible_q, prediction_after_start_q;
    logic [ID_W-1:0]        prediction_eligible_frame, prediction_after_frame;
    logic                   prediction_eligible_is_active, prediction_after_is_active;
    logic                   prediction_is_active;
    logic                   prediction_reads_frame_q [2];
    logic [31:0]            prediction_direct_q, prediction_direct_column;
    logic                   prediction_is_active_q;
    logic [ID_W-1:0]        prediction_frame_q;
    logic [31:0]            prediction_depth_q [3];
    logic [31:0]            prediction_column_q [3];

    always_comb begin : select_lookahead
        logic [FRAME_COUNT-1:0] future_live;
        logic [FRAME_COUNT-1:0] future_eligible, future_after_start;
        for (int unsigned i = 0; i < FRAME_COUNT; i++) begin
            future_live[i] = (active_id == ID_W'(i)) ? !active_final : live[i];
        end
        future_eligible          = '0;
        future_after_start       = '0;
        prediction_request       = 1'b0;
        prediction_reads_frame   = 1'b0;
        prediction_eligible      = '0;
        prediction_after_start   = '0;
        prediction_direct_q      = '0;
        prediction_direct_column = '0;
        if (command_active_int) begin
            if (phase == OPENING && (opened_after_init < target)) begin
                prediction_request       = 1'b1;
                prediction_direct_column = 32'(next_part_is_last ? column_after_part : next_column_tile) << SHIFT;
            end else if (phase == DRAINING && !active_final) begin
                prediction_request       = 1'b1;
                prediction_direct_q      = active_q_next;
                prediction_direct_column = active_column;
            end else begin
                prediction_reads_frame = 1'b1;
                for (int unsigned i = 0; i < FRAME_COUNT; i++) begin
                    future_eligible[i] = future_live[i] &&
                        ((phase == OPENING) ? (32'(i) < 32'(opened_after_init)) : (32'(i) < 32'(opened)));
                    future_after_start[i] = future_eligible[i] &&
                        ((phase == OPENING) ||
                         ((phase == DRAINING) ? (!resume_valid || (32'(i) >= 32'(resume_id))) :
                          ((active_after_frame == opened) || (32'(i) >= 32'(active_after_frame)))));
                end
                prediction_request     = |future_eligible;
                prediction_eligible    = future_eligible;
                prediction_after_start = future_after_start;
            end
        end
    end

    assign prediction_selection_q = (|prediction_after_start_q) ?
        prediction_after_start_q : prediction_eligible_q;

    function automatic logic [ID_W-1:0] first_prediction_frame(
        input logic [FRAME_COUNT-1:0] selection
    );
        logic [FRAME_COUNT-1:0] first;
        begin
            first[0] = selection[0];
            for (int frame = 1; frame < FRAME_COUNT; frame++) begin
                first[frame] = selection[frame] && !(|(selection & ((FRAME_COUNT'(1) << frame) - 1'b1)));
            end
            first_prediction_frame = '0;
            for (int frame = 0; frame < FRAME_COUNT; frame++) begin
                first_prediction_frame |= ID_W'(frame) & {ID_W{first[frame]}};
            end
        end
    endfunction

    ps_scheduler_priority #(.p_frames(FRAME_COUNT), .p_id_width(ID_W)) u_prediction_eligible (
        .i_eligible(prediction_eligible_q), .o_id(prediction_eligible_frame)
    );
    ps_scheduler_priority #(.p_frames(FRAME_COUNT), .p_id_width(ID_W)) u_prediction_after (
        .i_eligible(prediction_after_start_q), .o_id(prediction_after_frame)
    );
    assign prediction_eligible_is_active = (prediction_eligible_frame == active_id);
    assign prediction_after_is_active    = (prediction_after_frame    == active_id);

    always_comb begin
        prediction_frame     = (|prediction_after_start_q) ? prediction_after_frame     : prediction_eligible_frame;
        prediction_is_active = (|prediction_after_start_q) ? prediction_after_is_active : prediction_eligible_is_active;
`ifndef SYNTHESIS
        case (^{prediction_eligible_q, prediction_after_start_q})
            1'b0, 1'b1: begin end
            default: begin
                prediction_frame     = first_prediction_frame(prediction_selection_q);
                prediction_is_active = (prediction_frame == active_id);
            end
        endcase
`endif
    end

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
                (prediction_is_active_q ? active_q_next : (32'(frame_k[prediction_frame_q]) << SHIFT)) :
                prediction_depth_q[1];
            prediction_column_q[2] <= prediction_reads_frame_q[1] ?
                (prediction_is_active_q ? active_column : (32'(predicted_column) << SHIFT)) :
                prediction_column_q[1];
        end
        if (prediction_valid[2]) begin
            lookahead_q0_int      <= prediction_depth_q[2];
            lookahead_column_int  <= prediction_column_q[2];
            lookahead_cols_int    <= (prediction_column_q[2] == final_column0) ? 32'(final_column_count) : 32'(SIZE);
            lookahead_count_k_int <= (prediction_depth_q[2]  == final_q0)      ? 32'(final_k_count)      : 32'(SIZE);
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
        TILE_W'(active_column >> SHIFT),
        ROW_PART_W'((active_row - row_base) >> SHIFT),
        ROW_COUNT_W'(active_rows)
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
            final_q0           <= ((reduction_last) >> SHIFT) << SHIFT;
            final_column0      <= ((stationary_rows_last) >> SHIFT) << SHIFT;
            final_k_count      <= ((reduction & 32'(SIZE - 1)) == 32'd0) ?
                                  (SHIFT + 1)'(SIZE) : (SHIFT + 1)'(reduction & 32'(SIZE - 1));
            final_column_count <= ((stationary_rows & 32'(SIZE - 1)) == 32'd0) ?
                                  (SHIFT + 1)'(SIZE) : (SHIFT + 1)'(stationary_rows & 32'(SIZE - 1));
        end
    end

    // -------------------------------------------------------------------------
    // 主状态机与调度寄存器更新
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase                 <= IDLE;
            column_tiles          <= (SHIFT == 0) ? '0 : ((TILE_W + 1)'(1) << TILE_W);
            cfg_rows              <= '0;
            cfg_window            <= '0;
            cfg_slice_rows        <= '0;
            slice_shift           <= SLICE_SHIFT_W'(SHIFT);
            sliced                <= 1'b0;
            row_base              <= '0;
            next_column_tile      <= '0;
            next_row_part         <= '0;
            stream_rows_remaining <= '0;
            opened                <= '0;
            target                <= '0;
            cursor_mask           <= '1;
            frame_open            <= '0;
            live                  <= '0;
            protected_valid       <= 1'b0;
            resume_valid          <= 1'b0;
            candidate_exists      <= 1'b0;
            protected_id          <= '0;
            resume_id             <= '0;
            command_active_int        <= 1'b0;
            active_id             <= '0;
            active_init           <= 1'b0;
            active_final          <= 1'b0;
            active_q0             <= '0;
            active_column         <= '0;
            active_row            <= '0;
            active_rows           <= '0;
            err_code_int              <= '0;
        end else begin
            if (phase == IDLE && start) begin
                column_tiles          <= incoming_column_tiles;
                cfg_rows              <= ROW_COUNT_W'(reuse_rows << SHIFT);
                cfg_window            <= (ID_W + 1)'(window_frames);
                cfg_slice_rows        <= ROW_COUNT_W'(initial_slice_rows);
                slice_shift           <= initial_slice_shift;
                sliced                <= (slice_tiles != 32'd0);
                row_base              <= '0;
                next_column_tile      <= '0;
                next_row_part         <= '0;
                stream_rows_remaining <= stream_rows;
                opened                <= '0;
                cursor_mask           <= '1;
                frame_open            <= '0;
                target                <= '0;
                live                  <= '0;
                protected_valid       <= 1'b0;
                resume_valid          <= 1'b0;
                candidate_exists      <= 1'b0;
                command_active_int        <= 1'b0;

                if (config_error != 2'b00 || incoming_dimensions_invalid || incoming_reuse_invalid ||
                    incoming_window_invalid || incoming_slice_invalid) begin
                    err_code_int <= (config_error != 2'b00) ? config_error : 2'b01;
                    phase    <= COMPLETE;
                end else begin
                    err_code_int <= '0;
                    phase    <= PREPARING;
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
                        frame_open[frame_index] <= (32'(frame_index) < 32'(opened_after_init));
                    end
                    if (next_row_part_is_last) begin
                        next_column_tile <= column_after_part;
                        next_row_part    <= '0;
                    end else begin
                        next_row_part    <= next_row_part_inc;
                    end
                end
                live[active_id]  <= !active_final;
                candidate_exists <= |(candidate_live_after & candidate_open_after);

                if (active_final) begin
                    if (protected_valid && (protected_id == active_id)) begin
                        protected_valid <= 1'b0;
                    end
                end else begin
                    protected_id    <= active_id;
                    protected_valid <= 1'b1;
                end

                if (phase == OPENING && (opened_after_init == target)) begin
                    phase       <= SWEEPING;
                    cursor_mask <= '1;
                end else if (phase == DRAINING && active_final) begin
                    phase <= SWEEPING;
                    for (int unsigned frame_index = 0; frame_index < FRAME_COUNT; frame_index++) begin
                        cursor_mask[frame_index] <= (frame_index >= (resume_valid ? 32'(resume_id) : 32'd0));
                    end
                    resume_valid <= 1'b0;
                end else if (phase == SWEEPING) begin
                    for (int unsigned frame_index = 0; frame_index < FRAME_COUNT; frame_index++) begin
                        cursor_mask[frame_index] <= (frame_index >= ((active_after_frame == opened) ? 32'd0 : 32'(active_after_frame)));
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
                    row_base              <= row_update_sum;
                    stream_rows_remaining <= next_stream_rows_remaining;
                    next_column_tile      <= '0;
                    next_row_part         <= '0;
                    target                <= '0;
                    phase                 <= row_group_complete ? COMPLETE : PREPARING;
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
                        resume_id    <= command_buffer_id;
                        resume_valid <= 1'b1;
                        phase        <= DRAINING;
                    end
                end else begin
                    err_code_int <= 2'b10;
                    phase    <= COMPLETE;
                end
            end else if (command_valid_int && command_ready) begin
                command_active_int <= 1'b1;
                active_id      <= command_buffer_id;
                active_init    <= command_buffer_init;
                active_final   <= frame_final_int;
                active_q0      <= q0_int;
                active_column  <= column0_int;
                active_row     <= p0_int;
                active_rows    <= rows_int;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (command_active_int && command_complete) begin
            frame_k[active_id] <= active_init ? TILE_W'(1) : frame_k_after_command;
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
//   - 采用 4 位分组并行优先级编码树，取代原有的 2 位分组加 keep 串行链：
//     第 1 级每 4 位在单级 LUT4 内并行生成组存在标志与 2 位组内索引；
//     第 2 级针对常见 16 帧配置（4 组）在 1~2 级 LUT 内直接合并输出，
//     将原 8 级串行 LUT2 链（深度 11）压缩至 2~3 级并大幅减少 LUT 占用。
// =============================================================================
module ps_scheduler_priority #(
    parameter int p_frames   = 16,                             // 候选帧总数
    parameter int p_id_width = (p_frames <= 1) ? 1 : $clog2(p_frames) // 帧编号位宽
) (
    input wire [p_frames-1:0]   i_eligible, // 各候选帧的可调度标记（低位优先）
    output wire      [p_id_width-1:0] o_id        // 按低位优先顺序选中的候选帧编号
);
    // 内部 logic 驱动信号，通过连续赋值驱动 output wire 端口。
    logic [p_id_width-1:0] o_id_int;
    assign o_id = o_id_int;

    localparam int p_group_width = 4;
    localparam int p_groups      = (p_frames + p_group_width - 1) / p_group_width;

    logic [p_groups-1:0]   group_any;
    logic [p_id_width-1:0] group_id [p_groups];
    logic [p_id_width-1:0] tree_id;
    logic [p_id_width-1:0] flat_id;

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

    // 仿真下含未知位时保留按位优先传播语义
    always_comb begin
        flat_id = '0;
`ifndef SYNTHESIS
        for (int f = p_frames - 1; f >= 0; f--) begin
            if (i_eligible[f]) begin
                flat_id = p_id_width'(f);
            end
        end
`endif
        o_id_int = tree_id;
`ifndef SYNTHESIS
        case (^i_eligible)
            1'b0, 1'b1: o_id_int = tree_id;
            default:    o_id_int = flat_id;
        endcase
`endif
    end
endmodule

`default_nettype wire
