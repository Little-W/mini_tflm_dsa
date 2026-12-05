# 输出容量与输入发送末级选择

## 设计

`npu_output_pipeline` 分别形成八位和十六位输出格式的容量阻塞条件。`npu_controller` 公开部分和、输入数据、辅助参数及状态已准备完成的条件。`npu_bias_address_zero` 并行计算偏置需求及地址为零的候选，`npu_bias_issue_select` 在最后一级组合三个候选、任务完成状态和两种容量条件。

控制器原有的完整资格输出、两种 FIFO 的存储控制、输出格式选择和全部寄存器更新时刻保持相同。`p_late_output_capacity` 默认值为零；矩阵引擎启用该参数，并连接两种格式的独立阻塞信号。未知格式输入按原条件运算符的逐位合并规则形成公开容量结果。

## 验证范围

- 完整控制器的全部公开输出和共同寄存器状态：通用及 FPGA 两种展开模式、内部及外部输入发送选择、8、16、28、29、32、64 位配置，共 24 项归纳等价检查。所有外部输入均独立变化。
- 完整偏置地址与发起条件：1、2、3、8、16、28、29、32、40、64 位地址，分别检查参数默认值与末级容量模式。
- 组合形式验证共 28 项，包含地址、完整输入选择器、偏置末级选择及普通和八位专用容量配置。
- 四态验证逐位覆盖 139 个实际地址及控制输入的 `0/1/X/Z`；完整输入选择器穷举 `4^9` 组，偏置末级选择穷举 `4^8` 组，格式容量穷举 `4^4` 组。两种展开模式分别完成 1,431,776 次公开输出位比较。
- 矩阵引擎的内外输入发送条件按真实端口连接比较。两个偏置暂停状态和两种格式容量相互独立，十种配置位宽、通用及 FPGA 模式完成 20 项任意输入证明和 3,133,440 次四态比较；144 个输入位均覆盖 `0/1/X/Z`。
- 实际父模块连接逐项检查，并确认其余功能表达式完全相同。真实矩阵引擎展开覆盖 32 位总线、64 位总线及 64 位总线的八位专用配置。
- 实际 NPU 仿真采用 16×16 矩阵、8 PE 向量、64 位 AXI、7 个 8 KiB 共享 RAM 银行和 4 个十六位输出银行。15 项测试覆盖 WS/IS、帧执行、十六位输出、读写响应错误、非法配置和恢复，完成 11,392 次 INT32 结果比较。

实际 NPU 记录了 51,566 个周期，其中合并输出 9,181 个周期、帧模式 1,804 个周期、WS→IS 切换 6 次、IS→WS 切换 4 次、错误恢复 3 次。完整记录和源码散列位于 `validation.json`。

## 连接测量

测量模块包含真实 S8/S16 FIFO、完整控制器、偏置选择、部分和读取控制及共享 RAM；外部输入和输出均设置寄存器。S8 使用 32 个银行，S16 使用 4 个银行。所有已连接寄存器端口都参与图分析。

| 指标 | 参考提交 a4ffcef4 | 当前实现 |
|---|---:|---:|
| 逻辑 LUT | 2,715 | 2,713 |
| 含分布式 RAM 的名义 LUT | 2,771 | 2,769 |
| 最长完整组合路径 | 13 | 10 |
| S8 寄存器出发的最长路径 | 13 | 10 |
| S8 容量至共享 RAM 的最长路径 | 13 | 9 |
| S16 寄存器出发的最长路径 | 10 | 8 |
| 触发器 | 3,228 | 3,228 |
| CARRY4 | 120 | 120 |

两份映射均通过 ABC9 功能检查，完整组合图没有环或未识别单元。完整路径、资源分类及文件散列位于 `measurement.json`。该测量覆盖上述连接结构；整个 SoC 的路径和物理时间由集成流程检查。

## 运行方法

在仓库根目录设置工具路径后执行：

```bash
python test/output_capacity_depth/run_control.py --reference 737cf568 --out build/output_capacity_depth/control
python test/output_capacity_depth/run_combinational.py --reference 737cf568 --out build/output_capacity_depth/combinational
python test/output_capacity_depth/run_binding.py --reference 737cf568 --out build/output_capacity_depth/public_binding --verilator verilator
python test/output_capacity_depth/run_matrix_binding.py --out build/output_capacity_depth/matrix_binding
python test/output_capacity_depth/run_npu.py --out build/output_capacity_depth/npu --verilator verilator --jobs 2
python test/output_capacity_depth/prepare_measure.py --out build/output_capacity_depth/mapping
python scripts/fpga/open_fpga_synth.py --case-config build/output_capacity_depth/mapping/cases.json --cases reference candidate --out build/output_capacity_depth/mapping/pre --through pre_lut
python scripts/fpga/remap_fpga_luts.py --source build/output_capacity_depth/mapping/pre/reference --out build/output_capacity_depth/mapping/mapped/reference --mode physical-cost --delay-target-ps 6667 --wire-delay-ps 300 --max-lut-inputs 8 --discard-abc9-temporaries
python scripts/fpga/remap_fpga_luts.py --source build/output_capacity_depth/mapping/pre/candidate --out build/output_capacity_depth/mapping/mapped/candidate --mode physical-cost --delay-target-ps 6667 --wire-delay-ps 300 --max-lut-inputs 8 --discard-abc9-temporaries
python test/output_capacity_depth/collect_report.py --reports build/output_capacity_depth --out build/output_capacity_depth/report
```

形式验证使用 pyosys 0.71 与 Slang，四态仿真使用 Icarus 12，实际 NPU 使用 Verilator 5.054。`run_npu.py` 记录编译前后的源码散列及最终程序散列，测试直接复用仓库的矩阵与写回案例生成器。
