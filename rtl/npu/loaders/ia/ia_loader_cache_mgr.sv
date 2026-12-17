// IA 缓存按完整行连续读取，所有通道使用相同的槽位与行地址。
// 紧凑功能启用时，RAM 输出先寄存，再恢复有符号偏移。
// tile 起始标记始终提前两个周期启动 PS 数据读取。

`default_nettype none

module ia_loader_cache_mgr #(
    parameter int unsigned DATA_WIDTH   = 16,
    parameter int unsigned SIZE         = 16,
    parameter int unsigned BUS_WIDTH    = 32,
    parameter int unsigned DMA_LANES    = BUS_WIDTH / 8,
    parameter int unsigned REG_WIDTH    = 32,
    parameter int unsigned CACHE_BLOCKS = 4,
    parameter int unsigned COMPACT_S8 = 1,
    parameter int unsigned RAM_WORD_ADDR_WIDTH = 10,
    parameter int unsigned p_compact_offset_width = DATA_WIDTH,
    // 八通道 DMA 按列起点的低三位和高一位分别排列数据。
    parameter bit p_dma_source_layout = 1'b0,
    // 在写命令寄存级提前选择第二个物理存储块的数据。
    parameter bit p_shared_write_stage = 1'b0,
    // 普通十六位元素布局是否保持未写入字节的零值；紧凑格式保持原有数据表示。
    parameter bit p_zero_masked_write_data = 1'b1,
    parameter bit p_precomputed_slot_mask = 1'b0,
    parameter bit p_indexed_slot_rows = 1'b0,
    localparam int unsigned SLOT_BLOCKS =
        ((COMPACT_S8 != 0) && (DATA_WIDTH == 16)) ? 2 * CACHE_BLOCKS : CACHE_BLOCKS
) (
    input wire clk /* 工作时钟 */,
    input wire rst_n /* 低有效复位 */,
    input wire compact_mode /* 输入缓存采用8 位紧凑存储 */,
    input wire signed [DATA_WIDTH-1:0] compact_offset /* 紧凑8 位数据读出后恢复的有符号偏移 */,
    input wire [31:0] cfg_cache_blocks /* 当前任务可使用的物理输入缓存块数 */,
    input wire [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] cfg_slot_mask /* 预先计算的有效缓存槽号掩码 */,
    input wire [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] slot_base /* 当前帧对应的物理输入缓存起始槽号 */,

    output wire [1:0] ram_port_wr_en /* 两个输入存储端口的写使能 */,
    output wire [RAM_WORD_ADDR_WIDTH-1:0] ram_port_wr_addr [0:1] /* 两个输入存储端口的写字地址 */,
    output wire [127:0] ram_port_wr_data [0:1] /* 两个输入存储端口的各128 位写数据 */,
    output wire [15:0] ram_port_wr_mask [0:1] /* 两个输入存储端口的逐字节写使能 */,
    output wire [127:0] ram_shared_wr_data /* 共享物理存储块预选的128 位写数据 */,
    output wire [1:0] ram_port_rd_en /* 两个输入存储端口的读使能 */,
    output wire [RAM_WORD_ADDR_WIDTH-1:0] ram_port_rd_addr [0:1] /* 两个输入存储端口的读字地址 */,
    input wire [127:0] ram_port_rd_data [0:1] /* 两个输入存储端口同步返回的128 位数据 */,

    // ---- 写入端 ----
    input wire [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]      wr_slot /* DMA 返回数据写入的缓存槽号 */,
    input wire [$clog2(SIZE)-1:0]              wr_row /* DMA 返回数据在矩阵块内的行号 */,
    input wire [$clog2(SIZE)-1:0]              wr_col_base /* DMA 返回数据首通道在矩阵块内的列号 */,
    input wire signed [DATA_WIDTH-1:0]         wr_data  [DMA_LANES] /* DMA 返回的待写入输入元素数组 */,
    input wire        [7:0]                    wr_raw_byte [DMA_LANES] /* 未经列有效掩码的原始低字节 */,
    input wire                                 wr_elem_valid [DMA_LANES] /* 各通道有效列掩码 */,
    input wire                                 wr_valid [DMA_LANES] /* DMA 返回各元素通道的写入有效标记 */,

    // ---- L1 group row-stream control ----
    // ctrl 一次性指定 L1 组的起始/终止 slot，cache_mgr 自主完成整组输出
    input wire                              l1_start,        // L1组发送启动脉冲
    input wire [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]   l1_slot_start,   // 起始 slot
    input wire [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]   l1_slot_end,     // 终止 slot（含，支持回绕）
    input wire                              l1_is_init,      // L1组 is_init 标记
    input wire                              l1_calc_done,    // L1组 calc_done 标记
    input wire [$clog2(SIZE + 1)-1:0]       slot_rows [SLOT_BLOCKS], // 每 slot 有效行数
    output wire [((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0] row_table_index [3] /* 当前读取与后续预读所需的三个缓存槽号 */,
    input wire [$clog2(SIZE+1)-1:0] row_table_value [3] /* 三个查询槽号返回的有效行数 */,
    output wire                              tile_done,       // 单 tile 输出完成
    output wire                              l1_done,         // L1组全部输出完成
    output wire                              ia_tile_start,   // 提前两个周期指示单 tile 首行

    // ---- Complete row and associated metadata ----
    output wire signed [DATA_WIDTH-1:0]         ia_out          [SIZE] /* 发送到脉动阵列的完整输入行 */,
    output wire                                 ia_row_valid /* 当前完整输入行有效 */,
    output wire                                 ia_is_init_data /* 当前有效行属于部分和初始化阶段 */,
    output wire                                 ia_calc_done /* 当前有效行完成最终归约累加 */
);

  // =====================================================================
  // 局部参数
  // =====================================================================

  logic [1:0] ram_port_wr_en_int;
  logic [RAM_WORD_ADDR_WIDTH-1:0] ram_port_wr_addr_int [0:1];
  logic [127:0] ram_port_wr_data_int [0:1];
  logic [15:0] ram_port_wr_mask_int [0:1];
  assign ram_port_wr_en = ram_port_wr_en_int;
  assign ram_port_wr_addr = ram_port_wr_addr_int;
  assign ram_port_wr_data = ram_port_wr_data_int;
  assign ram_port_wr_mask = ram_port_wr_mask_int;
  localparam int LOG2_SIZE     = $clog2(SIZE);
  localparam int RAM_DEPTH     = SLOT_BLOCKS * SIZE;
  localparam int ADDR_W        = $clog2(RAM_DEPTH);
  localparam bit p_compact_supported = (COMPACT_S8 != 0) && (DATA_WIDTH == 16);
  localparam int unsigned p_read_stages = p_compact_supported ? 3 : 2;
  logic compact_active;
  assign compact_active = p_compact_supported && compact_mode;

  // 行属性随读请求传递，连续发送不同 L1 组时仍对应各自的数据。
  typedef struct packed {
    logic valid;
    logic tile_first;
    logic tile_last;
    logic group_last;
    logic is_init;
    logic calc_done;
    logic compact;
    logic signed [p_compact_offset_width-1:0] offset;
  } read_metadata_t;
  read_metadata_t read_metadata_q [p_read_stages];

  // =====================================================================
  // 两个 128 位端口访问共享存储，紧凑格式每行使用一个存储字。
  // 普通格式每行使用两个连续存储字，元数据单独保存有效列范围。
  // =====================================================================
  // 写端口：LOAD 阶段从 AXI DMA 响应写入
  // Read every lane of the selected row in the same cycle.
  logic              ram_wr_en   [SIZE];
  logic signed [DATA_WIDTH-1:0] ram_wr_data [SIZE];

  logic              ram_rd_en   [SIZE];
  logic [ADDR_W-1:0] ram_rd_addr [SIZE];
  logic signed [DATA_WIDTH-1:0] ram_rd_raw_data [SIZE];
  logic signed [DATA_WIDTH-1:0] ram_rd_data [SIZE];

  // 紧凑路径只保留结果所需的有效位，普通路径复用同一数据寄存级。
  // 编译关闭紧凑功能时，数据直接使用同步 RAM 输出。
  localparam int unsigned p_sum_width =
      ((p_compact_offset_width > 8) ? p_compact_offset_width : 8) + 1;
  localparam int unsigned p_restore_width =
      (p_sum_width < DATA_WIDTH) ? p_sum_width : DATA_WIDTH;
  if (p_compact_supported) begin : g_read_register
    for (genvar lane = 0; lane < SIZE; lane++) begin : g_lane
      logic signed [DATA_WIDTH-1:0] data_q;
      logic [p_restore_width-1:0] restore_lhs, restore_rhs, restore_sum;
      logic [p_restore_width-1:0] restore_native_sum;

      always_ff @(posedge clk) begin
        if (read_metadata_q[1].valid) data_q <= ram_rd_raw_data[lane];
      end
      assign restore_lhs = p_restore_width'($signed(data_q[7:0]));
      assign restore_rhs = p_restore_width'(read_metadata_q[p_read_stages-1].offset);
      // 各通道的定宽加法直接使用原生表达式，移除 case(^...) 影子前缀加法器。
      assign restore_native_sum = restore_lhs + restore_rhs;
      assign restore_sum        = restore_native_sum;
      assign ram_rd_data[lane] = read_metadata_q[p_read_stages-1].compact ?
          DATA_WIDTH'($signed(restore_sum)) : data_q;
    end
  end else begin : g_read_direct
    assign ram_rd_data = ram_rd_raw_data;
  end

  generate if (1) begin : g_external_ram
    localparam int p_compact_lanes = (DMA_LANES < SIZE) ? DMA_LANES : SIZE;
    logic [1:0] write_en;
    logic [RAM_WORD_ADDR_WIDTH-1:0] write_addr [0:1];
    logic [127:0] write_data [0:1];
    logic [15:0] write_mask [0:1];
    logic [7:0] compact_empty_byte;
    logic [SIZE*8-1:0] compact_source_bytes, compact_shifted_bytes;
    logic [7:0] compact_input_byte [p_compact_lanes];
    logic [7:0] compact_write_byte [SIZE];

    // 严格按 p_compact_supported 隔离紧凑写数据计算，关闭 COMPACT_S8 时不生成任何紧凑加法与移位逻辑。
    if (p_compact_supported) begin : g_compact_write_prep
      assign compact_empty_byte = 8'(0 - compact_offset);
      for (genvar lane = 0; lane < p_compact_lanes; lane++) begin : g_compact_add
        // 原始字节偏移加法与列有效掩码并行计算，无效列直接选择 compact_empty_byte。
        logic [7:0] compact_raw_sum;
        assign compact_raw_sum = 8'(wr_raw_byte[lane] + compact_empty_byte);
        assign compact_input_byte[lane] = wr_elem_valid[lane] ? compact_raw_sum : compact_empty_byte;
      end
      for (genvar lane = 0; lane < SIZE; lane++) begin : g_compact_write
        if (lane < DMA_LANES) begin : g_source
          assign compact_source_bytes[lane*8 +: 8] = compact_input_byte[lane];
        end else begin : g_unused_source
          assign compact_source_bytes[lane*8 +: 8] = 8'd0;
        end
        assign compact_write_byte[lane] = ram_wr_en[lane] ?
            compact_shifted_bytes[lane*8 +: 8] : compact_empty_byte;
      end
      if (p_dma_source_layout && SIZE == 16 && DATA_WIDTH == 16 && BUS_WIDTH == 64 && DMA_LANES == 8) begin : g_dma_compact_layout
        logic [119:0] compact_group_data;

        // 八个紧凑字节支持任意列起点，跨过半行的部分保留到第二次移位。
        assign compact_group_data =
            120'(compact_source_bytes[63:0]) << (int'(wr_col_base[2:0]) * 8);
        assign compact_shifted_bytes =
            128'(compact_group_data) << (int'(wr_col_base[3]) * 64);
      end else if ((DMA_LANES > 0) && ((DMA_LANES & (DMA_LANES - 1)) == 0)) begin : g_pow2_compact_layout
        localparam int unsigned DMA_IDX_W = (DMA_LANES <= 1) ? 1 : $clog2(DMA_LANES);
        for (genvar lane = 0; lane < SIZE; lane++) begin : g_compact_lane_mux
          logic [DMA_IDX_W-1:0] src_idx;
          assign src_idx = DMA_IDX_W'(lane) - wr_col_base[DMA_IDX_W-1:0];
          assign compact_shifted_bytes[lane*8 +: 8] = compact_input_byte[src_idx];
        end
      end else begin : g_general_compact_layout
        assign compact_shifted_bytes = compact_source_bytes << (int'(wr_col_base) * 8);
      end
    end else begin : g_no_compact_write_prep
      assign compact_empty_byte    = 8'd0;
      assign compact_source_bytes  = '0;
      assign compact_shifted_bytes = '0;
      for (genvar lane = 0; lane < p_compact_lanes; lane++) begin : g_zero_in
        assign compact_input_byte[lane] = 8'd0;
      end
      for (genvar lane = 0; lane < SIZE; lane++) begin : g_zero_wr
        assign compact_write_byte[lane] = 8'd0;
      end
    end
    // 写命令在同一时钟沿保存地址与掩码，未写入的端口保持原命令。
    always_ff @(posedge clk) begin
      if(!rst_n) ram_port_wr_en_int<='0;
      else ram_port_wr_en_int<=write_en;
      for(int port_index=0;port_index<2;port_index++) begin
        if(write_en[port_index]) begin
          ram_port_wr_addr_int[port_index]<=write_addr[port_index];
          if (!(p_shared_write_stage && SIZE == 16 && DATA_WIDTH == 16))
            ram_port_wr_mask_int[port_index]<=write_mask[port_index];
        end
      end
    end

    if (p_shared_write_stage && SIZE == 16 && DATA_WIDTH == 16) begin : g_port_write_stage
      localparam int unsigned INPUT_LANES = (DMA_LANES < 16) ? DMA_LANES : 16;
      logic [INPUT_LANES*16-1:0] input_data, input_data_q;
      logic [INPUT_LANES-1:0] input_mask, input_mask_q;
      logic [15:0] row_mask;
      logic [3:0] column_q;
      logic [7:0] empty_byte_q;
      logic compact_q;

      // 两个写端口共用同一拍输入，仅寄存有效 DMA_LANES 通道以消除高位死触发器。
      // 端口写使能、地址和字节掩码共同决定本拍实际写入的内容。
      for (genvar lane = 0; lane < INPUT_LANES; lane++) begin : g_input_pack
        assign input_data[lane*16 +: 16] = wr_data[lane];
        assign input_mask[lane] = wr_valid[lane];
      end
      always_ff @(posedge clk) begin
        input_data_q <= input_data;
        input_mask_q <= input_mask;
        column_q <= wr_col_base;
      end
      if (p_compact_supported) begin : g_compact_stage_reg
        always_ff @(posedge clk) begin
          empty_byte_q <= compact_empty_byte;
          compact_q    <= compact_active;
        end
      end else begin : g_no_compact_stage_reg
        assign empty_byte_q = 8'd0;
        assign compact_q    = 1'b0;
      end
      // 字节掩码与数据共同使用本拍保存的原始通道和列位置。
      // ram_port_wr_en_int 指定有效写命令，两个物理端口在同一周期接收掩码和数据。
      for (genvar lane = 0; lane < 8; lane++) begin : g_byte_mask
        assign ram_port_wr_mask_int[0][lane*2 +: 2] = (p_compact_supported && compact_q) ?
            row_mask[lane*2 +: 2] : {2{row_mask[lane]}};
        assign ram_port_wr_mask_int[1][lane*2 +: 2] =
            {2{row_mask[lane+8] && !(p_compact_supported && compact_q)}};
      end
      assign row_mask = 16'(input_mask_q) << column_q;
      if (DMA_LANES == 8 && !p_zero_masked_write_data) begin : g_mask_qualified_data
        logic [255:0] repeated_data, shifted_data;
        logic [127:0] rotated_data;
        assign repeated_data = {input_data_q[127:0], input_data_q[127:0]};
        assign shifted_data = repeated_data << (int'(column_q[2:0]) * 16);
        assign rotated_data = shifted_data[255:128];
        if (p_compact_supported) begin : g_compact_mux
          // 8 路循环旋转后的低字节直接完成偏移加法，消除独立的 256-bit 桶形移位器与 8 路冗余加法器。
          logic [7:0] rotated_compact_byte [8];
          logic [127:0] compact_data;
          for (genvar j = 0; j < 8; j++) begin : g_rot_compact_add
            assign rotated_compact_byte[j] = rotated_data[j*16 +: 8] + empty_byte_q;
          end
          // !p_zero_masked_write_data 下未写入字节由 ram_port_wr_mask_int[0] 门控，省去 128-bit 掩码复用。
          for (genvar lane = 0; lane < 16; lane++) begin : g_rot_compact_sel
            assign compact_data[lane*8 +: 8] = rotated_compact_byte[lane % 8];
          end
          assign ram_shared_wr_data      = compact_q ? compact_data : rotated_data;
          assign ram_port_wr_data_int[0] = ram_shared_wr_data;
          assign ram_port_wr_data_int[1] = rotated_data;
        end else begin : g_wide_only
          assign ram_shared_wr_data      = rotated_data;
          assign ram_port_wr_data_int[0] = rotated_data;
          assign ram_port_wr_data_int[1] = rotated_data;
        end
      end else begin : g_zero_masked_data
        logic [255:0] wide_source, wide_row;
        logic [127:0] compact_data;
        for (genvar lane = 0; lane < 16; lane++) begin : g_lane
          if (lane < INPUT_LANES) begin : g_input
            assign wide_source[lane*16 +: 16] = input_mask_q[lane] ?
                input_data_q[lane*16 +: 16] : 16'd0;
          end else begin : g_padding
            assign wide_source[lane*16 +: 16] = 16'd0;
          end
          if (p_compact_supported) begin : g_compact_lane
            logic [7:0] shifted_compact_byte;
            assign shifted_compact_byte = wide_row[lane*16 +: 8] + empty_byte_q;
            assign compact_data[lane*8 +: 8] = row_mask[lane] ?
                shifted_compact_byte : empty_byte_q;
          end else begin : g_no_compact_lane
            assign compact_data[lane*8 +: 8] = 8'd0;
          end
        end
        assign wide_row = wide_source << (int'(column_q) * 16);
        assign ram_port_wr_data_int[0] = compact_q ? compact_data : wide_row[127:0];
        assign ram_port_wr_data_int[1] = wide_row[255:128];
        assign ram_shared_wr_data = ram_port_wr_en_int[1] ? ram_port_wr_data_int[1] : ram_port_wr_data_int[0];
      end
    end else begin : g_port_data_register
      for (genvar port_index = 0; port_index < 2; port_index++) begin : g_port
        always_ff @(posedge clk) begin
          if (write_en[port_index]) ram_port_wr_data_int[port_index] <= write_data[port_index];
        end
      end
      assign ram_shared_wr_data = '0;
    end

    wire [RAM_WORD_ADDR_WIDTH-1:0] write_row_word =
        RAM_WORD_ADDR_WIDTH'({wr_slot, wr_row}) << (compact_active ? 0 : 1);
    wire [RAM_WORD_ADDR_WIDTH-1:0] read_row_word =
        RAM_WORD_ADDR_WIDTH'(ram_rd_addr[0]) << (read_metadata_q[0].compact ? 0 : 1);
    assign write_addr[0] = write_row_word;
    assign write_addr[1] = {write_row_word[RAM_WORD_ADDR_WIDTH-1:1], 1'b1};
    assign ram_port_rd_en = {ram_rd_en[0] && !read_metadata_q[0].compact, ram_rd_en[0]};
    assign ram_port_rd_addr[0] = read_row_word;
    assign ram_port_rd_addr[1] = {read_row_word[RAM_WORD_ADDR_WIDTH-1:1], 1'b1};
    // 常量列区间提前判断输入通道属于哪个端口，写使能不等待完整掩码排列。
    if (SIZE == 16 && DATA_WIDTH == 16) begin : g_write_port_range
      logic [SIZE-1:0] write_first_half, write_second_half, write_compact_row;

      for (genvar lane = 0; lane < SIZE; lane++) begin : g_lane
        if (lane < DMA_LANES) begin : g_input
          assign write_compact_row[lane] = wr_valid[lane] && wr_col_base <= LOG2_SIZE'(SIZE-1-lane);
          if (lane < 8) begin : g_first_source
            assign write_first_half[lane] = wr_valid[lane] && wr_col_base <= LOG2_SIZE'(7-lane);
            assign write_second_half[lane] = wr_valid[lane] &&
                wr_col_base >= LOG2_SIZE'(8-lane) && wr_col_base <= LOG2_SIZE'(15-lane);
          end else begin : g_second_source
            assign write_first_half[lane] = 1'b0;
            assign write_second_half[lane] = wr_valid[lane] && wr_col_base <= LOG2_SIZE'(15-lane);
          end
        end else begin : g_unused_source
          assign write_first_half[lane] = 1'b0;
          assign write_second_half[lane] = 1'b0;
          assign write_compact_row[lane] = 1'b0;
        end
      end
      assign write_en[0] = compact_active ? (|write_compact_row) : (|write_first_half);
      assign write_en[1] = !compact_active && (|write_second_half);
    end else begin : g_write_port_mask
      assign write_en[0] = |write_mask[0];
      assign write_en[1] = |write_mask[1];
    end
    for (genvar lane = 0; lane < SIZE; lane++) begin : g_write_lane
      if (lane < 8) begin : g_first_half
        assign write_data[0][lane*16 +: 16] = compact_active ?
            {compact_write_byte[lane*2+1], compact_write_byte[lane*2]} : ram_wr_data[lane];
        assign write_mask[0][lane*2 +: 2] = compact_active ?
            {ram_wr_en[lane*2+1], ram_wr_en[lane*2]} : {2{ram_wr_en[lane]}};
      end else begin : g_second_half
        assign write_data[1][(lane-8)*16 +: 16] = ram_wr_data[lane];
        assign write_mask[1][(lane-8)*2 +: 2] = {2{ram_wr_en[lane] && !compact_active}};
      end
      // compact 模式下输出级仅读取低 8 位并由 restore_sum 符号扩展，高 8 位无需门控清零，省去 128 LUT。
      assign ram_rd_raw_data[lane] = {
          ram_port_rd_data[lane/8][(lane%8)*16 + 8 +: 8],
          read_metadata_q[1].compact ?
              ram_port_rd_data[0][lane*8 +: 8] :
              ram_port_rd_data[lane/8][(lane%8)*16 +: 8]
      };
    end
`ifdef NPU_SIM_ASSERT
    initial begin
      assert (SIZE == 16 && DATA_WIDTH == 16)
        else $fatal(1, "External IA RAM requires sixteen 16-bit lanes");
    end
`endif
  end endgenerate

  // =====================================================================
  // 写逻辑：将 wr_data/wr_valid 分派到对应的 RAM bank
  // =====================================================================
  localparam int p_row_data_width = SIZE * DATA_WIDTH;
  logic [p_row_data_width-1:0] write_source_data;
  logic [p_row_data_width-1:0] write_shifted_data;
  logic [SIZE-1:0] write_source_mask;
  logic [SIZE-1:0] write_shifted_mask;

  // 一次列偏移同时排列整组数据与有效位，超出当前行的数据自然移出。
  for (genvar lane = 0; lane < SIZE; lane++) begin : g_write_source
    if (lane < DMA_LANES) begin : g_input
      assign write_source_data[lane*DATA_WIDTH+:DATA_WIDTH] = wr_valid[lane] ? wr_data[lane] : '0;
      assign write_source_mask[lane] = wr_valid[lane];
    end else begin : g_padding
      assign write_source_data[lane*DATA_WIDTH+:DATA_WIDTH] = '0;
      assign write_source_mask[lane] = 1'b0;
    end
  end
  if (p_dma_source_layout && SIZE == 16 && DATA_WIDTH == 16 && BUS_WIDTH == 64 && DMA_LANES == 8) begin : g_dma_write_layout
    logic [239:0] write_group_data;

    // 八个输入通道同时移动，完整保留卷积输出的所有有效元素。
    // 局部列偏移与跨八列偏移分别处理，越过第十五列的数据自然移出。
    assign write_group_data =
        240'(write_source_data[127:0]) << (int'(wr_col_base[2:0]) * 16);
    assign write_shifted_data =
        256'(write_group_data) << (int'(wr_col_base[3]) * 128);
  end else begin : g_general_write_layout
    assign write_shifted_data = write_source_data << (int'(wr_col_base) * DATA_WIDTH);
  end
  assign write_shifted_mask = write_source_mask << wr_col_base;
  for (genvar col = 0; col < SIZE; col++) begin : g_write_select
    assign ram_wr_en[col] = write_shifted_mask[col];
    assign ram_wr_data[col] = write_shifted_data[col*DATA_WIDTH+:DATA_WIDTH];
  end

  // =====================================================================
  // Consecutive complete rows across all slots of one L1 group.
  // =====================================================================
  //
  // The common read address is registered once before the synchronous RAM.
  //
  localparam int SLOT_W = (SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS);
  localparam int ROW_CNT_W = $clog2(SIZE + 1);
  logic [ROW_CNT_W-1:0] slot_written_cols [SLOT_BLOCKS];
  logic [ROW_CNT_W-1:0] write_extent, write_extent_physical, read_extent_q, output_extent;
  logic any_lane_write, physical_lane_write;
  logic [SIZE-1:0] write_last_column;
  assign physical_lane_write = |write_shifted_mask;
  // 有效位已经排列到物理列，最高有效列直接编码本次写入范围。
  for (genvar col = 0; col < SIZE; col++) begin : g_write_extent_last
    if (col + 1 < SIZE) begin : g_has_later_column
      assign write_last_column[col] = write_shifted_mask[col] && !(|write_shifted_mask[SIZE-1:col+1]);
    end else begin : g_final_column
      assign write_last_column[col] = write_shifted_mask[col];
    end
  end
  for (genvar bit_index = 0; bit_index < ROW_CNT_W; bit_index++) begin : g_write_extent_bit
    logic [SIZE-1:0] column_matches;

    for (genvar col = 0; col < SIZE; col++) begin : g_column
      assign column_matches[col] = write_last_column[col] && (((col + 1) >> bit_index) & 1) != 0;
    end
    assign write_extent_physical[bit_index] = |column_matches;
  end
  if (SIZE <= 32 && DMA_LANES < SIZE) begin : g_input_write_extent
    localparam int p_extent_width = LOG2_SIZE + 1;
    logic [DMA_LANES-1:0] eligible_lane;
    logic [p_extent_width-1:0] max_lane_p1;
    logic [ROW_CNT_W-1:0] encoded_extent;

    // 仅对有效行内通道做优先编码，再用单个加法器计算结束列，替代 DMA_LANES 路并行加法器。
    for (genvar lane = 0; lane < DMA_LANES; lane++) begin : g_lane
      assign eligible_lane[lane] = wr_valid[lane] && wr_col_base <= LOG2_SIZE'(SIZE-1-lane);
    end
    always_comb begin
      logic [p_extent_width-1:0] lane_val;
      max_lane_p1 = '0;
      for (int lane = 0; lane < DMA_LANES; lane++) begin
        lane_val = p_extent_width'(lane + 1);
        if (eligible_lane[lane]) max_lane_p1 = lane_val;
      end
    end
    assign encoded_extent = ROW_CNT_W'({1'b0, wr_col_base} + max_lane_p1);
    // 已知列偏移直接使用原始通道编码，未知偏移保留完整移位表达式。
    always_comb begin
      write_extent = write_extent_physical;
      any_lane_write = physical_lane_write;
      case (5'(wr_col_base))
        5'd0, 5'd1, 5'd2, 5'd3, 5'd4, 5'd5, 5'd6, 5'd7,
        5'd8, 5'd9, 5'd10, 5'd11, 5'd12, 5'd13, 5'd14, 5'd15,
        5'd16, 5'd17, 5'd18, 5'd19, 5'd20, 5'd21, 5'd22, 5'd23,
        5'd24, 5'd25, 5'd26, 5'd27, 5'd28, 5'd29, 5'd30, 5'd31:
          begin
            write_extent = encoded_extent;
            any_lane_write = |eligible_lane;
          end
        default: ;
      endcase
    end
  end else begin : g_physical_write_extent
    assign write_extent = write_extent_physical;
    assign any_lane_write = physical_lane_write;
  end
  always_ff @(posedge clk) begin
    if (rst_n && any_lane_write && wr_row=='0)
      slot_written_cols[wr_slot]<=write_extent;
    if (!rst_n) read_extent_q<='0;
    else if (ram_rd_en[0])
      read_extent_q<=slot_written_cols[SLOT_W'(ram_rd_addr[0] >> LOG2_SIZE)];
  end
  wire [31:0] active_cache_blocks = cfg_cache_blocks == 0 ? 32'(CACHE_BLOCKS) : cfg_cache_blocks;
  // 预计算掩码与上层配置同时更新，读写槽号共用此映射。
  wire [SLOT_W-1:0] slot_mask = p_precomputed_slot_mask ? cfg_slot_mask :
      compact_active
      ? SLOT_W'((active_cache_blocks << 1) - 1) : SLOT_W'(active_cache_blocks - 1);

  logic l1_issue_active;                  // 仍有行需要在 col0 发射
  logic [SLOT_W-1:0] issue_slot_r;       // 当前正在发射的 slot
  logic [SLOT_W-1:0] l1_slot_end_r;
  logic [ROW_CNT_W-1:0] issue_row_idx_r; // 当前 slot 下一次发射的行号
  logic [ROW_CNT_W-1:0] issue_rows_r;    // 当前 slot 总有效行数
  logic send_is_init_r;
  logic send_calc_done_r;

  // col0 源信号（每拍最多发射 1 行）
  logic              src_rd_en;
  logic [ADDR_W-1:0] src_rd_addr;
  logic              src_tile_last;
  logic              src_tile_first;
  logic              src_l1_last;

  logic              start_issue_now;
  logic [SLOT_W-1:0] issue_slot_now;
  logic [ROW_CNT_W-1:0] issue_row_idx_now;
  logic [ROW_CNT_W-1:0] issue_rows_now;
  logic [ROW_CNT_W-1:0] issue_row_idx_inc_now;
  logic [ROW_CNT_W-1:0] slot_rows_start_now;
  logic [ROW_CNT_W-1:0] slot_rows_next_now;
  logic [SLOT_W-1:0]   l1_slot_end_now;
  logic [SLOT_W-1:0]   next_issue_slot_now;
  logic [SLOT_W-1:0] next_issue_slot, start_next_slot;
  logic [ROW_CNT_W-1:0] start_next_rows, active_next_rows;
  logic issue_row_is_last;
  // 行末直接检查加一等式，输入位进位和比较并行求解。
  assign issue_row_is_last = ((issue_row_idx_r + ROW_CNT_W'(1)) == issue_rows_r);
  // 起始组和正在发送的组并行读取下一槽行数，状态选择只位于末级。
  // 固定加一的每一位只取决于低位全一条件，起始槽和当前槽并行计算。
  for (genvar bit_index = 0; bit_index < SLOT_W; bit_index++) begin : g_next_slot
    if (SLOT_BLOCKS <= 1) begin : g_single
      assign start_next_slot[bit_index] = 1'b0;
      assign next_issue_slot[bit_index] = 1'b0;
    end else if (bit_index == 0) begin : g_first
      assign start_next_slot[bit_index] = slot_mask[bit_index] && !l1_slot_start[bit_index];
      assign next_issue_slot[bit_index] = slot_mask[bit_index] && !issue_slot_r[bit_index];
    end else begin : g_upper
      assign start_next_slot[bit_index] = slot_mask[bit_index] &&
          (l1_slot_start[bit_index] ^ (&l1_slot_start[bit_index-1:0]));
      assign next_issue_slot[bit_index] = slot_mask[bit_index] &&
          (issue_slot_r[bit_index] ^ (&issue_slot_r[bit_index-1:0]));
    end
  end
  assign row_table_index[0] = (l1_slot_start - slot_base) & slot_mask;
  assign row_table_index[1] = (start_next_slot - slot_base) & slot_mask;
  assign row_table_index[2] = (next_issue_slot - slot_base) & slot_mask;
  if (p_indexed_slot_rows) begin : g_indexed_rows
    assign slot_rows_start_now = row_table_value[0];
    assign start_next_rows = row_table_value[1];
    assign active_next_rows = row_table_value[2];
  end else begin : g_parallel_rows
    assign slot_rows_start_now = ROW_CNT_W'(slot_rows[row_table_index[0]]);
    assign start_next_rows = ROW_CNT_W'(slot_rows[row_table_index[1]]);
    assign active_next_rows = ROW_CNT_W'(slot_rows[row_table_index[2]]);
  end

  always_comb begin
    start_issue_now   = l1_start && !l1_issue_active;
    issue_slot_now    = start_issue_now ? l1_slot_start : issue_slot_r;
    issue_row_idx_now = start_issue_now ? '0 : issue_row_idx_r;
    l1_slot_end_now   = start_issue_now ? l1_slot_end : l1_slot_end_r;
    next_issue_slot_now = (SLOT_BLOCKS <= 1) ? '0 : ((issue_slot_now + SLOT_W'(1)) & slot_mask);
    slot_rows_next_now = start_issue_now ? start_next_rows : active_next_rows;
    issue_rows_now    = start_issue_now ? slot_rows_start_now : issue_rows_r;
    issue_row_idx_inc_now = issue_row_idx_now + ROW_CNT_W'(1);

    src_rd_en       = 1'b0;
    src_rd_addr     = '0;
    src_tile_last   = 1'b0;
    src_tile_first  = 1'b0;
    src_l1_last     = 1'b0;

    if (start_issue_now || (l1_issue_active)) begin
      src_rd_en     = 1'b1;
      src_rd_addr   = ADDR_W'({issue_slot_now, LOG2_SIZE'(issue_row_idx_now)});
      src_tile_last = (issue_row_idx_inc_now == issue_rows_now);
      src_tile_first= (issue_row_idx_now == '0);
      src_l1_last   = src_tile_last && (issue_slot_now == l1_slot_end_now);
    end
  end

  // Registered read controls are identical for every lane.
  logic              rd_en_pipe_q;
  logic [ADDR_W-1:0] rd_addr_pipe_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      l1_issue_active <= 1'b0;
      rd_en_pipe_q    <= 1'b0;
    end else begin
      if (l1_start && !l1_issue_active) begin
        if (slot_rows_start_now == ROW_CNT_W'(1) && (l1_slot_start == l1_slot_end)) begin
          l1_issue_active <= 1'b0;
        end else begin
          l1_issue_active <= 1'b1;
        end
      end else if (l1_issue_active && issue_row_is_last && (issue_slot_r == l1_slot_end_r)) begin
        l1_issue_active <= 1'b0;
      end
      rd_en_pipe_q <= src_rd_en;
    end
  end

  // 地址与发射上下文寄存器均在 l1_start / src_rd_en 时装载，无复位以压缩控制集。
  always_ff @(posedge clk) begin
    if (l1_start && !l1_issue_active) begin
      l1_slot_end_r   <= l1_slot_end;
      send_is_init_r  <= l1_is_init;
      send_calc_done_r<= l1_calc_done;
      if (slot_rows_start_now == ROW_CNT_W'(1) && (l1_slot_start != l1_slot_end)) begin
        issue_slot_r    <= next_issue_slot_now;
        issue_row_idx_r <= '0;
        issue_rows_r    <= slot_rows_next_now;
      end else begin
        issue_slot_r    <= l1_slot_start;
        issue_row_idx_r <= ROW_CNT_W'(1);
        issue_rows_r    <= slot_rows_start_now;
      end
    end else if (l1_issue_active) begin
      if (issue_row_is_last) begin
        if (issue_slot_r != l1_slot_end_r) begin
          issue_slot_r    <= next_issue_slot;
          issue_row_idx_r <= '0;
          issue_rows_r    <= slot_rows_next_now;
        end
      end else begin
        issue_row_idx_r <= issue_row_idx_r + ROW_CNT_W'(1);
      end
    end
    if (src_rd_en) begin
      rd_addr_pipe_q <= src_rd_addr;
    end
  end

  // =====================================================================
  // RAM 读地址生成（所有通道共用同一拍读命令）
  // =====================================================================
  always_comb begin
    for (int j = 0; j < SIZE; j++) begin
      ram_rd_en[j]   = rd_en_pipe_q;
      ram_rd_addr[j] = rd_addr_pipe_q;
    end
  end

  // 行属性与数据使用相同的寄存器级数，仅 valid 位复位清空，载荷位无复位以压缩控制集。
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int stage = 0; stage < p_read_stages; stage++)
        read_metadata_q[stage].valid <= 1'b0;
    end else begin
      read_metadata_q[0].valid <= src_rd_en;
      for (int stage = 1; stage < p_read_stages; stage++)
        read_metadata_q[stage].valid <= read_metadata_q[stage-1].valid;
    end
  end

  always_ff @(posedge clk) begin
    read_metadata_q[0].tile_first <= src_tile_first;
    read_metadata_q[0].tile_last  <= src_tile_last;
    read_metadata_q[0].group_last <= src_l1_last;
    read_metadata_q[0].is_init    <= start_issue_now ? l1_is_init : send_is_init_r;
    read_metadata_q[0].calc_done  <= start_issue_now ? l1_calc_done : send_calc_done_r;
    read_metadata_q[0].compact    <= compact_active;
    read_metadata_q[0].offset     <= p_compact_supported ?
        compact_offset[p_compact_offset_width-1:0] : '0;
    for (int stage = 1; stage < p_read_stages; stage++) begin
      read_metadata_q[stage].tile_first <= read_metadata_q[stage-1].tile_first;
      read_metadata_q[stage].tile_last  <= read_metadata_q[stage-1].tile_last;
      read_metadata_q[stage].group_last <= read_metadata_q[stage-1].group_last;
      read_metadata_q[stage].is_init    <= read_metadata_q[stage-1].is_init;
      read_metadata_q[stage].calc_done  <= read_metadata_q[stage-1].calc_done;
      read_metadata_q[stage].compact    <= read_metadata_q[stage-1].compact;
      read_metadata_q[stage].offset     <= read_metadata_q[stage-1].offset;
    end
  end

  if (p_compact_supported) begin : g_extent_register
    logic [ROW_CNT_W-1:0] extent_q;
    always_ff @(posedge clk) begin
      if (read_metadata_q[1].valid) extent_q <= read_extent_q;
    end
    assign output_extent = extent_q;
    assign ia_tile_start = read_metadata_q[0].valid && read_metadata_q[0].tile_first;
  end else begin : g_extent_direct
    assign output_extent = read_extent_q;
    assign ia_tile_start = src_rd_en && src_tile_first;
  end

  // 无效周期输出零，未写入列不参与阵列计算。
  for (genvar lane = 0; lane < SIZE; lane++) begin : g_output
    assign ia_out[lane] = ia_row_valid && ROW_CNT_W'(lane) < output_extent ?
        ram_rd_data[lane] : '0;
  end
  assign ia_row_valid = read_metadata_q[p_read_stages-1].valid;
  assign ia_is_init_data = ia_row_valid && read_metadata_q[p_read_stages-1].is_init;
  assign ia_calc_done = ia_row_valid && read_metadata_q[p_read_stages-1].calc_done;
  assign tile_done = ia_row_valid && read_metadata_q[p_read_stages-1].tile_last;
  assign l1_done = ia_row_valid && read_metadata_q[p_read_stages-1].group_last;

endmodule

`default_nettype wire
