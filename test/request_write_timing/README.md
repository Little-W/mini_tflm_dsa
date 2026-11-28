# 请求字段写入时序

`conv_im2col_request_pipeline` 在同一时钟边沿保存请求地址、索引格式及事件元数据。连续像素读取使用已有地址和像素寄存器作为游标，事件元数据在连续请求推进期间保持当前内容。

地址与元数据的保存许可分别由六个控制输入直接计算。`conv_im2col_request_write_enable` 保留独立的组合计算边界，普通请求有效位进入各字段保存许可时只经过一级组合逻辑。地址和像素的三个候选结果先并行形成，再通过保留层级的 `onehot_mux` 选择。

连续读取的格式字段按六位分组比较固定值，首项和后续项的范围检查并行进行。发出许可由独立的六输入函数选择当前范围；各函数的完整四态检查位于 `test/lookahead_format`。

公开端口、寄存器数量、复位行为、输出周期和请求取消顺序均保持一致。元数据的嵌套条件使用相同的四态逻辑生成保存许可；含未知值的条件继续按原 `if` 语义决定是否写入。

## 检查入口

```sh
python3 test/request_write_timing/check_enable.py --out build/request_write/enable
python3 test/request_write_timing/check.py --jobs 3 --out build/request_write/equivalence
python3 test/request_write_timing/measure.py --out build/request_write/mapping

python3 test/frontend_pipeline/run_numeric.py --target fpga \
  --register-descriptor 1 --cache-response-depth 2 --size 16 \
  --lanes 8 --bus-width 64 --cache-sets 16 --cache-ways 2 --line-bytes 128 \
  --windowed --prefetch --out build/request_write/numeric8

python3 test/request_write_timing/collect.py --reports build/request_write
```

参考文件保留完整请求流水级及地址选择函数。形式检查比较全部公开输出及共同内部状态，不添加输入假设。八种配置包括 8、16、32 行，8、16、32 字节读取宽度，1、2、4 项队列，寄存和直接请求模式，提前读取开关，以及显式设置的六位行计数。

四态检查在时钟边沿前后比较公开输出及全部 17 组存储变量。每个功能输入和每个状态位分别覆盖 `0`、`1`、`X`、`Z`，同时检查有效捕获、元数据保存和提前读取事件。单独的许可检查穷举六个控制输入的全部四态组合。

## 完整请求模块映射

测量使用 16 行、8 字节读取、两项缓存响应及已启用的请求寄存和提前读取。资源取自完整生产网表；端口观察寄存器只作为路径计算的起点或终点。

| 指标 | 参考实现 | 当前实现 |
|---|---:|---:|
| 完整内部寄存器路径最大级数 | 11 | 8 |
| 全部输入及内部状态到寄存器的最大级数 | 13 | 10 |
| 普通请求有效位到地址保存许可 | 2 | 1 |
| 普通请求有效位到元数据保存许可 | 3 | 1 |
| 普通或连续首项地址到地址寄存器 D | 2 | 1 |
| 普通或连续首项像素到像素寄存器 D | 2 | 1 |
| 配置字段到地址寄存器 D | 12 | 8 |
| 配置字段到元数据保存许可 | 13 | 8 |
| 名义 LUT | 390 | 386 |
| 触发器 | 194 | 194 |
| CARRY4 | 10 | 10 |

该模块没有 DSP 或 BRAM。完整组合图中没有环，也没有未识别的单元。

8 通道前端数值检查覆盖 42 项任务及 1024 项配置，执行周期为 141,478，与相同缓存版本的参考结果一致。该运行使用独立 im2col 方程，并覆盖 S8、S16、AXI 延迟、输出背压及错误处理。完整 SoC 的资源和物理时序由整合版本另行测量。

详细参数、输入摘要、各项结果及源码散列位于 `validation.json` 和 `results/`。
