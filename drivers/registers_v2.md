# NPU AXI-Lite 寄存器映射

当前 NPU 配置接口已统一为标准 AXI-Lite 内存映射输入输出（MMIO）接口。寄存器从 NPU 窗口基地址 `0x1000_0000` 的 `0x000` 偏移开始连续定义，驱动侧使用字节偏移，验证侧 UVM 寄存器模型使用等价的字偏移（word offset，对应 `addr[8:2]`，且硬件要求 `addr[13:9] == 5'b0`）。寄存器接口的 RTL 实现位于 `rtl/axi_top/npu_axil_reg_if.sv`。

## 公共与能力寄存器地址表

| 字节偏移 | 字偏移 | 寄存器名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---:|---|---|---|---|
| `0x000` | `0x000` | `NPU_REG_CTRL` | RW / W1P[0] | `0x0000_0000` | 启动脉冲、数据位宽、量化模式、数据流与中断使能控制 |
| `0x004` | `0x001` | `NPU_REG_STATUS` | RO / W1C[2] | `0x0000_0020` / `0x21` | 就绪、忙、完成与错误状态，`DONE` 位通过写 1 清除 |
| `0x008` | `0x002` | `NPU_REG_WB_DATA` | RO | `0x0000_0000` | 最近一次任务完成状态的错误码写回（低 2 位有效） |
| `0x010` | `0x004` | `NPU_REG_LHS_BASE` | RW | `0x0000_0000` | 左矩阵（LHS）或输入激活（IA）起始字节地址 |
| `0x014` | `0x005` | `NPU_REG_RHS_BASE` | RW | `0x0000_0000` | 右矩阵（RHS）或权重（W）起始字节地址 |
| `0x018` | `0x006` | `NPU_REG_DST_BASE` | RW | `0x0000_0000` | 输出张量起始字节地址 |
| `0x01c` | `0x007` | `NPU_REG_BIAS_BASE` | RW | `0x0000_0000` | INT32 偏置数组起始字节地址，无偏置时写 0 |
| `0x020` | `0x008` | `NPU_REG_K` | RW | `0x0000_0000` | 输出行数（左矩阵行数） |
| `0x024` | `0x009` | `NPU_REG_N` | RW | `0x0000_0000` | 内积归约长度 |
| `0x028` | `0x00a` | `NPU_REG_M` | RW | `0x0000_0000` | 输出列数（右矩阵列数） |
| `0x02c` | `0x00b` | `NPU_REG_LHS_STRIDE_B` | RW | `0x0000_0000` | 左矩阵行跨度，单位为字节 |
| `0x030` | `0x00c` | `NPU_REG_RHS_STRIDE_B` | RW | `0x0000_0000` | 右矩阵列跨度，单位为字节 |
| `0x034` | `0x00d` | `NPU_REG_DST_STRIDE_B` | RW | `0x0000_0000` | 输出矩阵行跨度，单位为字节 |
| `0x038` | `0x00e` | `NPU_REG_LHS_ZP` | RW | `0x0000_0000` | 左矩阵输入零点偏移 |
| `0x03c` | `0x00f` | `NPU_REG_RHS_ZP` | RW | `0x0000_0000` | 右矩阵权重零点偏移 |
| `0x040` | `0x010` | `NPU_REG_DST_ZP` | RW | `0x0000_0000` | 输出零点偏移 |
| `0x044` | `0x011` | `NPU_REG_Q_MULT` | RW | `0x0000_0000` | 逐张量量化乘数或逐通道乘数数组字节地址 |
| `0x048` | `0x012` | `NPU_REG_Q_SHIFT` | RW | `0x0000_0000` | 逐张量量化移位值或逐通道移位数组字节地址 |
| `0x04c` | `0x013` | `NPU_REG_ACT_MIN` | RW | `0x0000_0000` | 输出激活裁剪下限 |
| `0x050` | `0x014` | `NPU_REG_ACT_MAX` | RW | `0x0000_0000` | 输出激活裁剪上限 |
| `0x054` | `0x015` | `NPU_REG_IA_REUSE` | RW | `0x0000_0000` | 输入激活缓存复用深度（$R$） |
| `0x058` | `0x016` | `NPU_REG_W_REUSE` | RW | `0x0000_0000` | 权重侧复用窗口（$W$） |
| `0x05c` | `0x017` | `NPU_REG_DATAFLOW` | RW | `0x0000_0000` | 数据流方向：`0` 表示权重驻留（WS），`1` 表示输入驻留（IS），仅 bit 0 有效 |
| `0x060` | `0x018` | `NPU_REG_ROW_GROUPS` | RW | `0x0000_0000` | 内部流行工作组总数，由外部软件预先计算 |
| `0x064` | `0x019` | `NPU_REG_ROW_TAIL_TILES` | RW | `0x0000_0000` | 最后一个行工作组的分块数，整除时写入 $R$ |
| `0x068` | `0x01a` | `NPU_REG_COL_GROUPS` | RW | `0x0000_0000` | 内部流列工作组总数，由外部软件预先计算 |
| `0x06c` | `0x01b` | `NPU_REG_COL_TAIL_TILES` | RW | `0x0000_0000` | 最后一个列工作组的分块数，整除时写入 $W$ |
| `0x070` | `0x01c` | `NPU_REG_CONFIG_ABI` | RO | `0x0000_0002` | 配置接口应用二进制接口（ABI）版本，当前固定为 2 |
| `0x0e4` | `0x039` | `NPU_REG_MATRIX_CAPS` | RO | 参数化 | 矩阵布局、数据流、输入激活缓存块数与部分和帧数能力 |
| `0x0e8` | `0x03a` | `NPU_REG_MATRIX_PS_ROWS` | RO | 参数化 | 物理部分和 RAM 行数约束 |
| `0x0ec` | `0x03b` | `NPU_REG_MATRIX_OUTPUT_BANKS` | RO | 参数化 | 低 16 位为 INT8 输出存储体数，高 16 位为 INT16 输出存储体数 |
| `0x0f0` | `0x03c` | `NPU_REG_DMA_MAX_BYTES` | RO | 参数化 | 单个 AXI DMA 突发允许的最大字节数 |
| `0x0f4` | `0x03d` | `NPU_REG_AXI_DATA_BITS` | RO | 参数化 | 物理 AXI4 数据端口宽度，单位为比特，支持 32 或 64 |
| `0x0f8` | `0x03e` | `NPU_REG_VECTOR_S16_CAPS` | RO | 参数化 | INT16 空间向量扩展能力（bits 1:0 有效） |
| `0x0fc` | `0x03f` | `NPU_REG_ID` | RO | `0x4e50_5531` | 设备标识字，固定为 ASCII `"NPU1"`（`0x4e50_5531`） |
| `0x140` | `0x050` | `NPU_REG_ZO_CTRL` | RW / W1P[3] | `0x0000_0000` | QZO 扰动、VPU 模式、随机舍入与坐标扰动控制 |
| `0x144` | `0x051` | `NPU_REG_ZO_SEED` | RW | `0x2468_ACE1` | QZO 32 位线性反馈移位寄存器（LFSR）种子 |
| `0x148` | `0x052` | `NPU_REG_ZO_SCALAR` | RW | `0x0000_0000` | QZO 有符号 INT8 差分标量（bits 7:0）与负学习率（bits 23:8） |
| `0x14c` | `0x053` | `NPU_REG_ZO_CLZ_STAT` | RO | 动态值 | bits 4:0 为 CLZ24 动态移位量，bits 31:5 为 L1 绝对值累加器高 27 位 |
| `0x150` | `0x054` | `NPU_REG_CMD_BASE_ADDR` | RW | `0x0000_0000` | 64 位硬件命令流缓冲区起始字节地址（必须 8 字节对齐） |
| `0x154` | `0x055` | `NPU_REG_CMD_CTRL` | RW / W1P[0] | `0x0000_0000` | 命令流启动脉冲、完成中断使能与命令条数 |
| `0x158` | `0x056` | `NPU_REG_CMD_STATUS` | RO / W1C[2] | `0x0000_0020` / `0x21` | 命令流就绪、忙、完成、错误码、存在标志与剩余命令数 |
| `0x15c` | `0x057` | `NPU_REG_FUSE_CTRL` | RW | `0x7f80_0000` | F1-A 写回融合使能、输出零点与激活裁剪范围 |
| `0x160` | `0x058` | `NPU_REG_FUSE_RHS_BASE` | RW | `0x0000_0000` | F1-A 融合残差支路（INT8）起始字节地址 |
| `0x164` | `0x059` | `NPU_REG_FUSE_ZP` | RW | `0x0000_0000` | F1-A 融合两路输入的 9 位有符号零点偏移 |
| `0x168` | `0x05a` | `NPU_REG_FUSE_OUT_MULT` | RW | `0x0000_0000` | F1-A 融合输出 Q31 重缩放乘数 |
| `0x16c` | `0x05b` | `NPU_REG_FUSE_OUT_SHIFT` | RW | `0x0000_0000` | F1-A 融合输入 1、输入 2 与输出右移量打包字 |

## CTRL 位定义

| 位域 | 常量名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---|---|---|---|
| 0 | `NPU_CTRL_START` | W1P | `0` | 写 1 产生单周期启动脉冲，读回值恒为 0 |
| 1 | `NPU_CTRL_CFG_16BITS_IA` | RW | `0` | 置 1 表示左矩阵或输入激活采用 INT16 格式 |
| 2 | `NPU_CTRL_PER_CHANNEL` | RW | `0` | 置 1 表示量化参数按输出通道数组读取 |
| 3 | `NPU_CTRL_DATAFLOW_IS` | RW | `0` | `1` 表示输入驻留（IS），`0` 表示权重驻留（WS） |
| 4 | `NPU_CTRL_IRQ_ENABLE` | RW | `0` | 置 1 表示单次任务完成后允许拉高中断信号 `irq` |
| 5 | `NPU_CTRL_CFG_16X8` | RW | `0` | 置 1 表示启用 INT16 输入、INT8 权重与 INT16 输出模式 |
| 6 | `NPU_CTRL_CONV` | RW | `0` | 置 1 表示启用硬件二维卷积与图像转列（im2col）模式 |
| 7 | `NPU_CTRL_CONV_BYPASS` | RW | `0` | 置 1 表示旁路二维卷积输入窗口缓存 |
| 8 | `NPU_CTRL_VECTOR_ENGINE` | RW | `0` | 置 1 表示启用 VCE 向量引擎执行深度可分离卷积、池化、逐元素加、Softmax 或基础向量运算，与 bit 6 互斥 |
| 9 | `NPU_CTRL_LHS_TILE_PACKED` | RW | `0` | 置 1 表示左矩阵采用 16×16 块状排列格式 |
| 10 | `NPU_CTRL_RHS_TILE_PACKED` | RW | `0` | 置 1 表示右矩阵采用 16×16 块状排列格式 |
| 31:11 | 保留 | RO | `0` | 写入忽略，读回恒为零 |

## STATUS 位定义

| 位域 | 常量名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---|---|---|---|
| 0 | `SA_READY` | RO | 动态 | NPU 计算阵列空闲就绪标志 |
| 1 | `BUSY` | RO | `0` | NPU 当前正在执行计算任务 |
| 2 | `NPU_STATUS_DONE` | RO / W1C | `0` | 本次计算任务完成锁存标志，写 1 清除 |
| 4:3 | `NPU_STATUS_ERR_MASK` | RO | `00` | 错误码：`00` 表示正常，`01` 表示配置错误，`10` 表示 DMA 或资源错误 |
| 5 | `REG_READY` | RO | `1` | AXI-Lite 寄存器通路就绪标志 |
| 31:6 | 保留 | RO | `0` | 读回恒为零 |

## 寄存器接口内部写端口复用与影子 RAM 机制

`rtl/axi_top/npu_axil_reg_if.sv` 同时服务于主机 CPU 的 AXI-Lite 从接口与硬件命令流提取器（`npu_cmd_fetcher.sv`）的内部写端口，其地址译码、仲裁与异常响应规则如下：

1. **双写口仲裁与地址译码**：寄存器字索引取自 `addr[8:2]`，且仅当 `addr[13:9] == 5'b0` 时落入有效寄存器窗口。当命令流内部写使能 `i_cmd_wr_valid` 拉高时，硬件优先选通命令流写索引 `i_cmd_wr_idx` 并将写字节选通固定为 `4'b1111`；否则选通 AXI-Lite 写通道。通用配置写使能信号满足 `wr_cfg_en = !npu_busy_q && (i_cmd_wr_valid || (write_commit && !i_cmd_busy && axil_wr_in_range))`，确保 NPU 或命令流引擎运行期间不会覆盖有效配置寄存器。
2. **AXI-Lite `SLVERR`（`2'b10`）错误响应条件**：除 `NPU_REG_STATUS` 与 `NPU_REG_CMD_STATUS` 的完成标志写 1 清除外，以下四类写事务均会返回 `SLVERR` 并丢弃写入值：
   - 在 `npu_busy_q || i_cmd_busy` 期间向任意其他寄存器发起写操作；
   - 在 `!npu_sa_ready` 状态下向 `NPU_REG_CTRL[0]` 写 1 启动单层任务；
   - 在 `i_cmd_busy || npu_busy_q || !npu_sa_ready` 状态下向 `NPU_REG_CMD_CTRL[0]` 写 1 启动命令流；
   - 向 `NPU_REG_IA_BANKS`（`0x108`）或 `NPU_REG_SHARED_SCRATCH_BANKS`（`0x118`）写入非法存储体数目或高位非零值。
3. **FPGA 分布式影子 RAM 读回优化**：在未定义 `ASIC_SYNTHESIS` 的 FPGA 构建中，模块例化一组 64×32 字节选通分布式影子 RAM（`shadow_ram_b0..b3`）与 64 位已写掩码 `shadow_written_q`，将 44 个纯读写（RW）寄存器的读回多路选择器折叠为单次表项查读。对于字索引大于等于 `0x40` 的新增寄存器，硬件将其静态重映射至空闲低位槽位：
   - `REG_ZO_CTRL`（`0x50`）映射至槽位 `0x00`；
   - `REG_ZO_SEED`（`0x51`）映射至槽位 `0x01`（未写入前读回复位默认值 `0x2468_ACE1`）；
   - `REG_ZO_SCALAR`（`0x52`）映射至槽位 `0x02`；
   - `REG_PS_CONTROL`（`0x48`）映射至槽位 `0x03`；
   - `REG_FUSE_CTRL..REG_FUSE_OUT_SHIFT`（`0x57..0x5b`）分别映射至槽位 `0x28..0x2b` 与 `0x2f`（其中 `REG_FUSE_CTRL` 未写入前读回复位默认值 `0x7f80_0000`）。

## 软件访问规范

`dsa_matmul_execute()` 根据 `dsa_matmul_config_t` 计算工作组参数、配置寄存器并等待任务完成。软件直接操作 MMIO 寄存器时，必须在启动计算前写入复用窗口及四个预计算工作组字段，同时按当前任务配置矩阵基地址、维度、跨度与量化参数。

## ABI 2 外部预计算分组参数

主机处理器、离线编译器或外部调度器在拉高 `NPU_CTRL_START` 之前计算并写入四个工作组字段，配置参数在启动至完成期间必须保持不变。软件先读取 `NPU_REG_ID` 验证设备标识，再以 `NPU_REG_CONFIG_ABI == 2` 确认当前硬件采用 ABI 2 配置接口。

设公开通用矩阵乘法（GEMM）形状为 $C[M, N] = A[M, K] \times B[K, N]$。本工程寄存器命名对应 `NPU_REG_K = M`（输出行数）、`NPU_REG_N = K`（归约长度）与 `NPU_REG_M = N`（输出列数）。权重驻留模式下内部流行维与列维分别对应 $M$ 与 $N$，输入驻留模式下分别对应 $N$ 与 $M$。计算分组时采用内部流维度以及外部求解得到的最终复用参数 $R$ 与 $W$。ABI 2 要求写入寄存器的 $R$ 与 $W$ 必须为非零最终值，其中 $R$ 支持 2 的幂次以及特殊值 `25`，启用帧调度时 $W$ 可取不超过物理帧数的任意正整数，两者均需满足当前分配的物理片上存储容量。软件辅助函数仍允许传入 `0` 以请求自动选择，并在返回前填入非零最终值。

```text
row_tiles      = ceil(stream_rows / array_size)
col_tiles      = ceil(stream_cols / array_size)
ROW_GROUPS     = ceil(row_tiles / R)
ROW_TAIL_TILES = row_tiles % R; 若余数为 0，则写入 R
COL_GROUPS     = ceil(col_tiles / W)
COL_TAIL_TILES = col_tiles % W; 若余数为 0，则写入 W
```

`drivers/gempact_tiling.h` 提供独立的 C 语言计算函数，`veri/top_regression/host_tiling.py` 提供一致的 Python 实现。驱动在配置寄存器前调用 C 函数，写入显式 $R$、$W$ 及四个工作组字段；固定形状模型可以在离线编译阶段预计算并固化这些字段，片上运行时不再执行整数除法。

RTL 在启动时仅校验四个工作组字段非零、尾组分块数不超过生效的 $R$ 或 $W$，以及组数不超出硬件计数器位宽；若校验失败则返回错误码 `01`。乘积关系与完整矩阵维度一致性由外部软件或离线编译器保证，RTL 不重复执行除法验证。

### 矩阵能力与 AXI 位宽查询

`dsa_matrix_query()` 首先核对设备标识与 ABI 版本，随后读取只读能力寄存器。`NPU_REG_MATRIX_CAPS` 的 bit 0、bit 1 与 bit 2 分别表示左矩阵分块排列、右矩阵分块排列与输入驻留数据流能力；bits 15:8 为初始输入激活缓存块数，bits 23:16 为部分和帧数，bits 31:24 为方形脉动阵列边长。矩阵调度函数同时读取 `NPU_REG_MATRIX_PS_ROWS` 与 `NPU_REG_MATRIX_OUTPUT_BANKS` 以检查容量约束。

在 AXI64 配置下，每个完整数据拍传输 8 字节，单次突发最多包含 256 拍（2,048 字节）；在 AXI32 配置下，每拍传输 4 字节，单次突发最多包含 256 拍（1,024 字节）。DMA 引擎同时按 4 KiB 地址边界拆分跨界突发事务。寄存器中的地址与跨度字段统一采用字节单位，内部描述符长度采用物理总线数据拍数，而配置口始终保持 32 位 AXI-Lite 访问。

驱动结构体中的 `axi_data_bits` 与 `dma_max_bytes` 分别保存物理数据位宽与单次突发字节上限。调度结果中的 `read_beats` 与 `write_beats` 按实际物理数据位宽统计数据拍数，`read_words` 与 `write_words` 按 32 位字统计，便于通过 `words × 4` 核算总线传输字节数。非对齐尾部写回的有效字节由 AXI 写选通信号 `WSTRB` 控制。

软件默认总线位宽按顺序采用显式宏 `DSA_SCHEDULE_AXI_DATA_BITS`、配置头中的 `NPU_CONFIG_NPU_AXI_DATA_WIDTH` 以及 32 位兼容值。运行时初始化调用 `dsa_matrix_query()` 后，硬件寄存器读回的有效位宽会覆盖软件默认值。

平台需按实际内存连续吞吐能力配置 `DSA_SCHEDULE_READ_BEAT_CYCLES` 与 `DSA_SCHEDULE_WRITE_BEAT_CYCLES`。当同步 RAM 能够每周期返回一拍数据时，编译驱动时设置 `DSA_SCHEDULE_READ_BEAT_CYCLES=1`。首拍访问延迟与多笔在途（outstanding）事务的重叠收益由内存控制器模型与代价函数共同建模。

独立 RTL 仿真的 32 字 `config.mem` 保留 word 29 的原有取数模式字段，word 30 的低 16 位与高 16 位分别存放行组数与列组数，word 31 的低 16 位与高 16 位分别存放行尾组大小与列尾组大小。硬件寄存器宽度为 32 位，当前仿真描述符与计数器最多支持 65,535 组。

## Conv 扩展与硬件 im2col 寄存器

二维卷积扩展复用了 GEMM 的 ABI 2 框架，并单独通过 `NPU_REG_CONV_CAPS` 声明卷积能力：高 16 位为版本号 `1`，bit 0 表示支持 INT8 卷积，bit 1 表示支持精确范围的 AXI 窄读（narrow read），bit 2 表示支持输入驻留卷积。标准全功能配置读回 `0x0001_0007`，禁用输入驻留模式的配置读回 `0x0001_0003`，未集成硬件卷积模块的配置读回 `0`。调用端在启用卷积模式前必须校验设备标识、ABI 版本以及 bit 0 与 bit 1；若启用输入驻留卷积，还必须校验 bit 2。

| 字节偏移 | 字偏移 | 寄存器名称 | 访问属性 | 复位值 | 字段说明 |
|---:|---:|---|---|---|---|
| `0x074` | `0x01d` | `NPU_REG_CONV_INPUT_BASE` | RW | `0x0000_0000` | 当前批次原始 NHWC 输入张量起始字节地址 |
| `0x078` | `0x01e` | `NPU_REG_CONV_INPUT_HW` | RW | `0x0000_0000` | 低 16 位为输入高度 $H$，高 16 位为输入宽度 $W$ |
| `0x07c` | `0x01f` | `NPU_REG_CONV_CHANNELS` | RW | `0x0000_0000` | 低 16 位为完整输入通道数 $C_{\text{in}}$，高 16 位为当前通道组输入通道数 |
| `0x080` | `0x020` | `NPU_REG_CONV_GROUP_OFFSET` | RW | `0x0000_0000` | 当前输入通道组的起始通道偏移（低 16 位有效） |
| `0x084` | `0x021` | `NPU_REG_CONV_KERNEL_HW` | RW | `0x0000_0000` | 低 16 位为卷积核高度 $K_h$，高 16 位为卷积核宽度 $K_w$ |
| `0x088` | `0x022` | `NPU_REG_CONV_OUTPUT_HW` | RW | `0x0000_0000` | 低 16 位为输出高度 $O_h$，高 16 位为输出宽度 $O_w$ |
| `0x08c` | `0x023` | `NPU_REG_CONV_STRIDE_HW` | RW | `0x0000_0000` | 低 16 位为垂直步长 `stride_h`，高 16 位为水平步长 `stride_w` |
| `0x090` | `0x024` | `NPU_REG_CONV_DILATION_HW` | RW | `0x0000_0000` | 低 16 位为垂直膨胀率 `dilation_h`，高 16 位为水平膨胀率 `dilation_w` |
| `0x094` | `0x025` | `NPU_REG_CONV_PADDING_HW` | RW | `0x0000_0000` | 低 16 位为顶部填充 `pad_top`，高 16 位为左侧填充 `pad_left` |
| `0x098` | `0x026` | `NPU_REG_CONV_INPUT_OFFSET` | RW | `0x0000_0000` | 有符号输入零点校正值（16 位符号扩展，范围 $-127$ 至 $128$） |
| `0x09c` | `0x027` | `NPU_REG_CONV_CAPS` | RO | 参数化 | 只读硬件卷积能力位图与扩展版本号 |
| `0x0a0` | `0x028` | `NPU_REG_CONV_HITS` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x0a4` | `0x029` | `NPU_REG_CONV_MISSES` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x0a8` | `0x02a` | `NPU_REG_CONV_READ_BYTES` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x0ac` | `0x02b` | `NPU_REG_CONV_CYCLES` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |

性能统计由仿真监视模块通过层级引用采集，硬件中各诊断保留地址统一读回零。

在硬件二维卷积模式下，`NPU_REG_CTRL` 的 bit 6 置 1 表示启用硬件卷积，bit 7 控制输入窗口缓存旁路，bit 3 选择权重驻留或输入驻留，bit 1 置 1 表示逻辑激活矩阵为校正后的 INT16，bit 2 置 1 表示逐通道量化，bit 5 置 0 表示 INT8 输出。原始 INT8 输入张量按 NHWC 布局存放于内存，寄存器 `NPU_REG_LHS_ZP` 与 `NPU_REG_RHS_ZP` 均写 0，输入零点校正由块 DMA 内部的卷积前端统一叠加一次，填充区域在校正后取值为零。

卷积映射到通用矩阵寄存器时满足 `K = Oh × Ow`、`N = Kh × Kw × group_c`、`M = 当前组输出通道数`。普通布局权重按 OHWI 排布且 `RHS_STRIDE_B = N`，也可以采用离线重排生成的 16×16 块状权重并置位 `NPU_CTRL_RHS_TILE_PACKED`（bit 10）。`DST_STRIDE_B` 为完整输出通道数 $C_{\text{out}}$，组基地址仅叠加当前组的起始通道偏移。`LHS_STRIDE_B = roundup(N, SIZE) × 2` 供输入激活调度器核算跨度，外部存储器无需分配展开后的图像转列矩阵。

`dsa_conv_s8_execute()` 每次提交一个批次中的一个通道组，输入数据在任务执行期间必须保持不变。驱动在启动前执行 RISC-V 内存屏障指令 `fence iorw, iorw`；在非一致性缓存平台上，调用方需在进入驱动前自行完成数据缓存刷写与失效维护。

## VCE 扩展寄存器

当 `NPU_REG_CTRL[8] = 1` 时，硬件选通向量计算引擎（VCE，`vector_engine`）。空间卷积与池化算子复用二维卷积几何寄存器，输入、权重、输出与逐通道量化参数复用公共地址寄存器；一维向量与逐元素加法（`ADD_S8`）使用 `NPU_REG_LHS_BASE`、`NPU_REG_RHS_BASE`、`NPU_REG_DST_BASE` 与 `NPU_REG_VECTOR_LENGTH`。

| 字节偏移 | 字偏移 | 寄存器名称 | 访问属性 | 复位值 | 字段说明 |
|---:|---:|---|---|---|---|
| `0x0b0` | `0x02c` | `NPU_REG_VECTOR_OP` | RW | `0x0000_0000` | bits 3:0 为向量操作码，bit 8 置 1 表示 INT16 输入 |
| `0x0b4` | `0x02d` | `NPU_REG_VECTOR_LENGTH` | RW | `0x0000_0000` | 一维向量或逐元素加法元素总数 |
| `0x0b8` | `0x02e` | `NPU_REG_VECTOR_CAPS` | RO | 参数化 | 算子能力、处理单元（PE）数量、深度卷积核面积上限与版本 |
| `0x0bc` | `0x02f` | `NPU_REG_VECTOR_CYCLES` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x0c0` | `0x030` | `NPU_REG_VECTOR_COMPUTE` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x0c4` | `0x031` | `NPU_REG_VECTOR_DMA_WAIT` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x0c8` | `0x032` | `NPU_REG_POOL_MAX_TAPS` | RO | 参数化 | 池化窗口最大元素数上限（256） |
| `0x0cc` | `0x033` | `NPU_REG_VECTOR_ADD_INPUT1_MULT` | RW | `0x0000_0000` | 输入 1 的 Q31 重缩放乘数（F1-A 写回融合复用） |
| `0x0d0` | `0x034` | `NPU_REG_VECTOR_ADD_INPUT1_SHIFT` | RW | `0x0000_0000` | 输入 1 的移位指数 |
| `0x0d4` | `0x035` | `NPU_REG_VECTOR_ADD_INPUT2_MULT` | RW | `0x0000_0000` | 输入 2 的 Q31 重缩放乘数（F1-A 写回融合复用） |
| `0x0d8` | `0x036` | `NPU_REG_VECTOR_ADD_INPUT2_SHIFT` | RW | `0x0000_0000` | 输入 2 的移位指数 |
| `0x0dc` | `0x037` | `NPU_REG_VECTOR_ADD_LEFT_SHIFT` | RW | `0x0000_0000` | 逐元素加法两路输入的共同左移量 |
| `0x0e0` | `0x038` | `NPU_REG_SOFTMAX_MAX_DEPTH` | RO | 参数化 | Softmax 单行支持的最大元素数 |
| `0x0f8` | `0x03e` | `NPU_REG_VECTOR_S16_CAPS` | RO | 参数化 | bits 1:0 为 INT16 深度卷积与池化空间向量能力 |
| `0x114` | `0x045` | `NPU_REG_VECTOR_S16_STATUS` | RO | 动态 | bits 4:0 为最近一次 INT16 空间任务执行状态 |

向量操作码编码如下：`0=DW_S8`、`1=AVGPOOL_S8`、`2=MAXPOOL_S8`、`3=MINPOOL_S8`、`4=SUM`、`5=MAX`、`6=MIN`、`7=DOT`、`8=HADAMARD`、`9=ADD_S8`、`10=SOFTMAX_S8`。`ADD_S8` 使用 INT8 输入与输出（`OP[8]=0`），两路输入零点偏移复用 `NPU_REG_LHS_ZP` 与 `NPU_REG_RHS_ZP`，输出零点、乘数、移位与激活范围复用公共量化寄存器。

`NPU_REG_VECTOR_CAPS[3:0]` 依次指示深度卷积、池化、INT8 向量与 INT16 向量能力，`CAPS[4]` 指示池化窗口上限寄存器存在，`CAPS[5]` 指示逐元素加法能力，`CAPS[6]` 指示 Softmax 能力，`CAPS[7]` 指示 `NPU_REG_VECTOR_S16_CAPS` 可用；bits 15:8 为处理单元数，bits 23:16 为深度卷积核面积上限（49），bits 31:24 为版本号 `1`。8 PE 配置读回 `0x0131_08ff`，4 PE 配置读回 `0x0131_04ff`。硬件同时禁止 `CTRL[6]`（Conv）与 `CTRL[8]`（VCE）同时置 1。

## 矩阵布局和存储能力

| 字节偏移 | 字偏移 | 寄存器名称 | 访问属性 | 字段说明 |
|---:|---:|---|---|---|
| `0x0e4` | `0x039` | `NPU_REG_MATRIX_CAPS` | RO | bits 0/1 为 LHS/RHS 块状排列能力，bit 2 为输入驻留能力；bits 15:8 为初始输入激活缓存块数，bits 23:16 为部分和帧数，bits 31:24 为阵列边长 |
| `0x0e8` | `0x03a` | `NPU_REG_MATRIX_PS_ROWS` | RO | 普通部分和行数约束，0 表示不采用独立行数限制 |
| `0x0ec` | `0x03b` | `NPU_REG_MATRIX_OUTPUT_BANKS` | RO | 低 16 位为 INT8 输出存储体数，高 16 位为 INT16 输出存储体数 |

块状排列布局按输出行分块与归约分块组织，每个分块固定包含 16 行、每行 16 个元素，尾部不足 16 时保持固定分块尺寸并补零。当卷积激活由硬件图像转列动态生成时，左矩阵不使用外存块状排列格式。

## 统一 64 KiB 共享 SRAM 动态分区与部分和策略

| 字节偏移 | 字偏移 | 寄存器名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---:|---|---|---|---|
| `0x100` | `0x040` | `NPU_REG_SHARED_TOTAL_BYTES` | RO | 动态 | 当前分配给 IA 与 PS 的有效共享数据 RAM 字节数（总容量减去片上共享暂存区（Scratchpad）容量） |
| `0x104` | `0x041` | `NPU_REG_SHARED_BANK_BYTES` | RO | 参数化 | 单个物理存储体的字节数（2048、4096 或 8192） |
| `0x108` | `0x042` | `NPU_REG_IA_BANKS` | RW | `1`（共享启用）/`0` | 分配给输入激活缓存的存储体数（bits 4:0 有效）；部分和使用剩余非 Scratchpad 存储体 |
| `0x10c` | `0x043` | `NPU_REG_IA_BANK_MASK` | RO | 动态 | 当前分区下允许分配的输入激活存储体数量位图（bit $n$ 为 1 表示允许 $n$ 个存储体） |
| `0x110` | `0x044` | `NPU_REG_PS_DIRECTORY_ROWS` | RO | 参数化 | 部分和目录的有效行容量 |
| `0x118` | `0x046` | `NPU_REG_SHARED_SCRATCH_BANKS` | RW | `LOCAL_SRAM_RST_BANKS` | 分配给片上共享暂存区的顶部物理存储体数（bits 4:0 有效，范围 `0..LOCAL_SRAM_MAX_BANKS`） |
| `0x11c` | `0x047` | `NPU_REG_SHARED_SCRATCH_BYTES` | RO | 动态 | 当前片上共享暂存区有效字节容量（`SHARED_SCRATCH_BANKS × SHARED_BANK_BYTES`） |
| `0x120` | `0x048` | `NPU_REG_PS_CONTROL` | RW | `0x0000_0000` | RAW32 存储、帧调度、帧高度与严格部分和界控制 |
| `0x124` | `0x049` | `NPU_REG_PS_CAPS` | RO | 动态 | 部分和存储、帧调度、紧凑输入激活与共享存储体模式能力 |
| `0x128` | `0x04a` | `NPU_REG_PS_COMMANDS` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x12c` | `0x04b` | `NPU_REG_PS_PRESSURE` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x130` | `0x04c` | `NPU_REG_PS_EARLY_FINISH` | RO | `0x0000_0000` | 保留诊断地址，读回恒为零 |
| `0x134` | `0x04d` | `NPU_REG_PS_POOL_BYTES` | RO | 动态 | 当前分区下的部分和数据池字节数（`SHARED_TOTAL_BYTES - IA_CACHE_BYTES`） |
| `0x138` | `0x04e` | `NPU_REG_IA_CACHE_BYTES` | RO | 动态 | 当前分区下的输入激活缓存字节数（`IA_BANKS × SHARED_BANK_BYTES`） |
| `0x13c` | `0x04f` | `NPU_REG_IM2COL_CACHE_BYTES` | RO | 参数化 | 二维卷积输入窗口缓存的数据容量，单位为字节 |

### 统一 64 KiB 共享 SRAM 动态分区规则

在统一 64 KiB 共享 SRAM 构建（8 个 8 KiB 物理存储体，最小部分和存储体数 `SHARED_MIN_PS_BANKS = 1`）中，顶部若干物理存储体可按层动态划拨给片上共享暂存区并通过 `rtl/axi_top/npu_local_sram_router.sv` 映射至 `0xF000_0000` 地址窗口，其余存储体由输入激活缓存与部分和数据池共享：

- **可配置范围与复位值**：上限满足 `LOCAL_SRAM_MAX_BANKS = SHARED_PHYSICAL_BANKS - 1 - SHARED_MIN_PS_BANKS`。在 8 × 8 KiB 配置下，`LOCAL_SRAM_MAX_BANKS = 6`，默认复位值 `LOCAL_SRAM_RST_BANKS = 6`（对应 48 KiB 片上共享暂存区、8 KiB 输入激活与 8 KiB 部分和）；在非 8 KiB 或总存储体数小于 8 的构建中复位值为 `0`。共享能力关闭时，`NPU_REG_SHARED_SCRATCH_BANKS` 与 `NPU_REG_SHARED_SCRATCH_BYTES` 均读回零。
- **位域与合法性检查**：`NPU_REG_SHARED_SCRATCH_BANKS` 仅使用 bits 4:0，bits 31:5 必须写零。写入值超过 `LOCAL_SRAM_MAX_BANKS`、高位非零、共享能力关闭或在 NPU 与命令流忙期间写入，均返回 AXI-Lite `SLVERR` 并维持原值不变。
- **自动回退约束**：成功写入 `NPU_REG_SHARED_SCRATCH_BANKS` 后，若当前 `IA_BANKS + SCRATCH_BANKS + SHARED_MIN_PS_BANKS > SHARED_PHYSICAL_BANKS`，硬件自动将 `NPU_REG_IA_BANKS` 重置为 `1`。
- **能力寄存器动态联动**：`NPU_REG_SHARED_TOTAL_BYTES`、`NPU_REG_IA_BANK_MASK`、`NPU_REG_PS_POOL_BYTES` 与 `NPU_REG_PS_CAPS[4]` 随 `NPU_REG_SHARED_SCRATCH_BANKS` 实时更新。在 8 KiB 物理存储体配置下，单个存储体已提供 8 KiB 输入激活容量，硬件将 `NPU_REG_IA_BANK_MASK` 限制为仅广播 bit 1，并将 `NPU_REG_PS_CAPS[4]` 置零以避免旧驱动分配超出输出环深度的多存储体输入激活复用。
- **命令流层间重分区**：硬件命令流可通过 `dsa_cmd_builder_emit_sram_scratch_banks()`（见 `drivers/dsa_cmd_stream.h`）在层间插入 `WAIT_IDLE` 后依次重写 `NPU_REG_SHARED_SCRATCH_BANKS` 与 `NPU_REG_IA_BANKS`。

`NPU_REG_IM2COL_CACHE_BYTES` 按硬件缓存集合数、路数与行字节数计算，默认值为 4,096 字节。该缓存独立于 IA 与 PS 共享数据 RAM 计数；当该寄存器读回零时，软件回退使用编译期常量 `DSA_IM2COL_CACHE_BYTES`。

### PS_CAPS 与 PS_CONTROL 位定义

`NPU_REG_PS_CAPS` 的 bits 31:24 为版本号 `1`，bits 23:16 为部分和帧数，低位定义如下：

| 位域 | 能力说明 |
|---:|---|
| 0 | 可寻址部分和帧存储 |
| 1 | 独立 $K$ 维度进度与容量调度 |
| 2 | 输入激活紧凑 INT8 存储 |
| 3 | 部分和采用 RAW32 存储 |
| 4 | IA 与 PS 共享存储体模式（受当前动态分区条件门控） |
| 5 | 保留，读回恒为零 |

`NPU_REG_PS_CONTROL` 的字段定义如下：

| 位域 | 功能说明 |
|---:|---|
| 0 | 软件写入 1，表示部分和采用 RAW32 格式存储 |
| 1 | 置 1 请求逐帧调度；置 0 由窗口形状与容量决定采用连续调度或逐帧调度 |
| 3:2 | 帧行高选择：`0` 由硬件自动选择，`1` 为 1 个分块（16 行），`2` 为 2 个分块（32 行），`3` 为整个 $R$ 组 |
| 5:4 | 软件写入 0；写入 `3` 视为非法配置 |
| 31:6 | 保留，写入零 |

## QZO 片上学习与扰动控制寄存器（`0x140`–`0x14C`）

以下四个寄存器支持片上量化零阶优化（QZO）权重扰动、随机舍入、Walsh-Hadamard 正交基生成与动态前导零统计，硬件实现与 `rtl/axi_top/npu_axil_reg_if.sv` 保持一致。

### `NPU_REG_ZO_CTRL` 位定义（`0x140`，字偏移 `0x050`，复位值 `0x0000_0000`）

| 位域 | 常量名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---|---|---|---|
| 0 | `NPU_ZO_PERTURB_ENABLE` | RW | `0` | 置 1 启用 QZO 权重 $\pm 1$ 扰动注入 |
| 2:1 | `NPU_ZO_MODE_MASK` | RW | `00` | VPU 工作模式：`00` 为正常推理（`NORMAL`），`01` 为指数滑动平均（`EMA`），`10` 为权重更新（`UPDATE`） |
| 3 | `NPU_ZO_SEED_LOAD` | W1P | `0` | 写 1 产生单周期脉冲，将 `NPU_REG_ZO_SEED` 装载至硬件 LFSR 并清零 L1 绝对值累加器，读回恒为 0 |
| 4 | `NPU_ZO_RWH_ENABLE` | RW | `0` | 置 1 启用随机 Walsh-Hadamard 正交扰动 |
| 5 | `NPU_ZO_SR_ENABLE` | RW | `0` | 置 1 启用 8 位 LFSR 硬件随机舍入 |
| 6 | `NPU_ZO_EMA_NODECAY` | RW | `0` | 置 1 启用交错微批次无衰减 EMA 累加模式 |
| 7 | `NPU_ZO_CLS_ENABLE` | RW | `0` | 置 1 启用按类别掩码的局部权重更新 |
| 11:8 | `NPU_ZO_TARGET_CLS` | RW | `0` | 目标类别索引（4 位无符号整数） |
| 15:12 | `NPU_ZO_NUM_CLASSES` | RW | `0` | 分类总类别数（4 位无符号整数，写 0 按 1 处理） |
| 21:16 | `NPU_ZO_H_IDX` | RW | `0` | 64 维 Walsh-Hadamard 行索引或单列坐标索引（6 位无符号整数） |
| 22 | `NPU_ZO_COORD_ENABLE` | RW | `0` | 置 1 启用单列坐标扰动模式（SC-BCGE+） |
| 23 | `NPU_ZO_MU_SEL` | RW | `0` | 扰动步长选择：`0` 对应 $\mu = 4$，`1` 对应 $\mu = 2$ |
| 31:24 | 保留 | RO | `0` | 写入忽略，读回恒为零 |

### `NPU_REG_ZO_SEED`、`NPU_REG_ZO_SCALAR` 与 `NPU_REG_ZO_CLZ_STAT` 位定义

- **`NPU_REG_ZO_SEED`（`0x144`，字偏移 `0x051`，RW，复位值 `0x2468_ACE1`）**：bits 31:0 存放 32 位 LFSR 初始种子；写入后需向 `NPU_REG_ZO_CTRL[3]` 写 1 触发装载。
- **`NPU_REG_ZO_SCALAR`（`0x148`，字偏移 `0x052`，RW，复位值 `0x0000_0000`）**：
  - bits 7:0：有符号 INT8 差分标量 `cfg_zo_diff_i8`；
  - bits 23:8：有符号 16 位负学习率 `cfg_zo_neg_lr_q8`（$-\eta_{\text{Q8}}$）；
  - bits 31:24：保留，读回恒为零。
- **`NPU_REG_ZO_CLZ_STAT`（`0x14c`，字偏移 `0x053`，RO）**：
  - bits 4:0：24 位前导零计数器输出的动态移位量 `zo_clz_k_out`；
  - bits 31:5：L1 绝对值累加器高 27 位 `zo_l1_abs_acc[31:5]`。

## 硬件命令流提取器寄存器（Plan C）

硬件命令流提取器（`rtl/axi_top/npu_cmd_fetcher.sv`）通过 AXI4 只读突发从共享内存连续拉取 64 位命令字，并经内部寄存器写端口直接配置 NPU 寄存器，使整网推理仅需一次主机处理器提交。软件构造与执行辅助函数位于 `drivers/dsa_cmd_stream.h`。

| 字节偏移 | 字偏移 | 寄存器名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---:|---|---|---|---|
| `0x150` | `0x054` | `NPU_REG_CMD_BASE_ADDR` | RW | `0x0000_0000` | 64 位命令流缓冲区起始字节地址，必须 8 字节对齐（bits 2:0 为 0） |
| `0x154` | `0x055` | `NPU_REG_CMD_CTRL` | RW / W1P[0] | `0x0000_0000` | 命令流启动脉冲、完成中断使能与命令总条数 |
| `0x158` | `0x056` | `NPU_REG_CMD_STATUS` | RO / W1C[2] | `0x0000_0020` / `0x21` | 提取器就绪、忙、完成标志、错误码、存在位与剩余命令条数 |

### `NPU_REG_CMD_CTRL` 位定义（`0x154`）

| 位域 | 常量名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---|---|---|---|
| 0 | `NPU_CMD_CTRL_START` | W1P | `0` | 写 1 产生单周期启动脉冲并清除 `CMD_STATUS.DONE`，读回恒为 0；若 `cmd_busy`、`npu_busy` 或 `!npu_sa_ready` 则返回 `SLVERR` |
| 1 | `NPU_CMD_CTRL_IRQ_ENABLE` | RW | `0` | 置 1 表示命令流完成后允许拉高 `irq` |
| 15:2 | 保留 | RO | `0` | 写入忽略，读回恒为零 |
| 31:16 | `CMD_COUNT` | RW | `0` | 本次执行的 64 位命令总条数（`NPU_CMD_CTRL_COUNT_SHIFT = 16`，有效范围 `1..65535`） |

### `NPU_REG_CMD_STATUS` 位定义（`0x158`）

| 位域 | 常量名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---|---|---|---|
| 0 | `NPU_CMD_STATUS_READY` | RO | 动态 | `!cmd_busy && !npu_busy && npu_sa_ready`，为 1 时可接收新命令流 |
| 1 | `NPU_CMD_STATUS_BUSY` | RO | `0` | 命令流提取器正在运行（状态机非空闲状态） |
| 2 | `NPU_CMD_STATUS_DONE` | RO / W1C | `0` | 命令流执行完成锁存位，写 1 清除（忙时仍可清除）；合法启动时自动清零 |
| 4:3 | `NPU_CMD_STATUS_ERR_MASK` | RO | `00` | 命令流错误码（右移 3 位）：`00=ERR_NONE`、`01=ERR_NPU_TASK`、`10=ERR_AXI_BUS`、`11=ERR_BAD_CFG`（条数为 0 或基址未 8 字节对齐） |
| 5 | `NPU_CMD_STATUS_PRESENT` | RO | `1` | 硬件命令流提取器存在标志；驱动通过 `dsa_cmd_stream_supported()` 检测该位 |
| 15:6 | 保留 | RO | `0` | 读回恒为零 |
| 31:16 | `CMD_REM` | RO | `0` | 当前尚未取指的剩余 64 位命令条数 |

### 64 位命令字格式与十六进制编码实例

每条命令占用 8 字节小端无符号整型（`uint64_t`），编码公式为 `((uint64_t)op << 62) | ((uint64_t)(reg_offset & 0xFFF) << 32) | (uint64_t)reg_data`：

| 位域 | 字段名称 | 功能说明 |
|---:|---|---|
| 63:62 | `op` | `0=DSA_CMD_OP_WRITE_REG`（写内部寄存器）、`1=DSA_CMD_OP_WAIT_IDLE`（等待 NPU 空闲并检查错误）、`2=DSA_CMD_OP_END`（提前结束命令流）、`3=DSA_CMD_OP_BURST_NEXT`（指定下一次 AXI4 读突发拉取的命令条数） |
| 61:44 | 保留 | 固定写零 |
| 43:32 | `reg_offset` | 12 位寄存器字节偏移；`WRITE_REG` 仅在 `reg_offset[11:9] == 3'b000` 时产生内部写使能（字索引为 `reg_offset[8:2]`），写入 `NPU_REG_CTRL[0]=1` 后自动暂停取指并等待本层完成 |
| 31:0 | `reg_data` | 32 位写入数据；`BURST_NEXT` 仅使用 bits 7:0 作为突发条数（写 0 按 1 处理），硬件自动按 4 KiB 边界、剩余条数与总线宽度裁剪突发长度 |

典型 64 位命令字十六进制编码实例如下：

| 操作意图 | `op` | `reg_offset` | `reg_data` | 64 位十六进制命令字 |
|---|---:|---:|---:|---|
| 跨层同步等待空闲 | `1` (`WAIT_IDLE`) | `0x000` | `0x0000_0000` | `0x4000_0000_0000_0000` |
| 动态划拨 4 个顶部存储体给片上共享暂存区 | `0` (`WRITE_REG`) | `0x118` | `0x0000_0004` | `0x0000_0118_0000_0004` |
| 设置输入激活存储体数为 1 | `0` (`WRITE_REG`) | `0x108` | `0x0000_0001` | `0x0000_0108_0000_0001` |
| 声明后续 37 条卷积配置命令连续突发预取 | `3` (`BURST_NEXT`) | `0x000` | `0x0000_0025` | `0xC000_0000_0000_0025` |
| 将本层输出写入片上本地 SRAM 起始地址 | `0` (`WRITE_REG`) | `0x018` | `0xF000_0000` | `0x0000_0018_F000_0000` |
| 启动逐通道块状权重硬件 Conv2D | `0` (`WRITE_REG`) | `0x000` | `0x0000_0457` | `0x0000_0000_0000_0457` |
| 结束命令流并置位完成标志 | `2` (`END`) | `0x000` | `0x0000_0000` | `0x8000_0000_0000_0000` |

软件通过 `dsa_cmd_stream_execute()` 写入 `NPU_REG_CMD_BASE_ADDR`、清除历史 `DONE`、执行 `fence iorw, iorw` 内存屏障后写入 `NPU_REG_CMD_CTRL` 启动命令流，并轮询 `NPU_REG_CMD_STATUS.DONE` 获取最终错误码。命令流运行期间，CPU 经 AXI-Lite 写入除 `NPU_REG_STATUS` 与 `NPU_REG_CMD_STATUS` 外的任意寄存器均返回 `SLVERR`。

## Conv2D + ADD_S8 写回融合寄存器（F1-A）

F1-A 写回融合通路在卷积输出重量化写回阶段直接读取残差支路 INT8 张量并完成 `ADD_S8` 逐元素融合，消除中间张量往返内存与独立 VCE 加法任务。两路输入乘数复用 VCE 的 `NPU_REG_VECTOR_ADD_INPUT1_MULT`（`0x0cc`）与 `NPU_REG_VECTOR_ADD_INPUT2_MULT`（`0x0d4`）；其余参数由以下 5 个寄存器配置，对应驱动辅助函数 `dsa_cmd_builder_emit_conv_add_fused()` 与 `dsa_cmd_builder_emit_fuse_disable()`（见 `drivers/dsa_cmd_stream.h`）。

| 字节偏移 | 字偏移 | 寄存器名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---:|---|---|---|---|
| `0x15c` | `0x057` | `NPU_REG_FUSE_CTRL` | RW | `0x7f80_0000` | 融合使能、输出零点与激活裁剪范围 |
| `0x160` | `0x058` | `NPU_REG_FUSE_RHS_BASE` | RW | `0x0000_0000` | 残差支路（加法第二输入，INT8）起始字节地址 |
| `0x164` | `0x059` | `NPU_REG_FUSE_ZP` | RW | `0x0000_0000` | 融合两路输入的 9 位有符号零点偏移 |
| `0x168` | `0x05a` | `NPU_REG_FUSE_OUT_MULT` | RW | `0x0000_0000` | 融合输出 Q31 有符号重缩放乘数（`output_multiplier`） |
| `0x16c` | `0x05b` | `NPU_REG_FUSE_OUT_SHIFT` | RW | `0x0000_0000` | 融合输入 1、输入 2 与输出右移量打包字 |

### F1-A 融合寄存器位域定义

**`NPU_REG_FUSE_CTRL`（`0x15c`，复位值 `0x7f80_0000`）**

| 位域 | 字段名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---|---|---|---|
| 0 | `FUSE_ADD_EN` | RW | `0` | 置 1 启用 `Conv2D + ADD_S8` 写回融合；后续非融合卷积层启动前必须写 `0` 关闭 |
| 7:1 | 保留 | RO | `0` | 写入忽略，读回恒为零 |
| 15:8 | `FUSE_OUT_ZP` | RW | `0x00` (`0`) | 融合后 INT8 输出零点（`output_offset`，有符号 8 位） |
| 23:16 | `FUSE_ACT_MIN` | RW | `0x80` (`-128`) | 融合后输出激活裁剪下限（`activation_min`，有符号 8 位） |
| 31:24 | `FUSE_ACT_MAX` | RW | `0x7f` (`127`) | 融合后输出激活裁剪上限（`activation_max`，有符号 8 位） |

**`NPU_REG_FUSE_ZP`（`0x164`，复位值 `0x0000_0000`）**

| 位域 | 字段名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---|---|---|---|
| 8:0 | `FUSE_IN1_ZP` | RW | `0` | 第一输入（Conv2D 写回结果）有符号 9 位零点偏移（`input1_offset`） |
| 15:9 | 保留 | RO | `0` | 写入忽略，读回恒为零 |
| 24:16 | `FUSE_IN2_ZP` | RW | `0` | 第二输入（残差支路）有符号 9 位零点偏移（`input2_offset`） |
| 31:25 | 保留 | RO | `0` | 写入忽略，读回恒为零 |

**`NPU_REG_FUSE_OUT_SHIFT`（`0x16c`，复位值 `0x0000_0000`）**

| 位域 | 字段名称 | 访问属性 | 复位值 | 功能说明 |
|---:|---|---|---|---|
| 5:0 | `FUSE_S0_SHIFT` | RW | `0` | 第一输入无符号 6 位右移量，软件编码为 `(31 - input1_shift - left_shift) & 0x3F` |
| 7:6 | 保留 | RO | `0` | 写入忽略，读回恒为零 |
| 13:8 | `FUSE_S1_SHIFT` | RW | `0` | 第二输入无符号 6 位右移量，软件编码为 `(31 - input2_shift - left_shift) & 0x3F` |
| 15:14 | 保留 | RO | `0` | 写入忽略，读回恒为零 |
| 21:16 | `FUSE_S2_SHIFT` | RW | `0` | 输出重缩放无符号 6 位右移量，软件编码为 `(31 - output_shift) & 0x3F` |
| 31:22 | 保留 | RO | `0` | 写入忽略，读回恒为零 |
