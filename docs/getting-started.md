# 快速开始

本指南说明获取仓库源码、配置工具环境、浏览最新 RTL 目录结构、构建部署模型以及运行仿真与 NPUC v2 基准测试的操作步骤。

## 获取源码

在工作目录中克隆仓库并初始化全部子模块：

```bash
git clone --recurse-submodules <repository-url>
cd tflm_ai_dsa
```

如果已有本地工作目录，请执行 `git submodule update --init --recursive`。PicoRV32 处理器的版本由仓库中的子模块提交固定，SoC 仿真与 FPGA 工程读取 `picorv32/` 中的处理器及 UART 源码。

## 工具与环境要求

- **模块与 SoC 仿真**：商业仿真使用 Synopsys VCS，开源快速回归与端到端性能仿真使用 Verilator。
- **SoC 固件构建**：需要 RISC-V 交叉编译工具链（`riscv64-unknown-elf-gcc` 或 `riscv-none-elf-gcc`）。
- **离线编译与 Python 仿真接口**：需要 Python 3、NumPy 与 `flatbuffers` 运行库。
- **FPGA 与开源综合**：板级实现与时序验证使用 AMD Vivado（目标器件 Artix-7 120 MHz 布局布线），模块级资源与组合逻辑深度估算使用 Yosys。

各工具的详细参数与路径配置见 [仿真与 FPGA](verification.md)。

## RTL 目录结构

仓库 `rtl/` 目录按功能域与数据流职责组织为不超过 3 层的扁平结构，共包含 119 个可综合 SystemVerilog/Verilog 源文件，每个 `*_pkg.sv` 包文件均与所属子系统同目录存放：

```text
rtl/
├── soc_top.sv                # SoC 顶层集成（CPU + AXI 互连 + 片上 RAM + 外设 + NPU）
├── axi_top/                  # NPU AXI-Lite/AXI 包装层、命令流提取器与 0xF000_0000 本地 SRAM 路由（5 文件）
├── common/                   # 可复用基础原语库（23 文件）
│   ├── arithmetic/           #   并行前缀加减法、条件递增与寄存乘法器（8 文件）
│   ├── compare/              #   并行无符号比较、相等判定与和界比较（9 文件）
│   ├── logic/                #   归约、One-hot 校验与多路选通（5 文件）
│   └── memory/               #   通用可综合寄存器堆与 BRAM 模板 regfile.v（1 文件）
├── soc/                      # RISC-V SoC 基础设施（14 文件）
│   ├── bus_buffers/          #   AXI 乒乓通道缓冲与封装（2 文件）
│   ├── cpu/                  #   PicoRV32-NPU 前端与 PCPI 乘除法器（7 文件）
│   ├── interconnect/         #   AXI 互连矩阵（1 文件）
│   ├── memory/               #   片上 AXI SRAM 与低位进位辅助（2 文件）
│   └── peripherals/          #   AXI-Lite 系统控制寄存器与 SimpleUART（2 文件）
└── npu/                      # NPU 计算与访存子系统（76 文件）
    ├── top/                  #   NPU 顶层、矩阵引擎、输出流水线、任务配置与桥接（6 文件）
    ├── control/              #   主控状态机与部分和窗口调度器（2 文件）
    ├── compute/              #   16×16 脉动阵列与计算单元（3 文件）
    ├── vector/               #   16-PE 向量引擎、S16 空间深度卷积与池化子系统（10 文件）
    ├── conv/                 #   卷积前端子系统，含 axi_read/ 与 im2col/（17 文件）
    ├── dma/                  #   DMA 与窗口缓存，含 block/ 与 cache/（10 文件）
    ├── loaders/              #   操作数加载器，含 bias/、ia/ 与 kernel/（9 文件）
    ├── buffers/              #   统一 64 KiB 共享 SRAM 与部分和缓冲（5 文件）
    ├── ps_compact/           #   部分和紧凑帧存储及辅助单元（2 文件）
    ├── writeback/            #   写回流水线、F1-A 残差融合与 requant/ 重量化单元（10 文件）
    └── zo/                   #   零阶片上学习辅助单元 LFSR 与 CLZ（2 文件）
```

完整的源文件清单、编译顺序与编码规范见 [RTL 目录说明](../rtl/README.md)，模块层次与逐模块说明见 [NPU 模块组织与流水信号](rtl_module_layout.md) 与 [RTL 设计手册总索引](rtl_manual/README.md)。

## 模型构建与常规仿真

在仓库根目录执行以下命令，可查看全部注册部署模型、选定目标模型、编译固件并运行 VCS SoC 推理仿真：

```bash
make model-list
make model-select MODEL=mnist_mlp_int16x8
make model-build
make vcs-tflm
```

当 `make model-select` 未指定 `MODEL` 参数时，脚本会输出编号菜单供交互选择。常用模块级与系统级验证入口如下：

```bash
make vcs-unit
make verification SUITES="paths dma" VERILATOR=verilator
make shared-memory-test VERILATOR=verilator
make help
```

其中，`make vcs-unit` 运行 DMA、部分和缓冲、计算单元与 NPU 顶层测试；`make verification` 按顺序执行指定的验证套件；`make shared-memory-test` 验证共享片上存储、寄存器配置与统一 NPU 路径。

## NPUC v2 离线编译与基准运行入口

NPUC v2 离线编译器在宿主机侧预先完成统一 64 KiB SRAM 分区、张量放置、分块参数求解、权重 16×16 预打包、量化参数换算与 64 位硬件命令流生成，片上微控制器通过单个 `NPU_CMD_STREAM` 自定义算子及 `TryInitFastInvoke` / `FastInvoke` 快速调用路径提交硬件执行。

1. **生成 MNIST CNN 单自定义算子模型与命令流**：

```bash
python3 scripts/models/pack_mnist_cnn_cmd_stream.py
```

该脚本输出 `drivers/tflm/models/mnist_cnn/mnist_cnn_cmd_stream.tflite` 及对应 C++ 模型数据数组，配套的 SoC 固件入口位于 `veri/soc_csrc/tflm_mnist_cnn_cmd_stream_soc_main.cc`。

2. **生成 ResNet-8 与 MobileNetV1 的 NPUC v2 常量数据块与头文件**：

```bash
python3 scripts/models/pack_resnet8_mobilenet_v2.py --out-dir build/npuc_v2 --ext-read-latency 8
```

该脚本按 8 周期外部读延迟配置生成 ResNet-8（含 F1-A 卷积与残差加法融合）与 MobileNetV1（含 48 KiB 安全向后重叠与动态重分区）的预编译头文件，并打印逐层 SRAM 分区、数据流与命令条数摘要。

3. **运行多模型基准与端到端系统仿真**：

```bash
make vector-engine-soc VERILATOR=verilator
python3 verif/zo/run_zo_system_sim.py
```

`make vector-engine-soc` 调用 `verif/tflm/model_benchmark/run_suite.py` 在 PicoRV32 与 NPU 异构 SoC 上运行 CNN、MobileNetV1、DS-CNN 与 ResNet-8 基准测试；`verif/zo/run_zo_system_sim.py` 运行包含命令流、内存路由与片上张量交互的端到端系统级 Verilator 仿真。

关于底层驱动、NPUC v2 离线编译器与 TFLM 单自定义算子的详细说明，见 [软件与模型](software.md)、[硬件命令流与离线编译器](opt_cmd_stream_compiler.md)、[NPUC v2 离线编译器与运行时深度设计](sw_compiler_design.md) 与 [TFLM 单自定义算子与硬件参数计算](sw_custom_op_and_param_calc.md)。
