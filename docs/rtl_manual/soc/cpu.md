# CPU 与本地总线

## `picorv32`

![CPU 结构](../figures/soc/cpu_connections.png)

[可编辑的 CPU 结构图](../figures/soc/cpu_connections.drawio)

模块定义在 `cpu/picorv32_npu.v`。接口包括 `clk`、同步低有效 `resetn`、异常输出 `trap`、本地存储接口 `mem_valid/mem_ready/mem_instr/mem_addr/mem_wdata/mem_wstrb/mem_rdata`、提前访问接口 `mem_la_*`、协处理器接口 `pcpi_*`、`irq/eoi` 和 `trace_*`。启用 `RISCV_FORMAL` 时另提供 RVFI 信号。本地访问在 `mem_valid && mem_ready` 时完成；`mem_instr` 标识取指，`mem_wstrb` 为零表示读。协处理器请求由 `pcpi_valid` 保持，`pcpi_ready` 表示完成，`pcpi_wr` 指示写回；`pcpi_wait` 可抑制非法指令超时计数。

核心实例化 `picorv32_frontend`、`pico_operand_comparison` 和 `pico_sequential_address`，并按参数选择乘法器和除法器。默认 SoC 启用迭代乘法、除法和 CPU 中断，禁用压缩指令和指令缓存；外部 PCPI 输入为零，外部 PCPI 输出未连接。NPU 完成中断接入 `irq[3]`，中断入口地址为 `CPU_RAM_BASE + 0x10`，复位后由软件解除该位的屏蔽。寄存器通常使用核心内部数组，定义 `PICORV32_REGS` 宏时使用外部寄存器模块。综合条件下还使用目录外的 `parallel_prefix_add`。

核心与前端分别通过 `request_t` 和 `response_t` 传递控制及状态。比较单元接收 `reg_op1` 和 `reg_op2`；顺序地址单元接收 `selected_fetch_pc` 和前端的压缩指令标志，输出 `sequential_address_sum`。乘法器和除法器接收 `pcpi_valid`、`pcpi_insn`、`pcpi_rs1`、`pcpi_rs2`，各自的响应进入 PCPI 响应选择。

### NPU 完成中断

NPU 完成时，`done_sticky` 与 `irq_enable` 同时为 1 将产生 `npu_irq`。该电平接入 PicoRV32 的 `irq[3]`，并保持到软件向 NPU `STATUS` 位 2 写入 1 清除完成状态。CPU 的位 3 使用电平采样，中断入口为 `CPU_RAM_BASE + 0x10`；软件读取完成状态和写回数据后清除完成状态，再使用 PicoRV32 的 `retirq` 返回。

编译 [dsa_accel.c](../../../drivers/dsa_accel.c) 时定义 `DSA_PICORV32_IRQ`，可使用 `dsa_matmul_start_irq` 异步提交矩阵任务，并通过回调或 `dsa_irq_take_result` 获取完成状态和写回数据。每次完成后 CPU 的 IRQ 3 被屏蔽；提交下一任务前取走结果。直接操作寄存器时，需配置中断入口、解除 CPU 的 IRQ 3 屏蔽，并在 NPU `CTRL` 中设置 `IRQ_ENABLE`。现有同步驱动和其他同步调用需与异步任务串行使用；异步任务执行和结果读取期间由调用方独占 NPU。

提供的 [start.S](../../../veri/soc_csrc/start.S) 在偏移 `0x10` 设置入口并保存寄存器，配套的 [link.ld](../../../veri/soc_csrc/link.ld) 默认将程序链接到地址 0。若修改 `CPU_RAM_BASE`，固件也应通过链接参数 `__ram_origin` 使用相同的基址；使用 lld 时，将 `--defsym=__ram_origin=基址` 放在 `-T link.ld` 之前。

## 前端及组合辅助模块

| 模块或包 | 输入、输出和时序 |
|---|---|
| `picorv32_frontend_pkg` | 定义前端 `request_t` 和 `response_t` 类型，分别组织控制请求和访存、译码、调试响应；包本身没有时序。 |
| `picorv32_frontend` | 接收时钟、同步低有效复位、`request_t`、`i_mem_ready/i_mem_rdata`，输出 `response_t`。管理本地访存、预取、压缩指令拼接及译码；请求由有效与就绪握手完成，也可复用已缓存的压缩指令高半字。`mem_la_*` 为组合提前访问信号。 |
| `pico_operand_comparison` | 对两个 32 位输入组合产生有符号和无符号小于结果，无时钟和握手。 |
| `pico_sequential_address` | 根据地址和压缩指令标志组合产生地址加 2 或加 4 的结果。 |

## `pico_native_to_axi`

此模块将 CPU 本地接口转换为无 ID 的 AXI 主接口，同一时间处理一个本地事务。读写由 `mem_wstrb` 区分；写地址和写数据分别保持到各自握手，写响应握手完成写事务；读响应握手完成读事务。`REGISTER_RESPONSE=1` 且未启用缓存时，完成信息经寄存后产生 `mem_ready`，这是 `soc_top` 的配置。启用指令缓存时，缓存命中通过响应返回，缺失以整行递增突发读取并在 `RLAST` 后返回请求字，写入使对应索引失效。响应码不用于向本地接口报告错误。

下图示例采用 `REGISTER_RESPONSE=1`、`ENABLE_ICACHE=0`，展示一次读地址和读响应分别等待下游的情况。响应握手后，数据和完成标志寄存，CPU 在下一上升沿接收；等待时间由下游接口决定。

两幅局部视图取自同一完整时序图，分别展示上升沿 0 至 5 和 5 至 10。

![CPU 本地接口至 AXI 读取时序，上升沿 0 至 5](../figures/soc/timing/cpu-bridge-early.png)

![CPU 本地接口至 AXI 读取时序，上升沿 5 至 10](../figures/soc/timing/cpu-bridge-late.png)

[完整时序图](../figures/soc/timing/cpu-bridge.png) · [WaveJSON 源文件](../figures/soc/timing/cpu-bridge.json5) · [SVG](../figures/soc/timing/cpu-bridge.svg) · [离线交互页面](../figures/soc/timing/cpu-bridge.html)

## PCPI 运算模块

三个 PCPI 单元均接收 `clk/resetn`、`pcpi_valid/insn/rs1/rs2`，输出 `pcpi_wait/ready/wr/rd`。请求与完成含义同 CPU 的 PCPI 接口。

| 模块 | 功能与时序 |
|---|---|
| `picorv32_pcpi_mul` | 执行 `MUL/MULH/MULHSU/MULHU`，请求译码后逐拍迭代，默认每拍执行一步；结束时 `ready` 和 `wr` 同时脉冲。 |
| `picorv32_pcpi_fast_mul` | 执行相同乘法指令，`wait` 恒为零；`active` 移位产生完成，额外流水寄存器参数改变延迟。 |
| `picorv32_pcpi_div` | 执行 `DIV/DIVU/REM/REMU`，启动后进行 32 次移位减法，完成时 `ready` 和 `wr` 脉冲。包含目录外 `unsigned_compare` 和 `pico_result_negation`。 |
| `pico_result_negation` | 32 位组合二进制补码变换，没有时钟或握手。 |

## 可选兼容封装

`picorv32_axi` 包含 CPU 和 `picorv32_axi_adapter`，提供 AXI4-Lite 及 PCPI、中断、跟踪接口；适配器分别记录地址和数据握手，`mem_ready` 由读或写响应有效信号产生。`picorv32_wb` 包含 CPU 和 Wishbone 主接口，锁存请求后保持 `CYC/STB` 至 `ACK`，再寄存读结果与完成信号。`picorv32_regs` 提供同步写、双组合读寄存器文件，无复位。这些可选结构未由当前 `soc_top` 实例化。

## CPU 模块端口表

以下方向均相对于所列模块；位宽以位为单位。多个模块共用的表适用于表前逐一列出的模块。结构体端口的位宽由对应的打包类型定义，分别为 `$bits(picorv32_frontend_pkg::request_t)` 和 `$bits(picorv32_frontend_pkg::response_t)`。

### `picorv32` 本地存储接口

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `resetn` | 输入 | 1 | 同步低有效复位。 |
| `trap` | 输出 | 1 | 异常停止指示。 |
| `mem_valid` | 输出 | 1 | 存储请求有效。 |
| `mem_instr` | 输出 | 1 | 当前请求为取指。 |
| `mem_ready` | 输入 | 1 | 当前存储请求完成。 |
| `mem_addr` | 输出 | 32 | 存储访问字节地址。 |
| `mem_wdata` | 输出 | 32 | 写入数据。 |
| `mem_wstrb` | 输出 | 4 | 写入字节使能，全零表示读取。 |
| `mem_rdata` | 输入 | 32 | 返回的读取数据。 |
| `mem_la_read` | 输出 | 1 | 提前指示读取请求。 |
| `mem_la_write` | 输出 | 1 | 提前指示写入请求。 |
| `mem_la_addr` | 输出 | 32 | 提前访问的字节地址。 |
| `mem_la_wdata` | 输出 | 32 | 提前访问的写入数据。 |
| `mem_la_wstrb` | 输出 | 4 | 提前访问的写入字节使能。 |

### `picorv32`、`picorv32_axi`、`picorv32_wb` 的 PCPI、中断和跟踪端口

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `pcpi_valid` | 输出 | 1 | 协处理器指令请求有效。 |
| `pcpi_insn` | 输出 | 32 | 协处理器指令编码。 |
| `pcpi_rs1` | 输出 | 32 | 第一源操作数。 |
| `pcpi_rs2` | 输出 | 32 | 第二源操作数。 |
| `pcpi_wr` | 输入 | 1 | 协处理器结果写回使能。 |
| `pcpi_rd` | 输入 | 32 | 协处理器结果。 |
| `pcpi_wait` | 输入 | 1 | 协处理器正在处理请求。 |
| `pcpi_ready` | 输入 | 1 | 协处理器指令完成。 |
| `irq` | 输入 | 32 | 中断请求向量。 |
| `eoi` | 输出 | 32 | 已响应的中断请求位。 |
| `trace_valid` | 输出 | 1 | 指令执行记录有效。 |
| `trace_data` | 输出 | 36 | 指令执行记录的类型和数据。 |

### `picorv32`、`picorv32_axi`、`picorv32_wb` 的 RVFI 端口

下表端口仅在定义 `RISCV_FORMAL` 时存在，方向均为输出。

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `rvfi_valid` | 输出 | 1 | 提交记录有效。 |
| `rvfi_order` | 输出 | 64 | 已提交指令的顺序编号。 |
| `rvfi_insn` | 输出 | 32 | 已提交指令编码。 |
| `rvfi_trap` | 输出 | 1 | 当前指令触发异常。 |
| `rvfi_halt` | 输出 | 1 | 当前指令使处理器停止执行。 |
| `rvfi_intr` | 输出 | 1 | 当前指令进入中断或异常处理。 |
| `rvfi_rs1_addr` | 输出 | 5 | 第一源寄存器编号。 |
| `rvfi_rs2_addr` | 输出 | 5 | 第二源寄存器编号。 |
| `rvfi_rd_addr` | 输出 | 5 | 目标寄存器编号。 |
| `rvfi_rs1_rdata` | 输出 | 32 | 第一源寄存器读取值。 |
| `rvfi_rs2_rdata` | 输出 | 32 | 第二源寄存器读取值。 |
| `rvfi_rd_wdata` | 输出 | 32 | 目标寄存器写入值。 |
| `rvfi_pc_rdata` | 输出 | 32 | 执行指令前的程序计数器。 |
| `rvfi_pc_wdata` | 输出 | 32 | 执行指令后的程序计数器。 |
| `rvfi_mem_addr` | 输出 | 32 | 指令访问的存储字节地址。 |
| `rvfi_mem_rmask` | 输出 | 4 | 存储读取字节掩码。 |
| `rvfi_mem_wmask` | 输出 | 4 | 存储写入字节掩码。 |
| `rvfi_mem_rdata` | 输出 | 32 | 存储读取值。 |
| `rvfi_mem_wdata` | 输出 | 32 | 存储写入值。 |

以下额外 RVFI 端口仅属于 `picorv32`，同样仅在定义 `RISCV_FORMAL` 时存在。

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `rvfi_mode` | 输出 | 2 | 指令特权模式。 |
| `rvfi_ixl` | 输出 | 2 | 整数寄存器宽度编码。 |
| `rvfi_csr_mcycle_rmask` | 输出 | 64 | 周期计数器读取掩码。 |
| `rvfi_csr_mcycle_wmask` | 输出 | 64 | 周期计数器写入掩码。 |
| `rvfi_csr_mcycle_rdata` | 输出 | 64 | 周期计数器读取值。 |
| `rvfi_csr_mcycle_wdata` | 输出 | 64 | 周期计数器写入值。 |
| `rvfi_csr_minstret_rmask` | 输出 | 64 | 已提交指令计数器读取掩码。 |
| `rvfi_csr_minstret_wmask` | 输出 | 64 | 已提交指令计数器写入掩码。 |
| `rvfi_csr_minstret_rdata` | 输出 | 64 | 已提交指令计数器读取值。 |
| `rvfi_csr_minstret_wdata` | 输出 | 64 | 已提交指令计数器写入值。 |

### `picorv32_frontend` 与组合辅助模块

| 模块 | 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|---|
| `picorv32_frontend` | `clk` | 输入 | 1 | 工作时钟。 |
| `picorv32_frontend` | `rst_n` | 输入 | 1 | 同步低有效复位。 |
| `picorv32_frontend` | `i_request` | 输入 | `$bits(request_t)` | 控制器的访存与译码请求。 |
| `picorv32_frontend` | `i_mem_ready` | 输入 | 1 | 当前外部存储请求完成。 |
| `picorv32_frontend` | `i_mem_rdata` | 输入 | 32 | 外部存储读取数据。 |
| `picorv32_frontend` | `o_response` | 输出 | `$bits(response_t)` | 存储接口、译码结果和执行记录。 |
| `pico_operand_comparison` | `i_a` | 输入 | 32 | 第一操作数。 |
| `pico_operand_comparison` | `i_b` | 输入 | 32 | 第二操作数。 |
| `pico_operand_comparison` | `o_unsigned_less` | 输出 | 1 | 第一操作数按无符号数比较小于第二操作数。 |
| `pico_operand_comparison` | `o_signed_less` | 输出 | 1 | 第一操作数按有符号数比较小于第二操作数。 |
| `pico_sequential_address` | `i_address` | 输入 | 32 | 当前指令地址。 |
| `pico_sequential_address` | `i_compressed` | 输入 | 1 | 当前指令采用 16 位压缩编码。 |
| `pico_sequential_address` | `o_address` | 输出 | 32 | 根据指令长度推进后的顺序地址。 |
| `pico_result_negation` | `i_value` | 输入 | 32 | 待取二进制补码的值。 |
| `pico_result_negation` | `o_value` | 输出 | 32 | 输入值的二进制补码。 |

### `pico_native_to_axi`

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `mem_valid` | 输入 | 1 | 本地请求有效。 |
| `mem_instr` | 输入 | 1 | 本地请求为取指。 |
| `mem_addr` | 输入 | `ADDR_WIDTH` | 本地访问字节地址。 |
| `mem_wdata` | 输入 | `DATA_WIDTH` | 本地写入数据。 |
| `mem_wstrb` | 输入 | `DATA_WIDTH/8` | 本地写入字节使能，全零表示读取。 |
| `mem_ready` | 输出 | 1 | 本地请求完成。 |
| `mem_rdata` | 输出 | `DATA_WIDTH` | 本地读取数据。 |
| `m_axi_arvalid` | 输出 | 1 | 读地址有效。 |
| `m_axi_awvalid` | 输出 | 1 | 写地址有效。 |
| `m_axi_arready` | 输入 | 1 | 可接收读地址。 |
| `m_axi_awready` | 输入 | 1 | 可接收写地址。 |
| `m_axi_araddr` | 输出 | `ADDR_WIDTH` | 读地址。 |
| `m_axi_awaddr` | 输出 | `ADDR_WIDTH` | 写地址。 |
| `m_axi_arcache` | 输出 | 4 | 读事务缓存属性。 |
| `m_axi_awcache` | 输出 | 4 | 写事务缓存属性。 |
| `m_axi_arprot` | 输出 | 3 | 读访问保护属性。 |
| `m_axi_awprot` | 输出 | 3 | 写访问保护属性。 |
| `m_axi_arlock` | 输出 | 2 | 读事务锁定属性。 |
| `m_axi_awlock` | 输出 | 2 | 写事务锁定属性。 |
| `m_axi_arburst` | 输出 | 2 | 读突发地址模式。 |
| `m_axi_awburst` | 输出 | 2 | 写突发地址模式。 |
| `m_axi_arlen` | 输出 | 8 | 读突发拍数减一。 |
| `m_axi_awlen` | 输出 | 8 | 写突发拍数减一。 |
| `m_axi_arsize` | 输出 | 3 | 读取时每拍字节数的以二为底对数。 |
| `m_axi_awsize` | 输出 | 3 | 写入时每拍字节数的以二为底对数。 |
| `m_axi_rvalid` | 输入 | 1 | 读响应有效。 |
| `m_axi_rready` | 输出 | 1 | 可接收读响应。 |
| `m_axi_rdata` | 输入 | `DATA_WIDTH` | 读取数据。 |
| `m_axi_rresp` | 输入 | 2 | 读响应状态。 |
| `m_axi_rlast` | 输入 | 1 | 读突发最后一拍。 |
| `m_axi_wvalid` | 输出 | 1 | 写数据有效。 |
| `m_axi_wready` | 输入 | 1 | 可接收写数据。 |
| `m_axi_wdata` | 输出 | `DATA_WIDTH` | 写入数据。 |
| `m_axi_wstrb` | 输出 | `DATA_WIDTH/8` | 写入字节使能。 |
| `m_axi_wlast` | 输出 | 1 | 写突发最后一拍。 |
| `m_axi_bvalid` | 输入 | 1 | 写响应有效。 |
| `m_axi_bready` | 输出 | 1 | 可接收写响应。 |
| `m_axi_bresp` | 输入 | 2 | 写响应状态。 |

### `picorv32_pcpi_mul`、`picorv32_pcpi_fast_mul`、`picorv32_pcpi_div`

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `resetn` | 输入 | 1 | 低有效复位。 |
| `pcpi_valid` | 输入 | 1 | 协处理器指令请求有效。 |
| `pcpi_insn` | 输入 | 32 | 指令编码。 |
| `pcpi_rs1` | 输入 | 32 | 第一源操作数。 |
| `pcpi_rs2` | 输入 | 32 | 第二源操作数。 |
| `pcpi_wr` | 输出 | 1 | 结果写回使能。 |
| `pcpi_rd` | 输出 | 32 | 运算结果。 |
| `pcpi_wait` | 输出 | 1 | 指示正在处理请求；快速乘法器将此信号恒置零。 |
| `pcpi_ready` | 输出 | 1 | 指令完成。 |

### `picorv32_axi` 与 `picorv32_axi_adapter` 的 AXI4-Lite 端口

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `resetn` | 输入 | 1 | 低有效复位。 |
| `mem_axi_awvalid` | 输出 | 1 | 写地址有效。 |
| `mem_axi_arvalid` | 输出 | 1 | 读地址有效。 |
| `mem_axi_awready` | 输入 | 1 | 可接收写地址。 |
| `mem_axi_arready` | 输入 | 1 | 可接收读地址。 |
| `mem_axi_awaddr` | 输出 | 32 | 写地址。 |
| `mem_axi_araddr` | 输出 | 32 | 读地址。 |
| `mem_axi_awprot` | 输出 | 3 | 写访问保护属性。 |
| `mem_axi_arprot` | 输出 | 3 | 读访问保护属性。 |
| `mem_axi_wvalid` | 输出 | 1 | 写数据有效。 |
| `mem_axi_wready` | 输入 | 1 | 可接收写数据。 |
| `mem_axi_wdata` | 输出 | 32 | 写入数据。 |
| `mem_axi_wstrb` | 输出 | 4 | 写入字节使能。 |
| `mem_axi_bvalid` | 输入 | 1 | 写响应有效。 |
| `mem_axi_bready` | 输出 | 1 | 可接收写响应。 |
| `mem_axi_rvalid` | 输入 | 1 | 读响应有效。 |
| `mem_axi_rready` | 输出 | 1 | 可接收读响应。 |
| `mem_axi_rdata` | 输入 | 32 | 读取数据。 |

### `picorv32_axi` 和 `picorv32_axi_adapter` 的其余端口

| 模块 | 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|---|
| `picorv32_axi` | `trap` | 输出 | 1 | 处理器异常停止指示；PCPI、中断、跟踪和 RVFI 端口见上表。 |
| `picorv32_axi_adapter` | `mem_valid` | 输入 | 1 | 本地请求有效。 |
| `picorv32_axi_adapter` | `mem_instr` | 输入 | 1 | 本地请求为取指。 |
| `picorv32_axi_adapter` | `mem_ready` | 输出 | 1 | 本地存储请求完成。 |
| `picorv32_axi_adapter` | `mem_addr` | 输入 | 32 | 本地访问字节地址。 |
| `picorv32_axi_adapter` | `mem_wdata` | 输入 | 32 | 本地写入数据。 |
| `picorv32_axi_adapter` | `mem_wstrb` | 输入 | 4 | 写入字节使能，全零表示读取。 |
| `picorv32_axi_adapter` | `mem_rdata` | 输出 | 32 | 本地读取数据。 |

### `picorv32_wb` 的 Wishbone 端口

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `trap` | 输出 | 1 | 处理器异常停止指示。 |
| `wb_rst_i` | 输入 | 1 | Wishbone 高有效复位。 |
| `wb_clk_i` | 输入 | 1 | Wishbone 工作时钟。 |
| `wbm_adr_o` | 输出 | 32 | Wishbone 字节地址。 |
| `wbm_dat_o` | 输出 | 32 | Wishbone 写入数据。 |
| `wbm_dat_i` | 输入 | 32 | Wishbone 读取数据。 |
| `wbm_we_o` | 输出 | 1 | 写事务选择。 |
| `wbm_sel_o` | 输出 | 4 | 写入字节使能。 |
| `wbm_stb_o` | 输出 | 1 | 传输请求有效。 |
| `wbm_cyc_o` | 输出 | 1 | 总线事务有效。 |
| `wbm_ack_i` | 输入 | 1 | 从设备完成当前传输。 |
| `mem_instr` | 输出 | 1 | 当前存储请求为取指。 |

### `picorv32_regs`

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `wen` | 输入 | 1 | 寄存器写入使能。 |
| `waddr` | 输入 | 6 | 寄存器写地址。 |
| `raddr1` | 输入 | 6 | 第一寄存器读地址。 |
| `raddr2` | 输入 | 6 | 第二寄存器读地址。 |
| `wdata` | 输入 | 32 | 寄存器写入数据。 |
| `rdata1` | 输出 | 32 | 第一寄存器读取数据。 |
| `rdata2` | 输出 | 32 | 第二寄存器读取数据。 |
