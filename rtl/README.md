# RTL 目录结构与编码规范

本目录包含面向 Artix-7 FPGA（120 MHz）与 ASIC 流程的可综合 SystemVerilog/Verilog RTL 代码，按**功能域与数据流职责**组织为不超过 3 层的清晰层级（共 119 个 RTL 文件，消除单文件过深嵌套，且每个 `*_pkg.sv` 均与所属子系统同目录存放）。

## 1. 目录层级总览

```text
rtl/
├── soc_top.sv                       # SoC 顶层集成（CPU + AXI 互连 + 片上 RAM + 外设 + NPU）
├── axi_top/                         # NPU AXI-Lite/AXI 包装层（5 文件）
│   ├── npu_axil_top.sv              #   NPU 顶层 AXI 包装与 S16 状态捕获
│   ├── npu_axil_reg_if.sv           #   AXI-Lite 寄存器文件与双体影子队列
│   ├── npu_cmd_fetcher.sv           #   Ethos-U 风格 64-bit 硬件命令流提取器
│   ├── npu_local_sram_router.sv     #   0xF000_0000 片上共享 SRAM 本地路由
│   └── axil_top_with_ram.sv         #   独立测试用 AXI-Lite + 本地 RAM 顶层
├── common/                          # 可复用基础原语库（23 文件）
│   ├── arithmetic/                  #   并行前缀加/减、条件递增、s32 寄存乘法器（8 文件）
│   ├── compare/                     #   并行无符号比较、相等判定与和界比较（9 文件）
│   ├── logic/                       #   归约、One-hot 校验与多路选通（5 文件）
│   └── memory/                      #   通用可综合寄存器堆/BRAM 模板 regfile.v（1 文件）
├── soc/                             # RISC-V SoC 基础设施（14 文件）
│   ├── bus_buffers/                 #   AXI 乒乓通道缓冲与封装（2 文件）
│   ├── cpu/                         #   PicoRV32-NPU 前端与 PCPI 乘除法器（4 + 3 文件）
│   ├── interconnect/                #   AXI 互连矩阵（1 文件）
│   ├── memory/                      #   片上 AXI SRAM 与低位进位辅助（2 文件）
│   └── peripherals/                 #   AXI-Lite 控制寄存器与 SimpleUART（2 文件）
└── npu/                             # NPU 核心计算与访存子系统（76 文件）
    ├── top/                         #   NPU 顶层、矩阵引擎、输出流水线、任务配置与桥接（6 文件）
    ├── control/                     #   主控状态机 npu_controller 与部分和窗口调度器（2 文件）
    ├── compute/                     #   16x16 脉动阵列 ws_systolic_array/cell 与计算核（3 文件）
    ├── vector/                      #   16-PE 向量引擎、S16 DW/池化子系统及 2 个包（10 文件）
    ├── conv/                        #   卷积前端子系统（17 文件）
    │   ├── axi_read/                #     卷积 AXI 读保护与解包数据通路（2 文件）
    │   └── im2col/                  #     Im2Col 前端、缓存、几何/流/预取及 2 个包（15 文件）
    ├── dma/                         #   DMA 与片上读缓存（10 文件）
    │   ├── operand_read_cache.sv    #     操作数通用只读缓存
    │   ├── conv_window_queue.sv     #     卷积滑窗请求队列
    │   ├── block/                   #     双通道/线性块 DMA 与仲裁器（3 文件）
    │   └── cache/                   #     窗口化缓存、元数据、预取与 SDP RAM（5 文件）
    ├── loaders/                     #   操作数加载器（按 IA / Kernel / Bias 对称组织，9 文件）
    │   ├── bias/                    #     偏置加载器（顶层 / 缓冲 / 控制，3 文件）
    │   ├── ia/                      #     输入激活加载器（顶层 / 缓存管理 / 控制，3 文件）
    │   └── kernel/                  #     权重加载器（顶层 / 缓冲 / 控制，3 文件）
    ├── buffers/                     #   统一 64 KiB 共享 SRAM 与部分和缓冲（5 文件）
    ├── ps_compact/                  #   部分和紧凑帧存储及辅助单元（2 文件）
    ├── writeback/                   #   写回流水线（10 文件）
    │   ├── ps_result_ring_bridge.sv #     PS 结果环形桥接与原地读地址维护
    │   ├── npu_fusion_add.sv        #     F1-A 写回端残差融合加法器
    │   ├── requant_to_oa_packer.sv  #     重量化结果字节打包器
    │   ├── oa_writer.sv             #     OA AXI 突发写回引擎
    │   ├── writeback_helpers.sv     #     写回公共辅助单元
    │   └── requant/                 #     重量化引擎、共享乘法器、移位流水与 requant_pkg（5 文件）
    └── zo/                          #   零阶（ZO）片上学习辅助单元（LFSR 与 CLZ，2 文件）
```

## 2. 顶层模块层次与数据流

```text
soc_top
├── picorv32_npu + pico_native_to_axi      # RISC-V 处理器与 AXI 桥
├── soc_axi_interconnect + soc_axi_ram     # 总线互连与片上主存
├── soc_axil_ctrl + soc_axil_simpleuart    # 控制外设与串口
└── npu_axil_top                           # NPU 顶层封装
    ├── npu_axil_reg_if                    #   寄存器接口与影子队列
    ├── npu_cmd_fetcher                    #   64-bit 硬件命令流提取
    ├── npu_local_sram_router              #   片上 64 KiB SRAM 地址路由
    └── npu_top                            #   NPU 核心
        ├── npu_task_configuration         #     分块几何与容量合法性校验
        ├── ia_ps_shared_ram / channel_ram #     统一 64 KiB 共享存储体
        ├── axi_block_dma_arbiter + DMAs   #     统一块 DMA 与窗口缓存
        ├── npu_matrix_engine              #     16x16 脉动阵列 + IA/Kernel/Bias Loader
        ├── vector_subsystem               #     16-PE 向量引擎 + S16 DW/池化
        └── npu_output_pipeline            #     Ring Bridge -> Requant -> Fusion Add -> OA Writer
```

## 3. 工程文件列表与编译顺序

所有仿真、综合与 FPGA 工程共享一致的源文件路径，且遵循 **Package 在前、模块在后** 的编译顺序：

- **Vivado FPGA 工程**：`fpga/vivado/tflm_ai_dsa_soc/scripts/sources.tcl`（显式声明 6 个 `*_pkg.sv` 先编译，自动校验所有源文件存在性）。
- **仿真文件列表**：`veri/flist/dut_axil.f`（NPU 顶层）与 `veri/flist/dut_axi_soc.f`（SoC 顶层）。
- **ASIC 综合列表**：`asic/synthesis/filelists/npu_top.f`（含 `scripts/rtl/source_files.py` 自动依赖解析）。
- **标准单元模型**：SMIC 40nm 仿真模型位于 `asic/pdk/smic40/`。

## 4. 编码规范（可综合 RTL 审阅基线）

本目录所有自研 SystemVerilog 模块遵循以下统一规范：

1. **线网安全**：文件顶部统一声明 `` `default_nettype none ``（文件尾恢复 `` `default_nettype wire `` 以兼容第三方 `.v` 文件），杜绝隐式线网。
2. **显式端口声明**：模块端口统一采用 `input wire` / `output wire`（输出寄存器统一使用内部 `logic *_q` 经 `assign` 驱动 `output wire`）。
3. **清晰硬件意图**：组合逻辑使用 `always_comb`（块首赋默认值，严禁锁存器与 `casex`/`casez`/`full_case`/`parallel_case`），时序逻辑使用 `always_ff`，简单数据流与模块边界互联优先使用 `assign`。
4. **命名与层级可读性**：时钟/复位不加 `i_`/`o_` 前缀，例化统一 `u_<name>`，generate 作用域统一显式命名 `: g_<name>`，寄存器使用 `_q` 后缀，刻意丢弃信号使用 `unused_` 前缀，不使用 `.*` 隐式连接。
5. **中文注释与格式**：每个模块提供统一中文头注释说明职责与数据流，对关键打拍信号标注原因；全仓库自研 `.sv` 统一 4 空格缩进（无 TAB）。
