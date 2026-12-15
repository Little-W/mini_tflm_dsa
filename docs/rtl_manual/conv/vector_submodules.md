# 向量引擎与卷积共用算术子模块接口参考

[返回卷积模块索引](index.md)

本页汇总 `rtl/npu/conv/vector` 及其子目录下的向量执行引擎各模块端口参考，以及 `rtl/npu/conv` 下的共用乘法器 `registered_multiplier_s32`。关于向量引擎的架构划分、数据流与时序说明，可配合阅读[向量与融合算子执行域](../conv-vector.md)。

## 包含模块

- [`vector_engine`](#vector_engine)
- [`vector_config_check`](#vector_config_check)
- [`vector_pe`](#vector_pe)
- [`vector_reduce_alu`](#vector_reduce_alu)
- [`vector_round_shift`](#vector_round_shift)
- [`vector_scalar_multiplier`](#vector_scalar_multiplier)
- [`vector_activation_stage`](#vector_activation_stage)
- [`vector_activation_clamp`](#vector_activation_clamp)
- [`vector_softmax`](#vector_softmax)
- [`vector_softmax_accumulator`](#vector_softmax_accumulator)
- [`vector_writeback`](#vector_writeback)
- [`vector_banked_writeback`](#vector_banked_writeback)
- [`registered_multiplier_s32`](#registered_multiplier_s32)

## `vector_engine`

[卷积模块总览](../conv.md)

### 功能与时序

向量引擎连接任务控制、地址计算、操作数存储、运算和结果写回，支持向量求和与极值计算、逐元素运算、量化加法、深度卷积、池化和 Softmax。主要实例包括 `u_control`、`u_address`、`u_operand_store`、`u_config_check`、`u_writeback`、生成数组中的 `u_pe`、`u_reduce_alu`、`u_scalar_multiplier`、`u_softmax`、`u_rounding` 和 `u_activation`。



任务完成信息使用 `done_valid && done_ready` 握手；结果数据使用 `src_wvalid && src_wready` 握手。窗口请求和响应分别使用各自的 `valid/ready` 对。任务完成前接收已经发出的存储响应。

### 逐信号接口

来源：`rtl/npu/vector/vector_engine.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 向量引擎工作时钟 |
| `rst_n` | 输入 | `1` | 低有效异步复位 |
| `start` | 输入 | `1` | 提交新的向量任务 |
| `cfg` | 输入 | `$bits(vector_engine_pkg::vector_engine_cfg_t)` | 提交任务的完整运算配置 |
| `ready` | 输出 | `1` | 允许接收新任务 |
| `done_valid` | 输出 | `1` | 任务完成信息有效 |
| `done_ready` | 输入 | `1` | 接收任务完成信息 |
| `error` | 输出 | `[1:0]` | 任务完成时的错误分类 |
| `dma_cfg_valid` | 输出 | `1` | DMA 配置请求有效 |
| `dma_cfg_ready` | 输入 | `1` | DMA 已准备接收配置 |
| `dma_conv_enable` | 输出 | `1` | 启用卷积窗口读取 |
| `dma_range_enable` | 输出 | `1` | 启用地址范围检查 |
| `dma_conv_cfg` | 输出 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 卷积窗口几何和地址配置 |
| `dma_range_base` | 输出 | `[31:0]；数组 [4]` | 四个可访问地址区间的起点 |
| `dma_range_end` | 输出 | `[32:0]；数组 [4]` | 四个可访问地址区间的扩展末端 |
| `win_req_valid` | 输出 | `1` | 窗口读取请求有效 |
| `win_req_ready` | 输入 | `1` | 窗口读取请求可接收 |
| `win_req_p0` | 输出 | `[31:0]` | 窗口请求的输出空间起点 |
| `win_req_q0` | 输出 | `[31:0]` | 窗口请求的累加位置起点 |
| `win_req_cols` | 输出 | `[31:0]` | 窗口请求的有效通道数量 |
| `win_req_tag` | 输出 | `[1:0]` | 窗口请求使用的输入存储编号 |
| `win_rsp_valid` | 输入 | `1` | 窗口响应数据有效 |
| `win_rsp_ready` | 输出 | `1` | 引擎允许接收窗口响应 |
| `win_rsp_tag` | 输入 | `[1:0]` | 窗口响应对应的输入存储编号 |
| `win_rsp_col` | 输入 | `[31:0]` | 窗口响应的起始列编号 |
| `win_rsp_data` | 输入 | `[15:0]；数组 [WINDOW_LANES]` | 并行返回的有符号输入元素 |
| `win_rsp_mask` | 输入 | `[WINDOW_LANES-1:0]` | 各返回通道的数据有效标志 |
| `win_rsp_last` | 输入 | `1` | 当前窗口请求的最后一次响应 |
| `win_rsp_error` | 输入 | `1` | 当前窗口请求发生读取错误 |
| `win_busy` | 输入 | `1` | 窗口读取模块仍有未完成请求 |
| `quant_req_valid` | 输出 | `1` | 共享量化请求有效 |
| `quant_req_ready` | 输入 | `1` | 共享量化流水允许接收请求 |
| `quant_req_tag` | 输出 | `1` | 共享量化结果存储编号 |
| `quant_req_accumulator` | 输出 | `[31:0]；数组 [TILE]` | 各通道待量化的累加结果 |
| `quant_req_multiplier` | 输出 | `[31:0]；数组 [TILE]` | 各通道的量化乘数 |
| `quant_req_right` | 输出 | `[5:0]；数组 [TILE]` | 各通道的量化右移位数 |
| `quant_req_mask` | 输出 | `[TILE-1:0]` | 本次共享量化的有效通道 |
| `quant_req_offset` | 输出 | `[31:0]` | 共享量化的输出零点偏移 |
| `quant_req_minimum` | 输出 | `[31:0]` | 共享量化的激活下限 |
| `quant_req_maximum` | 输出 | `[31:0]` | 共享量化的激活上限 |
| `quant_rsp_valid` | 输入 | `1` | 共享量化返回数据有效 |
| `quant_rsp_tag` | 输入 | `1` | 共享量化返回结果的存储编号 |
| `quant_rsp_data` | 输入 | `[7:0]；数组 [TILE]` | 共享量化返回的各通道字节 |
| `o_weight_read_en` | 输出 | `1` | 共享权重存储读取使能 |
| `o_weight_read_addr` | 输出 | `[SHARED_STORAGE_ADDR_WIDTH-1:0]` | 以十六字节为单位的权重读取地址 |
| `i_weight_read_valid` | 输入 | `1` | 共享权重读取返回有效 |
| `i_weight_read_data` | 输入 | `[127:0]` | 共享权重读取返回的数据 |
| `o_weight_write_en` | 输出 | `1` | 共享权重存储写入使能 |
| `o_weight_write_addr` | 输出 | `[SHARED_STORAGE_ADDR_WIDTH-1:0]` | 以十六字节为单位的权重写入地址 |
| `o_weight_write_data` | 输出 | `[127:0]` | 共享权重存储写入数据 |
| `o_weight_write_mask` | 输出 | `[15:0]` | 共享权重写入的逐字节有效掩码 |
| `o_ps_read_en` | 输出 | `1` | 共享累加存储读取使能 |
| `o_ps_read_addr` | 输出 | `[SHARED_STORAGE_ADDR_WIDTH-1:0]` | 以六十四字节为单位的累加读取地址 |
| `i_ps_read_valid` | 输入 | `1` | 共享累加读取返回有效 |
| `i_ps_read_data` | 输入 | `[511:0]` | 共享累加读取返回的数据 |
| `o_ps_write_en` | 输出 | `1` | 共享累加存储写入使能 |
| `o_ps_write_addr` | 输出 | `[SHARED_STORAGE_ADDR_WIDTH-1:0]` | 以六十四字节为单位的累加写入地址 |
| `o_ps_write_data` | 输出 | `[511:0]` | 共享累加存储写入数据 |
| `i_storage_error` | 输入 | `1` | 共享存储访问错误 |
| `rd_req` | 输出 | `1` | 申请 DMA 读取通道 |
| `rd_start` | 输出 | `1` | 启动已授权的 DMA 读取 |
| `rd_granted` | 输入 | `1` | DMA 读取通道已授权 |
| `rd_im2col` | 输出 | `1` | 本次 DMA 读取使用卷积窗口模式 |
| `rd_p0` | 输出 | `[31:0]` | 卷积读取的输出空间起点 |
| `rd_q0` | 输出 | `[31:0]` | 卷积读取的累加位置起点 |
| `rd_base_addr` | 输出 | `[31:0]` | 线性读取的字节起始地址 |
| `rd_row_stride` | 输出 | `[31:0]` | 相邻读取行的字节地址步长 |
| `rd_rows_to_read` | 输出 | `[31:0]` | 本次读取的行数 |
| `rd_valid_cols` | 输出 | `[31:0]` | 每行需要保留的有效列数 |
| `rd_burst_len_m1` | 输出 | `[7:0]` | 读取突发长度减一 |
| `rd_use_16bits` | 输出 | `1` | 输入元素采用十六位格式 |
| `rd_busy` | 输入 | `1` | DMA 读取仍在进行 |
| `rd_done` | 输入 | `1` | DMA 读取事务完成 |
| `rd_error` | 输入 | `1` | DMA 读取事务发生错误 |
| `rd_data` | 输入 | `[15:0]；数组 [BUS_WIDTH/8]` | DMA 返回的并行有符号元素 |
| `rd_valid` | 输入 | `1；数组 [BUS_WIDTH/8]` | 各 DMA 返回元素的有效标志 |
| `rd_col_base` | 输入 | `[$clog2(DMA_SIZE)-1:0]` | DMA 返回数据的起始列位置 |
| `rd_raw_data` | 输入 | `[BUS_WIDTH-1:0]` | DMA 返回的原始总线数据 |
| `rd_raw_valid` | 输入 | `1` | DMA 原始总线数据有效 |
| `wr_req` | 输出 | `1` | 申请 DMA 写入通道 |
| `wr_start` | 输出 | `1` | 启动已授权的 DMA 写入 |
| `wr_granted` | 输入 | `1` | DMA 写入通道已授权 |
| `wr_base_addr` | 输出 | `[31:0]` | 结果写入的字节起始地址 |
| `wr_row_stride` | 输出 | `[31:0]` | 相邻结果行的字节地址步长 |
| `wr_rows_to_write` | 输出 | `[31:0]` | 本次结果写入的行数 |
| `wr_burst_len_m1` | 输出 | `[7:0]` | 结果写入突发长度减一 |
| `src_wdata` | 输出 | `[BUS_WIDTH-1:0]` | 交给 DMA 的结果总线数据 |
| `src_wmask` | 输出 | `[BUS_WIDTH/8-1:0]` | 结果总线的逐字节写入掩码 |
| `src_wvalid` | 输出 | `1` | 结果总线数据有效 |
| `src_wready` | 输入 | `1` | DMA 允许接收结果数据 |
| `wr_busy` | 输入 | `1` | DMA 写入仍在进行 |
| `wr_done` | 输入 | `1` | DMA 写入事务完成 |
| `wr_error` | 输入 | `1` | DMA 写入事务发生错误 |

## `vector_config_check`

[卷积模块总览](../conv.md)

### 功能与时序

模块分阶段检查 `cfg` 的字段、运算尺寸及地址范围。`start` 启动检查，`ready` 表示可接收请求，`done` 表示检查完成，`error` 表示检查失败；调用方在 `done` 有效之前保持 `cfg` 稳定。`i_input_range` 选择输入张量读取方式对应的受检范围；`kernel_count`、`position_count`、`input_bytes`、`output_bytes`、`weight_bytes` 返回计算结果，`o_read_end[4]` 给出四个读取区间不包含的右端点。时序状态包括 `CALCULATE`、`CAPTURE`、`FIELDS`、范围选择与比较，以及 `COMPLETE`。

### 逐信号接口

来源：`rtl/npu/conv/vector/vector_config_check.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效复位输入。 |
| `start` | 输入 | `1` | 启动一次向量任务配置检查。 |
| `i_input_range` | 输入 | `1` | 为输入张量读取方式选择受检地址区间。 |
| `cfg` | 输入 | `$bits(vector_engine_pkg::vector_engine_cfg_t)` | 检查完成前保持稳定的向量任务配置。 |
| `ready` | 输出 | `1` | 能够接收新的配置检查请求。 |
| `done` | 输出 | `1` | 本次配置检查完成。 |
| `error` | 输出 | `1` | 配置字段、尺寸或地址范围检查失败。 |
| `kernel_count` | 输出 | `[31:0]` | 卷积核或池化窗口包含的位置总数。 |
| `position_count` | 输出 | `[31:0]` | 输出图像的空间位置总数。 |
| `input_bytes` | 输出 | `[63:0]` | 输入数据需要占用的总字节数。 |
| `output_bytes` | 输出 | `[63:0]` | 输出数据需要占用的总字节数。 |
| `weight_bytes` | 输出 | `[63:0]` | 深度卷积权重需要占用的总字节数。 |
| `o_read_end` | 输出 | `[32:0]；数组 [4]` | 四个受检读取区间的右端地址，不包含该地址。 |

## `vector_pe`

[卷积模块总览](../conv.md)

### 功能与时序

`i_en` 有效的时钟上升沿保存 `i_op`、`i_a`、`i_b`、`i_acc` 及结果选择条件，随后由组合逻辑输出 `o_result`；暂停时操作数保持。操作码 0 为乘加，1 为求和，2、3 为极值选择，4 为有符号乘法，5、6 在 `ENABLE_EXTENDED_MULTIPLY` 打开时分别为无符号和混合符号乘法。输出保留 32 位。模块无复位端口和有效位输出。

### 逐信号接口

来源：`rtl/npu/conv/vector/vector_pe.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `i_en` | 输入 | `1` | 保存本周期操作码、操作数和累加初值。 |
| `i_op` | 输入 | `[2:0]` | 选择乘加、求和、极值或扩展乘法的操作码。 |
| `i_a` | 输入 | `[15:0]` | 第一个十六位运算输入。 |
| `i_b` | 输入 | `[15:0]` | 第二个十六位运算输入。 |
| `i_acc` | 输入 | `[31:0]` | 三十二位累加初值或极值比较初值。 |
| `o_result` | 输出 | `[31:0]` | 当前已寄存操作数的三十二位计算结果。 |

## `vector_reduce_alu`

[卷积模块总览](../conv.md)

### 功能与时序

对有符号 32 位 `i_lhs` 和 `i_rhs` 执行组合加法或极值选择。`i_max` 选择较大值，`i_min` 选择较小值，同时有效时 `i_min` 优先；加法保留低 32 位。`clk` 为保留接口，计算本身为组合逻辑。

### 逐信号接口

来源：`rtl/npu/conv/vector/vector_reduce_alu.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 保留的时钟接口。 |
| `i_lhs` | 输入 | `[31:0]` | 当前保存的三十二位有符号累计值或极值。 |
| `i_rhs` | 输入 | `[31:0]` | 本周期参与计算的三十二位有符号操作数。 |
| `i_max` | 输入 | `1` | 选择两个输入中的较大值。 |
| `i_min` | 输入 | `1` | 选择两个输入中的较小值，同时有效时优先于较大值选择。 |
| `o_result` | 输出 | `[31:0]` | 按当前模式求和或选择极值得到的结果。 |

## `vector_round_shift`

[卷积模块总览](../conv.md)

### 功能与时序

对 64 位有符号 `value` 按 `amount` 算术右移并按最近偶数规则舍入，输出 `result` 和向下取整结果 `floor_value`。`REGISTER_INPUT` 和 `REGISTER_MIDDLE` 分别决定输入与中间结果是否在时钟上升沿寄存；两者均关闭时为组合路径。该模块没有握手信号，调用方需按参数配置管理数据有效时序。

### 逐信号接口

来源：`rtl/npu/conv/vector/vector_round_shift.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 输入和中间数据寄存器使用的时钟。 |
| `value` | 输入 | `[63:0]` | 待舍入的完整有符号数值。 |
| `amount` | 输入 | `[5:0]` | 算术右移位数，范围为零至六十三。 |
| `result` | 输出 | `[63:0]` | 最近偶数舍入后的完整有符号结果。 |
| `floor_value` | 输出 | `[63:0]` | 算术右移后向下取整的完整有符号结果。 |

## `vector_scalar_multiplier`

[卷积模块总览](../conv.md)

### 功能与时序

`registered_multiplier_s32` 接收 `i_a` 和 `i_b` 两个 32 位有符号输入，输出 64 位 `o_product`。使能 `i_en` 共同推进可选输入寄存器、部分积寄存器和乘积寄存器，关闭使能时保持。`p_input_register` 和 `p_b_input_register` 分别控制输入 A、B 的寄存。`vector_scalar_multiplier` 例化该模块并将 `i_en` 接为常量 1；其 `a`、`b` 与 `product` 分别连接两个输入和乘积输出，默认配置具有部分积与最终乘积两个寄存边沿。

### 逐信号接口

来源：`rtl/npu/conv/vector/vector_scalar_multiplier.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `a` | 输入 | `[31:0]` | 第一个三十二位有符号乘数。 |
| `b` | 输入 | `[31:0]` | 第二个三十二位有符号乘数。 |
| `product` | 输出 | `[63:0]` | 乘法流水输出的完整六十四位有符号积。 |

## `vector_activation_stage`

本节同时说明 `vector_activation_clamp` 和 `vector_activation_stage`。限幅表示将结果限制在配置的最小值和最大值之间：小于下限时取下限，大于上限时取上限，其余值保持不变。

[卷积模块总览](../conv.md)

### 功能与时序

两者均提供量化、量化加法、二次幂平均池化及通用平均池化四路限幅结果，依次输出到 `o_result[0]` 至 `o_result[3]`。输入包括舍入数值、平均池化结果、`cfg_output_offset`、`cfg_minimum` 和 `cfg_maximum`。`vector_activation_clamp` 在时钟上升沿保存量化路径的偏移前阈值，其余路径组合输出。`vector_activation_stage` 例化 `u_base`，并在时钟上升沿保存量化加法的偏移候选与范围配置，再组合产生加法限幅结果；其余三路来自 `u_base`。

### 逐信号接口

来源：`rtl/npu/conv/vector/activation/vector_activation_stage.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 保存偏移候选和限幅配置的工作时钟 |
| `i_quantized_value` | 输入 | `[63:0]` | 当前本地量化已经完成舍入的结果 |
| `i_add_rounding_value` | 输入 | `[63:0]` | 当前舍入输出，在边沿后进入量化加法限幅阶段 |
| `i_average_floor` | 输入 | `[7:0]` | 二次幂平均池化向下取整的低八位值 |
| `i_average_rounded` | 输入 | `[7:0]` | 二次幂平均池化最近偶数舍入的低八位值 |
| `i_average_divided` | 输入 | `[8:0]` | 通用平均池化完成符号恢复的九位值 |
| `cfg_output_offset` | 输入 | `[31:0]` | 输出零点偏移，使用低八位有符号值 |
| `cfg_minimum` | 输入 | `[31:0]` | 当前结果对应的完整激活下限 |
| `cfg_maximum` | 输入 | `[31:0]` | 当前结果对应的完整激活上限 |
| `o_result` | 输出 | `[3:0] [31:0]` | 量化、量化加法、二次幂平均池化与通用平均池化的完整结果 |

## `vector_activation_clamp`

本节同时说明 `vector_activation_clamp` 和 `vector_activation_stage`。限幅表示将结果限制在配置的最小值和最大值之间：小于下限时取下限，大于上限时取上限，其余值保持不变。

[卷积模块总览](../conv.md)

### 功能与时序

两者均提供量化、量化加法、二次幂平均池化及通用平均池化四路限幅结果，依次输出到 `o_result[0]` 至 `o_result[3]`。输入包括舍入数值、平均池化结果、`cfg_output_offset`、`cfg_minimum` 和 `cfg_maximum`。`vector_activation_clamp` 在时钟上升沿保存量化路径的偏移前阈值，其余路径组合输出。`vector_activation_stage` 例化 `u_base`，并在时钟上升沿保存量化加法的偏移候选与范围配置，再组合产生加法限幅结果；其余三路来自 `u_base`。

### 逐信号接口

来源：`rtl/npu/conv/vector/activation/vector_activation_clamp.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 限幅上下限预处理寄存器的时钟 |
| `cfg_output_offset` | 输入 | `[31:0]` | 输出零点偏移，量化路径使用有效低八位 |
| `cfg_minimum` | 输入 | `[31:0]` | 完整有符号激活下限 |
| `cfg_maximum` | 输入 | `[31:0]` | 完整有符号激活上限 |
| `i_quantized_value` | 输入 | `[63:0]` | 本地量化流水已经舍入的结果 |
| `i_add_rounded_value` | 输入 | `[63:0]` | 量化加法已经舍入的结果 |
| `i_average_floor` | 输入 | `[7:0]` | 二次幂平均池化向下取整的低八位结果 |
| `i_average_rounded` | 输入 | `[7:0]` | 二次幂平均池化最近偶数舍入的低八位结果 |
| `i_average_divided` | 输入 | `[8:0]` | 通用平均池化完成符号恢复的九位结果 |
| `o_result` | 输出 | `[3:0] [31:0]` | 四类完整限幅结果，数组下标含义见模块说明 |

## `vector_softmax`

Softmax 将一组输入经过指数计算后，按指数值总和归一化。INT8 表示 8 位有符号整数，Q31 表示使用 31 个小数位的定点格式。

[卷积模块总览](../conv.md)

### 功能与时序

模块以预先生成的 Q31 指数表计算 INT8 Softmax，并采用最近偶数舍入。`start` 提交长度为 `depth` 的任务，`ready` 表示可接收任务，`done` 表示全部输出已经生成，`error` 表示长度或查表读取错误。模块通过 `input_index` 和 `input_data` 读取输入，以 `lut_req_valid && lut_req_ready` 发出查表请求，通过 `lut_rsp_valid` 接收结果。`exp_we`、`exp_index`、`exp_wdata` 和 `exp_rdata` 连接外部指数值存储；`out_we`、`out_index`、`out_data` 写出归一化结果；`mul_a`、`mul_b` 和 `mul_product` 连接共享乘法器。`MULTIPLIER_LATENCY` 与 `INPUT_REGISTERED` 配置外部数据路径的时序。

### 逐信号接口

来源：`rtl/npu/conv/vector/softmax/vector_softmax.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效复位输入。 |
| `start` | 输入 | `1` | 开始当前向量的 Softmax 计算。 |
| `depth` | 输入 | `[31:0]` | 本次参与 Softmax 的有效元素数。 |
| `ready` | 输出 | `1` | 能够接收新的 Softmax 任务。 |
| `done` | 输出 | `1` | 本次 Softmax 的全部输出已生成。 |
| `error` | 输出 | `[1:0]` | 当前任务发生长度或查表读取错误。 |
| `input_index` | 输出 | `[IW-1:0]` | 当前需要读取的输入元素索引。 |
| `input_data` | 输入 | `[7:0]` | 所选输入元素的有符号八位数值。 |
| `lut_req_valid` | 输出 | `1` | 指数近似查表请求有效。 |
| `lut_req_ready` | 输入 | `1` | 查表读取逻辑能够接收当前请求。 |
| `lut_index` | 输出 | `[7:0]` | 指数近似表的读取索引。 |
| `lut_rsp_valid` | 输入 | `1` | 指数近似表返回数据有效。 |
| `lut_rsp_data` | 输入 | `[31:0]` | 指数近似表返回的数值。 |
| `lut_rsp_error` | 输入 | `1` | 指数近似表读取发生错误。 |
| `exp_we` | 输出 | `1` | 使能写入当前元素的指数近似值。 |
| `exp_index` | 输出 | `[IW-1:0]` | 指数值缓存的当前读写索引。 |
| `exp_wdata` | 输出 | `[31:0]` | 待写入缓存的指数近似值。 |
| `exp_rdata` | 输入 | `[31:0]` | 指数值缓存返回的数据。 |
| `out_we` | 输出 | `1` | 当前归一化结果的写入使能。 |
| `out_index` | 输出 | `[IW-1:0]` | 当前归一化结果的元素索引。 |
| `out_data` | 输出 | `[7:0]` | 当前元素的八位 Softmax 输出。 |
| `mul_a` | 输出 | `[31:0]` | 共享乘法器的第一个有符号操作数。 |
| `mul_b` | 输出 | `[31:0]` | 共享乘法器的第二个有符号操作数。 |
| `mul_product` | 输入 | `[63:0]` | 共享乘法器返回的完整有符号乘积。 |

## `vector_softmax_accumulator`

[卷积模块总览](../conv.md)

### 功能与时序

模块累计 20 位指数近似值。`i_vld` 标识输入 `i_value` 和 `i_increment` 有效，输入在当前上升沿保存，并在下一上升沿加到 32 位 `o_sum`；可连续接收有效数据。`i_clear` 在时钟上升沿清除累计值及待处理标志；`rst_n` 拉低时异步清除待处理标志，在 `rst_n` 保持低电平期间的时钟上升沿清除累计值。

### 逐信号接口

来源：`rtl/npu/conv/vector/softmax/vector_softmax_accumulator.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效复位输入。 |
| `i_clear` | 输入 | `1` | 清除指数累计值和待处理输入标志。 |
| `i_vld` | 输入 | `1` | 本周期的指数值及舍入进位有效。 |
| `i_value` | 输入 | `[19:0]` | 待累加的二十位指数近似值。 |
| `i_increment` | 输入 | `1` | 待累加值的舍入增量。 |
| `o_sum` | 输出 | `[31:0]` | 流水累计得到的三十二位指数和。 |

## `vector_writeback`

[卷积模块总览](../conv.md)

### 功能与时序

两种写回模块均接收 `request_valid`、`request_address`、`request_bytes`、`request_byte_output`、`result_words`、`request_coalesce` 和 `request_last`；`request_valid && request_ready` 表示请求被接收。允许合并时，相邻地址的数据可保存在同一待发送事务；`flush` 促使已缓存数据发送。`wr_req`、`wr_granted` 和 `wr_start` 连接 DMA 写入仲裁，`src_wvalid && src_wready` 传输 `src_wdata` 和 `src_wmask`，`wr_done`、`wr_error` 返回事务结果。模块以 `busy`、`done`、`error` 报告状态。`vector_banked_writeback` 使用两组字节存储区，并在请求的最后一个总线字存入相应存储区时拉高 `request_ready`，请求方在此前需要保持请求内容稳定。

### 逐信号接口

来源：`rtl/npu/conv/vector/writeback/vector_writeback.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效复位输入。 |
| `request_valid` | 输入 | `1` | 本次向量结果写回请求有效。 |
| `request_ready` | 输出 | `1` | 能够接收本次向量结果及写回描述符。 |
| `request_address` | 输入 | `[31:0]` | 本次结果的目标字节地址。 |
| `request_bytes` | 输入 | `[COUNT_WIDTH-1:0]` | 本次结果包含的有效字节数。 |
| `request_byte_output` | 输入 | `1` | 每个三十二位结果仅输出其低八位。 |
| `result_words` | 输入 | `[32*TILE-1:0]` | 按通道排列的三十二位计算结果。 |
| `request_coalesce` | 输入 | `1` | 允许与相邻地址的待写结果合并。 |
| `request_last` | 输入 | `1` | 该请求为当前结果序列的最后一项。 |
| `flush` | 输入 | `1` | 将当前已缓存的结果发送到写入器。 |
| `busy` | 输出 | `1` | 仍有待发送结果或在途写事务。 |
| `done` | 输出 | `1` | 当前结果序列的写回完成。 |
| `error` | 输出 | `1` | 当前结果序列发生写回错误。 |
| `wr_req` | 输出 | `1` | 向共享 DMA 仲裁器请求写入资源。 |
| `wr_start` | 输出 | `1` | 在获得授权后启动本次写事务。 |
| `wr_granted` | 输入 | `1` | 共享 DMA 仲裁器授予写入资源。 |
| `wr_base_addr` | 输出 | `[31:0]` | 当前写事务的起始字节地址。 |
| `wr_row_stride` | 输出 | `[31:0]` | 当前写事务相邻行的字节间隔。 |
| `wr_rows_to_write` | 输出 | `[31:0]` | 当前写事务需要输出的行数。 |
| `wr_burst_len_m1` | 输出 | `[7:0]` | 当前写事务突发拍数减一。 |
| `src_wdata` | 输出 | `[BUS_WIDTH-1:0]` | 当前待发送的总线数据。 |
| `src_wmask` | 输出 | `[BUS_WIDTH/8-1:0]` | 当前总线数据的有效字节掩码。 |
| `src_wvalid` | 输出 | `1` | 当前待发送的总线数据有效。 |
| `src_wready` | 输入 | `1` | 下游写入器允许接收本拍数据。 |
| `wr_done` | 输入 | `1` | 下游写入器完成当前事务。 |
| `wr_error` | 输入 | `1` | 下游写入器报告当前事务错误。 |

## `vector_banked_writeback`

[卷积模块总览](../conv.md)

### 功能与时序

两种写回模块均接收 `request_valid`、`request_address`、`request_bytes`、`request_byte_output`、`result_words`、`request_coalesce` 和 `request_last`；`request_valid && request_ready` 表示请求被接收。允许合并时，相邻地址的数据可保存在同一待发送事务；`flush` 促使已缓存数据发送。`wr_req`、`wr_granted` 和 `wr_start` 连接 DMA 写入仲裁，`src_wvalid && src_wready` 传输 `src_wdata` 和 `src_wmask`，`wr_done`、`wr_error` 返回事务结果。模块以 `busy`、`done`、`error` 报告状态。`vector_banked_writeback` 使用两组字节存储区，并在请求的最后一个总线字存入相应存储区时拉高 `request_ready`，请求方在此前需要保持请求内容稳定。

### 逐信号接口

来源：`rtl/npu/conv/vector/writeback/vector_banked_writeback.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效复位输入。 |
| `request_valid` | 输入 | `1` | 本次向量结果写回请求有效。 |
| `request_ready` | 输出 | `1` | 能够接收本次向量结果及写回描述符。 |
| `request_address` | 输入 | `[31:0]` | 本次结果的目标字节地址。 |
| `request_bytes` | 输入 | `[COUNT_WIDTH-1:0]` | 本次结果包含的有效字节数。 |
| `request_byte_output` | 输入 | `1` | 每个三十二位结果仅输出其低八位。 |
| `result_words` | 输入 | `[32*TILE-1:0]` | 按通道排列的三十二位计算结果。 |
| `request_coalesce` | 输入 | `1` | 允许与相邻地址的待写结果合并。 |
| `request_last` | 输入 | `1` | 该请求为当前结果序列的最后一项。 |
| `flush` | 输入 | `1` | 将当前已缓存的结果发送到写入器。 |
| `busy` | 输出 | `1` | 仍有待发送结果或在途写事务。 |
| `done` | 输出 | `1` | 当前结果序列的写回完成。 |
| `error` | 输出 | `1` | 当前结果序列发生写回错误。 |
| `wr_req` | 输出 | `1` | 向共享 DMA 仲裁器请求写入资源。 |
| `wr_start` | 输出 | `1` | 在获得授权后启动本次写事务。 |
| `wr_granted` | 输入 | `1` | 共享 DMA 仲裁器授予写入资源。 |
| `wr_base_addr` | 输出 | `[31:0]` | 当前写事务的起始字节地址。 |
| `wr_row_stride` | 输出 | `[31:0]` | 当前写事务相邻行的字节间隔。 |
| `wr_rows_to_write` | 输出 | `[31:0]` | 当前写事务需要输出的行数。 |
| `wr_burst_len_m1` | 输出 | `[7:0]` | 当前写事务突发拍数减一。 |
| `src_wdata` | 输出 | `[BUS_WIDTH-1:0]` | 当前待发送的总线数据。 |
| `src_wmask` | 输出 | `[BUS_WIDTH/8-1:0]` | 当前总线数据的有效字节掩码。 |
| `src_wvalid` | 输出 | `1` | 当前待发送的总线数据有效。 |
| `src_wready` | 输入 | `1` | 下游写入器允许接收本拍数据。 |
| `wr_done` | 输入 | `1` | 下游写入器完成当前事务。 |
| `wr_error` | 输入 | `1` | 下游写入器报告当前事务错误。 |

## `registered_multiplier_s32`

[卷积模块总览](../conv.md)

### 功能与时序

`registered_multiplier_s32` 接收 `i_a` 和 `i_b` 两个 32 位有符号输入，输出 64 位 `o_product`。使能 `i_en` 共同推进可选输入寄存器、部分积寄存器和乘积寄存器，关闭使能时保持。`p_input_register` 和 `p_b_input_register` 分别控制输入 A、B 的寄存。`vector_scalar_multiplier` 例化该模块并将 `i_en` 接为常量 1；其 `a`、`b` 与 `product` 分别连接两个输入和乘积输出，默认配置具有部分积与最终乘积两个寄存边沿。

### 逐信号接口

来源：`rtl/common/arithmetic/registered_multiplier_s32.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `i_en` | 输入 | `1` | 共同推进输入寄存与乘法流水的使能。 |
| `i_a` | 输入 | `[31:0]` | 第一个三十二位有符号乘数。 |
| `i_b` | 输入 | `[31:0]` | 第二个三十二位有符号乘数。 |
| `o_product` | 输出 | `[63:0]` | 寄存后的完整六十四位有符号乘积。 |
