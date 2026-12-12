// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (9 modules).

// --- conv_im2col_address_sources.sv ---
// 地址资格独立译码，行位置不参与描述符候选数据的计算。
module conv_im2col_address_sources (
  input wire logic i_tap, // 选择下一卷积核位置。
  input wire logic i_incoming, // 选择正在接收的描述符。
  input wire logic i_row, // 选择下一输出行地址。
  input wire logic i_stream, // 选择连续读取地址。
  input wire logic i_row_metadata, // 保存请求时选择下一行元数据。
  output logic [4:0] o_cache, // 缓存地址的五个来源选择位。
  output logic [4:0] o_saved // 保存请求地址的五个来源选择位。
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
  input wire logic i_clk, // 请求元数据寄存器时钟
  input wire logic i_write, // 当前边沿允许替换请求元数据
  input wire logic [31:0] i_pixel, // 当前请求在窗口缩放之前的完整像素位置
  input wire logic i_short_pixel, // 当前请求需要按窗口粒度缩放像素位置
  input wire logic [4:0] i_shift, // 与当前像素对应的窗口右移位数
  input wire logic [31:0] i_reference, // 与像素和格式对应的完整索引，保留未知输入传播
  output logic [31:0] o_index, // 当前保存请求的完整窗口索引
  output wire logic [31:0] o_pixel // 当前保存请求在窗口缩放之前的完整像素位置
);
  logic [31:0] pixel_q, reference_q;
  logic known_q;
  logic [4:0] shift_q;
  assign o_pixel = pixel_q;

  always_ff @(posedge i_clk) begin
    if (i_write) begin
      pixel_q <= i_pixel;
      shift_q <= i_shift & {5{i_short_pixel}};
      case (^{i_pixel, i_short_pixel, i_shift, i_reference})
        1'b0, 1'b1: known_q <= 1'b1;
        default: known_q <= 1'b0;
      endcase
      reference_q <= i_reference;
    end
  end

  always_comb begin
    o_index = reference_q;
    case (known_q)
      1'b1: o_index = pixel_q >> shift_q;
      default: begin end
    endcase
  end
endmodule

// --- conv_im2col_rank_stage.sv ---
// 保存带完整窗口顺序的请求；停顿期间保持整项数据。
module conv_im2col_rank_stage #(
  parameter int unsigned p_width = 163
) (
  input wire logic i_clk,
  input wire logic i_rst_n,
  input wire logic i_bypass,
  input wire logic i_valid,
  output logic o_ready,
  input wire logic [p_width-1:0] i_data,
  output logic o_valid,
  input wire logic i_ready,
  output logic [p_width-1:0] o_data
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
  input wire logic i_clk, // 请求预约状态时钟
  input wire logic i_rst_n, // 低有效异步复位
  input wire logic [3:0] i_clear, // 配置接收、运行错误、返回错误和分块提交的清空条件
  input wire logic i_wait, // 当前运行项正在等待已有读取的响应
  input wire logic i_selected, // 当前输出推进后需要新的完整数据字
  input wire logic i_row_reserved, // 连续像素读取已经占用或即将占用请求寄存器
  input wire logic i_capture_ready, // 既有请求寄存器允许保存下一次读取
  input wire logic i_consume, // 当前运行输出在本周期被下游接收
  output logic o_issue, // 下一次读取需要保存到既有请求寄存器
  output logic o_preissued // 当前运行项的下一次读取已经保存
);
  if (p_enabled) begin : g_enabled
    logic issued_q;
    always_comb begin
      o_preissued = 1'b0;
      case (issued_q && !(|i_clear))
        1'b1: o_preissued = 1'b1;
        default: begin end
      endcase
    end
    always_comb begin
      o_issue = 1'b0;
      case (i_wait && i_selected && !i_row_reserved && !issued_q && !(|i_clear))
        1'b1: o_issue = 1'b1;
        default: begin end
      endcase
    end
    always_ff @(posedge i_clk or negedge i_rst_n) begin
      if (!i_rst_n) issued_q <= 1'b0;
      else if ((|i_clear) || i_consume) issued_q <= 1'b0;
      else if (o_issue && i_capture_ready) issued_q <= 1'b1;
    end
  end else begin : g_disabled
    assign o_issue = 1'b0;
    assign o_preissued = 1'b0;
  end
endmodule

// --- conv_im2col_request_payload.sv ---
// 准备普通请求、连续像素首项和后续项的地址与像素位置并选择输出。
module conv_im2col_request_payload #(
  parameter int unsigned p_word_shift = 4,
  parameter bit p_control_select = 1'b0
) (
  input wire logic [2:0] i_select,
  input wire logic i_issue,
  input wire logic i_continuing,
  input wire logic [31:0] i_address,
  input wire logic [31:0] i_pixel,
  input wire logic [31:0] i_seed_address,
  input wire logic [31:0] i_seed_pixel,
  input wire logic [31:0] i_saved_address,
  input wire logic [31:0] i_saved_pixel,
  output logic [31:0] o_address,
  output logic [31:0] o_pixel
);
  logic [31:p_word_shift] next_word;
  logic [31:0] next_pixel;
  assign next_word = i_saved_address[31:p_word_shift] + (32-p_word_shift)'(1);
  assign next_pixel = i_saved_pixel + 32'd1;
  always_comb begin
    if (p_control_select) begin
      if (!i_issue) begin
        o_address = i_address;
        o_pixel   = i_pixel;
      end else if (i_continuing) begin
        o_address = {next_word, {p_word_shift{1'b0}}};
        o_pixel   = next_pixel;
      end else begin
        o_address = i_seed_address;
        o_pixel   = i_seed_pixel;
      end
    end else begin
      o_address = ({32{i_select[0]}} & i_address) |
                  ({32{i_select[1]}} & i_seed_address) |
                  ({32{i_select[2]}} & {next_word, {p_word_shift{1'b0}}});
      o_pixel   = ({32{i_select[0]}} & i_pixel) |
                  ({32{i_select[1]}} & i_seed_pixel) |
                  ({32{i_select[2]}} & next_pixel);
    end
  end
  logic unused_low_saved;
  assign unused_low_saved = ^{i_saved_address[p_word_shift-1:0], i_select, i_issue, i_continuing};
endmodule

// --- conv_im2col_request_write_enable.sv ---
// 直接根据请求槽位与连续读取状态生成字段写入许可，保持请求有效位的原周期。
// 地址和元数据分别计算最终许可，使晚到的普通请求有效位只经过一次六输入归并。
module conv_im2col_request_write_enable #(
  parameter bit p_metadata = 1'b0 // 元数据模式在连续请求已经启动时保持当前事件信息
) (
  input wire logic i_capture_ready, // 请求槽位为空或当前项目可以消费、取消
  input wire logic i_lookahead_active, // 连续像素提前读取上下文有效
  input wire logic i_error, // 当前任务已经记录错误
  input wire logic i_lookahead_issue, // 连续读取候选需要保存为下一请求
  input wire logic i_request_valid, // 普通运行项或描述符需要发出请求
  input wire logic i_lookahead_preissued, // 普通运行项对应的请求已经提前发出
  output logic o_write // 当前边沿允许保存所选字段组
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
  input wire logic i_candidate, // 当前提前请求覆盖下一分块行
  input wire logic [3:0] i_clear, // 配置接收、运行错误、返回错误和分块提交的清空条件
  output logic o_preissued // 下一分块行已具备有效的提前请求
);
  always_comb begin
    o_preissued = 1'b0;
    case (i_candidate && !(|i_clear))
      1'b1: o_preissued = 1'b1;
      default: begin end
    endcase
  end
endmodule

// --- conv_im2col_format_match.sv ---
// 将完整格式字段按六位并行比较固定值，再归并各组的不匹配结果。
// 各组直接接收原始字段，常量各位的极性包含在本组比较函数中。
module conv_im2col_format_match #(
  parameter int unsigned p_width = 117, // 完整格式字段的总位数
  parameter logic [p_width-1:0] p_match = '0 // 各输入位需要匹配的固定值
) (
  input wire logic [p_width-1:0] i_value, // 按固定顺序连接的完整原始字段
  output logic o_match // 所有字段均符合固定值时有效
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
  input wire logic i_format_ready, // 格式与分块字段满足连续读取条件
  input wire logic i_stream, // 当前运行项处于等待或输出缓存数据的阶段
  input wire logic i_active, // 已建立连续读取上下文
  input wire logic i_seed_range, // 首项符合下一行资格和行号范围
  input wire logic i_continuing_range, // 后续项位于分块和图像空间范围内
  input wire logic i_clear, // 当前周期清空连续读取状态
  output logic o_issue // 全部发出条件明确有效时保存当前候选
);
  logic selected_range;

  always_comb begin
    selected_range = i_seed_range;
    if (i_active) begin
      selected_range = i_continuing_range;
    end
  end
  always_comb begin
    o_issue = 1'b0;
    case (i_format_ready && i_stream && !i_clear && selected_range)
      1'b1: o_issue = 1'b1;
      default: begin end
    endcase
  end
endmodule

`default_nettype wire
