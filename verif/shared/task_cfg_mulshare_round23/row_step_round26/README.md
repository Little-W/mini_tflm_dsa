# 输入行步长候选验证

此目录验证 `ia_row_step_register` 的隔离候选。参考源码和候选源码的摘要由 `run.py` 检查；正式 RTL 不会被修改。

```bash
python3 verif/shared/task_cfg_mulshare_round23/row_step_round26/run.py \
  --out build/verification/task_cfg_mulshare_round23/row_step_test \
  --verilator /path/to/verilator
```

输出目录须为空。测试包括 12 组参数的寄存器输出比较，以及 4、16、32、64 个缓存块的输入加载器数值回归。加载器测试比较 53 个公开输出，使用同一个外部存储模型提供读取数据。测试记录编译输入摘要并检查运行期间源码是否变化。可用 `--blocks 4 32` 选择缓存配置。

`check_four_state_reasoning.py` 枚举 7 位复用数的四态解码，并检查 128 个已知数据值。对于宽度不小于 7 的其他参数，已知数据下定宽左移与对应的二次幂乘法一致；系数 25 使用 `16+8+1` 的定宽加法。含未知数据时，参考实现采用与候选相同的移位和加法表达式。此检查不能代替四态 RTL 仿真。

## 算子性能回归

`verif/performance/operators/run.py` 要求 `--repo` 指向其自身所在的工程目录，`--out` 位于该工程的 `build` 子目录。需要测量候选的算子性能时，应先建立完整的隔离工程副本，将候选替换到副本的 `rtl/npu/loaders/ia/ia_row_step_register.sv`，并将模块名从 `ia_row_step_register_candidate` 改为 `ia_row_step_register`。随后从该副本调用其 `verif/performance/operators/run.py`，并提供工作负载与内存模型的归档目录。构建记录应包含隔离副本和候选源码的摘要。当前加载器比较验证数据和周期行为，未执行完整算子性能回归。
