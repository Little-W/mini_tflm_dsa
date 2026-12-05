# 预取横向低半字进位

`conv_im2col_prefetch` 在原有第三准备阶段保存横向坐标加法的低十六位进位。两个十六位无符号数 `a`、`b` 的加法产生最高进位，当且仅当 `a > ~b`，其中反码保持十六位宽度。生产实现采用 `parallel_unsigned_compare` 的三位分组比较，提前形成进位，并保留完整分组加法对未知输入的传播结果。

完整三十五位坐标、高半字修正、阶段状态和预取请求时刻保持相同。全部存储结构及寄存器更新条件均未变化。

## 测量结果

参考提交为 `e4df8a2c`。测量包含完整预取模块，所有外部输入和输出均设置寄存器，使用真实 16 通道、128 字节缓存行及寄存请求配置。

| 指标 | 参考实现 | 当前实现 |
|---|---:|---:|
| 横向低半字进位寄存器的最长路径 | 8 级 | 6 级 |
| 逻辑 LUT | 1,152 | 1,159 |
| 完整模块的最长路径 | 12 级 | 12 级 |

两份技术映射均通过 ABC9 功能检查，完整组合图均没有环和未识别单元。完整模块测量允许所有外部输入独立变化；实际前端与整个 SoC 的连接结果由集成测量检查。寄存器起点、终点、所有路径单元和资源明细见 `measurement.json`。

## 验证结果

- 完整预取模块的全部公开输出及共同寄存器状态通过 8 项无外部输入假设的归纳等价检查，覆盖通用和 FPGA 展开、4/16 通道、16/128 字节缓存行、寄存与组合请求接口。
- 四态测试覆盖 1,709 个实际功能输入位，每位均出现 `0/1/X/Z`。四种配置累计运行 60,116 个周期，完成 2,524,872 次公开输出比较，每种配置记录 523 次坐标保存和 523 次配置接收。
- 四种真实阶段协议配置各验证两个完整坐标及两个有效预取请求，共 8 个坐标和 8 个请求，包含原有准备阶段的等待行为。
- 完整公共算术检查通过 2 项形式证明和 266,400 次四态比较。
- `check_critical_paths.py` 使用真实模块表达式，覆盖 33、35、40 位完整坐标、地址移动、行字匹配及横向进位组合，共 14 项形式证明和 371,520 次四态结果比较。时序阶段关系由完整预取模块检查。

源码散列、各项配置及日志散列见 `validation.json`。

## 复现

```bash
python test/frontend_address_arithmetic/run.py --reference e4df8a2c --out build/prefetch_horizontal_carry/verification
python test/frontend_pipeline/check_critical_paths.py --out build/prefetch_horizontal_carry/public_critical
python test/prefetch_horizontal_carry/measure.py --reference e4df8a2c --validation build/prefetch_horizontal_carry/verification --out build/prefetch_horizontal_carry/mapping
python test/prefetch_horizontal_carry/collect_report.py --validation build/prefetch_horizontal_carry/verification --mapping build/prefetch_horizontal_carry/mapping --public-critical build/prefetch_horizontal_carry/public_critical --out build/prefetch_horizontal_carry/report
```

形式与映射使用 pyosys 0.71、Slang 和 ABC9，四态仿真使用 Icarus 12。测试入口检查验证过程中的源码散列，保存每次映射与功能检查的完整输入。
