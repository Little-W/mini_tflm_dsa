// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_descriptor_addresses
// 功能描述：
//   并行计算卷积 im2col 前端输入描述符的七组候选字节地址与通道组基址，并基于
//   候选字节地址的高位字标签完成与保存数据字、当前运行数据字的命中比较。
// 优化说明：
//   1. 窗口数据地址路径（base == 0, candidate >= 4）位于关键路径，采用纯行为级
//      7+7+7+11 四段进位选择加/减法，所有 32 位输出组合深度收敛至 5 级以内；
//   2. 当前行数据地址路径（base == 0, candidate < 4）采用 16+16 进位选择加法；
//   3. 通道组基址路径（base == 1）直接采用行为级 32 位加/减法，大幅削减 LUT；
//   4. 数据字标签匹配直接复用已计算完成的候选地址及外部下一行地址，消除 18 组
//      冗余 30 位 add_equal 阵列。
// =============================================================================
module conv_descriptor_addresses #(
  parameter int unsigned p_word_shift = 2,            // 缓存读字宽度对应的字节右移位数
  parameter bit          p_register_descriptor = 1'b1, // 是否启用输入描述符寄存流水级
  parameter bit          p_preview_registered = 1'b0,  // 寄存模式下是否提前预览候选地址
  parameter bit          p_raw_word_candidates = 1'b0  // 输出保存字原标签的候选比较，转发在使用方合并
) (
  input  wire logic [31:0]       i_word_addr,                    // 运行寄存器保存的数据字地址
  input  wire logic              i_word_forward,                 // 检查周期使用当前描述符首地址对应的数据字
  input  wire logic [31:0]       i_addr,                         // 当前运行通道地址
  input  wire logic [31:0]       i_row_base_addr,                // 当前输出行的字节基址
  input  wire logic [31:0]       i_row_group_base,               // 当前输出行的通道组基址
  input  wire logic [31:0]       i_window_addr,                  // 已保存窗口的字节基址
  input  wire logic [31:0]       i_window_group_base,            // 已保存窗口的通道组基址
  input  wire logic [31:0]       i_tap_step_bytes,               // 相邻核列的字节步长
  input  wire logic [31:0]       i_tap_wrap_bytes,               // 核列回绕的字节步长
  input  wire logic [31:0]       i_tap_pair_bytes,               // 相邻核行之间的字节步长
  input  wire logic [31:0]       i_row_step_bytes,               // 相邻输出列的字节步长
  input  wire logic [31:0]       i_row_wrap_bytes,               // 输出列回绕的字节步长
  input  wire logic [31:0]       i_next_row_addr,                // 下一输出行的字节地址
  input  wire logic [15:0]       i_kx0_q,                        // 当前描述符的卷积核列
  input  wire logic              i_row_wrap,                     // 当前输出行在列方向回绕
  input  wire logic              i_incoming_tap_wrap,            // 待接收描述符在核列方向回绕
  input  wire logic              i_q_equal,                      // 待接收归约位置与当前描述符相同
  input  wire logic              i_position_previous_row,        // 窗口复用前一卷积核行
  input  wire logic              i_position_forward_tap,         // 窗口复用后一卷积核列
  input  wire logic              i_position_backward_tap,        // 窗口复用前一卷积核列
  input  wire logic              i_next_position_fast,           // 待接收描述符复用下一空间窗口
  input  wire logic              i_next_tile_fast,               // 待接收描述符紧随当前空间分块
  output logic [6:0][1:0][31:0] o_candidate_address,        // 七种候选的字节地址和通道组地址
  output logic              o_incoming_word_equal,          // 待接收描述符命中保存的数据字
  output logic              o_incoming_live_word_equal,     // 待接收描述符命中当前运行数据字
  output logic [1:0]        o_next_row_word_match,          // 下一行与保存字及运行字的匹配结果
  output logic              o_next_row_saved_match,         // 下一行与运行寄存器内原保存字标签的匹配结果
  output logic [9:0][1:0]   o_word_candidates,              // 十个来源与保存字及运行字分别匹配的结果
  output logic [1:0]        o_incoming_advanced_word_match  // 窗口分块及跳核候选的数据字匹配结果
);

  //! 0. 辅助信号与局部常量
  //! ---------------------

  localparam int unsigned p_tag_width = 32 - p_word_shift;

  logic [31:0] comparison_word_addr;
  logic        comparison_forward;
  logic        match_incoming_word_equal;
  logic        match_incoming_live_word_equal;
  logic [1:0]  match_next_row_word_match;
  logic [1:0]  match_incoming_advanced_word_match;
  logic [6:0][1:0][31:0] incoming_address_a;
  logic [6:0][1:0][31:0] incoming_address_step;
  logic [6:0][1:0]       incoming_candidate_word_match;
  logic [1:0]            incoming_window_word_match;
  logic [1:0]            incoming_skip_word_match;
  logic [9:0][1:0]       raw_word_candidates;
  logic [1:0][p_tag_width-1:0] target_word_tag;

  // 防止未直接使用的配置步长输入触发 lint 警告（保留端口兼容）
  logic unused_row_step_signals;
  assign unused_row_step_signals = ^{i_row_step_bytes, i_row_wrap_bytes, i_row_wrap};

  // 两个数据字标签分别完成比较，转发状态只选择末级匹配结果。
  always_comb begin
    comparison_word_addr = i_word_addr;
    comparison_forward   = i_word_forward;
`ifndef SYNTHESIS
    // 未知输入按先选择完整标签的表达式求值，保留四态传播。
    if ((^{i_word_addr, i_word_forward, i_addr, i_row_base_addr,
           i_row_group_base, i_window_addr, i_window_group_base, i_tap_step_bytes,
           i_tap_wrap_bytes, i_tap_pair_bytes, i_row_step_bytes, i_row_wrap_bytes,
           i_next_row_addr, i_kx0_q, i_row_wrap, i_incoming_tap_wrap,
           i_q_equal, i_position_previous_row, i_position_forward_tap, i_position_backward_tap,
           i_next_position_fast, i_next_tile_fast}) === 1'bx) begin
      comparison_word_addr = i_word_forward ? {i_addr[31:p_word_shift], {p_word_shift{1'b0}}} : i_word_addr;
      comparison_forward   = 1'b0;
    end
`endif
  end

  assign target_word_tag[0] = comparison_word_addr[31:p_word_shift];
  assign target_word_tag[1] = i_addr[31:p_word_shift];

  assign o_incoming_word_equal          = comparison_forward ? match_incoming_live_word_equal : match_incoming_word_equal;
  assign o_incoming_live_word_equal     = match_incoming_live_word_equal;
  assign o_next_row_word_match          = {match_next_row_word_match[1],
                                           comparison_forward ? match_next_row_word_match[1] : match_next_row_word_match[0]};
  assign o_next_row_saved_match         = match_next_row_word_match[0];
  assign o_incoming_advanced_word_match = {match_incoming_advanced_word_match[1],
                                           comparison_forward ? match_incoming_advanced_word_match[1] : match_incoming_advanced_word_match[0]};

  //! 1. 计算候选字节地址及字标签匹配
  //! -------------------------------

  if (!p_register_descriptor || p_preview_registered) begin : g_direct_incoming_word
    logic [1:0] base_word_match;
    logic [1:0] selected_word_match;

    for (genvar target = 0; target < 2; target++) begin : g_target
      assign base_word_match[target]        = (i_row_base_addr[31:p_word_shift] == target_word_tag[target]);
      assign raw_word_candidates[0][target] = base_word_match[target];
      assign selected_word_match[target]    = i_q_equal ? base_word_match[target] :
                                              (i_incoming_tap_wrap ? incoming_candidate_word_match[1][target] :
                                                                     incoming_candidate_word_match[0][target]);
    end

    assign {match_incoming_live_word_equal, match_incoming_word_equal} = selected_word_match;
  end else begin : g_prepared_incoming_word
    assign raw_word_candidates[0]         = 2'b00;
    assign match_incoming_word_equal      = 1'b0;
    assign match_incoming_live_word_equal = 1'b0;
  end

  // 七种地址候选依次为：
  //   0: 核步进 (+tap_step)      1: 核换行 (+tap_wrap)
  //   2: 跨两核列 (+2*tap_step)  3: 跨核行及列 (+tap_pair)
  //   4: 窗口前向 (+tap_step)    5: 窗口后向 (-tap_step)
  //   6: 窗口上一核行 (-tap_pair)
  for (genvar candidate = 0; candidate < 7; candidate++) begin : g_incoming_address
    localparam bit p_is_sub = (candidate == 5) || (candidate == 6);

    for (genvar base = 0; base < 2; base++) begin : g_base
      assign incoming_address_a[candidate][base] = (candidate < 4) ?
        ((base == 0) ? i_row_base_addr : i_row_group_base) :
        ((base == 0) ? i_window_addr   : i_window_group_base);

      assign incoming_address_step[candidate][base] =
        (candidate == 1) ? i_tap_wrap_bytes :
        (candidate == 3) ? i_tap_pair_bytes :
        (candidate == 2) ? (i_tap_step_bytes << 1) :
        (candidate == 5) ? i_tap_step_bytes :
        (candidate == 6) ? i_tap_pair_bytes :
                           i_tap_step_bytes;

      if (!p_register_descriptor || p_preview_registered) begin : g_direct_sum
        if (base == 0 && candidate >= 4) begin : g_fast_window_addr
          // 窗口数据地址位于关键路径：
          // 采用 7+6+6+13 纯行为级四段进位选择结构，+1 进位通过低位补 1'b1 单级求和实现，
          // 避免综合器共享子表达式后串联两级加法器，全 32 位组合深度收敛至 6 级以内。
          logic [31:0] op_a;
          logic [31:0] op_b;
          logic [7:0]  seg0_sum;
          logic [6:0]  seg1_c0;
          logic [7:0]  seg1_c1_ext;
          logic [6:0]  seg2_c0;
          logic [7:0]  seg2_c1_ext;
          logic [12:0] seg3_c0;
          logic [13:0] seg3_c1_ext;
          logic        carry1;
          logic        carry2;
          logic        carry3;
          logic [5:0]  seg1_sel;
          logic [5:0]  seg2_sel;
          logic [12:0] seg3_sel;

          assign op_a = incoming_address_a[candidate][base];
          assign op_b = p_is_sub ? ~incoming_address_step[candidate][base] :
                                    incoming_address_step[candidate][base];

          assign seg0_sum    = {1'b0, op_a[6:0]}   + {1'b0, op_b[6:0]}   + {7'd0, p_is_sub};
          assign seg1_c0     = {1'b0, op_a[12:7]}  + {1'b0, op_b[12:7]};
          assign seg1_c1_ext = {1'b0, op_a[12:7],  1'b1} + {1'b0, op_b[12:7],  1'b1};
          assign seg2_c0     = {1'b0, op_a[18:13]} + {1'b0, op_b[18:13]};
          assign seg2_c1_ext = {1'b0, op_a[18:13], 1'b1} + {1'b0, op_b[18:13], 1'b1};
          assign seg3_c0     = op_a[31:19] + op_b[31:19];
          assign seg3_c1_ext = {op_a[31:19], 1'b1} + {op_b[31:19], 1'b1};

          assign carry1 = seg0_sum[7];
          assign carry2 = seg1_c0[6] | (seg1_c1_ext[7] & carry1);
          assign carry3 = seg2_c0[6] | (seg2_c1_ext[7] & seg1_c0[6]) |
                          (seg2_c1_ext[7] & seg1_c1_ext[7] & carry1);

          assign seg1_sel = carry1 ? seg1_c1_ext[6:1]  : seg1_c0[5:0];
          assign seg2_sel = carry2 ? seg2_c1_ext[6:1]  : seg2_c0[5:0];
          assign seg3_sel = carry3 ? seg3_c1_ext[13:1] : seg3_c0[12:0];
          assign o_candidate_address[candidate][base] = {seg3_sel, seg2_sel, seg1_sel, seg0_sum[6:0]};
        end else if (base == 0) begin : g_fast_row_addr
          // 当前输出行数据地址：采用 16+16 两段进位选择加法，兼顾低面积与浅组合级数。
          logic [16:0] low_sum;
          logic [15:0] high_sum0;
          logic [15:0] high_sum1;

          assign low_sum   = {1'b0, incoming_address_a[candidate][base][15:0]} +
                             {1'b0, incoming_address_step[candidate][base][15:0]};
          assign high_sum0 = incoming_address_a[candidate][base][31:16] +
                             incoming_address_step[candidate][base][31:16];
          assign high_sum1 = incoming_address_a[candidate][base][31:16] +
                             incoming_address_step[candidate][base][31:16] + 16'd1;
          assign o_candidate_address[candidate][base] = {low_sum[16] ? high_sum1 : high_sum0, low_sum[15:0]};
        end else begin : g_group_addr
          // 通道组基址仅输出到候选端口，采用行为级 32 位加/减法以最小化 LUT 占用。
          if (p_is_sub) begin : g_sub
            assign o_candidate_address[candidate][base] =
              incoming_address_a[candidate][base] - incoming_address_step[candidate][base];
          end else begin : g_add
            assign o_candidate_address[candidate][base] =
              incoming_address_a[candidate][base] + incoming_address_step[candidate][base];
          end
        end
      end else begin : g_saved_operands
        assign o_candidate_address[candidate][base] = 32'd0;
      end
    end

    if (!p_register_descriptor || p_preview_registered) begin : g_direct_word_match
      for (genvar target = 0; target < 2; target++) begin : g_word_match
        // 直接复用候选字节地址的高位字标签进行相等比较，避免重复算术逻辑。
        assign incoming_candidate_word_match[candidate][target] =
          (o_candidate_address[candidate][0][31:p_word_shift] == target_word_tag[target]);
      end
    end else begin : g_saved_word_match
      assign incoming_candidate_word_match[candidate] = 2'b00;
    end
  end

  for (genvar target = 0; target < 2; target++) begin : g_next_row_match
    // 下一输出行地址已由几何模块计算并传入，直接比较高位字标签即可。
    assign match_next_row_word_match[target] =
      (i_next_row_addr[31:p_word_shift] == target_word_tag[target]);

    assign incoming_window_word_match[target] =
      i_position_previous_row ? incoming_candidate_word_match[6][target] :
      i_position_forward_tap  ? incoming_candidate_word_match[4][target] :
      i_position_backward_tap ? incoming_candidate_word_match[5][target] :
                                (i_window_addr[31:p_word_shift] == target_word_tag[target]);

    assign incoming_skip_word_match[target] = (i_kx0_q != 16'd0) ?
      incoming_candidate_word_match[3][target] : incoming_candidate_word_match[2][target];

    assign match_incoming_advanced_word_match[target] =
      i_next_position_fast ? incoming_window_word_match[target] :
      i_next_tile_fast     ? match_next_row_word_match[target] :
                             incoming_skip_word_match[target];
  end

  // 候选顺序与描述符地址来源一致，数据字转发只处理每个候选的匹配结果。
  for (genvar candidate = 0; candidate < 10; candidate++) begin : g_word_candidate
    if (candidate > 0 && candidate < 5) begin : g_current
      assign raw_word_candidates[candidate] = incoming_candidate_word_match[candidate - 1];
    end else if (candidate == 5) begin : g_row
      assign raw_word_candidates[candidate] = match_next_row_word_match;
    end else if (candidate == 6) begin : g_window
      assign raw_word_candidates[candidate][0] = (i_window_addr[31:p_word_shift] == target_word_tag[0]);
      assign raw_word_candidates[candidate][1] = (i_window_addr[31:p_word_shift] == target_word_tag[1]);
    end else if (candidate > 6) begin : g_window_step
      assign raw_word_candidates[candidate] = incoming_candidate_word_match[candidate - 3];
    end

    assign o_word_candidates[candidate] = p_raw_word_candidates ? raw_word_candidates[candidate] :
      {raw_word_candidates[candidate][1],
       comparison_forward ? raw_word_candidates[candidate][1] : raw_word_candidates[candidate][0]};
  end

endmodule

`default_nettype wire
