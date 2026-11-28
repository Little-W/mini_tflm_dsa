# 连续读取格式与发出资格

`conv_im2col_row_lookahead` 使用当前配置、分块字段和已保存的像素游标形成下一项连续读取请求。格式条件由完整定宽字段与常量比较构成。`conv_im2col_format_match` 将原始字段分成六位一组，分别产生不匹配位，再归并全部结果；常量各位的极性包含在本组比较函数中。

首项范围和后续项范围并行计算。`conv_im2col_lookahead_issue` 根据上下文状态选择对应范围，同时检查格式、运行阶段和清空条件。未知上下文继续遵循原有过程式 `if` 的分支语义，发出条件只有明确为真时才有效。模块的端口周期、全部存储状态、地址宽度和请求取消顺序保持一致。

## 检查方法

```sh
python3 test/lookahead_format/check_format.py --out build/lookahead_format/format
python3 test/lookahead_format/check_issue.py --out build/lookahead_format/issue
python3 test/request_write_timing/check.py --jobs 3 --out build/lookahead_format/equivalence
python3 test/request_write_timing/measure.py --out build/lookahead_format/mapping

python3 test/frontend_pipeline/run_numeric.py --target fpga \
  --register-descriptor 1 --cache-response-depth 2 --size 16 \
  --lanes 8 --bus-width 64 --cache-sets 16 --cache-ways 2 --line-bytes 128 \
  --windowed --prefetch --out build/lookahead_format/numeric8

python3 test/lookahead_format/collect.py --reports build/lookahead_format \
  --reference-log path/to/reference_frontend.log
```

格式检查从生产模块提取实际表达式，与保存的完整参考函数比较。十种参数包括显式计数宽度、提前读取关闭、读取宽度超过分块宽度以及较大字节地址位移。每个功能输入位均覆盖 `0`、`1`、`X`、`Z`，并在满足和不满足格式条件的多种背景下比较。

发出资格检查穷举六个控制输入的全部四态组合。完整请求模块检查八种参数下的全部公开输出和全部 17 组存储变量；形式证明不添加输入限制，四态仿真同时覆盖任意内部状态及其下一时钟边沿。

## 检查结果

| 检查范围 | 结果 |
|---|---:|
| 格式、发出资格和完整请求模块形式检查 | 28 项通过 |
| 完整请求模块比较位数 | 6,488 |
| 完整请求模块四态比较 | 569,712 次 |
| 格式函数四态比较 | 400,720 次 |
| 发出资格四态穷举 | 8,192 项 |
| 8 通道前端数值任务 | 42 项通过 |
| 配置接收检查 | 1,024 项通过 |
| 前端执行周期 | 141,478 |

前端结果与同一缓存结构的参考运行保持全部 129 条输出及性能统计一致。输入覆盖 S8、S16、AXI 延迟、输出背压及错误处理。

完整请求模块使用 16 行、8 字节读取、两项响应队列、请求寄存与连续读取。名义 LUT 为 386，触发器为 194，CARRY4 为 10。内部寄存器之间的最长路径为 8 级；包含全部外部输入到真实寄存器 D/CE 的最长路径为 10 级。配置字段进入地址和元数据保存时最多经过 8 级。完整连接图无组合环，全部单元均被识别。

映射结果描述综合组合级数。完整 SoC 的资源和 150 MHz 物理时序由整合版本另行测量。参数、源码散列、数值比较及详细结果见 `validation.json` 和 `results/`。
