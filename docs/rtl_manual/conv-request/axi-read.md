# AXI 读取

本节中，`AR` 表示 AXI 读地址通道，`R` 表示读数据通道；一次通道传输发生在时钟上升沿同时采样到 `valid` 和 `ready` 为高时。模块参数决定地址和数据宽度。

## `conv_axi_read_mux`

源文件：[`conv_axi_read_mux.sv`](../../../rtl/npu/conv/axi_read/conv_axi_read_mux.sv)。此模块将 A、B 两个读取来源连接到一个 AXI 读取端口。`enable=0` 时 A 路组合直通；`enable=1` 时按完整突发记录响应归属，同时竞争时使用轮流优先策略。

| 信号 | 方向 | 含义 |
|---|---|---|
| `clk` | 输入 | 1 位，工作时钟。 |
| `rst_n` | 输入 | 1 位，低有效异步复位。 |
| `enable` | 输入 | 1 位，选择双路仲裁；低电平选择 A 路直通。 |
| `a_arvalid` | 输入 | 1 位，A 路读地址有效。 |
| `a_arready` | 输出 | 1 位，A 路地址接收就绪。 |
| `a_araddr` | 输入 | `ADDR_W` 位，A 路起始字节地址。 |
| `a_arlen` | 输入 | 8 位，A 路突发长度减一。 |
| `a_arsize` | 输入 | 3 位，A 路每拍字节数的二进制对数。 |
| `a_arburst` | 输入 | 2 位，A 路突发类型。 |
| `a_rvalid` | 输出 | 1 位，A 路读响应有效。 |
| `a_rready` | 输入 | 1 位，A 路响应接收就绪。 |
| `a_rdata` | 输出 | `DATA_W` 位，A 路返回数据。 |
| `a_rresp` | 输出 | 2 位，A 路返回状态。 |
| `a_rlast` | 输出 | 1 位，标记 A 路返回突发的最后一次数据传输。 |
| `b_arvalid` | 输入 | 1 位，B 路读地址有效。 |
| `b_arready` | 输出 | 1 位，B 路地址接收就绪。 |
| `b_araddr` | 输入 | `ADDR_W` 位，B 路起始字节地址。 |
| `b_arlen` | 输入 | 8 位，B 路突发长度减一。 |
| `b_arsize` | 输入 | 3 位，B 路每拍字节数的二进制对数。 |
| `b_arburst` | 输入 | 2 位，B 路突发类型。 |
| `b_rvalid` | 输出 | 1 位，B 路读响应有效。 |
| `b_rready` | 输入 | 1 位，B 路响应接收就绪。 |
| `b_rdata` | 输出 | `DATA_W` 位，B 路返回数据。 |
| `b_rresp` | 输出 | 2 位，B 路返回状态。 |
| `b_rlast` | 输出 | 1 位，标记 B 路返回突发的最后一次数据传输。 |
| `m_arvalid` | 输出 | 1 位，外部读地址有效。 |
| `m_arready` | 输入 | 1 位，外部地址接收就绪。 |
| `m_araddr` | 输出 | `ADDR_W` 位，外部读地址。 |
| `m_arlen` | 输出 | 8 位，外部突发长度减一。 |
| `m_arsize` | 输出 | 3 位，外部每拍字节数的二进制对数。 |
| `m_arburst` | 输出 | 2 位，外部突发类型。 |
| `m_rvalid` | 输入 | 1 位，外部读响应有效。 |
| `m_rready` | 输出 | 1 位，外部响应接收就绪。 |
| `m_rdata` | 输入 | `DATA_W` 位，外部返回数据。 |
| `m_rresp` | 输入 | 2 位，外部响应状态。 |
| `m_rlast` | 输入 | 1 位，标记外部突发的最后一次数据传输。 |
| `idle` | 输出 | 1 位，内部没有在途突发和等待接收的授权。 |

仲裁模式下，地址接收后以寄存器 `owner` 保存归属，并通过 `active` 限制在途突发。最后一拍响应完成时，可以在同一上升沿接收下一地址；若同时发生，新的地址接收优先设置 `active`。地址等待时保存选择的来源 `held_owner`，地址本身仍由所选来源驱动，因此来源需在等待期间保持地址和有效信号稳定。每次地址接收后，下一次双方同时请求时优先选择另一来源。复位异步清除内部状态；`enable=0` 时在时钟沿清除 `active`、等待授权及优先状态。

## `conv_axi_span_reader`

源文件：[`conv_axi_span_reader.sv`](../../../rtl/npu/conv/axi_read/conv_axi_span_reader.sv)。此模块将一个字节范围转换为 AXI 读取：非对齐首尾逐字节读取，对齐中间部分使用递增突发，突发受 `DMA_MAX_BYTES`、剩余长度及 4 KiB 页边界限制。一次仅有一个 AXI 突发在途。

| 信号 | 方向 | 含义 |
|---|---|---|
| `clk` | 输入 | 1 位，工作时钟。 |
| `rst_n` | 输入 | 1 位，低有效异步复位。 |
| `req_valid` | 输入 | 1 位，范围读取请求有效。 |
| `req_ready` | 输出 | 1 位，可接收范围请求。 |
| `req_addr` | 输入 | 32 位，首字节地址。 |
| `req_bytes` | 输入 | 16 位，精确字节数。 |
| `rsp_valid` | 输出 | 1 位，返回结果有效。 |
| `rsp_ready` | 输入 | 1 位，调用方可接收结果。 |
| `rsp_word_addr` | 输出 | 32 位，当前数据所在总线字的对齐字节地址。 |
| `rsp_data` | 输出 | 当前 AXI 返回数据，宽度为 `BUS_WIDTH`。 |
| `rsp_strb` | 输出 | 当前返回字中属于请求范围的字节位置，宽度为 `BUS_WIDTH/8`。 |
| `rsp_last` | 输出 | 1 位，标记当前结果是本次范围读取的最后一次数据传输。 |
| `rsp_error` | 输出 | 1 位，响应非零或最后一次数据传输的标记与预期不符。 |
| `arvalid` | 输出 | 1 位，AXI 读地址有效。 |
| `arready` | 输入 | 1 位，AXI 地址接收就绪。 |
| `araddr` | 输出 | 32 位，AXI 起始地址。 |
| `arlen` | 输出 | 8 位，突发长度减一。 |
| `arsize` | 输出 | 3 位，每拍字节数的二进制对数。 |
| `arburst` | 输出 | 2 位，固定为递增突发。 |
| `rvalid` | 输入 | 1 位，AXI 读数据有效。 |
| `rready` | 输出 | 1 位，AXI 数据接收就绪。 |
| `rdata` | 输入 | `BUS_WIDTH` 位，AXI 读数据。 |
| `rresp` | 输入 | 2 位，AXI 响应状态。 |
| `rlast` | 输入 | 1 位，标记 AXI 突发的最后一次数据传输。 |
| `busy` | 输出 | 1 位，状态不为 `IDLE`。 |

`IDLE` 可接收请求；接收时保存第一个地址、突发大小和剩余计数，通常进入 `AR`，地址被接收后进入 `DATA`。`DATA` 中 `rsp_valid` 与 `rvalid` 对应，`rready` 跟随 `rsp_ready`；每次数据传输完成后更新地址和剩余字节数。突发完成且范围尚未结束时进入 `PREP` 计算下一突发。最后一次返回结果被接收时，`req_ready` 立即为高，可同时接收下一请求，并将新地址直接送到读地址接口；若该地址也被接收，下一周期直接进入 `DATA`。`rsp_error` 根据当前返回状态直接计算，调用方需要合并不同返回传输中的错误。仿真断言要求请求字节数非零，且在设置较小 `MAX_REQUEST_BYTES` 时不得超过该参数；从设备须支持 `ARSIZE=0` 的窄读取。

## `conv_axi_read_guard`

源文件：[`conv_axi_read_guard.sv`](../../../rtl/npu/conv/axi_read/conv_axi_read_guard.sv)。此模块对读取范围进行保护，保存四个半开字节区间 `[cfg_base[i], cfg_end[i])`。`cfg_valid` 在时钟上升沿更新全部区间；区间起始地址为零时该区间不参与允许判断。范围外字节返回零。完整对齐、递增、未跨页且满足范围要求的请求可以作为完整突发传输，其他请求逐字或逐字节处理。

| 信号 | 方向 | 含义 |
|---|---|---|
| `clk` | 输入 | 1 位，工作时钟。 |
| `rst_n` | 输入 | 1 位，低有效异步复位。 |
| `enable` | 输入 | 1 位，启用区间保护。 |
| `cfg_valid` | 输入 | 1 位，更新四个保护区间。 |
| `cfg_base` | 输入 | 4 个 32 位元素，允许读取区间首地址。 |
| `cfg_end` | 输入 | 4 个 33 位元素，允许读取区间的排他结束地址。 |
| `s_arvalid` | 输入 | 1 位，上游读地址有效。 |
| `s_arready` | 输出 | 1 位，上游读地址接收就绪。 |
| `s_araddr` | 输入 | `ADDR_W` 位，上游读取起始地址。 |
| `s_arlen` | 输入 | 8 位，上游突发长度减一。 |
| `s_arsize` | 输入 | 3 位，上游每拍字节数的二进制对数。 |
| `s_arburst` | 输入 | 2 位，上游突发类型。 |
| `s_rvalid` | 输出 | 1 位，上游响应有效。 |
| `s_rready` | 输入 | 1 位，上游响应接收就绪。 |
| `s_rdata` | 输出 | `DATA_W` 位，上游读取数据。 |
| `s_rresp` | 输出 | 2 位，上游响应状态。 |
| `s_rlast` | 输出 | 1 位，标记发往上游的突发数据是最后一次传输。 |
| `m_arvalid` | 输出 | 1 位，外部读地址有效。 |
| `m_arready` | 输入 | 1 位，外部读地址接收就绪。 |
| `o_arb_arvalid` | 输出 | 1 位，保护模式下提供给仲裁器的地址请求有效标志。 |
| `m_araddr` | 输出 | `ADDR_W` 位，外部读取地址。 |
| `m_arlen` | 输出 | 8 位，外部突发长度减一。 |
| `m_arsize` | 输出 | 3 位，外部每拍字节数的二进制对数。 |
| `m_arburst` | 输出 | 2 位，外部突发类型。 |
| `m_rvalid` | 输入 | 1 位，外部响应有效。 |
| `m_rready` | 输出 | 1 位，外部响应接收就绪。 |
| `m_rdata` | 输入 | `DATA_W` 位，外部返回数据。 |
| `m_rresp` | 输入 | 2 位，外部响应状态。 |
| `m_rlast` | 输入 | 1 位，标记外部突发的最后一次数据传输。 |
| `idle` | 输出 | 1 位，状态空闲且直接传输在途计数为零。 |

状态机在 `IDLE` 接收请求。快速路径经 `FAST_AR` 发出保存的完整突发，`FAST_R` 将响应传递上游，最后一次数据传输完成握手后返回空闲。边界路径在 `PREP` 清零输出字并计算允许字节；没有允许字节时直接进入 `OUT`。存在允许字节时，`WORD_AR` 发出单字或单字节请求，`WORD_R` 在响应握手时保存对应字节并清除其待处理位，处理完后进入 `OUT`。`OUT` 保持结果直至上游接收，再处理下一字或结束原突发。单字路径的 `error_q` 累积当前输出字的 `m_rresp[1]` 和缺失 `m_rlast`；输出状态为 `2'b10` 或 `2'b00`。

`SPLIT_GEMM_4K=0` 且 `enable=0` 时，地址和响应组合直通。设置 `SPLIT_GEMM_4K` 且未启用保护时，合法且未跨页的请求可直接传输，并计数在途突发；不满足直接传输条件的请求等待在途计数归零后进入内部路径。仿真断言检查被内部路径接收的地址按总线字对齐、采用完整字大小及递增突发，并检查在途计数和等待期间的通道稳定性。

![读取保护的快速路径](../figures/conv-request/guard-fast-flow.png)

图中为 `enable=1` 时的请求接收和快速突发读取。`fast_legal` 同时要求完整字大小、递增突发、地址按字节数边界对齐、未跨越 4 KiB 页，并且整个请求位于某个有效区间。图源：[`guard-fast-flow.drawio`](../figures/conv-request/guard-fast-flow.drawio)。

![边界读取的字节处理](../figures/conv-request/guard-word-flow.png)

`PREP` 将输出字清零并生成允许字节掩码；没有允许字节时直接进入 `OUT`。`WORD_AR` 在地址被接收后进入 `WORD_R`；完整字读取一次保存全部数据，单字节读取逐次保存选中字节并清除对应的待处理位。数据返回状态和缺失的末拍标志会累计到当前输出字的错误状态。图源：[`guard-word-flow.drawio`](../figures/conv-request/guard-word-flow.drawio)。

![保护读取的输出与推进](../figures/conv-request/guard-output-flow.png)

`OUT` 中保持上游数据有效，等待 `s_rready`；最后一字被接收后返回 `IDLE`，否则更新地址和拍数并返回 `PREP`。图源：[`guard-output-flow.drawio`](../figures/conv-request/guard-output-flow.drawio)。

## `conv_guard_page_boundary`

源文件：[`conv_guard_page_boundary.sv`](../../../rtl/npu/conv/axi_read/conv_guard_page_boundary.sv)。组合逻辑将页内首字索引和 `ARLEN` 分成两位字段，合并进位后判断末字是否仍在当前页。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_offset` | 输入 | `p_width` 位页内首字索引。 |
| `i_length` | 输入 | 8 位突发字数减一。 |
| `o_fits` | 输出 | 1 位，未跨越当前 4 KiB 页时为高。 |

此模块无时钟、复位或寄存器。实现直接选取 `i_offset[7:0]`，因此实例参数需使这些位存在。

## `conv_guard_range_compare`

源文件：[`conv_guard_range_compare.sv`](../../../rtl/npu/conv/axi_read/conv_guard_range_compare.sv)。并行比较和参考比较分别计算大小及相等关系；所有输入位均为已知值时选择并行结果，含未知位时选择参考结果。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_a` | 输入 | `p_width` 位，第一无符号操作数。 |
| `i_b` | 输入 | `p_width` 位，第二无符号操作数。 |
| `o_less` | 输出 | 1 位，第一操作数小于第二操作数。 |
| `o_equal` | 输出 | 1 位，两个操作数相等。 |

该模块是组合逻辑，实例化 `parallel_unsigned_compare` 与 `unsigned_compare`；`p_preserve_equal_output` 传递给前者，控制相等结果所需的归并边界。

| 输入条件 | `o_less` 与 `o_equal` 的来源 |
|---|---|
| `i_a`、`i_b` 均为已知值 | `u_parallel` 对相同输入的比较结果。 |
| 输入含未知位 | `u_reference` 对相同输入的比较结果。 |

## `conv_guard_read_valid`

源文件：[`conv_guard_read_valid.sv`](../../../rtl/npu/conv/axi_read/conv_guard_read_valid.sv)。该模块为组合逻辑，输出表达式为 `o_valid = i_stored || (i_direct && i_page)`。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_stored` | 输入 | 1 位，保存状态产生的读取请求。 |
| `i_direct` | 输入 | 1 位，满足直通模式和格式条件的请求。 |
| `i_page` | 输入 | 1 位，直通突发位于当前页内。 |
| `o_valid` | 输出 | 1 位，合并后的读取地址请求有效。 |
