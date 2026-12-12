`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/dma/cache/prefetch/conv_cache_next_line.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
module conv_cache_next_line #(
  parameter int p_line_shift = 7
) (
  input wire [31:0] i_address,
  output wire [31:0] o_address,
  output wire o_carry
);
  if (p_line_shift > 0) begin : g_byte_offset
    assign o_address[p_line_shift-1:0] = i_address[p_line_shift-1:0];
  end
  assign {o_carry, o_address[31:p_line_shift]} =
    {1'b0, i_address[31:p_line_shift]} + (33 - p_line_shift)'(1);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/prefetch/conv_cache_offer_duplicate.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 模块名称：conv_cache_offer_duplicate
// 模块功能：并行检查当前预取片段和下一片段在缓存与预取队列中的重复标签，输出片段选择与重复标志。
// 时钟与复位：纯组合逻辑模块，无时钟与复位。
// 关键时序优化：
//   1. 标签相等比较复用平衡分组比较模块 `conv_cache_snapshot_equal`，避免长串行比较链；
//   2. 多条目匹配结果采用分层平衡或树归并，将组合逻辑深度由 9 级压缩至 5 级以内。
module conv_cache_offer_duplicate #(
  parameter int p_tag_width = 25,
  parameter int p_entries = 10
) (
  input wire i_fill_active, // 当前存在尚未完成的填充
  input wire [p_tag_width-1:0] i_fill_tag, // 在途填充的完整缓存行标签
  input wire [1:0][p_tag_width-1:0] i_offer_tag, // 当前片段和下一片段的标签
  input wire [1:0][p_entries-1:0] i_valid, // 两个片段各自可参与比较的条目有效位
  input wire [1:0][p_entries-1:0][p_tag_width-1:0] i_tag, // 缓存和预取队列中的条目标签
  input wire i_next_fragment, // 下一片段有效
  output wire o_choose_next, // 当前片段重复时选择下一片段
  output wire o_duplicate // 选中片段已经驻留或正在填充
);

  logic o_duplicate_int;
  logic [1:0] fill_match, duplicate;
  for (genvar fragment = 0; fragment < 2; fragment++) begin : g_fragment
    logic [p_entries-1:0] entry_tag_eq;
    logic [p_entries-1:0] confirmed_match;
    localparam int p_or_groups = (p_entries + 5) / 6;
    logic [p_or_groups-1:0] or_group;

    conv_cache_snapshot_equal #(.p_width(p_tag_width)) u_fill_eq (
      .i_a(i_offer_tag[fragment]), .i_b(i_fill_tag), .o_equal(fill_match[fragment])
    );

    for (genvar entry = 0; entry < p_entries; entry++) begin : g_entry
      conv_cache_snapshot_equal #(.p_width(p_tag_width)) u_entry_eq (
        .i_a(i_offer_tag[fragment]), .i_b(i_tag[fragment][entry]),
        .o_equal(entry_tag_eq[entry])
      );
      // 只有确定有效且标签相等的条目才置位匹配，保持四态条件语义。
      always_comb begin
        confirmed_match[entry] = 1'b0;
        if (i_valid[fragment][entry] && entry_tag_eq[entry])
          confirmed_match[entry] = 1'b1;
      end
    end

    // 按 6 输入分组形成平衡或树，缩短多条目归并深度。
    for (genvar g = 0; g < p_or_groups; g++) begin : g_or_reduce
      localparam int p_first = g * 6;
      localparam int p_cnt = (p_entries - p_first < 6) ? (p_entries - p_first) : 6;
      assign or_group[g] = |confirmed_match[p_first +: p_cnt];
    end
    assign duplicate[fragment] = (i_fill_active && fill_match[fragment]) || (|or_group);
  end

  assign o_choose_next = duplicate[0] && i_next_fragment;
  always_comb begin
    o_duplicate_int = duplicate[0] && (!i_next_fragment || duplicate[1]);
    // 未知控制按过程条件的行为保持当前片段结果。
  end

  assign o_duplicate = o_duplicate_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/prefetch/conv_cache_prefetch_check.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 预取查询的有效条件提前归并，替换发送只在末级使当前查询失效。
module conv_cache_prefetch_check (
  input wire i_configure, // 当前周期接收缓存配置
  input wire i_pending, // 已保存有效的活动预取项
  input wire i_lookup_ready, // 预取标签与组号快照就绪
  input wire i_fill_busy, // 本周期更新填充元数据
  input wire i_fill_set_match, // 填充元数据与预取查询使用同一组
  input wire i_launch, // 本周期开始替换填充
  input wire i_launch_set_match, // 替换填充与预取查询使用同一组
  output wire o_next_checked // 下一周期可以使用保存的预取命中结果
);

  logic o_next_checked_int;
  logic lookup_eligible;
  conv_cache_prefetch_check_ready u_ready (
    .i_pending(i_pending), .i_lookup_ready(i_lookup_ready),
    .i_fill_busy(i_fill_busy), .i_fill_set_match(i_fill_set_match),
    .o_eligible(lookup_eligible)
  );
  always_comb begin
    o_next_checked_int = lookup_eligible && !(i_launch && i_launch_set_match);
    if (i_configure) o_next_checked_int = 1'b0;
  end

  assign o_next_checked = o_next_checked_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/prefetch/conv_cache_prefetch_check_ready.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 活动预取与标签快照先合并，填充数据的同组更新使本次查询结果失效。
module conv_cache_prefetch_check_ready (
  input wire i_pending, // 当前存在有效的活动预取项
  input wire i_lookup_ready, // 预取标签与组号快照就绪
  input wire i_fill_busy, // 本周期更新填充元数据
  input wire i_fill_set_match, // 填充更新与预取查询使用同一组
  output wire o_eligible // 已有快照满足预取命中检查条件
);
  assign o_eligible = i_pending && i_lookup_ready && !(i_fill_busy && i_fill_set_match);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/prefetch/conv_cache_prefetch_epoch_value.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 预取代次分别完成相等比较，请求接收仅选择当前槽位应保存的一位结果。
module conv_cache_prefetch_epoch_value (
  input wire i_push /* 本周期压入预取候选 */, i_fire /* 本周期消费工作请求 */, i_offer_work /* 预取候选与工作请求代次相同 */, i_offer_demand /* 预取候选与缺失请求代次相同 */, i_slot_work /* 当前槽位与工作请求代次相同 */ , // 本周期压入预取候选；本周期消费工作请求；预取候选与工作请求代次相同；预取候选与缺失请求代次相同；当前槽位与工作请求代次相同
  output wire o_value // 更新后的槽位代次匹配结果
);

  logic o_value_int;
  always_comb begin
    o_value_int = i_slot_work;
    if (i_push) o_value_int = i_fire ? i_offer_work : i_offer_demand;
  end

  assign o_value = o_value_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/prefetch/conv_cache_prefetch_priority.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 分别寻找队首以后和整个队列的首个匹配项，再选择循环次序中的第一项。
module conv_cache_prefetch_priority #(
  parameter int p_depth = 8,
  parameter int p_address_width = p_depth <= 1 ? 1 : $clog2(p_depth)
) (
  input wire [p_depth-1:0] i_match, // 各逻辑位置的代次匹配结果
  input wire [p_address_width-1:0] i_head, // 循环队列的起始位置
  output wire [p_depth-1:0] o_select // 按循环次序选中的独热位置
);
  //! 0. Helper
  //! ---------


  logic [p_depth-1:0] o_select_int;
  logic [p_depth-1:0] after_head, head_select;
  // 两个独立优先编码结果形成明确边界，循环选择只接收已完成的独热结果。
  logic [p_depth-1:0] first_any, first_after;
  logic [p_depth-1:0] selected, reference_select;
  logic any_match, any_after;

  //! 1. Candidate Selection
  //! ----------------------

  assign any_match = |i_match;
  assign any_after = |after_head;
  for (genvar slot = 0; slot < p_depth; slot++) begin : g_slot
    logic [p_depth-1:0] preceding_matches;
    assign after_head[slot] = i_match[slot] && i_head <= p_address_width'(slot);
    assign head_select[slot] = i_head == p_address_width'(slot);
    if (slot == 0) begin : g_first
      assign first_any[slot] = i_match[slot];
      assign first_after[slot] = after_head[slot];
    end else begin : g_later
      assign first_any[slot] = i_match[slot] && !(|i_match[slot-1:0]);
      assign first_after[slot] = after_head[slot] && !(|after_head[slot-1:0]);
    end
    assign selected[slot] = any_after ? first_after[slot] :
        (first_any[slot] || (!any_match && head_select[slot]));
    // 含未知位置或匹配位时，保留各位置独立检查循环优先次序的结果。
    for (genvar other = 0; other < p_depth; other++) begin : g_preceding
      if (other < slot) begin : g_lower
        assign preceding_matches[other] = i_match[other] &&
            ((i_head <= p_address_width'(other)) ||
             ((slot == p_depth-1) ? 1'b0 : i_head > p_address_width'(slot)));
      end else if (other > slot) begin : g_higher
        assign preceding_matches[other] = i_match[other] &&
            ((i_head > p_address_width'(slot)) &&
             ((other == p_depth-1) ? 1'b1 : i_head <= p_address_width'(other)));
      end else begin : g_self
        assign preceding_matches[other] = 1'b0;
      end
    end
    assign reference_select[slot] = (i_match[slot] && !(|preceding_matches)) ||
        (!any_match && head_select[slot]);
  end

  //! 2. Output Generation
  //! --------------------

  always_comb begin
    o_select_int = selected;
  end

  assign o_select = o_select_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/cache/conv_next_use_predictor.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// Geometry-derived next whole-line event. Eligible lines are one pixel's
// aligned 16-channel s8 fragment; no per-pixel plan table or runtime division.
/* 根据卷积几何和调度位置计算缓存行的下一次完整使用顺序。 */ module conv_next_use_predictor (
  input wire clk /* 工作时钟 */, rst_n /* 低有效复位 */,
  input wire cfg_valid /* 接收卷积几何及遍历调度参数 */,
  input wire conv_im2col_pkg::conv_cfg_t cfg /* 卷积图像、卷积核、步长与填充参数 */,
  input wire [31:0] cfg_r /* 空间行方向每组复用的矩阵块数 */, cfg_groups /* 遍历中的调度分组总数 */,
  output wire cfg_eligible /* 当前几何形状满足下一次使用预测条件 */, cfg_busy /* 正在计算任务级几何派生参数 */,
  output wire enabled /* 当前任务的下一次使用预测已启用 */,
  input wire start /* 启动当前缓存行的下一次使用预测 */,
  input wire [31:0] input_y /* 缓存行所属输入像素的纵坐标 */, input_x /* 缓存行所属输入像素的横坐标 */, channel /* 缓存行片段对应的起始输入通道 */,
  input wire [31:0] current_p /* 当前访问的展平输出空间位置 */, current_q /* 当前访问的归约起点 */, current_group /* 当前访问的调度分组编号 */,
  output wire busy /* 下一次使用位置计算正在进行 */, done /* 下一次使用顺序计算完成 */,
  output wire [31:0] next_rank /* 预测的下一次完整缓存行使用顺序 */
);

  logic busy_int;
  logic cfg_busy_int;
  logic done_int;
  logic enabled_int;
  logic [31:0] next_rank_int;
  localparam logic [31:0] INF = 32'hffff_ffff;
  function automatic logic [5:0] log2_pow2(input logic [31:0] value);
    logic [5:0] result;
    result = 0;
    for (int bit_n=0; bit_n<32; bit_n++)
      if (value[bit_n]) result = 6'(bit_n);
    return result;
  endfunction
  // 非零幂次直接由并行分组判断，结果与配置寄存器同时采样。
  logic [31:0] row_shape_i_value;
  logic row_shape_o_valid;
  assign row_shape_i_value = cfg_r;
  onehot_check #(.p_width(32), .p_allow_zero(1'b0)) u_row_shape (
    .i_value(row_shape_i_value),
    .o_valid(row_shape_o_valid)
  );
  logic [15:0] height_shape_i_value;
  logic height_shape_o_valid;
  assign height_shape_i_value = cfg.stride_h;
  onehot_check #(.p_width(16), .p_allow_zero(1'b0)) u_height_shape (
    .i_value(height_shape_i_value),
    .o_valid(height_shape_o_valid)
  );
  logic [15:0] width_shape_i_value;
  logic width_shape_o_valid;
  assign width_shape_i_value = cfg.stride_w;
  onehot_check #(.p_width(16), .p_allow_zero(1'b0)) u_width_shape (
    .i_value(width_shape_i_value),
    .o_valid(width_shape_o_valid)
  );
  logic [5:0] cfg_r_shift, cfg_h_shift, cfg_w_shift;
  logic [2:0] cfg_phase;
  logic cfg_basic_q;
  logic [31:0] cfg_points_q, cfg_taps_q, cfg_blocks_q;
  logic [31:0] block_rows_q;
  logic [16:0] cfg_qtiles_q;
  logic [3:0] cfg_multiply_phase;
  logic cfg_product_done;
  logic [31:0] cfg_factor_a, cfg_factor_b, cfg_factor_a_q, cfg_factor_b_q;
  logic [15:0] cfg_partial_a, cfg_partial_b;
   logic [31:0] cfg_partial_product;
  logic [63:0] cfg_product_accumulator, cfg_product;
  logic [47:0] cfg_accumulate_addend;
   logic [47:0] cfg_accumulated_upper;
  wire cfg_product_start = cfg_phase>=1 && cfg_phase<=4 &&
      cfg_multiply_phase==0 && !cfg_product_done &&
      (cfg_phase!=1 || (cfg_basic_q && cfg_taps_q!=0 && cfg_taps_q<=25));
  logic [32:0] cfg_block_round, cfg_block_round_q;
  logic [32:0] cfg_round_sum, cfg_round_carry;
  logic unused_cfg_round_carry;

  // 各部分积共用高四十八位加法，低十六位在累加期间保持原值。
  assign cfg_accumulate_addend = cfg_multiply_phase == 4'd8 ?
      {cfg_partial_product, 16'd0} : {16'd0, cfg_partial_product};
  assign cfg_accumulated_upper = cfg_product_accumulator[63:16] + cfg_accumulate_addend;

  // 取整偏移压缩为两个操作数，再并行计算四位分组进位。
  assign cfg_round_sum          = 33'd0;
  assign cfg_round_carry        = 33'd0;
  assign unused_cfg_round_carry = 1'b0;
  assign cfg_block_round        = {1'b0, cfg_points_q} + {1'b0, block_rows_q} - 33'd1;
  // 配置乘法等待期间保存取整和，分块数量只需经过后续移位。
  always_ff @(posedge clk) begin
    cfg_block_round_q <= cfg_block_round;
  end
  assign cfg_r_shift = log2_pow2(cfg_r);
  assign cfg_h_shift = log2_pow2({16'd0,cfg.stride_h});
  assign cfg_w_shift = log2_pow2({16'd0,cfg.stride_w});
  assign cfg_eligible = enabled_int;

  logic [15:0] kh_q, kw_q, oh_q, ow_q, cg_q, dh_q, dw_q, ph_q, pw_q;
  logic [5:0] block_shift_q, h_shift_q, w_shift_q;
  logic [31:0] groups_q, group_span_q, block_span_q;
  logic [31:0] y_limit_q, x_limit_q;
  logic [15:0] h_mask_q, w_mask_q;
  logic [32:0] y_pad_q, x_pad_q;
  logic [31:0] channel_q, current_pb_q, current_local_q, current_group_q;
  // An enabled configuration has 1 <= kh*kw <= 25; active indices are below
  // their nonzero kernel dimensions, so five bits retain every issued tap.
  logic [4:0] ky_q, kx_q;
  logic [4:0] tap_index_q;
  logic issue_complete;
  logic [31:0] best_q;
  logic [6:0] pipe_valid, pipe_last;
  logic [31:0] mul_y_s0, mul_x_s0;
  // 同一字段按实际流水阶段编号保存，坐标截断前后的类型分别声明。
  logic [4:0] tap_pipe [0:1];
  logic signed [33:0] ny_s0, nx_s0;
  logic [1:0][32:0] coordinate_pad;
  logic [1:0][31:0] coordinate_product;
  logic [1:0][33:0] coordinate_difference;
  logic [31:0] oy_s0, ox_s0;
  logic coordinate_good [0:2];
  logic [15:0] oy_s1, ox_s1;
  logic [31:0] position_s2, reduction_s2;
  logic candidate_good [3:6];
  logic [31:0] block_pipe [3:4];
  logic [31:0] local_pipe [3:5];
  logic [31:0] group_s4;
  logic [31:0] product_block_s5, product_group_s5;
  logic [31:0] rank_s6;
  logic [31:0] best_next;
  logic last_tap;

  always_comb begin
    cfg_factor_a = '0;
    cfg_factor_b = '0;
    case (cfg_phase)
      1: begin cfg_factor_a=32'(cfg_taps_q[4:0]); cfg_factor_b=32'(cg_q); end
      2: begin cfg_factor_a=32'(cfg_qtiles_q); cfg_factor_b=block_rows_q; end
      3: begin cfg_factor_a=groups_q; cfg_factor_b=group_span_q; end
      4: begin cfg_factor_a=cfg_blocks_q; cfg_factor_b=block_span_q; end
      default: begin end
    endcase
    cfg_partial_a = (cfg_multiply_phase==7 || cfg_multiply_phase==5) ?
        cfg_factor_a_q[31:16] : cfg_factor_a_q[15:0];
    cfg_partial_b = (cfg_multiply_phase==7 || cfg_multiply_phase==3) ?
        cfg_factor_b_q[31:16] : cfg_factor_b_q[15:0];
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cfg_multiply_phase <= '0;
      cfg_product_done <= 1'b0;
    end else if (cfg_valid) begin
      cfg_multiply_phase <= '0;
      cfg_product_done <= 1'b0;
    end else begin
      cfg_product_done <= 1'b0;
      if (cfg_product_start) begin
        cfg_factor_a_q <= cfg_factor_a;
        cfg_factor_b_q <= cfg_factor_b;
        cfg_multiply_phase <= 1;
      end else case (cfg_multiply_phase)
        1,3,5,7: begin
          cfg_partial_product <= cfg_partial_a * cfg_partial_b;
          cfg_multiply_phase <= cfg_multiply_phase + 1'b1;
        end
        2: begin
          cfg_product_accumulator <= {32'd0,cfg_partial_product};
          cfg_multiply_phase <= 3;
        end
        4,6: begin
          cfg_product_accumulator <= {cfg_accumulated_upper, cfg_product_accumulator[15:0]};
          cfg_multiply_phase <= cfg_multiply_phase + 1'b1;
        end
        8: begin
          cfg_product <= {cfg_accumulated_upper, cfg_product_accumulator[15:0]};
          cfg_product_done <= 1'b1;
          cfg_multiply_phase <= 0;
        end
        default: begin end
      endcase
    end
  end

  // 坐标减法保持完整三十四位，各字节与范围上限分别比较。
  // 两个坐标轴各自采用二十位低段与十四位高段的并行算术。
  logic [1:0] coordinate_before_limit;
  assign coordinate_pad[0] = y_pad_q;
  assign coordinate_pad[1] = x_pad_q;
  assign coordinate_product[0] = mul_y_s0;
  assign coordinate_product[1] = mul_x_s0;
  for (genvar axis = 0; axis < 2; axis++) begin : g_coordinate_difference
    logic [33:0] difference_i_a, difference_i_b;
    logic unused_difference_carry;
    logic [31:0] coordinate_limit;
    logic [33:0] limit_sum_i_a, limit_sum_i_b, limit_sum;
    logic [33:0] limit_operand_a, limit_operand_b, limit_operand_c;
    logic unused_limit_carry;
    assign difference_i_a          = {1'b0, coordinate_pad[axis]};
    assign difference_i_b          = {2'b0, coordinate_product[axis]};
    assign unused_difference_carry = 1'b0;
    assign coordinate_difference[axis] = difference_i_a - difference_i_b;
    assign coordinate_limit        = axis == 0 ? y_limit_q : x_limit_q;
    assign limit_operand_a         = 34'd0;
    assign limit_operand_b         = 34'd0;
    assign limit_operand_c         = 34'd0;
    assign limit_sum_i_a           = 34'd0;
    assign limit_sum_i_b           = 34'd0;
    assign limit_sum               = 34'd0;
    assign unused_limit_carry      = 1'b0;
    assign coordinate_before_limit[axis] =
      !coordinate_difference[axis][33] && (coordinate_difference[axis] < {2'b0, coordinate_limit});
  end
  assign ny_s0 = $signed(coordinate_difference[0]);
  assign nx_s0 = $signed(coordinate_difference[1]);

  always_comb begin
    oy_s0 = 32'(ny_s0) >> h_shift_q;
    ox_s0 = 32'(nx_s0) >> w_shift_q;
    coordinate_good[0] = coordinate_before_limit[0] && coordinate_before_limit[1] &&
      ($unsigned(ny_s0) & 34'(h_mask_q))==34'd0 &&
      ($unsigned(nx_s0) & 34'(w_mask_q))==34'd0;
    last_tap = 16'(ky_q)==kh_q-16'd1 && 16'(kx_q)==kw_q-16'd1;
    // 候选比较与有效性判断并行，无效候选直接保留当前最早访问位置。
    best_next = candidate_good[6] && rank_s6<best_q ? rank_s6 : best_q;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      enabled_int<=0;busy_int<=0;done_int<=0;next_rank_int<=INF;best_q<=INF;
      cfg_phase<=0;cfg_busy_int<=0;cfg_basic_q<=0;
      kh_q<=0;kw_q<=0;oh_q<=0;ow_q<=0;cg_q<=0;dh_q<=0;dw_q<=0;ph_q<=0;pw_q<=0;
      block_shift_q<=0;h_shift_q<=0;w_shift_q<=0;
      groups_q<=0;block_rows_q<=0;group_span_q<=0;block_span_q<=0;
      y_limit_q<=0;x_limit_q<=0;h_mask_q<=0;w_mask_q<=0;
      y_pad_q<=33'd0;x_pad_q<=33'd0;
      channel_q<=0;current_pb_q<=0;current_local_q<=0;current_group_q<=0;
      ky_q<=0;kx_q<=0;tap_index_q<=0;issue_complete<=0;pipe_valid<='0;pipe_last<='0;
    end else begin
      done_int<=0;
      if (cfg_valid) begin
        enabled_int<=0;busy_int<=0;next_rank_int<=INF;pipe_valid<='0;pipe_last<='0;
        // 配置忙标志与阶段同时更新，使用方直接读取寄存结果。
        cfg_phase<=1;cfg_busy_int<=1;
        cfg_basic_q<=!cfg.input_s16 && !cfg.bypass_cache &&
          cfg.input_base[3:0]==0 && cfg.input_c!=0 && cfg.input_c[3:0]==0 &&
          cfg.group_c!=0 && cfg.group_c[3:0]==0 && cfg.group_offset[3:0]==0 &&
          cfg.input_h!=0 && cfg.input_w!=0 && cfg.output_h!=0 && cfg.output_w!=0 &&
          row_shape_o_valid && cfg_r[31:28]==0 && cfg_groups!=0 &&
          height_shape_o_valid &&
          width_shape_o_valid &&
          cfg.dilation_h!=0 && cfg.dilation_w!=0;
        cfg_points_q<=32'(cfg.output_h)*32'(cfg.output_w);
        cfg_taps_q<=32'(cfg.kernel_h)*32'(cfg.kernel_w);
        kh_q<=cfg.kernel_h;kw_q<=cfg.kernel_w;oh_q<=cfg.output_h;ow_q<=cfg.output_w;
        cg_q<=cfg.group_c;dh_q<=cfg.dilation_h;dw_q<=cfg.dilation_w;
        ph_q<=cfg.pad_top;pw_q<=cfg.pad_left;
        block_shift_q<=cfg_r_shift+6'd4;h_shift_q<=cfg_h_shift;w_shift_q<=cfg_w_shift;
        groups_q<=cfg_groups;block_rows_q<=cfg_r<<4;
        y_limit_q<=32'(cfg.output_h)<<cfg_h_shift;x_limit_q<=32'(cfg.output_w)<<cfg_w_shift;
        h_mask_q<=cfg.stride_h-16'd1;w_mask_q<=cfg.stride_w-16'd1;
      end else if (cfg_phase!=0) begin
        if (cfg_phase==1 && (!cfg_basic_q || cfg_taps_q==0 || cfg_taps_q>25)) begin
          enabled_int<=1'b0;
          cfg_phase<=0;cfg_busy_int<=0;
        end else if (cfg_product_done) begin
          case (cfg_phase)
            1: begin
              cfg_qtiles_q<=cfg_product[20:4];
              cfg_blocks_q<=32'(cfg_block_round_q>>block_shift_q);
              cfg_phase<=2;
            end
            2: begin
              group_span_q<=cfg_product[31:0];
              cfg_phase<=cfg_product[63:32]!=0 ? 3'd0 : 3'd3;
              cfg_busy_int<=cfg_product[63:32]==0;
            end
            3: begin
              block_span_q<=cfg_product[31:0];
              cfg_phase<=cfg_product[63:32]!=0 ? 3'd0 : 3'd4;
              cfg_busy_int<=cfg_product[63:32]==0;
            end
            default: begin
              enabled_int<=cfg_product<64'hffff_ffff;
              cfg_phase<=0;cfg_busy_int<=0;
            end
          endcase
        end
      end else if (start && !busy_int) begin
        // 33位求和保留32位坐标加16位填充的进位，每次启动后保持至候选处理结束。
        y_pad_q <= {1'b0, input_y} + {17'd0, ph_q};
        x_pad_q <= {1'b0, input_x} + {17'd0, pw_q};
        channel_q<=channel;
        current_pb_q<=current_p>>block_shift_q;
        current_local_q<=((current_q>>4)<<block_shift_q) | (current_p & (block_rows_q-32'd1));
        current_group_q<=current_group;
        ky_q<=0;kx_q<=0;tap_index_q<=0;issue_complete<=0;best_q<=INF;
        pipe_valid<='0;pipe_last<='0;
        if (enabled_int) busy_int<=1;
        else begin done_int<=1;next_rank_int<=INF;end
      end else if (busy_int) begin
        pipe_valid <= {pipe_valid[5:0],!issue_complete};
        pipe_last <= {pipe_last[5:0],!issue_complete && last_tap};
        if (!issue_complete) begin
          mul_y_s0<=32'(21'(ky_q)*21'(dh_q));mul_x_s0<=32'(21'(kx_q)*21'(dw_q));
          tap_pipe[0]<=tap_index_q;tap_index_q<=tap_index_q+5'd1;
          if (last_tap) issue_complete<=1;
          else if (16'(kx_q)==kw_q-16'd1) begin kx_q<=0;ky_q<=ky_q+5'd1;end
          else kx_q<=kx_q+5'd1;
        end
        if (pipe_valid[0]) begin
          oy_s1<=oy_s0[15:0];ox_s1<=ox_s0[15:0];tap_pipe[1]<=tap_pipe[0];
          coordinate_good[1]<=coordinate_good[0];
        end
        if (pipe_valid[1]) begin
          position_s2<=32'(oy_s1)*32'(ow_q)+32'(ox_s1);
          reduction_s2<=32'(tap_pipe[1])*32'(cg_q)+channel_q;
          coordinate_good[2]<=coordinate_good[1];
        end
        if (pipe_valid[2]) begin
          block_pipe[3]<=position_s2>>block_shift_q;
          local_pipe[3]<=((reduction_s2>>4)<<block_shift_q) |
                    (position_s2 & (block_rows_q-32'd1));
          candidate_good[3]<=coordinate_good[2];
        end
        if (pipe_valid[3]) begin : group_stage
          logic [31:0] candidate_group;
          candidate_group=0;
          if (block_pipe[3]==current_pb_q) begin
            candidate_group=current_group_q;
            if (local_pipe[3]<=current_local_q) candidate_group=candidate_group+32'd1;
          end
          block_pipe[4]<=block_pipe[3];local_pipe[4]<=local_pipe[3];group_s4<=candidate_group;
          candidate_good[4]<=candidate_good[3] && block_pipe[3]>=current_pb_q &&
                             candidate_group<groups_q;
        end
        if (pipe_valid[4]) begin
          product_block_s5<=block_pipe[4]*block_span_q;
          product_group_s5<=group_s4*group_span_q;
          local_pipe[5]<=local_pipe[4];candidate_good[5]<=candidate_good[4];
        end
        if (pipe_valid[5]) begin
          rank_s6<=product_block_s5+product_group_s5+local_pipe[5];
          candidate_good[6]<=candidate_good[5];
        end
        if (pipe_valid[6]) begin
          best_q<=best_next;
          if (pipe_last[6]) begin busy_int<=0;done_int<=1;next_rank_int<=best_next;end
        end
      end
    end
  end
`ifdef NPU_SIM_ASSERT
  initial forever @(posedge clk) if (rst_n) begin
    if (start) begin
      assert (!busy_int);
      if (enabled_int) begin
        assert (channel[3:0]==0 && channel<32'(cg_q));
        assert (current_group<groups_q && current_q[3:0]==0);
      end
    end
    if (busy_int && pipe_valid[5] && candidate_good[5])
      assert (64'(product_block_s5)+64'(product_group_s5)+64'(local_pipe[5])<64'hffff_ffff);
  end
`endif

  assign busy = busy_int;
  assign cfg_busy = cfg_busy_int;
  assign done = done_int;
  assign enabled = enabled_int;
  assign next_rank = next_rank_int;
endmodule

`default_nettype wire
