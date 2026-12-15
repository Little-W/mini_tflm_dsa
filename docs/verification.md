# 仿真与 FPGA 验证说明

以下命令在仓库根目录运行。首先执行 `git submodule update --init --recursive`，确保 PicoRV32 源码可用。

## 验证目录与测试用例管理

验证继续使用现有通用验证方法学（UVM）环境、模块级测试台和独立整数参考模型。UVM 环境位于 `veri/env/`，测试类及序列位于 `veri/test/`，接口和文件清单位于 `veri/interface/`、`veri/flist/`；模块级测试按功能归入 `verif/`，公共只读观察器位于 `verif/monitors/support/`。

`verif/cases.json` 登记用例名称、测试入口、参数和超时时间，`verif/case_manager.py` 负责列出和运行已登记用例。每次执行使用独立构建目录，并记录命令、测试入口与清单的摘要、退出状态和日志；具体 RTL 与数据摘要由对应测试入口记录。`inventory` 递归列出测试入口，并标记实验、源码快照与生成目录供单独核查。登记前应核对实际参数、工具依赖、通过条件与输出位置。

管理器按登记入口的退出状态汇总结果；各测试入口负责核对实际比较数量、成功标识和数据。用例清单及被登记的脚本属于项目源码，新增或修改后需要审查其参数、文件访问和结果检查；进程工作目录本身不限制程序访问其他目录。

```bash
make case-list
make case-inventory
make case-run CASE_ID=dma.abort CASE_ARGS='--verilator /path/to/verilator'
python3 verif/case_manager.py describe verif/dma/window/run_four_state.py
python3 verif/case_manager.py run dma.shared --bus-width 64 --seed 1
```

源码目录保存手写测试台、运行脚本、用例定义、独立参考模型和必要的固定输入。编译对象、生成的 RTL 快照、固件、自动生成的向量、可执行文件、波形、日志、覆盖率和测量报告统一保存到 `build/verification/<类别>/<配置与种子>/`。编译和仿真工具从该目录运行，临时编译文件放在对应的 `tmp/` 子目录；输出路径解析后必须位于仓库 `build/` 内。

每个测试用例应明确以下内容：

- 稳定且唯一的名称，以及对应模块或系统功能。
- 被测设计（DUT）参数、时钟、复位、数据格式、种子和仿真器选项。
- 激励、参考模型、预期结果数量及逐项比较方式。
- 请求与响应握手、反压、错误、中止、恢复及完成时刻的检查。
- 超时上限、成功标识及失败条件。

运行记录应包含实际命令、工具版本、源码与输入摘要、进程退出码及测试结果。通过要求进程正常退出、预期比较全部完成且没有错误或超时；UVM 还要求 `UVM_ERROR` 和 `UVM_FATAL` 汇总均为零。测试程序打印成功标识时仍须核对脚本退出状态。数值正确性、周期、资源和布线时序分别记录。

```bash
make verification-path-test
make verification-list
make verification SUITES="paths dma" VERILATOR=/path/to/verilator
python3 verif/dma/abort/run.py dma_abort --verilator /path/to/verilator \
  --out build/verification/dma_abort
```

`verification` 按 `SUITES` 给出的顺序复用原有测试入口，遇到失败立即停止。

| 测试套件 | 执行内容 |
|---|---|
| `paths` | 构建路径、符号链接和清理范围检查 |
| `environment` | 标准环境、嵌套文件清单、运行目录及工具调用检查 |
| `dma` | 带未定义行为检查器（UBSan）的 DMA 中止与事务测试 |
| `dma-four-state` | XSim 四态窗口拼接、偏置完整性和真实共享 DMA，分别运行 32 位与 64 位总线 |
| `conv`、`vector` | 现有卷积与向量回归 |
| `tflm-build` | TFLM 与 NMSIS 小型实际编译及生成目录检查 |
| `uvm-axil`、`uvm-soc` | 现有 AXI-Lite 与 SoC UVM 测试 |

商业仿真器及其许可证必须可用，工具启动失败不计为测试通过。使用 `python3 verif/dma/window/run_four_state.py --list` 查看四态测试的名称、参数、源文件和通过条件。

## 共享 IA/PS、DiP 脉动阵列与初始化配置测试

Verilator 检查使用统一 NPU 路径，并以独立整数模型比较输出。驱动、配置和原生接口测试可在主机执行。

```bash
make capacity-test
make dip-array-test VERILATOR=/path/to/verilator
make ps-stream-verify VERILATOR=/path/to/verilator
make shared-memory-test VERILATOR=/path/to/verilator
```

| 检查范围 | 内容与入口 |
|---|---|
| DiP 脉动阵列 | 完整行输入、对角传递、权重旋转、逐行选择与两组权重的重叠加载，见 [阵列测试](../verif/shared/cases/dip_array/README.md)和[权重测试](../verif/compute/dip_weights/README.md) |
| 计算单元（`compute_core`） | 生产 `compute_core`、多 $K$ 分块的 INT32 中间和、部分和（PS）恢复与最终输出时序，见[计算单元测试](../verif/compute/core/README.md) |
| 无损部分和存储（PS） | 拷贝（COPY）、字面量（literal）、Rice、Sparse128、帧（frame）分配与逐行恢复，见 [PS 测试](../verif/ps/cases/ps_compression/README.md) |
| 共享存储体（Bank） | 输入激活（IA）与部分和（PS）独立端口、同周期访问、字节写掩码、存储体分配、结构及物理映射，见[共享 RAM 映射](shared_ram_mapping.md) |
| 自动调度（AUTO）驱动 | 物理 AXI4 读写拍、请求开销、WS 与 IS 数据流、$R$ 与 $W$ 参数、bank 分配、严格范围与输出容量，见[容量检查](../verif/capacity/cases/capacity/README.md) |
| 预编译（Prepared）接口 | 两套驱动应用接口、NMSIS 适配、arena 指针与软件回退，见 [TFLM 接口](../drivers/tflm/README.md) |
| 重复推理调用（Invoke） | 模型、权重、持久配置、arena 用量和规划计数保持稳定，见[生命周期测试](../verif/tflm/prepared_lifecycle/README.md) |

8 KiB 存储体（Bank）配置另行运行 NPU 的最大复用测试：

```bash
python3 verif/ps/shared_geometry/run.py \
  --bank-count 7 --bus-width 64 --jobs 2 \
  --verilator /path/to/verilator --out build/shared_geometry
```

该测试覆盖 WS 与 IS 数据流、INT8 $R=64$、16 位输入 $R=32$、硬件 im2col、打包（packed）尾部、连续 $K$ 归约与帧（frame）调度。固定与随机 AXI4 等待共 36 个用例，检查 753,232 个 INT32 结果。输出缓冲与寄存器能力报告分别检查，确保行组的输出均有存储空间。

## 逐行权重选择与计算单元测试

阵列测试检查每个有效物理行的选择位和驻留权重，覆盖相邻组在不同物理行同时计算、选择与下一块加载同周期发生、加载空隙、输入空隙、连续选择及复位。权重加载测试使用生产 `kernel_loader_buffer`，逐项检查旋转后的权重和矩阵输出。

计算单元测试直接实例化生产 `compute_core`，可通过 Verilator 的 SystemVerilog 时序模式运行：

```bash
python3 verif/compute/core/run.py --verilator /path/to/verilator \
  --out build/compute_core --jobs 1
```

默认用例为 `SIZE/K = 4/15`、`8/27`、`16/51`，均包含四个 $K$ 分块和尾部零填充。`SIZE = 16` 同时检查 FIFO 存储，以及同一个编解码器可执行文件中的 RAW32 与自适应压缩模式（adaptive）。五个用例共检查 3,392 个中间累加值、2,544 个恢复值和 848 个最终输出值，并检查完成信号与矩阵行的位置。每项结果记录源码、可执行文件和日志的 SHA-256 摘要。

NPU 的权重切换测试同时检查 RAW32 与自适应压缩模式，记录选择权重时阵列中的有效行、相邻 IA 组的重叠、FIFO 占用及 AXI4 等待。直接输出用例覆盖单 $K$ 分块的 WS 任务、INT8 输出、逐张量量化、零偏置地址和额外输出容量；其他用例覆盖 PS 更新、偏置、逐通道量化、IS 数据流、16 位输出与逐帧调度。

```bash
python3 verif/vector/cases/weight_switch/run.py --out build/weight_switch/default \
  --verilator /path/to/verilator --jobs 2
python3 verif/vector/cases/weight_switch/run.py --out build/weight_switch/fpga \
  --bank-bytes 8192 --verilator /path/to/verilator --jobs 2
```

同一组输入分别在两个源码版本运行时，第二次执行可用 `--reference` 指向第一次的 `summary.json`。工具先检查输入、参考输出和物理配置，再计算周期比。完整用法见[权重切换测试](../verif/vector/cases/weight_switch/README.md)。

## C7 检查汇总

下表按测试范围分别列出已完成的检查，源码和报告摘要保存在[当前结构化结果](measurements/row_weight_selection_20261116.json)中。

| 检查范围 | 运行数量 | 数值与状态检查 |
|---|---:|---|
| DiP 脉动阵列与生产权重加载器 | 15 个阵列配置、4 个加载器配置 | 901,011 个输出值、4,198,095 次有效物理行的所选权重检查 |
| 生产计算单元（`compute_core`） | 5 个用例 | 3,392 个中间和、2,544 个恢复值、848 个最终输出 |
| NPU 整机 | 默认 150 个、8 KiB 存储体配置 36 个，共 186 个用例 | 1,725,496 个 INT32 累加值；输出、存储范围及错误完成状态分别检查 |
| C5 与 C7 权重切换比较 | 默认 88 组、FPGA 92 组，共 180 组版本配对 | 两版共 360 次运行；固定与随机 AXI4 等待、RAW32 与自适应压缩模式均覆盖 |
| 完整网络 | 默认 32 次、FPGA 8 次，共 40 次 | 输出、逐层张量、模型与输入、PS 保存及恢复、初始化和推理调用（Invoke）周期 |
| 全连接层（Dense） | 26 次 | 3 种批量 64 配置及 5 个原始算子的两个输入，两种 PS 策略分别运行 |
| PS 编码语料 | 24 份执行轨迹（trace）、446,016 条记录 | 7,136,256 个恢复值；13 种候选合计检查 92,771,328 个恢复值 |
| 容量展开 | 4 个配置 | 默认与 FPGA 分别运行 RAW32 与自适应压缩模式，各配置的两种策略具有相同缓冲数组和状态量 |

权重切换的 NPU 整机测试中，C7 共观测到 2,104 个不同物理行同时使用两组权重的周期。阵列与加载器测试逐项核对有效物理行的输入、选择位及权重。具体任务的组间间隔和总周期见[性能测量](shared_ia_ps_performance.md)。

## RAW32 与自适应压缩模式对比

每个比较使用同一个 RTL 可执行文件、同一个固件可执行文件（ELF）、相同物理 RAM、相同模型和输入；在初始化前设置 RAW32 或自适应压缩模式，并分别执行生产驱动 AUTO。记录配置、源码 SHA-256 摘要、模拟器与 ELF 摘要、硬件周期、处理器推理调用周期和 PS 保存与恢复内容。

C7 测量包括 2 KiB × 7 存储体的 32 次完整网络运行、FPGA 8 KiB × 7 存储体的 8 次完整网络执行轨迹、三种物理配置下的批量 64 全连接层，以及五个原始全连接层的两个输入。结果及复现命令见[性能测量](shared_ia_ps_performance.md)和[当前结构化结果](measurements/row_weight_selection_20261116.json)。性能计数（perf）与执行轨迹（trace）分别汇总，初始化成本与推理调用成本分别报告。每份性能结果使用其记录的实现源码、二进制和固件摘要识别测量版本。

2026-11-16 归档的 [C5 结果](measurements/shared_ia_ps_20261116.json)保留实现提交 `8b4c9d9b9711b52877d2a8959f548979ffd9dfee` 的测量。C7 的 40 次网络运行与对应 C5 运行具有相同的初始化、规划和推理调用周期，模型、输入、固件及 PS 保存内容也逐项相同。默认硬件的四组 NPU 整机检查另包含 150 个用例和 972,264 次 INT32 比较。

分阶段导出包为各提交保存独立检查记录，包括提交记录（commit）、目录树（tree）、执行报告与 SHA-256 摘要。PS 接入、DiP 脉动阵列、容量调度、TFLM arena、物理 RAM、测量工具和逐行权重选择分别提交。提交脚本逐阶段生成相应文件状态，并可在任一阶段结束或从已生成阶段继续。

## 统一 64 KiB 共享存储、Phase 1 性能优化与 NPUC v2 验证

针对统一 64 KiB（8 × 8 KiB）三路动态分区 SRAM、VCE 源与目的地址安全重叠、F1-A 写回算子融合、Plan C 硬件命令流（NPUC v2）以及后续合入的四组面积/控制集瘦身（`area-opt-1`、`area-opt-2`、`area-vec-ctrl-slim`、`conv_im2col_frontend` FDCE 瘦身）和三路 Phase 1 性能优化（`phase1-a-im2col-v2`、`phase1-b-vecpool`、`phase1-c-sys`），系统在 Verilator 与端到端 SoC 仿真环境中完成了分级数值校验与周期实测。

### 模块级与系统级回归结果

| 测试套件与入口 | 覆盖范围 | 验证结果 |
|---|---|---|
| 统一 64 KiB SRAM 与 VCE 地址重叠 Verilator 套件 | 三路动态存储体分区（IA、PS、片上共享暂存区（Scratchpad））、合法源与目的地址重叠读写以及非法边界越界拦截 | 37 项正向用例全部以零最低有效位（0-LSB）误差通过；9 项负向边界用例全部准确拒绝并返回错误状态 `err=2'b01` |
| `verif/zo/run_zo_system_sim.py` | LCV-QZO-Int 端到端系统级 Verilator 仿真，覆盖指令流、内存路由与片上张量交互 | 全部用例通过，无数值偏差或超时 |
| `verify_ops` | 矩阵、卷积、深度可分离卷积、池化、逐元素加法及写回融合等 15 项基础与融合算子的逐元素比对 | 15 项全部通过，最大误差 `max_lsb=0` |

### 提交 `c0be6347` 三模型端到端 Verilator 0-LSB 实测性能

提交 `c0be6347` 合并了 `phase1-a-im2col-v2`（`ac0ffddb`：零气泡 im2col 调度、128 位本地 SRAM 直通读通道与 `C=1/3` 卷积核 `kx` 打包）、`phase1-b-vecpool`（`dffeb204`：折叠 `DW_FINISH`、流水化空间与全局池化、4 通道无 DSP/BRAM 倒数乘法平均池化）与 `phase1-c-sys`（`1cb55f07`：修正 NPUC v2 IS/WS 代价模型、TFLM 快速调用通道与 `npu_cmd_fetcher` 命令预取 FIFO），同时合入了全部四组面积与控制集瘦身补丁。

下表汇总了 `c0be6347` 在统一 64 KiB 共享 SRAM 与 Plan C 硬件命令流配置下的 Verilator 0-LSB 实测推理周期、120 MHz 换算延迟，以及相对早期 NPUC v2 版本和纯软件参考实现的加速比。纯软件参考周期取自 [64 位 AXI 完整模型比较](fair_axi64_models.md) 中同一 PicoRV32 系统的实测平均值，软硬件加速比按纯软件参考周期除以最新推理周期计算。

| 模型 | 纯软件参考周期 | 优化前 NPUC v2 周期 | `c0be6347` 实测周期 | 120 MHz 延迟 | 相对纯软件加速比 | 输出校验与精度 |
|---|---:|---:|---:|---:|---:|---|
| MNIST CNN | 23,032,972.5 | 29,115 | **18,741** | **0.156 ms** | **1,229.02×** | 3/3 样本 0-LSB PASS |
| MobileNetV1 (VWW) | 475,962,258 | 471,120 | **313,354** | **2.611 ms** | **1,518.93×** | `final_hash=0x7e436801`（0-LSB PASS） |
| ResNet-8 (CIFAR-10) | 580,823,340 | 198,346 | **166,166** | **1.385 ms** | **3,495.44×** | `final_hash=0x700b354c`（0-LSB PASS） |

与早期 NPUC v2 实测结果相比，提交 `c0be6347` 在维持 0-LSB 逐元素精确一致的前提下，将 MNIST CNN 推理周期降低了 35.6%（节省 10,374 周期），将 MobileNetV1 (VWW) 推理周期降低了 33.5%（节省 157,766 周期），将 ResNet-8 (CIFAR-10) 推理周期降低了 16.2%（节省 32,180 周期）。其中，MNIST CNN 与 ResNet-8 的加速收益主要来自零气泡 im2col、`C=1/3` 浅通道 `kx` 打包、128 位本地 SRAM 直通通道与命令预取 FIFO；MobileNetV1 的周期缩减则同时受益于 `phase1-b-vecpool` 对深度可分离卷积收尾周期与 4 通道平均池化流水线的优化。

![Phase 1 端到端性能优化机制与三模型 Verilator 0-LSB 周期对照](figures/phase1_perf_cycle_breakdown.png)

## VCS 仿真入口

```bash
make vcs-unit
make vcs-axil
make vcs-soc
make vcs-nmsis-abi
make vcs-tflm
```

`vcs-unit` 运行 DMA、部分和存储、计算单元（`compute_core`）和 NPU 顶层测试；`vcs-axil` 和 `vcs-soc` 运行 UVM 测试；`vcs-nmsis-abi` 运行驱动接口测试。`make vcs-pcr-soc` 运行统一路径 PS 压缩的 SoC 测试。构建产物和运行日志分别位于 `build/verification/vcs/unit/` 和 `build/verification/uvm/`。

可用 `SIZE`、`IA_CACHE_BLOCKS`、`PS_FRAME_COUNT`、`SEED` 等变量设置参数，使用 `make help` 查看入口。

## Python 接口

[Python 模型说明](../veri/python_model/README.md)介绍 Verilator 后端的构建及逐周期比较。`veri/pcr_model/` 提供共享计算阵列与 PS 压缩的兼容构建入口，构建命令见 [TFLM 说明](../drivers/tflm/README.md)。

## FPGA 综合与验证入口

Vivado 工程入口、器件和时钟参数见 [Vivado 工程说明](../fpga/vivado/tflm_ai_dsa_soc/README.md)。综合与拥塞感知实现批处理入口如下：

```bash
vivado -mode batch -source fpga/vivado/tflm_ai_dsa_soc/scripts/run_batch_synth.tcl
vivado -mode batch -source fpga/vivado/tflm_ai_dsa_soc/scripts/run_batch_impl.tcl
```

FPGA 默认配置为 `config/npu_fpga.mk`，共享存储体为 8 KiB。Yosys 实际映射检查覆盖 6、7、8、9 个存储体，对应 12、14、16、18 个 `RAMB36E1`，共享数据容量全部使用。测试命令及独立奇偶校验（parity）容量见[共享 RAM 映射](shared_ram_mapping.md)。

Vivado 综合、拥塞感知布局布线（`ExploreArea` + `AltSpreadLogic_high` + `AlternateCLBRouting`，工程策略 `Congestion_SpreadLogic_high`）和时序结果由上述工程流程生成。

## ASIC 综合与仿真入口

SMIC40 标准单元、SRAM 宏单元、综合与功能仿真入口见 [ASIC 综合环境](../asic/README.md)。
