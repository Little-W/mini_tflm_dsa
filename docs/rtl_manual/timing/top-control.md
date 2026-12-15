# 顶层寄存器接口的控制时序

本页展示 `npu_axil_reg_if` 的三种控制交互。仿真实例使用模块默认参数，时钟周期为 10 ns，复位输入 `rst_n` 先保持低电平，再在时钟下降沿释放。测试程序直接驱动 `npu_sa_ready`、`npu_done_valid` 和 `npu_err_code`，模拟计算模块与寄存器接口之间的交互。

图中从 1 开始的数字标记 `clk` 上升沿，与仿真记录的 `edge` 字段一致；0 表示第一个上升沿之前的输入准备阶段。记录中的 `before` 行给出该上升沿之前的输入和组合信号；`after` 行给出该上升沿之后的寄存器结果。为了突出边沿处的数据传输，图中的输入变化放在两个上升沿之间，其精确时间以测试程序为准；寄存器输出变化画在产生该变化的上升沿之后。

`s_axil_awvalid` 和 `s_axil_awready` 表示写地址有效和可接收，`s_axil_wvalid` 和 `s_axil_wready` 表示写数据有效和可接收。`s_axil_bvalid` 和 `s_axil_bready` 表示写响应有效和可接收；相应的有效信号与就绪信号在上升沿同时为 1 时完成传输。`awvalid_q` 和 `wvalid_q` 是模块内部保存地址和数据的有效标志，`write_commit` 表示已保存的地址和数据将在当前上升沿执行写入。

`calc_start` 是启动请求，`npu_sa_ready` 表示计算模块可以接收任务，`npu_busy` 表示接口记录有任务正在执行。`npu_done_valid` 和 `npu_done_ready` 表示完成状态有效和可接收。`done_sticky` 是模块内部保存的完成状态，`irq` 为中断输出。

## 1. 写地址与写数据分别到达，接收方延迟读取写响应

初始条件：寄存器复位，`npu_sa_ready=1`。向 `LHS_BASE` 的字节地址 `0x0010` 写入 `0x12345678`，字节使能 `s_axil_wstrb=0xf`。调用方先提供写地址，两个上升沿之后提供写数据；写响应产生后，调用方等待至上升沿 6 才将 `s_axil_bready` 置为 1。

| 上升沿 | 上升沿之前 | 上升沿之后 |
| ---: | --- | --- |
| 1 | `s_axil_awvalid=1`，`s_axil_awready=1`。 | 保存地址，`awvalid_q=1`。 |
| 2 | 尚无写数据，`awvalid_q=1`。 | 已保存地址继续有效。 |
| 3 | `s_axil_wvalid=1`，`s_axil_wready=1`。 | 保存数据，`wvalid_q=1`，组合信号 `write_commit` 变为 1。 |
| 4 | 地址和数据均已保存，`write_commit=1`。 | 更新 `lhs_base`，`s_axil_bvalid=1`，`s_axil_bresp=0`。 |
| 5 | `s_axil_bvalid=1`，`s_axil_bready=0`。 | 写响应保持有效，地址和数据接口均不接收新传输。 |
| 6 | `s_axil_bvalid=1`，`s_axil_bready=1`。 | 写响应被接收，两个写入接口重新允许接收。 |

![写地址与写数据分别到达](../figures/timing/top-split-write.png)

[时序源文件](../figures/timing/top-split-write.json5) · [SVG 图片](../figures/timing/top-split-write.svg) · [离线查看和编辑](../figures/timing/top-split-write.html)

## 2. 启动任务、执行及接收完成状态

初始条件：寄存器复位，`npu_sa_ready=1`。调用方将 `0x11` 写入 `CTRL` 的字节地址 `0x0000`，同时请求启动和使能中断。测试程序在任务执行期间将 `npu_sa_ready` 置为 0，并在上升沿 5 之前提供完成状态 `npu_done_valid=1`、`npu_err_code=2`。

| 上升沿 | 上升沿之前 | 上升沿之后 |
| ---: | --- | --- |
| 1 | 写地址与写数据均有效，且两个接口均可接收。 | 地址和数据被保存，`write_commit=1`。 |
| 2 | `write_commit=1`，接口空闲且 `npu_sa_ready=1`。 | `calc_start=1`、`npu_busy=1`，同时生成写响应。 |
| 3 | `calc_start=1`，调用方接收写响应。 | `calc_start` 清零，`npu_busy` 保持为 1。 |
| 4 | 任务仍在执行，`npu_sa_ready=0`。 | `npu_busy` 继续保持为 1。 |
| 5 | `npu_done_valid=1`，`npu_done_ready=1`，错误码为 2。 | 清除 `npu_busy`，保存完成状态和错误码；中断使能为 1，因此 `irq=1`。 |
| 6 | 完成输入已撤销。 | 完成状态和中断继续保持，等待软件清除完成状态。 |

![启动任务并接收完成状态](../figures/timing/top-start-complete.png)

[时序源文件](../figures/timing/top-start-complete.json5) · [SVG 图片](../figures/timing/top-start-complete.svg) · [离线查看和编辑](../figures/timing/top-start-complete.html)

## 3. 接收完成状态与清除完成状态同时发生

初始条件：通过向 `CTRL` 写入 `0x11` 启动任务并使能中断，已接收启动写响应，`npu_busy=1`。随后向 `STATUS` 的字节地址 `0x0004` 写入 `0x04`，请求清除 `done_sticky`。测试程序在该写入执行的上升沿同时提供 `npu_done_valid=1`、`npu_err_code=1`。

| 上升沿 | 上升沿之前 | 上升沿之后 |
| ---: | --- | --- |
| 1 | 启动写地址和数据均有效且可接收。 | 接收并保存启动写入。 |
| 2 | 保存的启动写入执行。 | `calc_start=1`，`npu_busy=1`，中断使能为 1。 |
| 3 | 调用方接收启动写响应。 | 启动请求清零，任务仍在执行。 |
| 4 | `STATUS` 写地址和数据均有效且可接收。 | 保存清除请求，`write_commit=1`。 |
| 5 | 执行 `STATUS` 清除写入，且 `npu_done_valid=1`、`npu_done_ready=1`。 | 清除 `npu_busy`，`done_sticky=1`、`irq=1`，保存错误码 1；写响应为 `OKAY`。 |
| 6 | 完成输入已撤销，调用方接收写响应。 | 完成状态和中断继续保持。 |

完成状态的置位优先于同一上升沿的 `STATUS` 清除请求。`STATUS` 写入在任务执行期间允许，其他配置寄存器的写入在任务执行期间返回 `SLVERR`。

![完成状态与状态清除同时发生](../figures/timing/top-complete-clear.png)

[时序源文件](../figures/timing/top-complete-clear.json5) · [SVG 图片](../figures/timing/top-complete-clear.svg) · [离线查看和编辑](../figures/timing/top-complete-clear.html)

## 仿真入口与记录

- RTL：[npu_axil_reg_if.sv](../../../rtl/axi_top/npu_axil_reg_if.sv) 和 [conv_im2col_pkg.sv](../../../rtl/npu/conv/im2col/conv_im2col_pkg.sv)。
- 测试程序：[tb_top_control.sv](../../../verif/environment/cases/timing_examples/top_control/tb_top_control.sv)；运行入口：[run.py](../../../verif/environment/cases/timing_examples/top_control/run.py)。
- 运行命令：`python3 verif/environment/cases/timing_examples/top_control/run.py`。
- 逐周期记录：[trace.csv](../../../build/timing_examples/top_control/trace.csv)；编译输出：[compile.log](../../../build/timing_examples/top_control/compile.log)；仿真输出：[simulation.log](../../../build/timing_examples/top_control/simulation.log)。

运行入口使用 Verilator `--timing --assert -O0` 编译实际寄存器接口，保留编译输出，并根据上升沿之前的记录生成可编辑 WaveJSON。每组图均使用 WaveDrom 3.6.2 严格检查并导出 PNG、SVG 和自包含 HTML。
