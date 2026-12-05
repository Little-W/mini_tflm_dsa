# 输出宽度与回绕状态检查

`conv_output_width_nonzero` 将完整 16 位输出宽度分成 6、6、4 位三组，各组使用现有 `zero_reduce` 产生零值结果，末级直接生成非零标志。分组及末级归并均保留模块边界，宽度位到非零标志使用两级 LUT。

`conv_im2col_geometry` 的历史回绕、默认位置回绕、缓存位置回绕及四态位置选择共五处判断使用该完整结果。`conv_im2col_frontend` 的配置宽度和运行宽度分别计算非零标志，供四处 `row_wrap_candidate` 判断使用。所有公开端口、状态寄存器和更新边沿保持相同，前端模块为 1500 行。

## 完整函数检查

参考表达式保存在 `reference/`，对应 `a3bc417c` 加入分组属性提交后的源码。`source_manifest.json` 保存原始整文件 SHA256。检查器将当前 helper 连接还原为原来的宽度比较表达式后核对整文件摘要，确认其他生产表达式和状态更新保持相同。

`check.py` 检查以下范围：

- 完整 16 位非零函数。
- 实际 geometry 位置解码的有效位、完整 32 位行列结果、位置回绕和历史回绕。
- frontend 的全部六个行回绕候选。
- 实际 `conv_im2col_wrap_state` 对任意三个保存状态的下一值，包括配置、描述符、运行与解码事件的原始优先次序。

实际连接模型包含 413 个独立输入位，全部 27 位状态编码、配置与提交条件、复位、错误、传输接收及三个保存状态均不附加关联条件。模型保留完整的 `if`、`case` 和四态更新行为，同时覆盖 `p_register_descriptor=0/1`。通用模式及 FPGA 综合模式共通过 **6 项 SAT 证明和 73,996 次四态比较**，比较全部 76 位实际连接结果。

每个实际输入位在 8 种上下文中分别取 0、1、X、Z，并包含多位四态组合。宽度函数另穷举两个六位分组和一个四位分组的全部四态输入，共 8,448 项，再检查三个分组的 64 种结果分类组合。分组只可能产生 0、1、X，分组真值及末级全部分类共同覆盖完整宽度函数的四态归并关系。

现有 `test/frontend_arithmetic/check_geometry_positions.py` 同时使用新的实际宽度实例和递归依赖读取，已通过 **1 项 SAT 证明和 5,218 次四态比较**。

## 实际路径测量

`measure.py` 保存全部计算输入和完整组合结果，并实例化生产 `conv_im2col_wrap_state`，保留其真实寄存器和写入条件。定向路径终点使用这三个寄存器的实际 D/CE 输入。局部结果如下：

| 测量范围 | 参考 LUT | 当前 LUT | 参考级数 | 当前级数 | 触发器 |
|---|---:|---:|---:|---:|---:|
| 完整宽度到非零结果 | 4 | 4 | 3 | 2 | 17 → 17 |
| 实际位置、候选与回绕寄存器连接图 | 310 | 317 | 9 | 9 | 407 → 407 |
| 运行宽度到回绕寄存器 | — | — | 9 | 9 | 使用上述真实寄存器 |
| 配置宽度到回绕寄存器 | — | — | 5 | 4 | 使用上述真实寄存器 |

当前运行宽度路径的前两级为分组 `LUT6` 和归并 `LUT3`，完整路径为 9 级。配置宽度路径为 4 级。局部连接图包含完整位置结果的观察寄存器；完整前端中的共享逻辑由统一前端映射测量。

全部图均检查真实寄存器和输出端点，确认图完整且不存在组合环路。完成后的 IL、映射 JSON 和 Verilog 自动压缩，并记录原始 SHA256、压缩 SHA256 和解压内容核对结果。

## 复现

运行环境需提供工程使用的 Python、`pyosys`、`read_slang`、`iverilog` 和 `vvp`。在仓库根目录执行：

```sh
python3 test/row_wrap_depth/check.py --out /tmp/row-wrap/check
python3 test/frontend_arithmetic/check_geometry_positions.py --out /tmp/row-wrap/positions
python3 test/row_wrap_depth/measure.py --out /tmp/row-wrap/mapping
python3 test/row_wrap_depth/collect.py \
  --check /tmp/row-wrap/check \
  --mapping /tmp/row-wrap/mapping \
  --positions /tmp/row-wrap/positions
```

映射入口支持 `--resume`，复用前核对全部映射输入的 SHA256。`collect.py` 核对最终生产源码、两级宽度归并、真实回绕路径不超过十级及触发器数量，再生成 `results/validation.json` 和 `results/mapping.json`。
