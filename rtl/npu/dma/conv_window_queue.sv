// -----------------------------------------------------------------------------
// 模块文件: conv_window_queue.sv
// 功能说明: 卷积滑窗描述符与列对齐请求队列
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/dma/window/conv_window_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (6 modules).

// --- conv_window_data_enable.sv ---
// 在接收新请求、发送后预取或错误恢复时更新准备数据，等待期间保持当前字段。
module conv_window_data_enable (
  input wire i_available, // 队列中存在未发送描述符
  input wire i_multiple, // 队列中存在多个未发送描述符
  input wire i_accept, // 本周期接收新请求
  input wire i_launch, // 本周期发送当前已准备项
  input wire i_failed, // 队列处于错误恢复阶段
  output wire o_enable // 准备字段需要更新
);
  logic read_available;

  assign read_available = i_multiple || (!i_launch && i_available);
  assign o_enable = (read_available && (i_launch || i_failed)) ||
      (i_accept && !read_available);
endmodule

// --- conv_window_data_select.sv ---
// 根据未发送项数量和本周期发送事件，选择预取字段或新接收请求字段。
// 读取地址已提前确定，本模块仅形成准备寄存器的末级数据选择。
module conv_window_data_select #(
  parameter int unsigned p_width = 32
) (
  input wire i_available, // 队列中存在未发送描述符
  input wire i_multiple, // 队列中存在多个未发送描述符
  input wire i_launch, // 本周期发送当前已准备项
  input wire [p_width-1:0] i_read, // 预先读取的描述符字段
  input wire [p_width-1:0] i_request, // 新接收请求的描述符字段
  output wire [p_width-1:0] o_value // 本周期可保存的准备字段
);
  assign o_value = (i_multiple || (!i_launch && i_available)) ? i_read : i_request;
endmodule

// --- conv_window_cols_candidates.sv ---
// 为前端保持和接收两种情况分别准备列数有效资格。
module conv_window_cols_candidates (
  input wire i_available, // 队列中存在可发送描述符
  input wire i_multiple, // 队列中有多个可发送描述符
  input wire i_accept, // 当前周期接收新请求
  input wire i_request, // 当前输入请求的列数有效资格
  input wire i_current, // 当前队首描述符的列数有效资格
  input wire i_next, // 下一个描述符的列数有效资格
  input wire i_saved, // 前一周期保存的列数有效资格
  output wire [1:0] o_value // 输出的列数有效资格
);
  assign o_value[0] = (i_multiple || i_available) ? i_current : (i_accept ? i_request : i_saved);
  assign o_value[1] = i_multiple ? i_next : (i_accept ? i_request : i_saved);
endmodule

// --- conv_window_cols_range.sv ---
// 检查请求列数是否处于一至配置最大列数的有效区间。
module conv_window_cols_range #(
  parameter int p_max_cols = 16
) (
  input wire [31:0] i_columns, // 请求中的完整列数
  output wire o_valid // 当前比较对象有效
);

  logic o_valid_int;
  localparam logic [32:0] p_limit = {1'b0, 32'(p_max_cols)};
  localparam int unsigned p_low_width = p_limit == 0 ? 1 : $clog2(p_limit + 33'd1);
  logic high_zero, low_valid;

  // 高位归零和低位上限同时比较，保留完整三十二位无符号范围。
  if (p_low_width < 32) begin : g_high_columns
    assign high_zero = !(|i_columns[31:p_low_width]);
  end else begin : g_full_columns
    assign high_zero = 1'b1;
  end
  assign low_valid = (|i_columns[p_low_width-1:0]) &&
      i_columns[p_low_width-1:0] <= p_low_width'(p_max_cols);
  always_comb begin
    o_valid_int = high_zero && low_valid;
`ifndef SYNTHESIS
    if ((^i_columns) === 1'bx) o_valid_int = i_columns > 32'd0 && i_columns <= 32'(p_max_cols);
`endif
  end

  assign o_valid = o_valid_int;
endmodule

// --- conv_window_cols_select.sv ---
// 按当前前端握手选择已准备的列数有效资格。
module conv_window_cols_select (
  input wire i_frontend_valid, // 送往前端的描述符有效
  input wire i_frontend_ready, // 前端允许接收描述符
  input wire [1:0] i_candidate, // 保持和接收两种情况下的列数有效资格
  output wire o_value // 输出的列数有效资格
);
  assign o_value = (i_frontend_valid && i_frontend_ready) ? i_candidate[1] : i_candidate[0];
endmodule

// --- conv_window_prepared_flag.sv ---
// 结合队列数量、描述符接收及前端握手，形成下一周期的准备标志。
module conv_window_prepared_flag (
  input wire i_configure, // 当前周期接收新的任务配置
  input wire i_multiple, // 队列中有多个可发送描述符
  input wire i_available, // 队列中存在可发送描述符
  input wire i_frontend_valid, // 送往前端的描述符有效
  input wire i_frontend_ready, // 前端允许接收描述符
  input wire i_accept, // 当前周期接收新请求
  output wire o_prepared // 下一周期存在已准备的描述符
);

  logic o_prepared_int;
  always_comb begin
    if (i_configure) o_prepared_int = 1'b0;
    else o_prepared_int = i_multiple || i_accept ||
        (i_available && !(i_frontend_valid && i_frontend_ready));
  end

  assign o_prepared = o_prepared_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/window/s16_window_coalesce.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 组合连续的窗口响应；非16位模式直接透传现有接口。
module s16_window_coalesce #(
  parameter int LANES=8,
  parameter int COL_W=4,
  localparam int COUNT_W=$clog2(2*LANES+1)
) (
  input wire clk, // 工作时钟
  input wire rst_n, // 低有效复位
  input wire clear, // 清除未完成的窗口数据
  input wire input_s16, // 当前任务使用十六位输入
  input wire in_valid, // 输入响应有效
  output wire in_ready, // 可以接收输入响应
  input wire [COL_W-1:0] in_col, // 输入响应起始列
  input wire signed [15:0] in_data[LANES], // 输入响应数据
  input wire [LANES-1:0] in_mask, // 输入响应有效通道
  input wire in_last, // 输入响应为当前窗口最后一拍
  input wire in_error, // 当前窗口发生错误
  output wire out_valid, // 输出响应有效
  input wire out_ready, // 下游可以接收输出响应
  output wire [COL_W-1:0] out_col, // 输出响应起始列
  output wire signed [15:0] out_data[LANES], // 输出响应数据
  output wire [LANES-1:0] out_mask, // 输出响应有效通道
  output wire out_last, // 输出响应为当前窗口最后一拍
  output wire out_error // 当前窗口错误已可报告
);
  logic signed [15:0] data_q[2*LANES];
  logic [2*LANES-1:0] mask_q;
  logic [COUNT_W-1:0] count_q, incoming_span;
  logic [COL_W-1:0] col_q;
  logic final_q,error_q;
  logic grouped_valid,grouped_last;
  logic signed [15:0] rotated_data[LANES];
  logic out_fire, out_shift, in_fire;
  // 64 位总线 16 位输入每拍最多 4 个有效元素，采用 4:1 零门控旋转压缩多路器面积。
  if (LANES==8) begin : g_input_rotation
    for (genvar lane=0;lane<LANES;lane++) begin : g_lane
      logic [2:0] source_lane;
      assign source_lane=3'(lane)-count_q[2:0];
      assign rotated_data[lane]=source_lane[2] ? 16'sd0 : in_data[source_lane[1:0]];
    end
  end else begin : g_unused_rotation
    for (genvar lane=0;lane<LANES;lane++) begin : g_lane
      assign rotated_data[lane]='0;
    end
  end
  always_comb begin
    incoming_span='0;
    if (LANES==8) begin
      for (int lane=0;lane<4;lane++)
        if (in_mask[lane]) incoming_span=COUNT_W'(lane+1);
    end else begin
      for (int lane=0;lane<LANES;lane++)
        if (in_mask[lane]) incoming_span=COUNT_W'(lane+1);
    end
  end
  assign grouped_valid=(count_q>=COUNT_W'(LANES)) || final_q || (error_q && count_q!=0);
  assign grouped_last=final_q && count_q<=COUNT_W'(LANES);
  assign in_ready=input_s16 ? (!grouped_valid && !in_error && !error_q) : out_ready;
  assign out_valid=input_s16 ? grouped_valid : in_valid;
  assign out_col=input_s16 ? col_q : in_col;
  assign out_mask=input_s16 ? mask_q[LANES-1:0] : in_mask;
  assign out_last=input_s16 ? grouped_last : in_last;
  assign out_error=input_s16 ? (error_q && count_q==0) : in_error;
  assign out_fire=out_valid && out_ready;
  assign out_shift=out_fire && !out_last && !(error_q && count_q<=COUNT_W'(LANES));
  assign in_fire=in_valid && in_ready;
  for (genvar lane=0;lane<LANES;lane++) begin : g_output
    assign out_data[lane]=input_s16 ? data_q[lane] : in_data[lane];
  end
  // 控制与掩码保留异步复位，mask_q 采用紧凑移位合并。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      count_q<=0;mask_q<='0;col_q<=0;final_q<=0;error_q<=0;
    end else if (clear) begin
      count_q<=0;mask_q<='0;col_q<=0;final_q<=0;error_q<=0;
    end else if (input_s16) begin
      if (in_error) error_q<=1;
      if (out_fire) begin
        if (out_last || (error_q && count_q<=COUNT_W'(LANES))) begin
          count_q<=0;mask_q<='0;col_q<=0;final_q<=0;
        end else begin
          count_q<=count_q-COUNT_W'(LANES);col_q<=col_q+COL_W'(LANES);
          mask_q<=mask_q>>LANES;
        end
      end else if (in_fire) begin
        if (count_q==0) col_q<=in_col;
        if (LANES==8) begin
          mask_q<=mask_q | ({12'd0, in_mask[3:0]} << count_q[2:0]);
        end else begin
          mask_q<=mask_q | ({{LANES{1'b0}}, in_mask} << count_q[$clog2(LANES)-1:0]);
        end
        count_q<=count_q+incoming_span;
        if (in_last) final_q<=1;
      end
    end
  end
  // 数据缓冲无异步复位，仅在移出或写入覆盖位置时更新。
  always_ff @(posedge clk) begin
    if (!clear && input_s16) begin
      if (out_shift) begin
        for (int lane=0;lane<LANES;lane++) begin
          data_q[lane]<=data_q[lane+LANES];
        end
      end else if (!out_fire && in_fire) begin
        if (LANES==8) begin
          for (int lane=0;lane<2*LANES;lane++) begin
            if ((lane>=int'(count_q)) && (lane<int'(count_q)+int'(incoming_span))) begin
              data_q[lane]<=rotated_data[lane%LANES];
            end
          end
        end else begin
          for (int lane=0;lane<LANES;lane++) begin
            if (lane<int'(incoming_span)) begin
              data_q[int'(count_q)+lane]<=in_data[lane];
            end
          end
        end
      end
    end
  end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/dma/window/conv_window_queue.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 窗口描述符按接收顺序共用图像前端，标签保持所属目标直至末次响应完成。
module conv_window_queue #(
  parameter int DEPTH=4,
  parameter int TAG_W=2,
  parameter int COL_W=4,
  parameter int WINDOW_LANES=4,
  localparam int PTR_W=(DEPTH<=1 ? 1 : $clog2(DEPTH)),
  localparam int COUNT_W=$clog2(DEPTH+1),
  parameter int p_max_cols=16,
  parameter int p_frontend_outstanding=1,
  localparam int p_active_width=$clog2(p_frontend_outstanding+1)
) (
  input wire clk /* 窗口队列工作时钟。 */,rst_n /* 低有效异步复位。 */,configure /* 清空窗口队列、在途计数和错误状态。 */,enable /* 允许接收窗口请求并向前端发送描述符。 */,
  input wire req_valid, // 输入窗口描述符有效。
  output wire req_ready, // 窗口队列可接收输入描述符。
  input wire [31:0] req_p0 /* 窗口起始输出位置。 */,req_q0 /* 窗口起始归约位置。 */,
  input wire [$clog2(p_max_cols+1)-1:0] req_cols /* 窗口请求的输出列数。 */,
  input wire [TAG_W-1:0] req_tag, // 请求所属目标的标签。
  output wire rsp_valid, // 队首窗口的返回数据或错误有效。
  input wire rsp_ready, // 下游可接收当前窗口返回。
  output wire [TAG_W-1:0] rsp_tag, // 当前返回所属请求的标签。
  output wire [COL_W-1:0] rsp_col, // 当前返回在窗口内的列索引。
  output wire signed [15:0] rsp_data[WINDOW_LANES], // 当前返回各通道的有符号数据。
  output wire [WINDOW_LANES-1:0] rsp_mask, // 当前返回各通道的数据有效掩码。
  output wire rsp_last /* 当前返回为窗口最后一拍。 */,rsp_error /* 当前窗口返回错误。 */,busy /* 队列中仍有尚未完成返回的窗口。 */,
  output wire frontend_valid /* 已准备的窗口描述符可发送到前端。 */,frontend_active /* 已有窗口在前端执行或等待末拍返回。 */,
  input wire frontend_ready, // 前端可接收当前窗口描述符。
  output wire [31:0] frontend_p0 /* 发送到前端的起始输出位置。 */,frontend_q0 /* 发送到前端的起始归约位置。 */,
  output wire [$clog2(p_max_cols+1)-1:0] frontend_cols /* 发送到前端的窗口列数。 */,
  output wire frontend_cols_valid, // 已准备窗口的列数处于支持范围。
  input wire frontend_rsp_valid, // 前端返回数据有效。
  output wire frontend_rsp_ready, // 当前在途窗口可接收前端返回。
  input wire [COL_W-1:0] frontend_rsp_col, // 前端返回数据在窗口内的列索引。
  input wire signed [15:0] frontend_rsp_data[WINDOW_LANES], // 前端返回各通道的有符号数据。
  input wire [WINDOW_LANES-1:0] frontend_rsp_mask, // 前端返回各通道的数据有效掩码。
  input wire frontend_rsp_last /* 前端返回当前窗口的最后一拍。 */,frontend_error /* 前端报告窗口处理错误。 */);

  logic busy_int;
  logic frontend_cols_valid_int;
  logic frontend_valid_int;
  localparam int COLS_W = $clog2(p_max_cols+1);
  logic descriptor_i_wr_en;
  logic [PTR_W-1:0] descriptor_i_wr_addr;
  logic [1:0][31:0] descriptor_i_wr_data;
  logic [0:0] descriptor_i_wr_mask;
  logic [0:0] descriptor_i_rd_en;
  logic [0:0][PTR_W-1:0] descriptor_i_rd_addr;
  logic [1:0][0:0][31:0] descriptor_read_data;
  logic [0:0][COLS_W-1:0] descriptor_cols_read_data;
  logic [0:0][TAG_W-1:0] tags_read_data;
  logic [0:0][PTR_W-1:0] tags_rd_addr;
  logic cols_valid[DEPTH];
  logic [PTR_W-1:0] head,tail,present;
  logic [COUNT_W-1:0] count,next_count;
  logic count_increment, count_decrement, next_busy;
  logic active,failed,accept,retire,response_fire;
  logic launch;
  logic [p_active_width-1:0] active_count;
  logic active_retire;
  logic frontend_slot_available, frontend_tail_accept;
  logic descriptor_available, descriptor_multiple;
  logic descriptor_prepared, descriptor_read_available;
  logic descriptor_prepared_nxt;
  logic descriptor_forward;
  logic descriptor_current_cols_valid, descriptor_next_cols_valid;
  logic descriptor_request_cols_valid, descriptor_cols_value, descriptor_cols_selected;
  logic [1:0] descriptor_cols_candidates;
  logic [1:0][31:0] descriptor_prepared_data;
  logic [COLS_W-1:0] descriptor_prepared_cols;
  logic [1:0][31:0] descriptor_selected_value;
  logic [COLS_W-1:0] descriptor_selected_cols;
  logic descriptor_selected_enable;
  function automatic logic [PTR_W-1:0] increment(input logic [PTR_W-1:0] value);
    return value==PTR_W'(DEPTH-1) ? '0 : value+1'b1;
  endfunction
  // 占用标志与计数在同一边沿更新，描述符选择直接读取寄存结果。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy_int <= 1'b0;
    end else if (configure) begin
      busy_int <= 1'b0;
    end else begin
      busy_int <= next_busy;
    end
  end
  assign active = |active_count;
  assign active_retire = retire && active;
  assign frontend_active=active;
  assign rsp_valid=count!=0 && (failed || frontend_error || (active && frontend_rsp_valid));
  assign rsp_error=failed || frontend_error;
  assign tags_rd_addr[0] = head;
  regfile #(
    .p_data_width(TAG_W), .p_depth(DEPTH), .p_addr_width(PTR_W),
    .p_write_unit(TAG_W), .p_read_ports(1), .p_sync_read(1'b0), .p_ram_style("auto")
  ) u_tags (
    .clk(clk), .i_wr_en(rst_n && accept), .i_wr_addr(tail),
    .i_wr_data(req_tag), .i_wr_mask(1'b1),
    .i_rd_en(1'b1), .i_rd_addr(tags_rd_addr), .o_rd_data(tags_read_data)
  );
  assign rsp_tag = tags_read_data[0];
  assign rsp_col=rsp_error ? '0 : frontend_rsp_col;
  assign rsp_mask=rsp_error ? '0 : frontend_rsp_mask;
  assign rsp_last=rsp_error || frontend_rsp_last;
  // 每个响应保持前端通道宽度，尾部有效元素由掩码指定。
  for (genvar lane=0;lane<WINDOW_LANES;lane++) begin : g_response_lane
    assign rsp_data[lane]=rsp_error ? 16'sd0 : frontend_rsp_data[lane];
  end
  assign response_fire=rsp_valid && rsp_ready;
  assign retire=response_fire && rsp_last;
  assign req_ready=enable && !configure && !failed && !frontend_error &&
                   (count<COUNT_W'(DEPTH) || retire);
  assign accept=req_valid && req_ready;
  // 已发送窗口可以分别占用前端和输出寄存器，队首保持到外部末拍接收。
  // 待发送位置随启动事件保存，与完成队首和在途计数分别更新。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) present <= '0;
    else if (configure) present <= '0;
    else if (launch || (retire && !active)) present <= increment(present);
  end
  assign descriptor_available = count > COUNT_W'(active_count);
  assign descriptor_multiple = {1'b0, count} >
    ((COUNT_W+1)'(active_count) + (COUNT_W+1)'(1));
  // 容量与正常末拍接收并行判断，已准备描述符在末级取得发送资格。
  assign frontend_slot_available = active_count < p_active_width'(p_frontend_outstanding);
  assign frontend_tail_accept = (|count) && frontend_rsp_valid && rsp_ready && frontend_rsp_last;
  always_comb begin
    frontend_valid_int = enable && !configure && !failed && !frontend_error && busy_int &&
        (frontend_slot_available || frontend_tail_accept) && descriptor_prepared;
    // 未知状态保留响应有效、末拍与在途资格的逐项传播。
  end
  assign frontend_rsp_ready=active && rsp_ready;
  assign launch=frontend_valid_int && frontend_ready;
  // 发送当前准备项的同时读取下一项，连续单拍窗口可以逐周期接收。
  // 同周期接收的新条目与存储读数在准备寄存器之前选择。
  // 两个数量比较独立完成，启动事件只决定是否消耗唯一的待发送项。
  assign descriptor_read_available = descriptor_multiple || (!launch && descriptor_available);
  // 没有未发送描述符时，读取位置就是接收位置；新接收数据直接写入准备寄存器。
  assign descriptor_forward = accept && !descriptor_read_available;
  conv_window_prepared_flag u_prepared_flag (
    .i_configure(configure), .i_multiple(descriptor_multiple), .i_available(descriptor_available),
    .i_frontend_valid(frontend_valid_int), .i_frontend_ready(frontend_ready), .i_accept(accept),
    .o_prepared(descriptor_prepared_nxt)
  );
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      descriptor_prepared<=1'b0;
    end else begin
      descriptor_prepared <= descriptor_prepared_nxt;
    end
  end
  // 正常等待时准备字段已经对应当前项，发送后读取下一项；错误阶段读取当前项。
  conv_window_data_enable u_data_enable (
    .i_available(descriptor_available), .i_multiple(descriptor_multiple),
    .i_accept(accept), .i_launch(launch), .i_failed(failed), .o_enable(descriptor_selected_enable)
  );
  for (genvar field_index = 0; field_index < 2; field_index++) begin : g_prepared_value
    conv_window_data_select u_select (
      .i_available(descriptor_available), .i_multiple(descriptor_multiple), .i_launch(launch),
      .i_read(descriptor_read_data[field_index][0]), .i_request(descriptor_i_wr_data[field_index]),
      .o_value(descriptor_selected_value[field_index])
    );
  end
  conv_window_data_select #(.p_width(COLS_W)) u_select_cols (
    .i_available(descriptor_available), .i_multiple(descriptor_multiple), .i_launch(launch),
    .i_read(descriptor_cols_read_data[0]), .i_request(req_cols),
    .o_value(descriptor_selected_cols)
  );
  always_ff @(posedge clk) begin
    if (descriptor_selected_enable) begin
      descriptor_prepared_data <= descriptor_selected_value;
      descriptor_prepared_cols <= descriptor_selected_cols;
    end
  end
  // 小容量描述符存储异步读取，统一的准备寄存器直接驱动前端字段。
  assign descriptor_i_wr_en = rst_n && accept;
  assign descriptor_i_wr_addr = tail;
  assign descriptor_i_wr_data[0] = req_p0;
  assign descriptor_i_wr_data[1] = req_q0;
  assign descriptor_i_wr_mask = 1'b1;
  assign descriptor_i_rd_en = 1'b1;
  // 提前选择正常预取或错误恢复地址，发送事件只作用于末级选择。
  assign descriptor_i_rd_addr[0] = failed ? present : increment(present);
  for (genvar field_index = 0; field_index < 2; field_index++) begin : g_descriptor
    regfile #(
      .p_data_width(32), .p_depth(DEPTH), .p_addr_width(PTR_W),
      .p_write_unit(32), .p_read_ports(1), .p_sync_read(1'b0), .p_ram_style("auto")
    ) u_value (
      .clk(clk), .i_wr_en(descriptor_i_wr_en), .i_wr_addr(descriptor_i_wr_addr),
      .i_wr_data(descriptor_i_wr_data[field_index]), .i_wr_mask(descriptor_i_wr_mask),
      .i_rd_en(descriptor_i_rd_en), .i_rd_addr(descriptor_i_rd_addr),
      .o_rd_data(descriptor_read_data[field_index])
    );
  end
  regfile #(
    .p_data_width(COLS_W), .p_depth(DEPTH), .p_addr_width(PTR_W),
    .p_write_unit(COLS_W), .p_read_ports(1), .p_sync_read(1'b0), .p_ram_style("auto")
  ) u_descriptor_cols (
    .clk(clk), .i_wr_en(descriptor_i_wr_en), .i_wr_addr(descriptor_i_wr_addr),
    .i_wr_data(req_cols), .i_wr_mask(descriptor_i_wr_mask),
    .i_rd_en(descriptor_i_rd_en), .i_rd_addr(descriptor_i_rd_addr),
    .o_rd_data(descriptor_cols_read_data)
  );
  assign frontend_p0 = descriptor_prepared_data[0];
  assign frontend_q0 = descriptor_prepared_data[1];
  assign frontend_cols = descriptor_prepared_cols;
  // 当前项与下一项的列资格并行读取，晚到发送事件只选择一位结果。
  assign descriptor_current_cols_valid = cols_valid[present];
  assign descriptor_next_cols_valid = cols_valid[increment(present)];
  conv_window_cols_range #(.p_max_cols(p_max_cols)) u_cols_range (
    .i_columns(32'(req_cols)), .o_valid(descriptor_request_cols_valid)
  );
  conv_window_cols_candidates u_cols_candidates (
    .i_available(descriptor_available), .i_multiple(descriptor_multiple), .i_accept(accept),
    .i_request(descriptor_request_cols_valid), .i_current(descriptor_current_cols_valid),
    .i_next(descriptor_next_cols_valid), .i_saved(frontend_cols_valid_int), .o_value(descriptor_cols_candidates)
  );
  conv_window_cols_select u_cols_select (
    .i_frontend_valid(frontend_valid_int), .i_frontend_ready(frontend_ready),
    .i_candidate(descriptor_cols_candidates), .o_value(descriptor_cols_selected)
  );
  // 发送与保持两种结果包含原有写入资格，启动事件仅选择最终保存值。
  always_comb begin
    descriptor_cols_value = descriptor_cols_selected;
`ifndef SYNTHESIS
    if ((^{descriptor_available, descriptor_multiple, frontend_valid_int, frontend_ready, accept}) === 1'bx) begin
      descriptor_cols_value = frontend_cols_valid_int;
      if (descriptor_forward) descriptor_cols_value = descriptor_request_cols_valid;
      else if (descriptor_read_available)
        descriptor_cols_value = launch ? descriptor_next_cols_valid : descriptor_current_cols_valid;
    end
`endif
  end
  always_ff @(posedge clk) frontend_cols_valid_int <= descriptor_cols_value;
  // 加一与减一的传播条件直接取自当前计数，各结果位并行更新。
  assign count_increment = accept && !retire;
  assign count_decrement = retire && !accept;
  assign next_count[0] = count[0] ^ (accept ^ retire);
  for (genvar bit_index = 1; bit_index < COUNT_W; bit_index++) begin : g_count_bit
    assign next_count[bit_index] = count[bit_index] ^
      ((count_increment && (&count[bit_index-1:0])) ||
       (count_decrement && !(|count[bit_index-1:0])));
  end
  // 非空结果使用当前计数的边界标志，与计数数据的翻转并行计算。
  always_comb begin
    next_busy = |count;
    case ({accept,retire})
      2'b10: next_busy = !(&count);
      2'b01: next_busy = count != COUNT_W'(1);
      default: ;
    endcase
  end
  always_ff @(posedge clk) begin
    if (rst_n && !configure && accept) begin
      cols_valid[tail] <= descriptor_request_cols_valid;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      head<=0;tail<=0;count<=0;active_count<=0;failed<=0;

    end else if (configure) begin
      head<=0;tail<=0;count<=0;active_count<=0;failed<=0;

    end else begin
      count<=next_count;

      if (accept) begin
        tail<=increment(tail);
      end
      if (retire) head<=increment(head);
      case ({launch, active_retire})
        2'b10: active_count <= active_count + p_active_width'(1);
        2'b01: active_count <= active_count - p_active_width'(1);
        default: ;
      endcase
      if (frontend_error) failed<=1;

    end
  end
`ifdef NPU_SIM_ASSERT
  initial assert(DEPTH>=2 && TAG_W>=1 && p_frontend_outstanding>=1 && p_frontend_outstanding<=DEPTH);
  initial forever @(posedge clk) if(rst_n) begin
    assert(count<=COUNT_W'(DEPTH));
    assert(active_count<=p_active_width'(p_frontend_outstanding));
    assert(COUNT_W'(active_count)<=count);
    if(configure) assert(count==0 && !active);
    if(frontend_rsp_valid && active && !rsp_error) assert(rsp_mask!=0);
    if(retire) assert(count!=0);
    if(launch) assert(count>COUNT_W'(active_count));
  end
`endif

  assign busy = busy_int;
  assign frontend_cols_valid = frontend_cols_valid_int;
  assign frontend_valid = frontend_valid_int;
endmodule

`default_nettype wire
