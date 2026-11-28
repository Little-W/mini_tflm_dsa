# 预取坐标有效资格

`conv_im2col_prefetch` 以原有输入范围条件限定预取坐标。横坐标满足 `0 <= x < input_w` 时，十六位行宽保证三十五位坐标的高十九位全部为零。窗口坐标的符号因此可以直接由横向位移高十九位及已经保存的低十六位进位计算，与输入范围检查并行形成。

具体符号关系为 `delta[34] ^ ((&delta[33:16]) && low_carry)`。该关系用于公开坐标有效条件；完整三十五位窗口坐标仍由原有算术模块计算。坐标、位移、低位进位或行宽含 `X/Z` 时，使用完整坐标比较关系保留四态传播。寄存器、准备阶段、更新条件及请求时刻保持相同。

## 测量结果

参考提交为 `c08d2404`。测量包含完整预取模块，所有外部输入和输出均设置寄存器，使用 16 通道、128 字节缓存行及寄存请求配置。

| 指标 | 参考实现 | 当前实现 |
|---|---:|---:|
| 所有寄存器起点至坐标有效寄存器的最长路径 | 10 级 | 7 级 |
| 横坐标寄存器至坐标有效寄存器的最长路径 | 10 级 | 7 级 |
| 逻辑 LUT | 1,159 | 1,166 |
| 触发器 | 2,328 | 2,328 |
| DSP | 10 | 10 |
| CARRY4 | 70 | 70 |
| 完整模块的最长路径 | 12 级 | 12 级 |

两份技术映射均通过 ABC9 功能检查，完整组合图均没有环和未识别单元。完整模块测量允许所有外部输入独立变化；实际前端与整个 SoC 的连接结果由集成测量检查。寄存器起点、终点、完整路径单元和资源明细见 `measurement.json`。

## 验证结果

- 完整预取模块的全部公开输出及共同寄存器状态通过 8 项无外部输入假设的归纳等价检查，覆盖通用和 FPGA 展开、4/16 通道、16/128 字节缓存行、寄存与组合请求接口。
- 四态测试覆盖 1,709 个实际功能输入位，每位均出现 `0/1/X/Z`。四种配置累计运行 60,116 个周期，完成 2,524,872 次公开输出比较，每种配置记录 523 次坐标保存和 523 次配置接收。
- 四种真实阶段协议配置各验证两个完整坐标及两个有效预取请求，共 8 个坐标和 8 个请求，包含原有准备阶段的等待行为。
- 完整公共算术检查通过 2 项形式证明和 266,400 次四态比较。
- `check_critical_paths.py` 使用真实模块表达式，覆盖 33、35、40 位完整坐标、地址移动、行字匹配及横向进位组合，共 14 项形式证明和 371,520 次四态结果比较。阶段关系由完整预取模块检查。

源码散列、各项配置及日志散列见 `validation.json`。

## 复现

```bash
python test/frontend_address_arithmetic/run.py --reference c08d2404 --out build/prefetch_coordinate_qualification/verification
python test/frontend_pipeline/check_critical_paths.py --out build/prefetch_coordinate_qualification/public_critical
python test/prefetch_coordinate_qualification/measure.py --reference c08d2404 --validation build/prefetch_coordinate_qualification/verification --out build/prefetch_coordinate_qualification/mapping
python test/prefetch_coordinate_qualification/collect_report.py --validation build/prefetch_coordinate_qualification/verification --mapping build/prefetch_coordinate_qualification/mapping --public-critical build/prefetch_coordinate_qualification/public_critical --out build/prefetch_coordinate_qualification/report
```

形式与映射使用 pyosys 0.71、Slang 和 ABC9，四态仿真使用 Icarus 12。测试入口检查验证过程中的源码散列，保存每次映射与功能检查的完整输入。
