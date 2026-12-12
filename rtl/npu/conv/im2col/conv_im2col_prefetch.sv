`default_nettype none
// SPDX-License-Identifier: Apache-2.0

// 预取上下文在已有阶段内推进，保存地址、坐标和请求元数据。
module conv_im2col_prefetch #(
  parameter int p_size=16,
  parameter int p_line_bytes=16,
  parameter bit p_register_cache_request=1'b1,
  parameter int p_rw=$clog2(p_size+1),
  localparam int p_tile_count_w=$clog2(p_size+1),
  localparam int p_coord_w=35
)(
  input wire i_clk, // 模块工作时钟。
  input wire i_rst_n, // 低有效复位输入。
  input wire i_cfg_valid, // 上游正在提供新的卷积配置。
  input wire i_cfg_ready, // 前端能够接收当前卷积配置。
  input wire [p_rw-1:0] i_tile_rows, // 新描述符请求的输出位置行数。
  input wire [p_rw-1:0] i_tile_cols, // 新描述符请求的归约列数。
  input wire conv_im2col_pkg::conv_cfg_t i_c, // 当前已接收的卷积配置。
  input wire [p_tile_count_w-1:0] i_rows_q, // 当前描述符保存的有效行数。
  input wire [p_tile_count_w-1:0] i_cols_q, // 当前描述符保存的有效列数。
  input wire [15:0] i_ky_q, // 当前采样位置的卷积核纵向坐标。
  input wire [15:0] i_ky0_q, // 当前描述符起点的卷积核纵向坐标。
  input wire [31:0] i_ox, // 当前采样对应的输出横坐标。
  input wire [31:0] i_oy, // 当前采样对应的输出纵坐标。
  input wire [31:0] i_kx, // 当前采样的卷积核横坐标。
  input wire [31:0] i_ch, // 当前采样的组内输入通道号。
  input wire [31:0] i_kx0, // 当前描述符起点的卷积核横坐标。
  input wire [31:0] i_ch0, // 当前描述符起点的组内输入通道号。
  input wire signed [p_coord_w-1:0] i_ix, // 当前采样对应的有符号输入横坐标。
  input wire signed [p_coord_w-1:0] i_iy, // 当前采样对应的有符号输入纵坐标。
  input wire i_request_stream_context, // 当前请求使用连续流式扫描上下文。
  input wire i_request_row_context, // 当前请求使用已保存的行上下文。
  input wire i_incoming_context, // 输入描述符的快速上下文有效。
  input wire i_incoming_next_tile_fast, // 输入描述符可以复用下一分块上下文。
  input wire i_incoming_next_position_fast, // 输入描述符可以复用下一输出位置上下文。
  input wire [15:0] i_window_next_x, // 已准备窗口的下一输出横坐标。
  input wire i_cache_port_valid, // 当前需求读取请求有效。
  input wire [31:0] i_cache_req_addr, // 当前需求读取的字节地址。
  input wire i_cache_port_ready, // 缓存端口能够接收当前需求请求。
  input wire [31:0] i_request_addr_q, // 已保存需求请求的字节地址。
  input wire [31:0] i_request_index_q, // 已保存需求请求的窗口索引。
  input wire [31:0] i_request_epoch_q, // 已保存需求请求的代次编号。
  input wire i_short_pixel_q, // 当前像素的字节数小于预取使用的缓存行范围。
  input wire [15:0] i_last_output_row_q, // 最后一个输出行索引。
  input wire [15:0] i_second_last_row_q, // 已保存的倒数第二个输出行索引。
  input wire [15:0] i_last_output_col_q, // 已保存的最后一个输出列坐标。
  input wire [15:0] i_second_last_col_q, // 已保存的倒数第二个输出列坐标。
  input wire i_request_index_valid_q, // 已保存需求请求的窗口索引有效。
  input wire [31:0] i_incoming_ch, // 输入描述符解码得到的组内通道号。
  input wire [31:0] i_incoming_ky, // 输入描述符解码得到的卷积核纵坐标。
  input wire [31:0] i_incoming_kx, // 输入描述符解码得到的卷积核横坐标。
  input wire signed [p_coord_w-1:0] i_incoming_ix, // 输入描述符解码得到的有符号输入横坐标。
  input wire [31:0] i_req_index, // 当前请求的窗口索引。
  input wire [31:0] i_req_epoch, // 当前请求的代次编号。
  input wire [1:0][31:0] i_rank_result, // 需求与预取对应的完整窗口顺序。
  input wire i_req_index_valid, // 当前请求的窗口索引有效。
  input wire [4:0] i_window_index_shift_q, // 窗口索引换算采用的已保存移位量。
  input wire [31:0] i_pf_step_base, // 预取扫描的基础步进量。
  input wire i_fragment_image_fits, // 预取行片段未超出输入图像范围。
  input wire signed [p_coord_w-1:0] i_request_y, // 当前请求对应的有符号输入纵坐标。
  input wire [31:0] i_request_output_y, // 当前请求对应的输出纵坐标。
  input wire [4:0][31:0] i_epoch_o_sum, // 各候选预取路径的代次计算结果。
  input wire [31:0] i_stream_channel_full, // 连续流式扫描得到的完整通道位置。
  input wire signed [32:0] i_row_pair_dx, // 相邻输出位置之间的输入横坐标步进。
  input wire signed [32:0] i_row_wrap_dx, // 输出位置换行时的输入横坐标修正量。
  input wire signed [32:0] i_tap_wrap_dx, // 卷积核位置换行时的输入横坐标修正量。
  input wire i_row_wrap, // 当前输出位置步进需要换行。
  input wire signed [p_coord_w-1:0] i_next_row_ix, // 下一输出行起点的输入横坐标。
  input wire [31:0] i_prefetch_address_sum, // 共享地址加法器计算的预取字节地址。
  input wire [31:0] i_prefetch_byte_offset, // 预取数据相对输入基址的字节偏移。
  input wire [31:0] i_prefetch_pixel_sum, // 预取输入像素的线性索引。
  input wire [1:0][47:0] i_shared_channel_product, // 共享乘法器计算的两组像素通道偏移。
  output wire o_pf_valid, // 完整预取地址及元数据已经有效。
  output wire [31:0] o_pf_addr, // 提交给缓存的预取字节地址。
  output wire [31:0] o_pf_index, // 预取请求的窗口索引。
  output wire [31:0] o_pf_epoch, // 预取请求的代次编号。
  output wire o_pf_index_valid, // 预取请求携带的窗口索引有效。
  output wire [3:0] o_prefetch_phase, // 当前预取地址准备阶段。
  output wire [31:0] o_pf_address_term, // 预取地址加法所需的已保存偏移项。
  output wire signed [p_coord_w-1:0] o_pfa_y, // 预取接收阶段保存的输入纵坐标。
  output wire [31:0] o_pfa_channel, // 预取接收阶段保存的通道位置。
  output wire [31:0] o_pf0_x, // 预取坐标推进后保存的输入横坐标。
  output wire [31:0] o_pf0_y, // 预取坐标推进后保存的输入纵坐标。
  output wire [31:0] o_pf1_pixel, // 预取位置对应的线性像素索引。
  output wire [31:0] o_pf1_channel, // 地址形成阶段保存的预取通道位置。
  output wire [31:0] o_pf1_rank, // 预取请求对应的完整窗口顺序。
  output wire [31:0] o_pf1_ref_addr, // 发起本次预取的需求请求地址。
  output wire [31:0] o_pf1_ref_index, // 发起本次预取的需求窗口索引。
  output wire [31:0] o_pf1_ref_epoch, // 发起本次预取的需求代次编号。
  output wire [31:0] o_pf1_ref_rank, // 发起本次预取的需求窗口顺序。
  output wire o_pf1_ref_index_valid, // 保存的需求窗口索引有效。
  output wire o_pf1_fragment, // 当前预取采用卷积核行片段方式。
  output wire o_pf1_coordinate_valid // 已保存的预取坐标处于有效输入范围。
);
  import conv_im2col_pkg::*;
  import conv_im2col_frontend_pkg::*;

  logic [31:0] o_pf1_pixel_int;
  logic [31:0] o_pf1_rank_int;
  logic [31:0] o_pf_addr_int;
  logic [31:0] o_pf_address_term_int;
  logic [31:0] o_pf_epoch_int;
  logic [31:0] o_pf_index_int;
  logic o_pf_index_valid_int;
  logic o_pf_valid_int;
  logic [3:0] o_prefetch_phase_int;
  logic [31:0] pf_distance_q;
  logic [31:0] pf_step_q;
  logic [31:0] pf_address_calc;
  logic pf_offer_valid;
  logic [31:0] pfa_origin_channel;
  logic [31:0] pfa_kernel_x;
  logic [15:0] pfa_kernel_y;
  logic pf_stream_lookahead;
  logic [31:0] pf_x;
  logic [31:0] pf_y;
  logic [31:0] pf_channel;
  logic [31:0] pf_distance;
  logic signed [16:0] pf_y_delta_q;
  logic signed [17:0] pf_y_wrap_delta_q;
  logic [31:0] pf_y_base_q;
  logic [31:0] pf_y_wrapped_q;
  logic [31:0] pf_kernel_advance_q;
  logic [2:0][31:0] pf_prepare_i_a;
  logic [2:0][31:0] pf_prepare_i_b;
  logic [2:0][31:0] pf_prepare_o_sum;
  logic pf_prepare_i_carry;
  logic [2:0] unused_pf_prepare_carry;
  logic signed [16:0] pf_y_delta;
  logic signed [17:0] pf_y_wrap_delta;
  logic unit_row_lookahead;
  logic [15:0] pf_y_step;
  logic pf_coordinate_valid;
  logic pf_next_fragment;
  logic signed [p_coord_w-1:0] pf_wrap_x;
  logic pf_window_ahead;
  logic pf_window_ahead_q;
  logic pf_window_row_valid_q;
  logic pf_ahead_two;
  logic pf_wrap_once;
  logic pf_wrap_twice;
  logic signed [32:0] pf_window_dx_q;
  logic signed [32:0] pf_fragment_dx_q;
  logic [32:0] fragment_distance;
  logic [32:0] fragment_xor;
  logic [32:0] fragment_carry;
  logic signed [32:0] fragment_delta;
  logic [16:0] pf_window_dy_q;
  logic signed [p_coord_w-1:0] pf_window_x;
  logic signed [p_coord_w-1:0] pf_window_y;
  logic signed [p_coord_w-1:0] pf_horizontal_sum;
  logic signed [p_coord_w-1:0] pf_horizontal_delta;
  logic [31:0] prefetch_next_x;
  logic [31:0] prefetch_wrapped_x;
  logic [31:0] prefetch_wrap_base;
  logic [31:0] prefetch_wrap_base_q;
  logic [31:0] prefetch_wrap_i_a;
  logic [31:0] prefetch_wrap_i_b;
  logic [2:0] prefetch_x_carry;
  logic [2:0] unused_prefetch_x_carry;
  logic [2:0][15:0] prefetch_range_a;
  logic [2:0][15:0] prefetch_range_b;
  logic [2:0][15:0] unused_prefetch_range_sum;
  logic [1:0] prefetch_high_zero;
  logic prefetch_next_high_zero;
  logic prefetch_base_no_borrow_q;
  logic pf_crosses_row;
  logic [p_coord_w-1:0] prefetch_horizontal_sum;
  logic unused_prefetch_horizontal_carry;
  logic signed [32:0] pf_window_dx_next;
  logic prefetch_horizontal_low_carry;
  logic prefetch_horizontal_low_carry_q;
  logic prefetch_horizontal_binary_carry;
  logic prefetch_horizontal_reference_carry;
  logic unused_prefetch_horizontal_equal;
  logic [15:0] unused_prefetch_horizontal_prepare_sum;
  logic unused_prefetch_horizontal_low_carry;
  logic [31:0] prefetch_fragment_y;
  logic [p_coord_w-1:0] prefetch_window_y;
  logic unused_prefetch_window_y_carry;

  // 同一预取只保存一份引用上下文，各阶段共用其地址和元数据。
  typedef struct packed {
    logic [31:0] address, index, epoch;
    logic index_valid;
  } prefetch_reference_t;
  prefetch_reference_t reference_q;
  logic [31:0] channel_q [2];
  logic [31:0] reference_rank_q;
  logic fragment_q;
  logic coordinate_valid_q;
  logic signed [p_coord_w-1:0] accepted_coordinate_q [2];
  logic [31:0] projected_coordinate_q [2];
  logic [31:0] output_coordinate_q [2];
  logic [31:0] tile_extent_q [2];
  assign o_pf0_x = projected_coordinate_q[0];
  assign o_pf0_y = projected_coordinate_q[1];
  assign o_pf1_channel = channel_q[1];
  assign o_pf1_coordinate_valid = coordinate_valid_q;
  assign o_pf1_fragment = fragment_q;
  assign o_pf1_ref_addr = reference_q.address;
  assign o_pf1_ref_epoch = reference_q.epoch;
  assign o_pf1_ref_index = reference_q.index;
  assign o_pf1_ref_index_valid = reference_q.index_valid;
  assign o_pf1_ref_rank = reference_rank_q;
  assign o_pfa_channel = channel_q[0];
  assign o_pfa_y = accepted_coordinate_q[1];

  // 预读上下文在第一阶段准备纵向增量，第二阶段并行保存两种行坐标。
  // 横向增量先保存低位进位，再与纵向结果共同组成预取坐标。
  assign pf_y_step = pf_stream_lookahead || i_c.kernel_h == 16'd1 ? i_c.stride_h : i_c.dilation_h;
  assign unit_row_lookahead = pf_stream_lookahead && i_c.stride_h == 16'd1 && i_c.dilation_h == 16'd1;
  assign pf_y_delta = unit_row_lookahead ?
    $signed({1'b0, i_c.kernel_h}) - 17'sd1 - $signed({1'b0, pfa_kernel_y}) : 17'sd0;
  assign pf_y_wrap_delta = unit_row_lookahead ?
      $signed({2'b0, i_c.kernel_h}) - $signed({2'b0, pfa_kernel_y}) :
      $signed({2'b0, pf_y_step});
  assign pf_prepare_i_a = {pfa_kernel_x, 32'(accepted_coordinate_q[1]), 32'(accepted_coordinate_q[1])};
  assign pf_prepare_i_b = {pf_distance_q, 32'(pf_y_wrap_delta_q), 32'(pf_y_delta_q)};
  assign pf_prepare_i_carry = 1'b0;
  for (genvar source = 0; source < 3; source++) begin : g_prefetch_prepare
    assign {unused_pf_prepare_carry[source], pf_prepare_o_sum[source]} =
      {1'b0, pf_prepare_i_a[source]} + {1'b0, pf_prepare_i_b[source]} + {32'd0, pf_prepare_i_carry};
  end
  assign prefetch_wrap_i_a = 32'(accepted_coordinate_q[0]);
  assign prefetch_wrap_i_b = ~{16'd0, i_c.input_w};
  assign {unused_prefetch_x_carry[0], prefetch_wrap_base} =
    {1'b0, prefetch_wrap_i_a} + {1'b0, prefetch_wrap_i_b} + 33'd1;
  assign {unused_prefetch_x_carry[1], prefetch_next_x} =
    {1'b0, 32'(accepted_coordinate_q[0])} + {1'b0, pf_step_q};
  assign {unused_prefetch_x_carry[2], prefetch_wrapped_x} =
    {1'b0, prefetch_wrap_base_q} + {1'b0, pf_step_q};
  assign prefetch_range_a = '0;
  assign prefetch_range_b = '0;
  assign unused_prefetch_range_sum = '0;
  assign prefetch_x_carry = 3'b0;
  assign prefetch_high_zero = 2'b0;
  assign prefetch_next_high_zero = 1'b0;
  assign pf_crosses_row = prefetch_next_x >= 32'(i_c.input_w);
  assign pf_window_ahead = !pf_stream_lookahead && i_c.windowed && tile_extent_q[0] == 32'd1 &&
      tile_extent_q[1] <= 32'(i_c.group_c) && (i_c.stride_h > 16'd1 || i_c.stride_w > 16'd1);
  always_comb begin
    if (i_c.output_w == 16'd1) pf_window_dx_next = 33'sd0;
    else if (pf_wrap_once) pf_window_dx_next = pf_ahead_two ? i_row_pair_dx : i_row_wrap_dx;
    else pf_window_dx_next = $signed(33'(i_c.stride_w) << pf_ahead_two);
  end
  assign pf_horizontal_delta = pf_window_ahead_q ?
      $signed(p_coord_w'(pf_window_dx_q)) : $signed(p_coord_w'(pf_fragment_dx_q));
  assign {prefetch_horizontal_reference_carry, unused_prefetch_horizontal_prepare_sum} =
    {1'b0, accepted_coordinate_q[0][15:0]} + {1'b0, pf_horizontal_delta[15:0]};
  assign prefetch_horizontal_binary_carry = prefetch_horizontal_reference_carry;
  assign unused_prefetch_horizontal_equal = 1'b0;
  assign prefetch_horizontal_low_carry    = prefetch_horizontal_reference_carry;
  assign {unused_prefetch_horizontal_low_carry, prefetch_horizontal_sum[15:0]} =
    {1'b0, accepted_coordinate_q[0][15:0]} + {1'b0, pf_horizontal_delta[15:0]};
  assign {unused_prefetch_horizontal_carry, prefetch_horizontal_sum[p_coord_w-1:16]} =
    {1'b0, accepted_coordinate_q[0][p_coord_w-1:16]} + {1'b0, pf_horizontal_delta[p_coord_w-1:16]} +
    {{(p_coord_w-16){1'b0}}, prefetch_horizontal_low_carry_q};
  assign pf_horizontal_sum = $signed(prefetch_horizontal_sum);
  assign prefetch_fragment_y = 32'(accepted_coordinate_q[1]) + 32'd1;
  assign {unused_prefetch_window_y_carry, prefetch_window_y} =
    {1'b0, accepted_coordinate_q[1]} + {1'b0, p_coord_w'(pf_window_dy_q)};

  // 较大通道数按缓存行预测后续像素，提前保存新进入卷积窗口的输入行。
  assign pf_stream_lookahead = i_c.windowed && i_c.input_c >= 16'd16;
  always_comb begin
    pf_distance=pf_distance_q;
    pf_x=prefetch_next_x;pf_y=pf_y_base_q;
    if (pf_crosses_row) begin
      // 跨越输入行时保留横向余量，并预测下一输出行使用的同一核位置。
      pf_x=pf_stream_lookahead ? prefetch_wrapped_x : 32'd0;
      pf_y=pf_y_wrapped_q;
    end
    // 小通道片段按核行预测，换核行时保存相应的输入横坐标。
    pf_wrap_x=pf_horizontal_sum;
    if (!pf_stream_lookahead && i_c.windowed && tile_extent_q[0]==1 && tile_extent_q[1]<=32'(i_c.group_c) &&
        i_c.kernel_w>1 && i_c.kernel_h>1 && i_c.dilation_w==1 && i_c.dilation_h==1 &&
        pf_kernel_advance_q>=32'(i_c.kernel_w) &&
        pf_kernel_advance_q<2*32'(i_c.kernel_w)) begin
      pf_x=pf_wrap_x<0 ? 0 : 32'(pf_wrap_x);
      pf_y=prefetch_fragment_y;
    end
    // 小通道的跨步窗口预测后续两个输出位置，字偏移决定预测距离。

    pf_ahead_two=!pf_distance[0];
    pf_wrap_once=output_coordinate_q[0]==32'(i_last_output_col_q) ||
      (pf_ahead_two && output_coordinate_q[0]==32'(i_second_last_col_q));
    pf_wrap_twice=i_c.output_w==1 && pf_ahead_two;
    pf_window_x=pf_horizontal_sum;
    pf_window_y=accepted_coordinate_q[1]+$signed(p_coord_w'(pf_window_dy_q));
    pf_window_y=$signed(prefetch_window_y);
    if(pf_window_ahead_q) begin pf_x=32'(pf_window_x);pf_y=32'(pf_window_y);end
    pf_coordinate_valid=accepted_coordinate_q[0]>=0 && accepted_coordinate_q[1]>=0 && accepted_coordinate_q[0]<$signed(p_coord_w'(i_c.input_w)) &&
      accepted_coordinate_q[1]<$signed(p_coord_w'(i_c.input_h)) &&
      (!pf_window_ahead_q || (pf_window_row_valid_q && pf_window_x>=0 && pf_window_y>=0));
    // 输入范围成立时横坐标高段为零，窗口符号仅需位移高段和已保存的低段进位。
    // 含未知位的坐标、行宽或算术输入使用完整关系式，保留原有四态传播。
    pf_coordinate_valid=
              accepted_coordinate_q[0]>=0 && accepted_coordinate_q[1]>=0 &&
              accepted_coordinate_q[0]<$signed(p_coord_w'(i_c.input_w)) &&
              accepted_coordinate_q[1]<$signed(p_coord_w'(i_c.input_h)) &&
              (!pf_window_ahead_q || (pf_window_row_valid_q &&
               !(pf_horizontal_delta[p_coord_w-1] ^
                 ((&pf_horizontal_delta[p_coord_w-2:16]) && prefetch_horizontal_low_carry_q)) &&
               pf_window_y>=0));
    pf_channel=i_epoch_o_sum[4];
    // 两路缓存分别保存当前和后续通道片段，引用标签采用实际物理地址。
    pf_next_fragment=i_fragment_image_fits && reference_q.index_valid && tile_extent_q[0]==1 &&
      tile_extent_q[1]==p_line_bytes && !i_c.input_s16 &&
      ((32'(i_c.group_offset)+pfa_origin_channel)&(p_line_bytes-1))==0 &&
      pfa_origin_channel+2*p_line_bytes<=32'(i_c.group_c) &&
      (!pf_window_ahead_q || pf_distance==p_line_bytes/4);
  end

  // 换核位移、预取距离和负一常量先压缩为两个操作数，完整结果在准备阶段保存。
  assign fragment_distance = 33'(pf_distance_q);
  assign fragment_xor = ~(i_tap_wrap_dx ^ fragment_distance);
  assign fragment_carry = i_tap_wrap_dx | fragment_distance;
  assign fragment_delta = fragment_xor + (fragment_carry << 1);

  // 预取状态和输出有效位复位，流水数据按状态选择在时钟边沿保存。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      o_prefetch_phase_int <= '0;
      pf_offer_valid <= 1'b0;
    end else if (i_cfg_valid && i_cfg_ready) begin
      o_prefetch_phase_int <= '0;
      pf_offer_valid <= 1'b0;
    end else case (o_prefetch_phase_int)
      0: if (i_cache_port_valid && i_cache_port_ready && i_c.prefetch_enable) o_prefetch_phase_int <= 1;
      1: o_prefetch_phase_int <= 2;
      2: o_prefetch_phase_int <= 3;
      3: o_prefetch_phase_int <= 4;
      4: o_prefetch_phase_int <= 5;
      5: o_prefetch_phase_int <= 6;
      6: o_prefetch_phase_int <= 7;
      7: o_prefetch_phase_int <= 8;
      8: o_prefetch_phase_int <= 9;
      9: o_prefetch_phase_int <= 10;
      10: o_prefetch_phase_int <= 11;
      11: begin
        pf_offer_valid <= fragment_q || (coordinate_valid_q &&
            (o_pf_addr_int >> $clog2(p_line_bytes)) != (reference_q.address >> $clog2(p_line_bytes)));
        o_prefetch_phase_int <= 12;
      end
      default: o_prefetch_phase_int <= 0;
    endcase
  end
  always_ff @(posedge i_clk) begin
    if (!i_rst_n) begin
    end else if (i_cfg_valid && i_cfg_ready) begin
    end else begin
      case (o_prefetch_phase_int)
        0: if (i_cache_port_valid && i_cache_port_ready && i_c.prefetch_enable) begin
          // 预取上下文与实际接收地址同时保存，连续换行和换描述符时使用新坐标。
          accepted_coordinate_q[0] <= !p_register_cache_request && i_incoming_context ? i_incoming_ix :
              !p_register_cache_request && i_request_row_context ? i_next_row_ix : i_ix;
          accepted_coordinate_q[1] <= !p_register_cache_request ? i_request_y : i_iy;
          channel_q[0] <= !p_register_cache_request && i_incoming_context ? i_incoming_ch :
              !p_register_cache_request && i_request_row_context ? i_ch0 :
              !p_register_cache_request && i_request_stream_context ? i_stream_channel_full : i_ch;
          pfa_origin_channel <= !p_register_cache_request && i_incoming_context ? i_incoming_ch : i_ch0;
          output_coordinate_q[0] <= !p_register_cache_request && i_incoming_next_position_fast && i_incoming_context ?
              {16'd0, i_window_next_x} : !p_register_cache_request &&
              (i_request_row_context || (i_incoming_context && i_incoming_next_tile_fast)) ?
              (i_row_wrap ? 32'd0 : i_ox+32'd1) : i_ox;
          output_coordinate_q[1] <= !p_register_cache_request ? i_request_output_y : i_oy;
          pfa_kernel_x <= !p_register_cache_request && i_incoming_context ? i_incoming_kx :
              !p_register_cache_request && i_request_row_context ? i_kx0 : i_kx;
          pfa_kernel_y <= !p_register_cache_request && i_incoming_context ? 16'(i_incoming_ky) :
              !p_register_cache_request && i_request_row_context ? i_ky0_q : i_ky_q;
          tile_extent_q[0] <= !p_register_cache_request && i_incoming_context ? 32'(i_tile_rows) : 32'(i_rows_q);
          tile_extent_q[1] <= !p_register_cache_request && i_incoming_context ?
              (i_tile_cols=='0 ? 32'(p_size) : 32'(i_tile_cols)) : 32'(i_cols_q);
          reference_q.address <= p_register_cache_request ? i_request_addr_q : i_cache_req_addr;
          reference_q.index <= p_register_cache_request ? i_request_index_q : i_req_index;
          reference_q.epoch <= p_register_cache_request ? i_request_epoch_q : i_req_epoch;
          reference_q.index_valid <= p_register_cache_request ? i_request_index_valid_q : i_req_index_valid;
        end
        1: begin
          prefetch_wrap_base_q <= prefetch_wrap_base;
          prefetch_base_no_borrow_q <= prefetch_x_carry[0];
          pf_y_delta_q <= pf_y_delta;
          pf_y_wrap_delta_q <= pf_y_wrap_delta;
          pf_distance_q <= pf_stream_lookahead ? 32'd4 :
              (i_c.windowed ? 1+(((channel_q[0]-pfa_origin_channel)<<i_c.input_s16)>>2) : 32'd1);
        end
        2: begin
          // 窗口模式与位移在同一既有阶段保存，后级只选择稳定的运算输入。
          pf_window_ahead_q <= pf_window_ahead;
          pf_y_base_q <= pf_prepare_o_sum[0];
          pf_y_wrapped_q <= pf_prepare_o_sum[1];
          pf_kernel_advance_q <= pf_prepare_o_sum[2];
          // 固定提前四个缓存行的像素范围，最长限制为一行，便于逐行迭代。
          if (pf_stream_lookahead)
            pf_step_q <= (i_pf_step_base << 2) > {16'd0,i_c.input_w} ?
                {16'd0,i_c.input_w} : i_pf_step_base << 2;
          else
            pf_step_q <= i_pf_step_base * pf_distance_q;
          pf_fragment_dx_q <= fragment_delta;
          pf_window_dx_q <= pf_window_dx_next;
          pf_window_dy_q<=pf_wrap_twice ? (17'(i_c.stride_h)<<1) :
                            pf_wrap_once ? 17'(i_c.stride_h) : 17'd0;
          pf_window_row_valid_q<=pf_wrap_twice ?
              (i_c.output_h>1 && output_coordinate_q[1]<32'(i_second_last_row_q)) :
              (!pf_wrap_once || output_coordinate_q[1]<32'(i_last_output_row_q));
        end
        3: begin
          prefetch_horizontal_low_carry_q <= prefetch_horizontal_low_carry;
        end
        4: begin
          projected_coordinate_q[0] <= pf_x;
          projected_coordinate_q[1] <= pf_y;
          channel_q[1] <= pf_channel;
          reference_rank_q <= i_rank_result[1];
          fragment_q <= pf_next_fragment;
          coordinate_valid_q <= pf_coordinate_valid;
        end
        6: begin
          o_pf1_pixel_int <= i_prefetch_pixel_sum;
          o_pf1_rank_int <= i_rank_result[1];
          coordinate_valid_q <= coordinate_valid_q &&
              projected_coordinate_q[0] < 32'(i_c.input_w) &&
              projected_coordinate_q[1] < 32'(i_c.input_h);
        end
        8: o_pf_address_term_int <= i_shared_channel_product[1][31:0];
        9: o_pf_address_term_int <= i_prefetch_byte_offset;
        10: o_pf_addr_int <= pf_address_calc;
        default: ;
      endcase
    end
  end

  always_comb begin
    pf_address_calc=i_prefetch_address_sum;
    o_pf_index_valid_int=reference_q.index_valid; o_pf_index_int=o_pf1_pixel_int; o_pf_epoch_int=reference_q.epoch;
    if (i_short_pixel_q)
      o_pf_index_int=o_pf1_pixel_int>>i_window_index_shift_q;
    if (!coordinate_valid_q && fragment_q) begin
      pf_address_calc=reference_q.address;o_pf_index_int=reference_q.index;o_pf_epoch_int=reference_q.epoch;
    end
    o_pf_valid_int=o_prefetch_phase_int==12 && pf_offer_valid;
  end


  assign o_pf1_pixel = o_pf1_pixel_int;
  assign o_pf1_rank = o_pf1_rank_int;
  assign o_pf_addr = o_pf_addr_int;
  assign o_pf_address_term = o_pf_address_term_int;
  assign o_pf_epoch = o_pf_epoch_int;
  assign o_pf_index = o_pf_index_int;
  assign o_pf_index_valid = o_pf_index_valid_int;
  assign o_pf_valid = o_pf_valid_int;
  assign o_prefetch_phase = o_prefetch_phase_int;
endmodule

`default_nettype wire
