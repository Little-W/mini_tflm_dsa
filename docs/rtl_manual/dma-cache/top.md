# 缓存封装和接口

## 缓存封装和接口

### `conv_read_cache`

源码：[`conv_windowed_cache.sv`](../../../rtl/npu/dma/cache/conv_windowed_cache.sv)（原 `conv_read_cache.sv` 已并入窗口缓存顶层）。该模块固定实例化 `conv_windowed_cache`，接口信号直接连接至窗口缓存。响应与预取信号由窗口缓存产生。

窗口模式下，`epoch` 是通道分段编号，用于区分输入通道所在的分段；`progress` 是所处理请求服务的输出行号，输出行按结果图从上到下自 0 编号。解码后的 `retire` 是建议保留截止的输出行号，作为缓存替换的参考。输入行、输出行、集合、路和索引的含义及字段计算方式见[窗口缓存复用原理](../design/window-cache-reuse.md)。

启用行号计算时，短像素模式会在 `retire` 计算中额外保留一个输出行，并将结果限制到 `output_h-1`。例如 5×5 输入、3×3 卷积核、步长 1、无补零、每个像素 8 字节且缓存行 16 字节时，输入行 1 实际用于输出行 0 和 1，建议保留至输出行 2；输入行 2 的保留参考也为 2。

| 参数 | 默认值 | 说明 |
|---|---:|---|
| `SETS`、`WAYS` | 128、2 | 缓存集合数和每组路数。 |
| `LINE_BYTES` | 16 | 每行字节数。 |
| `BUS_WIDTH`、`READ_WIDTH` | 32、32 | 外部读数据位宽和响应数据位宽。 |
| `DMA_MAX_BYTES` | `256*(BUS_WIDTH/8)` | 外部读取的最大传输字节数。 |
| `DEMAND_DEPTH` | 4 | 窗口缓存正式请求容量。 |
| `SI`、`LB`、`WB`、`WI` | 分别由集合数、行大小和路数计算 | 集合、行内字节、行内 32 位字及路号的位宽。 |
| `DEPTH`、`DA`、`TAGW` | 分别为 `WAYS*SETS*(LINE_BYTES/4)`、`$clog2(DEPTH)`、`32-LB-SI` | 保留的存储字深度、地址位宽及标签位宽参数。 |
| `p_defer_retire_shift`、`p_preview_request` | 均为 0 | 控制窗口缓存中的释放序号处理和预读路径。 |

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `cfg_valid` | 输入 | 1 | 表示缓存任务配置有效。 |
| `cfg_ready` | 输出 | 1 | 表示缓存能够接收任务配置。 |
| `cfg_base` | 输入 | 32 | 输入区域首字节地址。 |
| `cfg_bytes` | 输入 | 32 | 输入区域字节数。 |
| `cfg_bypass` | 输入 | 1 | 选择直接读取旁路。 |
| `cfg_geometry` | 输入 | 1 | 几何布局配置输入，直接传递至窗口缓存；窗口缓存内部未使用此信号。 |
| `req_valid` | 输入 | 1 | 表示正式读取请求有效。 |
| `req_ready` | 输出 | 1 | 表示能够接收正式读取请求。 |
| `preview_valid` | 输入 | 1 | 表示提前查询请求有效。 |
| `preview_addr` | 输入 | 32 | 提前查询请求的字节地址。 |
| `preview_index_valid` | 输入 | 1 | 表示提前查询窗口索引有效。 |
| `preview_index` | 输入 | 32 | 提前查询的窗口索引。 |
| `req_addr` | 输入 | 32 | 正式请求的字节地址。 |
| `req_geometry` | 输入 | 1 | 表示正式请求携带几何事件信息。 |
| `req_event_first` | 输入 | 1 | 表示请求为几何事件首个数据拍。 |
| `hint_valid` | 输入 | 1 | 表示下一次使用顺序提示有效。 |
| `hint_next` | 输入 | 32 | 当前缓存行的下一次使用顺序。 |
| `hint_pending` | 输出 | 1 | 表示缓存行等待使用顺序提示。 |
| `rsp_valid` | 输出 | 1 | 表示读取响应有效。 |
| `rsp_ready` | 输入 | 1 | 表示请求端能够接收响应。 |
| `rsp_data` | 输出 | `READ_WIDTH` | 返回请求端的读取数据。 |
| `rsp_error` | 输出 | 1 | 表示当前响应携带错误。 |
| `rsp_success` | 输出 | 1 | 表示存在成功读取响应。 |
| `rsp_failure` | 输出 | 1 | 表示存在失败读取响应。 |
| `arvalid` | 输出 | 1 | AXI 读地址有效。 |
| `arready` | 输入 | 1 | AXI 读地址接收就绪。 |
| `araddr` | 输出 | 32 | AXI 读突发首字节地址。 |
| `arlen` | 输出 | 8 | AXI 读突发拍数减一。 |
| `arsize` | 输出 | 3 | AXI 每拍字节数的二进制对数。 |
| `arburst` | 输出 | 2 | AXI 读突发地址类型。 |
| `rvalid` | 输入 | 1 | AXI 读响应数据有效。 |
| `rready` | 输出 | 1 | AXI 读响应数据接收就绪。 |
| `rdata` | 输入 | `BUS_WIDTH` | AXI 读响应数据。 |
| `rresp` | 输入 | 2 | AXI 读响应状态码。 |
| `rlast` | 输入 | 1 | 表示 AXI 读突发最后一拍。 |
| `cfg_windowed` | 输入 | 1 | 启用基于窗口索引的缓存管理。 |
| `cfg_prefetch_enable` | 输入 | 1 | 允许当前任务发起预取。 |
| `req_window_index_valid` | 输入 | 1 | 表示正式请求的窗口索引有效。 |
| `req_window_index` | 输入 | 32 | 正式请求的窗口索引。 |
| `req_window_epoch` | 输入 | 32 | 正式请求对应的通道分段编号。 |
| `req_window_retire` | 输入 | 32 | 请求对应数据建议保留截止的输出行号，或等待解码的字段。 |
| `req_window_progress` | 输入 | 32 | 所处理请求服务的输出行号，结果图从上到下自 0 编号。 |
| `prefetch_valid` | 输入 | 1 | 表示预取请求有效。 |
| `prefetch_ready` | 输出 | 1 | 表示能够接收预取请求。 |
| `prefetch_addr` | 输入 | 32 | 预取目标字节地址。 |
| `prefetch_window_index_valid` | 输入 | 1 | 表示预取窗口索引有效。 |
| `prefetch_window_index` | 输入 | 32 | 预取目标窗口索引。 |
| `prefetch_window_epoch` | 输入 | 32 | 预取目标的通道分段编号。 |
| `prefetch_window_retire` | 输入 | 32 | 预取数据建议保留截止的输出行号，或等待解码的字段。 |
| `prefetch_next_fragment` | 输入 | 1 | 表示预取候选为后续片段。 |
| `prefetch_ref_valid` | 输入 | 1 | 表示预取参考位置有效。 |
| `prefetch_ref_addr` | 输入 | 32 | 预取参考位置的字节地址。 |
| `prefetch_ref_index_valid` | 输入 | 1 | 表示预取参考位置的窗口索引有效。 |
| `prefetch_ref_index` | 输入 | 32 | 预取参考位置的窗口索引。 |
| `prefetch_ref_epoch` | 输入 | 32 | 预取参考位置的通道分段编号。 |

![缓存请求与响应的握手示例](../figures/timing/cache-handshake.png)

图示 `DEMAND_DEPTH=1`、配置完成且没有复位或重新配置的情形。响应 A 等待接收期间，请求 B 保持有效和地址稳定；A 被接收的同一上升沿可以接收 B。图中 B 的响应等待周期为示例，实际长度随命中、填充和背压变化。[可编辑时序源](../figures/timing/cache-handshake.json5) · [SVG](../figures/timing/cache-handshake.svg) · [离线预览](../figures/timing/cache-handshake.html)。

### `conv_windowed_cache`

源码：[conv_windowed_cache.sv](../../../rtl/npu/dma/cache/conv_windowed_cache.sv)。接口与 `conv_read_cache` 封装一致。独立实例默认 `SETS=32`、`WAYS=2`、`LINE_BYTES=16`、`DEMAND_DEPTH=4`。模块保存正式请求和对应响应，按接收顺序返回；预取队列深度为 8。内部地址范围比较中，正式请求地址（`req_addr`）采用 8 位分组比较，其余范围比较则启用分段减法（`p_split_compare=1`）。地址集合在启用窗口索引且索引有效时取索引低 `SI` 位，否则由地址的两段集合位异或得到。

该模块与封装的其余参数默认值相同：`BUS_WIDTH=32`、`READ_WIDTH=32`、`DMA_MAX_BYTES=256*(BUS_WIDTH/8)`、`SI=$clog2(SETS)`、`LB=$clog2(LINE_BYTES)`、`WB=$clog2(LINE_BYTES/4)`、`WI=(WAYS==1 ? 1 : $clog2(WAYS))`、`DEPTH=WAYS*SETS*(LINE_BYTES/4)`、`DA=$clog2(DEPTH)`、`TAGW=32-LB-SI`、`p_defer_retire_shift=1'b0`、`p_preview_request=1'b0`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `cfg_valid` | 输入 | 1 | 表示缓存任务配置有效。 |
| `cfg_ready` | 输出 | 1 | 表示缓存能够接收任务配置。 |
| `cfg_base` | 输入 | 32 | 输入区域首字节地址。 |
| `cfg_bytes` | 输入 | 32 | 输入区域字节数。 |
| `cfg_bypass` | 输入 | 1 | 选择直接读取旁路。 |
| `cfg_geometry` | 输入 | 1 | 几何布局配置输入；当前模块内部未使用。 |
| `req_valid` | 输入 | 1 | 表示正式读取请求有效。 |
| `req_ready` | 输出 | 1 | 表示能够接收正式读取请求。 |
| `preview_valid` | 输入 | 1 | 表示提前查询请求有效。 |
| `preview_addr` | 输入 | 32 | 提前查询请求的字节地址。 |
| `preview_index_valid` | 输入 | 1 | 表示提前查询窗口索引有效。 |
| `preview_index` | 输入 | 32 | 提前查询的窗口索引。 |
| `req_addr` | 输入 | 32 | 正式请求的字节地址。 |
| `req_geometry` | 输入 | 1 | 表示正式请求携带几何事件信息。 |
| `req_event_first` | 输入 | 1 | 表示请求为几何事件首个数据拍。 |
| `hint_valid` | 输入 | 1 | 表示下一次使用顺序提示有效。 |
| `hint_next` | 输入 | 32 | 当前缓存行的下一次使用顺序。 |
| `hint_pending` | 输出 | 1 | 表示缓存行等待使用顺序提示。 |
| `rsp_valid` | 输出 | 1 | 表示读取响应有效。 |
| `rsp_ready` | 输入 | 1 | 表示请求端能够接收响应。 |
| `rsp_data` | 输出 | `READ_WIDTH` | 返回请求端的读取数据。 |
| `rsp_error` | 输出 | 1 | 表示当前响应携带错误。 |
| `rsp_success` | 输出 | 1 | 表示存在成功读取响应。 |
| `rsp_failure` | 输出 | 1 | 表示存在失败读取响应。 |
| `arvalid` | 输出 | 1 | AXI 读地址有效。 |
| `arready` | 输入 | 1 | AXI 读地址接收就绪。 |
| `araddr` | 输出 | 32 | AXI 读突发首字节地址。 |
| `arlen` | 输出 | 8 | AXI 读突发拍数减一。 |
| `arsize` | 输出 | 3 | AXI 每拍字节数的二进制对数。 |
| `arburst` | 输出 | 2 | AXI 读突发地址类型。 |
| `rvalid` | 输入 | 1 | AXI 读响应数据有效。 |
| `rready` | 输出 | 1 | AXI 读响应数据接收就绪。 |
| `rdata` | 输入 | `BUS_WIDTH` | AXI 读响应数据。 |
| `rresp` | 输入 | 2 | AXI 读响应状态码。 |
| `rlast` | 输入 | 1 | 表示 AXI 读突发最后一拍。 |
| `cfg_windowed` | 输入 | 1 | 启用基于窗口索引的缓存管理。 |
| `cfg_prefetch_enable` | 输入 | 1 | 允许当前任务发起预取。 |
| `req_window_index_valid` | 输入 | 1 | 表示正式请求的窗口索引有效。 |
| `req_window_index` | 输入 | 32 | 正式请求的窗口索引。 |
| `req_window_epoch` | 输入 | 32 | 正式请求对应的通道分段编号。 |
| `req_window_retire` | 输入 | 32 | 请求对应数据建议保留截止的输出行号，或等待解码的字段。 |
| `req_window_progress` | 输入 | 32 | 所处理请求服务的输出行号，结果图从上到下自 0 编号。 |
| `prefetch_valid` | 输入 | 1 | 表示预取请求有效。 |
| `prefetch_ready` | 输出 | 1 | 表示能够接收预取请求。 |
| `prefetch_addr` | 输入 | 32 | 预取目标字节地址。 |
| `prefetch_window_index_valid` | 输入 | 1 | 表示预取窗口索引有效。 |
| `prefetch_window_index` | 输入 | 32 | 预取目标窗口索引。 |
| `prefetch_window_epoch` | 输入 | 32 | 预取目标的通道分段编号。 |
| `prefetch_window_retire` | 输入 | 32 | 预取数据建议保留截止的输出行号，或等待解码的字段。 |
| `prefetch_next_fragment` | 输入 | 1 | 表示预取候选为后续片段。 |
| `prefetch_ref_valid` | 输入 | 1 | 表示预取参考位置有效。 |
| `prefetch_ref_addr` | 输入 | 32 | 预取参考位置的字节地址。 |
| `prefetch_ref_index_valid` | 输入 | 1 | 表示预取参考位置的窗口索引有效。 |
| `prefetch_ref_index` | 输入 | 32 | 预取参考位置的窗口索引。 |
| `prefetch_ref_epoch` | 输入 | 32 | 预取参考位置的通道分段编号。 |

请求队列、响应队列和预取队列由父模块保存，填充返回通过父模块的填充控制更新缓存标签及状态记录。

请求查询、替换选择和数据填充的详细原理见[窗口缓存数据流](windowed-dataflow.md)。

前台状态包括 `FG_IDLE`、`FG_MISS`、`FG_RESP`，填充状态包括 `F_IDLE`、`F_REQ`、`F_DATA`。请求处理由 `conv_cache_request_path` 负责；各路标签、有效位、通道分段编号和替换顺序由 `conv_cache_metadata_way` 管理；每路数据由 `conv_sdp_ram` 保存；外部填充由 `conv_axi_span_reader` 执行。填充候选、预取重复检查以及缓存标签和状态记录的冲突检查共同决定是否启动填充。

`cfg_ready` 要求前台、填充、清除、预取描述、替换选择以及请求和响应队列均处于空闲状态。配置握手后采样区域、旁路、窗口和预取配置，并逐周期清除各集合有效位。正式请求处理时，越界进入错误响应，命中直接返回或进入响应状态，缺失进入 `FG_MISS`；缺失行命中或填充失败后进入 `FG_RESP`。预取接收要求已配置、启用预取、未旁路、未清除、当前没有配置请求且预取描述位置可用。重复或越界的预取描述不会推入预取队列。

填充启动后进入 `F_REQ`，外部读取请求被接收后进入 `F_DATA`。每个 `span_rsp_valid && span_rsp_ready` 数据拍累计错误；最后一拍完成后，当前填充结束，若同周期启动下一次选择填充则直接返回 `F_REQ`，否则返回 `F_IDLE`。填充错误会使对应需求返回错误；成功的旁路需求保存填充集合和路号，供后续查询使用。定义 `NPU_SIM_ASSERT` 时，参数检查要求 `SETS` 为不小于 2 的二的幂、`WAYS` 为 1 或 2、`LINE_BYTES` 为 8 至 256 的二的幂、`DEMAND_DEPTH` 为正的二的幂。

### `conv_sdp_ram`

源码：[conv_sdp_ram.sv](../../../rtl/npu/dma/cache/conv_sdp_ram.sv)。参数 `DEPTH=1024` 以 32 位字计，`AW=$clog2(DEPTH)`，`WRITE_WIDTH=32`，`READ_WIDTH=32`；在非仿真综合分支中，内部 `regfile` 采用默认自动推断参数，不在业务 RTL 中强制指定 `p_ram_style` 或 `ram_style`。`rd_addr`、`wr_addr` 均为 `AW` 位，按 32 位字寻址；`wr_strb` 为 `WRITE_WIDTH/8` 位，每位控制一个字节。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rd_en` | 输入 | 1 | 使能同步读取及读取组寄存。 |
| `rd_addr` | 输入 | `AW` | 以 32 位字为单位的读取地址。 |
| `rd_data` | 输出 | `READ_WIDTH` | 最近一次有效读取的数据。 |
| `wr_en` | 输入 | 1 | 使能写入。 |
| `wr_addr` | 输入 | `AW` | 以 32 位字为单位的写入地址。 |
| `wr_data` | 输入 | `WRITE_WIDTH` | 写入数据。 |
| `wr_strb` | 输入 | `WRITE_WIDTH/8` | 各字节写入使能。 |

在时钟上升沿，`rd_en` 更新同步读取结果和读取组选择；未使能读取时，输出保持最近一次读取结果。`wr_en` 和字节使能控制写入。模块按最大读写宽度划分 32 位存储块，普通分支使用同步读取的 `regfile`，定义 `ASIC_SRAM` 时使用 `smic40_sram_1r1w`。定义 `NPU_SIM_ASSERT` 时启用仿真断言：读写宽度须为 32 位的整数倍，其字数为二的幂，且 `DEPTH` 可被最大宽度对应的字数整除；同一存储组不得同时读写。

![缓存存储器同步读写时序](../figures/timing/cache-internal.png)

图示普通 `regfile` 分支、读写宽度均为 32 位的情形。A、B 为不同字地址，数据以十六进制表示；`wr_strb=0010` 更新 A 的第 1 字节。读取在上升沿采样，结果在该边沿后更新；`rd_en=0` 时输出保持。图中的两周期读取暂停仅为示例，暂停长度可变。[可编辑时序源](../figures/timing/cache-internal.json5) · [SVG](../figures/timing/cache-internal.svg) · [离线预览](../figures/timing/cache-internal.html)。

### `conv_next_use_predictor`

源码：[`conv_windowed_cache.sv`](../../../rtl/npu/dma/cache/conv_windowed_cache.sv)（原 `conv_next_use_predictor.sv` 已并入窗口缓存顶层）。`cfg_valid` 采样 `conv_im2col_pkg::conv_cfg_t` 类型的 `cfg` 和 32 位 `cfg_r`、`cfg_groups`，并启动任务级参数计算；`cfg_busy` 表示计算中，`cfg_eligible` 与 `enabled` 相同。启用预测的基本条件为 `cfg.input_s16=0`、`cfg.bypass_cache=0`，`cfg.input_base[3:0]=0`，`cfg.input_c` 和 `cfg.group_c` 非零且低 4 位为零，`cfg.group_offset[3:0]=0`；输入与输出的高、宽均非零。`cfg_r` 须为非零二的幂且 `cfg_r[31:28]=0`，`cfg_groups` 非零，水平与垂直步长为非零二的幂，水平与垂直膨胀率均非零。卷积核位置数须在 1 至 25 之间；派生跨度溢出或最终跨度达到 `32'hffff_ffff` 时不启用预测。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `cfg_valid` | 输入 | 1 | 采样卷积配置并开始计算任务参数。 |
| `cfg` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 卷积几何及输入布局配置。 |
| `cfg_r` | 输入 | 32 | 空间行方向每组复用的矩阵块数。 |
| `cfg_groups` | 输入 | 32 | 遍历中的调度分组总数。 |
| `cfg_eligible` | 输出 | 1 | 表示当前配置满足预测条件。 |
| `cfg_busy` | 输出 | 1 | 表示任务级几何派生参数正在计算。 |
| `enabled` | 输出 | 1 | 表示预测功能已启用。 |
| `start` | 输入 | 1 | 在配置阶段空闲且预测器不忙时启动预测。 |
| `input_y` | 输入 | 32 | 输入像素纵坐标。 |
| `input_x` | 输入 | 32 | 输入像素横坐标。 |
| `channel` | 输入 | 32 | 缓存行片段起始输入通道。 |
| `current_p` | 输入 | 32 | 当前访问的展平输出空间位置。 |
| `current_q` | 输入 | 32 | 当前访问的累加起点。 |
| `current_group` | 输入 | 32 | 当前访问的调度分组编号。 |
| `busy` | 输出 | 1 | 表示预测计算进行中。 |
| `done` | 输出 | 1 | 表示预测计算完成。 |
| `next_rank` | 输出 | 32 | 下一次完整缓存行使用顺序。 |

![下一次使用顺序预测结果流程](../figures/dma-cache/flow-predict-result.png)

可编辑图源为 [flow-predict-result.drawio](../figures/dma-cache/flow-predict-result.drawio)，另有 [SVG](../figures/dma-cache/flow-predict-result.svg)。

未复位时，`cfg_valid` 具有最高运行优先级；配置阶段 `cfg_phase != 0` 时继续计算配置。当 `cfg_valid=0`、`cfg_phase=0` 且 `start && !busy` 时，模块采样 32 位 `input_y`、`input_x`、`channel`、`current_p`、`current_q`、`current_group`。启用时模块逐个发射卷积核位置，经过坐标范围、步长整除、空间位置、累加位置、分组和顺序计算，取有效后续访问顺序的最小值；最后一个候选到达后 `done` 有效一拍，`next_rank` 保存结果。未启用时接收 `start` 的边沿产生 `done`，结果为 `32'hffff_ffff`；没有有效后续位置也使用此值。
