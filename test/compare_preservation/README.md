# 分组比较器的综合保留范围

`parallel_unsigned_compare` 保留完整的小于和相等输出，并分别控制相等输出前缀与末尾单个位比较组的综合属性。新增参数默认启用，原有调用方式保持。坐标范围、窗口通道余量、预取低位进位、缓存填充上界、向量坐标区间和输入装载余量仅使用小于结果，因此允许综合工具简化未使用的相等前缀。

每层最低组的相等结果只沿相等归并路径到达完整 `o_equal`，不参与同层的小于归并。完整表达式和连接始终保留；当相等输出被消费时，其计算仍然存在。关闭末尾单个位组的小于保留属性后，位比较可与后续归并一起映射。未知输入继续使用完整定宽的 SystemVerilog 关系运算。

## 功能验证

检查覆盖 1、2、3、4、5、7、16、17、23、24、25、28、29、32、35、46、47、64 位比较，以及 17、18、32、35、64 位坐标。通用和 FPGA 模式共完成 46 项形式证明与 452,720 次四态比较，没有输入约束。

每种比较位宽同时检查默认设置、保留全部分组、分别关闭两项属性、同时关闭两项属性，以及强制使用并行比较的配置。完整 `o_less` 和 `o_equal` 均与关系运算结果比较，同时检查原参考模块。坐标检查直接比较完整区间和零起点上界模块；每个输入位覆盖零、一、未知值和高阻值。

## 真实寄存边界测量

| 对象 | 原逻辑 LUT | 当前逻辑 LUT | 原最长级数 | 当前最长级数 |
|---|---:|---:|---:|---:|
| 35 位坐标区间 | 53 | 45 | 4 | 4 |
| 35 位坐标上界 | 23 | 22 | 4 | 4 |
| 16 位仅消费小于输出 | 19 | 14 | 3 | 3 |
| 25 位仅消费小于输出 | 26 | 22 | 3 | 3 |
| 29 位仅消费小于输出 | 30 | 26 | 4 | 4 |
| 16 位默认保留且消费两个输出 | 19 | 18 | 3 | 3 |

输入和输出均使用真实寄存器，各完整连接图没有组合环。触发器、算术专用资源和接口周期保持。完整前端与 SoC 的资源变化由联合测量记录给出。

源码摘要、参数与全部结果见 [validation.json](validation.json)。

```bash
python3 test/compare_preservation/run.py --jobs 2 --out build/compare_preservation/checks
python3 test/compare_preservation/measure.py --out build/compare_preservation/mapping
python3 test/compare_preservation/collect.py --checks build/compare_preservation/checks/summary.json --mapping build/compare_preservation/mapping/summary.json
```
