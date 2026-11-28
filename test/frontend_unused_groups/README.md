# 前端分组结果保留属性检查

这组检查验证条件加一、分组选择器和通道纪元计算的完整输出，并测量它们在实际寄存器之间的资源与组合级数。参考源为 `737cf568`，参考模块和生产字节步长表达式保存在 `reference/`。

## 保留范围

`conditional_increment` 仅保留向更高组提供进位条件的 `group_propagate`。最后一组仍计算完整的传播条件和结果；其传播条件没有后续组使用。所有输入位、输出位和定宽回绕行为均保持完整。

`conv_group_range_select.p_preserve_outputs` 为与输出等宽的属性掩码，默认每一位均为 1。每个输出位的所有分组结果使用对应的属性位，候选与或表达式及完整归并保持相同。

`conv_stream_epoch_sum.p_preserve_low_output` 默认置 1，控制低位和值的分组保留。三个高段进位分类始终保留。`conv_im2col_geometry.g_epoch_candidate[3].g_stream_shared.u_stream_epoch` 将该参数置 0，仍产生全部 18 位结果。生产纪元按输入格式左移后，再按 128 字节缓存行右移；8 通道和 16 通道配置均不使用上述低段结果。

以上调整均作用于组合节点的保留属性。模块接口、运算位宽、寄存器、状态、时钟边沿和有效周期保持相同。

## 完整输出与四态比较

`check.py` 执行 67 组参数配置，每组均使用通用模式和 `SYNTHESIS`、`XILINX_FPGA` 模式，共 134 项形式证明。形式输入不附加范围、独热编码或可达状态条件。比较包括：

- 条件加一的 19 种位宽与分组宽度组合，分别采用普通分组及原生算术分组，共 38 组；位宽包括 1、2、3、4、5、7、8、16、17、28、29、32、33、64。
- 分组选择器的 8 种选择数量与输出位宽组合，同时检查默认掩码、全零掩码和交替位掩码。所有输出位均参与比较。
- 1、2、3、4、7、8、16 通道的完整 18 位纪元，分别比较默认参数与关闭低段保留的参数。
- 从当前 `conv_im2col_geometry` 提取的实际实例及其完整和值、格式移位后的 32 位纪元。
- 从当前 `conv_im2col_stream` 提取的实际字节步长表达式，比较完整 32 位地址，包括定宽回绕。

四态检查在 8 种上下文中逐位输入 0、1、X、Z，另含每组 512 次多位四态组合及全部为 X、全部为 Z 的输入，共 213,068 次比较。每个实际输入位均检查四种取值的覆盖。选择位可以同时有效或包含 X、Z。检查使用四态完全相等比较，全部输出均保留。

`results/validation.json` 保存参数组合、实际输入宽度、每位覆盖统计、源码 SHA256 和验证日志摘要。

## 局部资源测量

`measure.py` 为全部计算输入和实际结果增加寄存器，并使用工程的完整寄存器间图分析。纪元测量采用生产的 128 字节缓存行与输入格式选择；字节步长测量保留全部 32 位地址结果。条件加一组合包含 8 组独立实例，覆盖生产使用的 17、28、29、32、33 位参数及两种分组实现。

| 测量对象 | 参考逻辑 LUT | 当前逻辑 LUT | 最长组合级数 | 触发器数量 |
|---|---:|---:|---:|---:|
| 条件加一组合 | 316 | 309 | 6 → 6 | 464 → 464 |
| 默认 8 路、9 位分组选择器 | 40 | 40 | 2 → 2 | 89 → 89 |
| 8 通道实际纪元 | 99 | 91 | 7 → 7 | 57 → 57 |
| 16 通道实际纪元 | 150 | 119 | 8 → 8 | 65 → 65 |
| 8 通道完整字节步长 | 93 | 93 | 9 → 9 | 74 → 74 |
| 16 通道完整字节步长 | 156 | 156 | 9 → 9 | 82 → 82 |

8 通道纪元的 CARRY4 从 7 个减少为 1 个，16 通道纪元从 24 个减少为 2 个。默认参数的字节步长测量也列入 `results/mapping.json`，用于检查共享选择器的实际调用。以上均为独立模块及连接的测量结果，完整前端资源由统一映射统计。

全部映射图均检查寄存器、存储器和输出端点，确认图完整且不存在组合环路。完成后的 IL、映射 JSON 和 Verilog 自动压缩，`compressed_files.json` 保存原始与压缩文件 SHA256，并核对解压后的内容。

## 复现

运行环境需提供工程使用的 Python、`pyosys`、`read_slang` 和 Icarus Verilog；`iverilog`、`vvp` 需位于 `PATH`。在仓库根目录执行：

```sh
python3 test/frontend_unused_groups/check.py --out /tmp/frontend-unused-groups/check
python3 test/frontend_unused_groups/measure.py --out /tmp/frontend-unused-groups/mapping
python3 test/frontend_unused_groups/collect.py \
  --check /tmp/frontend-unused-groups/check \
  --mapping /tmp/frontend-unused-groups/mapping
```

`collect.py` 检查生产源码与已完成记录的 SHA256，确认触发器数量和最长组合级数，再生成 `results/validation.json` 与 `results/mapping.json`。脚本不执行完整前端或 SoC 综合。
