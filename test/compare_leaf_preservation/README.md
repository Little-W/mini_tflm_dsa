# 比较结果的局部分组保留

`parallel_unsigned_compare.p_preserve_leaf_less` 分别控制各三位叶分组的小于结果。默认值保留全部分组；坐标比较只保留参与后续完整次序归并的分组边界。`conv_guard_range_compare.p_preserve_equal_output` 控制完整相等结果的保留，读取地址保护的生产连接仅消费小于结果。

所有运算表达式、公开输出、寄存器和传输周期保持一致。验证同时比较小于与相等结果；即使生产实例不使用相等结果，测试也保留并检查该结果。

## 检查范围

- 公共比较器覆盖 18 种位宽、默认保留、全部释放、交替保留与释放低三个叶分组。
- 坐标范围及上界覆盖 17、18、32、35、64 位。
- 地址保护比较覆盖 1、3、8、21、33、35 位，包含通用与 FPGA 模式。
- 每一个输入位均覆盖 `0`、`1`、`X`、`Z`，形式检查没有外部输入约束。

完整结果见 `validation.json`；映射采用实际输入与输出寄存器，结果见 `mapping.json`。

| 连接 | 参考逻辑 LUT | 当前逻辑 LUT | 最长组合级数 |
|---|---:|---:|---:|
| 35 位坐标范围 | 45 | 45 | 4 |
| 35 位坐标上界 | 22 | 19 | 4 |
| 21 位地址保护 | 20 | 19 | 3 |
| 33 位地址保护 | 34 | 30 | 4 |
| 16 位小于结果 | 14 | 14 | 3 |
| 16 位完整比较结果 | 18 | 18 | 3 |

## 运行方法

```bash
python3 test/compare_leaf_preservation/run.py --out /tmp/compare_leaf_check --jobs 1
python3 test/compare_leaf_preservation/check_guard.py --out /tmp/compare_guard_check
python3 test/compare_leaf_preservation/measure.py --out /tmp/compare_leaf_mapping
```

检查使用 Icarus Verilog、Yosys 和 slang。映射使用工程的 Xilinx 7 系列流程，目标周期 6.667 ns；组合级数用于结构检查，器件与布线延迟仍需由实现工具计算。
