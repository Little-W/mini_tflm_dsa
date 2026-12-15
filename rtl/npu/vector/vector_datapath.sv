// -----------------------------------------------------------------------------
// 模块文件: vector_datapath.sv
// 功能说明: 向量引擎 16-PE 计算数据通路（激活/逐元素/Softmax/归约）
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/vector_pe.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 向量处理单元：在使能边沿保存操作数和操作码，输出乘加、极值及扩展乘法结果。
module vector_pe #(
  parameter bit ENABLE_EXTENDED_MULTIPLY=1'b1,
  parameter bit p_accumulator_preselected=1'b0
) (
  input wire clk, // 模块工作时钟。
  input wire i_en, // 保存本周期操作码、操作数和累加初值。
  input wire [2:0] i_op, // 选择乘加、求和、极值或扩展乘法的操作码。
  input wire signed [15:0] i_a, // 第一个十六位有符号运算输入。
  input wire signed [15:0] i_b, // 第二个十六位有符号运算输入。
  input wire signed [31:0] i_acc, // 三十二位累加初值或极值比较初值。
  output wire signed [31:0] o_result // 当前已寄存操作数的三十二位计算结果。
);
  // 仅保存极值比较方向位，避免未用操作码高位被综合裁剪告警。
  logic op_is_min;
  logic signed [15:0] a, b;
  logic signed [31:0] acc;
  logic signed [31:0] product_ss, extended_a;
  logic signed [32:0] mac_value;
  logic acc_high_equal, acc_less_than_a;
  logic [16:0] low_difference;
  logic result_multiply, result_zero, result_compare;
  logic compare_select;

  // 求和模式使用常量一，暂停时操作数和操作码共同保持。
  always_ff @(posedge clk) begin
    if (i_en) begin
      op_is_min <= i_op[0];
      // 输出来源与操作数共同保存，后级数据选择直接使用寄存资格。
      result_multiply <= 1'b0;
      result_zero <= 1'b0;
      result_compare <= 1'b0;
      case (i_op)
        3'd0, 3'd1, 3'd4: result_multiply <= 1'b1;
        3'd2, 3'd3: result_compare <= 1'b1;
        3'd5, 3'd6: result_zero <= 1'b1;
        default: begin end
      endcase
      a <= i_a;
      b <= i_op == 3'd1 ? 16'sd1 : i_b;
      if (p_accumulator_preselected) acc <= i_acc;
      else case (i_op)
        3'd4, 3'd5, 3'd6: acc <= 32'sd0;
        default: acc <= i_acc;
      endcase
    end
  end
  // 对保存的操作数执行乘加，并保留结果的低三十二位。
  assign mac_value = $signed(a) * $signed(b) + $signed({acc[31], acc});
  assign product_ss = mac_value[31:0];
  assign extended_a = {{16{a[15]}},a};
  // 高半字相等时比较低半字；高半字不等时，完整累加值的符号决定次序。
  assign acc_high_equal = acc[31:16] == {16{a[15]}};
  // 十七位差值覆盖低半字的完整无符号范围，最高位表示借位。
  assign low_difference = {1'b0, acc[15:0]} - {1'b0, a[15:0]};
  assign acc_less_than_a = acc_high_equal ? low_difference[16] : acc[31];
  assign compare_select = result_compare && (acc_less_than_a ^ op_is_min);
  generate
      assign o_result = result_multiply ? product_ss : result_zero ? 32'sd0 :
          compare_select ? extended_a : acc;
    
  endgenerate
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/softmax/vector_softmax_accumulator.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 指数累加器先保存数据及舍入进位，再在下一边沿更新三十二位累计结果。
module vector_softmax_accumulator (
    input wire clk, // 模块工作时钟。
    input wire rst_n, // 低有效复位输入。
    input wire i_clear, // 清除指数累计值和待处理输入标志。
    input wire i_vld, // 本周期的指数值及舍入进位有效。
    input wire [19:0] i_value, // 待累加的二十位指数近似值。
    input wire i_increment, // 待累加值的舍入增量。
    output wire [31:0] o_sum // 流水累计得到的三十二位指数和。
);
    //! 0. 辅助定义
    //! -----------

    logic add_pending;
    logic sum_clear;
    logic [19:0] value_stage;
    logic increment_stage;
    logic [31:0] sum;
    logic [31:0] sum_next;
    logic unused_sum_carry;

    //! 1. 输入处理
    //! -----------

    assign sum_clear = !rst_n || i_clear;
    assign {unused_sum_carry, sum_next} = {1'b0, sum} + {13'd0, value_stage} + 33'(increment_stage);

    //! 2. 保存输入与累计结果
    //! ---------------------

    // 任务初始化同时清除累计结果和待处理标志，新的有效数据不会跨任务保留。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            add_pending <= 1'b0;
        end else if (i_clear) begin
            add_pending <= 1'b0;
        end else begin
            add_pending <= i_vld;
        end
    end

    always_ff @(posedge clk) begin
        value_stage <= i_value;
        increment_stage <= i_increment;
        if (sum_clear) begin
            sum <= '0;
        end else if (add_pending) begin
            sum <= sum_next;
        end
    end
    //! 3. 输出累计结果
    //! ---------------

    assign o_sum = sum;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/softmax/vector_softmax.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// INT8 Softmax 使用预先生成的 Q31 指数表，并采用最近偶数舍入。
// 输入、指数值存储、DMA 和有符号乘法器由向量引擎提供。
module vector_softmax #(
  parameter int MAX_DEPTH = 16,
  localparam int IW = MAX_DEPTH <= 1 ? 1 : $clog2(MAX_DEPTH),
  parameter int unsigned MULTIPLIER_LATENCY = 0,
  parameter bit INPUT_REGISTERED = 1'b0
) (
  input wire clk /* 模块工作时钟。 */, rst_n /* 低有效复位输入。 */,
  input wire start, // 开始当前向量的 Softmax 计算。
  input wire [31:0] depth, // 本次参与 Softmax 的有效元素数。
  output wire ready /* 能够接收新的 Softmax 任务。 */, done /* 本次 Softmax 的全部输出已生成。 */,
  output wire [1:0] error, // 当前任务发生长度或查表读取错误。
  output wire [IW-1:0] input_index, // 当前需要读取的输入元素索引。
  input wire signed [7:0] input_data, // 所选输入元素的有符号八位数值。
  output wire lut_req_valid, // 指数近似查表请求有效。
  input wire lut_req_ready, // 查表读取逻辑能够接收当前请求。
  output wire [7:0] lut_index, // 指数近似表的读取索引。
  input wire lut_rsp_valid, // 指数近似表返回数据有效。
  input wire [31:0] lut_rsp_data, // 指数近似表返回的数值。
  input wire lut_rsp_error, // 指数近似表读取发生错误。
  output wire exp_we, // 使能写入当前元素的指数近似值。
  output wire [IW-1:0] exp_index, // 指数值缓存的当前读写索引。
  input wire signed [31:0] exp_rdata, // 指数值缓存返回的数据。
  output wire out_we, // 当前归一化结果的写入使能。
  output wire [IW-1:0] out_index, // 当前归一化结果的元素索引。
  output wire signed [7:0] out_data, // 当前元素的八位 Softmax 输出。
  output wire signed [31:0] mul_a /* 共享乘法器的第一个有符号操作数。 */, mul_b /* 共享乘法器的第二个有符号操作数。 */,
  input wire signed [63:0] mul_product // 共享乘法器返回的完整有符号乘积。
);
  //! 0. 辅助定义
  //! -----------


  logic [1:0] error_int;
  logic signed [31:0] mul_a_int;
  logic signed [31:0] mul_b_int;
  logic signed [7:0] out_data_int;
  typedef enum logic [4:0] {
    IDLE, FIND_MAX, LUT_REQUEST, LUT_WAIT, NORMALIZE, RECIP_INIT,
    RECIP_ERROR, RECIP_UPDATE, RECIP_SCALE, OUTPUT_MULT, OUTPUT_STORE, FINISH,
    RECIP_INIT_WAIT, RECIP_ERROR_WAIT, RECIP_UPDATE_WAIT, RECIP_ROUND, MULTIPLY_WAIT, LUT_DRAIN,
    NORMALIZE_COMMIT, MAX_READ, LUT_READ
  } state_t;
  state_t c_st, reciprocal_return;
  logic signed [31:0] reciprocal_q31;
  localparam int MW = MULTIPLIER_LATENCY < 2 ? 1 : $clog2(MULTIPLIER_LATENCY+1);
  logic [MW-1:0] multiply_wait_count;
  logic multiply_output;
  localparam int CW = MAX_DEPTH < 2 ? 1 : $clog2(MAX_DEPTH+1);
  logic [CW-1:0] count;
  logic [IW-1:0] index;
  logic signed [7:0] maximum;
  logic [31:0] sum;
  logic lut_accept_fire;
  logic sum_clear_fire;
  logic sum_i_vld;
  logic sum_i_clear;
  logic [19:0] sum_i_value;
  logic sum_i_increment;
  logic [31:0] sum_o_value;
  logic signed [31:0] half_denominator, estimate, residual, reciprocal;
  logic [1:0] iteration;
  logic [5:0] result_shift;
  logic signed [32:0] reciprocal_quotient_q;
  logic reciprocal_increment_q;
  logic signed [17:0] output_shift_base_q;
  logic [5:0] leading_zeros;
  logic [31:0] normalized_minus_one;

  logic normalization_invalid;
  logic norm8_zero;
  logic [31:0] norm8;
  logic norm8_zero_q;
  logic [31:0] norm8_q;
  logic norm4_zero;
  logic [31:0] norm4;
  logic norm2_zero;
  logic [31:0] norm2;
  logic norm1_zero;
  logic [31:0] norm1;
  logic signed [32:0] reciprocal_input_quotient;
  logic reciprocal_input_increment;
  logic signed [17:0] output_input_value;
  logic signed [17:0] output_shift8;
  logic signed [17:0] output_shift4;
  logic signed [17:0] output_shift2;
  logic signed [17:0] output_shift1;
  logic output_increment;
  logic [7:0] output_rounded_byte;
  logic output_above_range;
  logic [31:0] reciprocal_rounded_word;
  logic reciprocal_above_range;
  logic signed [31:0] reciprocal_rounded_q31;
  logic signed [33:0] update_scaled;
  logic signed [31:0] update_saturated;
  logic [31:0] estimate_lhs, estimate_rhs, estimate_next;
  logic estimate_initial_q;
  logic [31:0] residual_next;
  logic unused_estimate_carry;
  logic signed [32:0] reciprocal_scaled;
  logic signed [31:0] reciprocal_saturated;

  //! 1. 输入处理
  //! -----------

  // 有效累计值位于 [2^19, 2^31)，所需左移量为一至十二位。
  // 八位粗移位先寄存，四位、两位和一位细移位在下一周期合并。
  assign normalization_invalid = sum[31] || !(|sum[30:19]);
  assign norm8_zero = (sum[31:24] == 0);
  assign norm8 = norm8_zero ? {sum[23:0], 8'b0} : sum;
  always_ff @(posedge clk) begin
    if (c_st == NORMALIZE) begin
      norm8_q <= norm8;
      norm8_zero_q <= norm8_zero;
    end
  end
  assign norm4_zero =(norm8_q[31:28]==0);
  assign norm4 =norm4_zero ? {norm8_q[27:0],4'b0} : norm8_q;
  assign norm2_zero =(norm4[31:30]==0);
  assign norm2 =norm2_zero ? {norm4[29:0],2'b0} : norm4;
  assign norm1_zero =!norm2[31];
  assign norm1 =norm1_zero ? {norm2[30:0],1'b0} : norm2;
  assign leading_zeros = {2'b00, norm8_zero_q, norm4_zero, norm2_zero, norm1_zero};
  assign normalized_minus_one={1'b0,norm1[30:0]};

  // 接收乘积时保存商、保护位和舍弃位信息，随后寄存阶段完成舍入。
  assign reciprocal_input_quotient = mul_product[63:31];
  assign reciprocal_input_increment = mul_product[30] && ((|mul_product[29:0]) || mul_product[31]);

  // 深度不超过 256 时，输出右移量为 54 至 62。接收边沿先固定移出 48 位，
  // 后续组合逻辑完成剩余移位；保护位和舍弃位保留最近偶数舍入所需信息。
  assign output_input_value = {mul_product[63:48], mul_product[47], (|mul_product[46:0])};
  assign output_shift8 =result_shift[3] ?
      {{8{output_shift_base_q[17]}},output_shift_base_q[17:9],(|output_shift_base_q[8:0])} : output_shift_base_q;
  assign output_shift4 =result_shift[2] ?
      {{4{output_shift8[17]}},output_shift8[17:5],(|output_shift8[4:0])} : output_shift8;
  assign output_shift2 =result_shift[1] ?
      {{2{output_shift4[17]}},output_shift4[17:3],(|output_shift4[2:0])} : output_shift4;
  assign output_shift1 =result_shift[0] ?
      {output_shift2[17],output_shift2[17:2],(|output_shift2[1:0])} : output_shift2;
  assign output_increment =output_shift1[1] && (output_shift1[0] || output_shift1[2]);
  // 原生八位舍入与饱和判断。
  assign output_rounded_byte = output_shift1[9:2] + 8'(output_increment);
  assign output_above_range = (output_shift1[9:2] == 8'd255) ||
      (output_increment && (output_shift1[9:2] == 8'd254));

  // 正向饱和条件由舍入前的商确定，原生 32 位递增利用 CARRY4。
  assign reciprocal_above_range = !reciprocal_quotient_q[32] &&
      (reciprocal_quotient_q[31] || (&reciprocal_quotient_q[30:0]));
  assign reciprocal_rounded_word = reciprocal_quotient_q[31:0] + 32'(reciprocal_increment_q);
  assign reciprocal_rounded_q31 = reciprocal_above_range ?
      32'sh7fff_ffff : $signed(reciprocal_rounded_word);
  assign update_scaled ={reciprocal_q31,2'b00};
  assign update_saturated =
      update_scaled[33:31]!={3{update_scaled[31]}} ?
      (update_scaled[33] ? 32'sh8000_0000 : 32'sh7fff_ffff) : update_scaled[31:0];
  // 初值和迭代更新共用完整三十二位模加法，操作数选择与后续舍入分属不同周期。
  assign estimate_lhs = estimate_initial_q ? 32'd1515870810 : estimate;
  assign estimate_rhs = estimate_initial_q ? reciprocal_q31 : update_saturated;
  // 原生 32 位加法利用 FPGA CARRY4 进位链节省 LUT。
  assign {unused_estimate_carry, estimate_next} = {1'b0, estimate_lhs} + {1'b0, estimate_rhs};
  assign residual_next = 32'h2000_0000 - $unsigned(reciprocal_q31);
  assign reciprocal_scaled ={estimate,1'b0};
  assign reciprocal_saturated =
      reciprocal_scaled[32:31]!={2{reciprocal_scaled[31]}} ?
      (reciprocal_scaled[32] ? 32'sh8000_0000 : 32'sh7fff_ffff) : reciprocal_scaled[31:0];

  // 初值与迭代类型随乘法请求保存，完成周期直接使用已准备的操作数选择。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) estimate_initial_q <= 1'b0;
    else if (c_st == RECIP_INIT) estimate_initial_q <= 1'b1;
    else if (c_st == RECIP_UPDATE) estimate_initial_q <= 1'b0;
  end

  // 响应边沿保存指数数据及舍入增量，下一边沿完成累加。
  assign lut_accept_fire = (c_st == LUT_WAIT) && lut_rsp_valid && !lut_rsp_error && !lut_rsp_data[31];
  assign sum_clear_fire = (c_st == IDLE) && start;
  assign sum_i_vld = lut_accept_fire;
  assign sum_i_clear = sum_clear_fire;
  assign sum_i_value = lut_rsp_data[31:12];
  assign sum_i_increment = lut_rsp_data[11] && ((|lut_rsp_data[10:0]) || lut_rsp_data[12]);
  assign sum = sum_o_value;

  //! 2. 更新状态与数据
  //! -----------------

  vector_softmax_accumulator u_sum (
      .clk        (clk),
      .rst_n      (rst_n),
      .i_clear    (sum_i_clear),
      .i_vld      (sum_i_vld),
      .i_value    (sum_i_value),
      .i_increment(sum_i_increment),
      .o_sum      (sum_o_value)
  );

  // 倒数舍入数据在乘法完成时保存，状态保证下一拍才使用该结果。
  always_ff @(posedge clk) begin
    if (!rst_n) begin
    end else begin
      case (c_st)
        RECIP_INIT, RECIP_ERROR, RECIP_UPDATE: begin
          if (MULTIPLIER_LATENCY == 0) begin
            reciprocal_quotient_q <= reciprocal_input_quotient;
            reciprocal_increment_q <= reciprocal_input_increment;
          end
        end
        MULTIPLY_WAIT: begin
          if (multiply_wait_count == MW'(1)) begin
            if (multiply_output) begin
            end else begin
              reciprocal_quotient_q <= reciprocal_input_quotient;
              reciprocal_increment_q <= reciprocal_input_increment;
            end
          end
        end
        default: begin end
      endcase
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      c_st <= IDLE;
      reciprocal_return <= IDLE;
      reciprocal_q31 <= '0;
      count <= '0;
      index <= '0;
      maximum <= -8'sd128;
      multiply_wait_count <= '0;
      multiply_output <= 1'b0;
      half_denominator <= '0;
      estimate <= '0;
      residual <= '0;
      reciprocal <= '0;
      iteration <= '0;
      result_shift <= '0;
      output_shift_base_q <= '0;
      error_int <= '0;
    end else begin
      case (c_st)
        IDLE: begin
          if (start) begin
            error_int <= '0;
            count <= CW'(depth);
            index <= '0;
            maximum <= -8'sd128;
            if (depth == 32'd0 || depth > 32'(MAX_DEPTH)) begin
              error_int <= 2'b01;
              c_st <= FINISH;
            end else begin
              c_st <= INPUT_REGISTERED ? MAX_READ : FIND_MAX;
            end
          end
        end
        // 同步输入端口在读取状态保存当前下标对应的字节。
        MAX_READ: c_st <= FIND_MAX;
        LUT_READ: c_st <= LUT_REQUEST;
        FIND_MAX: begin
          if (input_data > maximum) begin
            maximum <= input_data;
          end
          if ((CW'(index) + CW'(1)) < count) begin
            index <= index + IW'(1);
            if (INPUT_REGISTERED) c_st <= MAX_READ;
          end else begin
            index <= '0;
            c_st <= INPUT_REGISTERED ? LUT_READ : LUT_REQUEST;
          end
        end
        LUT_REQUEST: begin
          if (lut_req_ready) begin
            c_st <= LUT_WAIT;
          end
        end
        LUT_WAIT: begin
          if (lut_rsp_valid) begin
            if (lut_rsp_error || lut_rsp_data[31]) begin
              error_int <= 2'b10;
              c_st <= FINISH;
            end else if ((CW'(index) + CW'(1)) < count) begin
              index <= index + IW'(1);
              c_st <= INPUT_REGISTERED ? LUT_READ : LUT_REQUEST;
            end else begin
              c_st <= LUT_DRAIN;
            end
          end
        end
        // 最后一个指数在此边沿完成累加，随后归一化使用完整的累计结果。
        LUT_DRAIN: begin
          c_st <= NORMALIZE;
        end
        NORMALIZE: begin
          if (normalization_invalid) begin
            error_int <= 2'b01;
            c_st <= FINISH;
          end else begin
            c_st <= NORMALIZE_COMMIT;
          end
        end
        NORMALIZE_COMMIT: begin
          half_denominator <= {2'b01, normalized_minus_one[30:2],
              (normalized_minus_one[1] && normalized_minus_one[0])};
          result_shift <= 6'(7'd66 - {1'b0, leading_zeros});
          iteration <= '0;
          c_st <= RECIP_INIT;
        end
        RECIP_INIT: begin
          reciprocal_return <= RECIP_INIT_WAIT;
          if (MULTIPLIER_LATENCY == 0) begin
            c_st <= RECIP_ROUND;
          end else begin
            multiply_wait_count <= MW'(MULTIPLIER_LATENCY);
            multiply_output <= 1'b0;
            c_st <= MULTIPLY_WAIT;
          end
        end
        RECIP_INIT_WAIT: begin
          estimate <= $signed(estimate_next);
          c_st <= RECIP_ERROR;
        end
        RECIP_ERROR: begin
          reciprocal_return <= RECIP_ERROR_WAIT;
          if (MULTIPLIER_LATENCY == 0) begin
            c_st <= RECIP_ROUND;
          end else begin
            multiply_wait_count <= MW'(MULTIPLIER_LATENCY);
            multiply_output <= 1'b0;
            c_st <= MULTIPLY_WAIT;
          end
        end
        RECIP_ERROR_WAIT: begin
          residual <= $signed(residual_next);
          c_st <= RECIP_UPDATE;
        end
        RECIP_UPDATE: begin
          reciprocal_return <= RECIP_UPDATE_WAIT;
          if (MULTIPLIER_LATENCY == 0) begin
            c_st <= RECIP_ROUND;
          end else begin
            multiply_wait_count <= MW'(MULTIPLIER_LATENCY);
            multiply_output <= 1'b0;
            c_st <= MULTIPLY_WAIT;
          end
        end
        RECIP_UPDATE_WAIT: begin
          estimate <= $signed(estimate_next);
          if (iteration == 2'd2) begin
            c_st <= RECIP_SCALE;
          end else begin
            iteration <= iteration + 2'd1;
            c_st <= RECIP_ERROR;
          end
        end
        RECIP_ROUND: begin
          reciprocal_q31 <= reciprocal_rounded_q31;
          c_st <= reciprocal_return;
        end
        RECIP_SCALE: begin
          reciprocal <= reciprocal_saturated;
          index <= '0;
          c_st <= OUTPUT_MULT;
        end
        OUTPUT_MULT: begin
          if (MULTIPLIER_LATENCY == 0) begin
            output_shift_base_q <= output_input_value;
            c_st <= OUTPUT_STORE;
          end else begin
            multiply_wait_count <= MW'(MULTIPLIER_LATENCY);
            multiply_output <= 1'b1;
            c_st <= MULTIPLY_WAIT;
          end
        end
        MULTIPLY_WAIT: begin
          if (multiply_wait_count == MW'(1)) begin
            if (multiply_output) begin
              output_shift_base_q <= output_input_value;
              c_st <= OUTPUT_STORE;
            end else begin
              c_st <= RECIP_ROUND;
            end
          end else begin
            multiply_wait_count <= multiply_wait_count - MW'(1);
          end
        end
        OUTPUT_STORE: begin
          if ((CW'(index) + CW'(1)) < count) begin
            index <= index + IW'(1);
            c_st <= OUTPUT_MULT;
          end else begin
            c_st <= FINISH;
          end
        end
        FINISH: begin
          c_st <= IDLE;
        end
        default: begin
          error_int <= 2'b10;
          c_st <= FINISH;
        end
      endcase
    end
  end

  //! 3. 生成输出
  //! -----------

  always_comb begin
    mul_a_int = '0;
    mul_b_int = '0;
    case (c_st)
      RECIP_INIT: begin
        mul_a_int = half_denominator;
        mul_b_int = -32'sd1010580540;
      end
      RECIP_ERROR: begin
        mul_a_int = half_denominator;
        mul_b_int = estimate;
      end
      RECIP_UPDATE: begin
        mul_a_int = estimate;
        mul_b_int = residual;
      end
      OUTPUT_MULT: begin
        mul_a_int = reciprocal;
        mul_b_int = exp_rdata;
      end
      default: ;
    endcase
    if (output_shift_base_q[17]) begin
      out_data_int = -8'sd128;
    end else if ((|output_shift1[17:10]) || output_above_range) begin
      out_data_int = 8'sd127;
    end else begin
      out_data_int = {~output_rounded_byte[7], output_rounded_byte[6:0]};
    end
  end

  assign ready = c_st == IDLE;
  assign done = c_st == FINISH;
  assign input_index = IW'(index);
  assign lut_req_valid = c_st == LUT_REQUEST;
  assign lut_index = 8'($signed(32'(maximum)) - $signed(32'(input_data)));
  assign exp_we = lut_accept_fire;
  assign exp_index = IW'(index);
  assign out_we = c_st == OUTPUT_STORE;
  assign out_index = IW'(index);

`ifdef NPU_SIM_ASSERT
  initial if (MAX_DEPTH<1 || MAX_DEPTH>256) $fatal(1,"Softmax depth must be in [1,256]");
`endif

  assign error = error_int;
  assign mul_a = mul_a_int;
  assign mul_b = mul_b_int;
  assign out_data = out_data_int;
endmodule

`default_nettype wire
