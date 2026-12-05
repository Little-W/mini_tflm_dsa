# SoC 处理器、互连与外设

## 系统组成

`rtl/soc_top.sv` 将处理器、本地存储接口转换器、AXI 互连、NPU、共享 RAM、UART 和程序状态寄存器连接在一起。下图中的双向箭头概括请求与响应两个方向；时序缓冲可由参数启用或旁路，具体路径以参数为准。

![SoC 总体结构](figures/soc/soc_top_connections.png)

[可编辑的 SoC 总体图](figures/soc/soc_top_connections.drawio)

| 顶层信号 | 方向 | 位宽 | 作用 |
|---|---|---:|---|
| `clk` | 输入 | 1 | 系统工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位；各子模块采用各自的复位方式。 |
| `mem_reload_req` | 输入 | 1 | 传入 RAM 接口的重载请求。 |
| `uart_rx` | 输入 | 1 | UART 串行接收信号。 |
| `uart_tx` | 输出 | 1 | UART 串行发送信号。 |
| `npu_busy` | 输出 | 1 | NPU 任务执行状态。 |
| `npu_irq` | 输出 | 1 | NPU 中断请求。 |
| `soc_finish` | 输出 | 1 | 程序完成标志。 |
| `soc_status` | 输出 | 32 | 软件写入的程序状态码。 |
| `cpu_trap` | 输出 | 1 | 处理器异常停止指示。 |

默认地址基址为 RAM `0x0000_0000`、NPU `0x1000_0000`、UART `0x0200_0000`、控制寄存器 `0x2000_0000`。RAM 范围由 `CPU_MEM_DP` 个 32 位字确定；NPU 和控制寄存器按地址高 4 位译码，UART 按高 20 位译码。互连对 RAM 的读写分别仲裁；`npu_busy` 连接互连的 `npu_bus_lock`，该信号有效时暂停接收新的 CPU 读地址，并暂停向所有目的地发出 CPU 读、写地址；已经开始的 CPU 写事务仍可继续传输写数据。`npu_irq` 同时连接 CPU 的 `irq[3]` 和 SoC 顶层输出。中断为持续电平，软件写入 NPU `STATUS[2]` 清除完成状态后撤销；CPU 复位后屏蔽所有中断，软件配置中断入口后再解除屏蔽。

AXI 和 AXI-Lite 各通道在 `valid && ready` 的时钟上升沿传输；请求通道与响应通道独立。图中省略了可配置的 CPU、NPU、RAM 通道缓冲，以及 NPU 和 UART 的 AXI-Lite 缓冲。

## 模块分册

| 分册 | 内容 |
|---|---|
| [CPU 与本地总线](soc/cpu.md) | CPU、前端、本地至 AXI 转换、协处理器及可选兼容封装。 |
| [AXI 互连](soc/interconnect.md) | 地址译码、仲裁和地址辅助模块。 |
| [通道缓冲](soc/bus_buffers.md) | AXI、AXI-Lite 两项缓冲及共享端口说明。 |
| [存储器](soc/memory.md) | AXI RAM、地址进位和 FPGA 共享存储器。 |
| [外设](soc/peripherals.md) | 程序状态寄存器和 UART 接口。 |

分册涵盖 `rtl/soc` 下的模块和包；NPU 本体与目录外的公共模块由其他章节介绍。
