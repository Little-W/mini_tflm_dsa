// SPDX-License-Identifier: Apache-2.0
// 模块名称：axi_linear_block_dma
// 模块功能：AXI4 线性块传输 DMA 引擎，读通道与写通道独立并行工作。
//   - 读通道按序维护命令上下文队列，支持跨字对齐、行合并及 4 KiB 页边界拆分，
//     输出解包后的有符号张量元素流与原始总线数据流；
//   - 写通道接收上游数据流，处理非对齐字节移位、4 KiB 边界分段及中止后安全排空。
// 时钟与复位：单时钟域 `clk` 上升沿触发，同步低有效复位 `rst_n`。
// 关键时序优化：
//   1. 32 位地址更新路径采用 16+16 位进位选择加法结构，将进位链深度由 8 级压缩至 4 级；
//   2. 读命令末次 AR 判定（rd_issue_all_rows_q）与读响应前拍计数（rd_rsp_prev_beat_cnt）
//      寄存化，消除长控制锥与响应减一组合链；
//   3. 读规划 4 KiB 页边界检查改用低 8 位并行求和与低位补码计算；
//   4. 写命令/写数据通道直接寄存当前分段地址、页内偏移与剩余末拍数，消除实时地址加法与重复比较；
//   5. 多行连续合并节拍计算拆分为单拍快路径与两拍 8x8 部分积流水（`RD_ISSUE_MERGE_LO/HI`），
//      彻底消除 Vivado 150 MHz 实测关键路径（`rd_rows_to_read -> rd_merged_beats -> rd_plan_remaining_reg/D`）。
module axi_linear_block_dma #(
    parameter int unsigned DATA_WIDTH   = 16,
    parameter int unsigned SIZE         = 16,
    parameter int unsigned BUS_WIDTH    = 32,
    parameter int unsigned REG_WIDTH    = 32,
    parameter int unsigned CACHE_BLOCKS = 4,
    parameter int unsigned DMA_MAX_BYTES = 256 * (BUS_WIDTH / 8),
    parameter int unsigned READ_OUTSTANDING = 4,
    parameter int unsigned RD_CONTEXT_DEPTH = 4,
    parameter int unsigned RD_TAG_WIDTH = 3,
    parameter int unsigned WRITE_OUTSTANDING = READ_OUTSTANDING
) (
    input logic clk /* 工作时钟 */,
    input logic rst_n /* 低有效复位 */,
    input logic abort = 1'b0 /* 中止当前传输并清空未完成命令状态 */,

    // 块读取命令
    input  logic                                   rd_start /* 块读取：启动本次块传输 */,
    output logic                                   rd_start_ready /* 读命令队列可接收新命令 */,
    input  logic [RD_TAG_WIDTH-1:0]                 rd_tag = '0 /* 读命令携带的客户端标签 */,
    output logic [RD_TAG_WIDTH-1:0]                 rd_response_tag /* 当前读取数据对应的客户端标签 */,
    output logic [RD_TAG_WIDTH-1:0]                 rd_finish_tag /* 当前完成事件对应的客户端标签 */,
    input  logic                                   rd_linear_read_mode /* 块读取：启用逐行单拍读取模式 */,
    input  logic        [           REG_WIDTH-1:0] rd_base_addr /* 块读取：本次传输的首字节地址 */,
    input  logic        [           REG_WIDTH-1:0] rd_row_stride /* 块读取：相邻传输行的字节步长 */,
    input  logic        [           REG_WIDTH-1:0] rd_rows_to_read /* 块读取：本次块传输的行数 */,
    input  logic        [           REG_WIDTH-1:0] rd_valid_cols /* 块读取：每行实际有效的元素数 */,
    input  logic        [                     7:0] rd_burst_len_m1 /* 块读取：每行突发传输拍数减一 */,
    input  logic        [((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0] rd_slot_id /* 块读取：读取结果写入的缓存槽号 */,
    input  logic                                   rd_use_16bits /* 块读取：输入元素采用16 位格式 */,
    input  logic signed [           REG_WIDTH-1:0] rd_lhs_zp /* 块读取：输入元素的有符号零点 */,
    output logic                                   rd_busy /* 块读取：块传输正在执行 */,
    output logic                                   rd_done /* 块读取：本次块传输完成 */,
    output logic                                   rd_finish_beat /* 当前接收数据拍结束一个读命令 */,

    // 块写入命令
    input  logic                            wr_start /* 块写入：启动本次块传输 */,
    input  logic [           REG_WIDTH-1:0] wr_base_addr /* 块写入：本次传输的首字节地址 */,
    input  logic [           REG_WIDTH-1:0] wr_row_stride /* 块写入：相邻传输行的字节步长 */,
    input  logic [           REG_WIDTH-1:0] wr_rows_to_write /* 块写入：本次写入的行数 */,
    input  logic [                     7:0] wr_burst_len_m1 /* 块写入：每行突发传输拍数减一 */,
    output logic                            wr_busy /* 块写入：块传输正在执行 */,
    output logic                            wr_done /* 块写入：本次块传输完成 */,

    // 写入数据流
    input  logic [  BUS_WIDTH-1:0] src_wdata /* 来自写回客户端的总线数据 */,
    input  logic [BUS_WIDTH/8-1:0] src_wmask /* 来自写回客户端的逐字节有效掩码 */,
    input  logic                   src_wvalid /* 写回客户端提供有效数据拍 */,
    output logic                   src_wready /* 写引擎可接收当前数据拍 */,

    // AXI4 主设备读地址通道
    output logic                   m_axi_arvalid /* 存储侧 AXI：读地址请求有效 */,
    input  logic                   m_axi_arready /* 存储侧 AXI：可接收读地址请求 */,
    output logic [  REG_WIDTH-1:0] m_axi_araddr /* 存储侧 AXI：读突发首字节地址 */,
    output logic [            7:0] m_axi_arlen /* 存储侧 AXI：读突发传输拍数减一 */,
    output logic [            2:0] m_axi_arsize /* 存储侧 AXI：每个读数据拍字节数的二进制对数 */,
    output logic [            1:0] m_axi_arburst /* 存储侧 AXI：读突发地址递增类型 */,

    // AXI4 主设备读数据通道
    input  logic                   m_axi_rvalid /* 存储侧 AXI：读响应数据有效 */,
    output logic                   m_axi_rready /* 存储侧 AXI：可接收读响应数据 */,
    input  logic [  BUS_WIDTH-1:0] m_axi_rdata /* 存储侧 AXI：读响应数据 */,
    input  logic [            1:0] m_axi_rresp /* 存储侧 AXI：读响应状态码 */,
    input  logic                   m_axi_rlast /* 存储侧 AXI：当前读突发的最后一个数据拍 */,

    // AXI4 主设备写地址通道
    output logic                   m_axi_awvalid /* 存储侧 AXI：写地址请求有效 */,
    input  logic                   m_axi_awready /* 存储侧 AXI：可接收写地址请求 */,
    output logic [  REG_WIDTH-1:0] m_axi_awaddr /* 存储侧 AXI：写突发首字节地址 */,
    output logic [            7:0] m_axi_awlen /* 存储侧 AXI：写突发传输拍数减一 */,
    output logic [            2:0] m_axi_awsize /* 存储侧 AXI：每个写数据拍字节数的二进制对数 */,
    output logic [            1:0] m_axi_awburst /* 存储侧 AXI：写突发地址递增类型 */,

    // AXI4 主设备写数据通道
    output logic                   m_axi_wvalid /* 存储侧 AXI：写数据有效 */,
    input  logic                   m_axi_wready /* 存储侧 AXI：可接收写数据 */,
    output logic [  BUS_WIDTH-1:0] m_axi_wdata /* 存储侧 AXI：待写入的总线数据 */,
    output logic [BUS_WIDTH/8-1:0] m_axi_wstrb /* 存储侧 AXI：写数据逐字节使能 */,
    output logic                   m_axi_wlast /* 存储侧 AXI：当前写突发的最后一个数据拍 */,

    // AXI4 主设备写响应通道
    input  logic                   m_axi_bvalid /* 存储侧 AXI：写响应有效 */,
    output logic                   m_axi_bready /* 存储侧 AXI：可接收写响应 */,
    input  logic [            1:0] m_axi_bresp /* 存储侧 AXI：写响应状态码 */,

    // 读取数据解包输出
    output logic        [((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0] wr_slot /* 解包结果写入的缓存槽号 */,
    output logic        [        $clog2(SIZE)-1:0] wr_row /* 解包结果在矩阵块内的行号 */,
    output logic        [        $clog2(SIZE)-1:0] wr_col_base /* 解包结果首通道在矩阵块内的列号 */,
    output logic signed [          DATA_WIDTH-1:0] wr_data      [BUS_WIDTH/8] /* 解包后写入缓存的有符号元素数组 */,
    output logic                                   wr_valid     [BUS_WIDTH/8] /* 解包结果各通道的写入有效标记 */,
    output logic                                   wr_use_16bits /* 当前解包结果采用16 位格式 */,

    // 供量化参数和偏置使用的原始读取数据流
    output logic [   BUS_WIDTH-1:0] rd_raw_data /* 块读取：未经元素解包的总线读取数据 */,
    output logic                    rd_raw_valid /* 块读取：原始总线读取数据有效 */,
    output logic [$clog2(SIZE)-1:0] rd_raw_row /* 块读取：原始读取数据在块内的行号 */,
    output logic [$clog2(SIZE)-1:0] rd_raw_col_base /* 块读取：原始读取数据在块内的起始列号 */,

    output logic rd_error /* 块读取：本次块传输出现响应或范围错误 */,
    output logic wr_error /* 块写入：本次块传输出现响应或范围错误 */
);

    localparam int unsigned BYTE_PER_BEAT = BUS_WIDTH / 8;
    localparam int unsigned MAX_BURST_BEATS = DMA_MAX_BYTES / BYTE_PER_BEAT;
`ifdef NPU_SIM_ASSERT
    initial begin
        if (DMA_MAX_BYTES < BYTE_PER_BEAT || DMA_MAX_BYTES > 256 * BYTE_PER_BEAT ||
            DMA_MAX_BYTES % BYTE_PER_BEAT != 0 ||
            (DMA_MAX_BYTES & (DMA_MAX_BYTES - 1)) != 0 || MAX_BURST_BEATS > 256)
            $fatal(1, "DMA_MAX_BYTES must contain a power-of-two count of 1 through 256 complete AXI beats");
    end
`endif

    localparam int unsigned ELEM_PER_BEAT_S8 = BYTE_PER_BEAT;
    localparam int unsigned ELEM_PER_BEAT_S16 = BYTE_PER_BEAT >> 1;
    localparam int unsigned ADDR_LSB = $clog2(BYTE_PER_BEAT);
    localparam int unsigned AXI_SIZE_VALUE = $clog2(BYTE_PER_BEAT);
    localparam int unsigned RD_OUTS_MAX =
        (READ_OUTSTANDING < 1) ? 1 : READ_OUTSTANDING;
    localparam int unsigned RD_OUTS_W =
        (RD_OUTS_MAX < 2) ? 1 : $clog2(RD_OUTS_MAX + 1);
    localparam int unsigned WR_OUTS_MAX =
        (WRITE_OUTSTANDING < 1) ? 1 : WRITE_OUTSTANDING;
    localparam int unsigned WR_OUTS_W =
        (WR_OUTS_MAX < 2) ? 1 : $clog2(WR_OUTS_MAX + 1);
    localparam int unsigned ROW_CNT_W = (SIZE <= 1) ? 1 : $clog2(SIZE + 1);
    localparam int unsigned BEAT_CNT_W = 9;
    localparam bit SUPPORT_16BIT = (DATA_WIDTH > 8);
    typedef logic [ROW_CNT_W-1:0] row_count_t;
    // 分段输出描述符最多覆盖 16 个行块，共 256 行。
    localparam int unsigned WR_ROW_CNT_W = (ROW_CNT_W > 9) ? ROW_CNT_W : 9;
    typedef logic [WR_ROW_CNT_W-1:0] write_row_count_t;
    typedef logic [BEAT_CNT_W-1:0] beat_count_t;

    logic rd_arvalid_int;
    logic rd_finish_beat_int;
    wire rd_ar_hs = rd_arvalid_int && m_axi_arready;
    logic rd_r_hs;
    wire rd_r_last_hs = rd_r_hs && m_axi_rlast;
    wire wr_aw_hs = m_axi_awvalid && m_axi_awready;
    wire wr_w_hs  = m_axi_wvalid && m_axi_wready;
    wire wr_b_hs  = m_axi_bvalid && m_axi_bready;

    // ---------------------------------------------------------------------
    // 读取命令发送与按接收顺序排列的响应上下文。
    // ---------------------------------------------------------------------
    localparam int unsigned RD_CTX_DEPTH = (RD_CONTEXT_DEPTH < 1) ? 1 : RD_CONTEXT_DEPTH;
    localparam int unsigned RD_CTX_PTR_W = (RD_CTX_DEPTH <= 1) ? 1 : $clog2(RD_CTX_DEPTH);
    localparam int unsigned RD_CTX_CNT_W = $clog2(RD_CTX_DEPTH + 1);
    localparam int unsigned RD_SLOT_W = (CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS);
    typedef logic [RD_CTX_PTR_W-1:0] context_ptr_t;
    typedef logic [RD_CTX_CNT_W-1:0] context_count_t;
    localparam int unsigned COL_W = (SIZE <= 1) ? 1 : $clog2(SIZE);
    typedef struct packed {
        logic valid_cols_high_zero;
        logic [COL_W-1:0] valid_cols_low;
        logic [RD_SLOT_W-1:0] slot;
        logic use_16bits;
        logic signed [DATA_WIDTH-1:0] zp;
        logic [RD_TAG_WIDTH-1:0] tag;
    } response_context_t;
    typedef struct packed {
        logic [REG_WIDTH-1:0] base_addr;
        response_context_t response;
    } read_context_t;

    localparam int unsigned p_context_data_width = $bits(response_context_t) - RD_TAG_WIDTH;
    logic [RD_TAG_WIDTH-1:0] rd_context_tag_q [RD_CTX_DEPTH];
    typedef struct packed {
        logic [ADDR_LSB-1:0] base_off;
        logic [ADDR_LSB-1:0] stride_off;
        row_count_t rows_m1;
        beat_count_t last_beat;
        logic [7:0] blen;
        logic linear;
        logic beat_last;
        logic row_last;
    } next_ctrl_context_t;
    localparam int unsigned p_next_ctrl_width = $bits(next_ctrl_context_t);
    next_ctrl_context_t rd_incoming_ctrl, rd_nxt_ctx_ctrl;
    logic [0:0][RD_CTX_PTR_W-1:0] next_ctrl_i_rd_addr;
    logic [0:0][p_next_ctrl_width-1:0] next_ctrl_o_rd_data;
    logic context_storage_i_wr_en;
    logic [RD_CTX_PTR_W-1:0] context_storage_i_wr_addr;
    logic [p_context_data_width-1:0] context_storage_i_wr_data;
    logic [0:0] context_storage_i_wr_mask;
    logic [0:0] context_storage_i_rd_en;
    logic [0:0][RD_CTX_PTR_W-1:0] context_storage_i_rd_addr;
    logic [0:0][p_context_data_width-1:0] context_storage_o_rd_data;
    response_context_t rd_head;
    read_context_t rd_incoming;
    context_ptr_t rd_context_head, rd_context_tail;
    context_ptr_t rd_context_head_nxt, rd_context_tail_nxt;
    context_ptr_t rd_context_head_plus_one, rd_context_tail_plus_one;
    logic unused_context_head_carry, unused_context_tail_carry;
    context_count_t rd_context_count;
    context_count_t rd_context_increment, rd_context_decrement;
    logic rd_context_nonempty_q, rd_context_space_q;
    assign rd_r_hs = m_axi_rvalid && rd_context_nonempty_q;
    // 相邻计数并行计算，保存的资格与描述符计数在同一边沿更新。
    assign rd_context_increment = rd_context_count + context_count_t'(1);
    assign rd_context_decrement = rd_context_count - context_count_t'(1);
    logic rd_issue_active;
    logic [REG_WIDTH-1:0] rd_cfg_base_addr, rd_cfg_row_stride;
    row_count_t rd_cfg_rows;
    logic [7:0] rd_cfg_burst_len_m1;
    logic rd_cfg_linear_read;
    row_count_t rd_cmd_row_cnt;
    logic [REG_WIDTH-1:0] rd_cmd_row_addr;
    logic rd_arvalid_r;
    logic [REG_WIDTH-1:0] rd_araddr_r;
    logic [7:0] rd_arlen_r;
    logic [REG_WIDTH-1:0] rd_follow_addr;
    beat_count_t rd_follow_beats;
    logic [RD_OUTS_W-1:0] rd_outstanding_cnt;
    logic rd_outs_has_space_q;
    logic rd_pending_cmd_cross;

    row_count_t rd_rsp_row_cnt;
    logic [ADDR_LSB-1:0] rd_rsp_offset_q;
    logic [ADDR_LSB-1:0] rd_head_stride_off_q;
    logic rd_rsp_cross;
    logic [$clog2(SIZE)-1:0] rd_rsp_beat_cnt;
    logic [$clog2(SIZE)-1:0] rd_rsp_prev_beat_cnt;
    logic rd_rsp_first_beat_q;
    row_count_t rd_rsp_rows_rem;
    beat_count_t rd_rsp_beats_rem;
    logic [7:0] rd_head_blen_q;
    logic rd_head_linear_q;
    logic rd_rsp_row_last_q, rd_rsp_beat_last_q;
    logic [BUS_WIDTH-1:0] rd_rsp_prev_data, rd_rsp_data_r;
    row_count_t rd_rsp_row_r;
    logic [$clog2(SIZE)-1:0] rd_rsp_col_base_r;
    logic rd_rsp_valid_r;
    logic [RD_SLOT_W-1:0] rd_rsp_slot;
    logic rd_rsp_use_16bits;
    logic signed [DATA_WIDTH-1:0] rd_rsp_zp;
    logic [BYTE_PER_BEAT-1:0] rd_rsp_lane_in_data_r, rd_rsp_lane_in_data_comb;
    logic rd_done_r, rd_response_error, rd_completed_error;
    logic rd_rsp_done;
    wire rd_active = rd_context_nonempty_q;
    logic rd_issue_all_rows_q;
    logic rd_accept_issuer;
    wire rd_accept_start = rd_accept_issuer &&
        (rd_context_space_q || rd_finish_beat_int);
    wire rd_unaligned_mode = rd_cfg_base_addr[ADDR_LSB-1:0] != '0 ||
                             rd_cfg_row_stride[ADDR_LSB-1:0] != '0;
    wire [ADDR_LSB-1:0] rd_rsp_offset = rd_rsp_offset_q;
    // 当前行的跨字状态随地址保存，完成判断直接读取寄存化的末拍与末行标志。
    wire rd_rsp_emit = !rd_rsp_cross || !rd_rsp_first_beat_q;
    assign rd_rsp_done = rd_r_hs && rd_rsp_beat_last_q;
    assign rd_finish_beat_int = rd_r_hs && rd_rsp_beat_last_q && rd_rsp_row_last_q;
    assign rd_finish_beat = rd_finish_beat_int;
    wire rd_issue_last_ar = rd_ar_hs && rd_issue_all_rows_q;
    assign rd_accept_issuer = rd_start && !abort && (!rd_issue_active || rd_issue_last_ar);

    assign {unused_context_head_carry, rd_context_head_plus_one} =
        {1'b0, rd_context_head} + (RD_CTX_PTR_W+1)'(1);
    assign {unused_context_tail_carry, rd_context_tail_plus_one} =
        {1'b0, rd_context_tail} + (RD_CTX_PTR_W+1)'(1);
    assign rd_context_head_nxt = rd_context_head == context_ptr_t'(RD_CTX_DEPTH-1) ?
        '0 : rd_context_head_plus_one;
    assign rd_context_tail_nxt = rd_context_tail == context_ptr_t'(RD_CTX_DEPTH-1) ?
        '0 : rd_context_tail_plus_one;

    // 描述符数据采用异步读取，命令标签独立复位，保持原有接收和响应周期。
    assign context_storage_i_wr_en = rst_n && rd_accept_start;
    assign context_storage_i_wr_addr = rd_context_tail;
    assign context_storage_i_wr_data = rd_incoming.response[$bits(response_context_t)-1:RD_TAG_WIDTH];
    assign context_storage_i_wr_mask = 1'b1;
    assign context_storage_i_rd_en = 1'b1;
    assign context_storage_i_rd_addr[0] = rd_context_head;
    assign rd_head = {context_storage_o_rd_data[0], rd_context_tag_q[rd_context_head]};


    wire rd_in_cross = rd_base_addr[ADDR_LSB-1:0] != '0;
    wire beat_count_t rd_in_row_last_beat =
        (rd_linear_read_mode ? beat_count_t'(0) : beat_count_t'(rd_burst_len_m1)) +
        beat_count_t'(rd_in_cross);
    wire rd_in_beat_last = (rd_linear_read_mode || rd_burst_len_m1 == 8'd0) && !rd_in_cross;
    wire rd_in_row_last = row_count_t'(rd_rows_to_read) == row_count_t'(1);
    wire row_count_t rd_in_rows_m1 = row_count_t'(rd_rows_to_read) - row_count_t'(1);

    assign rd_incoming_ctrl = '{
        base_off: rd_base_addr[ADDR_LSB-1:0],
        stride_off: rd_row_stride[ADDR_LSB-1:0],
        rows_m1: rd_in_rows_m1,
        last_beat: rd_in_row_last_beat,
        blen: rd_burst_len_m1,
        linear: rd_linear_read_mode,
        beat_last: rd_in_beat_last,
        row_last: rd_in_row_last
    };
    assign next_ctrl_i_rd_addr[0] = rd_context_head_nxt;
    assign rd_nxt_ctx_ctrl = next_ctrl_o_rd_data[0];

    regfile #(
        .p_data_width(p_context_data_width), .p_depth(RD_CTX_DEPTH),
        .p_addr_width(RD_CTX_PTR_W), .p_write_unit(p_context_data_width),
        .p_read_ports(1), .p_sync_read(1'b0)
    ) u_context_storage (
        .clk(clk), .i_wr_en(context_storage_i_wr_en), .i_wr_addr(context_storage_i_wr_addr),
        .i_wr_data(context_storage_i_wr_data), .i_wr_mask(context_storage_i_wr_mask),
        .i_rd_en(context_storage_i_rd_en), .i_rd_addr(context_storage_i_rd_addr),
        .o_rd_data(context_storage_o_rd_data)
    );

    regfile #(
        .p_data_width(p_next_ctrl_width), .p_depth(RD_CTX_DEPTH),
        .p_addr_width(RD_CTX_PTR_W), .p_write_unit(p_next_ctrl_width),
        .p_read_ports(1), .p_sync_read(1'b0)
    ) u_next_ctrl_storage (
        .clk(clk), .i_wr_en(context_storage_i_wr_en), .i_wr_addr(context_storage_i_wr_addr),
        .i_wr_data(rd_incoming_ctrl), .i_wr_mask(context_storage_i_wr_mask),
        .i_rd_en(context_storage_i_rd_en), .i_rd_addr(next_ctrl_i_rd_addr),
        .o_rd_data(next_ctrl_o_rd_data)
    );



    logic [REG_WIDTH-1:0] rd_valid_cols_eff;
    assign rd_valid_cols_eff = (rd_valid_cols == '0) ? REG_WIDTH'(SIZE) : rd_valid_cols;
    always_comb begin
        rd_incoming.base_addr = rd_base_addr;
        rd_incoming.response.valid_cols_high_zero = (REG_WIDTH > COL_W) ?
            (rd_valid_cols_eff[REG_WIDTH-1:COL_W] == '0) : 1'b1;
        rd_incoming.response.valid_cols_low = rd_valid_cols_eff[COL_W-1:0];
        rd_incoming.response.slot = rd_slot_id;
        rd_incoming.response.use_16bits = SUPPORT_16BIT && rd_use_16bits;
        rd_incoming.response.zp = rd_lhs_zp[DATA_WIDTH-1:0];
        rd_incoming.response.tag = rd_tag;
    end

    assign rd_finish_tag = rd_head.tag;
    assign rd_start_ready = (!rd_issue_active || rd_issue_last_ar) &&
                            (rd_context_space_q || rd_finish_beat_int);
    assign rd_busy = rd_active;
    assign rd_done = rd_done_r;
    assign rd_error = rd_done_r ? rd_completed_error : rd_response_error;
    assign m_axi_arsize = 3'(AXI_SIZE_VALUE);
    assign m_axi_arburst = 2'b01;
    assign rd_arvalid_int = rd_arvalid_r && rd_outs_has_space_q;
    assign m_axi_arvalid = rd_arvalid_int;
    assign m_axi_araddr = rd_araddr_r;
    assign m_axi_arlen = rd_arlen_r;
    assign m_axi_rready = rd_active;
    assign wr_slot = rd_rsp_slot;
    assign wr_use_16bits = rd_rsp_use_16bits;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_context_head <= '0;
            rd_context_tail <= '0;
            rd_context_count <= '0;
            rd_context_nonempty_q <= 1'b0;
            rd_context_space_q <= 1'b1;
        end else begin
            if (rd_accept_start) begin
                rd_context_tail <= rd_context_tail_nxt;
            end
            if (rd_finish_beat_int) rd_context_head <= rd_context_head_nxt;
            unique case ({rd_accept_start,rd_finish_beat_int})
                2'b10: begin
                    rd_context_count <= rd_context_increment;
                    rd_context_nonempty_q <= rd_context_increment != '0;
                    rd_context_space_q <= rd_context_increment < context_count_t'(RD_CTX_DEPTH);
                end
                2'b01: begin
                    rd_context_count <= rd_context_decrement;
                    rd_context_nonempty_q <= rd_context_decrement != '0;
                    rd_context_space_q <= rd_context_decrement < context_count_t'(RD_CTX_DEPTH);
                end
                default: ;
            endcase
        end
    end

    // 标签复位不影响数据阵列，新的描述符在同一接收边沿写入数据与标签。
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            for (int i=0; i<RD_CTX_DEPTH; i++) rd_context_tag_q[i] <= '0;
        end else if (rd_accept_start) begin
            rd_context_tag_q[rd_context_tail] <= rd_incoming.response.tag;
        end
    end


    // AXI 未完成计数及空位标志同步更新，缩短 AR 握手到命令接收的组合链。
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_outstanding_cnt <= '0;
            rd_outs_has_space_q <= 1'b1;
        end else begin
            unique case ({rd_ar_hs, rd_r_last_hs})
                2'b10: begin
                    rd_outstanding_cnt <= rd_outstanding_cnt + 1'b1;
                    rd_outs_has_space_q <= (rd_outstanding_cnt + 1'b1) < RD_OUTS_W'(RD_OUTS_MAX);
                end
                2'b01: begin
                    rd_outstanding_cnt <= rd_outstanding_cnt - 1'b1;
                    rd_outs_has_space_q <= 1'b1;
                end
                default: ;
            endcase
        end
    end

    //! 读取命令准备
    //! ------------
    // 接收、页长度选择和地址更新分别保存在寄存器中，同一套算术处理所有突发。
    typedef enum logic [2:0] {
        RD_ISSUE_IDLE,
        RD_ISSUE_MERGE_LO,
        RD_ISSUE_MERGE_HI,
        RD_ISSUE_LIMIT,
        RD_ISSUE_COMMIT,
        RD_ISSUE_WAIT
    } read_issue_phase_t;
    (* fsm_encoding = "none" *) read_issue_phase_t rd_issue_phase;
    logic [REG_WIDTH-1:0] rd_plan_addr;
    beat_count_t rd_plan_remaining, rd_plan_selected;
    logic rd_plan_has_rows;
    logic [12:0] rd_plan_page_beats;
    logic rd_plan_page_limited, rd_plan_burst_limited;
    beat_count_t rd_plan_limited;
    logic [REG_WIDTH:0] rd_plan_next_addr_sum;
    // 命令起始地址和后续行地址分别提前求和，接收条件仅选择已计算的结果。
    logic [REG_WIDTH:0] rd_cmd_start_addr_sum;
    logic [16:0] rd_cmd_next_lo_q;
    logic [REG_WIDTH-1:0] rd_cmd_next_addr;
    logic [REG_WIDTH-1:0] merge_i_stride_a, merge_i_stride_b, merge_i_stride_target;
    logic merge_i_carry, merge_o_stride_equal;
    // 多行合并节拍计算与起始接收解耦：单拍行直接判定，多拍行在寄存器边界后分两拍完成 8x8 乘加。
    logic rd_merge_base_ok, rd_merge_1beat, rd_merge_need_mul;
    logic [7:0] rd_cfg_rows_u8;
    logic [11:0] rd_merge_lo_q, rd_merge_hi_q;
    logic [15:0] rd_merge_total_comb;
    logic rd_merge_fits_256;
    beat_count_t rd_first_beats, rd_next_row_beats;

    assign merge_i_stride_a = REG_WIDTH'(rd_linear_read_mode ? 8'd0 : rd_burst_len_m1) << ADDR_LSB;
    assign merge_i_stride_b = REG_WIDTH'(1) << ADDR_LSB;
    assign merge_i_stride_target = rd_row_stride;
    assign merge_i_carry = 1'b0;
    add_equal #(.p_width(REG_WIDTH)) u_merge_stride_equal (
        .i_a(merge_i_stride_a), .i_b(merge_i_stride_b), .i_target(merge_i_stride_target),
        .i_carry_in(merge_i_carry), .o_equal(merge_o_stride_equal)
    );

    assign rd_merge_base_ok = (rd_base_addr[ADDR_LSB-1:0] == '0) && merge_o_stride_equal &&
        (row_count_t'(rd_rows_to_read) > row_count_t'(1));
    assign rd_merge_1beat = rd_merge_base_ok &&
        (rd_linear_read_mode || rd_burst_len_m1 == 8'd0) &&
        (REG_WIDTH'(row_count_t'(rd_rows_to_read)) <= REG_WIDTH'(256));
    assign rd_merge_need_mul = rd_merge_base_ok &&
        !rd_linear_read_mode && (rd_burst_len_m1 != 8'd0) && !rd_burst_len_m1[7] &&
        (REG_WIDTH'(row_count_t'(rd_rows_to_read)) <= REG_WIDTH'(128));
    assign rd_first_beats = beat_count_t'(1) +
        (rd_linear_read_mode ? beat_count_t'(0) : beat_count_t'(rd_burst_len_m1)) +
        beat_count_t'(rd_base_addr[ADDR_LSB-1:0] != '0);
    assign rd_cfg_rows_u8 = 8'(rd_cfg_rows);
    // 第二拍仅对已寄存的低/高 4 位部分积求和并与 256 比较，消除同拍乘加长路径。
    assign rd_merge_total_comb = {4'd0, rd_merge_lo_q} + {rd_merge_hi_q, 4'd0};
    assign rd_merge_fits_256 = (rd_merge_total_comb[15:9] == 7'd0) &&
        (!rd_merge_total_comb[8] || (rd_merge_total_comb[7:0] == 8'd0));
    assign rd_next_row_beats = beat_count_t'(1) +
        (rd_cfg_linear_read ? beat_count_t'(0) : beat_count_t'(rd_cfg_burst_len_m1)) +
        beat_count_t'(rd_cmd_row_addr[ADDR_LSB-1:0] != '0);

    // 页限制与突发上限并行判定：当 4 KiB 页内拍数大于 256 且 MAX_BURST_BEATS <= 256 时，
    // 仅需检查页尾低 8 位偏移并行求和，避免 13 位减法与比较串行叠加。
    localparam int unsigned PAGE_BEAT_W = 12 - ADDR_LSB;
    if (PAGE_BEAT_W > 8 && MAX_BURST_BEATS <= 256) begin : g_rd_plan_fast_page
        logic [PAGE_BEAT_W-1:0] rd_page_offset;
        logic [8:0] rd_page_beats_low;
        logic [9:0] rd_page_sum_low;
        logic rd_page_near_end;
        logic rd_page_exceeds;

        assign rd_page_offset = rd_plan_addr[11:ADDR_LSB];
        assign rd_page_beats_low = 9'd256 - {1'b0, rd_page_offset[7:0]};
        assign rd_page_sum_low = {1'b0, rd_plan_remaining} + {2'b00, rd_page_offset[7:0]};
        assign rd_page_near_end = (&rd_page_offset[PAGE_BEAT_W-1:8]) &&
            (|rd_page_offset[7:0]) && (rd_page_beats_low < 9'(MAX_BURST_BEATS));
        assign rd_page_exceeds = rd_page_sum_low[9] ||
            (rd_page_sum_low[8] && (|rd_page_sum_low[7:0]));
        assign rd_plan_page_beats = {4'b0000, rd_page_beats_low};
        assign rd_plan_page_limited = rd_page_near_end && rd_page_exceeds;
    end else begin : g_rd_plan_gen_page
        assign rd_plan_page_beats = (13'd4096 - {1'b0, rd_plan_addr[11:0]}) >> ADDR_LSB;
        assign rd_plan_page_limited = rd_plan_page_beats < 13'(MAX_BURST_BEATS) &&
            13'(rd_plan_remaining) > rd_plan_page_beats;
    end
    assign rd_plan_burst_limited = rd_plan_remaining > beat_count_t'(MAX_BURST_BEATS);
    assign rd_plan_limited = rd_plan_page_limited ? beat_count_t'(rd_plan_page_beats) :
        (rd_plan_burst_limited ? beat_count_t'(MAX_BURST_BEATS) : rd_plan_remaining);

    // 32 位地址更新拆分：rd_plan 采用低段进位选择，rd_cmd 复用空闲周期两拍完成 16+16 加法。
    if (REG_WIDTH == 32) begin : g_rd_addr_csel
        (* keep = "true" *) logic [16:0] rd_plan_lo;
        logic [15:0] rd_plan_hi1;
        assign rd_plan_lo = {1'b0, rd_plan_addr[15:0]} +
            (17'(rd_plan_selected) << ADDR_LSB);
        assign rd_plan_hi1 = rd_plan_addr[31:16] + 16'd1;
        assign rd_plan_next_addr_sum = {1'b0, rd_plan_lo[16] ? rd_plan_hi1 : rd_plan_addr[31:16], rd_plan_lo[15:0]};

        assign rd_cmd_next_addr = {
            rd_cmd_row_addr[31:16] + rd_cfg_row_stride[31:16] + {15'd0, rd_cmd_next_lo_q[16]},
            rd_cmd_next_lo_q[15:0]
        };
    end else begin : g_rd_addr_plain
        assign rd_plan_next_addr_sum = {1'b0, rd_plan_addr} +
            ((REG_WIDTH+1)'(rd_plan_selected) << ADDR_LSB);
        assign rd_cmd_next_addr = rd_cmd_row_addr + rd_cfg_row_stride;
    end
    assign rd_cmd_start_addr_sum = {1'b0, rd_base_addr} + {1'b0, rd_row_stride};

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_issue_active <= 1'b0;
            rd_issue_phase <= RD_ISSUE_IDLE;
            rd_arvalid_r <= 1'b0;
            rd_araddr_r <= '0;
            rd_arlen_r <= '0;
            rd_plan_addr <= '0;
            rd_plan_remaining <= '0;
            rd_plan_selected <= '0;
            rd_plan_has_rows <= 1'b0;
            rd_issue_all_rows_q <= 1'b0;
            rd_cmd_next_lo_q <= '0;
            rd_merge_lo_q <= '0;
            rd_merge_hi_q <= '0;
        end else if (rd_accept_start) begin
            rd_issue_active <= 1'b1;
            rd_issue_phase <= rd_merge_need_mul ? RD_ISSUE_MERGE_LO : RD_ISSUE_LIMIT;
            rd_arvalid_r <= 1'b0;
            rd_issue_all_rows_q <= 1'b0;
            rd_cfg_base_addr <= rd_base_addr;
            rd_cfg_row_stride <= rd_row_stride;
            rd_cfg_rows <= row_count_t'(rd_rows_to_read);
            rd_cfg_burst_len_m1 <= rd_burst_len_m1;
            rd_cfg_linear_read <= rd_linear_read_mode;
            rd_plan_addr <= {rd_base_addr[REG_WIDTH-1:ADDR_LSB], {ADDR_LSB{1'b0}}};
            rd_plan_remaining <= rd_merge_1beat ? beat_count_t'(rd_rows_to_read) : rd_first_beats;
            rd_plan_has_rows <= row_count_t'(rd_rows_to_read) != '0;
            rd_cmd_row_cnt <= rd_merge_1beat ? row_count_t'(rd_rows_to_read) : row_count_t'(1);
            rd_cmd_row_addr <= rd_cmd_start_addr_sum[REG_WIDTH-1:0];
            rd_pending_cmd_cross <= rd_base_addr[ADDR_LSB-1:0] != '0;
        end else if (rd_issue_active) begin
            case (rd_issue_phase)
                RD_ISSUE_MERGE_LO: begin
                    rd_merge_lo_q <= 12'(rd_cfg_rows_u8[3:0]) * 12'(rd_plan_remaining[7:0]);
                    rd_merge_hi_q <= 12'(rd_cfg_rows_u8[7:4]) * 12'(rd_plan_remaining[7:0]);
                    rd_issue_phase <= RD_ISSUE_MERGE_HI;
                end
                RD_ISSUE_MERGE_HI: begin
                    if (rd_merge_fits_256) begin
                        rd_plan_remaining <= beat_count_t'(rd_merge_total_comb[8:0]);
                        rd_cmd_row_cnt <= rd_cfg_rows;
                    end
                    rd_issue_phase <= RD_ISSUE_LIMIT;
                end
                RD_ISSUE_LIMIT: begin
                    rd_plan_selected <= rd_plan_limited;
                    rd_issue_phase <= RD_ISSUE_COMMIT;
                end
                RD_ISSUE_COMMIT: begin
                    rd_arvalid_r <= rd_plan_has_rows;
                    rd_araddr_r <= rd_plan_addr;
                    rd_arlen_r <= 8'(rd_plan_selected - beat_count_t'(1));
                    rd_follow_addr <= rd_plan_next_addr_sum[REG_WIDTH-1:0];
                    rd_follow_beats <= rd_plan_remaining - rd_plan_selected;
                    if (REG_WIDTH == 32) rd_cmd_next_lo_q <= {1'b0, rd_cmd_row_addr[15:0]} + {1'b0, rd_cfg_row_stride[15:0]};
                    rd_issue_all_rows_q <= (rd_plan_remaining == rd_plan_selected) &&
                        (rd_cmd_row_cnt == rd_cfg_rows);
                    rd_issue_phase <= RD_ISSUE_WAIT;
                end
                RD_ISSUE_WAIT: begin
                    if (rd_ar_hs) begin
                        rd_arvalid_r <= 1'b0;
                        rd_pending_cmd_cross <= 1'b0;
                        rd_issue_all_rows_q <= 1'b0;
                        if (rd_issue_last_ar) begin
                            rd_issue_active <= 1'b0;
                            rd_issue_phase <= RD_ISSUE_IDLE;
                        end
                    end else if (!rd_arvalid_r && (!rd_unaligned_mode || rd_outstanding_cnt == '0) &&
                                 (rd_follow_beats != '0 || rd_cmd_row_cnt < rd_cfg_rows)) begin
                        rd_plan_addr <= rd_follow_beats != '0 ? rd_follow_addr :
                            {rd_cmd_row_addr[REG_WIDTH-1:ADDR_LSB], {ADDR_LSB{1'b0}}};
                        rd_plan_remaining <= rd_follow_beats != '0 ? rd_follow_beats : rd_next_row_beats;
                        rd_plan_has_rows <= 1'b1;
                        rd_issue_phase <= RD_ISSUE_LIMIT;
                        if (rd_follow_beats == '0) begin
                            rd_cmd_row_cnt <= rd_cmd_row_cnt + row_count_t'(1);
                            rd_cmd_row_addr <= rd_cmd_next_addr;
                        end
                        rd_pending_cmd_cross <= rd_follow_beats == '0 &&
                            rd_cmd_row_addr[ADDR_LSB-1:0] != '0;
                    end
                end
                default: rd_issue_phase <= RD_ISSUE_IDLE;
            endcase
        end
    end

    // 逻辑行进度由响应队首推进，末拍与末行标志提前寄存以消除响应组合长链。
    wire [ADDR_LSB-1:0] rd_nxt_ctx_base_off = rd_nxt_ctx_ctrl.base_off;
    wire [ADDR_LSB-1:0] rd_nxt_ctx_stride_off = rd_nxt_ctx_ctrl.stride_off;
    wire rd_nxt_ctx_cross = rd_nxt_ctx_base_off != '0;
    wire rd_nxt_ctx_linear = rd_nxt_ctx_ctrl.linear;
    wire [7:0] rd_nxt_ctx_blen = rd_nxt_ctx_ctrl.blen;

    wire [ADDR_LSB-1:0] rd_next_row_off = rd_rsp_offset_q + rd_head_stride_off_q;
    wire rd_next_row_cross = rd_next_row_off != '0;
    wire beat_count_t rd_cur_blen_ext = rd_head_linear_q ? beat_count_t'(0) : beat_count_t'(rd_head_blen_q);
    wire beat_count_t rd_cur_blen_p1 = rd_cur_blen_ext + beat_count_t'(1);

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_rsp_row_cnt <= '0; rd_rsp_offset_q <= '0; rd_head_stride_off_q <= '0;
            rd_rsp_cross <= 1'b0;
            rd_rsp_beat_cnt <= '0; rd_rsp_prev_beat_cnt <= '0; rd_rsp_first_beat_q <= 1'b1; rd_rsp_prev_data <= '0;
            rd_rsp_rows_rem <= '0; rd_rsp_beats_rem <= '0;
            rd_head_blen_q <= '0; rd_head_linear_q <= 1'b0;
            rd_rsp_row_last_q <= 1'b0; rd_rsp_beat_last_q <= 1'b0;
            rd_done_r <= 1'b0; rd_response_error <= 1'b0; rd_completed_error <= 1'b0;
        end else begin
            rd_done_r <= rd_finish_beat_int;
            if (rd_finish_beat_int) begin
                rd_completed_error <= rd_response_error || m_axi_rresp[1];
                rd_response_error <= 1'b0;
                rd_rsp_row_cnt <= '0;
                rd_rsp_beat_cnt <= '0;
                rd_rsp_prev_beat_cnt <= '0;
                rd_rsp_first_beat_q <= 1'b1;
                rd_rsp_prev_data <= '0;
                if (rd_context_count <= context_count_t'(1)) begin
                    // 队列排空后下一次新命令会重新装载全部响应状态，此处无需由 rd_accept_issuer 门控清零。
                    rd_rsp_offset_q <= rd_base_addr[ADDR_LSB-1:0];
                    rd_head_stride_off_q <= rd_row_stride[ADDR_LSB-1:0];
                    rd_rsp_cross <= rd_in_cross;
                    rd_rsp_rows_rem <= rd_in_rows_m1;
                    rd_rsp_beats_rem <= rd_in_row_last_beat;
                    rd_head_blen_q <= rd_burst_len_m1;
                    rd_head_linear_q <= rd_linear_read_mode;
                    rd_rsp_row_last_q <= rd_in_row_last;
                    rd_rsp_beat_last_q <= rd_in_beat_last;
                end else begin
                    rd_rsp_offset_q <= rd_nxt_ctx_base_off;
                    rd_head_stride_off_q <= rd_nxt_ctx_stride_off;
                    rd_rsp_cross <= rd_nxt_ctx_cross;
                    rd_rsp_rows_rem <= rd_nxt_ctx_ctrl.rows_m1;
                    rd_rsp_beats_rem <= rd_nxt_ctx_ctrl.last_beat;
                    rd_head_blen_q <= rd_nxt_ctx_blen;
                    rd_head_linear_q <= rd_nxt_ctx_linear;
                    rd_rsp_row_last_q <= rd_nxt_ctx_ctrl.row_last;
                    rd_rsp_beat_last_q <= rd_nxt_ctx_ctrl.beat_last;
                end
            end else if (!rd_active && rd_start && !abort) begin
                rd_rsp_row_cnt <= '0;
                rd_rsp_offset_q <= rd_base_addr[ADDR_LSB-1:0];
                rd_head_stride_off_q <= rd_row_stride[ADDR_LSB-1:0];
                rd_rsp_cross <= rd_in_cross;
                rd_rsp_beat_cnt <= '0; rd_rsp_prev_beat_cnt <= '0; rd_rsp_first_beat_q <= 1'b1; rd_rsp_prev_data <= '0;
                rd_rsp_rows_rem <= rd_in_rows_m1;
                rd_rsp_beats_rem <= rd_in_row_last_beat;
                rd_head_blen_q <= rd_burst_len_m1;
                rd_head_linear_q <= rd_linear_read_mode;
                rd_rsp_row_last_q <= rd_in_row_last;
                rd_rsp_beat_last_q <= rd_in_beat_last;
                rd_response_error <= 1'b0;
            end else if (rd_r_hs) begin
                if (m_axi_rresp[1]) rd_response_error <= 1'b1;
                rd_rsp_prev_data <= m_axi_rdata;
                if (rd_rsp_done) begin
                    rd_rsp_beat_cnt <= '0;
                    rd_rsp_prev_beat_cnt <= '0;
                    rd_rsp_first_beat_q <= 1'b1;
                    rd_rsp_row_cnt <= rd_rsp_row_cnt + row_count_t'(1);
                    rd_rsp_rows_rem <= rd_rsp_rows_rem - row_count_t'(1);
                    rd_rsp_row_last_q <= (rd_rsp_rows_rem == row_count_t'(1));
                    rd_rsp_offset_q <= rd_next_row_off;
                    rd_rsp_cross <= rd_next_row_cross;
                    rd_rsp_beats_rem <= rd_next_row_cross ? rd_cur_blen_p1 : rd_cur_blen_ext;
                    rd_rsp_beat_last_q <= (rd_head_linear_q || rd_head_blen_q == 8'd0) && !rd_next_row_cross;
                end else begin
                    rd_rsp_beat_cnt <= rd_rsp_beat_cnt + ($clog2(SIZE))'(1);
                    rd_rsp_prev_beat_cnt <= rd_rsp_beat_cnt;
                    rd_rsp_first_beat_q <= 1'b0;
                    rd_rsp_beats_rem <= rd_rsp_beats_rem - beat_count_t'(1);
                    rd_rsp_beat_last_q <= (rd_rsp_beats_rem == beat_count_t'(1));
                end
            end
        end
    end

    beat_count_t rd_rsp_logical_beat_comb;
    logic [$clog2(SIZE)-1:0] rd_rsp_col_base_comb;
    logic [BUS_WIDTH-1:0] rd_rsp_aligned_data_comb;
    logic [2*BUS_WIDTH-1:0] rd_rsp_joined_data;
    logic [2*BUS_WIDTH-1:0] rd_rsp_shifted_data;
    logic rd_rsp_columns_high_zero;

    // 有效列数高段判零在入队时预计算并随上下文保存。
    assign rd_rsp_columns_high_zero = rd_head.valid_cols_high_zero;

    // 跨字读取先连接相邻两个总线字，再按字节偏移选择连续数据。
    assign rd_rsp_joined_data = {m_axi_rdata, rd_rsp_prev_data};
    assign rd_rsp_shifted_data = rd_rsp_joined_data >> {rd_rsp_offset, 3'b000};
    always_comb begin
        rd_rsp_logical_beat_comb = rd_head_linear_q ? beat_count_t'(rd_rsp_row_cnt) : beat_count_t'(rd_rsp_beat_cnt);
        rd_rsp_aligned_data_comb = m_axi_rdata;
        if (rd_rsp_cross) begin
            if (!rd_head_linear_q)
                rd_rsp_logical_beat_comb = beat_count_t'(rd_rsp_prev_beat_cnt);
            rd_rsp_aligned_data_comb = rd_rsp_shifted_data[BUS_WIDTH-1:0];
        end
    end
    assign rd_rsp_col_base_comb = rd_head.use_16bits ?
        rd_rsp_logical_beat_comb[$clog2(SIZE)-1:0] << $clog2(ELEM_PER_BEAT_S16) :
        rd_rsp_logical_beat_comb[$clog2(SIZE)-1:0] << $clog2(ELEM_PER_BEAT_S8);

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_rsp_data_r <= '0; rd_rsp_row_r <= '0; rd_rsp_col_base_r <= '0;
            rd_rsp_valid_r <= 1'b0; rd_rsp_slot <= '0; rd_rsp_use_16bits <= 1'b0;
            rd_rsp_zp <= '0; rd_response_tag <= '0;
            rd_rsp_lane_in_data_r <= '0;
        end else begin
            rd_rsp_valid_r <= rd_r_hs && rd_rsp_emit;
            if (rd_r_hs) begin
                rd_rsp_data_r <= rd_rsp_aligned_data_comb;
                rd_rsp_row_r <= rd_head_linear_q ? '0 : rd_rsp_row_cnt;
                rd_rsp_col_base_r <= rd_rsp_col_base_comb;
                rd_rsp_slot <= rd_head.slot;
                rd_rsp_use_16bits <= rd_head.use_16bits;
                rd_rsp_zp <= rd_head.zp;
                rd_rsp_lane_in_data_r <= rd_rsp_lane_in_data_comb;
                rd_response_tag <= rd_head.tag;
            end
        end
    end

    assign wr_row = rd_rsp_row_r[$clog2(SIZE)-1:0];
    assign wr_col_base = rd_rsp_col_base_r;
    assign rd_raw_data = rd_rsp_data_r;
    assign rd_raw_valid = rd_rsp_valid_r;
    assign rd_raw_row = rd_rsp_row_r[$clog2(SIZE)-1:0];
    assign rd_raw_col_base = rd_rsp_col_base_r;
    for (genvar lane = 0; lane < BYTE_PER_BEAT; lane++) begin : g_unpack_lane
        logic [15:0] lane_data;
        // 独立通道的短加法可由综合工具合并到 SIMD 算术单元。
        (* use_dsp = "simd" *) logic [DATA_WIDTH-1:0] adjusted_data;
        logic lane_enabled;
        logic lane_in_tile;
        logic lane_in_data;

        // 列范围与返回数据在同一边沿保存，输出通道直接读取对应资格位。
        assign lane_in_data = rd_rsp_lane_in_data_r[lane];

        // 输入格式先选择统一的十六位数值，各通道共用一次零点相加。
        if (lane < ELEM_PER_BEAT_S16) begin : g_s8_s16
            assign lane_data = rd_rsp_use_16bits ? rd_rsp_data_r[16*lane+:16] :
                {{8{rd_rsp_data_r[8*lane+7]}}, rd_rsp_data_r[8*lane+:8]};
            assign lane_enabled = 1'b1;
        end else begin : g_s8
            assign lane_data = {{8{rd_rsp_data_r[8*lane+7]}}, rd_rsp_data_r[8*lane+:8]};
            assign lane_enabled = !rd_rsp_use_16bits;
        end
        assign adjusted_data = DATA_WIDTH'(lane_data) + rd_rsp_zp;
        if (REG_WIDTH > $clog2(SIZE) && lane < (1 << $clog2(SIZE))) begin : g_column_range
            localparam int p_column_width = $clog2(SIZE);
            logic [p_column_width:0] limit_low_delta;
            logic limit_high_zero;

            // 固定通道偏移先作用于有效长度，列地址直接参与低段比较。
            assign limit_low_delta = {1'b0, rd_head.valid_cols_low} -
                (p_column_width+1)'(lane);
            assign limit_high_zero = rd_rsp_columns_high_zero;
            // 有效输出已限定在当前块内，长度高段非零时覆盖全部块内通道。
            assign rd_rsp_lane_in_data_comb[lane] = !limit_high_zero ||
                (!limit_low_delta[p_column_width] &&
                 rd_rsp_col_base_comb < limit_low_delta[p_column_width-1:0]);
            if (lane < SIZE) begin : g_inside_tile
                assign lane_in_tile = REG_WIDTH'(rd_rsp_col_base_r) < REG_WIDTH'(SIZE-lane);
            end else begin : g_outside_tile
                assign lane_in_tile = 1'b0;
            end
        end else begin : g_column_range_general
            assign lane_in_tile = REG_WIDTH'(rd_rsp_col_base_r) + REG_WIDTH'(lane) < REG_WIDTH'(SIZE);
            assign rd_rsp_lane_in_data_comb[lane] =
                !rd_head.valid_cols_high_zero || (COL_W'(rd_rsp_col_base_comb + lane) < rd_head.valid_cols_low);
        end
        assign wr_valid[lane] = rd_rsp_valid_r && lane_enabled && lane_in_tile;
        assign wr_data[lane] = wr_valid[lane] && lane_in_data ? adjusted_data : '0;
    end

    // ---------------------------------------------------------------------
    // 写引擎的配置与状态。
    // ---------------------------------------------------------------------
    logic [REG_WIDTH-1:0] wr_cfg_base_addr;
    logic [REG_WIDTH-1:0] wr_cfg_row_stride;
    write_row_count_t wr_cfg_rows;
    logic [7:0] wr_cfg_burst_len_m1;
    beat_count_t wr_cfg_burst_len_p1;
    write_row_count_t wr_cmd_row_cnt;
    logic [REG_WIDTH-1:0] wr_cmd_row_addr_cur;
    logic [REG_WIDTH-1:0] wr_cmd_cur_addr;
    beat_count_t wr_cmd_rem_last_beat;
    logic wr_cmd_first_seg;
    logic [16:0] wr_cmd_next_lo_q;
    write_row_count_t wr_data_row_cnt;
    logic [11:0] wr_data_row_addr_cur;
    logic [12-ADDR_LSB-1:0] wr_data_page_offset;
    beat_count_t wr_data_rem_last_beat;
    logic wr_row_end_q;
    beat_count_t wr_segment_beat_cnt, wr_segment_last_beat;
    logic [BUS_WIDTH-1:0] wr_tail_data;
    logic [BUS_WIDTH/8-1:0] wr_tail_mask;
    logic wr_active;
    logic wr_data_active;
    logic [WR_OUTS_W-1:0] wr_outstanding_cnt;
    logic [WR_OUTS_W-1:0] wr_pending_data_cnt;
    // 相邻计数提前并行形成，握手条件仅选择已经计算的结果。
    logic [WR_OUTS_W-1:0] wr_pending_increment, wr_pending_decrement;
    logic [WR_OUTS_W-1:0] wr_pending_inc_bits, wr_pending_dec_bits;
    assign wr_pending_inc_bits[0] = ~wr_pending_data_cnt[0];
    assign wr_pending_dec_bits[0] = ~wr_pending_data_cnt[0];
    for (genvar bit_index = 1; bit_index < WR_OUTS_W; bit_index++) begin : g_pending_count
        assign wr_pending_inc_bits[bit_index] = wr_pending_data_cnt[bit_index] ^
            (&wr_pending_data_cnt[bit_index-1:0]);
        assign wr_pending_dec_bits[bit_index] = wr_pending_data_cnt[bit_index] ^
            !(|wr_pending_data_cnt[bit_index-1:0]);
    end
    always_comb begin
        case (^wr_pending_data_cnt)
            1'b0, 1'b1: begin
                wr_pending_increment = wr_pending_inc_bits;
                wr_pending_decrement = wr_pending_dec_bits;
            end
            default: begin
                wr_pending_increment = wr_pending_data_cnt + WR_OUTS_W'(1);
                wr_pending_decrement = wr_pending_data_cnt - WR_OUTS_W'(1);
            end
        endcase
    end
    logic wr_done_r;
    logic wr_error_r;
    logic wr_pending_cmd_cross;
    logic wr_abort;
    logic wr_abort_hold_valid;
    logic [BUS_WIDTH-1:0] wr_abort_hold_data;
    logic [BUS_WIDTH/8-1:0] wr_abort_hold_mask;

    logic [REG_WIDTH-1:0] wr_cmd_next_addr;
    logic [11:0] wr_data_next_addr_12b;
    logic [REG_WIDTH-1:0] wr_cmd_step_addr;
    beat_count_t wr_aw_beats;
    assign wr_aw_beats = beat_count_t'(m_axi_awlen) + beat_count_t'(1);
    // 写数据侧仅需 4 KiB 页内 12 位地址即可确定页偏移与跨字状态（3 级 CARRY4）。
    assign wr_data_next_addr_12b = wr_data_row_addr_cur + wr_cfg_row_stride[11:0];

    if (REG_WIDTH == 32) begin : g_wr_addr_csel
        // wr_cmd_next_addr: 在发送 AW 有效周期提前寄存低 16 位和，握手周期仅执行高 16 位加法（4 级 CARRY4）。
        assign wr_cmd_next_addr = {
            wr_cmd_row_addr_cur[31:16] + wr_cfg_row_stride[31:16] + {15'd0, wr_cmd_next_lo_q[16]},
            wr_cmd_next_lo_q[15:0]
        };

        // wr_cmd_step_addr: 直接将 +1 融入低段拍地址加法，消除串行 CARRY4
        (* keep = "true" *) logic [16-ADDR_LSB:0] wr_step_lo;
        logic [15:0] wr_step_hi1;
        assign wr_step_lo = {1'b0, wr_cmd_cur_addr[15:ADDR_LSB]} +
            (17-ADDR_LSB)'(m_axi_awlen) + (17-ADDR_LSB)'(1);
        assign wr_step_hi1 = wr_cmd_cur_addr[31:16] + 16'd1;
        assign wr_cmd_step_addr = {wr_step_lo[16-ADDR_LSB] ? wr_step_hi1 : wr_cmd_cur_addr[31:16],
            wr_step_lo[15-ADDR_LSB:0], {ADDR_LSB{1'b0}}};
    end else begin : g_wr_addr_plain
        assign wr_cmd_next_addr = wr_cmd_row_addr_cur + wr_cfg_row_stride;
        assign wr_cmd_step_addr = wr_cmd_cur_addr + (REG_WIDTH'(wr_aw_beats) << ADDR_LSB);
    end

    // 中止期间保留已有效且正在等待接收的写数据拍。
    // 后续已接收写地址对应的突发使用零字节使能完成，不再等待上游数据。
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_abort <= 1'b0;
            wr_abort_hold_valid <= 1'b0;
            wr_abort_hold_data <= '0;
            wr_abort_hold_mask <= '0;
        end else begin
            if (abort) wr_abort <= 1'b1;
            else if (!wr_active) wr_abort <= 1'b0;
            if (abort && !wr_abort && m_axi_wvalid && !m_axi_wready) begin
                wr_abort_hold_valid <= 1'b1;
                wr_abort_hold_data <= m_axi_wdata;
                wr_abort_hold_mask <= m_axi_wstrb;
            end else if (wr_abort_hold_valid && wr_w_hs) begin
                wr_abort_hold_valid <= 1'b0;
            end
        end
    end

    assign wr_busy  = wr_active;
    assign wr_done  = wr_done_r;
    assign wr_error = wr_error_r;

    wire [BEAT_CNT_W-1:0] wr_cfg_burst_len_ext = BEAT_CNT_W'(wr_cfg_burst_len_m1);
    wire [ADDR_LSB-1:0] wr_cmd_row_offset = wr_cmd_row_addr_cur[ADDR_LSB-1:0];
    wire [ADDR_LSB-1:0] wr_row_offset = wr_data_row_addr_cur[ADDR_LSB-1:0];
    wire wr_row_cross = (wr_row_offset != '0);
    // 剩余末拍计数已包含跨字偏移，归零即为当前行最后一拍。
    wire wr_row_end = wr_row_end_q;
    wire wr_tail_beat = wr_row_cross && wr_row_end;

    logic [12-ADDR_LSB-1:0] wr_segment_page_offset [2];
    beat_count_t wr_remaining_last_beat [2];
    beat_count_t wr_selected_last_beat [2];

    assign wr_segment_page_offset[0] = wr_cmd_cur_addr[11:ADDR_LSB];
    assign wr_segment_page_offset[1] = wr_data_page_offset;
    assign wr_remaining_last_beat[0] = wr_cmd_rem_last_beat;
    assign wr_remaining_last_beat[1] = wr_data_rem_last_beat;

    for (genvar segment = 0; segment < 2; segment++) begin : g_write_segment
        logic [12-ADDR_LSB-1:0] page_last_beat;
        beat_count_t boundary_last_beat;
        logic remaining_within_page;
        logic remaining_within_burst;
        logic page_within_burst;

        // 页内偏移已寄存，取反直接得到页内可传输的末拍编号。
        assign page_last_beat = ~wr_segment_page_offset[segment];
        assign remaining_within_burst = wr_remaining_last_beat[segment] < beat_count_t'(MAX_BURST_BEATS);
        if ((12 - ADDR_LSB) > 8 && MAX_BURST_BEATS <= 256) begin : g_fast_page_cmp
            logic page_ge_256;
            assign page_ge_256 = |page_last_beat[12-ADDR_LSB-1:8];
            assign page_within_burst = !page_ge_256 &&
                (page_last_beat[7:0] < 8'(MAX_BURST_BEATS - 1));
            assign remaining_within_page = page_ge_256 ||
                (wr_remaining_last_beat[segment][7:0] <= page_last_beat[7:0]);
            assign boundary_last_beat = page_within_burst ?
                {1'b0, page_last_beat[7:0]} : beat_count_t'(MAX_BURST_BEATS - 1);
        end else begin : g_gen_page_cmp
            assign page_within_burst = 13'(page_last_beat) < 13'(MAX_BURST_BEATS - 1);
            assign remaining_within_page = 13'(wr_remaining_last_beat[segment]) <= 13'(page_last_beat);
            assign boundary_last_beat = page_within_burst ?
                beat_count_t'(page_last_beat) : beat_count_t'(MAX_BURST_BEATS - 1);
        end
        assign wr_selected_last_beat[segment] = (remaining_within_burst && remaining_within_page) ?
            wr_remaining_last_beat[segment] : boundary_last_beat;
    end
    wire wr_need_src_beat = !wr_tail_beat;
    wire wr_can_issue_aw = wr_active && !abort && !wr_abort &&
                            (wr_cmd_row_cnt < wr_cfg_rows) &&
                            (wr_outstanding_cnt < WR_OUTS_W'(WR_OUTS_MAX));
    wire wr_can_start_data = wr_active && !wr_data_active &&
                              (wr_pending_data_cnt != '0);
    wire wr_segment_done = wr_w_hs && m_axi_wlast;

    logic [BUS_WIDTH-1:0] wr_aligned_wdata;
    logic [BUS_WIDTH/8-1:0] wr_aligned_wstrb;
    logic [2*BUS_WIDTH-1:0] wr_shifted_data;
    logic [2*BYTE_PER_BEAT-1:0] wr_shifted_mask;

    // 同一字节旋转同时准备当前字和后续保留字，再按字节位置分配两部分。
    if (ADDR_LSB > 2 && BYTE_PER_BEAT == (1 << ADDR_LSB)) begin : g_grouped_write_shift
        logic [2*BUS_WIDTH-1:0] low_shifted_data;
        logic [2*BYTE_PER_BEAT-1:0] low_shifted_mask;
        (* keep = 1 *) logic [2*BUS_WIDTH-1:8] low_shifted_upper_data;
        (* keep = 1 *) logic [2*BYTE_PER_BEAT-1:1] low_shifted_upper_mask;
        logic [2*BUS_WIDTH-1:0] complete_shifted_data;
        logic [2*BYTE_PER_BEAT-1:0] complete_shifted_mask;
        // 低两位先选择四种字节偏移，高位只选择已经形成的部分结果。
        assign low_shifted_data = {{BUS_WIDTH{1'b0}}, src_wdata} << {wr_row_offset[1:0], 3'b000};
        assign low_shifted_mask = {{BYTE_PER_BEAT{1'b0}}, src_wmask} << wr_row_offset[1:0];
        // 最低字节只经过置零选择，高字节保留两级移位之间的组合边界。
        assign low_shifted_upper_data = low_shifted_data[2*BUS_WIDTH-1:8];
        assign low_shifted_upper_mask = low_shifted_mask[2*BYTE_PER_BEAT-1:1];
        assign complete_shifted_data = low_shifted_data << {wr_row_offset[ADDR_LSB-1:2], 5'b00000};
        assign complete_shifted_mask = low_shifted_mask << {wr_row_offset[ADDR_LSB-1:2], 2'b00};
        always_comb begin
            case (^wr_row_offset)
                1'b0, 1'b1: begin
                    wr_shifted_data = complete_shifted_data;
                    wr_shifted_mask = complete_shifted_mask;
                end
                default: begin
                    wr_shifted_data = {{BUS_WIDTH{1'b0}}, src_wdata} << {wr_row_offset, 3'b000};
                    wr_shifted_mask = {{BYTE_PER_BEAT{1'b0}}, src_wmask} << wr_row_offset;
                end
            endcase
        end
    end else if (BYTE_PER_BEAT > 1 && BYTE_PER_BEAT == (1 << ADDR_LSB)) begin : g_write_rotation
        logic [2*BUS_WIDTH-1:0] repeated_data;
        logic [2*BYTE_PER_BEAT-1:0] repeated_mask;
        logic [BUS_WIDTH-1:0] rotated_data;
        logic [BYTE_PER_BEAT-1:0] rotated_mask;
        logic [2*BUS_WIDTH-1:0] selected_data;
        logic [2*BYTE_PER_BEAT-1:0] selected_mask;

        assign repeated_data = {src_wdata, src_wdata} << {wr_row_offset, 3'b000};
        assign repeated_mask = {src_wmask, src_wmask} << wr_row_offset;
        assign rotated_data = repeated_data[2*BUS_WIDTH-1:BUS_WIDTH];
        assign rotated_mask = repeated_mask[2*BYTE_PER_BEAT-1:BYTE_PER_BEAT];
        for (genvar lane = 0; lane < BYTE_PER_BEAT; lane++) begin : g_byte
            logic belongs_to_tail;
            assign belongs_to_tail = wr_row_offset > ADDR_LSB'(lane);
            assign selected_data[8*lane +: 8] = belongs_to_tail ? 8'b0 : rotated_data[8*lane +: 8];
            assign selected_data[BUS_WIDTH+8*lane +: 8] = belongs_to_tail ? rotated_data[8*lane +: 8] : 8'b0;
            assign selected_mask[lane] = belongs_to_tail ? 1'b0 : rotated_mask[lane];
            assign selected_mask[BYTE_PER_BEAT+lane] = belongs_to_tail ? rotated_mask[lane] : 1'b0;
        end
        always_comb begin
            case (^wr_row_offset)
                1'b0, 1'b1: begin
                    wr_shifted_data = selected_data;
                    wr_shifted_mask = selected_mask;
                end
                default: begin
                    wr_shifted_data = {{BUS_WIDTH{1'b0}}, src_wdata} << {wr_row_offset, 3'b000};
                    wr_shifted_mask = {{BYTE_PER_BEAT{1'b0}}, src_wmask} << wr_row_offset;
                end
            endcase
        end
    end else begin : g_write_shift
        assign wr_shifted_data = {{BUS_WIDTH{1'b0}}, src_wdata} << {wr_row_offset, 3'b000};
        assign wr_shifted_mask = {{BYTE_PER_BEAT{1'b0}}, src_wmask} << wr_row_offset;
    end

    always_comb begin
        wr_aligned_wdata = src_wdata;
        wr_aligned_wstrb = src_wmask;

        if (wr_row_cross) begin
            if (wr_tail_beat) begin
                wr_aligned_wdata = wr_tail_data;
                wr_aligned_wstrb = wr_tail_mask;
            end else begin
                wr_aligned_wdata =
                    wr_shifted_data[BUS_WIDTH-1:0] | wr_tail_data;
                wr_aligned_wstrb =
                    wr_shifted_mask[BYTE_PER_BEAT-1:0] | wr_tail_mask;
            end
        end
    end

    assign m_axi_awsize  = 3'(AXI_SIZE_VALUE);
    assign m_axi_awburst = 2'b01; // 地址递增突发
    assign m_axi_wdata   = wr_abort_hold_valid ? wr_abort_hold_data :
                          wr_abort ? '0 : wr_aligned_wdata;
    assign m_axi_wstrb   = wr_abort_hold_valid ? wr_abort_hold_mask :
                          wr_abort ? '0 : wr_aligned_wstrb;
    assign m_axi_wvalid  = wr_active && wr_data_active &&
                           (wr_abort || (wr_need_src_beat ? src_wvalid : 1'b1));
    assign m_axi_wlast   = (wr_segment_beat_cnt == wr_segment_last_beat);
    assign m_axi_bready  = wr_active;
    assign src_wready    = wr_active && wr_data_active && !wr_abort &&
                           wr_need_src_beat && m_axi_wready;

    wire last_wr_b = wr_b_hs && (wr_outstanding_cnt == WR_OUTS_W'(1)) &&
        (wr_cmd_row_cnt == wr_cfg_rows) && !m_axi_awvalid;
    wire wr_abort_drained = wr_abort && !m_axi_awvalid &&
        wr_outstanding_cnt == '0 && !wr_data_active && wr_pending_data_cnt == '0;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_done_r <= 1'b0;
        end else begin
            wr_done_r <= wr_active && (last_wr_b || wr_abort_drained);
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wr_active           <= 1'b0;
            wr_cfg_base_addr    <= '0;
            wr_cfg_row_stride   <= '0;
            wr_cfg_rows         <= '0;
            wr_cfg_burst_len_m1 <= '0;
            wr_cfg_burst_len_p1 <= beat_count_t'(1);
            wr_error_r          <= 1'b0;
        end else if (wr_start && !wr_active && !abort) begin
            wr_active           <= 1'b1;
            wr_cfg_base_addr    <= wr_base_addr;
            wr_cfg_row_stride   <= wr_row_stride;
            wr_cfg_rows         <= write_row_count_t'(wr_rows_to_write);
            wr_cfg_burst_len_m1 <= wr_burst_len_m1;
            wr_cfg_burst_len_p1 <= beat_count_t'(wr_burst_len_m1) + beat_count_t'(1);
            wr_error_r          <= 1'b0;
        end else begin
            if (wr_b_hs && m_axi_bresp[1]) wr_error_r <= 1'b1;
            if (wr_done_r) wr_active <= 1'b0;
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            m_axi_awvalid <= 1'b0;
            m_axi_awaddr  <= '0;
            m_axi_awlen   <= '0;
            wr_cmd_row_cnt <= '0;
            wr_cmd_row_addr_cur <= '0;
            wr_cmd_cur_addr <= '0;
            wr_cmd_rem_last_beat <= '0;
            wr_cmd_first_seg <= 1'b1;
            wr_cmd_next_lo_q <= '0;
            wr_data_row_cnt <= '0;
            wr_data_row_addr_cur <= '0;
            wr_data_page_offset <= '0;
            wr_data_rem_last_beat <= '0;
            wr_row_end_q <= 1'b0;
            wr_segment_beat_cnt <= '0;
            wr_segment_last_beat <= '0;
            wr_tail_data   <= '0;
            wr_tail_mask   <= '0;
            wr_data_active <= 1'b0;
            wr_outstanding_cnt <= '0;
            wr_pending_data_cnt <= '0;
            wr_pending_cmd_cross <= 1'b0;
        end else if (wr_start && !wr_active && !abort) begin
            m_axi_awvalid <= 1'b0;
            m_axi_awaddr  <= wr_base_addr;
            m_axi_awlen   <= wr_burst_len_m1;
            wr_cmd_row_cnt <= '0;
            wr_cmd_row_addr_cur <= wr_base_addr;
            wr_cmd_cur_addr <= {wr_base_addr[REG_WIDTH-1:ADDR_LSB], {ADDR_LSB{1'b0}}};
            wr_cmd_rem_last_beat <= beat_count_t'(wr_burst_len_m1) +
                beat_count_t'(wr_base_addr[ADDR_LSB-1:0] != '0);
            wr_cmd_first_seg <= 1'b1;
            wr_data_row_cnt <= '0;
            wr_cmd_next_lo_q <= '0;
            wr_data_row_addr_cur <= wr_base_addr[11:0];
            wr_data_page_offset <= wr_base_addr[11:ADDR_LSB];
            wr_data_rem_last_beat <= beat_count_t'(wr_burst_len_m1) +
                beat_count_t'(wr_base_addr[ADDR_LSB-1:0] != '0);
            wr_row_end_q <= (wr_burst_len_m1 == 8'd0) && (wr_base_addr[ADDR_LSB-1:0] == '0);
            wr_segment_beat_cnt <= '0;
            wr_segment_last_beat <= '0;
            wr_tail_data   <= '0;
            wr_tail_mask   <= '0;
            wr_data_active <= 1'b0;
            wr_outstanding_cnt <= '0;
            wr_pending_data_cnt <= '0;
            wr_pending_cmd_cross <= 1'b0;
        end else if (wr_active) begin
            if (wr_done_r) begin
                m_axi_awvalid <= 1'b0;
                wr_data_active <= 1'b0;
                wr_outstanding_cnt <= '0;
                wr_pending_data_cnt <= '0;
                wr_pending_cmd_cross <= 1'b0;
            end else begin
                if (wr_aw_hs) begin
                    m_axi_awvalid <= 1'b0;
                    if (beat_count_t'(m_axi_awlen) == wr_cmd_rem_last_beat) begin
                        wr_cmd_row_cnt <= wr_cmd_row_cnt + write_row_count_t'(1);
                        wr_cmd_row_addr_cur <= wr_cmd_next_addr;
                        wr_cmd_cur_addr <= {wr_cmd_next_addr[REG_WIDTH-1:ADDR_LSB], {ADDR_LSB{1'b0}}};
                        wr_cmd_rem_last_beat <= (wr_cmd_next_addr[ADDR_LSB-1:0] != '0) ?
                            wr_cfg_burst_len_p1 : wr_cfg_burst_len_ext;
                        wr_cmd_first_seg <= 1'b1;
                    end else begin
                        wr_cmd_cur_addr <= wr_cmd_step_addr;
                        wr_cmd_rem_last_beat <= wr_cmd_rem_last_beat - wr_aw_beats;
                        wr_cmd_first_seg <= 1'b0;
                    end
                    wr_pending_cmd_cross <= 1'b0;
                end else if (!m_axi_awvalid && wr_can_issue_aw) begin
                    m_axi_awvalid <= 1'b1;
                    m_axi_awaddr  <= wr_cmd_cur_addr;
                    m_axi_awlen   <= 8'(wr_selected_last_beat[0]);
                    if (REG_WIDTH == 32) wr_cmd_next_lo_q <= {1'b0, wr_cmd_row_addr_cur[15:0]} + {1'b0, wr_cfg_row_stride[15:0]};
                    wr_pending_cmd_cross <= wr_cmd_first_seg && (wr_cmd_row_offset != '0);
                end

                unique case ({wr_aw_hs, wr_b_hs})
                    2'b10: wr_outstanding_cnt <= wr_outstanding_cnt + 1'b1;
                    2'b01: wr_outstanding_cnt <= wr_outstanding_cnt - 1'b1;
                    default: wr_outstanding_cnt <= wr_outstanding_cnt;
                endcase

                // 已接收物理写地址与已完成写数据突发分别计数，逻辑行进度独立保存。
                unique case ({wr_aw_hs, wr_segment_done})
                    2'b10: wr_pending_data_cnt <= wr_pending_increment;
                    2'b01: wr_pending_data_cnt <= wr_pending_decrement;
                    default: wr_pending_data_cnt <= wr_pending_data_cnt;
                endcase

                if (wr_can_start_data) begin
                    wr_data_active <= 1'b1;
                    wr_segment_beat_cnt <= '0;
                    wr_segment_last_beat <= wr_selected_last_beat[1];
                end

                if (wr_w_hs) begin
                    if (wr_segment_done) begin
                        wr_data_active <= 1'b0;
                        wr_segment_beat_cnt <= '0;
                    end else begin
                        wr_segment_beat_cnt <= wr_segment_beat_cnt + beat_count_t'(1);
                    end
                    if (wr_need_src_beat && wr_row_cross) begin
                        wr_tail_data <= wr_shifted_data[2*BUS_WIDTH-1:BUS_WIDTH];
                        wr_tail_mask <= wr_shifted_mask[2*BYTE_PER_BEAT-1:BYTE_PER_BEAT];
                    end
                    if (wr_row_end) begin
                        wr_data_active <= 1'b0;
                        wr_data_row_cnt <= wr_data_row_cnt + write_row_count_t'(1);
                        wr_data_row_addr_cur <= wr_data_next_addr_12b;
                        wr_data_page_offset <= wr_data_next_addr_12b[11:ADDR_LSB];
                        wr_data_rem_last_beat <= (wr_data_next_addr_12b[ADDR_LSB-1:0] != '0) ?
                            wr_cfg_burst_len_p1 : wr_cfg_burst_len_ext;
                        wr_row_end_q <= (wr_cfg_burst_len_m1 == 8'd0) &&
                            (wr_data_next_addr_12b[ADDR_LSB-1:0] == '0);
                        wr_tail_data   <= '0;
                        wr_tail_mask   <= '0;
                    end else begin
                        wr_data_page_offset <= wr_data_page_offset + (12-ADDR_LSB)'(1);
                        wr_data_rem_last_beat <= wr_data_rem_last_beat - beat_count_t'(1);
                        wr_row_end_q <= (wr_data_rem_last_beat == beat_count_t'(1));
                    end
                end

            end
        end else begin
            m_axi_awvalid <= 1'b0;
            wr_cmd_row_cnt <= '0;
            wr_cmd_row_addr_cur <= '0;
            wr_cmd_cur_addr <= '0;
            wr_cmd_rem_last_beat <= '0;
            wr_cmd_first_seg <= 1'b1;
            wr_cmd_next_lo_q <= '0;
            wr_data_row_cnt <= '0;
            wr_data_row_addr_cur <= '0;
            wr_data_page_offset <= '0;
            wr_data_rem_last_beat <= '0;
            wr_row_end_q <= 1'b0;
            wr_segment_beat_cnt <= '0;
            wr_segment_last_beat <= '0;
            wr_tail_data   <= '0;
            wr_tail_mask   <= '0;
            wr_data_active <= 1'b0;
            wr_outstanding_cnt <= '0;
            wr_pending_data_cnt <= '0;
            wr_pending_cmd_cross <= 1'b0;
        end
    end

endmodule
