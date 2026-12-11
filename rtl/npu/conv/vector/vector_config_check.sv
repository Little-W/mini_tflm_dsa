// SPDX-License-Identifier: Apache-2.0
// 按阶段检查描述符；调用方在 done 有效前保持 cfg 稳定。
module vector_config_check #(
  parameter int TILE=16,
  parameter int PE_COUNT=(TILE<8 ? TILE : 8),
  parameter int MAX_TAPS=49,
  parameter int POOL_MAX_TAPS=256
) (
  input wire logic clk /* 模块工作时钟。 */,rst_n /* 低有效复位输入。 */,start /* 启动一次向量任务配置检查。 */,
  input wire logic i_input_range, // 为输入张量读取方式选择受检地址区间。
  input wire logic [1:0] i_zo_vpu_mode, // LCV-QZO VPU 模式：00 正常，01 EMA，10 UPD。
  input wire vector_engine_pkg::vector_engine_cfg_t cfg, // 检查完成前保持稳定的向量任务配置。
  output logic ready /* 能够接收新的配置检查请求。 */,done /* 本次配置检查完成。 */,error /* 配置字段、尺寸或地址范围检查失败。 */,
  output logic [31:0] kernel_count /* 卷积核或池化窗口包含的位置总数。 */,position_count /* 输出图像的空间位置总数。 */,
  output logic [63:0] input_bytes /* 输入数据需要占用的总字节数。 */,output_bytes /* 输出数据需要占用的总字节数。 */,weight_bytes /* 深度卷积权重需要占用的总字节数。 */,
  output logic [32:0] o_read_end[4] // 四个受检读取区间的右端地址，不包含该地址。
);
  import vector_engine_pkg::*;
  // 定宽范围先检查高位扩展，再比较低位边界。
  function automatic logic input_offset_valid(input logic signed [31:0] value);
    logic high_zero, high_one, low_nonzero;
    high_zero = !(|value[31:8]);
    high_one = &value[31:8];
    low_nonzero = |value[6:0];
`ifdef SYNTHESIS
    input_offset_valid =
        (high_zero && (!value[7] || !low_nonzero)) || (high_one && value[7] && low_nonzero);
`else
    case (^value)
      1'b0, 1'b1: input_offset_valid =
          (high_zero && (!value[7] || !low_nonzero)) || (high_one && value[7] && low_nonzero);
      default: input_offset_valid = value >= -127 && value <= 128;
    endcase
`endif
  endfunction
  function automatic logic output_offset_valid(input logic signed [31:0] value);
`ifdef SYNTHESIS
    output_offset_valid = value[31:8] == {24{value[7]}};
`else
    case (^value)
      1'b0, 1'b1: output_offset_valid = value[31:8] == {24{value[7]}};
      default: output_offset_valid = value >= -128 && value <= 127;
    endcase
`endif
  endfunction
  function automatic logic shift_valid(input logic signed [31:0] value, input bit positive);
`ifdef SYNTHESIS
    shift_valid =
        ((!(|value[31:5])) && (positive ? value[4:0] != 5'd31 : value[4:0] == 5'd0)) ||
        ((&value[31:5]) && (|value[4:0]));
`else
    case (^value)
      1'b0, 1'b1: shift_valid =
          ((!(|value[31:5])) && (positive ? value[4:0] != 5'd31 : value[4:0] == 5'd0)) ||
          ((&value[31:5]) && (|value[4:0]));
      default: shift_valid = value >= -31 && value <= (positive ? 30 : 0);
    endcase
`endif
  endfunction
  function automatic logic left_shift_valid(input logic signed [31:0] value);
`ifdef SYNTHESIS
    left_shift_valid = !(|value[31:5]) && value[4:0] <= 5'd22;
`else
    case (^value)
      1'b0, 1'b1: left_shift_valid = !(|value[31:5]) && value[4:0] <= 5'd22;
      default: left_shift_valid = value >= 0 && value <= 22;
    endcase
`endif
  endfunction
  typedef enum logic [3:0] {IDLE,CALCULATE,CAPTURE,FIELDS,
    RANGE_SELECT,RANGE_ADD,RANGE_COMPARE,COMPLETE} state_t;
  state_t state;
  logic [2:0] phase,range_index;
  logic [31:0] input_pixels,multiply_a;
  logic [15:0] multiply_b;
  logic [31:0] multiply_low,multiply_high;
  logic [31:0] product_upper;
  wire [47:0] product_q={product_upper,multiply_low[15:0]};
  logic [15:0] range_dimension, range_padding;
  logic [15:0] range_dimension_saved, range_padding_saved;
  logic [16:0] range_limit_sum;
  logic output_coordinate_in_range;
  logic output_x_in_range, output_y_in_range;
  logic fields_ok,spatial,depthwise,binary_vector,add_s8,softmax_s8;
  logic static_fields_ok, static_fields_ok_q;
  logic kernel_limit_ok_q;
  logic activation_range_ok;
  logic activation_range_s16_ok;
  wire act_min_hi16_ok = (cfg.activation_min[31:16] == {16{cfg.activation_min[15]}});
  wire act_max_hi16_ok = (cfg.activation_max[31:16] == {16{cfg.activation_max[15]}});
  wire act_s16_order_ok = ($signed(cfg.activation_min[15:0]) <= $signed(cfg.activation_max[15:0]));
  assign activation_range_s16_ok = act_min_hi16_ok && act_max_hi16_ok && act_s16_order_ok;
  logic [31:0] selected_base,range_base_q;
  logic [31:0] selected_bytes,range_bytes_q;
  logic selected_bytes_overflow,range_bytes_overflow_q;
  logic selected_enable,range_enable_q,range_size_ok;
  logic [32:0] range_end_q,output_end_q;
  logic range_before_output, output_before_range;
  // 两个完整三十三位端点原生比较，利用 FPGA 进位链节省 LUT。
  assign range_before_output = ({1'b0, cfg.output_base} >= range_end_q);
  assign output_before_range = ({1'b0, range_base_q} >= output_end_q);
  logic [7:0] range_end_low;
  logic range_end_carry;
  logic [24:0] range_end_high;
  assign product_upper = multiply_high + {16'd0,multiply_low[31:16]};
  assign range_end_high = {1'b0, range_base_q[31:8]} +
      {1'b0, range_bytes_q[31:8]} + {24'd0, range_end_carry};
  // 复用高 16 位符号扩展与有符号比较器检查 INT8 范围。
  assign activation_range_ok =
      act_min_hi16_ok && (cfg.activation_min[15:8] == {8{cfg.activation_min[7]}}) &&
      act_max_hi16_ok && (cfg.activation_max[15:8] == {8{cfg.activation_max[7]}}) &&
      act_s16_order_ok;
  assign ready=state==IDLE;
  assign done=state==COMPLETE;
  wire zo_ema = (i_zo_vpu_mode == 2'b01);
  wire zo_upd = (i_zo_vpu_mode == 2'b10);
  wire zo_any = zo_ema || zo_upd;
  assign spatial=!zo_any && (cfg.op<=MINPOOL_S8);
  assign depthwise=!zo_any && (cfg.op==DW_S8);
  assign add_s8=!zo_any && (cfg.op==ADD_S8);
  assign softmax_s8=!zo_any && (cfg.op==SOFTMAX_S8);
  wire [15:0] soft_depth = cfg.length[15:0];
  wire [15:0] soft_rows = (cfg.length[31:16] == 16'd0) ? 16'd1 : cfg.length[31:16];
  wire [23:0] soft_total_bytes = {16'd0, soft_depth[7:0]} * {8'd0, soft_rows};
  assign binary_vector=zo_upd || (!zo_any && (cfg.op==VEC_DOT || cfg.op==VEC_HADAMARD || add_s8));
  wire [15:0] last_output_y=cfg.image.output_h-16'd1;
  wire [15:0] last_output_x=cfg.image.output_w-16'd1;
  always_comb begin
    multiply_a=0;multiply_b=0;
    case (phase)
      0: begin multiply_a={16'd0,cfg.image.kernel_h};multiply_b=cfg.image.kernel_w;end
      1: begin multiply_a={16'd0,cfg.image.output_h};multiply_b=cfg.image.output_w;end
      2: begin multiply_a={16'd0,cfg.image.input_h};multiply_b=cfg.image.input_w;end
      3: begin multiply_a=kernel_count;multiply_b=cfg.image.input_c;end
      4: begin multiply_a=input_pixels;multiply_b=cfg.image.input_c;end
      5: begin multiply_a=position_count;multiply_b=cfg.image.input_c;end
      6: begin multiply_a={16'd0,last_output_y};multiply_b=cfg.image.stride_h;end
      7: begin multiply_a={16'd0,last_output_x};multiply_b=cfg.image.stride_w;end
      default: ;
    endcase
  end
  // 纵、横坐标按乘积阶段共用范围检查器，分别保存检查结果。
  assign range_dimension = phase == 3'd6 ? cfg.image.input_h : cfg.image.input_w;
  assign range_padding = phase == 3'd6 ? cfg.image.pad_top : cfg.image.pad_left;
  assign range_limit_sum = {1'b0, range_dimension_saved} + {1'b0, range_padding_saved};
  assign output_coordinate_in_range = !(|product_q[47:17]) && (range_limit_sum > product_q[16:0]);
  wire output_offset_ok = output_offset_valid(cfg.output_offset);

  always_comb begin
    static_fields_ok=cfg.op<=SOFTMAX_S8;
    if (zo_any) begin
      static_fields_ok = (cfg.length != 0) && (cfg.input_base[0] == 1'b0) &&
                         (zo_upd || cfg.output_base[0] == 1'b0);
    end else if (spatial) begin
      static_fields_ok=static_fields_ok && cfg.image.input_h!=0 && cfg.image.input_w!=0 && cfg.image.input_c!=0 &&
        cfg.image.output_h!=0 && cfg.image.output_w!=0 && cfg.image.kernel_h!=0 && cfg.image.kernel_w!=0 &&
        cfg.image.stride_h!=0 && cfg.image.stride_w!=0 && cfg.image.dilation_h!=0 && cfg.image.dilation_w!=0 &&
        !cfg.image.input_s16 && (cfg.vector_s16 ? ((depthwise || cfg.op==AVGPOOL_S8 || cfg.op==MAXPOOL_S8) &&
        activation_range_s16_ok && !cfg.input_base[0] && !cfg.output_base[0]) : activation_range_ok);
      if (depthwise) begin
        static_fields_ok=static_fields_ok && (cfg.vector_s16 ?
          (cfg.image.input_offset==0 && cfg.output_offset==0) :
          (input_offset_valid({{16{cfg.image.input_offset[15]}},cfg.image.input_offset}) &&
           output_offset_ok)) &&
          cfg.multiplier_base[1:0]==0 && cfg.shift_base[1:0]==0;
        if (cfg.vector_s16) static_fields_ok=static_fields_ok && TILE==16 && PE_COUNT==8;
        if (cfg.bias_base!=0) static_fields_ok=static_fields_ok &&
            (cfg.vector_s16 ? cfg.bias_base[2:0]==0 : cfg.bias_base[1:0]==0);
      end else begin
        static_fields_ok=static_fields_ok && cfg.image.input_offset==0 && cfg.output_offset==0 &&
          cfg.image.dilation_h==1 && cfg.image.dilation_w==1 &&
          cfg.image.pad_top<cfg.image.kernel_h && cfg.image.pad_left<cfg.image.kernel_w;
        // 全局池化由软件处理，普通空间池化支持十六位输入和输出。
        if(cfg.vector_s16) static_fields_ok=static_fields_ok && TILE==16 && PE_COUNT==8 &&
            !(cfg.image.output_h==1 && cfg.image.output_w==1 &&
              cfg.image.kernel_h==cfg.image.input_h && cfg.image.kernel_w==cfg.image.input_w &&
              cfg.image.pad_top==0 && cfg.image.pad_left==0);
      end
    end else begin
      static_fields_ok=static_fields_ok && cfg.length!=0 && (add_s8 || softmax_s8 || cfg.output_base[1:0]==0);
      if (cfg.vector_s16) static_fields_ok=static_fields_ok && cfg.input_base[0]==0;
      if (binary_vector && cfg.vector_s16) static_fields_ok=static_fields_ok && cfg.rhs_base[0]==0;
      if (softmax_s8) static_fields_ok=static_fields_ok && !cfg.vector_s16 && soft_depth!=16'd0 && soft_depth<=16'(TILE) && cfg.rhs_base[1:0]==0;
      if (add_s8) static_fields_ok=static_fields_ok && !cfg.vector_s16 &&
        input_offset_valid(cfg.add.input1_offset) &&
        input_offset_valid(cfg.add.input2_offset) &&
        cfg.add.input1_multiplier>=0 && cfg.add.input2_multiplier>=0 && cfg.add.output_multiplier>=0 &&
        shift_valid(cfg.add.input1_shift, 1'b0) &&
        shift_valid(cfg.add.input2_shift, 1'b0) &&
        left_shift_valid(cfg.add.left_shift) &&
        shift_valid(cfg.add.output_shift, 1'b1) &&
        output_offset_ok &&
        activation_range_ok;
    end
  end
  // 静态字段提前检查，乘积和末坐标在各自计算阶段完成后检查。
  always_ff @(posedge clk) begin
    static_fields_ok_q <= static_fields_ok;
  end
  assign fields_ok = static_fields_ok_q && (!spatial ||
      (kernel_limit_ok_q &&
       weight_bytes[63:32] == 0 && (depthwise || (output_y_in_range && output_x_in_range))));
  always_comb begin
    selected_base=0;selected_bytes=0;selected_bytes_overflow=1'b0;selected_enable=0;
    case (range_index)
      0: begin
        selected_base=cfg.output_base;
        selected_bytes=output_bytes[31:0];
        selected_bytes_overflow=|output_bytes[63:32];
        selected_enable=1;
      end
      1: begin
        selected_base=cfg.input_base;
        selected_bytes=input_bytes[31:0];
        selected_bytes_overflow=|input_bytes[63:32];
        selected_enable=1;
      end
      2: begin
        selected_base=cfg.rhs_base;
        selected_bytes=depthwise ? weight_bytes[31:0] : softmax_s8 ? 32'd1024 : zo_upd ? cfg.length : input_bytes[31:0];
        selected_bytes_overflow=depthwise ? |weight_bytes[63:32] : (softmax_s8 || zo_upd) ? 1'b0 : |input_bytes[63:32];
        selected_enable=depthwise || binary_vector || softmax_s8;
      end
      3: begin
        selected_base=cfg.bias_base;
        selected_bytes=cfg.vector_s16 && depthwise ? {13'd0,cfg.image.input_c,3'b000} : {14'd0,cfg.image.input_c,2'b00};
        selected_enable=depthwise && cfg.bias_base!=0;
      end
      4: begin
        selected_base=cfg.multiplier_base;selected_bytes={14'd0,cfg.image.input_c,2'b00};
        selected_enable=depthwise;
      end
      5: begin
        selected_base=cfg.shift_base;selected_bytes={14'd0,cfg.image.input_c,2'b00};
        selected_enable=depthwise;
      end
      default: ;
    endcase
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state<=IDLE;error<=0;phase<=0;range_index<=0;
      kernel_count<=0;position_count<=0;input_pixels<=0;
      input_bytes<=0;output_bytes<=0;weight_bytes<=0;
      range_enable_q<=0;range_size_ok<=0;output_end_q<=0;
      kernel_limit_ok_q<=0;
    end else case (state)
      IDLE: if (start) begin
        error<=0;phase<=0;range_index<=0;
        if (spatial) state<=CALCULATE;
        else begin
          kernel_count<=0;position_count<=0;weight_bytes<=0;
          input_bytes<=softmax_s8 ? {40'd0,soft_total_bytes} :
              zo_any ? ({32'd0,cfg.length}<<1) : ({32'd0,cfg.length}<<cfg.vector_s16);
          output_bytes<=softmax_s8 ? {40'd0,soft_total_bytes} :
              zo_ema ? ({32'd0,cfg.length}<<1) :
              (zo_upd || add_s8) ? {32'd0,cfg.length} :
              cfg.op==VEC_HADAMARD ? {30'd0,cfg.length,2'b00} : 64'd4;
          state<=FIELDS;
        end
      end
      // 两个十六位乘积分别寄存，CAPTURE 状态合并结果并保持固定检查周期。
      CALCULATE: begin
        // 核尺寸乘积已在前一阶段保存，提前记录配置上限检查结果。
        if (phase==3'd1) kernel_limit_ok_q <= (kernel_count <= 32'(depthwise ? MAX_TAPS : POOL_MAX_TAPS));
        state<=CAPTURE;
      end
      CAPTURE: begin
        case (phase)
          0: kernel_count<=product_q[31:0];
          1: position_count<=product_q[31:0];
          2: input_pixels<=product_q[31:0];
          3: weight_bytes<={16'd0,product_q};
          4: input_bytes<={16'd0,product_q} << cfg.vector_s16;
          5: output_bytes<={16'd0,product_q} << cfg.vector_s16;
          default: ;
        endcase
        if (phase==7) state<=FIELDS;
        else begin phase<=phase+1'b1;state<=CALCULATE;end
      end
      FIELDS: if (!fields_ok) begin error<=1;state<=COMPLETE;end
        else begin range_index<=0;state<=RANGE_SELECT;end
      RANGE_SELECT: begin
        range_enable_q<=selected_enable;
        state<=RANGE_ADD;
      end
      RANGE_ADD: begin
        range_size_ok<=range_bytes_q!=32'd0 && !range_bytes_overflow_q;
        state<=RANGE_COMPARE;
      end
      RANGE_COMPARE: begin
        if (range_enable_q && (!range_size_ok || range_end_q[32] ||
            (range_index!=0 && !(range_before_output || output_before_range) &&
             !(((zo_ema && range_index==3'd1) || (zo_upd && range_index==3'd2)) && (range_base_q == cfg.output_base))))) begin
          error<=1;state<=COMPLETE;
        end else begin
          if (range_index==0) output_end_q<=range_end_q;
          if (range_index==5) state<=COMPLETE;
          else begin range_index<=range_index+1'b1;state<=RANGE_SELECT;end
        end
      end
      COMPLETE: state<=IDLE;
      default: begin error<=1;state<=COMPLETE;end
    endcase
  end

  // 准备数据只在对应阶段接收，异步复位由状态和有效资格统一处理。
  always_ff @(posedge clk) begin
    if (!rst_n) begin
    end else begin
      case (state)
        CALCULATE: begin
          range_dimension_saved <= range_dimension;
          range_padding_saved <= range_padding;
          multiply_low <= multiply_a[15:0] * multiply_b;
          multiply_high <= multiply_a[31:16] * multiply_b;
        end
        CAPTURE: begin
          case (phase)
            3'd6: output_y_in_range <= output_coordinate_in_range;
            3'd7: output_x_in_range <= output_coordinate_in_range;
            default: begin end
          endcase
        end
        RANGE_SELECT: begin
          range_base_q <= selected_base;
          range_bytes_q <= selected_bytes;
          range_bytes_overflow_q <= selected_bytes_overflow;
        end
        RANGE_ADD: begin
          range_end_q[7:0] <= range_end_low;
          range_end_q[32:8] <= range_end_high;
        end
        default: begin end
      endcase
    end
  end

  // 选择范围时先完成低字节求和，高位在下一状态使用已保存的进位。
  always_ff @(posedge clk) begin
    if (rst_n && state == RANGE_SELECT) begin
      {range_end_carry, range_end_low} <=
          {1'b0, selected_base[7:0]} + {1'b0, selected_bytes[7:0]};
    end
  end

  // 四个读取槽位复用检查阶段的完整末地址，未启用槽位保持零值。
  // 开始新配置、复位和错误完成均清零；调用方仅在检查成功后消费。
  always_ff @(posedge clk) begin
    if (!rst_n || (state == IDLE && start) || (state == COMPLETE && error)) begin
      for (int slot = 0; slot < 4; slot++) o_read_end[slot] <= '0;
    end else if (state == RANGE_COMPARE) begin
      case (range_index)
        3'd1: if (i_input_range || !spatial) o_read_end[0] <= range_end_q;
        3'd2: begin
          if (!i_input_range && depthwise) o_read_end[0] <= range_end_q;
          else if (!i_input_range && !spatial && (binary_vector || softmax_s8))
            o_read_end[1] <= range_end_q;
        end
        3'd3: if (!i_input_range && depthwise && cfg.bias_base != 0)
            o_read_end[1] <= range_end_q;
        3'd4: if (!i_input_range && depthwise) o_read_end[2] <= range_end_q;
        3'd5: if (!i_input_range && depthwise) o_read_end[3] <= range_end_q;
        default: begin end
      endcase
    end
  end
endmodule
