`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/request/conv_im2col_request_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (9 modules).

// --- conv_im2col_address_sources.sv ---
// 地址资格独立译码，行位置不参与描述符候选数据的计算。
module conv_im2col_address_sources (
  input wire i_tap, // 选择下一卷积核位置。
  input wire i_incoming, // 选择正在接收的描述符。
  input wire i_row, // 选择下一输出行地址。
  input wire i_stream, // 选择连续读取地址。
  input wire i_row_metadata, // 保存请求时选择下一行元数据。
  output wire [4:0] o_cache, // 缓存地址的五个来源选择位。
  output wire [4:0] o_saved // 保存请求地址的五个来源选择位。
);
  assign o_cache[0] = !i_tap && i_incoming;
  assign o_cache[1] = i_tap;
  assign o_cache[2] = !i_tap && !i_incoming && i_row;
  assign o_cache[3] = !i_tap && !i_incoming && !i_row && i_stream;
  assign o_cache[4] = !i_tap && !i_incoming && !i_row && !i_stream;
  assign o_saved[0] = !i_row_metadata && !i_tap && i_incoming;
  assign o_saved[1] = !i_row_metadata && i_tap;
  assign o_saved[2] = i_row_metadata;
  assign o_saved[3] = !i_row_metadata && !i_tap && !i_incoming && i_stream;
  assign o_saved[4] = !i_row_metadata && !i_tap && !i_incoming && !i_stream;
endmodule

// --- conv_request_index_register.sv ---
// 在请求保存边沿同时寄存像素位置和窗口缩放格式，随后组合生成完整索引。
// 像素来源选择与动态移位分居寄存器两侧，保持同周期请求元数据和四态传播。
module conv_request_index_register (
  input wire i_clk, // 请求元数据寄存器时钟
  input wire i_write, // 当前边沿允许替换请求元数据
  input wire [31:0] i_pixel, // 当前请求在窗口缩放之前的完整像素位置
  input wire i_short_pixel, // 当前请求需要按窗口粒度缩放像素位置
  input wire [4:0] i_shift, // 与当前像素对应的窗口右移位数
  input wire [31:0] i_reference, // 与像素和格式对应的完整索引，保留未知输入传播
  output wire [31:0] o_index, // 当前保存请求的完整窗口索引
  output wire [31:0] o_pixel // 当前保存请求在窗口缩放之前的完整像素位置
);

  logic [31:0] o_index_int;
  logic [31:0] pixel_q, reference_q;
  logic known_q;
  logic [4:0] shift_q;
  assign o_pixel = pixel_q;

  always_ff @(posedge i_clk) begin
    if (i_write) begin
      pixel_q <= i_pixel;
      shift_q <= i_shift & {5{i_short_pixel}};
      known_q <= 1'b1;
      reference_q <= i_reference;
    end
  end

  always_comb begin
    o_index_int = reference_q;
    case (known_q)
      1'b1: o_index_int = pixel_q >> shift_q;
      default: begin end
    endcase
  end

  assign o_index = o_index_int;
endmodule

// --- conv_im2col_rank_stage.sv ---
// 保存带完整窗口顺序的请求；停顿期间保持整项数据。
module conv_im2col_rank_stage #(
  parameter int unsigned p_width = 163
) (
  input wire i_clk,
  input wire i_rst_n,
  input wire i_bypass,
  input wire i_valid,
  output wire o_ready,
  input wire [p_width-1:0] i_data,
  output wire o_valid,
  input wire i_ready,
  output wire [p_width-1:0] o_data
);
  logic saved_valid;
  logic [p_width-1:0] saved_data;
  logic save_valid;

  // 空缓冲可直接发送窗口请求；未完成的请求保存在本级。
  assign o_ready = !saved_valid || i_ready;
  assign o_valid = i_rst_n && (saved_valid || (i_bypass && i_valid));
  assign o_data = (i_rst_n && !saved_valid && i_bypass && i_valid) ? i_data : saved_data;
  assign save_valid = o_ready && i_valid && (saved_valid || !i_bypass || !i_ready);
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) saved_valid <= 1'b0;
    else if (o_ready) saved_valid <= save_valid;
  end
  always_ff @(posedge i_clk) begin
    if (o_ready && i_valid) saved_data <= i_data;
  end
endmodule

// --- conv_im2col_future_request.sv ---
// 等待当前数据字时，允许将同一运行项的下一次读取提前保存到已有请求寄存器。
// 一位状态记录下一次读取是否已经保存，当前输出真正推进后开始新的预约周期。
module conv_im2col_future_request #(
  parameter bit p_enabled = 1'b1
) (
  input wire i_clk, // 请求预约状态时钟
  input wire i_rst_n, // 低有效异步复位
  input wire [3:0] i_clear, // 配置接收、运行错误、返回错误和分块提交的清空条件
  input wire i_wait, // 当前运行项正在等待已有读取的响应
  input wire i_selected, // 当前输出推进后需要新的完整数据字
  input wire i_row_reserved, // 连续像素读取已经占用或即将占用请求寄存器
  input wire i_capture_ready, // 既有请求寄存器允许保存下一次读取
  input wire i_consume, // 当前运行输出在本周期被下游接收
  output wire o_issue, // 下一次读取需要保存到既有请求寄存器
  output wire o_preissued // 当前运行项的下一次读取已经保存
);

  logic o_issue_int;
  logic o_preissued_int;
  if (p_enabled) begin : g_enabled
    logic issued_q;
    always_comb begin
      o_preissued_int = 1'b0;
      case (issued_q && !(|i_clear))
        1'b1: o_preissued_int = 1'b1;
        default: begin end
      endcase
    end
    always_comb begin
      o_issue_int = 1'b0;
      case (i_wait && i_selected && !i_row_reserved && !issued_q && !(|i_clear))
        1'b1: o_issue_int = 1'b1;
        default: begin end
      endcase
    end
    always_ff @(posedge i_clk or negedge i_rst_n) begin
      if (!i_rst_n) issued_q <= 1'b0;
      else if ((|i_clear) || i_consume) issued_q <= 1'b0;
      else if (o_issue_int && i_capture_ready) issued_q <= 1'b1;
    end
  end else begin : g_disabled
    assign o_issue_int = 1'b0;
    assign o_preissued_int = 1'b0;
  end

  assign o_issue = o_issue_int;
  assign o_preissued = o_preissued_int;
endmodule

// --- conv_im2col_request_payload.sv ---
// 准备普通请求、连续像素首项和后续项的地址与像素位置并选择输出。
module conv_im2col_request_payload #(
  parameter int unsigned p_word_shift = 4,
  parameter bit p_control_select = 1'b0
) (
  input wire [2:0] i_select,
  input wire i_issue,
  input wire i_continuing,
  input wire [31:0] i_address,
  input wire [31:0] i_pixel,
  input wire [31:0] i_seed_address,
  input wire [31:0] i_seed_pixel,
  input wire [31:0] i_saved_address,
  input wire [31:0] i_saved_pixel,
  output wire [31:0] o_address,
  output wire [31:0] o_pixel
);

  logic [31:0] o_address_int;
  logic [31:0] o_pixel_int;
  logic [31:p_word_shift] next_word;
  logic [31:0] next_pixel;
  assign next_word = i_saved_address[31:p_word_shift] + (32-p_word_shift)'(1);
  assign next_pixel = i_saved_pixel + 32'd1;
  always_comb begin
    if (p_control_select) begin
      if (!i_issue) begin
        o_address_int = i_address;
        o_pixel_int   = i_pixel;
      end else if (i_continuing) begin
        o_address_int = {next_word, {p_word_shift{1'b0}}};
        o_pixel_int   = next_pixel;
      end else begin
        o_address_int = i_seed_address;
        o_pixel_int   = i_seed_pixel;
      end
    end else begin
      o_address_int = ({32{i_select[0]}} & i_address) |
                  ({32{i_select[1]}} & i_seed_address) |
                  ({32{i_select[2]}} & {next_word, {p_word_shift{1'b0}}});
      o_pixel_int   = ({32{i_select[0]}} & i_pixel) |
                  ({32{i_select[1]}} & i_seed_pixel) |
                  ({32{i_select[2]}} & next_pixel);
    end
  end
  logic unused_low_saved;
  assign unused_low_saved = ^{i_saved_address[p_word_shift-1:0], i_select, i_issue, i_continuing};

  assign o_address = o_address_int;
  assign o_pixel = o_pixel_int;
endmodule

// --- conv_im2col_request_write_enable.sv ---
// 直接根据请求槽位与连续读取状态生成字段写入许可，保持请求有效位的原周期。
// 地址和元数据分别计算最终许可，使晚到的普通请求有效位只经过一次六输入归并。
module conv_im2col_request_write_enable #(
  parameter bit p_metadata = 1'b0 // 元数据模式在连续请求已经启动时保持当前事件信息
) (
  input wire i_capture_ready, // 请求槽位为空或当前项目可以消费、取消
  input wire i_lookahead_active, // 连续像素提前读取上下文有效
  input wire i_error, // 当前任务已经记录错误
  input wire i_lookahead_issue, // 连续读取候选需要保存为下一请求
  input wire i_request_valid, // 普通运行项或描述符需要发出请求
  input wire i_lookahead_preissued, // 普通运行项对应的请求已经提前发出
  output wire o_write // 当前边沿允许保存所选字段组
);
  logic request_valid, capture;

  assign request_valid = !i_error &&
      (i_lookahead_issue || (i_request_valid && !i_lookahead_preissued));
  assign capture = i_capture_ready && (!i_lookahead_active || request_valid);
  assign o_write = p_metadata ?
      capture && !(i_lookahead_active && i_lookahead_issue) : capture;
endmodule

// --- conv_im2col_request_preissued.sv ---
// 将已经发出请求的范围资格与配置、错误和分块提交条件在末级合并。
// 候选明确有效且各项清空条件均无效时，运行状态可以复用已经发出的请求。
module conv_im2col_request_preissued (
  input wire i_candidate, // 当前提前请求覆盖下一分块行
  input wire [3:0] i_clear, // 配置接收、运行错误、返回错误和分块提交的清空条件
  output wire o_preissued // 下一分块行已具备有效的提前请求
);

  logic o_preissued_int;
  always_comb begin
    o_preissued_int = 1'b0;
    case (i_candidate && !(|i_clear))
      1'b1: o_preissued_int = 1'b1;
      default: begin end
    endcase
  end

  assign o_preissued = o_preissued_int;
endmodule

// --- conv_im2col_format_match.sv ---
// 将完整格式字段按六位并行比较固定值，再归并各组的不匹配结果。
// 各组直接接收原始字段，常量各位的极性包含在本组比较函数中。
module conv_im2col_format_match #(
  parameter int unsigned p_width = 117, // 完整格式字段的总位数
  parameter logic [p_width-1:0] p_match = '0 // 各输入位需要匹配的固定值
) (
  input wire [p_width-1:0] i_value, // 按固定顺序连接的完整原始字段
  output wire o_match // 所有字段均符合固定值时有效
);
  localparam int unsigned p_group_width = 6;
  localparam int unsigned p_groups = (p_width+p_group_width-1)/p_group_width;
  logic [p_groups-1:0] group_mismatch;

  for (genvar group = 0; group < p_groups; group++) begin : g_group
    localparam int unsigned p_first = group*p_group_width;
    localparam int unsigned p_count = p_width-p_first < p_group_width ?
        p_width-p_first : p_group_width;
    assign group_mismatch[group] = |(i_value[p_first+:p_count] ^ p_match[p_first+:p_count]);
  end
  zero_reduce #(.p_width(p_groups), .p_group_width(6)) u_mismatch_zero (
    .i_value(group_mismatch), .o_zero(o_match)
  );
endmodule

// --- conv_im2col_lookahead_issue.sv ---
// 根据当前上下文选择首项或后续项范围，并同时检查格式、运行状态和清空条件。
// 上下文状态明确有效时选择后续项范围，其余状态使用首项范围。
module conv_im2col_lookahead_issue (
  input wire i_format_ready, // 格式与分块字段满足连续读取条件
  input wire i_stream, // 当前运行项处于等待或输出缓存数据的阶段
  input wire i_active, // 已建立连续读取上下文
  input wire i_seed_range, // 首项符合下一行资格和行号范围
  input wire i_continuing_range, // 后续项位于分块和图像空间范围内
  input wire i_clear, // 当前周期清空连续读取状态
  output wire o_issue // 全部发出条件明确有效时保存当前候选
);

  logic o_issue_int;
  logic selected_range;

  always_comb begin
    selected_range = i_seed_range;
    if (i_active) begin
      selected_range = i_continuing_range;
    end
  end
  always_comb begin
    o_issue_int = 1'b0;
    case (i_format_ready && i_stream && !i_clear && selected_range)
      1'b1: o_issue_int = 1'b1;
      default: begin end
    endcase
  end

  assign o_issue = o_issue_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/request/context/conv_im2col_request_index.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
module conv_im2col_request_index #(
  parameter int p_coord_width = 35,
  parameter bit p_register_descriptor = 1'b0,
  parameter bit p_descriptor_preview = 1'b0
) (
  input wire i_short_pixel,
  input wire [4:0] i_index_shift,
  input wire i_descriptor,
  input wire i_row,
  input wire i_tap,
  input wire [9:0] i_incoming_select,
  input wire [9:0][31:0] i_incoming_pixel,
  input wire [9:0][p_coord_width-1:0] i_incoming_y,
  input wire [31:0] i_saved_pixel,
  input wire [2:0][31:0] i_running_pixel,
  input wire [2:0][p_coord_width-1:0] i_running_y,
  input wire [31:0] i_current_index,
  output wire [31:0] o_incoming_index,
  output wire [31:0] o_request_index,
  output wire [31:0] o_request_pixel,
  output wire [p_coord_width-1:0] o_request_y
);
  logic [4:0] effective_shift;
  assign effective_shift = i_index_shift & {5{i_short_pixel}};

  if (p_register_descriptor && p_descriptor_preview) begin : g_registered_preview
    logic [31:0] incoming_pixel, request_pixel;
    logic [p_coord_width-1:0] incoming_y;
    logic unused_reg_preview_inputs;
    assign unused_reg_preview_inputs = ^{i_incoming_select, i_saved_pixel, i_current_index};
    assign incoming_pixel = i_incoming_pixel[0];
    assign incoming_y     = i_incoming_y[0];
    assign request_pixel  = i_descriptor ? incoming_pixel :
                            i_row        ? i_running_pixel[0] :
                            i_tap        ? i_running_pixel[1] : i_running_pixel[2];
    assign o_request_y    = i_descriptor ? incoming_y :
                            i_row        ? i_running_y[0] :
                            i_tap        ? i_running_y[1] : i_running_y[2];
    assign o_request_pixel  = request_pixel;
    assign o_request_index  = request_pixel >> effective_shift;
    assign o_incoming_index = o_request_index;
  end else if (!p_register_descriptor) begin : g_parallel_descriptor
    logic [31:0] incoming_pixel, request_pixel;
    logic [p_coord_width-1:0] incoming_y;
    logic unused_direct_inputs;
    assign unused_direct_inputs = ^{i_saved_pixel, i_current_index};
    always_comb begin
      incoming_pixel = 32'd0;
      incoming_y     = '0;
      for (int c = 0; c < 10; c++) begin
        if (i_incoming_select[c]) begin
          incoming_pixel |= i_incoming_pixel[c];
          incoming_y     |= i_incoming_y[c];
        end
      end
    end
    assign request_pixel    = i_descriptor ? incoming_pixel :
                              i_row        ? i_running_pixel[0] :
                              i_tap        ? i_running_pixel[1] : i_running_pixel[2];
    assign o_request_y      = i_descriptor ? incoming_y :
                              i_row        ? i_running_y[0] :
                              i_tap        ? i_running_y[1] : i_running_y[2];
    assign o_request_pixel  = request_pixel;
    assign o_incoming_index = incoming_pixel >> effective_shift;
    assign o_request_index  = request_pixel >> effective_shift;
  end else begin : g_registered_descriptor
    logic [31:0] request_pixel;
    logic unused_reg_desc_inputs;
    assign unused_reg_desc_inputs = ^{i_descriptor, i_incoming_select, i_incoming_pixel, i_incoming_y, i_current_index};
    assign request_pixel    = i_row ? i_running_pixel[0] :
                              i_tap ? i_running_pixel[1] : i_running_pixel[2];
    assign o_request_y      = i_row ? i_running_y[0] :
                              i_tap ? i_running_y[1] : i_running_y[2];
    assign o_request_pixel  = request_pixel;
    assign o_incoming_index = i_saved_pixel >> effective_shift;
    assign o_request_index  = request_pixel >> effective_shift;
  end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/request/context/conv_im2col_request_context.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
module conv_im2col_request_context #(
  parameter int p_coord_width = 35,
  parameter int p_line_bytes = 128,
  parameter bit p_register_descriptor = 1'b1
) (
  input wire conv_im2col_pkg::conv_cfg_t i_configuration,
  input wire i_descriptor,
  input wire i_row_metadata,
  input wire i_tap,
  input wire i_row,
  input wire i_stream,
  input wire [9:0] i_select,
  input wire [9:0][31:0] i_address_candidate,
  input wire [9:0][31:0] i_pixel_candidate,
  input wire [9:0][p_coord_width-1:0] i_y_candidate,
  input wire [31:0] i_incoming_address,
  input wire [31:0] i_incoming_pixel,
  input wire [p_coord_width-1:0] i_incoming_y,
  input wire [31:0] i_cache_address_reference,
  input wire [31:0] i_next_tap_address,
  input wire [31:0] i_next_row_address,
  input wire [31:0] i_stream_address,
  input wire [31:0] i_address,
  input wire [2:0][31:0] i_pixel,
  input wire [2:0][p_coord_width-1:0] i_y,
  input wire [3:0][31:0] i_epoch_sum,
  input wire i_short_pixel,
  input wire [4:0] i_index_shift,
  input wire i_index_valid,
  input wire i_next_position,
  input wire i_next_tile,
  input wire i_row_wrap,
  input wire [15:0] i_window_y,
  input wire [31:0] i_output_y,
  output wire [31:0] o_cache_address,
  output wire [31:0] o_request_address,
  output wire signed [p_coord_width-1:0] o_request_y,
  output wire [31:0] o_output_y,
  output wire [31:0] o_index,
  output wire [31:0] o_request_pixel,
  output wire [31:0] o_epoch,
  output wire o_index_valid
);
  logic [31:0] incoming_address_selected;
  logic [31:0] request_index_selected, incoming_req_index;
  logic [p_coord_width-1:0] request_y_selected;
  logic [31:0] epoch_raw;
  logic unused_ctx_inputs;

  assign unused_ctx_inputs = ^{i_cache_address_reference, i_incoming_y, incoming_req_index};

  begin : g_reg_incoming_addr
    logic unused_addr_cands;
    assign unused_addr_cands = ^i_address_candidate;
    assign incoming_address_selected = i_incoming_address;
    end

  logic [4:0] cache_select, request_select;
  conv_im2col_address_sources u_sources (
    .i_tap(i_tap), .i_incoming(i_descriptor),
    .i_row(i_row), .i_stream(i_stream),
    .i_row_metadata(i_row_metadata),
    .o_cache(cache_select), .o_saved(request_select)
  );

  logic [31:0] base_address_selected;
  always_comb begin
    base_address_selected = i_address;
    if (cache_select[0])      base_address_selected = incoming_address_selected;
    else if (cache_select[1]) base_address_selected = i_next_tap_address;
    else if (cache_select[2]) base_address_selected = i_next_row_address;
    else if (cache_select[3]) base_address_selected = i_stream_address;
  end
  assign o_cache_address   = base_address_selected;
  assign o_request_address = request_select[2] ? i_next_row_address : base_address_selected;

  conv_im2col_request_index #(
    .p_coord_width(p_coord_width),
    .p_register_descriptor(p_register_descriptor), .p_descriptor_preview(p_register_descriptor)
  ) u_request_index (
    .i_short_pixel(i_short_pixel), .i_index_shift(i_index_shift),
    .i_descriptor(i_descriptor), .i_row(i_row_metadata),
    .i_tap(i_tap), .i_incoming_select(i_select),
    .i_incoming_pixel(i_pixel_candidate), .i_incoming_y(i_y_candidate),
    .i_saved_pixel(i_incoming_pixel), .i_running_pixel({i_pixel[2], i_pixel[1], i_pixel[0]}),
    .i_running_y({i_y[2], i_y[1], i_y[0]}), .i_current_index(32'd0),
    .o_incoming_index(incoming_req_index), .o_request_index(request_index_selected),
    .o_request_pixel(o_request_pixel),
    .o_request_y(request_y_selected)
  );

  always_comb begin
    if (i_descriptor)        epoch_raw = i_next_position ? i_epoch_sum[0] : i_epoch_sum[1];
    else if (i_row_metadata) epoch_raw = i_epoch_sum[1];
    else if (i_tap)          epoch_raw = {16'd0, i_configuration.group_offset};
    else if (i_stream)       epoch_raw = i_epoch_sum[3];
    else                     epoch_raw = i_epoch_sum[2];
  end

  assign o_epoch       = i_short_pixel ? 32'd0 : ((epoch_raw << i_configuration.input_s16) >> $clog2(p_line_bytes));
  assign o_request_y   = $signed(request_y_selected);
  assign o_index       = request_index_selected;
  assign o_index_valid = i_index_valid;
  assign o_output_y    = i_descriptor ?
    (i_next_position ? {16'd0, i_window_y} :
     i_next_tile ? (i_row_wrap ? i_output_y + 32'd1 : i_output_y) : i_output_y) :
    (i_row_metadata && i_row_wrap ? i_output_y + 32'd1 : i_output_y);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/request/conv_im2col_payload_select.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 选择当前操作的卷积核列和通道组地址，描述符来源在同一组候选中并行归并。
module conv_im2col_payload_select #(
  parameter bit p_register_descriptor = 1'b0
) (
  input wire conv_im2col_frontend_pkg::st_t i_state, // 当前前端运行状态。
  input wire i_descriptor, // 当前操作选用描述符准备数据。
  input wire [9:0] i_select, // 十个描述符来源的选择位。
  input wire [9:0][15:0] i_kernel_candidate, // 十个描述符来源的卷积核列候选。
  input wire [9:0][31:0] i_group_candidate, // 十个描述符来源的通道组地址候选。
  input wire [15:0] i_saved_kernel_column, // 已准备描述符的卷积核列。
  input wire i_chunk_end, // 当前传输到达输出行末。
  input wire i_kernel_shape_valid, // 卷积核宽度支持位移解码。
  input wire [15:0] i_decoded_kernel_column, // 按配置掩码得到的卷积核列。
  input wire [5:0] i_kernel_decode, // 三列卷积核的行列解码结果。
  input wire [31:0] i_decode_inner, // 通用除法解码得到的余数。
  input wire [31:0] i_initial_kernel_column, // 分块初始卷积核列。
  input wire [31:0] i_kernel_column, // 当前卷积核列。
  input wire i_tap_wrap, // 卷积核位置沿列推进时换行。
  input wire [31:0] i_group_base, // 当前输入像素的通道组起始地址。
  input wire [31:0] i_next_row_group, // 下一输出行的通道组地址。
  input wire [31:0] i_next_tap_address, // 下一卷积核位置的输入地址。
  input wire [1:0][31:0] i_group_reference, // 运行阶段选择的当前核位置和行起点地址。
  output wire [15:0] o_kernel_column, // 当前操作需要保存的卷积核列。
  output wire [1:0][31:0] o_group // 当前核位置和行起点需要保存的通道组地址。
);
  import conv_im2col_frontend_pkg::*;
  logic [15:0] kernel_column_reference;

  // 卷积核列数据按运行阶段预选，各保存条件仅控制寄存器写入。
  always_comb begin
    kernel_column_reference = 16'(i_kernel_column + 1);
    if (i_tap_wrap) kernel_column_reference = 16'd0;
    if (i_chunk_end) kernel_column_reference = 16'(i_initial_kernel_column);
    if (i_state[$clog2(K_DECODE)]) begin
      kernel_column_reference = 16'(i_kernel_decode[1:0]);
      if (i_kernel_shape_valid) kernel_column_reference = i_decoded_kernel_column;
    end
    if (i_state[$clog2(K_WAIT)]) kernel_column_reference = 16'(i_decode_inner);
    if (i_descriptor) kernel_column_reference = 16'(i_saved_kernel_column);
  end

    assign o_kernel_column = kernel_column_reference;
    assign o_group[1] = i_group_reference[1];
    assign o_group[0] = i_group_reference[0];
  

endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/request/conv_im2col_row_request.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 提前保存下一输出行的缓存请求地址、像素索引和边界状态。
// 行推进时选择两步候选，连续单拍输出仍能每周期使用已寄存的下一行请求。
module conv_im2col_row_request #(
  parameter int p_coord_width = 35,
  parameter bit p_enabled = 1'b1
) (
  input wire i_clk, // 行请求寄存器时钟
  input wire i_rst_n, // 低有效异步复位
  input wire i_cfg_fire, // 当前周期接收新配置
  input wire i_error, // 当前任务发生错误
  input wire conv_im2col_pkg::conv_cfg_t i_configuration, // 当前卷积尺寸和空间步长
  input wire [1:0] i_step_phase, // 地址增量的配置准备阶段
  input wire i_base_valid, // 当前输出行起点地址有效
  input wire i_coordinate_valid, // 当前输入坐标与地址对应
  input wire i_geometry, // 当前描述符使用逐项几何计算
  input wire i_tile_commit, // 当前周期提交准备描述符
  input wire i_commit_next_row, // 提交项继承当前末行的下一空间位置
  input wire i_advance, // 当前输出被接收并推进至下一行
  input wire i_row_wrap, // 当前输出列推进时换行
  input wire [15:0] i_output_x, // 当前输出列坐标
  input wire [15:0] i_second_last_x, // 输出倒数第二列坐标
  input wire [31:0] i_base_address, // 当前输出行起点的字节地址
  input wire [31:0] i_base_pixel, // 当前输出行起点的线性像素索引
  input wire [1:0][p_coord_width-1:0] i_base_coordinate, // 当前输出行起点的输入列、行坐标
  input wire signed [32:0] i_wrap_dx, // 输出换行时的输入列位移
  input wire signed [32:0] i_pair_dx, // 两个输出位置内换行一次的输入列位移
  input wire signed [32:0] i_wrap_pixels, // 输出换行时的线性像素位移
  input wire [31:0] i_step_bytes, // 输出沿列推进的字节位移
  input wire [31:0] i_wrap_bytes, // 输出换行时的字节位移
  input wire [31:0] i_next_address, // 当前运行项计算出的下一行地址
  input wire [31:0] i_next_pixel, // 当前运行项计算出的下一行像素索引
  input wire [p_coord_width-1:0] i_next_y, // 当前运行项计算出的下一输入行坐标
  input wire i_next_padding, // 下一行起点需要填充
  output wire o_valid, // 下一行请求的寄存内容有效
  output wire [31:0] o_address, // 已准备的下一行字节地址
  output wire [31:0] o_pixel, // 已准备的下一行像素索引
  output wire [p_coord_width-1:0] o_y, // 已准备的下一输入行坐标
  output wire o_padding // 已准备的下一行填充标志
);
  if (p_enabled) begin : g_registered
    logic [31:0] pair_bytes_q, pair_pixels_q;
    logic [31:0] double_address, double_pixel;
    logic [1:0][p_coord_width-1:0] double_coordinate;
    logic [1:0] coordinate_valid;
    logic wraps_once, wraps_twice, context_valid, select_double;
    logic valid_q, padding_q;
    logic [31:0] address_q, pixel_q;
    logic [p_coord_width-1:0] y_q;

    // 配置乘积完成后保存两步位移，运行阶段只执行一次地址加法。
    always_ff @(posedge i_clk) begin
      if (i_step_phase == 2'd0) begin
        pair_bytes_q <= i_wrap_bytes + i_step_bytes;
        pair_pixels_q <= 32'(i_wrap_pixels) + 32'(i_configuration.stride_w);
      end
    end
    // 三种两步位置各自完成地址与边界运算，输出列比较只参与末级选择。
    logic [2:0] candidate_select;
    logic [31:0] address_selected, pixel_selected;
    logic [1:0][p_coord_width-1:0] coordinate_selected;
    logic [1:0] valid_selected;
    logic [2:0][31:0] address_candidate, pixel_candidate;
    logic [2:0][2*p_coord_width-1:0] coordinate_candidate;
    logic [2:0][1:0] valid_candidate;
    assign wraps_twice = i_configuration.output_w == 16'd1;
    assign wraps_once = i_row_wrap || i_output_x == i_second_last_x;
    assign candidate_select = {wraps_twice, !wraps_twice && wraps_once, !wraps_twice && !wraps_once};
    for (genvar candidate = 0; candidate < 3; candidate++) begin : g_candidate
      logic [31:0] address_delta, pixel_delta;
      logic [1:0][p_coord_width-1:0] coordinate_delta;
      assign address_delta = candidate == 2 ? i_wrap_bytes << 1 :
          candidate == 1 ? pair_bytes_q : i_step_bytes << 1;
      assign pixel_delta = candidate == 2 ? 32'(i_wrap_pixels) << 1 :
          candidate == 1 ? pair_pixels_q : 32'(i_configuration.stride_w) << 1;
      assign coordinate_delta[0] = candidate == 2 ? p_coord_width'(i_wrap_dx) << 1 :
          candidate == 1 ? p_coord_width'(i_pair_dx) : p_coord_width'(i_configuration.stride_w) << 1;
      assign coordinate_delta[1] = candidate == 2 ? p_coord_width'(i_configuration.stride_h) << 1 :
          candidate == 1 ? p_coord_width'(i_configuration.stride_h) : '0;
      conv_geometry_movement_add u_address (
        .i_base(i_base_address), .i_delta(address_delta), .o_sum(address_candidate[candidate])
      );
      conv_geometry_movement_add u_pixel (
        .i_base(i_base_pixel), .i_delta(pixel_delta), .o_sum(pixel_candidate[candidate])
      );
      for (genvar axis = 0; axis < 2; axis++) begin : g_coordinate
        conv_coordinate_step #(.p_width(p_coord_width)) u_step (
          .i_base(i_base_coordinate[axis]), .i_delta(coordinate_delta[axis]),
          .i_limit(axis == 0 ? i_configuration.input_w : i_configuration.input_h),
          .o_sum(coordinate_candidate[candidate][axis*p_coord_width +: p_coord_width]),
          .o_valid(valid_candidate[candidate][axis])
        );
      end
    end
    onehot_mux #(.p_choices(3), .p_width(32)) u_address_select (
      .i_select(candidate_select), .i_data(address_candidate), .o_data(address_selected)
    );
    onehot_mux #(.p_choices(3), .p_width(32)) u_pixel_select (
      .i_select(candidate_select), .i_data(pixel_candidate), .o_data(pixel_selected)
    );
    onehot_mux #(.p_choices(3), .p_width(2*p_coord_width)) u_coordinate_select (
      .i_select(candidate_select), .i_data(coordinate_candidate), .o_data(coordinate_selected)
    );
    onehot_mux #(.p_choices(3), .p_width(2)) u_valid_select (
      .i_select(candidate_select), .i_data(valid_candidate), .o_data(valid_selected)
    );

`ifdef SYNTHESIS
    assign {double_address, double_pixel, double_coordinate, coordinate_valid} =
        {address_selected, pixel_selected, coordinate_selected, valid_selected};
`else
    logic [31:0] address_reference_delta, pixel_reference_delta;
    logic [31:0] address_reference, pixel_reference;
    logic [1:0][p_coord_width-1:0] coordinate_reference_delta, coordinate_reference;
    logic [1:0] valid_reference;
    assign address_reference_delta = wraps_twice ? i_wrap_bytes << 1 :
        wraps_once ? pair_bytes_q : i_step_bytes << 1;
    assign pixel_reference_delta = wraps_twice ? 32'(i_wrap_pixels) << 1 :
        wraps_once ? pair_pixels_q : 32'(i_configuration.stride_w) << 1;
    assign coordinate_reference_delta[0] = wraps_twice ? p_coord_width'(i_wrap_dx) << 1 :
        wraps_once ? p_coord_width'(i_pair_dx) : p_coord_width'(i_configuration.stride_w) << 1;
    assign coordinate_reference_delta[1] = wraps_twice ? p_coord_width'(i_configuration.stride_h) << 1 :
        wraps_once ? p_coord_width'(i_configuration.stride_h) : '0;
    conv_geometry_movement_add u_address_reference (
      .i_base(i_base_address), .i_delta(address_reference_delta), .o_sum(address_reference)
    );
    conv_geometry_movement_add u_pixel_reference (
      .i_base(i_base_pixel), .i_delta(pixel_reference_delta), .o_sum(pixel_reference)
    );
    for (genvar axis = 0; axis < 2; axis++) begin : g_reference_coordinate
      conv_coordinate_step #(.p_width(p_coord_width)) u_step (
        .i_base(i_base_coordinate[axis]), .i_delta(coordinate_reference_delta[axis]),
        .i_limit(axis == 0 ? i_configuration.input_w : i_configuration.input_h),
        .o_sum(coordinate_reference[axis]), .o_valid(valid_reference[axis])
      );
    end
    // 未知选择位使用逐位条件合并，已知选择位使用并行结果。
    always_comb begin
      {double_address, double_pixel, double_coordinate, coordinate_valid} =
          {address_reference, pixel_reference, coordinate_reference, valid_reference};
      {double_address, double_pixel, double_coordinate, coordinate_valid} =
                  {address_selected, pixel_selected, coordinate_selected, valid_selected};
    end
`endif

    assign context_valid = i_base_valid && i_coordinate_valid && !i_geometry;
    assign select_double = i_tile_commit ? i_commit_next_row : i_advance;
    always_ff @(posedge i_clk or negedge i_rst_n) begin
      if (!i_rst_n) valid_q <= 1'b0;
      else if (i_cfg_fire || i_error) valid_q <= 1'b0;
      else if (i_tile_commit) valid_q <= context_valid && i_commit_next_row;
      else valid_q <= context_valid;
    end
    // 数据与有效位采用同一推进条件，输出背压期间继续保存同一候选。
    always_ff @(posedge i_clk) begin
      if (select_double) begin
        address_q <= double_address;
        pixel_q <= double_pixel;
        y_q <= double_coordinate[1];
        padding_q <= !(&coordinate_valid);
      end else begin
        address_q <= i_next_address;
        pixel_q <= i_next_pixel;
        y_q <= i_next_y;
        padding_q <= i_next_padding;
      end
    end
    assign o_valid = valid_q;
    assign o_address = address_q;
    assign o_pixel = pixel_q;
    assign o_y = y_q;
    assign o_padding = padding_q;

`ifdef NPU_SIM_ASSERT
    // 独立运行地址用于核对提前保存项的代际和空间位置。
    always @(posedge i_clk) if (i_rst_n && valid_q && context_valid && !i_cfg_fire && !i_error) begin
      assert (address_q == i_next_address);
      assert (pixel_q == i_next_pixel);
      assert (y_q == i_next_y);
      assert (padding_q == i_next_padding);
    end
`endif
  end else begin : g_direct
    assign o_valid = 1'b1;
    assign o_address = i_next_address;
    assign o_pixel = i_next_pixel;
    assign o_y = i_next_y;
    assign o_padding = i_next_padding;
  end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 同步保存完整缓存请求及预读字段，并利用已有请求和响应寄存级提前读取连续像素。
// 地址与索引在请求保存边沿更新，连续读取期间保留当前事件的元数据。
module conv_im2col_request_pipeline #(
  parameter int unsigned p_size = 16,
  parameter int unsigned p_count_width = $clog2(p_size+1),
  parameter int unsigned p_word_shift = 4,
  parameter int unsigned p_response_depth = 2,
  parameter bit p_registered = 1'b1,
  parameter bit p_lookahead = 1'b1,
  parameter bit p_future_request = 1'b0 // 在等待阶段提前保存同一运行项的下一次读取
) (
  input wire i_clk, // 请求流水级时钟
  input wire i_rst_n, // 低有效异步复位
  input wire i_configure, // 当前周期接收新的卷积配置
  input wire i_error, // 当前任务已经记录错误
  input wire i_response_failure, // 当前返回发生错误并停止提前请求
  input wire i_tile_commit, // 当前周期提交新的运行分块
  input wire conv_im2col_pkg::conv_cfg_t i_configuration, // 当前任务的输入格式和空间尺寸
  input wire i_request_valid, // 运行或描述符需要发出缓存请求
  input wire i_cache_ready, // 缓存允许接收请求寄存器中的项目
  input wire i_cancel, // 当前保存请求可以复用已有数据字
  input wire [31:0] i_address, // 普通请求的完整字节地址
  input wire [31:0] i_pixel, // 普通请求的完整像素位置
  input wire [31:0] i_index_reference, // 普通请求经过窗口缩放后的完整索引
  input wire i_short_pixel, // 请求索引按窗口粒度缩放
  input wire [4:0] i_index_shift, // 请求索引的窗口右移位数
  input wire i_index_valid, // 请求包含有效的窗口索引
  input wire i_geometry, // 请求使用几何预测格式
  input wire i_event_first, // 请求位于几何预测事件的首拍
  input wire [31:0] i_epoch, // 请求所属的通道纪元
  input wire [15:0] i_y, // 请求对应的输入行坐标
  input wire [31:0] i_progress, // 请求对应的输出行进度
  input wire i_stream, // 当前运行项正在等待或输出缓存数据
  input wire i_wait, // 当前运行项等待已发出的数据字
  input wire i_future, // 当前输出推进后需要读取下一个完整数据字
  input wire i_advance, // 当前运行输出已被下游接收
  input wire i_row_eligible, // 下一分块行已经具备读取资格
  input wire i_row_wrap, // 下一分块行跨越输出图像行边界
  input wire i_narrow, // 当前分块限制输出通道数量
  input wire i_past_active, // 当前输出已经越过有效归约范围
  input wire [p_count_width-1:0] i_row, // 当前运行项的分块行号
  input wire [p_count_width-1:0] i_rows, // 当前分块包含的行数
  input wire [p_count_width-1:0] i_column, // 当前输出的分块列号
  input wire [p_count_width-1:0] i_columns, // 当前分块每行的总列数
  input wire [p_count_width-1:0] i_active_columns, // 当前分块每行的有效列数
  input wire [15:0] i_channel, // 当前运行通道号
  input wire [15:0] i_initial_channel, // 分块每行起点的通道号
  input wire [p_count_width-1:0] i_next_row, // 下一分块行号
  input wire [15:0] i_next_input_x, // 下一分块行的输入列坐标
  input wire [15:0] i_output_x, // 当前输出列坐标
  input wire [31:0] i_seed_address, // 已准备的下一分块行字节地址
  input wire [31:0] i_seed_pixel, // 已准备的下一分块行完整像素位置
  output wire o_request_valid, // 本周期需要进入请求流水级的项目有效
  output wire o_request_ready, // 运行状态可继续其缓存请求步骤
  output wire o_capture_ready, // 本周期允许保存请求地址与索引格式
  output wire o_cache_valid, // 缓存端口的正式请求有效
  output wire o_pending, // 请求寄存器中保存了有效项目
  output wire o_preview_valid, // 已保存地址与索引可以用于同步预读
  output wire [31:p_word_shift] o_capture_tag, // 本周期选中的请求地址标签
  output wire [31:0] o_address, // 已保存请求的完整字节地址
  output wire [31:0] o_index, // 已保存请求的完整窗口索引
  output wire o_index_valid, // 已保存请求的窗口索引有效
  output wire o_geometry, // 已保存请求使用几何预测格式
  output wire o_event_first, // 已保存请求位于几何事件首拍
  output wire [31:0] o_epoch, // 已保存请求的通道纪元
  output wire [15:0] o_y, // 已保存请求的输入行坐标
  output wire [31:0] o_progress // 已保存请求的输出行进度
);

  logic [31:0] o_address_int;
  logic [31:0] o_epoch_int;
  logic o_event_first_int;
  logic o_geometry_int;
  logic o_index_valid_int;
  logic o_pending_int;
  logic o_preview_valid_int;
  logic [31:0] o_progress_int;
  logic [15:0] o_y_int;
  logic capture_ready, lookahead_active, lookahead_issue, lookahead_preissued, lookahead_continuing;
  logic [31:0] saved_pixel, selected_address;
  logic [31:0] lookahead_saved_address_q, lookahead_saved_pixel_q;
  logic [31:0] selected_pixel, selected_reference;
  logic [2:0] request_select;
  logic preview_next;
  logic capture_write, metadata_write;
  logic lookahead_preissued_candidate;
  logic unused_lookahead_preissued;
  logic future_issue, future_preissued, request_preissued;

  assign capture_ready = !o_pending_int || i_cache_ready || i_cancel;
  conv_im2col_future_request #(.p_enabled(p_future_request && p_registered && p_response_depth > 1)) u_future (
    .i_clk, .i_rst_n, .i_clear({i_configure, i_error, i_response_failure, i_tile_commit}),
    .i_wait, .i_selected(i_future),
    .i_row_reserved(lookahead_active || lookahead_issue || lookahead_preissued),
    .i_capture_ready(capture_ready), .i_consume(i_advance),
    .o_issue(future_issue), .o_preissued(future_preissued)
  );
  conv_im2col_row_lookahead #(
    .p_size(p_size), .p_count_width(p_count_width), .p_word_shift(p_word_shift),
    .p_enabled(p_lookahead && p_registered && p_response_depth > 1)
  ) u_lookahead (
    .i_clk, .i_rst_n, .i_clear(i_configure || i_error || i_response_failure || i_tile_commit || future_preissued),
    .i_configuration, .i_stream, .i_row_eligible, .i_row_wrap, .i_narrow, .i_past_active,
    .i_row, .i_rows, .i_column, .i_columns, .i_active_columns, .i_channel, .i_initial_channel,
    .i_next_row, .i_next_input_x, .i_output_x, .i_capture_ready(capture_ready),
    .o_active(lookahead_active), .o_issue(lookahead_issue), .o_preissued(unused_lookahead_preissued),
    .o_preissued_candidate(lookahead_preissued_candidate),
    .o_continuing(lookahead_continuing)
  );
  conv_im2col_request_preissued u_preissued (
    .i_candidate(lookahead_preissued_candidate),
    .i_clear({i_configure, i_error, i_response_failure, i_tile_commit}),
    .o_preissued(lookahead_preissued)
  );
  assign request_preissued = lookahead_preissued || future_preissued;
  assign o_request_valid = !i_error &&
      (lookahead_issue || future_issue || (i_request_valid && !request_preissued));
  assign o_request_ready = p_registered ? capture_ready || request_preissued : i_cache_ready;
  // 地址与事件字段并行取得最终写入许可，连续读取期间保留同一事件的元数据。
  // 预取续发使用的基准地址与像素由独立寄存器保存，o_capture_ready 仅依赖 capture_ready 以缩短使能关键路径。
  assign o_capture_ready = capture_ready;
  conv_im2col_request_write_enable u_capture_enable (
    .i_capture_ready(capture_ready), .i_lookahead_active(lookahead_active), .i_error,
    .i_lookahead_issue(lookahead_issue), .i_request_valid,
    .i_lookahead_preissued(lookahead_preissued), .o_write(capture_write)
  );
  conv_im2col_request_write_enable #(.p_metadata(1'b1)) u_metadata_enable (
    .i_capture_ready(capture_ready), .i_lookahead_active(lookahead_active), .i_error,
    .i_lookahead_issue(lookahead_issue), .i_request_valid,
    .i_lookahead_preissued(lookahead_preissued), .o_write(metadata_write)
  );
  assign o_cache_valid = p_registered ? o_pending_int && !i_cancel : o_request_valid;
  always_comb begin
    request_select = 3'b001;
    if (lookahead_issue)
      request_select = lookahead_continuing ? 3'b100 : 3'b010;
  end
  conv_im2col_request_payload #(.p_word_shift(p_word_shift), .p_control_select(1'b1)) u_payload (
    .i_select(request_select), .i_issue(lookahead_issue), .i_continuing(lookahead_continuing),
    .i_address, .i_pixel, .i_seed_address, .i_seed_pixel,
    .i_saved_address(lookahead_saved_address_q), .i_saved_pixel(lookahead_saved_pixel_q),
    .o_address(selected_address), .o_pixel(selected_pixel)
  );
  assign o_capture_tag = selected_address[31:p_word_shift];
  assign selected_reference = lookahead_issue ?
      (i_short_pixel ? selected_pixel >> i_index_shift : selected_pixel) : i_index_reference;
  always_comb begin
    preview_next = p_registered && o_request_valid && capture_write;
    case (capture_write)
      1'b1: preview_next = p_registered;
      default: begin end
    endcase
  end
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      o_pending_int <= 1'b0;
      o_preview_valid_int <= 1'b0;
    end else begin
      o_preview_valid_int <= preview_next;
      if (p_registered ? capture_ready : i_cache_ready)
        o_pending_int <= p_registered && o_request_valid;
    end
  end
  always_ff @(posedge i_clk) begin
    if (o_capture_ready) begin
      o_address_int <= selected_address;
      o_index_valid_int <= i_index_valid;
    end
    if (capture_ready && lookahead_issue) begin
      lookahead_saved_address_q <= selected_address;
      lookahead_saved_pixel_q <= selected_pixel;
    end
  end
  always_ff @(posedge i_clk) begin
    if (metadata_write) begin
      o_geometry_int <= i_geometry;
      o_event_first_int <= i_event_first;
      o_epoch_int <= i_epoch;
      o_y_int <= i_y;
      o_progress_int <= i_progress;
    end
  end
  conv_request_index_register u_request_index_register (
    .i_clk, .i_write(o_capture_ready), .i_pixel(selected_pixel),
    .i_short_pixel, .i_shift(i_index_shift), .i_reference(selected_reference),
    .o_index, .o_pixel(saved_pixel)
  );

  assign o_address = o_address_int;
  assign o_epoch = o_epoch_int;
  assign o_event_first = o_event_first_int;
  assign o_geometry = o_geometry_int;
  assign o_index_valid = o_index_valid_int;
  assign o_pending = o_pending_int;
  assign o_preview_valid = o_preview_valid_int;
  assign o_progress = o_progress_int;
  assign o_y = o_y_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_row_lookahead.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 在同一分块和输出行内提前请求连续完整像素，使用现有请求寄存器保存地址游标。
// 返回仍由缓存队列按接收次序保存；本模块记录已发出的行号及空间边界。
module conv_im2col_row_lookahead #(
  parameter int unsigned p_size = 16,
  parameter int unsigned p_count_width = $clog2(p_size+1),
  parameter int unsigned p_word_shift = 4,
  parameter bit p_enabled = 1'b1
) (
  input wire i_clk, // 提前请求状态的时钟
  input wire i_rst_n, // 低有效异步复位
  input wire i_clear, // 配置接收、分块提交或错误清空提前请求状态
  input wire conv_im2col_pkg::conv_cfg_t i_configuration, // 当前输入格式、空间尺寸和步长
  input wire i_stream, // 当前运行项正在等待或输出缓存数据
  input wire i_row_eligible, // 当前运行项的下一行可以发起缓存读取
  input wire i_row_wrap, // 当前输出位置的下一行跨越输出图像行边界
  input wire i_narrow, // 当前分块使用窄输出格式
  input wire i_past_active, // 当前输出已越过有效归约范围
  input wire [p_count_width-1:0] i_row, // 当前正在输出的分块行号
  input wire [p_count_width-1:0] i_rows, // 当前分块包含的行数
  input wire [p_count_width-1:0] i_column, // 当前输出在分块行中的列号
  input wire [p_count_width-1:0] i_columns, // 当前分块每行的总列数
  input wire [p_count_width-1:0] i_active_columns, // 当前分块每行的有效列数
  input wire [15:0] i_channel, // 当前卷积核位置中的通道号
  input wire [15:0] i_initial_channel, // 当前分块各行起点的通道号
  input wire [p_count_width-1:0] i_next_row, // 当前运行项的下一分块行号
  input wire [15:0] i_next_input_x, // 下一分块行对应的有效输入列坐标
  input wire [15:0] i_output_x, // 当前输出列坐标
  input wire i_capture_ready, // 现有请求寄存器允许接收新的请求
  output wire o_active, // 当前分块已建立连续像素提前请求上下文
  output wire o_issue, // 当前候选需要进入请求寄存器
  output wire o_preissued, // 当前运行项的下一行已经发出请求
  output wire o_continuing, // 当前候选使用已经建立的连续像素上下文
  output wire o_preissued_candidate // 已保存的提前请求覆盖下一行，清空条件在消费者末级应用
);

  logic o_active_int;
  logic o_continuing_int;
  logic o_preissued_int;
  logic o_preissued_candidate_int;
  localparam int unsigned p_word_bytes = 1 << p_word_shift;
  logic active_q, format_ready, seed_range, continuing_range, continuing_ready;
  logic [p_count_width-1:0] issued_row_q, following_row;
  logic [16:0] following_input_x, following_output_x;
  logic [15:0] input_step_source, output_step_source, seed_output_x;
  logic [16:0] next_input_x, next_output_x;
  logic capture, drained;
  localparam int unsigned p_format_width = 3 + 6*16 + p_word_shift + 3*p_count_width;
  localparam logic [p_format_width-1:0] p_format_value = {
      1'b0, 16'(p_word_bytes), 16'(p_word_bytes), 16'd0, 16'd1,
      {p_word_shift{1'b0}}, {p_count_width{1'b0}},
      p_count_width'(p_word_bytes), p_count_width'(p_word_bytes),
      16'd0, 16'd0, 1'b0, 1'b0
  };
  logic [p_format_width-1:0] format_fields;
  logic format_match;
  logic [2:0] seed_conditions;

  // 原始字段进入固定值匹配模块，按六位比较并保留各组不匹配结果。
  assign format_fields = {
      i_configuration.input_s16, i_configuration.input_c, i_configuration.group_c,
      i_configuration.group_offset, i_configuration.stride_w,
      i_configuration.input_base[p_word_shift-1:0],
      i_column, i_columns, i_active_columns, i_channel, i_initial_channel,
      i_narrow, i_past_active
  };
  conv_im2col_format_match #(.p_width(p_format_width), .p_match(p_format_value)) u_format_match (
    .i_value(format_fields), .o_match(format_match)
  );
  assign format_ready = p_enabled && p_word_bytes <= p_size && format_match;
  assign seed_conditions = {i_row_eligible, !i_row_wrap, i_next_row < i_rows};
  all_reduce #(.p_width(3)) u_seed_range (
    .i_value(seed_conditions), .o_all(seed_range)
  );
  assign continuing_range = following_row < i_rows &&
      following_input_x < {1'b0,i_configuration.input_w} &&
      following_output_x < {1'b0,i_configuration.output_w};
  assign following_row = issued_row_q + p_count_width'(1);
  assign seed_output_x = i_output_x + 16'd1;
  always_comb begin
    input_step_source = i_next_input_x;
    output_step_source = seed_output_x;
    if (active_q) begin
      input_step_source = following_input_x[15:0];
      output_step_source = following_output_x[15:0];
    end
  end
  assign next_input_x  = {1'b0, input_step_source} + 17'd1;
  assign next_output_x = {1'b0, output_step_source} + 17'd1;
  assign continuing_ready = format_ready && i_stream &&
      following_row < i_rows &&
      following_input_x < {1'b0,i_configuration.input_w} &&
      following_output_x < {1'b0,i_configuration.output_w};
  assign drained = active_q && !continuing_ready && i_row >= issued_row_q;

  conv_im2col_lookahead_issue u_issue (
    .i_format_ready(format_ready), .i_stream, .i_active(active_q),
    .i_seed_range(seed_range), .i_continuing_range(continuing_range), .i_clear,
    .o_issue
  );

  always_comb begin
    o_active_int = p_enabled && active_q && !drained;
    o_preissued_candidate_int = 1'b0;
    o_continuing_int = 1'b0;
    if (active_q) begin
      o_continuing_int = 1'b1;
      case (format_ready && i_stream && i_next_row <= issued_row_q)
        1'b1: o_preissued_candidate_int = 1'b1;
        default: begin end
      endcase
    end
    o_preissued_int = 1'b0;
    case (o_preissued_candidate_int && !i_clear)
      1'b1: o_preissued_int = 1'b1;
      default: begin end
    endcase
  end
  assign capture = o_issue && i_capture_ready;
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) active_q <= 1'b0;
    else if (i_clear || drained) active_q <= 1'b0;
    else if (capture) active_q <= 1'b1;
  end
  always_ff @(posedge i_clk) begin
    if (capture) begin
      following_input_x <= next_input_x;
      following_output_x <= next_output_x;
      if (active_q) begin
        issued_row_q <= following_row;
      end else begin
        issued_row_q <= i_next_row;
      end
    end
  end

  assign o_active = o_active_int;
  assign o_continuing = o_continuing_int;
  assign o_preissued = o_preissued_int;
  assign o_preissued_candidate = o_preissued_candidate_int;
endmodule

`default_nettype wire
