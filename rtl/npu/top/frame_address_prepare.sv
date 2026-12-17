// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 保存一帧的三个地址表达式，依次复用一个乘加器，结果保持至接收。
module frame_address_prepare #(
    parameter int p_size = 16,
    parameter bit p_ready_mask_abort = 1'b1,
    parameter bit p_pipeline_products = 1'b1
) (
    input  wire logic clk, // 模块工作时钟。
    input  wire logic rst_n, // 低有效复位输入。
    input  wire logic i_start, // 提交当前帧的地址计算请求。
    input  wire logic i_abort, // 取消当前地址计算并清除结果有效状态。
    output wire o_start_rdy, // 能够接收新的帧地址请求。
    input  wire logic i_result_rdy, // 调用方接收本帧的三个地址结果。
    output wire o_result_vld, // 本帧的三个地址结果有效。
    input  wire logic [31:0] i_p0, // 当前帧在流式矩阵维度上的起始位置。
    input  wire logic [31:0] i_q0, // 当前帧的归约起始位置。
    input  wire logic [31:0] i_column, // 当前帧在驻留矩阵维度上的起始位置。
    input  wire logic [31:0] i_total_depth, // 矩阵任务的完整归约长度。
    input  wire logic [31:0] i_ia_base, // 流式输入操作数的字节基址。
    input  wire logic [31:0] i_ia_stride, // 流式输入操作数相邻行的字节间隔。
    input  wire logic i_ia_packed, // 流式输入操作数采用分块打包布局。
    input  wire logic i_ia_s16, // 流式输入元素占两个字节。
    input  wire logic [31:0] i_weight_base, // 驻留操作数的字节基址。
    input  wire logic [31:0] i_weight_stride, // 驻留操作数相邻列的字节间隔。
    input  wire logic i_weight_packed, // 驻留操作数采用分块打包布局。
    input  wire logic i_weight_s16, // 驻留操作数元素占两个字节。
    input  wire logic [31:0] i_dst_base, // 输出矩阵的字节基址。
    input  wire logic [31:0] i_dst_stride, // 输出矩阵相邻行的字节间隔。
    input  wire logic i_is_mode, // 输入驻留模式下交换输出地址的行列位置。
    input  wire logic i_output_s16, // 每个输出元素占两个字节。
    output wire [31:0] o_ia_base, // 计算完成的本帧流式输入字节地址。
    output wire [31:0] o_weight_base, // 计算完成的本帧驻留操作数字节地址。
    output wire [31:0] o_dst_base // 计算完成的本帧输出字节地址。
);
    //! 0. 地址上下文与运算状态
    //! -----------------------

  logic [31:0] o_ia_base_int;
  logic [31:0] o_weight_base_int;
  logic [31:0] o_dst_base_int;
  assign o_ia_base = o_ia_base_int;
  assign o_weight_base = o_weight_base_int;
  assign o_dst_base = o_dst_base_int;

    localparam int p_size_shift = $clog2(p_size);
    typedef enum logic [1:0] {IDLE, PRODUCT, FINISH, RESULT} state_t;
    state_t c_st, n_st;
    logic [1:0] operation, phase;
    logic start_fire, multiply_en;
    logic [31:0] depth_rounded;
    logic [31-p_size_shift:0] depth_tiles_next, depth_tiles_q;
    logic unused_depth_carry;
    logic [31:0] depth_round_i_size;
    logic [31:0] p0_q, q0_q, col_q;
    logic [31:0] ia_base_q, weight_base_q, dst_base_q;
    logic [31:0] ia_stride_q, weight_stride_q, dst_stride_q;
    logic ia_packed_q, ia_s16_q, weight_packed_q, weight_s16_q, is_mode_q, output_s16_q;
    logic [31:0] op_coord, op_raw_offset, op_packed_factor, op_packed_offset, op_stride;
    logic op_packed, op_s16;
    logic [31:0] selected_a, selected_b, selected_base, selected_offset;
    logic [31:0] addend;
    logic unused_addend_carry;
    logic addend_i_carry;
    logic [16:0] multiply_a, multiply_b;
    logic [31:0] accumulated;
    logic product_valid_q, execute_en, finish_capture;
    logic [1:0] execute_operation, execute_phase;
    logic [31:0] execute_product, execute_addend;
    logic [33:0] partial_product;
    logic [16:0] result_low;

    //! 1. 接收帧地址上下文
    //! -------------------

    assign start_fire = i_start && o_start_rdy && !i_abort;
    assign multiply_en = (c_st == PRODUCT) && !i_abort;

    // 分块计数保留三十二位回绕，直接使用原生加法映射快速进位链。
    assign depth_round_i_size  = 32'(p_size - 1);
    assign {unused_depth_carry, depth_rounded} = {1'b0, i_total_depth} + {1'b0, depth_round_i_size};
    assign depth_tiles_next = depth_rounded[31:p_size_shift];

    // 仅保存原始帧上下文，按当前 operation 共享单套分块移位与多路选择逻辑，削减输入端移位器与捕获寄存器。
    always_ff @(posedge clk) begin
        if (start_fire) begin
            p0_q            <= i_p0;
            q0_q            <= i_q0;
            col_q           <= i_column;
            depth_tiles_q   <= depth_tiles_next;
            ia_base_q       <= i_ia_base;
            weight_base_q   <= i_weight_base;
            dst_base_q      <= i_dst_base;
            ia_stride_q     <= i_ia_stride;
            weight_stride_q <= i_weight_stride;
            dst_stride_q    <= i_dst_stride;
            ia_packed_q     <= i_ia_packed;
            ia_s16_q        <= i_ia_s16;
            weight_packed_q <= i_weight_packed;
            weight_s16_q    <= i_weight_s16;
            is_mode_q       <= i_is_mode;
            output_s16_q    <= i_output_s16;
        end
    end

    // 每个地址共用一次基址加法及单套打包移位逻辑；乘法的高位乘高位项从第三十四位开始，无需进入地址低三十二位。
    always_comb begin
        op_coord      = p0_q;
        op_raw_offset = q0_q;
        op_stride     = ia_stride_q;
        selected_base = ia_base_q;
        op_packed     = ia_packed_q;
        op_s16        = ia_s16_q;
        case (operation)
            2'd1: begin
                op_coord      = col_q;
                op_raw_offset = q0_q;
                op_stride     = weight_stride_q;
                selected_base = weight_base_q;
                op_packed     = weight_packed_q;
                op_s16        = weight_s16_q;
            end
            2'd2: begin
                op_coord      = is_mode_q ? col_q : p0_q;
                op_raw_offset = is_mode_q ? p0_q  : col_q;
                op_stride     = dst_stride_q;
                selected_base = dst_base_q;
                op_packed     = 1'b0;
                op_s16        = output_s16_q;
            end
            default: begin end
        endcase
    end
    assign op_packed_factor = (op_coord >> p_size_shift) << (2*p_size_shift + int'(op_s16));
    assign op_packed_offset = ((q0_q >> p_size_shift) << (2*p_size_shift)) |
                              ((op_coord & 32'(p_size - 1)) << p_size_shift);
    assign selected_a       = op_packed ? op_packed_factor : op_coord;
    assign selected_b       = op_packed ? {{p_size_shift{1'b0}}, depth_tiles_q} : op_stride;
    assign selected_offset  = (op_packed ? op_packed_offset : op_raw_offset) << op_s16;
    // 直接使用原生 32-bit 加法计算基址与偏移之和。
    assign addend_i_carry = 1'b0;
    assign {unused_addend_carry, addend} = {1'b0, selected_base} + {1'b0, selected_offset};
    // 地址按模 2^32 计算，交叉项只贡献低十五位，乘数统一使用十七位无符号数。
    assign multiply_a = (phase == 2'd2) ? {2'b00, selected_a[31:17]} : selected_a[16:0];
    assign multiply_b = (phase == 2'd1) ? {2'b00, selected_b[31:17]} : selected_b[16:0];
    assign partial_product = multiply_a * multiply_b;
    assign finish_capture = (c_st == FINISH) && !product_valid_q;

    // 乘积可单独寄存，操作号、相位及基址加数随数据经过同一边沿。
    if (p_pipeline_products) begin : g_product_stage
        logic [31:0] product_q, addend_q;
        logic [1:0] operation_q, phase_q;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) product_valid_q <= 1'b0;
            else if (i_abort) product_valid_q <= 1'b0;
            else product_valid_q <= multiply_en;
        end
        always_ff @(posedge clk) begin
            if (multiply_en) begin
                product_q <= partial_product[31:0];
                operation_q <= operation;
                phase_q <= phase;
                if (phase == 2'd0) addend_q <= addend;
            end
        end
        assign execute_en = product_valid_q && !i_abort;
        assign execute_operation = operation_q;
        assign execute_phase = phase_q;
        assign execute_product = product_q;
        assign execute_addend = addend_q;
    end else begin : g_direct_product
        assign product_valid_q = 1'b0;
        assign execute_en = multiply_en;
        assign execute_operation = operation;
        assign execute_phase = phase;
        assign execute_product = partial_product[31:0];
        assign execute_addend = addend;
    end

    //! 2. 依次计算并保存地址
    //! ---------------------

    // 九个部分积连续发射；有效流水排空后保存最后地址，再等待结果接收。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            c_st <= IDLE;
        end else if (i_abort) begin
            c_st <= IDLE;
        end else begin
            c_st <= n_st;
        end
    end
    always_comb begin
        n_st = c_st;
        case (c_st)
            IDLE: begin
                if (start_fire) begin
                    n_st = PRODUCT;
                end
            end
            PRODUCT: begin
                if ((operation == 2'd2) && (phase == 2'd2)) begin
                    n_st = FINISH;
                end
            end
            FINISH: begin
                if (finish_capture) n_st = RESULT;
            end
            RESULT: begin
                if (i_result_rdy) begin
                    n_st = IDLE;
                end
            end
        endcase
    end

    // 相位零计算低段并加入基址，相位一加入首个交叉项，相位二加入另一个交叉项。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            operation <= 2'd0;
            phase <= 2'd0;
        end else if (i_abort || start_fire) begin
            operation <= 2'd0;
            phase <= 2'd0;
        end else if (multiply_en) begin
            if (phase == 2'd2) begin
                phase <= 2'd0;
                if (operation != 2'd2) begin
                    operation <= operation + 2'd1;
                end
            end else begin
                phase <= phase + 2'd1;
            end
        end
    end

    // 累加器只保存地址有效位；低段结果单独保留，交叉项使用逻辑右移后的高十五位。
    logic [31:0] feedback;
    logic [31:0] accumulated_next;
    assign feedback = (execute_phase == 2'd0) ? execute_addend :
        ((execute_phase == 2'd1) ? {17'd0, accumulated[31:17]} : accumulated);
    assign accumulated_next = execute_product + feedback;
    always_ff @(posedge clk) begin
        if (execute_en) accumulated <= accumulated_next;
    end

    // 低十七位在第二次乘加前保存；下一地址开始时收集上一地址的完整三十二位。
    always_ff @(posedge clk) begin
        if (!i_abort) begin
            if (execute_en && (execute_phase == 2'd1)) begin
                result_low <= accumulated[16:0];
            end
            if (execute_en && (execute_phase == 2'd0)) begin
                if (execute_operation == 2'd1) begin
                    o_ia_base_int <= {accumulated[14:0], result_low};
                end
                if (execute_operation == 2'd2) begin
                    o_weight_base_int <= {accumulated[14:0], result_low};
                end
            end
            if (finish_capture) begin
                o_dst_base_int <= {accumulated[14:0], result_low};
            end
        end
    end

    //! 3. 输出结果与接收状态
    //! ---------------------

    // 上层已检查中止条件时可直接读取空闲状态，内部接收始终检查中止信号。
    assign o_start_rdy = (c_st == IDLE) && (!p_ready_mask_abort || !i_abort);
    assign o_result_vld = (c_st == RESULT) && !i_abort;
endmodule

`default_nettype wire
