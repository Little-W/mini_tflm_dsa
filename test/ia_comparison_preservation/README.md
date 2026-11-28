# IA 归约坐标比较

归约请求的偏移量由分块编号左移 `LOG2_SIZE` 位得到，低位不产生进入高位坐标的进位。`ia_loader.u_demand_q0_update` 允许综合器合并未参与完整结果的相邻坐标比较。公共坐标模块的默认分组保留方式保持原值，其他实例继续使用其原有参数。

`p_preserve_increment_groups` 只控制组合结果的保留方式。完整坐标表达式、配置更新、公开输出和传输周期保持一致。

## 功能检查

形式与四态比较均使用相互独立的完整坐标输入，覆盖 8、16、32、64 位坐标，低位宽度为 0、2、3、4 的组合，同时检查默认参数与关闭保留的参数。每个输入位均覆盖 `0`、`1`、`X`、`Z`；验证没有外部输入约束。

脚本还读取实际 `u_demand_q0_update` 实例以及 `ia_loader_ctrl` 的 `request_q0` 表达式，检查生产配置和归约偏移来源。

## 寄存器间测量

| 配置 | 参考逻辑 LUT | 当前逻辑 LUT | 参考最长级数 | 当前最长级数 |
|---|---:|---:|---:|---:|
| 8 元素归约分块的实际偏移连接 | 55 | 16 | 6 | 4 |
| 16 元素归约分块的实际偏移连接 | 54 | 15 | 6 | 4 |
| 独立 32 位偏移输入，关闭分组保留 | 57 | 82 | 6 | 8 |

生产实例使用前两行的分块偏移结构。最后一行测量完整输入空间下的可配置实现；该配置不改变功能。全部映射图完整且没有组合环路，并通过映射前后功能比较。

## 复现

```bash
python3 test/ia_comparison_preservation/check.py --out /tmp/ia_comparison_check
python3 test/ia_comparison_preservation/measure.py --out /tmp/ia_comparison_mapping
```

完整输入散列、实际父模块表达式及逐项结果保存在 `validation.json` 与 `mapping.json`。
