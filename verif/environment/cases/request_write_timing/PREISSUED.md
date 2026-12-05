# 提前请求覆盖范围的末级清空选择

`conv_im2col_row_lookahead` 并行计算已经发出请求的行范围，输出完整的 `o_preissued_candidate`。`conv_im2col_request_preissued` 将该结果与配置接收、运行错误、返回错误和分块提交四项清空条件共同形成最后一级选择。请求地址、索引、事件元数据以及连续读取状态仍在既有边沿更新。

候选标志使用过程条件产生明确的零或一。最终选择保留过程 `case` 的四态行为，原 `o_preissued` 输出继续反映相同的完整条件。所有公开请求与返回周期保持一致。

## 完整功能检查

八组参数覆盖 8、16、32 行分块、8、16、32 字节数据字、1、2、4 项需求队列、寄存与直接请求、提前读取启用与关闭，以及扩展的行计数位宽。通用和 FPGA 综合模式的 16 项完整状态等价证明均通过，比较 5,216 个对应结果位，不限制输入数据。

三种条件编译方式下共完成 569,712 次完整位宽四态比较，全部公开输出和 17 组寄存状态均参与检查；每个输入位和状态位覆盖零、一、未知值和高阻值。另从实际行请求模块提取过程表达式，对八个范围与清空控制输入穷举全部四态组合，两种模式共 131,072 次比较通过，同时检查原有输出与最终选择输出。

## 请求模块映射

完整请求模块使用 390 个逻辑 LUT、194 个触发器和 10 个 CARRY4。内部寄存器之间的最长组合路径为 8 级；将全部输入端口作为起点检查真实寄存器的数据和使能端口时，最长为 10 级。分块提交到提前请求覆盖标志为 1 级，到公开请求就绪为 2 级。连接图完整且没有组合环。

上述数字来自 XC7 综合与逻辑映射，完整前端及 SoC 的资源和路径由相应的联合测量记录给出。详细源码摘要、参数与检查结果见 [preissued_validation.json](preissued_validation.json)。

```bash
python3 test/request_write_timing/check.py --jobs 3 --out build/request_preissued/production_equivalence
python3 test/request_write_timing/check_preissued.py --out build/request_preissued/production_control
python3 test/request_write_timing/measure.py --out build/request_preissued/production_mapping
python3 test/request_write_timing/collect_preissued.py --reports build/request_preissued
```
