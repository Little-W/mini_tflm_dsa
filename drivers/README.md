# DSA 底层驱动与命令流运行时指南

本目录提供面向片上 RV32IM 处理器（PicoRV32）的 NPU 底层 C/C++ 驱动栈，覆盖 AXI-Lite MMIO 寄存器访问、统一 64 KiB 共享 SRAM 动态分区调度、Plan C 64 位硬件命令流构建与提交，以及 TensorFlow Lite for Microcontrollers（TFLM）单个自定义算子 `NPU_CMD_STREAM` 与 Fast-Invoke 快速调用运行时。完整的软件架构与离线编译体系说明见 [软件驱动与 NPUC v2 离线编译体系](../docs/software.md)，详细寄存器偏移与位域定义见 [NPU AXI-Lite 寄存器映射](registers_v2.md)。

## 软件分层与目录文件清单

驱动栈按自底向上的职责划分为四个层次：MMIO 寄存器与中断层、存储分区与算子调度层、Plan C 命令流层，以及 TFLM 自定义算子封装层。

| 文件路径 | 所属层次 | 主要职责与对外接口 |
|---|---|---|
| `dsa_accel.h`、`dsa_accel.c` | MMIO 与中断层 | 定义 `DSA_MMIO_BASE`（`0x1000_0000`）、寄存器读写函数 `dsa_reg_write`/`dsa_reg_read`、PicoRV32 中断号 3 控制函数（`dsa_irq_enable`/`dsa_irq_disable`/`dsa_irq_take_result`/`dsa_irq_handler`）以及矩阵乘法接口 `dsa_matmul_plan`/`dsa_matmul_execute`/`dsa_matmul_start_irq` |
| `dsa_matrix.h` | 能力查询层 | 提供 `dsa_matrix_query()` 查询阵列边长、AXI 数据位宽（`0x0f4`）、DMA 最大突发字节数（`0x0f0`）与 16×16 分块排列辅助函数 |
| `dsa_memory.h`、`dsa_memory_schedule.h` | 共享存储调度层 | 查询共享 SRAM 物理存储体容量、配置 `NPU_REG_IA_BANKS`（`0x108`）与 `NPU_REG_PS_CONTROL`（`0x120`），通过 `dsa_set_ps_force_raw()` 与 `dsa_schedule_memory_plan()` 联合搜索最优分区与复用因子 |
| `gempact_tiling.h` | 分块计算层 | 主机侧与片上共用的 ABI 2 分块几何与工作组计算函数（`gempact_plan_tiling`、`gempact_plan_device_visit`） |
| `dsa_conv.h`、`dsa_vector.h`、`dsa_softmax.h`、`dsa_prepared.h` | 算子描述符层 | 封装硬件二维卷积、VCE 深度卷积/池化/逐元素加法/Softmax 以及预准备描述符 `dsa_prepared_*_t` |
| `dsa_cmd_stream.h` | Plan C 命令流层 | 定义 64 位命令字编码 `dsa_cmd_encode()`、命令流构建器 `dsa_cmd_builder_t`、重定位修补 `dsa_cmd_patch_data()`、跨层动态重分区发射 `dsa_cmd_builder_emit_sram_scratch_banks()` 与提交执行 `dsa_cmd_stream_execute()` |
| `tflm/npu_cmd_stream_op.h`、`tflm/npu_cmd_stream_op.cc` | TFLM 运行时层 | 实现单算子 `NPU_CMD_STREAM` 的 `Init`/`Prepare`/`Eval` 回调、`PrepareV2()` 零片上编译重定位加载，以及 `TryInitFastInvoke()`/`FastInvoke()` 快速调用接口 |
| `registers_v2.md` | 硬件契约文档 | 与 `rtl/axi_top/npu_axil_reg_if.sv` 对齐的完整寄存器偏移、位域、错误响应与命令字定义 |

## MMIO 寄存器与中断驱动接口

`dsa_accel.h` 与 `dsa_accel.c` 通过易失性 32 位指针直接访问 `DSA_MMIO_BASE = 0x1000_0000u` 窗口内的 NPU 寄存器：

- **同步矩阵乘法**：调用 `dsa_matmul_config_init(&config)` 初始化默认参数后，将 `dataflow_mode` 设为 `DSA_DATAFLOW_AUTO` 且将 `ia_reuse_num`、`w_reuse_num` 置 0，随后调用 `dsa_matmul_plan()` 或 `dsa_matmul_execute()`。驱动会读取硬件能力寄存器，在合法的权重驻留（WS）与输入驻留（IS）候选中计算最优分组与复用因子，并写入 ABI 2 要求的四个工作组寄存器后轮询 `NPU_REG_STATUS.DONE`。
- **PicoRV32 中断号 3 异步完成**：调用 `dsa_irq_enable()` 通过 PicoRV32 自定义指令 `maskirq`（机器码 `0x0605650b`）解除中断号 3 屏蔽，调用 `dsa_matmul_start_irq()` 置位 `NPU_CTRL_IRQ_ENABLE` 后立即返回；中断服务程序调用 `dsa_irq_handler()` 读取 `NPU_REG_STATUS` 并写 1 清除 `DONE`，主循环通过 `dsa_irq_take_result()` 回收完成状态。
- **AXI 数据拍间隔配置**：`dsa_matrix_query()` 读取物理 AXI 位宽（64 位每拍 8 字节，单次突发上限 2,048 字节；32 位每拍 4 字节，单次突发上限 1,024 字节）。同步片上 RAM 能够每周期返回一拍数据时，编译驱动需传入 `-DDSA_SCHEDULE_READ_BEAT_CYCLES=1`。

## 共享 SRAM 动态分区与本地 SRAM 地址映射

NPU 内部集成 64 KiB 统一物理 SRAM 池（默认 8 个 8 KiB 物理存储体），通过寄存器与路由器实现三路动态划分：

1. **顶部片上共享暂存区（`SCRATCH_BANKS`）**：由 `NPU_REG_SHARED_SCRATCH_BANKS`（`0x118`）配置顶部 0 至 6 个物理存储体（复位默认 6 个存储体，计 48 KiB）。`rtl/axi_top/npu_local_sram_router.sv` 将 NPU AXI4 主端口发往 `[0xF000_0000, 0xF000_0000 + SCRATCH_BYTES)` 的读写请求直接桥接至 128 位片上共享暂存区端口，且不额外消耗独立存储阵列；发往外部共享 DRAM（`0x0000_0000–0x00FF_FFFF`）的事务则零气泡透传至外部总线。
2. **底部输入激活缓存（`IA_BANKS`）**：由 `NPU_REG_IA_BANKS`（`0x108`）配置，有效字节容量实时反映于 `NPU_REG_IA_CACHE_BYTES`（`0x138`）。
3. **中间部分和数据池（`PS_BANKS`）**：自动占用剩余非片上共享暂存区存储体（硬件至少保留 1 个存储体），有效字节容量实时反映于 `NPU_REG_PS_POOL_BYTES`（`0x134`）。软件在准备模型前可调用 `dsa_set_ps_force_raw()` 指定 RAW32 部分和策略，并通过 `dsa_schedule_memory_plan()` 在 `NPU_REG_IA_BANK_MASK` 允许的合法分区内求解最优数据流与分块方案。

## Plan C 64 位命令流接口与编码示例

`drivers/dsa_cmd_stream.h` 面向硬件命令流提取器（`rtl/axi_top/npu_cmd_fetcher.sv`）提供 64 位定长命令字构造、原地地址修补与整流提交接口。每条命令字的 `[63:62]` 为操作码（`0=WRITE_REG`、`1=WAIT_IDLE`、`2=END`、`3=BURST_NEXT`），`[43:32]` 为 12 位寄存器字节偏移，`[31:0]` 为 32 位写入数据或突发条数。

以下示例演示如何使用命令构建器完成跨层存储重分区、输出指向片上本地 SRAM（`0xF000_0000`）并提交执行：

```c
#include "dsa_cmd_stream.h"

static uint64_t g_cmd_buf[128] __attribute__((aligned(8)));

uint32_t run_single_conv_stream(const dsa_prepared_conv_s8_t *prep) {
    dsa_cmd_builder_t b;
    dsa_cmd_builder_init(&b, g_cmd_buf, 128);

    // 1. 首层前将顶部 4 个存储体划拨给 0xF000_0000 片上共享暂存区，IA 分配 1 个存储体
    dsa_cmd_builder_emit_sram_scratch_banks(&b, 4u, 1u, 0u);

    // 2. 自动以 BURST_NEXT 包裹并写入该层全部寄存器（含 DST_BASE = 0xF000_0000）
    dsa_cmd_builder_emit_prepared(&b, &prep->prepared, /*is_conv=*/1u, prep);

    // 3. 追加结束指令并提交至硬件命令流引擎
    dsa_cmd_builder_finish(&b);
    return dsa_cmd_stream_execute(b.cmds, b.count);
}
```

`dsa_cmd_stream_execute(cmds, count)` 在提交时依次执行六步操作：校验基址 8 字节对齐与条数范围（`1..65535`）、检查 `NPU_REG_CMD_STATUS.BUSY` 空闲、写入 `NPU_REG_CMD_BASE_ADDR`（`0x150`）并写 1 清除历史完成标志、插入 RISC-V 内存屏障 `fence iorw, iorw`、写入 `NPU_REG_CMD_CTRL = NPU_CMD_CTRL_START | (count << 16)` 启动硬件突发取指，最后轮询 `NPU_REG_CMD_STATUS.DONE`（超时阈值 `DSA_CMD_STREAM_TIMEOUT = 4,000,000` 次迭代）并返回错误码。

## TFLM 单算子运行时与 Fast-Invoke 快速调用接口

`drivers/tflm/npu_cmd_stream_op.h` 与 `drivers/tflm/npu_cmd_stream_op.cc` 将整张神经网络封装为单个标准 TFLM 自定义算子 `NPU_CMD_STREAM`：

- **准备阶段（`PrepareV2`）**：验证 32 字节 `NpuCmdStreamPlanHeaderV2` 与 `NpuCmdStreamBlobHeaderV2` 后，一次性将只读常量块尾部的 64 位命令流拷贝至 8 字节对齐的持久化缓冲区，静态修补 `kRelocWeightsBlob`（`2`）与 `kRelocScratchArena`（`3`），并将 `kRelocGraphIn`（`0`）与 `kRelocGraphOut`（`1`）修补点登记到 `OpData` 的 `in_patches`/`out_patches` 数组（上限各 8 项），同时缓存 `eval_input`、`eval_output` 指针与全局最近准备句柄 `g_last_prepared_op_data`。
- **快速调用初始化（`TryInitFastInvoke`）**：在 `interpreter.AllocateTensors()` 完成后调用，校验 FlatBuffer 模型仅包含 1 个子图且仅含 1 个 `NPU_CMD_STREAM` 算子，预执行一次 `PatchAddressesIfChanged()` 锁定初始输入输出地址并绑定 `FastInvokeHandle`。若模型不满足单算子条件则返回 `false`，应用层自动回退至 `interpreter.Invoke()`。
- **快速触发路径（`FastInvoke`）**：在多样本循环推理（如 `veri/soc_csrc/tflm_mnist_cnn_cmd_stream_soc_main.cc`）中，每次新样本均覆写至同一固定输入张量地址。`FastInvoke()` 直接绕过 `MicroInterpreter::Invoke()` 的图遍历与虚函数调度，进入 `PatchAddressesIfChanged()` 时命中 `in_addr == last_in_addr && out_addr == last_out_addr`（零修补、零拷贝），随即直接调用 `dsa_cmd_stream_execute()`，将 MNIST CNN 单次调用周期降至 **18,741 周期**。

## 返回状态码与编译说明

| 状态码宏 | 十六进制值 | 含义说明 |
|---|---:|---|
| `DSA_SUCCESS` | `0x0000_0000` | 任务或命令流执行成功 |
| `DSA_ERR_NULL_PTR` | `0x0000_0002` | 必需输入、输出或配置指针为空 |
| `DSA_ERR_INVALID_DIM` | `0x0000_0003` | 矩阵维度、对齐条件、命令条数或存储容量非法 |
| `DSA_ERR_TIMEOUT` | `0x8000_0001` | 轮询 `NPU_REG_STATUS.DONE` 或 `NPU_REG_CMD_STATUS.DONE` 超时 |
| `DSA_ERR_IRQ_BUSY` / `DSA_ERR_UNSUPPORTED` | `0x8000_0002` | 中断任务正在进行中，或硬件不支持所请求的算子与模式 |
| `DSA_ERR_IRQ_UNSUPPORTED` / `DSA_ERR_BUSY` | `0x8000_0003` | 当前平台不支持中断模式，或命令流引擎正处于忙状态 |

在 RV32IM 裸机环境下编译底层驱动对象的参考命令如下：

```bash
riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 \
  -DDSA_SCHEDULE_READ_BEAT_CYCLES=1 -O2 -c dsa_accel.c -o dsa_accel.o
```

使用驱动时需确保传入配置结构体的地址均为 RV32 物理字节地址（通过 `(uint32_t)(uintptr_t)ptr` 转换），逐通道量化模式下乘数与移位数组长度等于输出通道数 `M`，且所有跨度字段均以字节为单位配置。关于离线编译流程与自定义算子参数计算的深入说明，请参阅 [软件驱动与 NPUC v2 离线编译体系](../docs/software.md)、[离线编译器设计](../docs/sw_compiler_design.md) 与 [自定义算子编译与参数计算](../docs/sw_custom_op_and_param_calc.md)。
