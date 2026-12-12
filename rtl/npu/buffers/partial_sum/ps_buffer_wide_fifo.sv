// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 按帧保存输入数据和实际帧长，回放请求按帧顺序读取同步存储器。
module ps_buffer_wide_fifo #(
    parameter int unsigned DEPTH       = 16,
    parameter int unsigned DATA_WIDTH  = 512,
    parameter int unsigned FRAME_COUNT = 1,
    parameter int unsigned MAX_FRAME_LEN = DEPTH
) (
    input wire                  clk /* 工作时钟 */,
    input wire                  rst_n /* 低有效复位 */,
    input wire [DATA_WIDTH-1:0] data_in /* 本周期写入的完整部分和行 */,
    input wire                  input_valid_i /* 本周期输入部分和行有效 */,
    input wire                  ia_l1_switch_i /* 当前输入复用分组结束并提交存储帧 */,
    input wire                  send_ia_trigger_i /* 启动下一部分和帧的顺序回放 */,
    input wire                  replay_enable_i /* 允许按照输入分组节奏读取已保存部分和 */,
    output wire [DATA_WIDTH-1:0] data_out /* 同步读出的完整部分和行 */,
    output wire capacity_fault /* 写入帧数量或帧长度超过存储容量 */,
    output wire replay_ready /* 下一部分和帧已完整保存并可回放 */
);
    localparam int unsigned ADDR_W      = (DEPTH <= 1) ? 1 : $clog2(DEPTH);
    localparam int unsigned CNT_W       = (DEPTH <= 1) ? 1 : $clog2(DEPTH + 1);
    localparam int unsigned FRAME_IDX_W = (FRAME_COUNT <= 1) ? 1 : $clog2(FRAME_COUNT);
    localparam int unsigned FRAME_CNT_W = (FRAME_COUNT < 1) ? 1 : $clog2(FRAME_COUNT + 1);
    localparam int unsigned FRAME_LEN_W = (MAX_FRAME_LEN <= 1) ? 1 : $clog2(MAX_FRAME_LEN + 1);
    localparam int unsigned EXT_W       = CNT_W + 1;

    localparam logic [ADDR_W-1:0]      DEPTH_LAST_ADDR = ADDR_W'(DEPTH - 1);
    localparam logic [CNT_W-1:0]       DEPTH_COUNT     = CNT_W'(DEPTH);
    localparam logic [FRAME_CNT_W-1:0] FRAME_COUNT_C   = FRAME_CNT_W'(FRAME_COUNT);

    logic [ADDR_W-1:0]      write_ptr;
    logic [ADDR_W-1:0]      read_ptr;
    logic [ADDR_W-1:0]      write_base;
    logic [ADDR_W-1:0]      read_base;
    logic [FRAME_LEN_W-1:0] frame_len;
    logic [FRAME_LEN_W-1:0] frame_len_fifo [FRAME_COUNT];
    logic [FRAME_IDX_W-1:0] frame_wr_ptr;
    logic [FRAME_IDX_W-1:0] frame_rd_ptr;
    logic [FRAME_CNT_W-1:0] frame_count;
    logic [FRAME_LEN_W-1:0] replay_count;
    logic                   ia_l1_switch_i_d;
    logic                   send_ia_trigger_i_d;

    logic                   ram_write_en;
    logic                   ram_read_en;
    logic [ADDR_W-1:0]      ram_write_addr;
    logic [ADDR_W-1:0]      ram_read_addr;
    logic [CNT_W-1:0]       write_ptr_ext;
    logic [FRAME_LEN_W-1:0] frame_len_next;
    logic [FRAME_LEN_W-1:0] replay_frame_len;
    logic [DATA_WIDTH-1:0]  ram_read_data;
    logic [CNT_W:0]         ram_write_addr_ext;
    logic [CNT_W:0]         write_base_next_ext;
    logic [CNT_W:0]         read_base_next_ext;
    logic [ADDR_W-1:0]      write_base_next;
    logic [ADDR_W-1:0]      read_base_next;
    logic [ADDR_W-1:0]      read_ptr_inc;
    logic [FRAME_IDX_W-1:0] frame_wr_ptr_inc;
    logic [FRAME_IDX_W-1:0] frame_rd_ptr_inc;

    assign replay_ready = (frame_count != '0) && (replay_count == '0);
    assign ram_write_en   = rst_n && input_valid_i;
    assign ram_read_en    = rst_n && (replay_count != '0);
    assign ram_read_addr  = read_ptr;
    assign write_ptr_ext  = write_ptr;
    assign frame_len_next = input_valid_i
                          ? FRAME_LEN_W'(write_ptr_ext + CNT_W'(1))
                          : FRAME_LEN_W'(write_ptr_ext);
    assign frame_len      = (frame_count != '0) ? frame_len_fifo[frame_rd_ptr] : '0;
    assign replay_frame_len = (frame_count != '0) ? frame_len : frame_len_next;

    assign ram_write_addr_ext = EXT_W'(write_base) + EXT_W'(write_ptr);
    assign write_base_next_ext = EXT_W'(write_base) + EXT_W'(frame_len_next);
    assign read_base_next_ext = EXT_W'(read_base) + EXT_W'(replay_frame_len);
    assign ram_write_addr = (ram_write_addr_ext >= EXT_W'(DEPTH_COUNT)) ?
                            ADDR_W'(ram_write_addr_ext - EXT_W'(DEPTH_COUNT)) :
                            ADDR_W'(ram_write_addr_ext);
    assign write_base_next = (write_base_next_ext >= EXT_W'(DEPTH_COUNT)) ?
                             ADDR_W'(write_base_next_ext - EXT_W'(DEPTH_COUNT)) :
                             ADDR_W'(write_base_next_ext);
    assign read_base_next = (read_base_next_ext >= EXT_W'(DEPTH_COUNT)) ?
                            ADDR_W'(read_base_next_ext - EXT_W'(DEPTH_COUNT)) :
                            ADDR_W'(read_base_next_ext);
    assign read_ptr_inc = (read_ptr == DEPTH_LAST_ADDR) ? '0 : (read_ptr + 1'b1);
    assign frame_wr_ptr_inc = (FRAME_COUNT <= 1) ? '0 :
                              ((frame_wr_ptr == FRAME_IDX_W'(FRAME_COUNT - 1)) ?
                               '0 : (frame_wr_ptr + 1'b1));
    assign frame_rd_ptr_inc = (FRAME_COUNT <= 1) ? '0 :
                              ((frame_rd_ptr == FRAME_IDX_W'(FRAME_COUNT - 1)) ?
                               '0 : (frame_rd_ptr + 1'b1));

`ifdef ASIC_SRAM
    logic replay_data_valid;
    assign data_out = replay_data_valid ? ram_read_data : '0;
`else
    // u_ps_fifo_ram uses ZERO_ON_IDLE=1 (BRAM synchronous output reset when
    // !ram_read_en), eliminating 512 external LUT2 output-gating cells.
    assign data_out = ram_read_data;
`endif

    assign capacity_fault = 1'b0;
    ps_buffer_exact_ram #(
        .DEPTH(DEPTH),
        .DATA_WIDTH(DATA_WIDTH),
        .ADDR_WIDTH (ADDR_W),
        .ZERO_ON_IDLE(1'b1)
    ) u_ps_fifo_ram (
        .clk   (clk),
        .ena   (1'b1),
        .enb   (ram_read_en),
        .wea   (ram_write_en),
        .addra (ram_write_addr),
        .dia   (data_in),
        .addrb (ram_read_addr),
        .dob   (ram_read_data)
    );

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            write_ptr           <= '0;
            read_ptr            <= '0;
            write_base          <= '0;
            read_base           <= '0;
            frame_wr_ptr        <= '0;
            frame_rd_ptr        <= '0;
            frame_count         <= '0;
            replay_count        <= '0;
            ia_l1_switch_i_d    <= 1'b0;
            send_ia_trigger_i_d <= 1'b0;
`ifdef ASIC_SRAM
            replay_data_valid   <= 1'b0;
`endif
            for (int frame_i = 0; frame_i < FRAME_COUNT; frame_i++) begin
                frame_len_fifo[frame_i] <= '0;
            end
        end else begin
            logic push_frame;
            logic pop_frame;

            // 切换与回放请求均按上升沿接收，同周期入队和出队保持帧计数。
            push_frame = ia_l1_switch_i && !ia_l1_switch_i_d && (frame_len_next != '0);
            pop_frame  = send_ia_trigger_i && !send_ia_trigger_i_d &&
                         replay_enable_i && ((frame_count != '0) || push_frame) &&
                         (replay_count == '0);

            ia_l1_switch_i_d    <= ia_l1_switch_i;
            send_ia_trigger_i_d <= send_ia_trigger_i;
`ifdef ASIC_SRAM
            replay_data_valid   <= ram_read_en;
`endif

            if (input_valid_i) begin
                write_ptr <= write_ptr + 1'b1;
            end

            if (ia_l1_switch_i && !ia_l1_switch_i_d) begin
                if (frame_len_next != '0) begin
                    frame_len_fifo[frame_wr_ptr] <= frame_len_next;
                    frame_wr_ptr <= frame_wr_ptr_inc;
                    write_base   <= write_base_next;
                end
                write_ptr    <= '0;
            end

            if (send_ia_trigger_i && !send_ia_trigger_i_d) begin
                if (pop_frame) begin
                    read_ptr     <= read_base;
                    read_base    <= read_base_next;
                    replay_count <= replay_frame_len;
                    frame_rd_ptr <= frame_rd_ptr_inc;
                end
            end

            if (!pop_frame && (replay_count != '0)) begin
                if (replay_count == 1) begin
                    replay_count <= '0;
                end else begin
                    replay_count <= replay_count - 1'b1;
                    read_ptr     <= read_ptr_inc;
                end
            end

            if (push_frame && !pop_frame && (frame_count < FRAME_COUNT_C)) begin
                frame_count <= frame_count + 1'b1;
            end else if (!push_frame && pop_frame && (frame_count != '0)) begin
                frame_count <= frame_count - 1'b1;
            end
        end
    end
endmodule

// ---- Folded from rtl/npu/buffers/partial_sum/ps_buffer_exact_ram.sv ----
// 精确深度的同步单写单读存储，环形地址由外层控制器按 DEPTH 回绕。
module ps_buffer_exact_ram #(
    parameter int DEPTH=16, DATA_WIDTH=512, ADDR_WIDTH=$clog2(DEPTH),
    parameter bit ZERO_ON_IDLE=1'b0
)(input wire clk /* 工作时钟 */, ena /* 写端口总使能 */, enb /* 同步读端口使能 */, wea /* 写端口数据更新使能 */,
  input wire [ADDR_WIDTH-1:0] addra /* 写端口的存储字地址 */, addrb /* 读端口的存储字地址 */,
  input wire [DATA_WIDTH-1:0] dia /* 写端口输入数据 */,
  output wire [DATA_WIDTH-1:0] dob /* 同步读端口返回的数据 */);
  logic storage_i_wr_en, storage_i_rd_en;
  logic [ADDR_WIDTH-1:0] storage_i_wr_addr, storage_i_rd_addr;
  logic [DATA_WIDTH-1:0] storage_i_wr_data, storage_o_rd_data;
  assign storage_i_wr_en = ena && wea;
  assign storage_i_wr_addr = addra;
  assign storage_i_wr_data = dia;
  assign storage_i_rd_en = enb;
  assign storage_i_rd_addr = addrb;
  assign dob = storage_o_rd_data;
`ifdef ASIC_SRAM
  logic [DATA_WIDTH-1:0] storage_i_wr_mask;
  assign storage_i_wr_mask = '1;
  smic40_sram_1r1w #(.DATA_WIDTH(DATA_WIDTH), .DEPTH(DEPTH), .ADDR_WIDTH(ADDR_WIDTH)) u_sram (
    .clk(clk), .write_enable(storage_i_wr_en), .write_address(storage_i_wr_addr),
    .write_data(storage_i_wr_data), .write_mask(storage_i_wr_mask),
    .read_enable(storage_i_rd_en), .read_address(storage_i_rd_addr), .read_data(storage_o_rd_data)
  );
`else
  if (ZERO_ON_IDLE) begin : g_zero_on_idle
    // Use BRAM synchronous output reset (RSTRAMB) when enb is low so callers
    // do not need a wide external LUT2 output-zeroing mux.
    (* ram_style = "block" *)
    logic [DATA_WIDTH-1:0] mem [0:DEPTH-1];
    logic [DATA_WIDTH-1:0] dob_q;
    always_ff @(posedge clk) begin
      if (storage_i_wr_en) begin
        mem[storage_i_wr_addr] <= storage_i_wr_data;
      end
    end
    always_ff @(posedge clk) begin
      if (storage_i_rd_en) begin
        dob_q <= mem[storage_i_rd_addr];
      end else begin
        dob_q <= '0;
      end
    end
    assign storage_o_rd_data = dob_q;
  end else begin : g_regfile
    logic storage_i_wr_mask;
    assign storage_i_wr_mask = 1'b1;
    regfile #(
      .p_data_width(DATA_WIDTH), .p_depth(DEPTH), .p_addr_width(ADDR_WIDTH),
      .p_write_unit(DATA_WIDTH)
    ) u_storage (
      .clk(clk), .i_wr_en(storage_i_wr_en), .i_wr_addr(storage_i_wr_addr),
      .i_wr_data(storage_i_wr_data), .i_wr_mask(storage_i_wr_mask),
      .i_rd_en(storage_i_rd_en), .i_rd_addr(storage_i_rd_addr), .o_rd_data(storage_o_rd_data)
    );
  end
`endif

endmodule

`default_nettype wire
