# 描述符数据字范围检查

`conv_descriptor_word_span` 分别计算低位进位、低位和值为零及高位范围分类，最后用五个条件产生完整范围结果。高位全一的情况保留三十二位模加回绕。四态输入沿完整加法和无符号比较表达式传播。

`conv_descriptor_read_state` 使用该组合结果形成准备项的单字范围。首地址、字节数、首字读取归属、重复请求取消和所有寄存器更新时刻保持一致。

## 运行

```bash
python3 test/descriptor_word_span/check.py --out build/descriptor_word_span/check
python3 test/frontend_pipeline/check_descriptor_read_state.py --out build/descriptor_word_span/state
python3 test/descriptor_word_span/measure.py --out build/descriptor_word_span/mapping
```

## 验证

完整模加关系覆盖 1、2、3、4、5、6、8、16、31、32 位字内偏移，在通用和综合模式下完成 20 项任意输入形式证明。两种模式共检查 245,760 次四态结果，64 个实际输入位分别覆盖 `0/1/X/Z`，包含完整三十二位加法回绕和范围边界。

完整读取状态完成 15 项时序归纳检查及 32,768 个四态周期，覆盖 4、8、16 字节读取字、8/16 通道、4/8 窄通道和启用/关闭配置。比较全部公开结果以及重复请求的保存状态，接收、提交、写入、保持和取消均实际发生。

## 输入和结果寄存器之间的测量

| 读取字大小 | 完整加法逻辑 LUT | 分段实现逻辑 LUT | 完整加法最长级数 | 分段实现最长级数 |
|---|---:|---:|---:|---:|
| 8 字节 | 10 | 15 | 11 | 3 |
| 16 字节 | 11 | 17 | 11 | 3 |

这些测量保留全部三十二位字节输入，所有输入与公开结果均连接寄存器，映射功能比较通过且完整组合图无环。实际前端保存字段中的常量位可进一步被综合消除；完整前端和 SoC 按其实际连接另行测量。

完整来源散列及逐项结果保存在 `validation.json` 和 `mapping.json`。

## 实际前端数值

Verilator 5.054 下，8 通道、4 KiB 缓存、128 字节缓存行、64 位总线、寄存描述符和两个响应槽完成 42 项任务及 1024 次配置检查。总周期为 141,478，129 条逐项结果和周期统计与相同参数参考运行一致，详细记录位于 `numeric_validation.json`。
