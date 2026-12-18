// -----------------------------------------------------------------------------
// 模块文件: s16_spatial_pool.sv
// 功能说明: S16 空间池化（Max/Avg Pooling）流水与完成控制单元
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_pool/s16_avg_pool_pipelined.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 逐位求商后分阶段舍入和限幅，输出保持到调用方接收。
module s16_avg_pool_pipelined #(
  parameter int unsigned p_max_taps = 256,
  parameter int unsigned p_count_width = $clog2(p_max_taps + 1)
) (
  input wire clk,
  input wire rst_n,
  input wire i_enable,
  input wire i_abort,
  input wire i_valid,
  input wire i_s8_mode,
  output wire o_ready,
  input wire signed [31:0] i_sum,
  input wire [p_count_width-1:0] i_count,
  input wire signed [15:0] i_activation_min,
  input wire signed [15:0] i_activation_max,
  output wire o_valid,
  input wire i_ready,
  output wire o_busy,
  output wire signed [15:0] o_data,
  output wire o_error
);

  logic signed [15:0] o_data_int;
  logic o_error_int;
  typedef enum logic [2:0] {IDLE, DIVIDE, DECIDE, SIGN, CLAMP, RESULT} state_t;
  state_t state;
  logic [31:0] quotient;
  logic [p_count_width-1:0] divisor, remainder;
  logic [5:0] bits_left;
  logic negative, increment_q;
  logic signed [15:0] activation_min, activation_max;
  logic [31:0] pow2_quotient_in;
  logic pow2_divisor_in, pow2_inc_in;
  logic signed [32:0] rounded_q;
  logic signed [15:0] clamped_value;

  // IDLE 绝对值与 SIGN 符号恢复互斥，共用单一 33 位取反加一进位链。
  wire        sign_op_idle = (state == IDLE);
  wire        sign_op_neg  = sign_op_idle ? i_sum[31] : negative;
  wire [31:0] sign_op_val  = sign_op_idle ? $unsigned(i_sum) : quotient;
  wire        sign_op_cin  = sign_op_idle ? i_sum[31] : (negative ^ increment_q);
  wire [32:0] sign_op_res  = ({1'b0, sign_op_val} ^ {33{sign_op_neg}}) + {32'd0, sign_op_cin};
  wire [31:0] abs_sum_in   = sign_op_res[31:0];

  // 2 的幂除数走移位+最近偶数舍入快路径，直接跳过多周期除法。
  always_comb begin
    pow2_divisor_in  = 1'b0;
    pow2_quotient_in = abs_sum_in;
    pow2_inc_in      = 1'b0;
    case (32'(i_count))
      32'd1:   begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in;      pow2_inc_in = 1'b0; end
      32'd2:   begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in >> 1; pow2_inc_in = abs_sum_in[0] && abs_sum_in[1]; end
      32'd4:   begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in >> 2; pow2_inc_in = abs_sum_in[1] && (abs_sum_in[2] || abs_sum_in[0]); end
      32'd8:   begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in >> 3; pow2_inc_in = abs_sum_in[2] && (abs_sum_in[3] || (|abs_sum_in[1:0])); end
      32'd16:  begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in >> 4; pow2_inc_in = abs_sum_in[3] && (abs_sum_in[4] || (|abs_sum_in[2:0])); end
      32'd32:  begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in >> 5; pow2_inc_in = abs_sum_in[4] && (abs_sum_in[5] || (|abs_sum_in[3:0])); end
      32'd64:  begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in >> 6; pow2_inc_in = abs_sum_in[5] && (abs_sum_in[6] || (|abs_sum_in[4:0])); end
      32'd128: begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in >> 7; pow2_inc_in = abs_sum_in[6] && (abs_sum_in[7] || (|abs_sum_in[5:0])); end
      32'd256: begin pow2_divisor_in = 1'b1; pow2_quotient_in = abs_sum_in >> 8; pow2_inc_in = abs_sum_in[7] && (abs_sum_in[8] || (|abs_sum_in[6:0])); end
      default: begin end
    endcase
  end

  // 非 2 的幂除数采用基-4（2 位/拍）恢复余数除法，将迭代拍数减半。
  wire [p_count_width:0]   trial0 = {remainder, quotient[31]};
  wire [p_count_width+1:0] diff0  = {1'b0, trial0} - {2'b00, divisor};
  wire                     q_bit0 = !diff0[p_count_width+1];
  wire [p_count_width-1:0] rem0   = q_bit0 ? diff0[p_count_width-1:0] : trial0[p_count_width-1:0];
  wire [p_count_width:0]   trial1 = {rem0, quotient[30]};
  wire [p_count_width+1:0] diff1  = {1'b0, trial1} - {2'b00, divisor};
  wire                     q_bit1 = !diff1[p_count_width+1];
  wire [p_count_width-1:0] rem1   = q_bit1 ? diff1[p_count_width-1:0] : trial1[p_count_width-1:0];

  assign o_ready = i_enable && !i_abort && state == IDLE;
  assign o_valid = !i_abort && state == RESULT;
  assign o_busy = state != IDLE;

  // 高位符号扩展溢出判断 + 16 位有符号比较替代 33 位双比较器。
  wire avg_hi_neg = rounded_q[32] && !(&rounded_q[31:15]);
  wire avg_hi_pos = !rounded_q[32] && (|rounded_q[31:15]);
  wire avg_lt_min = avg_hi_neg || (!avg_hi_pos && ($signed(rounded_q[15:0]) < activation_min));
  wire avg_gt_max = avg_hi_pos || (!avg_hi_neg && ($signed(rounded_q[15:0]) > activation_max));
  wire avg_min_gt = (activation_min > activation_max);
  always_comb begin
    if (avg_gt_max || (avg_lt_min && avg_min_gt))
      clamped_value = activation_max;
    else if (avg_lt_min)
      clamped_value = activation_min;
    else
      clamped_value = rounded_q[15:0];
  end

  // 仅对状态机与错误标志保留异步复位，压缩 FDCE 与复位扇出。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= IDLE;
      o_error_int <= 1'b0;
    end else if (i_abort) begin
      state <= IDLE;
      o_error_int <= 1'b0;
    end else if ((state == RESULT) && i_ready) begin
      state <= IDLE;
    end else if (i_enable) begin
      case (state)
        IDLE: if (i_valid) begin
          if ((i_count == '0) || (i_count > p_count_width'(p_max_taps))) begin
            o_error_int <= 1'b1;
            state <= RESULT;
          end else begin
            o_error_int <= 1'b0;
            state <= pow2_divisor_in ? SIGN : DIVIDE;
          end
        end
        DIVIDE: begin
          if (bits_left == 6'd1) state <= DECIDE;
        end
        DECIDE: state <= SIGN;
        SIGN:   state <= CLAMP;
        CLAMP:  state <= RESULT;
        RESULT: ;
        default: state <= IDLE;
      endcase
    end
  end

  // 数据通路与中间运算寄存器先写后用，无需异步复位。
  always_ff @(posedge clk) begin
    if (!i_abort && i_enable) begin
      case (state)
        IDLE: if (i_valid) begin
          if ((i_count == '0) || (i_count > p_count_width'(p_max_taps))) begin
            o_data_int <= '0;
          end else begin
            divisor <= i_count;
            remainder <= '0;
            bits_left <= i_s8_mode ? 6'd8 : 6'd16;
            negative <= i_sum[31];
            activation_min <= i_activation_min;
            activation_max <= i_activation_max;
            if (pow2_divisor_in) begin
              quotient <= pow2_quotient_in;
              increment_q <= pow2_inc_in;
            end else begin
              quotient <= i_s8_mode ? {abs_sum_in[15:0], 16'd0} : abs_sum_in;
            end
          end
        end
        DIVIDE: begin
          quotient <= {quotient[29:0], q_bit0, q_bit1};
          remainder <= rem1;
          bits_left <= bits_left - 6'd1;
        end
        DECIDE: begin
          // 以 2*remainder 比较 divisor 等价替代 remainder 与 (divisor-remainder) 比较，省去减法器。
          increment_q <= ({remainder, 1'b0} > {1'b0, divisor}) ||
              (({remainder, 1'b0} == {1'b0, divisor}) && quotient[0]);
        end
        SIGN: begin
          rounded_q <= $signed(sign_op_res);
        end
        CLAMP: begin
          o_data_int <= clamped_value;
        end
        default: ;
      endcase
    end
  end

  assign o_data = o_data_int;
  assign o_error = o_error_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_pool/s16_avg_pool_parallel.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 多个平均池化运算单元交错工作，按请求接收顺序输出结果。
module s16_avg_pool_parallel #(
  parameter int unsigned p_max_taps = 256,
  parameter int unsigned p_count_width = $clog2(p_max_taps+1),
  parameter int unsigned p_lanes = 4,
  parameter bit p_pipeline = 1'b1,
  localparam int unsigned p_lane_width = p_lanes > 1 ? $clog2(p_lanes) : 1
) (
  input wire clk, rst_n, i_enable, i_abort, i_valid, i_s8_mode,
  output wire o_ready,
  input wire signed [31:0] i_sum,
  input wire [p_count_width-1:0] i_count,
  input wire signed [15:0] i_activation_min, i_activation_max,
  output wire o_valid,
  input wire i_ready,
  output wire o_busy,
  output wire signed [15:0] o_data,
  output wire o_error
);
  logic [p_lane_width-1:0] head, tail;
  logic [p_lanes-1:0] lane_ready, lane_valid, lane_busy, lane_error;
  logic signed [15:0] lane_data [p_lanes];

  assign o_ready = !i_abort && lane_ready[tail];
  assign o_valid = !i_abort && lane_valid[head];
  assign o_busy = |lane_busy;
  assign o_data = lane_data[head];
  assign o_error = lane_error[head];
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_lane
      s16_avg_pool_pipelined #(.p_max_taps(p_max_taps), .p_count_width(p_count_width)) u_divider (
        .clk(clk), .rst_n(rst_n), .i_enable(i_enable), .i_abort(i_abort),
        .i_valid(i_valid && (tail == p_lane_width'(lane))), .i_s8_mode(i_s8_mode), .o_ready(lane_ready[lane]),
        .i_sum(i_sum), .i_count(i_count), .i_activation_min(i_activation_min),
        .i_activation_max(i_activation_max), .o_valid(lane_valid[lane]),
        .i_ready(i_ready && (head == p_lane_width'(lane))), .o_busy(lane_busy[lane]),
        .o_data(lane_data[lane]), .o_error(lane_error[lane])
      );
    
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      head <= '0;
      tail <= '0;
    end else if (i_abort) begin
      head <= '0;
      tail <= '0;
    end else begin
      if (i_valid && o_ready)
        tail <= (tail == p_lane_width'(p_lanes-1)) ? '0 : tail + 1'b1;
      if (o_valid && i_ready)
        head <= (head == p_lane_width'(p_lanes-1)) ? '0 : head + 1'b1;
    end
  end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_pool/s16_pool_shared_finish.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 使用外部通道累加器及共享有效位置数，按顺序完成十六位池化结果。
module s16_pool_shared_finish #(
  parameter int unsigned p_max_taps = 256,
  parameter int unsigned p_count_width = $clog2(p_max_taps+1),
  parameter int unsigned p_tag_width = 5,
  parameter int unsigned p_dividers = 4,
  localparam int unsigned p_pointer_width = p_dividers > 1 ? $clog2(p_dividers) : 1,
  localparam int unsigned p_pending_width = $clog2(p_dividers+1)
) (
  input wire clk, rst_n, i_enable, i_flush, i_valid,
  output wire o_ready,
  input wire i_average,
  input wire signed [31:0] i_value,
  input wire [p_count_width-1:0] i_valid_taps,
  input wire signed [15:0] i_activation_min, i_activation_max,
  input wire [p_tag_width-1:0] i_tag,
  output wire o_valid,
  input wire i_ready,
  output wire o_busy,
  output wire signed [15:0] o_data,
  output wire [p_tag_width-1:0] o_tag,
  output wire o_error,
  input wire i_s8_avg_valid,
  input wire signed [31:0] i_s8_avg_sum,
  input wire [p_count_width-1:0] i_s8_avg_count,
  input wire signed [15:0] i_s8_avg_min, i_s8_avg_max,
  input wire i_s8_avg_ready,
  output wire o_s8_avg_valid,
  output wire signed [15:0] o_s8_avg_data
);
  logic mode_average;
  logic [p_pending_width-1:0] pending;
  logic [p_pointer_width-1:0] head, tail;
  // 压缩向量寄存器保存标签，避免小位宽非打包数组触发 RAM 推断失败告警。
  logic [p_dividers-1:0][p_tag_width-1:0] tags;
  logic divider_ready, divider_valid, divider_busy, divider_error;
  logic signed [15:0] divider_data;
  logic max_valid, max_error;
  logic signed [15:0] max_data;
  logic [p_tag_width-1:0] max_tag;
  logic mode_allowed, request_fire, result_fire;
  logic signed [15:0] max_clamped;

  assign mode_allowed = (pending == '0) || (mode_average == i_average);
  assign o_busy = pending != '0;
  assign o_ready = !i_flush && i_enable && mode_allowed &&
      (i_average ? (divider_ready && pending < p_pending_width'(p_dividers)) :
                   (!max_valid || i_ready));
  assign o_valid = !i_flush && ((pending != '0) && (mode_average ? divider_valid : max_valid));
  assign o_data = mode_average ? divider_data : max_data;
  assign o_tag = mode_average ? tags[head] : max_tag;
  assign o_error = mode_average ? divider_error : max_error;
  assign request_fire = i_valid && o_ready;
  assign result_fire = o_valid && i_ready;

  // 高位符号扩展溢出判断 + 16 位有符号比较替代 32 位双比较器，保持 min>max 语义完全一致。
  wire max_hi_neg = i_value[31] && !(&i_value[30:15]);
  wire max_hi_pos = !i_value[31] && (|i_value[30:15]);
  wire max_lt_min = max_hi_neg || (!max_hi_pos && ($signed(i_value[15:0]) < i_activation_min));
  wire max_gt_max = max_hi_pos || (!max_hi_neg && ($signed(i_value[15:0]) > i_activation_max));
  wire min_gt_max = (i_activation_min > i_activation_max);
  always_comb begin
    if (max_gt_max || (max_lt_min && min_gt_max))
      max_clamped = i_activation_max;
    else if (max_lt_min)
      max_clamped = i_activation_min;
    else
      max_clamped = i_value[15:0];
  end

  // S8 平均池化在 S16 池化空闲（pending==0）时复用同一串行除法器，20 拍完成 0-LSB 精确舍入与限幅。
  assign o_s8_avg_valid = (pending == '0) && divider_valid;
  assign o_s8_avg_data  = divider_data;
  s16_avg_pool_parallel #(.p_max_taps(p_max_taps), .p_count_width(p_count_width),
      .p_lanes(p_dividers), .p_pipeline(1'b1)) u_average (
    .clk(clk), .rst_n(rst_n), .i_enable(i_enable), .i_abort(i_flush),
    .i_valid(i_s8_avg_valid || (i_valid && i_average && mode_allowed && pending < p_pending_width'(p_dividers))),
    .i_s8_mode(i_s8_avg_valid),
    .o_ready(divider_ready),
    .i_sum(i_s8_avg_valid ? i_s8_avg_sum : i_value),
    .i_count(i_s8_avg_valid ? i_s8_avg_count : i_valid_taps),
    .i_activation_min(i_s8_avg_valid ? i_s8_avg_min : i_activation_min),
    .i_activation_max(i_s8_avg_valid ? i_s8_avg_max : i_activation_max),
    .o_valid(divider_valid),
    .i_ready((pending != '0) ? (i_ready && mode_average) : i_s8_avg_ready),
    .o_busy(divider_busy), .o_data(divider_data), .o_error(divider_error)
  );

  wire max_taps_bad = (i_valid_taps == '0) || (i_valid_taps > p_count_width'(p_max_taps));

  // 控制指针、计数与有效/错误标志保留异步复位。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pending <= '0;
      head <= '0;
      tail <= '0;
      max_valid <= 1'b0;
      max_error <= 1'b0;
    end else if (i_flush) begin
      pending <= '0;
      head <= '0;
      tail <= '0;
      max_valid <= 1'b0;
    end else begin
      case ({request_fire, result_fire})
        2'b10: pending <= pending + 1'b1;
        2'b01: pending <= pending - 1'b1;
        default: ;
      endcase
      if (request_fire) begin
        if (i_average) begin
          tail <= tail == p_pointer_width'(p_dividers-1) ? '0 : tail + 1'b1;
        end else begin
          max_valid <= 1'b1;
          max_error <= max_taps_bad;
        end
      end
      if (result_fire) begin
        if (mode_average) head <= head == p_pointer_width'(p_dividers-1) ? '0 : head + 1'b1;
        else if (!(request_fire && !i_average)) max_valid <= 1'b0;
      end
    end
  end

  // 模式、标签与数据载荷在请求发射时写入，无需异步复位。
  always_ff @(posedge clk) begin
    if (!i_flush && request_fire) begin
      if (pending == '0) mode_average <= i_average;
      if (i_average) begin
        tags[tail] <= i_tag;
      end else begin
        max_data <= max_taps_bad ? 16'sd0 : max_clamped;
        max_tag <= i_tag;
      end
    end
  end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_pool/s16_prefetch_coverage.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 按请求槽位和输出位置保存预取覆盖检查结果，直到该槽位被消费。
module s16_prefetch_coverage #(
  parameter int unsigned p_channels=16,
  parameter int unsigned p_lanes=8,
  parameter int unsigned p_slots=4,
  parameter int unsigned p_slot_width=p_slots>1 ? $clog2(p_slots) : 1,
  parameter int unsigned p_position_width=32
) (
  input wire clk, rst_n, i_flush, i_request_fire,
  input wire [p_slot_width-1:0] i_request_slot,
  input wire [p_position_width-1:0] i_request_position,
  input wire [p_channels-1:0] i_active,
  input wire i_response_fire,
  input wire [p_slot_width-1:0] i_response_slot,
  input wire [31:0] i_response_column,
  input wire [p_lanes-1:0] i_response_mask,
  input wire i_response_last, i_response_error, i_consume_fire,
  input wire [p_slot_width-1:0] i_consume_slot,
  input wire [p_position_width-1:0] i_consume_position,
  output wire o_consume_ok, o_fault
);

`ifndef SYNTHESIS
  logic o_fault_int;
  logic [p_position_width-1:0] requested_position [p_slots], completed_position [p_slots];
  logic [p_slots-1:0] requested_valid, completed_valid, completed_error;
  logic [p_position_width-1:0] response_position_q;
  logic response_owner_valid_q;
  logic coverage_valid, coverage_error, protocol_error;
  logic [p_slot_width-1:0] coverage_slot;
  logic use_new_completion, consume_valid, consume_error;
  logic [p_position_width-1:0] consume_position;

  s16_window_coverage #(.p_channels(p_channels),.p_lanes(p_lanes),
      .p_slots(p_slots),.p_slot_width(p_slot_width)) u_coverage (
    .clk(clk),.rst_n(rst_n),.i_flush(i_flush),.i_request_fire(i_request_fire),
    .i_request_slot(i_request_slot),.i_active(i_active),.i_response_fire(i_response_fire),
    .i_response_slot(i_response_slot),.i_column(i_response_column),.i_mask(i_response_mask),
    .i_last(i_response_last),.i_response_error(i_response_error),.o_done_valid(coverage_valid),
    .o_done_slot(coverage_slot),.o_done_error(coverage_error),.o_protocol_error(protocol_error));

  assign use_new_completion = coverage_valid && coverage_slot == i_consume_slot;
  assign consume_valid = use_new_completion ? response_owner_valid_q : completed_valid[i_consume_slot];
  assign consume_error = use_new_completion ? coverage_error : completed_error[i_consume_slot];
  assign consume_position = use_new_completion ? response_position_q : completed_position[i_consume_slot];
  assign o_consume_ok = !i_flush && !o_fault_int && !protocol_error && consume_valid && !consume_error &&
      consume_position == i_consume_position;

  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      requested_valid<='0; completed_valid<='0; completed_error<='0;
      response_owner_valid_q<=1'b0; o_fault_int<=1'b0;
    end else if(i_flush) begin
      requested_valid<='0; completed_valid<='0; completed_error<='0;
      response_owner_valid_q<=1'b0; o_fault_int<=1'b0;
    end else begin
      o_fault_int<=o_fault_int || protocol_error || (coverage_valid && (coverage_error || !response_owner_valid_q)) ||
          (i_consume_fire && !o_consume_ok);
      if(i_response_fire && i_response_last) begin
        response_owner_valid_q<=requested_valid[i_response_slot] ||
            (i_request_fire && i_request_slot==i_response_slot);
        if(!(i_request_fire && i_request_slot==i_response_slot)) requested_valid[i_response_slot]<=1'b0;
      end
      if(i_request_fire) begin
        requested_valid[i_request_slot]<=!(i_response_fire && i_response_last &&
            i_request_slot==i_response_slot && !requested_valid[i_request_slot]);
        if(completed_valid[i_request_slot] &&
           !(i_consume_fire && i_consume_slot==i_request_slot)) o_fault_int<=1'b1;
      end
      if(i_consume_fire) completed_valid[i_consume_slot]<=1'b0;
      if(coverage_valid) begin
        if(completed_valid[coverage_slot] &&
           !(i_consume_fire && i_consume_slot==coverage_slot)) o_fault_int<=1'b1;
        if(!(i_consume_fire && i_consume_slot==coverage_slot && use_new_completion)) begin
          completed_valid[coverage_slot]<=1'b1;
          completed_error[coverage_slot]<=coverage_error || !response_owner_valid_q;
        end
      end
    end
  end

  // 槽位位置载荷先写后用，无需异步复位。
  always_ff @(posedge clk) begin
    if (!i_flush) begin
      if (i_response_fire && i_response_last) begin
        response_position_q <= requested_valid[i_response_slot] ? requested_position[i_response_slot] :
            i_request_position;
      end
      if (i_request_fire) begin
        requested_position[i_request_slot] <= i_request_position;
      end
      if (coverage_valid && !(i_consume_fire && i_consume_slot == coverage_slot && use_new_completion)) begin
        completed_position[coverage_slot] <= response_position_q;
      end
    end
  end

  assign o_fault = o_fault_int;
`else
  // 综合态旁路纯仿真覆盖自检寄存器，直接放行握手以节省 384 FF。
  assign o_consume_ok = !i_flush;
  assign o_fault      = 1'b0;
  wire _unused_prefetch_cov = &{1'b0, clk, rst_n, i_request_fire, i_request_slot,
      i_request_position, i_active, i_response_fire, i_response_slot, i_response_column,
      i_response_mask, i_response_last, i_response_error, i_consume_fire, i_consume_slot,
      i_consume_position};
`endif
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_pool/s16_window_coverage.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 按请求槽位检查窗口响应中的活动通道是否各出现一次。
module s16_window_coverage #(
  parameter int unsigned p_channels = 16,
  parameter int unsigned p_lanes = 8,
  parameter int unsigned p_slots = 4,
  parameter int unsigned p_slot_width = p_slots > 1 ? $clog2(p_slots) : 1
) (
  input wire clk, rst_n, i_flush, i_request_fire,
  input wire [p_slot_width-1:0] i_request_slot,
  input wire [p_channels-1:0] i_active,
  input wire i_response_fire,
  input wire [p_slot_width-1:0] i_response_slot,
  input wire [31:0] i_column,
  input wire [p_lanes-1:0] i_mask,
  input wire i_last, i_response_error,
  output wire o_done_valid,
  output wire [p_slot_width-1:0] o_done_slot,
  output wire o_done_error, o_protocol_error
);
`ifndef SYNTHESIS
  //! 0. Helper
  //! ---------


  logic o_done_error_int;
  logic [p_slot_width-1:0] o_done_slot_int;
  logic o_done_valid_int;
  logic o_protocol_error_int;
  localparam int unsigned p_col_w = (p_channels > 1) ? $clog2(p_channels) : 1;
  localparam int unsigned p_shift_w = p_channels + p_lanes;

  logic [p_channels-1:0] expected [p_slots], seen [p_slots];
  logic [p_slots-1:0] open_slot, error_slot;
  logic same_slot, response_had_open, response_owned;
  logic [p_channels-1:0] response_seen, speculative_expected;
  logic [p_channels-1:0] beat_mask, speculative_mask, merged_mask;
  logic speculative_invalid;
  logic response_fault, speculative_fault;
  logic completion_error, speculative_completion_error;
  logic col_in_range;
  logic [p_shift_w-1:0] shifted_mask;
  logic mask_any;

  //! 1. Input Decode
  //! ---------------

  assign same_slot = i_request_fire && i_request_slot == i_response_slot;
  assign response_had_open = open_slot[i_response_slot];

  // 按已有槽位或同周期新请求预先选择响应状态，避免请求接收信号进入
  // 通道位置比较和重复响应检测的长组合路径。
  always_comb begin
    speculative_expected = i_active;
    response_seen = '0;
    response_owned = 1'b0;
    if (response_had_open) begin
      speculative_expected = expected[i_response_slot];
      response_seen = seen[i_response_slot];
      response_owned = 1'b1;
    end else if (same_slot) begin
      response_owned = 1'b1;
    end
  end

  // 单次高位范围检查与桶形移位替代逐通道 32 位比较器，保持精确越界与未知值语义。
  assign col_in_range = (i_column[31:p_col_w] == '0);
  assign shifted_mask = ({{(p_channels){1'b0}}, i_mask} << i_column[p_col_w-1:0]);
  assign mask_any = |i_mask;

  always_comb begin
    speculative_mask = '0;
    speculative_invalid = 1'b0;
`ifndef SYNTHESIS
    if (^i_mask === 1'bx) begin
      speculative_invalid = 1'b1;
    end else if (mask_any && (^i_column === 1'bx)) begin
      speculative_invalid = 1'b1;
    end else
`endif
    if (mask_any) begin
      if (!col_in_range) begin
        speculative_invalid = 1'b1;
      end else begin
        speculative_mask = shifted_mask[p_channels-1:0] & speculative_expected;
        speculative_invalid = (|shifted_mask[p_shift_w-1:p_channels]) ||
                              (|(shifted_mask[p_channels-1:0] & ~speculative_expected));
      end
    end
  end

  always_comb begin
    beat_mask = response_owned ? speculative_mask : '0;
    merged_mask = response_seen | beat_mask;
    speculative_fault = speculative_invalid ||
        (|(response_seen & speculative_mask)) || i_response_error ||
        (response_had_open && error_slot[i_response_slot]);
    response_fault = response_owned ? speculative_fault : 1'b1;
    speculative_completion_error = speculative_fault ||
        ((response_seen | speculative_mask) != speculative_expected) || !(|speculative_expected);
    completion_error = response_owned ? speculative_completion_error : 1'b1;
  end

  //! 2. Register Update
  //! ------------------

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      open_slot <= '0;
      error_slot <= '0;
      o_done_valid_int <= 1'b0;
      o_protocol_error_int <= 1'b0;
    end else if (i_flush) begin
      open_slot <= '0;
      error_slot <= '0;
      o_done_valid_int <= 1'b0;
      o_protocol_error_int <= 1'b0;
    end else begin
      o_done_valid_int <= 1'b0;
      o_protocol_error_int <= 1'b0;
      if (i_request_fire) begin
        if (open_slot[i_request_slot] &&
            !(i_response_fire && same_slot && i_last)) begin
          error_slot[i_request_slot] <= 1'b1;
          o_protocol_error_int <= 1'b1;
        end else begin
          error_slot[i_request_slot] <= 1'b0;
          open_slot[i_request_slot] <= 1'b1;
        end
      end
      if (i_response_fire) begin
        if (i_last) begin
          o_done_valid_int <= 1'b1;
          if (!(same_slot && response_had_open)) open_slot[i_response_slot] <= 1'b0;
        end else if (!(same_slot && response_had_open)) begin
          error_slot[i_response_slot] <= response_fault;
        end
      end
    end
  end

  // 槽位掩码与完成载荷在请求/响应边沿写入，无需异步复位。
  always_ff @(posedge clk) begin
    if (!i_flush) begin
      if (i_request_fire && !(open_slot[i_request_slot] && !(i_response_fire && same_slot && i_last))) begin
        expected[i_request_slot] <= i_active;
        seen[i_request_slot] <= '0;
      end
      if (i_response_fire) begin
        if (i_last) begin
          o_done_slot_int <= i_response_slot;
          o_done_error_int <= completion_error;
        end else if (!(same_slot && response_had_open)) begin
          seen[i_response_slot] <= merged_mask;
        end
      end
    end
  end

  assign o_done_error = o_done_error_int;
  assign o_done_slot = o_done_slot_int;
  assign o_done_valid = o_done_valid_int;
  assign o_protocol_error = o_protocol_error_int;
`else
  // 综合态旁路纯仿真窗口覆盖检查逻辑。
  assign o_done_valid     = 1'b0;
  assign o_done_slot      = '0;
  assign o_done_error     = 1'b0;
  assign o_protocol_error = 1'b0;
  wire _unused_window_cov = &{1'b0, clk, rst_n, i_flush, i_request_fire, i_request_slot,
      i_active, i_response_fire, i_response_slot, i_column, i_mask, i_last, i_response_error};
`endif
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/s16_pool/s16_spatial_pool_control.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 普通空间池化复用输入槽位检查和外部通道累加器，按通道顺序输出结果。
// 调用方在任务排空前保持 i_task_active，并在切换任务前清除槽位检查状态。
module s16_spatial_pool_control #(
  parameter int unsigned p_channels=16,
  parameter int unsigned p_window_lanes=8,
  parameter int unsigned p_slots=4,
  parameter int unsigned p_slot_width=p_slots>1 ? $clog2(p_slots) : 1,
  localparam int unsigned p_index_width=p_channels>1 ? $clog2(p_channels) : 1,
  parameter int unsigned p_position_width=32,
  parameter int unsigned p_window_tag_width=1,
  parameter int unsigned p_max_taps=256,
  parameter int unsigned p_count_width=$clog2(p_max_taps+1),
  parameter int unsigned p_dividers=4
) (
  input wire clk, rst_n, i_enable, i_flush, i_task_active, i_global_pool,
  output wire o_software_fallback,
  input wire i_request_fire,
  input wire [p_slot_width-1:0] i_request_slot,
  input wire [p_position_width-1:0] i_request_position,
  input wire [p_channels-1:0] i_request_active,
  input wire i_response_fire,
  input wire [p_slot_width-1:0] i_response_slot,
  input wire [31:0] i_response_column,
  input wire [p_window_lanes-1:0] i_response_mask,
  input wire i_response_last, i_response_error, i_consume_fire,
  input wire [p_slot_width-1:0] i_consume_slot,
  input wire [p_position_width-1:0] i_consume_position,
  output wire o_consume_allow, o_task_error,
  input wire i_finish_start_valid,
  output wire o_finish_start_ready,
  input wire [p_channels-1:0] i_finish_active,
  input wire i_average,
  input wire [p_count_width-1:0] i_valid_taps,
  input wire signed [15:0] i_activation_min, i_activation_max,
  input wire [p_window_tag_width-1:0] i_window_tag,
  output wire [p_index_width-1:0] o_acc_read_index,
  input wire signed [31:0] i_acc_read_data,
  output wire o_valid,
  input wire i_ready,
  output wire signed [15:0] o_data,
  output wire [p_window_tag_width+p_index_width-1:0] o_tag,
  output wire o_last, o_error, o_busy,
  input wire i_s8_avg_valid,
  input wire signed [31:0] i_s8_avg_sum,
  input wire [p_count_width-1:0] i_s8_avg_count,
  input wire signed [15:0] i_s8_avg_min, i_s8_avg_max,
  input wire i_s8_avg_ready,
  output wire o_s8_avg_valid,
  output wire signed [15:0] o_s8_avg_data
);
  logic coverage_ok, coverage_fault;
  logic issuing, finish_busy, finish_ready;
  logic [p_channels-1:0] active_q;
  logic [p_index_width-1:0] index_q, last_index, next_index;
  logic [p_count_width-1:0] taps_q;
  logic average_q, empty_q, has_next;
  logic signed [15:0] min_q,max_q;
  logic [p_window_tag_width-1:0] window_tag_q;

  assign o_software_fallback = i_task_active && i_global_pool;
  assign o_consume_allow = i_task_active && !i_global_pool && coverage_ok && !coverage_fault;
  assign o_task_error = coverage_fault;
  assign o_busy = issuing || finish_busy;
  assign o_finish_start_ready = i_enable && i_task_active && !i_global_pool &&
      !i_flush && !coverage_fault && !o_busy;
  assign o_acc_read_index = index_q;
  assign o_last = empty_q || o_tag[p_index_width-1:0] == last_index;
  // 通过位移掩码屏蔽当前及更低通道，替代逐通道比较器与串行优先链。
  wire [p_channels-1:0] upper_active = active_q & (({p_channels{1'b1}} << index_q) << 1);
  always_comb begin
    next_index = '0;
    has_next = |upper_active;
    for (int lane = p_channels - 1; lane >= 0; lane--)
      if (upper_active[lane]) next_index = p_index_width'(lane);
  end

  s16_prefetch_coverage #(.p_channels(p_channels),.p_lanes(p_window_lanes),
      .p_slots(p_slots),.p_slot_width(p_slot_width),.p_position_width(p_position_width)) u_prefetch (
    .clk(clk),.rst_n(rst_n),.i_flush(i_flush),
    .i_request_fire(i_task_active && !i_global_pool && i_request_fire),
    .i_request_slot(i_request_slot),.i_request_position(i_request_position),.i_active(i_request_active),
    .i_response_fire(i_task_active && !i_global_pool && i_response_fire),
    .i_response_slot(i_response_slot),.i_response_column(i_response_column),
    .i_response_mask(i_response_mask),.i_response_last(i_response_last),.i_response_error(i_response_error),
    .i_consume_fire(i_task_active && !i_global_pool && i_consume_fire),
    .i_consume_slot(i_consume_slot),.i_consume_position(i_consume_position),
    .o_consume_ok(coverage_ok),.o_fault(coverage_fault));
  s16_pool_shared_finish #(.p_max_taps(p_max_taps),.p_count_width(p_count_width),
      .p_tag_width(p_window_tag_width+p_index_width),.p_dividers(p_dividers)) u_finish (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush || coverage_fault),
    .i_valid(issuing),.o_ready(finish_ready),.i_average(average_q),.i_value(i_acc_read_data),
    .i_valid_taps(empty_q ? '0 : taps_q),.i_activation_min(min_q),.i_activation_max(max_q),
    .i_tag({window_tag_q,index_q}),.o_valid(o_valid),.i_ready(i_ready),.o_busy(finish_busy),
    .o_data(o_data),.o_tag(o_tag),.o_error(o_error),
    .i_s8_avg_valid(i_s8_avg_valid),.i_s8_avg_sum(i_s8_avg_sum),.i_s8_avg_count(i_s8_avg_count),
    .i_s8_avg_min(i_s8_avg_min),.i_s8_avg_max(i_s8_avg_max),.i_s8_avg_ready(i_s8_avg_ready),
    .o_s8_avg_valid(o_s8_avg_valid),.o_s8_avg_data(o_s8_avg_data));

  // 仅发射有效标志保留异步复位，任务配置与通道索引由启动握手同步写入。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      issuing <= 1'b0;
    end else if (i_flush || coverage_fault) begin
      issuing <= 1'b0;
    end else if (i_finish_start_valid && o_finish_start_ready) begin
      issuing <= 1'b1;
    end else if (issuing && finish_ready && (empty_q || !has_next)) begin
      issuing <= 1'b0;
    end
  end

  always_ff @(posedge clk) begin
    if (!(i_flush || coverage_fault)) begin
      if (i_finish_start_valid && o_finish_start_ready) begin
        active_q <= i_finish_active;
        taps_q <= i_valid_taps;
        average_q <= i_average;
        empty_q <= !(|i_finish_active) || (i_valid_taps == '0);
        min_q <= i_activation_min;
        max_q <= i_activation_max;
        window_tag_q <= i_window_tag;
        index_q <= '0;
        last_index <= '0;
        for (int lane = p_channels - 1; lane >= 0; lane--)
          if (i_finish_active[lane]) index_q <= p_index_width'(lane);
        for (int lane = 0; lane < p_channels; lane++)
          if (i_finish_active[lane]) last_index <= p_index_width'(lane);
      end else if (issuing && finish_ready && !(empty_q || !has_next)) begin
        index_q <= next_index;
      end
    end
  end
endmodule

`default_nettype wire
