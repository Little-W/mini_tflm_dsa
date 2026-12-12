// SPDX-License-Identifier: Apache-2.0
// Connect virtual matrix tile descriptors to the convolution frontend.
//
// Original IA controller runs on a VIRTUAL s16 matrix:
//   logical rows = OH*OW, cols = KH*KW*group_c,
//   lhs_base = virtual_base, lhs_row_stride_b = virtual_stride_b.
// This wrapper decodes each original tl_base_addr, then reads the REAL NHWC
// tensor through conv_cfg.input_base. No virtual matrix is allocated or read.
// A row address counter decodes virtual tile addresses.
module conv_ia_tile_path #( // 将虚拟矩阵分块地址转换为卷积窗口请求，读取实际输入张量并送入输入加载器。
  parameter int SIZE=16,
  parameter int CACHE_BLOCKS=4,
  parameter int BUS_WIDTH=32,
  parameter int DMA_MAX_BYTES=256*(BUS_WIDTH/8),
  parameter int CACHE_SETS=128, CACHE_WAYS=2, LINE_BYTES=16,
  localparam int SW=(CACHE_BLOCKS<=1 ? 1 : $clog2(CACHE_BLOCKS)),
  localparam int CW=$clog2(SIZE),
  localparam int RW=$clog2(SIZE+1)
) (
  input logic clk /* 模块工作时钟。 */,rst_n /* 低有效复位输入。 */,
  input logic init_cfg, // 接收卷积配置并初始化虚拟矩阵地址范围。
  output logic cfg_ready, // 能够接收新的卷积及虚拟矩阵配置。
  input conv_im2col_pkg::conv_cfg_t conv_cfg, // 实际输入图像及卷积窗口的配置。
  input logic [31:0] virtual_base /* 虚拟展开矩阵的起始字节地址。 */,virtual_stride_b /* 虚拟展开矩阵相邻行的字节间隔。 */,
  input logic tl_start, // 启动一个输入分块的读取。
  input logic [31:0] tl_base_addr /* 当前分块在虚拟展开矩阵中的字节地址。 */,tl_rows_to_read /* 本分块需要读取的输出位置行数。 */,
  input logic [SW-1:0] tl_slot_id, // 本分块数据写入的输入缓存槽号。
  output logic tl_busy /* 当前分块路径忙或尚未具备有效配置。 */,tl_tile_done /* 当前卷积展开分块已经写入完成。 */,error /* 配置、虚拟地址或卷积前端报告错误。 */,
  output logic [SW-1:0] tl_wr_slot, // 返回数据需要写入的输入缓存槽号。
  output logic [CW-1:0] tl_wr_row /* 返回数据需要写入的分块行号。 */,tl_wr_col_base /* 本拍返回数据的起始分块列号。 */,
  output logic signed [15:0] tl_wr_data[4], // 送入输入加载器的逐通道有符号数据。
  output logic tl_wr_valid[4], // 送入输入加载器的逐通道写入有效标志。
  output logic tl_wr_use_16bits, // 返回数据采用十六位元素格式。
  output logic arvalid, // AXI 读取接口：读地址请求有效。
  input logic arready, // AXI 读取接口：能够接收读地址请求。
  output logic [31:0] araddr, // AXI 读取接口：读事务起始字节地址。
  output logic [7:0] arlen, // AXI 读取接口：读突发的传输拍数减一。
  output logic [2:0] arsize, // AXI 读取接口：每拍读取字节数的二进制对数。
  output logic [1:0] arburst, // AXI 读取接口：读事务的突发类型。
  input logic rvalid, // AXI 读取接口：返回的读取数据有效。
  output logic rready, // AXI 读取接口：能够接收读取响应。
  input logic [BUS_WIDTH-1:0] rdata, // AXI 读取接口：读取响应的数据。
  input logic [1:0] rresp, // AXI 读取接口：读取响应的状态编码。
  input logic rlast // AXI 读取接口：当前读突发的最后一拍。
);

  typedef enum logic [2:0] {IDLE,DIV_START,DIV_WAIT,ISSUE,WAIT_TILE,FAULT} st_t;
  st_t state;
  logic seen_cfg;
  logic [31:0] vbase,vstride,delta,p0,q0,rows;
  logic [SW-1:0] slot;
  logic [31:0] row_address, row_number;
  logic [32:0] next_row_address;
  assign next_row_address = {1'b0,row_address} + {1'b0,vstride};
  logic fe_cfg_ready,fe_tile_ready,fe_done,fe_error,fe_tile_error,fe_busy;
  logic unused_coord_hint_ready, unused_coord_hint_ready_early, unused_coord_final_ready;
  logic fe_wr_valid,fe_wr_ready;
  logic [SW-1:0] fe_wr_slot;
  logic [CW-1:0] fe_wr_row,fe_wr_col;
  logic signed [15:0] fe_wr_data[2];
  logic [1:0] fe_wr_mask;
  assign cfg_ready=(state==IDLE || state==FAULT) && fe_cfg_ready;
  assign tl_busy=state!=IDLE || !seen_cfg || error;
  assign tl_tile_done=state==WAIT_TILE && fe_done;
  conv_im2col_frontend #(.SIZE(SIZE),.SLOT_W(SW),
    .CACHE_SETS(CACHE_SETS),.CACHE_WAYS(CACHE_WAYS),.LINE_BYTES(LINE_BYTES),
    .BUS_WIDTH(BUS_WIDTH),.DMA_MAX_BYTES(DMA_MAX_BYTES)) u_front (
    .clk,.rst_n,.cfg_valid(init_cfg && cfg_ready),.cfg_ready(fe_cfg_ready),.cfg(conv_cfg),
    .coord_hint_ready(unused_coord_hint_ready), .coord_hint_ready_early(unused_coord_hint_ready_early),
    .coord_final_ready(unused_coord_final_ready),
    .tile_valid(state==ISSUE),.tile_ready(fe_tile_ready),.tile_p0(p0),.tile_q0(q0),
    .tile_rows(RW'(rows)),.tile_slot(slot),
    .wr_valid(fe_wr_valid),.wr_ready(fe_wr_ready),.wr_slot(fe_wr_slot),
    .wr_row(fe_wr_row),.wr_col(fe_wr_col),.wr_data(fe_wr_data),.wr_mask(fe_wr_mask),.wr_last(),
    .tile_done(fe_done),.tile_error(fe_tile_error),.error(fe_error),.busy(fe_busy),
    .arvalid,.arready,.araddr,.arlen,.arsize,.arburst,.rvalid,.rready,.rdata,.rresp,.rlast
  );
  conv_ia_write_adapter #(.SIZE(SIZE),.CACHE_BLOCKS(CACHE_BLOCKS)) u_write (
    .selected(state==WAIT_TILE),.in_valid(fe_wr_valid),.in_ready(fe_wr_ready),
    .in_slot(fe_wr_slot),.in_row(fe_wr_row),.in_col(fe_wr_col),.in_data(fe_wr_data),.in_mask(fe_wr_mask),
    .tl_wr_slot,.tl_wr_row,.tl_wr_col_base,.tl_wr_data,.tl_wr_valid,.tl_wr_use_16bits
  );
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      state<=IDLE;seen_cfg<=0;error<=0;vbase<=0;vstride<=0;delta<=0;
      p0<=0;q0<=0;rows<=0;slot<=0;
    end else if(init_cfg && cfg_ready) begin
      vbase<=virtual_base;vstride<=virtual_stride_b;state<=IDLE;
      seen_cfg<=virtual_stride_b!=0 && !virtual_stride_b[0];
      error<=virtual_stride_b==0 || virtual_stride_b[0];
    end else if(fe_error || fe_tile_error) begin error<=1;state<=FAULT; end
    else case(state)
      IDLE: if(tl_start && !tl_busy) begin
        if(tl_base_addr<vbase || tl_rows_to_read==0 || tl_rows_to_read>SIZE) begin
          error<=1;state<=FAULT;
        end else begin
          delta<=tl_base_addr-vbase;rows<=tl_rows_to_read;slot<=tl_slot_id;state<=DIV_START;
        end
      end
      DIV_START:begin row_address<=0;row_number<=0;state<=DIV_WAIT;end
      DIV_WAIT:begin
        if (next_row_address <= {1'b0,delta}) begin
          row_address<=next_row_address[31:0];row_number<=row_number+1;
        end else if (delta[0]) begin error<=1;state<=FAULT;end
        else begin p0<=row_number;q0<=(delta-row_address)>>1;state<=ISSUE;end
      end
      ISSUE:if(fe_tile_ready)state<=WAIT_TILE;
      WAIT_TILE:if(fe_done)state<=IDLE;
      FAULT:;
      default:state<=FAULT;
    endcase
  end
`ifdef NPU_SIM_ASSERT
  initial forever @(posedge clk)if(rst_n)begin
    if(init_cfg)assert(cfg_ready);
    if(tl_start)assert(!tl_busy);
  end
`endif
endmodule
