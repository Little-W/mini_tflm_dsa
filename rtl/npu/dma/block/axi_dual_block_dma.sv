// -----------------------------------------------------------------------------
// 模块文件: axi_dual_block_dma.sv
// 功能说明: 双通道 AXI 块 DMA 引擎（支持并行读写与 4KB 边界拆分）
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/dma/dma_register_buffer.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 两项寄存队列，输出数据与上下游容量信号均由寄存器直接提供。
// 连续发送时每拍可接收下一项；下游暂停后可额外保存一项完整数据。
module dma_register_buffer #(
    parameter int unsigned p_width = 1
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,
    input wire i_valid /* 上游待缓存的传输数据有效 */,
    output wire o_ready /* 寄存缓冲区可接收上游数据 */,
    input wire [p_width-1:0] i_data /* 上游提供的完整传输字段 */,
    output wire o_valid /* 缓冲区向下游提供有效传输 */,
    input wire i_ready /* 下游可接收当前缓存数据 */,
    output wire [p_width-1:0] o_data /* 当前向下游提供的完整传输字段 */
);
    // 两槽环形寄存队列：输入直连数据寄存器 D 端且 CE 仅依赖上游握手，
    // 消除 tail->head 反馈多路器与下游 i_ready 到 146-bit 数据寄存器的高扇出使能路径。
    logic valid_q, ready_q;
    logic wr_ptr_q, rd_ptr_q;
    logic [p_width-1:0] slot0_data_q, slot1_data_q;
    logic accept_input, accept_output;

    assign o_ready = ready_q;
    assign o_valid = valid_q;
    assign o_data = rd_ptr_q ? slot1_data_q : slot0_data_q;
    assign accept_input = i_valid && ready_q;
    assign accept_output = valid_q && i_ready;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_q  <= 1'b0;
            ready_q  <= 1'b1;
            wr_ptr_q <= 1'b0;
            rd_ptr_q <= 1'b0;
        end else begin
            if (accept_input) begin
                wr_ptr_q <= ~wr_ptr_q;
            end
            if (accept_output) begin
                rd_ptr_q <= ~rd_ptr_q;
            end
            case ({accept_input, accept_output})
                2'b10: begin
                    valid_q <= 1'b1;
                    ready_q <= !valid_q;
                end
                2'b01: begin
                    valid_q <= !ready_q;
                    ready_q <= 1'b1;
                end
                default: ;
            endcase
        end
    end

    // 数据槽寄存器无复位，仅由上游接收与写指针独立使能，切断 i_ready 反压扇出。
    always_ff @(posedge clk) begin
        if (accept_input && !wr_ptr_q) begin
            slot0_data_q <= i_data;
        end
        if (accept_input && wr_ptr_q) begin
            slot1_data_q <= i_data;
        end
    end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/block/axi_dual_block_dma.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 统一矩阵块与图像展开读取，保存命令归属并管理输入缓存、访问范围和 AXI 读写。
// 图像命令使用上游已寄存字段准备描述符，前端暂停接收时保存完整命令；
// 输出数据、行列位置和返回标签保持同周期，独立写通道支持同时读取与写回。

/* 统一矩阵块与图像展开读取，管理卷积缓存、访问范围及独立 AXI 写回。 */ module axi_dual_block_dma #(
    parameter int unsigned DATA_WIDTH   = 16,
    parameter int unsigned SIZE         = 16,
    parameter int unsigned BUS_WIDTH    = 32,
    parameter int unsigned DATA_LANES   = BUS_WIDTH / 8,
    parameter int unsigned REG_WIDTH    = 32,
    parameter int unsigned CACHE_BLOCKS = 4,
    parameter int unsigned DMA_MAX_BYTES = 256 * (BUS_WIDTH / 8),
    parameter int unsigned READ_OUTSTANDING = 4,
    parameter int unsigned WRITE_OUTSTANDING = READ_OUTSTANDING,
    parameter int unsigned RD_CONTEXT_DEPTH = 4,
    parameter int unsigned RD_TAG_WIDTH = 3,
    parameter int unsigned IM2COL_SIZE = SIZE,
    parameter int unsigned WINDOW_OUTSTANDING = 4,
    parameter int unsigned WINDOW_LANES = 4,
    parameter int unsigned CONV_CACHE_SETS = 128,
    parameter int unsigned CONV_CACHE_WAYS = 2,
    parameter int unsigned CONV_LINE_BYTES = 16,
    parameter bit p_prepared_image_columns = 1'b0,
    parameter bit p_s16_window_coalesce = 1'b0 // 合并十六位窗口的分段响应
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,
    input wire abort = 1'b0 /* 中止当前传输并清空未完成命令状态 */,

    // ---- Immutable job context; accepted only with all reads drained ----
    // Assert for every job, including GEMM (conv_enable=0). No read command may
    // be submitted on the same cycle. Existing non-Conv users may omit these.
    // Independent ordered window requests use destination tags and credits.
    input wire win_req_valid = 1'b0 /* 有序窗口读取请求有效 */,
    output wire win_req_ready /* 窗口队列可接收新请求 */,
    input wire [31:0] win_req_p0 = '0 /* 窗口请求的起始空间位置 */, win_req_q0 = '0 /* 窗口请求的归约起点 */,
    input wire [$clog2(IM2COL_SIZE+1)-1:0] win_req_cols = '0 /* 窗口请求的有效列数 */,
    input wire [1:0] win_req_tag = '0 /* 窗口响应目的端标签 */,
    output wire win_rsp_valid /* 窗口响应数据有效 */,
    input wire win_rsp_ready = 1'b1 /* 目的端可接收窗口响应 */,
    output wire [1:0] win_rsp_tag /* 窗口响应对应的目的端标签 */,
    output wire [$clog2(IM2COL_SIZE)-1:0] win_rsp_col /* 当前窗口响应的起始列号 */,
    output wire signed [15:0] win_rsp_data[WINDOW_LANES] /* 当前窗口响应各通道的有符号元素 */,
    output wire [WINDOW_LANES-1:0] win_rsp_mask /* 窗口响应各通道的有效标记 */,
    output wire win_rsp_last /* 当前窗口请求的最后一个响应拍 */,win_rsp_error /* 当前窗口请求发生读取错误 */,win_busy /* 窗口队列或窗口读取仍有未完成请求 */,

    input wire conv_cfg_valid = 1'b0 /* 卷积任务配置有效 */,
    output wire conv_cfg_ready /* 所有读请求完成后可接收新任务配置 */,
    input wire conv_enable = 1'b0 /* 启用当前任务的图像展开读取 */,
    input wire dma_range_enable = 1'b0 /* 启用 DMA 地址范围检查 */,
    input wire conv_im2col_pkg::conv_cfg_t conv_cfg = '0 /* 图像尺寸、卷积核、步长及填充等任务参数 */,
    input wire [31:0] conv_sched_r = 32'd0 /* 卷积调度的行复用块数 */,
    input wire [31:0] conv_sched_groups = 32'd0 /* 卷积调度的分组总数 */,
    input wire coord_hint_valid = 1'b0 /* 提前坐标候选有效 */,
    output wire coord_hint_ready /* 可以接收提前坐标候选 */,
    output wire coord_hint_ready_early /* 不包含全体取消条件的提前接收资格 */,
    input wire [15:0] coord_hint_id = '0 /* 提前候选事务编号 */,
    input wire [15:0] coord_hint_config = '0 /* 提前候选配置编号 */,
    input wire [31:0] coord_hint_p0 = '0 /* 提前候选输出位置 */,
    input wire [31:0] coord_hint_q0 = '0 /* 提前候选通道位置 */,
    input wire coord_final_valid = 1'b0 /* 完整候选描述符有效 */,
    output wire coord_final_ready /* 可以接收完整候选 */,
    input wire [15:0] coord_final_id = '0 /* 完整候选事务编号 */,
    input wire [15:0] coord_final_config = '0 /* 完整候选配置编号 */,
    input wire [191:0] coord_final_fields = '0 /* 完整候选描述符字段 */,
    input wire coord_cancel_valid = 1'b0 /* 指定候选已撤销 */,
    input wire [15:0] coord_cancel_id = '0 /* 撤销候选的事务编号 */,
    input wire [15:0] coord_cancel_config = '0 /* 撤销候选的配置编号 */,
    input wire coord_cancel_all = 1'b0 /* 清除全部候选 */,
    input wire [31:0] conv_range_base [4] /* 各允许访问区域的首字节地址 */,
    input wire [32:0] conv_range_end [4] /* 各允许访问区域的不包含末端地址 */,
    output wire conv_error /* 图像展开读取出现配置或传输错误 */, conv_busy /* 图像展开前端仍有活动请求 */,
    input wire [31:0] i_sp_fast_bytes = 32'd0 /* 图像展开直通本地 SRAM 有效字节容量 */,
    output wire o_sp_fast_rd_en /* 图像展开直通本地 SRAM 读使能 */,
    output wire [15:0] o_sp_fast_rd_addr /* 图像展开直通本地 SRAM 128 位字地址 */,
    input wire i_sp_fast_rd_gnt = 1'b0 /* 图像展开直通本地 SRAM 读授权 */,
    input wire [127:0] i_sp_fast_rd_data = 128'd0 /* 图像展开直通本地 SRAM 128 位读数据 */,

    // ---- Read block command ----
    // Im2col returns rows_to_read by IM2COL_SIZE signed-16 elements. Padding
    // and reduction tail are explicit zero; no extra transpose is performed.
    input wire rd_im2col = 1'b0 /* 块读取：选择图像展开读取 */,
    input wire rd_wide_im2col = 1'b0 /* 块读取：选择宽数据通道的图像展开读取 */,
    input wire [31:0] rd_p0 = 32'd0 /* 块读取：逻辑矩阵块的起始行坐标 */,
    input wire [31:0] rd_q0 = 32'd0 /* 块读取：逻辑矩阵块的归约起点 */,
    input wire [31:0] rd_group = 32'd0 /* 块读取：当前调度分组编号 */,
    input wire rd_start /* 块读取：启动本次块传输 */,
    input wire [RD_TAG_WIDTH-1:0]                 rd_tag = '0 /* 读命令携带的客户端标签 */,
    output wire rd_start_ready /* 读命令队列可接收新命令 */,
    output wire rd_resource_ready /* 当前读命令所需资源可用，配置握手单独控制 */,
    output wire [RD_TAG_WIDTH-1:0]                 rd_response_tag /* 当前读取数据对应的客户端标签 */,
    output wire [RD_TAG_WIDTH-1:0]                 rd_finish_tag /* 当前完成事件对应的客户端标签 */,
    input wire [           REG_WIDTH-1:0] rd_base_addr /* 块读取：本次传输的首字节地址 */,
    input wire [           REG_WIDTH-1:0] rd_row_stride /* 块读取：相邻传输行的字节步长 */,
    input wire [           REG_WIDTH-1:0] rd_rows_to_read /* 块读取：本次块传输的行数 */,
    input wire [           REG_WIDTH-1:0] rd_valid_cols /* 块读取：每行实际有效的元素数 */,
    input wire [$clog2(IM2COL_SIZE+1)-1:0] rd_image_columns = '0 /* 图像读取：上游同边沿保存的有效列数 */,
    input wire [                     7:0] rd_burst_len_m1 /* 块读取：每行突发传输拍数减一 */,
    input wire [((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0] rd_slot_id /* 块读取：读取结果写入的缓存槽号 */,
    input wire rd_use_16bits /* 块读取：输入元素采用16 位格式 */,
    input wire rd_bypass_guard = 1'b0,
    input wire signed [          DATA_WIDTH-1:0] rd_lhs_zp /* 块读取：输入元素的有符号零点 */,
    output wire rd_busy /* 块读取：块传输正在执行 */,
    output wire rd_done /* 块读取：本次块传输完成 */,
    output wire rd_finish_beat /* 当前接收数据拍结束一个读命令 */,

    // ---- Write block command ----
    input wire wr_start /* 块写入：启动本次块传输 */,
    input wire [           REG_WIDTH-1:0] wr_base_addr /* 块写入：本次传输的首字节地址 */,
    input wire [           REG_WIDTH-1:0] wr_row_stride /* 块写入：相邻传输行的字节步长 */,
    input wire [           REG_WIDTH-1:0] wr_rows_to_write /* 块写入：本次写入的行数 */,
    input wire [                     7:0] wr_burst_len_m1 /* 块写入：每行突发传输拍数减一 */,
    output wire wr_busy /* 块写入：块传输正在执行 */,
    output wire wr_done /* 块写入：本次块传输完成 */,

    // ---- Write data stream ----
    input wire [  BUS_WIDTH-1:0] src_wdata /* 来自写回客户端的总线数据 */,
    input wire [BUS_WIDTH/8-1:0] src_wmask /* 来自写回客户端的逐字节有效掩码 */,
    input wire src_wvalid /* 写回客户端提供有效数据拍 */,
    output wire src_wready /* 写引擎可接收当前数据拍 */,

    // ---- AXI4 master read address channel ----
    output wire m_axi_arvalid /* 存储侧 AXI：读地址请求有效 */,
    input wire m_axi_arready /* 存储侧 AXI：可接收读地址请求 */,
    output wire [  REG_WIDTH-1:0] m_axi_araddr /* 存储侧 AXI：读突发首字节地址 */,
    output wire [            7:0] m_axi_arlen /* 存储侧 AXI：读突发传输拍数减一 */,
    output wire [            2:0] m_axi_arsize /* 存储侧 AXI：每个读数据拍字节数的二进制对数 */,
    output wire [            1:0] m_axi_arburst /* 存储侧 AXI：读突发地址递增类型 */,

    // ---- AXI4 master read data channel ----
    input wire m_axi_rvalid /* 存储侧 AXI：读响应数据有效 */,
    output wire m_axi_rready /* 存储侧 AXI：可接收读响应数据 */,
    input wire [  BUS_WIDTH-1:0] m_axi_rdata /* 存储侧 AXI：读响应数据 */,
    input wire [            1:0] m_axi_rresp /* 存储侧 AXI：读响应状态码 */,
    input wire m_axi_rlast /* 存储侧 AXI：当前读突发的最后一个数据拍 */,

    // ---- AXI4 master write address channel ----
    output wire m_axi_awvalid /* 存储侧 AXI：写地址请求有效 */,
    input wire m_axi_awready /* 存储侧 AXI：可接收写地址请求 */,
    output wire [  REG_WIDTH-1:0] m_axi_awaddr /* 存储侧 AXI：写突发首字节地址 */,
    output wire [            7:0] m_axi_awlen /* 存储侧 AXI：写突发传输拍数减一 */,
    output wire [            2:0] m_axi_awsize /* 存储侧 AXI：每个写数据拍字节数的二进制对数 */,
    output wire [            1:0] m_axi_awburst /* 存储侧 AXI：写突发地址递增类型 */,

    // ---- AXI4 master write data channel ----
    output wire m_axi_wvalid /* 存储侧 AXI：写数据有效 */,
    input wire m_axi_wready /* 存储侧 AXI：可接收写数据 */,
    output wire [  BUS_WIDTH-1:0] m_axi_wdata /* 存储侧 AXI：待写入的总线数据 */,
    output wire [BUS_WIDTH/8-1:0] m_axi_wstrb /* 存储侧 AXI：写数据逐字节使能 */,
    output wire m_axi_wlast /* 存储侧 AXI：当前写突发的最后一个数据拍 */,

    // ---- AXI4 master write response channel ----
    input wire m_axi_bvalid /* 存储侧 AXI：写响应有效 */,
    output wire m_axi_bready /* 存储侧 AXI：可接收写响应 */,
    input wire [            1:0] m_axi_bresp /* 存储侧 AXI：写响应状态码 */,

    // ---- Read unpack output wire ----
    output wire [((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0] wr_slot /* 解包结果写入的缓存槽号 */,
    output wire [        $clog2(SIZE)-1:0] wr_row /* 解包结果在矩阵块内的行号 */,
    output wire [        $clog2(SIZE)-1:0] wr_col_base /* 解包结果首通道在矩阵块内的列号 */,
    output wire signed [          DATA_WIDTH-1:0] wr_data      [DATA_LANES] /* 解包后写入缓存的有符号元素数组 */,
    output wire wr_valid     [DATA_LANES] /* 解包结果各通道的写入有效标记 */,
    output wire wr_use_16bits /* 当前解包结果采用16 位格式 */,

    // ---- Raw read stream for quant/bias-like users ----
    output wire [   BUS_WIDTH-1:0] rd_raw_data /* 块读取：未经元素解包的总线读取数据 */,
    output wire rd_raw_valid /* 块读取：原始总线读取数据有效 */,

    output wire rd_error /* 块读取：本次块传输出现响应或范围错误 */,
    output wire wr_error /* 块写入：本次块传输出现响应或范围错误 */
);

  logic [ $clog2(SIZE)-1:0] wr_col_base_int;
  logic signed [ DATA_WIDTH-1:0] wr_data_int [DATA_LANES];
  logic [ $clog2(SIZE)-1:0] wr_row_int;
  logic [((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0] wr_slot_int;
  logic wr_use_16bits_int;
  logic wr_valid_int [DATA_LANES];
    localparam int LANES = BUS_WIDTH / 8;
    localparam int SLOT_W = (CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS);
    localparam int COL_W = $clog2(SIZE);
    localparam int CONV_CW = $clog2(IM2COL_SIZE);
    localparam int CONV_RW = $clog2(IM2COL_SIZE+1);
    localparam bit CONV_SUPPORTED = DATA_WIDTH >= 16 && (BUS_WIDTH == 32 || BUS_WIDTH == 64) &&
                                   REG_WIDTH == 32 && IM2COL_SIZE <= SIZE;

    logic job_conv, job_read_guard;
    logic cfg_fire;
    logic linear_start, linear_busy, linear_done, linear_finish, linear_error;
    logic linear_start_ready;
    logic [RD_TAG_WIDTH-1:0] linear_response_tag, linear_finish_tag, conv_tag_q;
    logic [SLOT_W-1:0] linear_slot;
    logic [COL_W-1:0] linear_row, linear_col;
    logic signed [DATA_WIDTH-1:0] linear_data [LANES];
    logic linear_valid [LANES];
    logic linear_use_16bits;

    logic linear_arvalid, linear_arready, linear_rvalid, linear_rready, linear_rlast, linear_ar_bypass_guard;
    logic [REG_WIDTH-1:0] linear_araddr;
    logic [BUS_WIDTH-1:0] linear_rdata;
    logic [7:0] linear_arlen;
    logic [2:0] linear_arsize;
    logic [1:0] linear_arburst, linear_rresp;
    logic linear_awvalid, linear_awready, linear_wvalid, linear_wready, linear_wlast;
    logic linear_bvalid, linear_bready, write_guard_idle;
    logic [REG_WIDTH-1:0] linear_awaddr;
    logic [7:0] linear_awlen;
    logic [2:0] linear_awsize;
    logic [1:0] linear_awburst, linear_bresp;
    logic [BUS_WIDTH-1:0] linear_wdata;
    logic [BUS_WIDTH/8-1:0] linear_wstrb;
    logic guard_arvalid, guard_arready, guard_rvalid, guard_rready, guard_rlast;
    logic [REG_WIDTH-1:0] guard_araddr;
    logic [BUS_WIDTH-1:0] guard_rdata;
    logic [7:0] guard_arlen;
    logic [2:0] guard_arsize;
    logic [1:0] guard_arburst, guard_rresp;
    logic guard_idle, mux_idle;

    logic fe_cfg_ready, fe_tile_ready, fe_wr_valid, fe_done, fe_tile_error, fe_wr_last;
    logic fe_error, fe_busy;
    // 两槽环形寄存队列：fe_data 直连双槽 D 端且 CE 仅由上游握手驱动，消除 128 位 skid->output 反馈多路器与反压 CE 扇出。
    logic fe_output_valid, fe_output_ready, fe_output_window, fe_output_last;
    logic fe_matrix_output_valid;
    logic fe_input_ready, fe_output_drained, fe_window_error;
    logic fe_buf_ready_q, fe_wr_ptr_q, fe_rd_ptr_q;
    logic [1:0] fe_slot_window_q;
    logic [SLOT_W-1:0] fe_slot0_slot, fe_slot1_slot;
    logic [CONV_CW-1:0] fe_slot0_row, fe_slot1_row, fe_slot0_col, fe_slot1_col;
    logic signed [15:0] fe_slot0_data [WINDOW_LANES];
    logic signed [15:0] fe_slot1_data [WINDOW_LANES];
    logic [WINDOW_LANES-1:0] fe_slot0_mask, fe_slot1_mask;
    logic fe_slot0_last, fe_slot1_last;
    logic [SLOT_W-1:0] fe_output_slot;
    logic [CONV_CW-1:0] fe_output_row, fe_output_col;
    logic signed [15:0] fe_output_data [WINDOW_LANES];
    logic [WINDOW_LANES-1:0] fe_output_mask;
    logic fe_skid_valid;

    logic [SLOT_W-1:0] fe_slot;
    logic [CONV_CW-1:0] fe_row, fe_col;
    logic signed [15:0] fe_data [WINDOW_LANES];
    logic [WINDOW_LANES-1:0] fe_mask;
    logic fe_arvalid, fe_arready, fe_rvalid, fe_rready, fe_rlast;
    logic [31:0] fe_araddr;
    logic [BUS_WIDTH-1:0] fe_rdata;
    logic [7:0] fe_arlen;
    logic [2:0] fe_arsize;
    logic [1:0] fe_arburst, fe_rresp;

    // 普通 im2col 描述符在接收边沿保存，下一边沿起由前端接收。
    // 描述符完成表示矩阵数据已返回，后台填充由 busy 持续记录至全部结束。
    logic conv_active, conv_pending, conv_finished, conv_command_error, conv_wide;
    logic conv_done_r, conv_done_error, descriptor_error, command_im2col;
    logic [31:0] p0_q, q0_q;
    logic [CONV_RW-1:0] rows_q, cols_q;
    logic [SLOT_W-1:0] slot_q;
    logic win_frontend_valid,win_frontend_active,win_frontend_rsp_ready,win_queue_req_ready;
    logic window_merge_input_ready,window_merge_valid,window_merge_last,window_merge_error;
    logic [CONV_CW-1:0] window_merge_col;
    logic signed [15:0] window_merge_data [WINDOW_LANES];
    logic [WINDOW_LANES-1:0] window_merge_mask;
    logic [31:0] win_frontend_p0,win_frontend_q0;
    logic [CONV_RW-1:0] win_frontend_cols;
    logic win_cols_valid;
    logic [CONV_CW-1:0] win_response_col;
    logic frontend_i_tile_valid;
    logic [31:0] frontend_i_tile_p0, frontend_i_tile_q0, frontend_i_tile_group;
    logic [CONV_RW-1:0] frontend_i_tile_rows, frontend_i_tile_cols;
    logic [SLOT_W-1:0] frontend_i_tile_slot;
    logic frontend_i_tile_narrow;
    logic image_command_valid, image_descriptor_valid, image_payload_select;
    logic [CONV_RW-1:0] image_columns;

    assign win_rsp_col=win_response_col;
    assign win_req_ready=win_queue_req_ready && !conv_cfg_valid && !rd_start;
    conv_window_queue #(.DEPTH(WINDOW_OUTSTANDING),.COL_W(CONV_CW),
        .WINDOW_LANES(WINDOW_LANES),.p_max_cols(IM2COL_SIZE),.p_frontend_outstanding(WINDOW_OUTSTANDING < 3 ? WINDOW_OUTSTANDING : 3)) u_window_queue (
        .clk,.rst_n,.configure(cfg_fire),
        .enable(CONV_SUPPORTED && job_conv && !conv_active && !conv_pending && !linear_busy && !fe_error),
        .req_valid(win_req_valid && !conv_cfg_valid && !rd_start),.req_ready(win_queue_req_ready),
        .req_p0(win_req_p0),.req_q0(win_req_q0),.req_cols(win_req_cols),.req_tag(win_req_tag),
        .rsp_valid(win_rsp_valid),.rsp_ready(win_rsp_ready),.rsp_tag(win_rsp_tag),
        .rsp_col(win_response_col),.rsp_data(win_rsp_data),.rsp_mask(win_rsp_mask),
        .rsp_last(win_rsp_last),.rsp_error(win_rsp_error),.busy(win_busy),
        .frontend_valid(win_frontend_valid),.frontend_active(win_frontend_active),.frontend_ready(fe_tile_ready),
        .frontend_p0(win_frontend_p0),.frontend_q0(win_frontend_q0),.frontend_cols(win_frontend_cols),
        .frontend_cols_valid(win_cols_valid),
        .frontend_rsp_valid(window_merge_valid),.frontend_rsp_ready(win_frontend_rsp_ready),
        .frontend_rsp_col(window_merge_col),.frontend_rsp_data(window_merge_data),.frontend_rsp_mask(window_merge_mask),
        .frontend_rsp_last(window_merge_last),.frontend_error(window_merge_error));
    // 十六位窗口跨缓存字时合并相邻输出，八位模式保留原传输时序。
    if (p_s16_window_coalesce) begin : g_s16_window_merge
        logic job_input_s16;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) job_input_s16 <= 1'b0;
            else if (cfg_fire) job_input_s16 <= conv_cfg.input_s16;
        end
        s16_window_coalesce #(.LANES(WINDOW_LANES),.COL_W(CONV_CW)) u_window_merge (
            .clk,.rst_n,.clear(cfg_fire),.input_s16(job_input_s16),
            .in_valid(fe_output_valid && fe_output_window),.in_ready(window_merge_input_ready),
            .in_col(fe_output_col),.in_data(fe_output_data),.in_mask(fe_output_mask),
            .in_last(fe_output_last),.in_error(fe_window_error),
            .out_valid(window_merge_valid),.out_ready(win_frontend_rsp_ready),.out_col(window_merge_col),
            .out_data(window_merge_data),.out_mask(window_merge_mask),.out_last(window_merge_last),
            .out_error(window_merge_error));
    end else begin : g_window_passthrough
        assign window_merge_input_ready=win_frontend_rsp_ready;
        assign window_merge_valid=fe_output_valid && fe_output_window;
        assign window_merge_col=fe_output_col;
        assign window_merge_data=fe_output_data;
        assign window_merge_mask=fe_output_mask;
        assign window_merge_last=fe_output_last;
        assign window_merge_error=fe_window_error;
    end
    logic accept_read, accept_linear, accept_image, image_start_ready, image_resource_ready;
    logic configuration_available_q;
    logic win_payload_select;
    assign rd_busy = linear_busy || conv_active || fe_busy || fe_output_valid || fe_skid_valid || win_busy || !guard_idle || !mux_idle;
    assign rd_done = linear_done || conv_done_r;
    // 线性命令保留最后返回拍的接收机会，图像命令在最后输出后完成。
    // 同一图像配置内可继续处理下一块，后台预取与下一块的读取重叠。
    assign rd_finish_beat = linear_finish || conv_done_r;
    assign image_resource_ready = !conv_active && !conv_pending &&
        (!linear_busy || linear_finish) && !win_busy && (!fe_busy || job_conv);
    assign image_start_ready = !conv_cfg_valid && image_resource_ready;
    // 切换至线性读取前，先排空图像前端及其物理读取通道。
    assign rd_resource_ready = rd_im2col ? image_resource_ready :
        (linear_start_ready && !conv_active && !conv_pending &&
         !fe_busy && !fe_output_valid && !win_busy && (!job_conv || (guard_idle && mux_idle)));
    assign rd_start_ready = !conv_cfg_valid && rd_resource_ready;
    assign accept_linear = rd_start && !abort && !rd_im2col && rd_start_ready;
    assign accept_image = rd_start && !abort && rd_im2col && image_start_ready;
    assign accept_read = accept_linear || accept_image;
    // 窗口归属与完成状态决定返回标签，选择保持无效周期的数据行为。
    assign rd_response_tag = (fe_matrix_output_valid || conv_done_r) ?
      conv_tag_q : linear_response_tag;
    assign rd_finish_tag = linear_finish ? linear_finish_tag : conv_tag_q;
    assign linear_start = accept_linear;
    // 普通描述符只在窗口队列为空时接收，等待前端期间禁止窗口入队。
    // 队列占用状态直接选择已准备字段，最终返回周期只控制该项是否有效。
    assign win_payload_select=win_busy;
    // 上游命令字段已经寄存，接收图像命令时可同时进入前端描述符准备阶段。
    // 前端暂停期间继续保存完整字段，后续接收读取保存项；窗口请求保持独立顺序。
    assign image_command_valid = CONV_SUPPORTED && job_conv && !fe_error &&
        rd_rows_to_read != 0 && rd_rows_to_read <= REG_WIDTH'(IM2COL_SIZE);
    assign image_descriptor_valid = 1'b0;
    assign image_payload_select = 1'b0;
    // 上游命令寄存器同时保存图像列数，描述符入口直接使用完整结果。
    if (p_prepared_image_columns) begin : g_prepared_image_columns
        assign image_columns = rd_image_columns;
    end else begin : g_direct_image_columns
        assign image_columns = (rd_valid_cols > 0 && rd_valid_cols <= REG_WIDTH'(IM2COL_SIZE)) ?
            CONV_RW'(rd_valid_cols) : CONV_RW'(IM2COL_SIZE);
    end
    // 图像描述符始终经 conv_pending 寄存一级后进入前端，断开 ia_loader -> ext_dma_start -> im2col 跨模块路径。
    assign frontend_i_tile_valid = conv_pending || win_frontend_valid;
    assign frontend_i_tile_p0 = win_payload_select ? win_frontend_p0 : p0_q;
    assign frontend_i_tile_q0 = win_payload_select ? win_frontend_q0 : q0_q;
    assign frontend_i_tile_rows = win_payload_select ? CONV_RW'(1) : rows_q;
    assign frontend_i_tile_cols = win_payload_select ?
        (win_cols_valid ? CONV_RW'(win_frontend_cols) : CONV_RW'(IM2COL_SIZE+1)) : cols_q;
    assign frontend_i_tile_slot = slot_q;
    assign frontend_i_tile_group = 32'd0;
    assign frontend_i_tile_narrow = !win_payload_select && !conv_wide;
    assign rd_error = linear_done ? linear_error :
                      conv_done_r ? conv_done_error :
                      command_im2col ? (conv_command_error || fe_error) : linear_error;
    // 读通道完全排空后保存配置接收资格；新工作接收时立即清除。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) configuration_available_q <= 1'b0;
        else if (cfg_fire || accept_read || (win_req_valid && win_req_ready))
            configuration_available_q <= 1'b0;
        else configuration_available_q <= !rd_busy && !rd_done && fe_cfg_ready;
    end
    assign conv_cfg_ready = configuration_available_q;
    assign cfg_fire = conv_cfg_valid && conv_cfg_ready;
`ifdef NPU_SIM_ASSERT
    always @(posedge clk) if (rst_n && conv_cfg_ready)
        assert(!rd_busy && !rd_done && fe_cfg_ready);
`endif
    assign conv_error = descriptor_error || (job_conv && fe_error);
    assign conv_busy = conv_active || fe_busy || fe_output_valid || fe_skid_valid || win_busy;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            job_conv <= 1'b0; job_read_guard <= 1'b0; conv_active <= 1'b0; conv_pending <= 1'b0;
            conv_finished <= 1'b0; conv_command_error <= 1'b0;
            conv_done_r <= 1'b0;
            descriptor_error <= 1'b0; command_im2col <= 1'b0;
        end else begin
            conv_done_r <= 1'b0;
            if (cfg_fire) begin
                job_conv <= conv_enable && CONV_SUPPORTED;
                // 读取保护和请求复用共用已保存的模式条件，返回路径直接使用寄存位。
                job_read_guard <= (conv_enable && CONV_SUPPORTED) || dma_range_enable;
                descriptor_error <= conv_enable && !CONV_SUPPORTED;
                conv_command_error <= 1'b0;
            end
            if (accept_read) begin
                command_im2col <= rd_im2col;
            end
            if (accept_image) begin
                conv_active <= 1'b1;
                if (!image_command_valid) begin
                    conv_pending <= 1'b0; conv_finished <= 1'b1;
                    conv_command_error <= 1'b1; descriptor_error <= 1'b1;
                end else begin
                    conv_pending <= 1'b1; conv_finished <= 1'b0;
                    conv_command_error <= 1'b0;
                end
            end
            if (conv_pending && fe_tile_ready) conv_pending <= 1'b0;
            if (conv_active && (fe_done || fe_tile_error || fe_error)) begin
                conv_finished <= 1'b1;
                conv_command_error <= conv_command_error || fe_tile_error || fe_error;
            end
            if (conv_active && fe_output_drained &&
                (conv_finished || fe_done || fe_tile_error || fe_error)) begin
                conv_active <= 1'b0; conv_pending <= 1'b0; conv_finished <= 1'b0;
                conv_done_r <= 1'b1;
            end
        end
    end

    // 图像描述符载荷与完成错误寄存器在使能边沿写入，无复位以压缩控制集。
    always_ff @(posedge clk) begin
        if (accept_image) begin
            conv_wide <= rd_wide_im2col && DATA_LANES >= WINDOW_LANES;
            conv_tag_q <= rd_tag;
            p0_q <= rd_p0; q0_q <= rd_q0;
            rows_q <= CONV_RW'(rd_rows_to_read); slot_q <= rd_slot_id;
            cols_q <= image_columns;
        end
        if (conv_active && fe_output_drained &&
            (conv_finished || fe_done || fe_tile_error || fe_error)) begin
            conv_done_error <= conv_command_error || fe_error || fe_tile_error;
        end
    end

    // 图像输出采用两槽环形寄存队列，普通矩阵和独立窗口共用该寄存边界。
    // fe_input_ready 直接由 fe_buf_ready_q 提供，切断 window_merge -> im2col 反压组合路径与 128 位 skid 多路器。
    wire fe_accept_in = fe_wr_valid && fe_buf_ready_q;
    wire fe_accept_out = fe_output_valid && fe_output_ready;
    assign fe_output_ready = !fe_output_window || window_merge_input_ready;
    assign fe_input_ready = fe_buf_ready_q;
    assign fe_skid_valid = fe_output_valid && !fe_buf_ready_q;
    assign fe_output_drained = (!fe_output_valid || fe_output_ready) && fe_buf_ready_q;
    // 已保存的数据先完成发送，随后窗口队列按描述符顺序返回终止错误。
    assign fe_window_error = (fe_error || fe_tile_error) && !fe_output_valid;

    // 头寄存器 fe_slot0 直出 + fe_slot1 作为 1 槽 skid 缓冲，彻底消除 fe_rd_ptr_q 到 kernel_loader 的 141 扇出组合多路器。
    assign fe_output_slot = fe_slot0_slot;
    assign fe_output_row  = fe_slot0_row;
    assign fe_output_col  = fe_slot0_col;
    assign fe_output_mask = fe_slot0_mask;
    assign fe_output_last = fe_slot0_last;
    for (genvar fl = 0; fl < WINDOW_LANES; fl++) begin : g_fe_out_data
        assign fe_output_data[fl] = fe_slot0_data[fl];
    end

    wire fe_out_free            = !fe_output_valid || fe_accept_out;
    wire fe_load_head_from_skid = fe_out_free && !fe_buf_ready_q;
    wire fe_load_head_from_in   = fe_out_free && fe_buf_ready_q && fe_accept_in;
    wire fe_load_skid_from_in   = !fe_out_free && fe_accept_in;
    wire unused_fe_ptrs         = fe_wr_ptr_q ^ fe_rd_ptr_q ^ fe_slot_window_q[0];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fe_output_valid <= 1'b0;
            fe_buf_ready_q <= 1'b1;
            fe_wr_ptr_q <= 1'b0;
            fe_rd_ptr_q <= 1'b0;
            fe_slot_window_q <= 2'b00;
            fe_output_window <= 1'b0;
            fe_matrix_output_valid <= 1'b0;
        end else begin
            if (fe_load_head_from_skid) begin
                fe_output_valid <= 1'b1;
                fe_buf_ready_q <= 1'b1;
                fe_output_window <= fe_slot_window_q[1];
                fe_matrix_output_valid <= !fe_slot_window_q[1];
            end else if (fe_load_head_from_in) begin
                fe_output_valid <= 1'b1;
                fe_buf_ready_q <= 1'b1;
                fe_output_window <= win_frontend_active;
                fe_matrix_output_valid <= !win_frontend_active;
            end else if (fe_out_free) begin
                fe_output_valid <= 1'b0;
                fe_buf_ready_q <= 1'b1;
                fe_matrix_output_valid <= 1'b0;
            end else if (fe_load_skid_from_in) begin
                fe_buf_ready_q <= 1'b0;
                fe_slot_window_q[1] <= win_frontend_active;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (fe_load_head_from_skid) begin
            fe_slot0_slot <= fe_slot1_slot;
            fe_slot0_row  <= fe_slot1_row;
            fe_slot0_col  <= fe_slot1_col;
            fe_slot0_mask <= fe_slot1_mask;
            fe_slot0_last <= fe_slot1_last;
            for (int lane = 0; lane < WINDOW_LANES; lane++) begin
                fe_slot0_data[lane] <= fe_slot1_data[lane];
            end
        end else if (fe_load_head_from_in) begin
            fe_slot0_slot <= fe_slot;
            fe_slot0_row  <= fe_row;
            fe_slot0_col  <= fe_col;
            fe_slot0_mask <= fe_mask;
            fe_slot0_last <= fe_wr_last;
            for (int lane = 0; lane < WINDOW_LANES; lane++) begin
                fe_slot0_data[lane] <= fe_data[lane];
            end
        end
        if (fe_load_skid_from_in) begin
            fe_slot1_slot <= fe_slot;
            fe_slot1_row  <= fe_row;
            fe_slot1_col  <= fe_col;
            fe_slot1_mask <= fe_mask;
            fe_slot1_last <= fe_wr_last;
            for (int lane = 0; lane < WINDOW_LANES; lane++) begin
                fe_slot1_data[lane] <= fe_data[lane];
            end
        end
    end

    // 线性读取的末次输出与图像输出均由各自有效信号选择。
    always_comb begin
        wr_slot_int = linear_slot; wr_row_int = linear_row; wr_col_base_int = linear_col;
        if (conv_done_r) wr_slot_int = slot_q;
        wr_use_16bits_int = linear_use_16bits;
        // 线性 DMA 维持外部总线宽度，窗口命中可向矩阵端返回更多元素。
        for (int i=0; i<DATA_LANES; i++) begin
            wr_data_int[i] = '0; wr_valid_int[i] = 1'b0;
            if (i<LANES) begin
                wr_data_int[i] = linear_data[i]; wr_valid_int[i] = linear_valid[i];
            end
        end
        if (fe_matrix_output_valid) begin
            wr_slot_int = fe_output_slot; wr_row_int = COL_W'(fe_output_row); wr_col_base_int = COL_W'(fe_output_col);
            wr_use_16bits_int = 1'b1;
            for (int i=0; i<DATA_LANES; i++) begin
                wr_data_int[i] = '0; wr_valid_int[i] = 1'b0;
                if (i<WINDOW_LANES) begin
                    wr_data_int[i] = DATA_WIDTH'($signed(fe_output_data[i]));
                    wr_valid_int[i] = fe_output_mask[i];
                end
            end
        end
    end

    axi_linear_block_dma #(
        .DMA_MAX_BYTES(DMA_MAX_BYTES),
        .DATA_WIDTH(DATA_WIDTH), .SIZE(SIZE), .BUS_WIDTH(BUS_WIDTH),
        .REG_WIDTH(REG_WIDTH), .CACHE_BLOCKS(CACHE_BLOCKS),
        .READ_OUTSTANDING(READ_OUTSTANDING), .WRITE_OUTSTANDING(WRITE_OUTSTANDING),
        .RD_CONTEXT_DEPTH(RD_CONTEXT_DEPTH), .RD_TAG_WIDTH(RD_TAG_WIDTH)
    ) u_linear (
        .clk, .rst_n, .abort, .rd_start(linear_start),
        .rd_tag, .rd_start_ready(linear_start_ready),
        .rd_response_tag(linear_response_tag), .rd_finish_tag(linear_finish_tag),
        .rd_base_addr, .rd_row_stride, .rd_rows_to_read, .rd_valid_cols,
        .rd_burst_len_m1, .rd_slot_id, .rd_use_16bits, .rd_bypass_guard, .rd_lhs_zp,
        .rd_busy(linear_busy), .rd_done(linear_done), .rd_finish_beat(linear_finish),
        .rd_error(linear_error),
        .wr_start, .wr_base_addr, .wr_row_stride, .wr_rows_to_write,
        .wr_burst_len_m1, .wr_busy, .wr_done, .wr_error,
        .src_wdata, .src_wmask, .src_wvalid, .src_wready,
        .m_axi_arvalid(linear_arvalid), .m_axi_arready(linear_arready),
        .m_axi_ar_bypass_guard(linear_ar_bypass_guard), .m_axi_araddr(linear_araddr), .m_axi_arlen(linear_arlen),
        .m_axi_arsize(linear_arsize), .m_axi_arburst(linear_arburst),
        .m_axi_rvalid(linear_rvalid), .m_axi_rready(linear_rready),
        .m_axi_rdata(linear_rdata), .m_axi_rresp(linear_rresp), .m_axi_rlast(linear_rlast),
        .m_axi_awvalid(linear_awvalid), .m_axi_awready(linear_awready),
        .m_axi_awaddr(linear_awaddr), .m_axi_awlen(linear_awlen),
        .m_axi_awsize(linear_awsize), .m_axi_awburst(linear_awburst),
        .m_axi_wvalid(linear_wvalid), .m_axi_wready(linear_wready),
        .m_axi_wdata(linear_wdata), .m_axi_wstrb(linear_wstrb), .m_axi_wlast(linear_wlast),
        .m_axi_bvalid(linear_bvalid), .m_axi_bready(linear_bready), .m_axi_bresp(linear_bresp),
        .wr_slot(linear_slot), .wr_row(linear_row), .wr_col_base(linear_col),
        .wr_data(linear_data), .wr_valid(linear_valid), .wr_use_16bits(linear_use_16bits),
        .rd_raw_data, .rd_raw_valid
    );

    logic buffered_wvalid, buffered_wready, buffered_wlast;
    logic [BUS_WIDTH-1:0] buffered_wdata;
    logic [BUS_WIDTH/8-1:0] buffered_wstrb;
    logic write_guard_core_idle;

    // 写数据和字节使能一起保存，源端就绪只由本地寄存容量决定。
    dma_register_buffer #(.p_width(BUS_WIDTH+BUS_WIDTH/8+1)) u_write_data_buffer (
        .clk, .rst_n,
        .i_valid(linear_wvalid), .o_ready(linear_wready),
        .i_data({linear_wdata,linear_wstrb,linear_wlast}),
        .o_valid(buffered_wvalid), .i_ready(buffered_wready),
        .o_data({buffered_wdata,buffered_wstrb,buffered_wlast})
    );
    // u_linear 已内置 4 KiB 写分段与地址对齐，移除冗余 u_write_guard，直连写通道并保留 u_write_data_buffer。
    assign write_guard_core_idle = 1'b1;
    assign write_guard_idle = write_guard_core_idle && !buffered_wvalid;

    assign m_axi_awvalid   = linear_awvalid;
    assign linear_awready  = m_axi_awready;
    assign m_axi_awaddr    = linear_awaddr;
    assign m_axi_awlen     = linear_awlen;
    assign m_axi_awsize    = linear_awsize;
    assign m_axi_awburst   = linear_awburst;

    assign m_axi_wvalid    = buffered_wvalid;
    assign buffered_wready = m_axi_wready;
    assign m_axi_wdata     = buffered_wdata;
    assign m_axi_wstrb     = buffered_wstrb;
    assign m_axi_wlast     = buffered_wlast;

    assign linear_bvalid   = m_axi_bvalid;
    assign m_axi_bready    = linear_bready;
    assign linear_bresp    = m_axi_bresp;

    generate if (CONV_SUPPORTED) begin : g_im2col
        conv_im2col_frontend #(
            .BUS_WIDTH(BUS_WIDTH),.DMA_MAX_BYTES(DMA_MAX_BYTES),
            .SIZE(IM2COL_SIZE), .SLOT_W(SLOT_W), .LANES(WINDOW_LANES),
            .CACHE_SETS(CONV_CACHE_SETS), .CACHE_WAYS(CONV_CACHE_WAYS),
            .LINE_BYTES(CONV_LINE_BYTES),
            // 描述符准备和行地址各自保存，提交阶段共用坐标与地址运算。
            .REGISTER_DESCRIPTOR(1'b1),
            .REGISTER_ROW_ADDRESS(1'b1),
            .REGISTER_CACHE_REQUEST(1'b1),
            // 两项响应缓冲分别保存需求与返回数据，隔开命中判断和数据消费。
            .CACHE_RESPONSE_DEPTH(2)
        ) u_frontend (
            .clk, .rst_n, .cfg_valid(cfg_fire && conv_enable), .cfg_ready(fe_cfg_ready),
            .cfg(conv_cfg), .cfg_sched_r(conv_sched_r), .cfg_sched_groups(conv_sched_groups),
            .coord_hint_valid, .coord_hint_ready, .coord_hint_ready_early, .coord_hint_id, .coord_hint_config,
            .coord_hint_p0, .coord_hint_q0, .coord_final_valid, .coord_final_ready,
            .coord_final_id, .coord_final_config, .coord_final_fields,
            .coord_cancel_valid, .coord_cancel_id, .coord_cancel_config, .coord_cancel_all,
            .tile_valid(frontend_i_tile_valid), .tile_ready(fe_tile_ready),
            .tile_p0(frontend_i_tile_p0), .tile_q0(frontend_i_tile_q0),
            .tile_rows(frontend_i_tile_rows), .tile_cols(frontend_i_tile_cols),
            .tile_slot(frontend_i_tile_slot), .tile_group(frontend_i_tile_group),
            .tile_narrow(frontend_i_tile_narrow),
            .wr_valid(fe_wr_valid), .wr_ready(fe_input_ready), .wr_slot(fe_slot),
            .wr_row(fe_row), .wr_col(fe_col), .wr_data(fe_data), .wr_mask(fe_mask),
            .tile_done(fe_done), .tile_error(fe_tile_error), .error(fe_error), .busy(fe_busy), .wr_last(fe_wr_last),
            .arvalid(fe_arvalid), .arready(fe_arready), .araddr(fe_araddr), .arlen(fe_arlen),
            .arsize(fe_arsize), .arburst(fe_arburst), .rvalid(fe_rvalid), .rready(fe_rready),
            .rdata(fe_rdata), .rresp(fe_rresp), .rlast(fe_rlast),
            .i_sp_fast_bytes(i_sp_fast_bytes),
            .o_sp_fast_rd_en(o_sp_fast_rd_en),
            .o_sp_fast_rd_addr(o_sp_fast_rd_addr),
            .i_sp_fast_rd_gnt(i_sp_fast_rd_gnt),
            .i_sp_fast_rd_data(i_sp_fast_rd_data)
        );
        // Conv's ordinary matrix reads also need allocation-tail clipping.
        // The im2col span reader already emits exact legal byte/word transfers.
        logic read_mux_i_arvalid, read_mux_o_arvalid;
        logic buffered_arvalid, buffered_arready, read_guard_core_idle;
        logic [REG_WIDTH-1:0] buffered_araddr;
        logic [7:0] buffered_arlen;
        logic [2:0] buffered_arsize;
        logic [1:0] buffered_arburst;
        logic buffered_ar_bypass_guard;

        // 完整读地址先进入寄存队列，分配范围和页边界检查从寄存输出开始。
        dma_register_buffer #(.p_width(REG_WIDTH+14)) u_read_address_buffer (
            .clk, .rst_n,
            .i_valid(linear_arvalid), .o_ready(linear_arready),
            .i_data({linear_ar_bypass_guard,linear_araddr,linear_arlen,linear_arsize,linear_arburst}),
            .o_valid(buffered_arvalid), .i_ready(buffered_arready),
            .o_data({buffered_ar_bypass_guard,buffered_araddr,buffered_arlen,buffered_arsize,buffered_arburst})
        );
        assign guard_idle = read_guard_core_idle && !buffered_arvalid;

        conv_axi_read_guard #(.ADDR_W(REG_WIDTH), .DATA_W(BUS_WIDTH),
            .SPLIT_GEMM_4K(1'b1), .READ_OUTSTANDING(READ_OUTSTANDING)) u_read_guard (
            .clk, .rst_n, .enable(job_read_guard), .cfg_valid(cfg_fire),
            .cfg_base(conv_range_base), .cfg_end(conv_range_end),
            .s_arvalid(buffered_arvalid), .s_arready(buffered_arready),
            .s_bypass_guard(buffered_ar_bypass_guard),
            .s_araddr(buffered_araddr), .s_arlen(buffered_arlen),
            .s_arsize(buffered_arsize), .s_arburst(buffered_arburst),
            .s_rvalid(linear_rvalid), .s_rready(linear_rready),
            .s_rdata(linear_rdata), .s_rresp(linear_rresp), .s_rlast(linear_rlast),
            .m_arvalid(guard_arvalid), .o_arb_arvalid(read_mux_i_arvalid), .m_arready(guard_arready),
            .m_araddr(guard_araddr), .m_arlen(guard_arlen),
            .m_arsize(guard_arsize), .m_arburst(guard_arburst),
            .m_rvalid(guard_rvalid), .m_rready(guard_rready),
            .m_rdata(guard_rdata), .m_rresp(guard_rresp), .m_rlast(guard_rlast),
            .idle(read_guard_core_idle)
        );
        // 保护模式的请求参与通道仲裁，直通模式的地址有效信号直接送往总线。
        assign m_axi_arvalid = job_read_guard ? read_mux_o_arvalid : guard_arvalid;
        conv_axi_read_mux #(.ADDR_W(REG_WIDTH), .DATA_W(BUS_WIDTH)) u_read_mux (
            .clk, .rst_n, .enable(job_read_guard),
            .a_arvalid(read_mux_i_arvalid), .a_arready(guard_arready),
            .a_araddr(guard_araddr), .a_arlen(guard_arlen),
            .a_arsize(guard_arsize), .a_arburst(guard_arburst),
            .a_rvalid(guard_rvalid), .a_rready(guard_rready),
            .a_rdata(guard_rdata), .a_rresp(guard_rresp), .a_rlast(guard_rlast),
            .b_arvalid(fe_arvalid), .b_arready(fe_arready),
            .b_araddr(fe_araddr), .b_arlen(fe_arlen), .b_arsize(fe_arsize), .b_arburst(fe_arburst),
            .b_rvalid(fe_rvalid), .b_rready(fe_rready),
            .b_rdata(fe_rdata), .b_rresp(fe_rresp), .b_rlast(fe_rlast),
            .m_arvalid(read_mux_o_arvalid), .m_arready(m_axi_arready),
            .m_araddr(m_axi_araddr), .m_arlen(m_axi_arlen),
            .m_arsize(m_axi_arsize), .m_arburst(m_axi_arburst),
            .m_rvalid(m_axi_rvalid), .m_rready(m_axi_rready),
            .m_rdata(m_axi_rdata), .m_rresp(m_axi_rresp), .m_rlast(m_axi_rlast),
            .idle(mux_idle)
        );
    end else begin : g_linear_only
        assign o_sp_fast_rd_en = 1'b0; assign o_sp_fast_rd_addr = 16'd0;
        assign coord_hint_ready=1'b1; assign coord_hint_ready_early=1'b1; assign coord_final_ready=1'b1;
        assign fe_cfg_ready=1'b1; assign fe_tile_ready=1'b0;
        assign fe_wr_valid=1'b0; assign fe_wr_last=1'b0; assign fe_done=1'b0; assign fe_tile_error=1'b0;
        assign fe_error=1'b0; assign fe_busy=1'b0;
        assign fe_slot='0; assign fe_row='0; assign fe_col='0;
        assign fe_mask='0;
        for (genvar lane=0;lane<WINDOW_LANES;lane++) begin : g_empty_window_data
            assign fe_data[lane]='0;
        end
        assign guard_idle=1'b1; assign mux_idle=1'b1;
        assign guard_arvalid=linear_arvalid; assign linear_arready=guard_arready;
        assign guard_araddr=linear_araddr; assign guard_arlen=linear_arlen;
        assign guard_arsize=linear_arsize; assign guard_arburst=linear_arburst;
        assign linear_rvalid=guard_rvalid; assign guard_rready=linear_rready;
        assign linear_rdata=guard_rdata; assign linear_rresp=guard_rresp;
        assign linear_rlast=guard_rlast;
        assign m_axi_arvalid=guard_arvalid; assign guard_arready=m_axi_arready;
        assign m_axi_araddr=guard_araddr; assign m_axi_arlen=guard_arlen;
        assign m_axi_arsize=guard_arsize; assign m_axi_arburst=guard_arburst;
        assign guard_rvalid=m_axi_rvalid; assign m_axi_rready=guard_rready;
        assign guard_rdata=m_axi_rdata; assign guard_rresp=m_axi_rresp;
        assign guard_rlast=m_axi_rlast;
    end endgenerate

`ifdef NPU_SIM_ASSERT
    initial forever @(posedge clk) if (rst_n) begin
        if (cfg_fire) assert(!rd_start && !rd_busy && !win_busy)
            else $error("DMA job configuration requires all reads to complete");
        if (accept_read && rd_im2col) assert(!linear_busy || linear_finish)
            else $error("Image command requires ordinary reads to complete");
        if (fe_wr_valid) begin
            assert((conv_active && command_im2col) || win_frontend_active);
            assert(!(conv_active && win_frontend_active));
            for (int i=0; i<LANES; i++) assert(!linear_valid[i]);
        end
        if (fe_output_valid) begin
            assert(fe_output_window ? win_frontend_active : conv_active);
            assert(!conv_cfg_ready);
            if (!fe_output_window) begin
                for (int lane = 0; lane < LANES; lane++) assert(!linear_valid[lane]);
            end
        end
        if (conv_done_r) assert(!fe_output_valid || fe_output_window);
        assert(!(linear_done && conv_done_r));
        if (!wr_busy) assert(write_guard_idle);
        if (m_axi_awvalid && m_axi_awready)
            assert(({1'b0, m_axi_awaddr[11:0]} + ((13'(m_axi_awlen) + 13'd1) << m_axi_awsize)) <= 13'd4096)
                else $error("Linear DMA write burst crosses 4KB boundary");
    end
`endif

  assign wr_col_base = wr_col_base_int;
  assign wr_data = wr_data_int;
  assign wr_row = wr_row_int;
  assign wr_slot = wr_slot_int;
  assign wr_use_16bits = wr_use_16bits_int;
  assign wr_valid = wr_valid_int;
endmodule

`default_nettype wire
