# NPU 优化交接

## 目标与当前状态

- 提高 16 个向量处理单元（PE）的利用率，同时保持数值和协议正确。
- 全 SoC 的综合最差建立时间裕量目标约为 −1.4 ns；当前不限制面积。
- 支持 INT16 深度卷积、平均池化、最大池化及跨缓存字读取，完成共享重量化验证。
- 使用 Verilator 和 VCS 仿真；验证代码放在 `verif/`，构建与运行结果放在 `build/`。

`SIZE=16` 表示 16×16 矩阵阵列，与向量 PE 数量是两个独立参数。目前 `soc_top` 和 FPGA 的默认向量配置为 8 PE；`scripts/fpga/vivado_synth_soc.tcl` 的综合参数也指定 8 PE。`npu_axil_top` 单独实例的默认配置可为 16 PE。切换正式配置时应同时检查 FPGA 顶层、综合入口、AXI-Lite 能力寄存器和软件调度。

## 性能测试

已完成当前正式 RTL 的 INT8 算子对照。两组均使用 64 位总线、7 个 8 KiB 存储银行、4 KiB 缓存和相同任务输入；向量 PE 从 8 增至 16 时，窗口通道数也从 8 增至 16。两组各 68 项均通过，逐项输出摘要一致。

| 算子类型 | 项数 | 8 PE 周期 | 16 PE 周期 |
| --- | ---: | ---: | ---: |
| 矩阵乘法 | 54 | 408,730 | 408,730 |
| 普通卷积 | 8 | 241,571 | 223,741 |
| 深度卷积 | 6 | 67,090 | 64,854 |
| 合计 | 68 | 717,391 | 697,325 |

矩阵乘法和普通卷积使用矩阵引擎；上述深度卷积使用向量引擎。逐项数据和输出摘要见 [`comparison.csv`](../verif/performance/results/pe8_pe16_20261208/comparison.csv)。原始运行目录为 `build/verification/formal_pe8_vs_pe16_20261208_r2/`，其中记录了命令、输入摘要和日志；`build/` 不纳入 Git。

`verif/performance/operators/run_pe16_68.py` 是 16 PE、68 项测试的运行入口，提供参考数据和任务输入路径参数，输出写入 `build/`。入口已检查命令行帮助，尚需完整运行。`verif/monitors/support/vector_engine_observer.sv` 包含窗口响应与有效 PE 数量的新增计数；这些计数尚未编译或运行，现有性能结果不包含它们。

在隔离实验中，16 PE、7 银行配置的共享重量化计算通道由 2 路增至 16 路后，两个 S8 深度卷积测试的输出摘要保持一致：C17 测试由 6,990 降至 6,118 周期，C8 测试由 1,304 降至 937 周期。该实验尚未进行综合、四态仿真和完整回归，候选及日志位于本机 `build/verification/requant/lane_scaling_20261208/`。

## 时序结果

Vivado 2024.2、`xc7a200tfbg484-3`、150 MHz 约束下，正式 8 PE RTL 的综合结果为 WNS −2.600 ns、64,957 LUT；这是一份未布局的综合结果。

隔离 16 PE 候选的综合 WNS 为 −1.611 ns，500 条报告路径对应 500 个不同终点，另有 3,227 个建立时间失败终点和 681 个保持时间失败终点。最差路径从 `im2col` 缓存块 RAM 到 DMA 输出寄存器；该测量配置未启用 INT16 空间运算，尚未布局布线。原始结果位于本机 `build/verification/round47/s16_history_pe16/recovered/output/candidate/`，路径分析位于 `build/verification/round71/pe16_analysis/`。

重量化模块的错误判断已拆分到现有流水级。独立模块综合中，限幅输入至错误判断寄存器的最差裕量由 +5.021 ns 改善至 +5.299 ns；模块整体最差裕量均为 +1.145 ns。2、8、16 路的上层 Verilator 逐周期比较均通过，受控四态仿真和合入后的全 SoC 时序测试尚未完成。

## INT16 的 16 PE 支持

正式 RTL 的 INT16 深度卷积和空间池化资格目前要求 8 PE、8 条窗口通道。16 PE 下应保持能力报告与实际实现一致，不能仅放宽配置检查。已提交的 `run_pe16_capability.py` 和 `run_real_pe_capability.py` 可检查当前配置及能力寄存器；真实顶层测试已运行 16 PE 分支，8 PE 分支尚未运行。

[`pe16_candidate.patch`](../verif/vector/s16/experiments/pe16_candidate.patch) 保存了隔离的双 8 通道累加器候选和相关实验测试文件，可用 `git apply --check` 检查与当前源码的适配情况。补丁未合入正式 RTL。候选在真实 DMA 的 engine 测试中通过 270 组、32 组、12 组池化、8 项故障恢复，以及 13 项多位置卷积与跨页边界测试。

合入前仍需完成真实 NPU 顶层的 INT16 深度卷积、平均及最大池化、能力寄存器、IRQ 和错误恢复测试；覆盖高 8 通道独立溢出、最后一次乘加与快照、持续背压、取消及跨缓存行；复测 8 PE 兼容性，并对启用 INT16 空间功能的 16 PE 版本重新综合和验证时序。FPGA 顶层尚需检查和传递 INT16 能力参数。

## 工具与后续工作

- 本地工程使用 Verilator 5.054；编译诊断应保留并逐项检查。
- 接手环境可使用 Verilator 运行功能仿真，并使用支持 `read_slang` 的 Pyosys/Yosys 进行开源综合。以下单模块综合命令已使用 Pyosys 0.71.post40 / Yosys 0.71+40 运行通过：

  ```bash
  python3 -B - <<'PY'
  from pyosys import libyosys as ys
  ys.run_pass('read_slang --top vector_window_request_qualify rtl/npu/conv/vector/address/vector_window_request_qualify.sv')
  ys.run_pass('synth -top vector_window_request_qualify -noabc')
  ys.run_pass('stat')
  PY
  ```

- 可执行 `make open-fpga-synth` 运行项目的开源 FPGA 模块综合入口，默认输出到 `build/open_fpga_synth/`；该完整入口尚需在接手环境验证。系统 Yosys 0.9 缺少 `read_slang` 和完整技术映射资源，不适合直接运行此入口。开源综合的通用逻辑统计不能替代目标器件的布局布线和时序分析。
- 功能测试可从 `python3 -B verif/vector/s16/run.py --help` 和 `python3 -B verif/performance/operators/run_pe16_68.py --help` 查看参数。后者需要可访问的参考数据、任务输入和 Verilator，参考数据路径可通过参数指定。
- 原环境的 VCS 启动脚本需要容器权限，宿主的 `no new privileges` 限制阻止其启动。Verilator 测试为二态仿真；四态 RTL 测试需要可用的四态仿真环境。
- 优先测量向量窗口供数、有效通道和重量化等待，再根据实际计数选择优化。完成 RTL 修改后，重新运行同配置性能、功能和 SoC 时序测试，再提交并推送。
- 实验补丁、未编译的观察器和未运行的便捷测试入口均需由接手者验证后再用于正式结果。
