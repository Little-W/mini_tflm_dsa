// -----------------------------------------------------------------------------
// 模块文件: vector_control.sv
// 功能说明: 向量引擎主状态机、配置校验与多模式调度控制器
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/vector_config_check.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 按阶段检查描述符；调用方在 done 有效前保持 cfg 稳定。
module vector_config_check #(
  parameter int TILE=16,
  parameter int PE_COUNT=(TILE<16 ? TILE : 16),
  parameter int MAX_TAPS=49,
  parameter int POOL_MAX_TAPS=256
) (
  input wire clk /* 模块工作时钟。 */,rst_n /* 低有效复位输入。 */,start /* 启动一次向量任务配置检查。 */,
  input wire i_input_range, // 为输入张量读取方式选择受检地址区间。
  input wire [1:0] i_zo_vpu_mode, // LCV-QZO VPU 模式：00 正常，01 EMA，10 UPD。
  input wire vector_engine_pkg::vector_engine_cfg_t cfg, // 检查完成前保持稳定的向量任务配置。
  output wire ready /* 能够接收新的配置检查请求。 */,done /* 本次配置检查完成。 */,error /* 配置字段、尺寸或地址范围检查失败。 */,
  output wire [31:0] kernel_count /* 卷积核或池化窗口包含的位置总数。 */,position_count /* 输出图像的空间位置总数。 */,
  output wire [32:0] o_read_end[4] // 四个受检读取区间的右端地址，不包含该地址。
);
  import vector_engine_pkg::*;

  logic error_int;
  logic [31:0] kernel_count_int;
  logic [32:0] o_read_end_int [4];
  logic [31:0] position_count_int;

  // 定宽范围检查辅助函数。
  function automatic logic input_offset_valid(input logic signed [31:0] value);
    logic high_zero, high_one, low_nonzero;
    high_zero = !(|value[31:8]);
    high_one = &value[31:8];
    low_nonzero = |value[6:0];
    input_offset_valid =
        (high_zero && (!value[7] || !low_nonzero)) || (high_one && value[7] && low_nonzero);
  endfunction
  function automatic logic input_offset16_valid(input logic signed [15:0] value);
    logic high_zero, high_one, low_nonzero;
    high_zero = !(|value[15:8]);
    high_one = &value[15:8];
    low_nonzero = |value[6:0];
    input_offset16_valid =
        (high_zero && (!value[7] || !low_nonzero)) || (high_one && value[7] && low_nonzero);
  endfunction
  function automatic logic output_offset_valid(input logic signed [31:0] value);
    output_offset_valid = value[31:8] == {24{value[7]}};
  endfunction
  function automatic logic shift_valid(input logic signed [31:0] value, input bit positive);
    shift_valid =
        ((!(|value[31:5])) && (positive ? value[4:0] != 5'd31 : value[4:0] == 5'd0)) ||
        ((&value[31:5]) && (|value[4:0]));
  endfunction
  function automatic logic left_shift_valid(input logic signed [31:0] value);
    left_shift_valid = !(|value[31:5]) && value[4:0] <= 5'd22;
  endfunction

  // 流式配置校验：乘法与区间算术复用单一 33 位 ALU，RANGE_PREP 预锁存基址与字节长度消除堆叠宽多路器。
  typedef enum logic [3:0] {
    IDLE,
    MUL_LOAD,
    MUL_RUN,
    CAPTURE,
    RANGE_PREP,
    RANGE_ADD,
    RANGE_DELTA,
    RANGE_CMP1,
    RANGE_CMP2,
    RANGE_CMP3,
    COMPLETE
  } state_t;
  state_t state;
  logic [3:0] phase;
  logic [2:0] range_index;

  logic [31:0] mul_a, mul_acc;
  logic [15:0] mul_b;
  logic        mul_a_hi_ovf, mul_ovf;

  logic        spatial, depthwise, binary_vector, add_s8, softmax_s8;
  logic        static_fields_ok, static_fields_ok_q;
  logic        activation_range_ok, activation_range_s16_ok;
  wire act_min_hi16_ok = (cfg.activation_min[31:16] == {16{cfg.activation_min[15]}});
  wire act_max_hi16_ok = (cfg.activation_max[31:16] == {16{cfg.activation_max[15]}});
  wire act_s16_order_ok = ($signed(cfg.activation_min[15:0]) <= $signed(cfg.activation_max[15:0]));
  assign activation_range_s16_ok = act_min_hi16_ok && act_max_hi16_ok && act_s16_order_ok;
  assign activation_range_ok =
      act_min_hi16_ok && (cfg.activation_min[15:8] == {8{cfg.activation_min[7]}}) &&
      act_max_hi16_ok && (cfg.activation_max[15:8] == {8{cfg.activation_max[7]}}) &&
      act_s16_order_ok;

  logic [31:0] selected_base, selected_bytes, range_base_q;
  logic        selected_bytes_overflow, selected_enable;
  logic        range_enable_q, range_size_ok;
  logic [32:0] range_end_q, output_end_q;
  logic [31:0] safe_margin_bytes_q;
  logic        safe_margin_ovf_q;
  logic        output_le_range_q, exact_inplace_q;
  logic        range_before_output_q, output_before_range_q;

  assign ready = (state == IDLE);
  assign done  = (state == COMPLETE);
  wire zo_ema = (i_zo_vpu_mode == 2'b01);
  wire zo_upd = (i_zo_vpu_mode == 2'b10);
  wire zo_any = zo_ema || zo_upd;
  assign spatial       = !zo_any && (cfg.op <= MINPOOL_S8);
  assign depthwise     = !zo_any && (cfg.op == DW_S8);
  assign add_s8        = !zo_any && (cfg.op == ADD_S8);
  assign softmax_s8    = !zo_any && (cfg.op == SOFTMAX_S8);
  assign binary_vector = zo_upd || (!zo_any && (cfg.op == VEC_DOT || cfg.op == VEC_HADAMARD || add_s8));

  wire spatial_stride_zero_margin =
      (cfg.image.stride_h >= 16'd2) && (cfg.image.stride_w >= 16'd2) &&
      (cfg.image.pad_top < cfg.image.stride_h) && (cfg.image.pad_left < cfg.image.stride_w);

  localparam int SOFT_DEPTH_W = $clog2(TILE + 1);
  wire [15:0] soft_depth = cfg.length[15:0];
  wire [15:0] soft_rows  = (cfg.length[31:16] == 16'd0) ? 16'd1 : cfg.length[31:16];

  // 共享 16/17 位坐标边界计算（phase 8 / phase 9 复用）。
  wire [15:0] coord_out_m1  = ((phase == 4'd8) ? cfg.image.output_h : cfg.image.output_w) - 16'd1;
  wire [16:0] coord_lim_sum = {1'b0, (phase == 4'd8) ? cfg.image.input_h : cfg.image.input_w} +
                              {1'b0, (phase == 4'd8) ? cfg.image.pad_top : cfg.image.pad_left};
  wire        coord_in_range = !mul_ovf && !(|mul_acc[31:17]) && (mul_acc[16:0] < coord_lim_sum);

  wire [31:0] product_scaled_val = cfg.vector_s16 ? {mul_acc[30:0], 1'b0} : mul_acc;
  wire        product_scaled_ovf = mul_ovf || (cfg.vector_s16 && mul_acc[31]);

  // 统一合并所有区间的字节长度生成：先 4 选 1 取基础长度，再做单一 0/1/2 位左移。
  wire nonspatial_in_x2  = zo_any || cfg.vector_s16;
  wire nonspatial_out_x2 = zo_ema || (add_s8 && cfg.vector_s16);
  wire nonspatial_out_x1 = zo_upd || add_s8;
  wire nonspatial_out_x4 = !nonspatial_out_x2 && !nonspatial_out_x1 && (cfg.op == VEC_HADAMARD);
  wire nonspatial_out_const4 = (range_index == 3'd0) && !nonspatial_out_x2 && !nonspatial_out_x1 && !nonspatial_out_x4;
  wire [1:0] nonspatial_shift =
      (range_index == 3'd0) ? (nonspatial_out_x4 ? 2'd2 : nonspatial_out_x2 ? 2'd1 : 2'd0) :
      (range_index == 3'd2 && zo_upd) ? 2'd0 :
      (nonspatial_in_x2 ? 2'd1 : 2'd0);

  logic [1:0] len_raw_sel, len_shift_sel;
  logic [31:0] len_raw;
  always_comb begin
    if (spatial) begin
      if (range_index >= 3'd3) begin
        len_raw_sel   = 2'd2; // input_c << 2
        len_shift_sel = (range_index == 3'd3 && cfg.vector_s16 && depthwise) ? 2'd1 : 2'd0;
      end else begin
        len_raw_sel   = 2'd0; // mul_acc
        len_shift_sel = (range_index != 3'd2 && cfg.vector_s16) ? 2'd1 : 2'd0;
      end
    end else if (softmax_s8) begin
      len_raw_sel   = (range_index == 3'd2) ? 2'd3 : 2'd0;
      len_shift_sel = 2'd0;
    end else begin
      len_raw_sel   = nonspatial_out_const4 ? 2'd3 : 2'd1;
      len_shift_sel = nonspatial_out_const4 ? 2'd0 : nonspatial_shift;
    end

    case (len_raw_sel)
      2'd0:    len_raw = mul_acc;
      2'd1:    len_raw = cfg.length;
      2'd2:    len_raw = {14'd0, cfg.image.input_c, 2'b00};
      default: len_raw = softmax_s8 ? 32'd1024 : 32'd4;
    endcase

    case (len_shift_sel)
      2'd1:    selected_bytes = {len_raw[30:0], 1'b0};
      2'd2:    selected_bytes = {len_raw[29:0], 2'b00};
      default: selected_bytes = len_raw;
    endcase

    case (len_raw_sel)
      2'd0:    selected_bytes_overflow = spatial && (mul_ovf || (len_shift_sel[0] && mul_acc[31]));
      2'd1:    selected_bytes_overflow = (len_shift_sel == 2'd2) ? (|cfg.length[31:30]) :
                                         (len_shift_sel == 2'd1) ? cfg.length[31] : 1'b0;
      default: selected_bytes_overflow = 1'b0;
    endcase
  end

  always_comb begin
    case (range_index)
      3'd0:    begin selected_base = cfg.output_base;     selected_enable = 1'b1; end
      3'd1:    begin selected_base = cfg.input_base;      selected_enable = 1'b1; end
      3'd2:    begin selected_base = cfg.rhs_base;        selected_enable = depthwise || binary_vector || softmax_s8; end
      3'd3:    begin selected_base = cfg.bias_base;       selected_enable = depthwise && (cfg.bias_base != 32'd0); end
      3'd4:    begin selected_base = cfg.multiplier_base; selected_enable = depthwise; end
      default: begin selected_base = cfg.shift_base;      selected_enable = depthwise; end
    endcase
  end

  // 单一 33 位共享 ALU：同时执行移位乘法累加（MUL_RUN）与区间加减比较（RANGE_*）。
  logic [32:0] ralu_a, ralu_b;
  logic        ralu_sub;
  always_comb begin
    ralu_a   = {1'b0, mul_acc};
    ralu_b   = {1'b0, mul_a};
    ralu_sub = 1'b0;
    case (state)
      MUL_RUN:     begin ralu_a = {1'b0, mul_acc};         ralu_b = {1'b0, mul_a};               ralu_sub = 1'b0; end
      RANGE_ADD:   begin ralu_a = {1'b0, range_base_q};    ralu_b = {1'b0, mul_a};               ralu_sub = 1'b0; end
      RANGE_DELTA: begin ralu_a = {1'b0, range_base_q};    ralu_b = {1'b0, cfg.output_base};     ralu_sub = 1'b1; end
      RANGE_CMP1:  begin ralu_a = {1'b0, cfg.output_base}; ralu_b = range_end_q;                 ralu_sub = 1'b1; end
      RANGE_CMP2:  begin ralu_a = {1'b0, range_base_q};    ralu_b = output_end_q;                ralu_sub = 1'b1; end
      default:     begin ralu_a = {1'b0, mul_acc};         ralu_b = {1'b0, safe_margin_bytes_q}; ralu_sub = 1'b1; end
    endcase
  end
  wire [33:0] ralu_res = {1'b0, ralu_a} + {1'b0, (ralu_sub ? ~ralu_b : ralu_b)} + {33'd0, ralu_sub};
  wire        ralu_ge  = ralu_res[33];

  wire [16:0] spatial_c_bytes    = cfg.vector_s16 ? {cfg.image.input_c, 1'b0} : {1'b0, cfg.image.input_c};
  wire [16:0] spatial_c_bytes_m1 = spatial_c_bytes - 17'd1;
  wire        spatial_c_bytes_pow2 = (spatial_c_bytes != 17'd0) && ((spatial_c_bytes & spatial_c_bytes_m1) == 17'd0);
  wire        delta_eq_margin = (ralu_res[31:0] == 32'd0);
  wire        delta_ge_margin = ralu_ge;
  wire        spatial_delta_c_aligned = delta_eq_margin ||
      (spatial_c_bytes_pow2 && ((mul_acc[16:0] & spatial_c_bytes_m1) == 17'd0));
  wire        zo_overlap_ok =
      ((zo_ema && range_index == 3'd1) || (zo_upd && range_index == 3'd2)) && exact_inplace_q;
  wire        add_overlap_ok =
      add_s8 && (range_index == 3'd1 || range_index == 3'd2) && output_le_range_q;
  wire        softmax_overlap_ok =
      softmax_s8 && (range_index == 3'd1) && output_le_range_q;
  wire        spatial_overlap_ok =
      spatial && (range_index == 3'd1) && output_le_range_q &&
      (cfg.image.output_w <= cfg.image.input_w) && !safe_margin_ovf_q &&
      delta_ge_margin &&
      ((cfg.image.input_c <= 16'(TILE)) || spatial_delta_c_aligned);
  wire        safe_overlap_ok = zo_overlap_ok || add_overlap_ok || softmax_overlap_ok || spatial_overlap_ok;

  wire output_offset_ok = output_offset_valid(cfg.output_offset);
  always_comb begin
    static_fields_ok = cfg.op <= SOFTMAX_S8;
    if (zo_any) begin
      static_fields_ok = (cfg.length != 0) && (cfg.input_base[0] == 1'b0) &&
                         (zo_upd || cfg.output_base[0] == 1'b0);
    end else if (spatial) begin
      static_fields_ok = static_fields_ok && cfg.image.input_h != 0 && cfg.image.input_w != 0 && cfg.image.input_c != 0 &&
        cfg.image.output_h != 0 && cfg.image.output_w != 0 && cfg.image.kernel_h != 0 && cfg.image.kernel_w != 0 &&
        cfg.image.stride_h != 0 && cfg.image.stride_w != 0 && cfg.image.dilation_h != 0 && cfg.image.dilation_w != 0 &&
        !cfg.image.input_s16 && (cfg.vector_s16 ? ((depthwise || cfg.op == AVGPOOL_S8 || cfg.op == MAXPOOL_S8) &&
        activation_range_s16_ok && !cfg.input_base[0] && !cfg.output_base[0]) : activation_range_ok);
      if (depthwise) begin
        static_fields_ok = static_fields_ok && (cfg.vector_s16 ?
          (cfg.image.input_offset == 0 && cfg.output_offset == 0) :
          (input_offset16_valid(cfg.image.input_offset) &&
           output_offset_ok)) &&
          cfg.multiplier_base[1:0] == 0 && cfg.shift_base[1:0] == 0;
        if (cfg.vector_s16) static_fields_ok = static_fields_ok && TILE == 16 && PE_COUNT == 8;
        if (cfg.bias_base != 0) static_fields_ok = static_fields_ok &&
            (cfg.vector_s16 ? cfg.bias_base[2:0] == 0 : cfg.bias_base[1:0] == 0);
      end else begin
        static_fields_ok = static_fields_ok && cfg.image.input_offset == 0 && cfg.output_offset == 0 &&
          cfg.image.dilation_h == 1 && cfg.image.dilation_w == 1 &&
          cfg.image.pad_top < cfg.image.kernel_h && cfg.image.pad_left < cfg.image.kernel_w;
        if (cfg.vector_s16) static_fields_ok = static_fields_ok && TILE == 16 && PE_COUNT == 8 &&
            !(cfg.image.output_h == 1 && cfg.image.output_w == 1 &&
              cfg.image.kernel_h == cfg.image.input_h && cfg.image.kernel_w == cfg.image.input_w &&
              cfg.image.pad_top == 0 && cfg.image.pad_left == 0);
      end
    end else begin
      static_fields_ok = static_fields_ok && cfg.length != 0 && (add_s8 || softmax_s8 || cfg.output_base[1:0] == 0);
      if (cfg.vector_s16) static_fields_ok = static_fields_ok && cfg.input_base[0] == 0;
      if (binary_vector && cfg.vector_s16) static_fields_ok = static_fields_ok && cfg.rhs_base[0] == 0;
      if (softmax_s8) static_fields_ok = static_fields_ok && !cfg.vector_s16 && soft_depth != 16'd0 && soft_depth <= 16'(TILE) && cfg.rhs_base[1:0] == 0;
      if (add_s8) static_fields_ok = static_fields_ok &&
        cfg.add.input1_multiplier >= 0 && cfg.add.input2_multiplier >= 0 && cfg.add.output_multiplier >= 0 &&
        shift_valid(cfg.add.input1_shift, 1'b0) &&
        shift_valid(cfg.add.input2_shift, 1'b0) &&
        left_shift_valid(cfg.add.left_shift) &&
        shift_valid(cfg.add.output_shift, 1'b1) &&
        (cfg.vector_s16 ?
          (!cfg.output_base[0] && cfg.add.input1_offset == 32'sd0 && cfg.add.input2_offset == 32'sd0 &&
           cfg.output_offset == 32'sd0 && activation_range_s16_ok) :
          (input_offset_valid(cfg.add.input1_offset) && input_offset_valid(cfg.add.input2_offset) &&
           output_offset_ok && activation_range_ok));
    end
  end

  always_ff @(posedge clk) begin
    static_fields_ok_q <= static_fields_ok;
  end

  wire range_fail = range_enable_q && (!range_size_ok || range_end_q[32] ||
      (range_index != 3'd0 && !(range_before_output_q || output_before_range_q) && !safe_overlap_ok));

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state       <= IDLE;
      error_int   <= 1'b0;
      phase       <= 4'd0;
      range_index <= 3'd0;
    end else case (state)
      IDLE: if (start) begin
        error_int   <= 1'b0;
        range_index <= 3'd0;
        if (spatial) begin
          phase <= 4'd0;
          state <= MUL_LOAD;
        end else if (softmax_s8) begin
          phase <= 4'd10;
          state <= MUL_LOAD;
        end else begin
          phase <= 4'd10;
          state <= RANGE_PREP;
        end
      end
      MUL_LOAD: begin
        if (!static_fields_ok_q && (phase == 4'd0 || phase == 4'd10)) begin
          error_int <= 1'b1;
          state     <= COMPLETE;
        end else begin
          state <= MUL_RUN;
        end
      end
      MUL_RUN: begin
        if (mul_b == 16'd0) state <= CAPTURE;
      end
      CAPTURE: begin
        case (phase)
          4'd1: begin range_index <= 3'd0; state <= RANGE_PREP; end
          4'd5: begin range_index <= 3'd1; state <= RANGE_PREP; end
          4'd6: begin
            if ((|mul_acc[31:9]) || (depthwise ? (mul_acc[8:0] > 9'(MAX_TAPS)) : (mul_acc[8:0] > 9'(POOL_MAX_TAPS)))) begin
              error_int <= 1'b1;
              state     <= COMPLETE;
            end else begin
              phase <= 4'd7;
              state <= MUL_LOAD;
            end
          end
          4'd7: begin
            if (mul_ovf) begin
              error_int <= 1'b1;
              state     <= COMPLETE;
            end else begin
              range_index <= 3'd2;
              state       <= RANGE_PREP;
            end
          end
          4'd8: begin
            if (!depthwise && !coord_in_range) begin
              error_int <= 1'b1;
              state     <= COMPLETE;
            end else begin
              phase <= 4'd9;
              state <= MUL_LOAD;
            end
          end
          4'd9: begin
            if (!depthwise && !coord_in_range) begin
              error_int <= 1'b1;
              state     <= COMPLETE;
            end else if (depthwise) begin
              range_index <= 3'd3;
              state       <= RANGE_PREP;
            end else begin
              state <= COMPLETE;
            end
          end
          4'd10: begin range_index <= 3'd0; state <= RANGE_PREP; end
          default: begin
            phase <= phase + 4'd1;
            state <= MUL_LOAD;
          end
        endcase
      end
      RANGE_PREP: begin
        if (!spatial && range_index == 3'd0 && !static_fields_ok_q) begin
          error_int <= 1'b1;
          state     <= COMPLETE;
        end else begin
          state <= RANGE_ADD;
        end
      end
      RANGE_ADD:   state <= RANGE_DELTA;
      RANGE_DELTA: state <= RANGE_CMP1;
      RANGE_CMP1:  state <= RANGE_CMP2;
      RANGE_CMP2:  state <= RANGE_CMP3;
      RANGE_CMP3: begin
        if (range_fail) begin
          error_int <= 1'b1;
          state     <= COMPLETE;
        end else if (!spatial) begin
          if (range_index == 3'd2) state <= COMPLETE;
          else begin
            range_index <= range_index + 3'd1;
            state       <= RANGE_PREP;
          end
        end else if (range_index == 3'd0) begin
          phase <= 4'd2;
          state <= MUL_LOAD;
        end else if (range_index == 3'd1) begin
          phase <= 4'd6;
          state <= MUL_LOAD;
        end else if (range_index == 3'd2) begin
          phase <= 4'd8;
          state <= MUL_LOAD;
        end else if (range_index == 3'd5) begin
          state <= COMPLETE;
        end else begin
          range_index <= range_index + 3'd1;
          state       <= RANGE_PREP;
        end
      end
      COMPLETE: state <= IDLE;
      default: begin
        error_int <= 1'b1;
        state     <= COMPLETE;
      end
    endcase
  end

  // mul_a 高 16 位仅在 phase 1/3/5/7 从 mul_acc 加载，其余全为 0（2:1 MUX）。
  wire mul_load_from_acc = (phase == 4'd1) || (phase == 4'd3) || (phase == 4'd5) || (phase == 4'd7);
  logic [15:0] mul_a_lo_src, mul_b_src;
  always_comb begin
    mul_a_lo_src = mul_acc[15:0];
    mul_b_src    = cfg.image.input_c;
    case (phase)
      4'd0:  begin mul_a_lo_src = cfg.image.output_h;  mul_b_src = cfg.image.output_w; end
      4'd2:  begin mul_a_lo_src = cfg.image.pad_top;   mul_b_src = cfg.image.input_w;  end
      4'd4:  begin mul_a_lo_src = cfg.image.input_h;   mul_b_src = cfg.image.input_w;  end
      4'd6:  begin mul_a_lo_src = cfg.image.kernel_h;  mul_b_src = cfg.image.kernel_w; end
      4'd8:  begin mul_a_lo_src = coord_out_m1;        mul_b_src = cfg.image.stride_h; end
      4'd9:  begin mul_a_lo_src = coord_out_m1;        mul_b_src = cfg.image.stride_w; end
      4'd10: begin mul_a_lo_src = soft_rows;           mul_b_src = {{(16-SOFT_DEPTH_W){1'b0}}, soft_depth[SOFT_DEPTH_W-1:0]}; end
      default: ; // phase 1, 3, 5, 7: mul_acc * input_c
    endcase
  end

  // 数据寄存器（无异步复位）。
  always_ff @(posedge clk) begin
    case (state)
      IDLE: if (start && !spatial) begin
        kernel_count_int   <= 32'd0;
        position_count_int <= 32'd0;
      end
      MUL_LOAD: begin
        mul_acc      <= (phase == 4'd2) ? {16'd0, cfg.image.pad_left} : 32'd0;
        mul_ovf      <= 1'b0;
        mul_a_hi_ovf <= 1'b0;
        mul_a        <= {mul_load_from_acc ? mul_acc[31:16] : 16'd0, mul_a_lo_src};
        mul_b        <= mul_b_src;
      end
      MUL_RUN: begin
        if (mul_b != 16'd0) begin
          if (mul_b[0]) begin
            mul_acc <= ralu_res[31:0];
            mul_ovf <= mul_ovf || ralu_res[32] || mul_a_hi_ovf;
          end
          mul_b        <= {1'b0, mul_b[15:1]};
          mul_a_hi_ovf <= mul_a_hi_ovf || mul_a[31];
          mul_a        <= {mul_a[30:0], 1'b0};
        end
      end
      CAPTURE: begin
        case (phase)
          4'd0: position_count_int <= mul_acc;
          4'd3: begin
            if (spatial_stride_zero_margin) begin
              safe_margin_bytes_q <= 32'd0;
              safe_margin_ovf_q   <= 1'b0;
            end else begin
              safe_margin_bytes_q <= product_scaled_val;
              safe_margin_ovf_q   <= product_scaled_ovf;
            end
          end
          4'd6: kernel_count_int <= mul_acc;
          default: ;
        endcase
      end
      RANGE_PREP: begin
        range_base_q   <= selected_base;
        mul_a          <= selected_bytes;
        range_enable_q <= selected_enable;
        range_size_ok  <= (selected_bytes != 32'd0) && !selected_bytes_overflow;
      end
      RANGE_ADD: begin
        range_end_q    <= ralu_res[32:0];
      end
      RANGE_DELTA: begin
        if (spatial) mul_acc <= ralu_res[31:0];
        output_le_range_q    <= ralu_ge;
        exact_inplace_q      <= ralu_ge && (ralu_res[31:0] == 32'd0);
      end
      RANGE_CMP1: range_before_output_q <= ralu_ge;
      RANGE_CMP2: output_before_range_q <= ralu_ge;
      RANGE_CMP3: begin
        if (range_index == 3'd0) output_end_q <= range_end_q;
      end
      default: ;
    endcase
  end

  // 四个读取槽位复用检查阶段的完整末地址，未启用槽位保持零值。
  wire read_end_clr = !rst_n || (state == IDLE && start) || (state == COMPLETE && error_int);
  always_ff @(posedge clk) begin
    if (read_end_clr) begin
      for (int slot = 0; slot < 4; slot++) o_read_end_int[slot] <= '0;
    end else if (state == RANGE_CMP3) begin
      case (range_index)
        3'd1: if (i_input_range || !spatial) o_read_end_int[0] <= range_end_q;
        3'd2: begin
          if (!i_input_range && depthwise) o_read_end_int[0] <= range_end_q;
          else if (!i_input_range && !spatial && (binary_vector || softmax_s8))
            o_read_end_int[1] <= range_end_q;
        end
        3'd3: if (!i_input_range && depthwise && cfg.bias_base != 0)
            o_read_end_int[1] <= range_end_q;
        3'd4: if (!i_input_range && depthwise) o_read_end_int[2] <= range_end_q;
        3'd5: if (!i_input_range && depthwise) o_read_end_int[3] <= range_end_q;
        default: ;
      endcase
    end
  end

  assign error          = error_int;
  assign kernel_count   = kernel_count_int;
  assign o_read_end     = o_read_end_int;
  assign position_count = position_count_int;
endmodule
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/control/vector_engine_error_select.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 将当前任务错误、任务开始清零和高优先级错误归并为下一拍错误编码。
// 保留末级选择边界，使任务开始信号只经过本级组合选择即可进入错误寄存器。
module vector_engine_error_select (
  input wire [1:0] i_local, // 当前状态对应的错误保持或更新结果。
  input wire i_idle, // 当前控制器处于任务接收状态。
  input wire i_start, // 本周期接收新的向量计算任务。
  input wire i_override, // 存储、窗口或写回报告需要优先记录的错误。
  output wire [1:0] o_next // 下一时钟边沿保存的错误状态编码。
);

  logic [1:0] o_next_int;
  always_comb begin
    o_next_int = i_local;
    if (i_idle && i_start) o_next_int = 2'b00;
    if (i_override) o_next_int = 2'b10;
  end

  assign o_next = o_next_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/control/vector_tap_update_select.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 并行形成参数初始化、卷积核推进和输出行推进的寄存器更新选择。
// 深度卷积的较晚接收事件只参与最终归并，权重位置与输入纵坐标独立保持。
module vector_tap_update_select (
  input wire vector_engine_control_pkg::state_t i_state, // 当前向量执行状态
  input wire i_config_done, // 配置检查已经完成
  input wire i_config_error, // 配置检查发现错误
  input wire i_dw_advance, // 深度卷积推进卷积核位置
  input wire i_tap_last_modulo, // 当前深度卷积位置为最后一个核位置
  input wire i_dw_snapshot, // 当前深度卷积输出快照已接收
  input wire i_dw_fold_fire, // 深度卷积末核位折叠完成并推进至下一输出位置
  input wire i_position_more, // 当前通道组仍有后续输出位置
  input wire i_output_column_last, // 当前输出位置位于本行末列
  input wire i_compute_group_last, // 当前执行组为最后一组
  input wire i_global_pool, // 当前任务采用全局池化
  input wire i_spatial, // 当前任务采用空间窗口
  input wire i_tap_last_wide, // 当前普通空间计算位于最后一个核位置
  output wire [2:0] o_weight_select, // 配置初值、核初值、下一核位置的独热选择
  output wire [2:0] o_y_select // 原始纵坐标、下一行纵坐标、下一核纵坐标的独热选择
);

  logic [2:0] o_weight_select_int;
  logic [2:0] o_y_select_int;
  logic dw_advance_allowed, other_advance;
  logic advance;
  logic initialize, output_position;
  logic [2:0] weight_select, y_select;

  //! 1. 并行事件准备
  //! ----------------

  assign dw_advance_allowed = i_state == vector_engine_control_pkg::DW_EXECUTE &&
      !i_tap_last_modulo;
  assign other_advance =
      (i_state == vector_engine_control_pkg::EXECUTE_COMMIT &&
       i_compute_group_last && !i_global_pool && i_spatial && !i_tap_last_wide) ||
      (i_state == vector_engine_control_pkg::TAP_NEXT && !i_tap_last_wide);
  assign advance = other_advance || (dw_advance_allowed && i_dw_advance);
  assign initialize = i_state == vector_engine_control_pkg::OUTPUT_INIT ||
      (i_state == vector_engine_control_pkg::DW_FINISH && i_dw_snapshot) ||
      i_dw_fold_fire;
  assign output_position = ((i_state == vector_engine_control_pkg::DW_FINISH &&
      i_dw_snapshot) || i_dw_fold_fire) && i_position_more;
  assign weight_select[0] = i_state == vector_engine_control_pkg::CHECK_WAIT &&
      i_config_done && !i_config_error;
  assign weight_select[1] = initialize;
  assign weight_select[2] = advance;
  assign y_select[0] = i_state == vector_engine_control_pkg::OUTPUT_INIT ||
      (output_position && !i_output_column_last);
  assign y_select[1] = output_position && i_output_column_last;
  assign y_select[2] = advance;

  //! 2. 输出与四态控制
  //! ------------------

  always_comb begin
    o_weight_select_int = weight_select;
    o_y_select_int = y_select;
  end

  assign o_weight_select = o_weight_select_int;
  assign o_y_select = o_y_select_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/control/vector_engine_control.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 保存任务状态、循环位置和计算阶段，处理完成、错误与排空。
module vector_engine_control #(
  parameter int p_tile = 16,
  parameter int p_bus_width = 32,
  parameter int p_dma_size = 4*p_tile,
  parameter int p_pe_count = (p_tile < 16) ? p_tile : 16,
  parameter int p_add_lanes = p_pe_count,
  parameter int p_window_lanes = (p_pe_count >= 16) ? 16 : (p_bus_width / 8),
  parameter bit p_shared_storage_enable = 1'b0,
  parameter int p_shared_storage_addr_width = 12,
  parameter int p_max_taps = 49,
  parameter int p_pool_max_taps = 256,
  localparam int p_bus_bytes=p_bus_width/8,
  localparam int p_bus_shift=$clog2(p_bus_bytes),
  localparam int p_active_count_w = $clog2(p_tile + 1),
  localparam int p_tap_limit = p_max_taps > p_pool_max_taps ? p_max_taps : p_pool_max_taps,
  localparam int p_tap_count_w = $clog2(p_tap_limit + 1),
  localparam int p_tile_index_w = $clog2(p_tile + p_pe_count + 1),
  localparam int p_input_index_w = $clog2(p_dma_size),
  localparam int p_pool_group_count=(p_tile+p_pe_count-1)/p_pe_count
) (
  input wire clk, // 模块工作时钟。
  input wire rst_n, // 低有效复位输入。
  input wire i_start, // 提交一个新的向量计算任务。
  input wire vector_engine_pkg::vector_engine_cfg_t i_cfg, // 当前待接收的向量任务配置。
  input wire i_s16_pool_active, i_s16_pool_allow, i_s16_pool_fault, i_s16_pool_done, i_s16_pool_backend_busy,
  output wire o_ready, // 向量控制器能够接收新任务。
  output wire o_done_valid, // 当前向量任务的完成响应有效。
  input wire i_done_ready, // 调用方接收当前任务的完成响应。
  output wire [1:0] o_error, // 当前向量任务的错误状态编码。
  output wire o_dma_cfg_valid, // 向共享 DMA 提交读取范围及卷积配置。
  input wire i_dma_cfg_ready, // 共享 DMA 能够接收当前读取配置。
  input wire i_win_rsp_last, // 当前返回数据结束本次窗口请求。
  input wire i_win_busy, // 卷积窗口前端仍有正在处理的请求。
  input wire i_storage_error, // 共享操作数存储报告错误。
  output wire o_rd_req, // 向共享 DMA 仲裁器申请读取资源。
  input wire i_rd_granted, // 共享 DMA 仲裁器授予读取资源。
  input wire i_rd_done, // 共享 DMA 的当前读取任务完成。
  input wire i_rd_error, // 共享 DMA 的当前读取任务发生错误。
  input wire [p_bus_width-1:0] i_rd_raw_data, // DMA 返回的原始总线数据。
  input wire i_rd_raw_valid, // DMA 原始总线返回数据有效。
  input wire i_wr_done, // 共享 DMA 当前写入任务完成。
  input wire i_wr_error, // 共享 DMA 当前写入任务发生错误。
  output wire o_read_done_q, // 已保存的 DMA 读取完成状态。
  output wire o_read_error_q, // 已保存的 DMA 读取错误状态。
  output wire o_write_response_done_q, // 已保存的 DMA 写入完成响应。
  output wire o_write_response_error_q, // 已保存的 DMA 写入错误响应。
  output wire vector_engine_control_pkg::state_t o_state, // 向量控制器当前的状态编码。
  output wire o_state_failed, // 控制器正在处理任务错误。
  output wire o_state_compute_commit, // 控制器正在提交本轮计算结果。
  output wire o_state_pool_store, // 控制器正在保存池化结果。
  output wire o_state_dw_execute, // 控制器正在发射深度卷积计算。
  output wire o_state_weight_read_phase, // 当前阶段允许准备权重读取。
  output wire o_state_weight_zero_address, // 当前阶段使用卷积核首位置读取权重。
  output wire o_state_output_init, // 控制器正在初始化当前输出分块。
  output wire o_state_vector_init, // 控制器正在初始化当前向量分块。
  output wire o_state_dw_finish, // 控制器正在完成当前深度卷积输出位置。
  output wire o_dw_fold_fire, // 深度卷积末核位折叠推进脉冲。
  output wire o_window_fetch_phase, // 当前状态允许继续预取输入窗口。
  output wire o_state_soft_lut_read, // 控制器正在读取 Softmax 指数近似表。
  output wire o_state_pool_read, // 控制器正在读取池化输入数据。
  output wire vector_engine_control_pkg::load_t o_load_kind, // 当前 DMA 读取的数据类型。
  output wire [5:0] o_load_read_select, // 各类读取来源的独立选择标志。
  output wire vector_engine_pkg::vector_engine_cfg_t o_c, // 当前已保存的向量任务配置。
  output wire o_spatial, // 当前任务为深度卷积或空间池化运算。
  output wire o_depthwise, // 当前任务执行八位深度卷积。
  output wire o_binary_vector, // 当前任务需要两路向量输入。
  output wire o_add_s8, // 当前任务执行量化八位向量加法。
  output wire o_softmax_s8, // 当前任务执行八位 Softmax。
  output wire o_byte_output, // 当前任务按八位元素写回结果。
  output wire o_avg_pool, // 当前任务执行平均池化。
  output wire o_max_pool, // 当前任务执行最大值池化。
  output wire o_min_pool, // 当前任务执行最小值池化。
  output wire o_vector_max, // 当前向量任务执行最大值归约。
  output wire o_vector_min, // 当前向量任务执行最小值归约。
  output wire o_vector_hadamard, // 当前向量任务执行逐元素乘法。
  input wire [31:0] i_channels, // 当前空间任务的通道总数。
  output wire [31:0] o_position, // 当前处理的线性输出空间位置。
  output wire o_position_is_last, // 当前输出空间位置是任务的最后一项。
  output wire [15:0] o_channel_base, // 当前通道分块的首通道编号。
  output wire [p_active_count_w-1:0] o_active, // 当前分块实际使用的通道或元素数量。
  output wire [p_tile-1:0] o_active_lane_mask, // 当前分块各计算通道的有效掩码。
  output wire [p_tap_count_w-1:0] o_taps, // 当前卷积核或池化窗口的总位置数。
  output wire [15:0] o_ox, // 当前计算输出位置的横坐标。
  output wire [15:0] o_oy, // 当前计算输出位置的纵坐标。
  input wire [15:0] i_fetch_ox_next, // 窗口预取扫描的下一输出横坐标。
  input wire [15:0] i_ox_next, // 当前计算扫描的下一输出横坐标。
  input wire [15:0] i_oy_next, // 当前计算扫描的下一输出纵坐标。
  output wire [p_tap_count_w-1:0] o_kx, // 当前卷积核位置的横坐标。
  output wire [p_tap_count_w-1:0] o_kernel_last_column, // 当前卷积核的最后一个列坐标。
  output wire [p_tap_count_w-1:0] o_tap, // 当前计算使用的卷积核线性位置。
  output wire [p_tap_count_w-1:0] o_load_tap, // 当前 DMA 权重数据对应的卷积核位置。
  output wire [p_tap_count_w-1:0] o_valid_taps, // 当前输出位置已累计的有效窗口位置数。
  output wire [31:0] o_vector_offset, // 当前向量分块相对输入起点的元素偏移。
  input wire [31:0] i_channel_remaining, // 当前通道起点之后尚需处理的通道数。
  input wire [15:0] i_channel_next, // 完成当前分块后的下一首通道编号。
  input wire i_channel_has_more, // 当前分块之后仍有空间通道需要处理。
  input wire [p_active_count_w-1:0] i_vector_next_active, // 下一向量分块需要处理的有效元素数。
  input wire i_vector_has_more, // 当前分块之后仍有向量元素需要处理。
  output wire [p_tile_index_w-1:0] o_compute_index, // 当前并行计算组的首元素索引。
  output wire [p_tile_index_w-1:0] o_quant_index, // 当前串行量化元素的索引。
  output wire [p_tile_index_w-1:0] o_reduce_index, // 当前串行归约元素的索引。
  output wire [p_pool_group_count-1:0] o_compute_pool_group, // 当前池化并行计算组的选择标志。
  input wire i_compute_group_last_q, // 已保存的当前并行计算组为末组的条件。
  input wire i_pool_pixel_has_more_q, // 已保存的池化批次还有后续像素的条件。
  output wire [31:0] o_fetch_tap_offset, // 预取卷积核位置相对窗口起点的通道偏移。
  output wire [31:0] o_position_offset, // 当前输出空间位置的线性字节偏移。
  output wire [31:0] o_pool_byte_offset, // 当前池化批次相对输入基址的字节偏移。
  input wire [31:0] i_fetch_position_next, // 窗口预取扫描的下一线性输出位置。
  input wire [31:0] i_fetch_tap_offset_next, // 下一预取卷积核位置的通道偏移。
  input wire [31:0] i_position_offset_next, // 下一输出空间位置的线性字节偏移。
  input wire [31:0] i_pool_byte_offset_next, // 下一池化输入批次的字节偏移。
  input wire [31:0] i_vector_offset_next, // 下一向量分块相对输入起点的元素偏移。
  input wire i_weight_row_last_fire, // 本拍权重返回数据结束一个卷积核位置。
  input wire i_parameter_row_last_fire, // 本拍参数返回数据结束当前参数数组行。
  input wire i_parameter_three_rows, // 偏置、乘数和移位数组能够用三行连续描述符读取。
  input wire i_parameter_two_rows, // 乘数和移位数组能够用两行连续描述符读取。
  input wire [p_tap_count_w-1:0] i_weight_tap_nxt, // 当前卷积核位置加一后的索引。
  input wire [p_tap_count_w-1:0] i_weight_tap_after_next, // 当前卷积核位置加二后的索引。
  output wire [p_tap_count_w-1:0] o_weight_prefetch_q, // 已保存的下一权重预取位置。
  input wire i_tap_last_wide, // 扩展位宽比较确认当前卷积核位置为末项。
  output wire o_tap_last_modulo, // 随卷积核位置保存的末项标志。
  input wire i_tap_last_config, // 按新配置的核元素数计算的末项条件。
  input wire i_tap_last_zero, // 卷积核位置归零后即为末项的条件。
  input wire i_tap_last_increment, // 卷积核位置递增一次后成为末项的条件。
  output wire [2:0] o_pe_op, // 当前计算单元使用的乘加或极值操作码。
  output wire [4:0] o_add_vec_step, // 并行 ADD_S8/ADD_S16 当前流水步数。
  output wire signed [31:0] o_reduce_acc, // 已保存的当前串行归约累计值。
  input wire signed [31:0] i_reduce_next, // 归约计算单元生成的下一累计值。
  output wire signed [17:0] o_input_y, // 当前计算对应的有符号输入纵坐标。
  output wire signed [17:0] o_input_x, // 当前计算对应的有符号输入横坐标。
  output wire signed [17:0] o_input_origin_x, // 当前输出窗口起点的有符号输入横坐标。
  output wire signed [17:0] o_input_origin_y, // 当前输出窗口起点的有符号输入纵坐标。
  input wire i_param_bad, // 运行地址或参数检查发现错误。
  input wire i_dw_in_bounds, // 当前深度卷积采样坐标处于输入图像范围。
  input wire [15:0] i_output_last_column, // 输出图像的最后一个列坐标。
  input wire i_global_pool, // 当前池化窗口覆盖整个输入图像。
  input wire [63:0] i_kernel_count, // 配置检查得到的卷积核或池化窗口位置总数。
  input wire [63:0] i_position_count, // 配置检查得到的输出空间位置总数。
  input wire i_config_check_ready, // 配置检查器能够接收新任务。
  input wire i_config_check_done, // 当前向量配置检查完成。
  input wire i_config_check_error, // 当前向量配置检查失败。
  input wire i_dw_issue_fire, // 本周期接受一组深度卷积乘加输入。
  input wire i_dw_group_last, // 当前深度卷积输入为本次通道分块的末组。
  input wire i_dw_tap_advance, // 深度卷积计算推进到下一卷积核位置。
  input wire i_dw_snapshot_fire, // 保存一个输出位置的完整深度卷积累加结果。
  input wire i_dw_group_pending, // 仍有深度卷积通道组等待完成。
  input wire i_dw_work_pending, // 深度卷积计算或量化仍有待完成工作。
  output wire [31:0] o_write_origin, // 当前结果分块的写回起始字节地址。
  output wire [31:0] o_write_total, // 当前结果分块需要写回的字节数。
  input wire i_writeback_ready, // 结果写回队列能够接收当前请求。
  input wire i_writeback_done, // 当前结果序列的写回完成。
  input wire i_writeback_error, // 当前结果序列的写回发生错误。
  input wire i_writeback_busy, // 结果写回仍有待处理数据或事务。
  output wire o_avg_negative, // 当前平均池化的累加结果为负。
  input wire i_avg_power_two, // 当前平均池化的除数为二的整数次幂。
  input wire i_avg_done, // 当前平均池化除法完成。
  output wire o_input_range_mode, // DMA 当前配置采用输入张量读取区间。
  output wire [1:0] o_read_bank, // 当前计算读取的输入缓存槽号。
  output wire [1:0] o_wf_bank, // 窗口预取分配的输入缓存槽号。
  input wire [1:0] i_input_bank_mask, // 输入缓存槽号循环推进时使用的低位掩码。
  input wire [3:0] i_input_ready, // 四个输入缓存槽的数据就绪标志。
  input wire [3:0] i_input_reserved, // 四个输入缓存槽的请求预留标志。
  input wire i_input_drain_ready, // 输入读取、共享存储及结果写回均已排空。
  output wire [4:0] o_window_received, // 当前窗口已接收的有效元素数。
  input wire [4:0] i_window_count_o_sum, // 计入本拍有效通道后的窗口接收元素总数。
  input wire i_window_response_fire, // 本周期接收卷积窗口返回数据。
  input wire i_window_request_fire, // 本周期提交卷积窗口请求。
  input wire i_window_fetch_advance, // 预取窗口已提交或越过无效坐标，可以推进扫描。
  input wire i_window_response_fault, // 窗口返回的错误标志或元素数量检查失败。
  output wire [31:0] o_fetch_position, // 窗口预取当前的线性输出位置。
  output wire o_fetch_position_valid, // 当前预取位置尚未到达输出空间末尾。
  output wire [15:0] o_fetch_ox, // 窗口预取当前的输出横坐标。
  output wire signed [17:0] o_fetch_x, // 窗口预取当前的有符号输入横坐标。
  output wire signed [17:0] o_fetch_y, // 窗口预取当前的有符号输入纵坐标。
  output wire signed [17:0] o_fetch_origin_x, // 预取输出窗口起点的有符号输入横坐标。
  output wire signed [17:0] o_fetch_origin_y, // 预取输出窗口起点的有符号输入纵坐标。
  input wire [17:0] i_coordinate_step_o_value [8], // 八个并行坐标步进候选的计算结果。
  input wire i_next_window_valid_q, // 已保存的下一采样窗口坐标有效条件。
  input wire signed [17:0] i_next_window_x, // 下一采样窗口的有符号输入横坐标。
  input wire signed [17:0] i_next_window_y, // 下一采样窗口的有符号输入纵坐标。
  input wire i_kernel_column_end, // 当前卷积核横坐标已到达末列。
  input wire [15:0] i_padding_x_negative, // 横向填充尺寸取负后保留的低十六位。
  input wire [15:0] i_padding_y_negative, // 纵向填充尺寸取负后保留的低十六位。
  input wire i_soft_ready, // Softmax 计算器能够接收新任务。
  input wire i_soft_done, // Softmax 计算器完成当前任务。
  input wire [1:0] i_soft_error, // Softmax 计算器返回的错误状态。
  input wire i_soft_lut_req_valid, // Softmax 计算器的指数查表请求有效。
  input wire [7:0] i_soft_lut_index, // Softmax 指数近似表的当前读取索引。
  output wire [7:0] o_soft_lut_index_q, // 已保存的 Softmax 指数表读取索引。
  output wire [31:0] o_soft_lut_data, // DMA 返回并保存的 Softmax 指数表数据。
  output wire [p_tap_count_w-1:0] o_pool_taps_remaining, // 尚需读取的池化窗口位置数量。
  output wire [p_input_index_w:0] o_pool_pixels, // 当前池化输入批次覆盖的像素数量。
  output wire [p_input_index_w:0] o_pool_received, // 当前池化输入批次已接收的有效元素数。
  output wire [p_input_index_w:0] o_pool_pixel, // 当前正在归约的池化批次内像素索引。
  output wire [p_input_index_w:0] o_pool_elements, // 当前池化输入批次需要接收的元素总数。
  input wire [p_input_index_w:0] i_pool_next_elements, // 下一池化输入批次需要接收的元素总数。
  input wire [p_input_index_w:0] i_pool_next_pixels, // 下一池化输入批次覆盖的像素数量。
  output wire [p_input_index_w:0] o_pool_input_index, // 当前池化计算在输入缓存中的首元素索引。
  output wire [p_input_index_w:0] o_pool_row_remaining, // 当前池化读取行尚需返回的字节数。
  input wire i_pool_response_fire, // 本周期接收一拍池化输入数据。
  input wire [p_bus_shift:0] i_pool_beat_count, // 当前池化返回拍包含的有效元素数。
  input wire i_pool_read_complete_saved, // DMA 完成时保存的池化输入数量完整条件。
  input wire [31:0] i_position_next, // 当前线性输出位置加一后的结果。
  input wire [31:0] i_write_origin_next, // 下一写回阶段需要采用的输出字节地址。
  input wire signed [31:0] i_serial_acc_read_data, // 当前串行归约或量化读取的累加结果。
  input wire [1:0] i_zo_vpu_mode,
  output wire o_zo_ema,
  output wire o_zo_upd,
  output wire [1:0] o_fetch_step_sel
);


  logic o_position_is_last_int;
  logic start;
  vector_engine_pkg::vector_engine_cfg_t cfg;
  logic ready;
  logic done_valid;
  logic done_ready;
  logic [1:0] error;
  logic dma_cfg_valid;
  logic dma_cfg_ready;
  logic win_rsp_last;
  logic win_busy;
  logic rd_req;
  logic rd_granted;
  logic rd_done;
  logic rd_error;
  logic [p_bus_width-1:0] rd_raw_data;
  logic rd_raw_valid;
  logic wr_done;
  logic wr_error;
  logic read_done_q;
  logic read_error_q;
  logic write_response_done_q;
  logic write_response_error_q;
  vector_engine_control_pkg::state_t state;
  logic state_failed;
  logic state_compute_commit;
  logic state_pool_store;
  logic state_dw_execute;
  logic state_weight_read_phase;
  logic state_weight_zero_address;
  logic state_output_init;
  logic state_vector_init;
  logic state_dw_finish;
  logic window_fetch_phase;
  logic state_soft_lut_read;
  logic state_pool_read;
  vector_engine_control_pkg::load_t load_kind;
  logic [5:0] load_read_select;
  vector_engine_pkg::vector_engine_cfg_t c;
  logic spatial;
  logic depthwise;
  logic binary_vector;
  logic add_s8;
  logic softmax_s8;
  logic byte_output;
  logic avg_pool;
  logic max_pool;
  logic min_pool;
  logic vector_max;
  logic vector_min;
  logic vector_hadamard;
  logic zo_ema;
  logic zo_upd;
  logic [31:0] channels;
  logic [31:0] position;
  logic position_has_more;
  logic [15:0] channel_base;
  logic [p_active_count_w-1:0] active;
  logic [p_tile-1:0] active_lane_mask;
  logic [p_tap_count_w-1:0] taps;
  (* direct_reset = "no" *) logic [15:0] ox;
  logic [15:0] ox_next_val;
  logic [15:0] oy;
  logic [15:0] fetch_ox_next;
  logic [15:0] ox_next;
  logic [15:0] oy_next;
  logic [p_tap_count_w-1:0] kx;
  logic [p_tap_count_w-1:0] kernel_last_column;
  logic [p_tap_count_w-1:0] tap;
  logic [p_tap_count_w-1:0] load_tap;
  logic [p_tap_count_w-1:0] valid_taps;
  logic [31:0] vector_offset;
  logic [15:0] soft_rows_rem;
  logic [31:0] channel_remaining;
  logic [15:0] channel_next;
  logic channel_has_more;
  logic [p_active_count_w-1:0] vector_next_active;
  logic vector_has_more;
  logic [p_tile_index_w-1:0] compute_index;
  logic [p_tile_index_w-1:0] quant_index;
  logic [p_tile_index_w-1:0] reduce_index;
  logic [p_pool_group_count-1:0] compute_pool_group;
  logic compute_group_last_q;
  logic pool_pixel_has_more_q;
  logic [31:0] fetch_tap_offset;
  logic [31:0] position_offset;
  logic [31:0] pool_byte_offset;
  logic [31:0] fetch_position_next;
  logic [31:0] fetch_tap_offset_next;
  logic [31:0] position_offset_next;
  logic [31:0] pool_byte_offset_next;
  logic [31:0] vector_offset_next;
  logic weight_row_last_fire;
  logic parameter_row_last_fire;
  logic parameter_three_rows;
  logic parameter_two_rows;
  logic [p_tap_count_w-1:0] weight_tap_nxt;
  logic [p_tap_count_w-1:0] weight_tap_after_next;
  logic [p_tap_count_w-1:0] weight_prefetch_q;
  logic tap_last_wide;
  logic tap_last_modulo;
  logic tap_last_config;
  logic tap_last_zero;
  logic tap_last_increment;
  logic [2:0] pe_op;
  logic [4:0] add_vec_step_q;
  logic signed [31:0] reduce_acc;
  logic signed [31:0] reduce_next;
  logic signed [17:0] input_y;
  logic signed [17:0] input_x;
  logic signed [17:0] input_origin_x;
  logic signed [17:0] input_origin_y;
  logic param_bad;
  logic dw_in_bounds;
  logic [15:0] output_last_column;
  logic global_pool;
  logic [63:0] kernel_count;
  logic [63:0] position_count;
  logic config_check_ready;
  logic config_check_done;
  logic config_check_error;
  logic dw_issue_fire;
  logic dw_group_last;
  logic dw_tap_advance;
  logic dw_snapshot_fire;
  logic dw_group_pending;
  logic dw_work_pending;
  localparam int p_write_total_w = $clog2(4 * p_tile + 1);
  logic [31:0] write_origin;
  logic [p_write_total_w-1:0] write_total_q;
  logic writeback_ready;
  logic writeback_done;
  logic writeback_error;
  logic writeback_busy;
  logic avg_negative;
  logic avg_power_two;
  logic avg_done;
  logic input_range_mode;
  logic [1:0] read_bank;
  logic [1:0] wf_bank;
  logic [1:0] input_bank_mask;
  logic [3:0] input_ready;
  logic [3:0] input_reserved;
  logic input_drain_ready;
  logic [4:0] window_received;
  logic [4:0] window_count_o_sum;
  logic window_response_fire;
  logic window_request_fire;
  logic window_fetch_advance;
  logic window_response_fault;
  logic [31:0] fetch_position;
  logic [31:0] fetch_position_last;
  logic fetch_position_valid, fetch_first_valid, fetch_next_valid;
  logic [15:0] fetch_ox;
  logic signed [17:0] fetch_x;
  logic signed [17:0] fetch_y;
  logic signed [17:0] fetch_origin_x;
  logic signed [17:0] fetch_origin_y;
  logic [17:0] coordinate_step_o_value [8];
  logic next_window_valid_q;
  logic signed [17:0] next_window_x;
  logic signed [17:0] next_window_y;
  logic kernel_column_end;
  logic [15:0] padding_x_negative;
  logic [15:0] padding_y_negative;
  logic soft_ready;
  logic soft_done;
  logic [1:0] soft_error;
  logic soft_lut_req_valid;
  logic [7:0] soft_lut_index;
  logic [7:0] soft_lut_index_q;
  logic [31:0] soft_lut_data;
  logic [p_tap_count_w-1:0] pool_taps_remaining;
  logic [p_input_index_w:0] pool_pixels;
  logic [p_input_index_w:0] pool_received;
  logic [p_input_index_w:0] pool_pixel;
  logic [p_input_index_w:0] pool_elements;
  logic [p_input_index_w:0] pool_next_elements;
  logic [p_input_index_w:0] pool_next_pixels;
  logic [p_input_index_w:0] pool_input_index;
  logic [p_input_index_w:0] pool_row_remaining;
  logic pool_response_fire;
  logic [p_bus_shift:0] pool_beat_count;
  logic pool_read_complete_saved;
  logic [31:0] position_next;
  logic [31:0] write_origin_next;
  logic signed [31:0] serial_acc_read_data;

  // 端口与内部保存值之间使用显式连续连接。
  assign start = i_start;
  assign cfg = i_cfg;
  assign o_ready = ready;
  assign o_done_valid = done_valid;
  assign done_ready = i_done_ready;
  assign o_error = error;
  assign o_dma_cfg_valid = dma_cfg_valid;
  assign dma_cfg_ready = i_dma_cfg_ready;
  assign win_rsp_last = i_win_rsp_last;
  assign win_busy = i_win_busy;
  assign o_rd_req = rd_req;
  assign rd_granted = i_rd_granted;
  assign rd_done = i_rd_done;
  assign rd_error = i_rd_error;
  assign rd_raw_data = i_rd_raw_data;
  assign rd_raw_valid = i_rd_raw_valid;
  assign wr_done = i_wr_done;
  assign wr_error = i_wr_error;
  assign o_read_done_q = read_done_q;
  assign o_read_error_q = read_error_q;
  assign o_write_response_done_q = write_response_done_q;
  assign o_write_response_error_q = write_response_error_q;
  assign o_state = state;
  assign o_state_failed = state_failed;
  assign o_state_compute_commit = state_compute_commit;
  assign o_state_pool_store = state_pool_store;
  assign o_state_dw_execute = state_dw_execute;
  assign o_state_weight_read_phase = state_weight_read_phase;
  assign o_state_weight_zero_address = state_weight_zero_address;
  assign o_state_output_init = state_output_init;
  assign o_state_vector_init = state_vector_init;
  assign o_state_dw_finish = state_dw_finish;
  assign o_window_fetch_phase = window_fetch_phase;
  assign o_state_soft_lut_read = state_soft_lut_read;
  assign o_state_pool_read = state_pool_read;
  assign o_load_kind = load_kind;
  assign o_load_read_select = load_read_select;
  assign o_c = c;
  assign o_spatial = spatial;
  assign o_depthwise = depthwise;
  assign o_binary_vector = binary_vector;
  assign o_add_s8 = add_s8;
  assign o_softmax_s8 = softmax_s8;
  assign o_byte_output = byte_output;
  assign o_avg_pool = avg_pool;
  assign o_max_pool = max_pool;
  assign o_min_pool = min_pool;
  assign o_vector_max = vector_max;
  assign o_vector_min = vector_min;
  assign o_vector_hadamard = vector_hadamard;
  assign o_zo_ema = zo_ema;
  assign o_zo_upd = zo_upd;
  assign channels = i_channels;
  assign o_position = position;
  assign o_channel_base = channel_base;
  assign o_active = active;
  assign o_active_lane_mask = active_lane_mask;
  assign o_taps = taps;
  assign o_ox = ox;
  assign o_oy = oy;
  assign fetch_ox_next = i_fetch_ox_next;
  assign ox_next = i_ox_next;
  assign ox_next_val = ((state == vector_engine_control_pkg::TILE_INIT) || ox_is_last) ? 16'd0 : ox_next;
  assign oy_next = i_oy_next;
  assign o_kx = kx;
  assign o_kernel_last_column = kernel_last_column;
  assign o_tap = tap;
  assign o_load_tap = load_tap;
  assign o_valid_taps = valid_taps;
  assign o_vector_offset = vector_offset;
  assign channel_remaining = i_channel_remaining;
  assign channel_next = i_channel_next;
  assign channel_has_more = i_channel_has_more;
  assign vector_next_active = i_vector_next_active;
  assign vector_has_more = i_vector_has_more;
  assign o_compute_index = compute_index;
  assign o_quant_index = quant_index;
  assign o_reduce_index = reduce_index;
  assign o_compute_pool_group = compute_pool_group;
  assign compute_group_last_q = i_compute_group_last_q;
  assign pool_pixel_has_more_q = i_pool_pixel_has_more_q;
  assign o_fetch_tap_offset = fetch_tap_offset;
  assign o_position_offset = position_offset;
  assign o_pool_byte_offset = pool_byte_offset;
  assign fetch_position_next = i_fetch_position_next;
  assign fetch_tap_offset_next = i_fetch_tap_offset_next;
  assign position_offset_next = i_position_offset_next;
  assign pool_byte_offset_next = i_pool_byte_offset_next;
  assign vector_offset_next = i_vector_offset_next;
  assign weight_row_last_fire = i_weight_row_last_fire;
  assign parameter_row_last_fire = i_parameter_row_last_fire;
  assign parameter_three_rows = i_parameter_three_rows;
  assign parameter_two_rows = i_parameter_two_rows;
  assign weight_tap_nxt = i_weight_tap_nxt;
  assign weight_tap_after_next = i_weight_tap_after_next;
  assign o_weight_prefetch_q = weight_prefetch_q;
  assign tap_last_wide = i_tap_last_wide;
  assign o_tap_last_modulo = tap_last_modulo;
  assign tap_last_config = i_tap_last_config;
  assign tap_last_zero = i_tap_last_zero;
  assign tap_last_increment = i_tap_last_increment;
  assign o_pe_op = pe_op;
  localparam int p_add_groups = p_tile / p_add_lanes;
  localparam bit p_add_lanes_pow2 = (p_add_lanes > 0) && ((p_add_lanes & (p_add_lanes - 1)) == 0);
  localparam int p_add_lane_shift = (p_add_lanes > 1) ? $clog2(p_add_lanes) : 0;
  logic [4:0] add_vec_done_step_q;
  // 含 vector_engine 到 vec_requant 的 1 拍输出边界寄存器（s0/s1 写回 +1 拍，s2 发射与写回 +2 拍）。
  wire [4:0] add_vec_done_step = add_vec_done_step_q;
  wire [4:0] add_vec_next_step = add_vec_step_q + 5'd1;
  wire [4:0] add_vec_next_elem = p_add_lanes_pow2 ?
      (add_vec_next_step << p_add_lane_shift) :
      (add_vec_next_step * 5'(p_add_lanes));
  wire [p_tile_index_w-1:0] add_vec_next_cidx =
      (add_vec_next_step < 5'(p_add_groups)) &&
      (add_vec_next_elem >= 5'(p_pe_count)) ?
      p_tile_index_w'(p_pe_count) : '0;
  assign o_add_vec_step = add_vec_step_q;
  assign o_reduce_acc = reduce_acc;
  assign reduce_next = i_reduce_next;
  assign o_input_y = input_y;
  assign o_input_x = input_x;
  assign o_input_origin_x = input_origin_x;
  assign o_input_origin_y = input_origin_y;
  assign param_bad = i_param_bad;
  assign dw_in_bounds = i_dw_in_bounds;
  assign output_last_column = i_output_last_column;
  assign global_pool = i_global_pool;
  assign kernel_count = i_kernel_count;
  assign position_count = i_position_count;
  assign config_check_ready = i_config_check_ready;
  assign config_check_done = i_config_check_done;
  assign config_check_error = i_config_check_error;
  assign dw_issue_fire = i_dw_issue_fire;
  assign dw_group_last = i_dw_group_last;
  assign dw_tap_advance = i_dw_tap_advance;
  assign dw_snapshot_fire = i_dw_snapshot_fire;
  assign dw_group_pending = i_dw_group_pending;
  assign dw_work_pending = i_dw_work_pending;
  assign o_write_origin = write_origin;
  assign o_write_total = {{(32-p_write_total_w){1'b0}}, write_total_q};
  assign writeback_ready = i_writeback_ready;
  assign writeback_done = i_writeback_done;
  assign writeback_error = i_writeback_error;
  assign writeback_busy = i_writeback_busy;
  assign o_avg_negative = avg_negative;
  assign avg_power_two = i_avg_power_two;
  assign avg_done = i_avg_done;
  assign o_input_range_mode = input_range_mode;
  assign o_read_bank = read_bank;
  assign o_wf_bank = wf_bank;
  assign input_bank_mask = i_input_bank_mask;
  assign input_ready = i_input_ready;
  assign input_reserved = i_input_reserved;
  assign input_drain_ready = i_input_drain_ready;
  assign o_window_received = window_received;
  assign window_count_o_sum = i_window_count_o_sum;
  assign window_response_fire = i_window_response_fire;
  assign window_request_fire = i_window_request_fire;
  assign window_fetch_advance = i_window_fetch_advance;
  assign window_response_fault = i_window_response_fault;
  assign o_fetch_position = fetch_position;
  assign o_fetch_position_valid = fetch_position_valid;
  assign fetch_first_valid = |position_count[31:0];
  assign fetch_next_valid = fetch_position != fetch_position_last;
  assign o_fetch_ox = fetch_ox;
  assign o_fetch_x = fetch_x;
  assign o_fetch_y = fetch_y;
  assign o_fetch_origin_x = fetch_origin_x;
  assign o_fetch_origin_y = fetch_origin_y;
  assign coordinate_step_o_value = i_coordinate_step_o_value;
  assign next_window_valid_q = i_next_window_valid_q;
  assign next_window_x = i_next_window_x;
  assign next_window_y = i_next_window_y;
  assign kernel_column_end = i_kernel_column_end;
  assign padding_x_negative = i_padding_x_negative;
  assign padding_y_negative = i_padding_y_negative;
  assign soft_ready = i_soft_ready;
  assign soft_done = i_soft_done;
  assign soft_error = i_soft_error;
  assign soft_lut_req_valid = i_soft_lut_req_valid;
  assign soft_lut_index = i_soft_lut_index;
  assign o_soft_lut_index_q = soft_lut_index_q;
  assign o_soft_lut_data = soft_lut_data;
  assign o_pool_taps_remaining = pool_taps_remaining;
  assign o_pool_pixels = pool_pixels;
  assign o_pool_received = pool_received;
  assign o_pool_pixel = pool_pixel;
  assign o_pool_elements = pool_elements;
  assign pool_next_elements = i_pool_next_elements;
  assign pool_next_pixels = i_pool_next_pixels;
  assign o_pool_input_index = pool_input_index;
  assign o_pool_row_remaining = pool_row_remaining;
  assign pool_response_fire = i_pool_response_fire;
  assign pool_beat_count = i_pool_beat_count;
  assign pool_read_complete_saved = i_pool_read_complete_saved;
  assign position_next = i_position_next;
  assign write_origin_next = i_write_origin_next;
  assign serial_acc_read_data = i_serial_acc_read_data;


  logic [p_tap_count_w-1:0] ky;
  logic [1:0] parameter_rows_remaining;
  logic add_multiply_wait;
  logic param_bad_seen;
  logic load_completion_error;
  logic [p_tap_count_w-1:0] fetch_tap;
  logic [p_tap_count_w-1:0] fetch_kx;
  logic [p_tap_count_w-1:0] pool_offset;
  logic [p_input_index_w:0] pool_row_columns;

  // 完成状态在位置更新后至少间隔一个周期到达，原生 32 位比较利用 FPGA 进位链。
  always_ff @(posedge clk) begin
    position_has_more <= position_next < 32'(position_count);
    o_position_is_last_int <= position_next == 32'(position_count);
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      read_done_q <= 1'b0;
      read_error_q <= 1'b0;
      write_response_done_q <= 1'b0;
      write_response_error_q <= 1'b0;
    end else begin
      read_done_q <= rd_done;
      write_response_done_q <= wr_done;
      if (rd_done) read_error_q <= rd_error;
      if (wr_done) write_response_error_q <= wr_error;
    end
  end

  function automatic logic [p_active_count_w+p_tile-1:0] active_count_value(
      input logic [p_active_count_w-1:0] next_active);
    active_count_value[p_active_count_w-1:0]=next_active;
    for (int lane=0;lane<p_tile;lane++) begin
      active_count_value[p_active_count_w+lane]=(32'(lane)<next_active);
    end
  endfunction
  function automatic logic [p_tile_index_w+p_pool_group_count-1:0] compute_index_value(
      input logic [p_tile_index_w-1:0] next_index);
    compute_index_value[p_tile_index_w-1:0]=next_index;
    for (int group=0;group<p_pool_group_count;group++) begin
      compute_index_value[p_tile_index_w+group]=(next_index==p_tile_index_w'(group*p_pe_count));
    end
  endfunction
  // 运算类型和描述符同时保存，数据通路直接使用已寄存的选择信号。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      spatial <= 1'b1;
      depthwise <= 1'b1;
      byte_output <= 1'b1;
      add_s8 <= 1'b0;
      softmax_s8 <= 1'b0;
      binary_vector <= 1'b0;
      avg_pool <= 1'b0;
      max_pool <= 1'b0;
      min_pool <= 1'b0;
      vector_max <= 1'b0;
      vector_min <= 1'b0;
      vector_hadamard <= 1'b0;
      zo_ema <= 1'b0;
      zo_upd <= 1'b0;
      pe_op <= vector_engine_pkg::PE_MADD;
    end else if (state == vector_engine_control_pkg::IDLE && start) begin
      zo_ema <= (i_zo_vpu_mode == 2'b01);
      zo_upd <= (i_zo_vpu_mode == 2'b10);
      spatial <= (i_zo_vpu_mode == 2'b00) && (cfg.op <= vector_engine_pkg::MINPOOL_S8);
      depthwise <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::DW_S8);
      add_s8 <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::ADD_S8);
      softmax_s8 <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::SOFTMAX_S8);
      byte_output <= (i_zo_vpu_mode == 2'b10) || ((i_zo_vpu_mode == 2'b00) && (cfg.op <= vector_engine_pkg::MINPOOL_S8 || (cfg.op == vector_engine_pkg::ADD_S8 && !cfg.vector_s16) || cfg.op == vector_engine_pkg::SOFTMAX_S8));
      binary_vector <= (i_zo_vpu_mode == 2'b10) || ((i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::VEC_DOT || cfg.op == vector_engine_pkg::VEC_HADAMARD || cfg.op == vector_engine_pkg::ADD_S8));
      avg_pool <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::AVGPOOL_S8);
      max_pool <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::MAXPOOL_S8);
      min_pool <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::MINPOOL_S8);
      vector_max <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::VEC_MAX);
      vector_min <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::VEC_MIN);
      vector_hadamard <= (i_zo_vpu_mode == 2'b00) && (cfg.op == vector_engine_pkg::VEC_HADAMARD);
      case (cfg.op)
        vector_engine_pkg::AVGPOOL_S8, vector_engine_pkg::VEC_SUM: pe_op <= vector_engine_pkg::PE_SUM;
        vector_engine_pkg::MAXPOOL_S8, vector_engine_pkg::VEC_MAX: pe_op <= vector_engine_pkg::PE_MAX;
        vector_engine_pkg::MINPOOL_S8, vector_engine_pkg::VEC_MIN: pe_op <= vector_engine_pkg::PE_MIN;
        vector_engine_pkg::VEC_HADAMARD: pe_op <= vector_engine_pkg::PE_MUL;
        default: pe_op <= vector_engine_pkg::PE_MADD;
      endcase
    end
  end
  // 核列上界在配置检查成功的边沿保存，运行状态保护其有效期。
  always_ff @(posedge clk) begin
    if (!rst_n) begin
    end else begin
      case (state)
        vector_engine_control_pkg::CHECK_WAIT: begin
          if (config_check_done) begin
            if (config_check_error) begin
            end else begin
              kernel_last_column <= p_tap_count_w'(c.image.kernel_w) - p_tap_count_w'(1);
            end
          end
        end
        default: begin end
      endcase
    end
  end

  // 错误来源在本地状态译码内归并，任务开始只参与最终清零选择。
  logic [1:0] error_local, error_next;
  logic error_override;
  always_comb begin
    error_local = error;
    case (state)
      vector_engine_control_pkg::CHECK_WAIT: begin
        if (config_check_done && config_check_error) error_local = 2'b01;
      end
      vector_engine_control_pkg::LOAD_VERIFY: begin
        if (load_completion_error || param_bad_seen) error_local = 2'b10;
        else begin
          case (load_kind)
            vector_engine_control_pkg::LD_WEIGHT, vector_engine_control_pkg::LD_BIAS,
            vector_engine_control_pkg::LD_MULT, vector_engine_control_pkg::LD_SHIFT,
            vector_engine_control_pkg::LD_A, vector_engine_control_pkg::LD_B: begin end
            default: error_local = 2'b10;
          endcase
        end
      end
      vector_engine_control_pkg::POOL_LOAD_WAIT: begin
        if (read_done_q && (read_error_q || !pool_read_complete_saved)) error_local = 2'b10;
      end
      vector_engine_control_pkg::QUANT_INIT: begin
        if (!writeback_busy && (avg_pool || i_s16_pool_active) && valid_taps == 0) error_local = 2'b01;
      end
      vector_engine_control_pkg::SOFT_RUN: begin
        if (soft_done && soft_error != 0) error_local = soft_error;
      end
      vector_engine_control_pkg::IDLE, vector_engine_control_pkg::CHECK, vector_engine_control_pkg::CONFIGURE,
      vector_engine_control_pkg::TILE_INIT, vector_engine_control_pkg::LOAD_REQ, vector_engine_control_pkg::LOAD_WAIT,
      vector_engine_control_pkg::OUTPUT_INIT, vector_engine_control_pkg::DW_EXECUTE, vector_engine_control_pkg::DW_FINISH,
      vector_engine_control_pkg::POOL_LOAD_PREP, vector_engine_control_pkg::POOL_LOAD_REQ, vector_engine_control_pkg::POOL_LOAD_DRAIN,
      vector_engine_control_pkg::TAP_CHECK, vector_engine_control_pkg::WINDOW_WAIT, vector_engine_control_pkg::EXECUTE,
      vector_engine_control_pkg::EXECUTE_COMMIT, vector_engine_control_pkg::ADD_MULT, vector_engine_control_pkg::ADD_DRAIN,
      vector_engine_control_pkg::ADD_ROUND, vector_engine_control_pkg::ADD_ROUND_WAIT, vector_engine_control_pkg::ADD_SUM,
      vector_engine_control_pkg::ADD_CLAMP, vector_engine_control_pkg::ADD_STORE, vector_engine_control_pkg::TAP_NEXT,
      vector_engine_control_pkg::AVG_START, vector_engine_control_pkg::AVG_POWER_DELAY, vector_engine_control_pkg::AVG_POWER_CLAMP,
      vector_engine_control_pkg::AVG_POWER_STORE, vector_engine_control_pkg::AVG_WAIT, vector_engine_control_pkg::POOL_STORE,
      vector_engine_control_pkg::WRITE_PREP, vector_engine_control_pkg::OUTPUT_NEXT, vector_engine_control_pkg::DRAIN_TILE,
      vector_engine_control_pkg::DRAIN, vector_engine_control_pkg::SOFT_START, vector_engine_control_pkg::SOFT_LUT_REQ,
      vector_engine_control_pkg::SOFT_LUT_WAIT, vector_engine_control_pkg::VECTOR_INIT, vector_engine_control_pkg::VECTOR_NEXT,
      vector_engine_control_pkg::VECTOR_REDUCE, vector_engine_control_pkg::FAILED, vector_engine_control_pkg::DONE: begin end
      default: error_local = 2'b10;
    endcase
  end
  assign error_override = (writeback_done && writeback_error) || window_response_fault ||
      (i_s16_pool_active && i_s16_pool_fault) ||
      (p_shared_storage_enable && i_storage_error && state != vector_engine_control_pkg::IDLE &&
       !state_failed && state != vector_engine_control_pkg::DONE);
  vector_engine_error_select u_error_select (
    .i_local(error_local), .i_idle(state == vector_engine_control_pkg::IDLE),
    .i_start(start), .i_override(error_override), .o_next(error_next)
  );
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) error <= 2'b00;
    else error <= error_next;
  end

  // 跨状态共享常用增量器、比较器与填充坐标，消除主状态机内重复组合逻辑。
  logic ox_is_last;
  logic [1:0] read_bank_next;
  logic [p_tap_count_w-1:0] fetch_tap_inc1;
  logic [p_tile_index_w-1:0] compute_index_inc1;
  logic [p_tile_index_w-1:0] compute_index_inc_pe;
  logic compute_index_has_more;
  logic compute_index_pe_has_more;
  logic [p_tile_index_w-1:0] quant_index_inc1;
  logic quant_index_has_more;
  logic [p_tap_count_w-1:0] kx_inc1, ky_inc1;
  logic [p_tap_count_w-1:0] valid_taps_inc1;
  logic signed [17:0] pad_x_neg_18, pad_y_neg_18;
  logic pool_has_more_taps;

  assign ox_is_last = (ox == output_last_column);
  assign read_bank_next = (read_bank + 2'd1) & input_bank_mask;
  assign fetch_tap_inc1 = fetch_tap + p_tap_count_w'(1);
  assign o_fetch_step_sel = (fetch_tap_inc1 == taps) ?
      ((fetch_ox == output_last_column) ? 2'd3 : 2'd2) :
      ((fetch_kx == kernel_last_column) ? 2'd1 : 2'd0);
  assign compute_index_inc1 = compute_index + p_tile_index_w'(1);
  assign compute_index_inc_pe = compute_index + p_tile_index_w'(p_pe_count);
  logic [p_active_count_w-1:0] active_m1_q;
  logic [p_active_count_w-1:0] active_mpe_q;
  logic active_gt_pe_q;
  // 索引均由 0 递增至 active_m1_q，改用窄等值与单比特组判断替代 5 位小于比较器，缩短次态关键路径。
  assign compute_index_has_more    = (p_active_count_w'(compute_index) != active_m1_q);
  assign compute_index_pe_has_more = (p_tile == 2 * p_pe_count) ?
      (!compute_index[$clog2(p_pe_count)] && active_gt_pe_q) :
      (p_active_count_w'(compute_index) < active_mpe_q);
  assign quant_index_inc1 = quant_index + p_tile_index_w'(1);
  assign quant_index_has_more      = (p_active_count_w'(quant_index) != active_m1_q);
  assign kx_inc1 = kx + p_tap_count_w'(1);
  assign ky_inc1 = ky + p_tap_count_w'(1);
  assign valid_taps_inc1 = valid_taps + p_tap_count_w'(1);
  assign pad_x_neg_18 = $signed({{2{(|c.image.pad_left)}}, padding_x_negative});
  assign pad_y_neg_18 = $signed({{2{(|c.image.pad_top)}}, padding_y_negative});
  assign pool_has_more_taps =
      ((p_tap_count_w > p_input_index_w+1 ? p_tap_count_w : p_input_index_w+1)'(pool_taps_remaining) >
       (p_tap_count_w > p_input_index_w+1 ? p_tap_count_w : p_input_index_w+1)'(pool_pixels));

  logic [2:0] tap_weight_select, tap_y_select;
  logic [2:0][p_tap_count_w-1:0] tap_weight_data;
  logic [2:0][17:0] tap_y_data;
  logic [p_tap_count_w-1:0] tap_weight_value;
  logic [17:0] tap_y_value;
  function automatic logic is_fast_avg_taps(input logic [p_tap_count_w-1:0] n);
    logic [8:0] v;
    v = 9'(n);
    is_fast_avg_taps = v[0] ||
        (v == 9'd2) || (v == 9'd4) || (v == 9'd8) || (v == 9'd16) ||
        (v == 9'd32) || (v == 9'd64) || (v == 9'd128) || (v == 9'd256);
  endfunction

  function automatic logic is_fast_avg_taps_p1(input logic [p_tap_count_w-1:0] n);
    logic [8:0] v;
    v = 9'(n);
    is_fast_avg_taps_p1 = !v[0] ||
        (v == 9'd1) || (v == 9'd3) || (v == 9'd7) || (v == 9'd15) ||
        (v == 9'd31) || (v == 9'd63) || (v == 9'd127) || (v == 9'd255);
  endfunction

  logic pool_win_pipe, global_pool_pipe;
  logic valid_taps_fast_q, valid_taps_p1_fast_q;
  logic [p_input_index_w:0] pool_pixels_m1_q;
  logic pool_tap_fast_ok, pool_quant_fast_ok;
  logic pool_pixel_has_more_live;
  logic dw_s8_fold_fire;

  assign pool_win_pipe = spatial && !depthwise && !global_pool && !c.vector_s16;
  assign global_pool_pipe = global_pool && !c.vector_s16;
  assign pool_tap_fast_ok = !avg_pool || (dw_in_bounds ? valid_taps_p1_fast_q : valid_taps_fast_q);
  assign pool_quant_fast_ok = !avg_pool || valid_taps_fast_q;
  assign pool_pixel_has_more_live = (pool_pixel != pool_pixels_m1_q);
  assign dw_s8_fold_fire = (state == vector_engine_control_pkg::DW_EXECUTE) &&
      !c.vector_s16 && (depthwise || pool_tap_fast_ok) &&
      dw_tap_advance && tap_last_modulo && position_has_more && !tap_last_zero;
  assign o_dw_fold_fire = dw_s8_fold_fire;
  vector_tap_update_select u_tap_update (
    .i_state(state), .i_config_done(config_check_done), .i_config_error(config_check_error),
    .i_dw_advance(dw_tap_advance), .i_tap_last_modulo(tap_last_modulo),
    .i_dw_snapshot(dw_snapshot_fire), .i_dw_fold_fire(dw_s8_fold_fire), .i_position_more(position_has_more),
    .i_output_column_last(ox_is_last), .i_compute_group_last(compute_group_last_q),
    .i_global_pool(global_pool), .i_spatial(spatial), .i_tap_last_wide(tap_last_wide),
    .o_weight_select(tap_weight_select), .o_y_select(tap_y_select)
  );
  // 候选数值与更新事件并行形成，较晚的接收事件只选择已经准备的数值。
  assign tap_weight_data[0] = tap_last_config ? '0 : weight_tap_nxt;
  assign tap_weight_data[1] = tap_last_zero ? '0 : p_tap_count_w'(1);
  assign tap_weight_data[2] = tap_last_increment ? '0 : weight_tap_after_next;
  assign tap_y_data = {18'(next_window_y), 18'($signed(coordinate_step_o_value[3])), input_origin_y};
  assign tap_weight_value = tap_weight_select[0] ? tap_weight_data[0] :
                            tap_weight_select[1] ? tap_weight_data[1] :
                            tap_weight_select[2] ? tap_weight_data[2] : '0;
  assign tap_y_value = tap_y_select[0] ? tap_y_data[0] :
                       tap_y_select[1] ? tap_y_data[1] :
                       tap_y_select[2] ? tap_y_data[2] : '0;
  always_ff @(posedge clk) begin
    if (|tap_weight_select) weight_prefetch_q <= tap_weight_value;
    if (|tap_y_select) input_y <= $signed(tap_y_value);
  end

  // 解耦 6 位次态与 16 个预译码状态标志、load_kind、active、compute_index：
  // 先计算窄位宽次态/目标索引，再在时序块中单次调用译码函数，消除 55 份并行次态译码锥。
  vector_engine_control_pkg::state_t next_state;
  vector_engine_control_pkg::load_t next_load_kind;
  logic load_kind_we;
  logic [p_active_count_w-1:0] next_active;
  logic active_we;
  logic [p_tile_index_w-1:0] next_compute_index;
  logic compute_index_we;

  always_comb begin
    next_state = state;
    next_load_kind = load_kind;
    load_kind_we = 1'b0;
    next_active = active;
    active_we = 1'b0;
    next_compute_index = compute_index;
    compute_index_we = 1'b0;

    if (parameter_row_last_fire && parameter_rows_remaining != 0) begin
      load_kind_we = 1'b1;
      next_load_kind = (load_kind == vector_engine_control_pkg::LD_BIAS) ?
          vector_engine_control_pkg::LD_MULT : vector_engine_control_pkg::LD_SHIFT;
    end

    case (state)
      vector_engine_control_pkg::IDLE: begin
        if (start) next_state = vector_engine_control_pkg::CHECK;
      end
      vector_engine_control_pkg::CHECK: begin
        if (config_check_ready) next_state = vector_engine_control_pkg::CHECK_WAIT;
      end
      vector_engine_control_pkg::CHECK_WAIT: begin
        if (config_check_done) begin
          next_state = config_check_error ?
              vector_engine_control_pkg::FAILED : vector_engine_control_pkg::CONFIGURE;
        end
      end
      vector_engine_control_pkg::CONFIGURE: begin
        if (dma_cfg_ready) begin
          next_state = spatial ?
              vector_engine_control_pkg::TILE_INIT : vector_engine_control_pkg::VECTOR_INIT;
        end
      end
      vector_engine_control_pkg::TILE_INIT: begin
        active_we = 1'b1;
        next_active = ((p_tile == 16) ? (|channel_remaining[31:4]) : (channel_remaining >= 32'(p_tile))) ?
            p_active_count_w'(p_tile) : p_active_count_w'(channel_remaining);
        load_kind_we = 1'b1;
        next_load_kind = vector_engine_control_pkg::LD_WEIGHT;
        next_state = depthwise ?
            vector_engine_control_pkg::LOAD_REQ : vector_engine_control_pkg::OUTPUT_INIT;
      end
      vector_engine_control_pkg::LOAD_REQ: begin
        if (rd_granted) next_state = vector_engine_control_pkg::LOAD_WAIT;
      end
      vector_engine_control_pkg::LOAD_WAIT: begin
        if (read_done_q) next_state = vector_engine_control_pkg::LOAD_VERIFY;
      end
      vector_engine_control_pkg::LOAD_VERIFY: begin
        if (load_completion_error || param_bad_seen) begin
          next_state = vector_engine_control_pkg::FAILED;
        end else begin
          case (load_kind)
            vector_engine_control_pkg::LD_WEIGHT: begin
              load_kind_we = 1'b1;
              next_load_kind = (c.bias_base == 0) ?
                  vector_engine_control_pkg::LD_MULT : vector_engine_control_pkg::LD_BIAS;
              next_state = vector_engine_control_pkg::LOAD_REQ;
            end
            vector_engine_control_pkg::LD_BIAS: begin
              load_kind_we = 1'b1;
              next_load_kind = vector_engine_control_pkg::LD_MULT;
              next_state = vector_engine_control_pkg::LOAD_REQ;
            end
            vector_engine_control_pkg::LD_MULT: begin
              load_kind_we = 1'b1;
              next_load_kind = vector_engine_control_pkg::LD_SHIFT;
              next_state = vector_engine_control_pkg::LOAD_REQ;
            end
            vector_engine_control_pkg::LD_SHIFT: begin
              next_state = vector_engine_control_pkg::OUTPUT_INIT;
            end
            vector_engine_control_pkg::LD_A: begin
              if (binary_vector) begin
                load_kind_we = 1'b1;
                next_load_kind = vector_engine_control_pkg::LD_B;
                next_state = vector_engine_control_pkg::LOAD_REQ;
              end else begin
                compute_index_we = 1'b1;
                next_compute_index = '0;
                next_state = softmax_s8 ?
                    vector_engine_control_pkg::SOFT_START : vector_engine_control_pkg::EXECUTE;
              end
            end
            vector_engine_control_pkg::LD_B: begin
              compute_index_we = 1'b1;
              next_compute_index = '0;
              next_state = (add_s8 || zo_upd) ?
                  vector_engine_control_pkg::ADD_MULT : vector_engine_control_pkg::EXECUTE;
            end
            default: begin
              next_state = vector_engine_control_pkg::FAILED;
            end
          endcase
        end
      end
      vector_engine_control_pkg::OUTPUT_INIT: begin
        compute_index_we = 1'b1;
        next_compute_index = '0;
        if (global_pool) begin
          next_state = vector_engine_control_pkg::POOL_LOAD_PREP;
        end else begin
          next_state = (depthwise || pool_win_pipe) ?
              vector_engine_control_pkg::DW_EXECUTE : vector_engine_control_pkg::TAP_CHECK;
        end
      end
      vector_engine_control_pkg::DW_EXECUTE: begin
        if (dw_s8_fold_fire) begin
          compute_index_we = 1'b1;
          next_compute_index = '0;
        end else begin
          if (dw_issue_fire) begin
            compute_index_we = 1'b1;
            next_compute_index = dw_group_last ? '0 : compute_index_inc_pe;
          end
          if (dw_tap_advance && tap_last_modulo) begin
            next_state = (depthwise || pool_tap_fast_ok) ?
                vector_engine_control_pkg::DW_FINISH : vector_engine_control_pkg::TAP_NEXT;
          end
        end
      end
      vector_engine_control_pkg::DW_FINISH: begin
        if (dw_snapshot_fire) begin
          compute_index_we = 1'b1;
          next_compute_index = '0;
          if (position_has_more) next_state = vector_engine_control_pkg::DW_EXECUTE;
          else if (channel_has_more) next_state = vector_engine_control_pkg::DRAIN_TILE;
          else next_state = vector_engine_control_pkg::DRAIN;
        end
      end
      vector_engine_control_pkg::POOL_LOAD_PREP: begin
        next_state = vector_engine_control_pkg::POOL_LOAD_REQ;
      end
      vector_engine_control_pkg::POOL_LOAD_REQ: begin
        if (rd_granted) next_state = vector_engine_control_pkg::POOL_LOAD_WAIT;
      end
      vector_engine_control_pkg::POOL_LOAD_WAIT: begin
        if (read_done_q) begin
          if (read_error_q || !pool_read_complete_saved) begin
            next_state = vector_engine_control_pkg::FAILED;
          end else begin
            compute_index_we = 1'b1;
            next_compute_index = '0;
            next_state = vector_engine_control_pkg::POOL_LOAD_DRAIN;
          end
        end
      end
      vector_engine_control_pkg::POOL_LOAD_DRAIN: begin
        next_state = vector_engine_control_pkg::EXECUTE;
      end
      vector_engine_control_pkg::TAP_CHECK: begin
        if (dw_in_bounds) begin
          compute_index_we = 1'b1;
          next_compute_index = '0;
          next_state = input_ready[read_bank] ?
              vector_engine_control_pkg::EXECUTE : vector_engine_control_pkg::WINDOW_WAIT;
        end else begin
          next_state = vector_engine_control_pkg::TAP_NEXT;
        end
      end
      vector_engine_control_pkg::WINDOW_WAIT: begin
        if (input_ready[read_bank]) begin
          compute_index_we = 1'b1;
          next_compute_index = '0;
          next_state = vector_engine_control_pkg::EXECUTE;
        end
      end
      vector_engine_control_pkg::EXECUTE: begin
        if (global_pool_pipe) begin
          if (compute_index_pe_has_more) begin
            compute_index_we = 1'b1;
            next_compute_index = compute_index_inc_pe;
          end else if (pool_pixel_has_more_live) begin
            compute_index_we = 1'b1;
            next_compute_index = '0;
          end else begin
            next_state = vector_engine_control_pkg::EXECUTE_COMMIT;
          end
        end else if (((!vector_hadamard && !zo_ema) || !writeback_busy) && (!i_s16_pool_active || i_s16_pool_allow)) begin
          next_state = vector_engine_control_pkg::EXECUTE_COMMIT;
        end
      end
      vector_engine_control_pkg::EXECUTE_COMMIT: begin
        next_state = vector_engine_control_pkg::EXECUTE;
        if (zo_ema) begin
          if (compute_index_has_more) begin
            compute_index_we = 1'b1;
            next_compute_index = compute_index_inc1;
          end else begin
            next_state = vector_engine_control_pkg::WRITE_PREP;
          end
        end else if (!compute_group_last_q) begin
          compute_index_we = 1'b1;
          next_compute_index = compute_index_inc_pe;
        end else if (global_pool) begin
          if (pool_pixel_has_more_q) begin
            compute_index_we = 1'b1;
            next_compute_index = '0;
          end else if (pool_has_more_taps) begin
            next_state = vector_engine_control_pkg::POOL_LOAD_PREP;
          end else begin
            next_state = vector_engine_control_pkg::QUANT_INIT;
          end
        end else if (spatial) begin
          compute_index_we = 1'b1;
          next_compute_index = '0;
          if (tap_last_wide) begin
            next_state = vector_engine_control_pkg::QUANT_INIT;
          end else if (next_window_valid_q) begin
            next_state = input_ready[read_bank_next] ?
                vector_engine_control_pkg::EXECUTE : vector_engine_control_pkg::WINDOW_WAIT;
          end else begin
            next_state = vector_engine_control_pkg::TAP_CHECK;
          end
        end else if (vector_hadamard) begin
          next_state = vector_engine_control_pkg::WRITE_PREP;
        end else begin
          next_state = vector_engine_control_pkg::VECTOR_NEXT;
        end
      end
      vector_engine_control_pkg::ADD_MULT: begin
        if (add_s8) begin
          if (add_vec_step_q == add_vec_done_step) begin
            next_state = vector_engine_control_pkg::WRITE_PREP;
          end else begin
            compute_index_we = 1'b1;
            next_compute_index = add_vec_next_cidx;
          end
        end else begin
          next_state = vector_engine_control_pkg::ADD_DRAIN;
        end
      end
      vector_engine_control_pkg::ADD_DRAIN: begin
        if (add_multiply_wait) next_state = vector_engine_control_pkg::ADD_ROUND;
      end
      vector_engine_control_pkg::ADD_ROUND: begin
        next_state = vector_engine_control_pkg::ADD_ROUND_WAIT;
      end
      vector_engine_control_pkg::ADD_ROUND_WAIT: begin
        next_state = vector_engine_control_pkg::ADD_CLAMP;
      end
      vector_engine_control_pkg::ADD_CLAMP: begin
        next_state = vector_engine_control_pkg::ADD_STORE;
      end
      vector_engine_control_pkg::ADD_STORE: begin
        if (!writeback_busy) begin
          if (compute_index_has_more) begin
            compute_index_we = 1'b1;
            next_compute_index = compute_index_inc1;
            next_state = vector_engine_control_pkg::ADD_MULT;
          end else begin
            next_state = vector_engine_control_pkg::WRITE_PREP;
          end
        end
      end
      vector_engine_control_pkg::TAP_NEXT: begin
        next_state = tap_last_wide ?
            vector_engine_control_pkg::QUANT_INIT : vector_engine_control_pkg::TAP_CHECK;
      end
      vector_engine_control_pkg::QUANT_INIT: begin
        if (i_s16_pool_active) begin
          if (valid_taps == 0) next_state = vector_engine_control_pkg::FAILED;
          else if (i_s16_pool_done) next_state = vector_engine_control_pkg::OUTPUT_NEXT;
        end else if (global_pool_pipe && pool_quant_fast_ok) begin
          next_state = vector_engine_control_pkg::DW_FINISH;
        end else if (!writeback_busy && !dw_work_pending) begin
          if (avg_pool) begin
            next_state = (valid_taps == 0) ?
                vector_engine_control_pkg::FAILED : vector_engine_control_pkg::AVG_START;
          end else begin
            compute_index_we = 1'b1;
            next_compute_index = '0;
            next_state = vector_engine_control_pkg::POOL_STORE;
          end
        end
      end
      vector_engine_control_pkg::AVG_START: begin
        next_state = avg_power_two ?
            vector_engine_control_pkg::AVG_POWER_DELAY : vector_engine_control_pkg::AVG_WAIT;
      end
      vector_engine_control_pkg::AVG_POWER_DELAY: begin
        next_state = vector_engine_control_pkg::AVG_POWER_CLAMP;
      end
      vector_engine_control_pkg::AVG_POWER_CLAMP: begin
        next_state = vector_engine_control_pkg::AVG_POWER_STORE;
      end
      vector_engine_control_pkg::AVG_POWER_STORE: begin
        next_state = quant_index_has_more ?
            vector_engine_control_pkg::AVG_START : vector_engine_control_pkg::WRITE_PREP;
      end
      vector_engine_control_pkg::AVG_WAIT: begin
        if (avg_done) begin
          next_state = quant_index_has_more ?
              vector_engine_control_pkg::QUANT_INIT : vector_engine_control_pkg::WRITE_PREP;
        end
      end
      vector_engine_control_pkg::POOL_STORE: begin
        if (compute_index_pe_has_more) begin
          compute_index_we = 1'b1;
          next_compute_index = compute_index_inc_pe;
        end else begin
          next_state = vector_engine_control_pkg::WRITE_PREP;
        end
      end
      vector_engine_control_pkg::WRITE_PREP: begin
        if (writeback_ready) begin
          if (spatial) next_state = vector_engine_control_pkg::OUTPUT_NEXT;
          else if (vector_hadamard || add_s8 || zo_ema || zo_upd) next_state = vector_engine_control_pkg::VECTOR_NEXT;
          else if (softmax_s8 && soft_rows_rem != 16'd0) begin
            load_kind_we = 1'b1;
            next_load_kind = vector_engine_control_pkg::LD_A;
            next_state = vector_engine_control_pkg::LOAD_REQ;
          end else next_state = vector_engine_control_pkg::DRAIN;
        end
      end
      vector_engine_control_pkg::OUTPUT_NEXT: begin
        if (position_has_more) next_state = vector_engine_control_pkg::OUTPUT_INIT;
        else if (channel_has_more) next_state = vector_engine_control_pkg::DRAIN_TILE;
        else next_state = vector_engine_control_pkg::DRAIN;
      end
      vector_engine_control_pkg::DRAIN_TILE: begin
        if (!win_busy && input_reserved == 0 && !writeback_busy &&
            ((depthwise || (spatial && !c.vector_s16)) ? !dw_group_pending : !dw_work_pending)) begin
          next_state = vector_engine_control_pkg::TILE_INIT;
        end
      end
      vector_engine_control_pkg::DRAIN: begin
        if (!writeback_busy && !win_busy && input_reserved == 0 && !dw_work_pending && dma_cfg_ready) begin
          next_state = vector_engine_control_pkg::DONE;
        end
      end
      vector_engine_control_pkg::SOFT_START: begin
        if (soft_ready && !writeback_busy) next_state = vector_engine_control_pkg::SOFT_RUN;
      end
      vector_engine_control_pkg::SOFT_RUN: begin
        if (soft_done) begin
          next_state = (soft_error != 0) ?
              vector_engine_control_pkg::FAILED : vector_engine_control_pkg::WRITE_PREP;
        end else if (soft_lut_req_valid) begin
          next_state = vector_engine_control_pkg::SOFT_LUT_REQ;
        end
      end
      vector_engine_control_pkg::SOFT_LUT_REQ: begin
        if (rd_granted) next_state = vector_engine_control_pkg::SOFT_LUT_WAIT;
      end
      vector_engine_control_pkg::SOFT_LUT_WAIT: begin
        if (read_done_q) next_state = vector_engine_control_pkg::SOFT_RUN;
      end
      vector_engine_control_pkg::VECTOR_INIT: begin
        active_we = 1'b1;
        next_active = softmax_s8 ? p_active_count_w'(c.length[15:0]) :
            (((p_tile == 16) ? (|c.length[31:4]) : (c.length >= 32'(p_tile))) ?
             p_active_count_w'(p_tile) : p_active_count_w'(c.length));
        load_kind_we = 1'b1;
        next_load_kind = vector_engine_control_pkg::LD_A;
        next_state = vector_engine_control_pkg::LOAD_REQ;
      end
      vector_engine_control_pkg::VECTOR_NEXT: begin
        if (vector_has_more) begin
          active_we = 1'b1;
          next_active = vector_next_active;
          load_kind_we = 1'b1;
          next_load_kind = vector_engine_control_pkg::LD_A;
          next_state = vector_engine_control_pkg::LOAD_REQ;
        end else if (vector_hadamard || add_s8 || zo_ema || zo_upd) begin
          next_state = vector_engine_control_pkg::DRAIN;
        end else begin
          next_state = vector_engine_control_pkg::VECTOR_REDUCE;
        end
      end
      vector_engine_control_pkg::VECTOR_REDUCE: begin
        if (reduce_index == p_tile_index_w'(p_tile - 1)) next_state = vector_engine_control_pkg::WRITE_PREP;
      end
      vector_engine_control_pkg::FAILED: begin
        if (input_drain_ready && !i_s16_pool_backend_busy) next_state = vector_engine_control_pkg::DONE;
      end
      vector_engine_control_pkg::DONE: begin
        if (done_ready) next_state = vector_engine_control_pkg::IDLE;
      end
      default: begin
        next_state = vector_engine_control_pkg::FAILED;
      end
    endcase

    if (error_override) begin
      next_state = vector_engine_control_pkg::FAILED;
    end
  end

  // 直接由当前状态与迁移条件并行形成下一拍读请求，避免串行经由 next_state 译码拉长关键路径。
  wire next_rd_req = !error_override && (
      (state == vector_engine_control_pkg::TILE_INIT && depthwise) ||
      (state == vector_engine_control_pkg::LOAD_REQ && !rd_granted) ||
      (state == vector_engine_control_pkg::LOAD_VERIFY && !(load_completion_error || param_bad_seen) &&
       ((load_kind == vector_engine_control_pkg::LD_WEIGHT) ||
        (load_kind == vector_engine_control_pkg::LD_BIAS) ||
        (load_kind == vector_engine_control_pkg::LD_MULT) ||
        (load_kind == vector_engine_control_pkg::LD_A && binary_vector))) ||
      (state == vector_engine_control_pkg::POOL_LOAD_PREP) ||
      (state == vector_engine_control_pkg::POOL_LOAD_REQ && !rd_granted) ||
      (state == vector_engine_control_pkg::WRITE_PREP && writeback_ready && !spatial &&
       !(vector_hadamard || add_s8 || zo_ema || zo_upd) && softmax_s8 && (soft_rows_rem != 16'd0)) ||
      (state == vector_engine_control_pkg::SOFT_RUN && !soft_done && soft_lut_req_valid) ||
      (state == vector_engine_control_pkg::SOFT_LUT_REQ && !rd_granted) ||
      (state == vector_engine_control_pkg::VECTOR_INIT) ||
      (state == vector_engine_control_pkg::VECTOR_NEXT && vector_has_more)
  );
  wire [$bits(vector_engine_control_pkg::state_t)+15:0] next_state_ctrl =
      vector_engine_control_pkg::state_control_value(next_state);

  // 跨状态共享更新谓词与增量器，消除位置/核步进/写回提交在多状态分支中的重复译码。
  wire advance_output_pos = dw_s8_fold_fire ||
      (state == vector_engine_control_pkg::DW_FINISH && dw_snapshot_fire && position_has_more) ||
      (state == vector_engine_control_pkg::OUTPUT_NEXT && position_has_more);
  wire advance_channel_tile =
      (state == vector_engine_control_pkg::DW_FINISH && dw_snapshot_fire && !position_has_more && channel_has_more) ||
      (state == vector_engine_control_pkg::OUTPUT_NEXT && !position_has_more && channel_has_more);
  wire tap_reset_fire = (state == vector_engine_control_pkg::OUTPUT_INIT) || dw_s8_fold_fire ||
      (state == vector_engine_control_pkg::DW_FINISH && dw_snapshot_fire);
  wire tap_advance_fire =
      (state == vector_engine_control_pkg::DW_EXECUTE && !dw_s8_fold_fire && dw_tap_advance && !tap_last_modulo) ||
      (state == vector_engine_control_pkg::EXECUTE_COMMIT && !zo_ema && compute_group_last_q &&
       !global_pool && spatial && !tap_last_wide) ||
      (state == vector_engine_control_pkg::TAP_NEXT && !tap_last_wide);
  wire pool_pixel_advance_fire =
      (state == vector_engine_control_pkg::EXECUTE && global_pool_pipe && !compute_index_pe_has_more && pool_pixel_has_more_live) ||
      (state == vector_engine_control_pkg::EXECUTE_COMMIT && !zo_ema && compute_group_last_q && global_pool && pool_pixel_has_more_q);
  wire [p_input_index_w:0] pool_pixel_inc1 = pool_pixel + (p_input_index_w+1)'(1);
  wire [p_input_index_w:0] pool_input_index_next = pool_input_index + (p_input_index_w+1)'(active);
  wire write_commit_zo_ema = (state == vector_engine_control_pkg::EXECUTE_COMMIT) && zo_ema && !compute_index_has_more;
  wire write_commit_hadamard = (state == vector_engine_control_pkg::EXECUTE_COMMIT) && !zo_ema &&
      compute_group_last_q && !global_pool && !spatial && vector_hadamard;
  wire write_commit_add_vec = (state == vector_engine_control_pkg::ADD_MULT) && add_s8 && (add_vec_step_q == add_vec_done_step);
  wire write_commit_add_store = (state == vector_engine_control_pkg::ADD_STORE) && !writeback_busy && !compute_index_has_more;
  wire write_commit_avg_pow = (state == vector_engine_control_pkg::AVG_POWER_STORE) && !quant_index_has_more;
  wire write_commit_avg_wait = (state == vector_engine_control_pkg::AVG_WAIT) && avg_done && !quant_index_has_more;
  wire write_commit_pool_store = (state == vector_engine_control_pkg::POOL_STORE) && !compute_index_pe_has_more;
  wire write_commit_soft = (state == vector_engine_control_pkg::SOFT_RUN) && soft_done && (soft_error == 2'd0);
  wire write_commit_reduce = (state == vector_engine_control_pkg::VECTOR_REDUCE) && (reduce_index == p_tile_index_w'(p_tile - 1));
  wire write_commit_fire = write_commit_zo_ema || write_commit_hadamard || write_commit_add_vec ||
      write_commit_add_store || write_commit_avg_pow || write_commit_avg_wait ||
      write_commit_pool_store || write_commit_soft || write_commit_reduce;
  wire [p_active_count_w-1:0] next_active_m1 = (next_active == '0) ? '0 : (next_active - p_active_count_w'(1));

  // 仅对控制状态机、加载选择、缓存槽位与有效标志保留异步复位，大幅削减 FDCE 与复位扇出。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      {state_soft_lut_read,state_pool_read,state_weight_zero_address,state_weight_read_phase,state_dw_execute,state_pool_store,state_output_init,state_vector_init,state_dw_finish,state_compute_commit,state_failed,window_fetch_phase,dma_cfg_valid,rd_req,ready,done_valid,state} <= vector_engine_control_pkg::state_control_value(vector_engine_control_pkg::IDLE);
      {load_read_select,load_kind} <= vector_engine_control_pkg::load_control_value(vector_engine_control_pkg::LD_WEIGHT);
      {compute_pool_group,compute_index} <= compute_index_value(0);
      read_bank <= 2'd0;
      wf_bank <= 2'd0;
      window_received <= 5'd0;
      input_range_mode <= 1'b0;
      fetch_position_valid <= 1'b0;
    end else begin
      {state_soft_lut_read,state_pool_read,state_weight_zero_address,state_weight_read_phase,state_dw_execute,state_pool_store,state_output_init,state_vector_init,state_dw_finish,state_compute_commit,state_failed,window_fetch_phase,dma_cfg_valid} <= next_state_ctrl[$bits(vector_engine_control_pkg::state_t)+15:$bits(vector_engine_control_pkg::state_t)+3];
      rd_req <= next_rd_req;
      {ready,done_valid,state} <= next_state_ctrl[$bits(vector_engine_control_pkg::state_t)+1:0];
      if (load_kind_we) {load_read_select,load_kind} <= vector_engine_control_pkg::load_control_value(next_load_kind);
      if (compute_index_we) {compute_pool_group,compute_index} <= compute_index_value(next_compute_index);
      if (window_fetch_advance && (fetch_tap_inc1 == taps)) fetch_position_valid <= fetch_next_valid;
      if (window_request_fire) wf_bank <= (wf_bank + 2'd1) & input_bank_mask;
      if (window_response_fire) window_received <= win_rsp_last ? 5'd0 : window_count_o_sum;
      case (state)
        vector_engine_control_pkg::IDLE: if (start) input_range_mode <= 1'b0;
        vector_engine_control_pkg::CHECK: begin
          read_bank <= 2'd0;
          wf_bank <= 2'd0;
          window_received <= 5'd0;
        end
        vector_engine_control_pkg::CHECK_WAIT: if (config_check_done && !config_check_error) begin
          input_range_mode <= global_pool;
        end
        vector_engine_control_pkg::TILE_INIT: begin
          read_bank <= 2'd0;
          wf_bank <= 2'd0;
          window_received <= 5'd0;
          fetch_position_valid <= fetch_first_valid;
        end
        vector_engine_control_pkg::DW_EXECUTE: begin
          if (dw_issue_fire && dw_group_last) read_bank <= read_bank_next;
        end
        vector_engine_control_pkg::EXECUTE_COMMIT: begin
          if (!zo_ema && compute_group_last_q && !global_pool && spatial) read_bank <= read_bank_next;
        end
        default: begin end
      endcase
    end
  end

  // 纯配置载荷、坐标、偏移与数据计数器在任务启动/初始化阶段同步装载，无需异步复位，支持 FDRE 同步清零映射。
  always_ff @(posedge clk) begin
    if (state == vector_engine_control_pkg::IDLE && start) begin
      c <= cfg;
    end
    if (active_we) begin
      {active_lane_mask, active} <= active_count_value(next_active);
      active_m1_q <= next_active_m1;
      active_mpe_q <= (next_active > p_active_count_w'(p_pe_count)) ?
          (next_active - p_active_count_w'(p_pe_count)) : '0;
      active_gt_pe_q <= (next_active > p_active_count_w'(p_pe_count));
      add_vec_done_step_q <= 5'(16 + p_add_groups) + (p_add_lanes_pow2 ?
          5'(next_active_m1 >> p_add_lane_shift) :
          5'(next_active_m1 / p_active_count_w'(p_add_lanes)));
    end
    if (softmax_s8 && state == vector_engine_control_pkg::SOFT_LUT_WAIT && rd_raw_valid) begin
      soft_lut_data <= rd_raw_data[31:0];
    end else if (state == vector_engine_control_pkg::SOFT_RUN && !soft_done && soft_lut_req_valid) begin
      soft_lut_data <= 32'd0;
      soft_lut_index_q <= soft_lut_index;
    end
    if (weight_row_last_fire) load_tap <= load_tap + p_tap_count_w'(1);
    else if (state == vector_engine_control_pkg::TILE_INIT) load_tap <= '0;

    if (parameter_row_last_fire && parameter_rows_remaining != 2'd0) begin
      parameter_rows_remaining <= parameter_rows_remaining - 2'd1;
    end else if (state == vector_engine_control_pkg::LOAD_REQ && rd_granted) begin
      parameter_rows_remaining <=
          (load_kind == vector_engine_control_pkg::LD_BIAS && parameter_three_rows) ? 2'd2 :
          (load_kind == vector_engine_control_pkg::LD_MULT && parameter_two_rows) ? 2'd1 : 2'd0;
    end

    if (param_bad) param_bad_seen <= 1'b1;
    else if (state == vector_engine_control_pkg::CHECK) param_bad_seen <= 1'b0;

    if (state == vector_engine_control_pkg::LOAD_WAIT && read_done_q) begin
      load_completion_error <= read_error_q;
    end

    // 预取扫描状态更新
    if (state == vector_engine_control_pkg::TILE_INIT) begin
      fetch_position <= 32'd0;
      fetch_tap <= '0;
      fetch_tap_offset <= 32'd0;
      fetch_ox <= 16'd0;
      fetch_kx <= '0;
      fetch_x <= pad_x_neg_18;
      fetch_y <= pad_y_neg_18;
      fetch_origin_x <= pad_x_neg_18;
      fetch_origin_y <= pad_y_neg_18;
    end else if (window_fetch_advance) begin
      if (fetch_tap_inc1 == taps) begin
        fetch_position <= fetch_position_next;
        fetch_tap <= '0;
        fetch_tap_offset <= 32'd0;
        fetch_kx <= '0;
        if (fetch_ox == output_last_column) begin
          fetch_ox <= 16'd0;
          fetch_origin_x <= pad_x_neg_18;
          fetch_origin_y <= 18'($signed(coordinate_step_o_value[7]));
          fetch_x <= pad_x_neg_18;
          fetch_y <= 18'($signed(coordinate_step_o_value[7]));
        end else begin
          fetch_ox <= fetch_ox_next;
          fetch_origin_x <= 18'($signed(coordinate_step_o_value[6]));
          fetch_x <= 18'($signed(coordinate_step_o_value[6]));
          fetch_y <= fetch_origin_y;
        end
      end else begin
        fetch_tap <= fetch_tap_inc1;
        fetch_tap_offset <= fetch_tap_offset_next;
        if (fetch_kx == kernel_last_column) begin
          fetch_kx <= '0;
          fetch_x <= fetch_origin_x;
          fetch_y <= 18'($signed(coordinate_step_o_value[5]));
        end else begin
          fetch_kx <= fetch_kx + p_tap_count_w'(1);
          fetch_x <= 18'($signed(coordinate_step_o_value[4]));
        end
      end
    end

    // 输出位置与通道分块共享更新
    if (state == vector_engine_control_pkg::CHECK_WAIT && config_check_done && !config_check_error) begin
      taps <= p_tap_count_w'(32'(kernel_count));
      fetch_position_last <= position_count[31:0] - 32'd1;
      channel_base <= 16'd0;
    end else if (advance_channel_tile) begin
      channel_base <= channel_next;
    end

    if ((state == vector_engine_control_pkg::TILE_INIT) || advance_output_pos) begin
      ox <= ox_next_val;
    end
    if (state == vector_engine_control_pkg::TILE_INIT) begin
      position <= 32'd0;
      position_offset <= 32'd0;
      oy <= 16'd0;
      input_origin_x <= pad_x_neg_18;
      input_origin_y <= pad_y_neg_18;
    end else if (advance_output_pos) begin
      position <= position_next;
      position_offset <= position_offset_next;
      if (ox_is_last) begin
        oy <= oy_next;
        input_origin_x <= pad_x_neg_18;
        input_origin_y <= 18'($signed(coordinate_step_o_value[3]));
      end else begin
        input_origin_x <= 18'($signed(coordinate_step_o_value[2]));
      end
    end

    // 卷积核位置与输入横坐标共享更新
    if (state == vector_engine_control_pkg::CHECK_WAIT && config_check_done && !config_check_error) begin
      tap_last_modulo <= tap_last_config;
    end else if (tap_reset_fire) begin
      tap <= '0;
      tap_last_modulo <= tap_last_zero;
      kx <= '0;
      ky <= '0;
    end else if (tap_advance_fire) begin
      tap <= weight_tap_nxt;
      tap_last_modulo <= tap_last_increment;
      if (kernel_column_end) begin
        kx <= '0;
        ky <= ky_inc1;
      end else begin
        kx <= kx_inc1;
      end
    end

    if (state == vector_engine_control_pkg::OUTPUT_INIT) begin
      input_x <= input_origin_x;
    end else if (dw_s8_fold_fire || (state == vector_engine_control_pkg::DW_FINISH && dw_snapshot_fire && position_has_more)) begin
      input_x <= ox_is_last ? pad_x_neg_18 : 18'($signed(coordinate_step_o_value[2]));
    end else if (tap_advance_fire) begin
      input_x <= 18'(next_window_x);
    end

    // 有效核位计数更新
    if (state == vector_engine_control_pkg::OUTPUT_INIT) begin
      if (global_pool) begin
        valid_taps <= taps;
        valid_taps_fast_q <= is_fast_avg_taps(taps);
        valid_taps_p1_fast_q <= is_fast_avg_taps_p1(taps);
      end else begin
        valid_taps <= '0;
        valid_taps_fast_q <= 1'b0;
        valid_taps_p1_fast_q <= 1'b1;
      end
    end else if (dw_s8_fold_fire || (state == vector_engine_control_pkg::DW_FINISH && dw_snapshot_fire && position_has_more)) begin
      valid_taps <= '0;
      valid_taps_fast_q <= 1'b0;
      valid_taps_p1_fast_q <= 1'b1;
    end else if (state == vector_engine_control_pkg::DW_EXECUTE && !dw_s8_fold_fire && dw_tap_advance && pool_win_pipe && dw_in_bounds) begin
      valid_taps <= valid_taps_inc1;
      valid_taps_fast_q <= valid_taps_p1_fast_q;
      valid_taps_p1_fast_q <= is_fast_avg_taps_p1(valid_taps_inc1);
    end else if ((state == vector_engine_control_pkg::TAP_CHECK && dw_in_bounds) ||
                 (state == vector_engine_control_pkg::EXECUTE_COMMIT && !zo_ema && compute_group_last_q &&
                  !global_pool && spatial && !tap_last_wide && next_window_valid_q)) begin
      valid_taps <= valid_taps_inc1;
    end

    // 全局池化批次计数器更新
    if (state == vector_engine_control_pkg::OUTPUT_INIT && global_pool) begin
      pool_offset <= '0;
      pool_taps_remaining <= taps;
      pool_byte_offset <= 32'd0;
    end else if (state == vector_engine_control_pkg::POOL_LOAD_PREP) begin
      pool_pixels <= pool_next_pixels;
      pool_pixels_m1_q <= (pool_next_pixels == '0) ? '0 : (pool_next_pixels - (p_input_index_w+1)'(1));
      pool_received <= '0;
      pool_pixel <= '0;
      pool_input_index <= '0;
      pool_elements <= pool_next_elements;
      pool_row_columns <= (channels == 32'(active)) ? pool_next_elements : (p_input_index_w+1)'(active);
      pool_row_remaining <= (channels == 32'(active)) ? pool_next_elements : (p_input_index_w+1)'(active);
    end else begin
      if (pool_response_fire) begin
        pool_received <= pool_received + (p_input_index_w+1)'(pool_beat_count);
        if (pool_row_remaining <= (p_input_index_w+1)'(p_bus_bytes)) pool_row_remaining <= pool_row_columns;
        else pool_row_remaining <= pool_row_remaining - (p_input_index_w+1)'(p_bus_bytes);
      end
      if (pool_pixel_advance_fire) begin
        pool_byte_offset <= pool_byte_offset_next;
        pool_pixel <= pool_pixel_inc1;
        pool_input_index <= pool_input_index_next;
      end else if (state == vector_engine_control_pkg::EXECUTE_COMMIT && !zo_ema && compute_group_last_q && global_pool) begin
        pool_byte_offset <= pool_byte_offset_next;
        if (pool_has_more_taps) begin
          pool_offset <= pool_offset + p_tap_count_w'(pool_pixels);
          pool_taps_remaining <= pool_taps_remaining - p_tap_count_w'(pool_pixels);
        end
      end
    end

    // 量化、并行加法与归约计数器更新
    if ((state == vector_engine_control_pkg::EXECUTE_COMMIT && !zo_ema && compute_group_last_q &&
         ((global_pool && !pool_pixel_has_more_q && !pool_has_more_taps) || (!global_pool && spatial && tap_last_wide))) ||
        (state == vector_engine_control_pkg::TAP_NEXT && tap_last_wide)) begin
      quant_index <= '0;
    end else if ((state == vector_engine_control_pkg::AVG_POWER_STORE && quant_index_has_more) ||
                 (state == vector_engine_control_pkg::AVG_WAIT && avg_done && quant_index_has_more)) begin
      quant_index <= quant_index_inc1;
    end

    if (state == vector_engine_control_pkg::LOAD_VERIFY && !(load_completion_error || param_bad_seen) &&
        load_kind == vector_engine_control_pkg::LD_B) begin
      add_vec_step_q <= 5'd0;
    end else if (state == vector_engine_control_pkg::ADD_MULT) begin
      add_multiply_wait <= 1'b0;
      if (add_s8) begin
        add_vec_step_q <= (add_vec_step_q == add_vec_done_step) ? 5'd0 : (add_vec_step_q + 5'd1);
      end
    end else if (state == vector_engine_control_pkg::ADD_DRAIN && !add_multiply_wait) begin
      add_multiply_wait <= 1'b1;
    end

    if (state == vector_engine_control_pkg::AVG_START && !avg_power_two) begin
      avg_negative <= serial_acc_read_data[31];
    end

    if (state == vector_engine_control_pkg::VECTOR_INIT) begin
      vector_offset <= 32'd0;
      soft_rows_rem <= (softmax_s8 && c.length[31:16] != 16'd0) ? (c.length[31:16] - 16'd1) : 16'd0;
    end else if (state == vector_engine_control_pkg::WRITE_PREP && writeback_ready && !spatial &&
                 !(vector_hadamard || add_s8 || zo_ema || zo_upd) && softmax_s8 && soft_rows_rem != 16'd0) begin
      soft_rows_rem <= soft_rows_rem - 16'd1;
      vector_offset <= vector_offset_next;
    end else if (state == vector_engine_control_pkg::VECTOR_NEXT && vector_has_more) begin
      vector_offset <= vector_offset_next;
    end

    if (state == vector_engine_control_pkg::VECTOR_NEXT && !vector_has_more &&
        !(vector_hadamard || add_s8 || zo_ema || zo_upd)) begin
      reduce_acc <= vector_max ? 32'sh8000_0000 : vector_min ? 32'sh7fff_ffff : 32'sd0;
      reduce_index <= '0;
    end else if (state == vector_engine_control_pkg::VECTOR_REDUCE) begin
      reduce_acc <= reduce_next;
      if (reduce_index != p_tile_index_w'(p_tile - 1)) reduce_index <= reduce_index + p_tile_index_w'(1);
    end

    // 统一写回起点与写回字节数提交
    if (write_commit_fire) begin
      write_origin <= write_origin_next;
      if (write_commit_reduce) begin
        write_total_q <= p_write_total_w'(4);
      end else if (write_commit_hadamard) begin
        write_total_q <= p_write_total_w'(active) << 2;
      end else if (write_commit_zo_ema || (write_commit_add_vec && c.vector_s16)) begin
        write_total_q <= p_write_total_w'(active) << 1;
      end else begin
        write_total_q <= p_write_total_w'(active);
      end
    end
  end

  assign o_position_is_last = o_position_is_last_int;
endmodule

`default_nettype wire
