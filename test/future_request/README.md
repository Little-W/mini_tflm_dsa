# 等待阶段的下一项读取

`conv_im2col_future_request` 在 `WAIT_WORD` 的运行语义下，使用已有请求寄存器提前保存同一运行项的下一次读取。请求地址、像素索引、输入行坐标、纪元和输出进度由同一个周期的完整候选生成。已有深度为 2 的需求及响应队列保持顺序。

该模块使用一位状态记录已经保存的下一项读取。当前输出被接收后，状态开始服务新的运行位置；配置接收、运行错误、响应错误和分块提交清空该状态。当前响应与提前保存同时发生时，当前输出推进优先清空状态。已有连续像素读取拥有请求来源优先级。

生产前端在描述符、行地址和请求寄存均启用，且响应深度大于 1 时启用此功能。请求流水级的参数 `p_future_request` 默认关闭，原有实例保持原有完整状态与输出行为。请求寄存器和同步缓存返回边界保持，未增加数据字缓存。

## 验证范围

| 检查 | 内容 |
|---|---|
| 状态证明 | 从实际复位状态开始，对独立预约计数模型进行无界归纳，比较完整状态及两个输出，输入不受附加约束 |
| 四态状态检查 | 穷举 9 个控制位与 1 个状态位的 1,048,576 种组合 |
| 生产连接检查 | 展开真实 `WAIT_WORD` 和 `DESCRIPTOR_CHECK` 等待读取入口，证明提前读取与末次输出、描述符接收、描述符读取及分块提交互斥；每种行、列、卷积核请求均有可满足输入 |
| 默认关闭兼容 | 8 组参数、通用及 FPGA 两种形式检查；通用、FPGA 和综合定义三种四态检查，比较完整请求输出与已保存状态 |
| 请求协议 | 8/16 字节读取、启用及关闭两种设置、随机背压、连续返回和已准备首个数据字，共 12 个场景 |
| 前端数值 | 8/16 通道配置，各 42 项任务和 1,024 项配置，包含 S8、S16、背压及错误恢复 |
| 实际 DMA | 官方 FPGA 存储模型、真实读仲裁、顺序返回、配置更新、错误排空、复位和 S16；保留默认吞吐检查限制 |
| 算子 | 上传配置下的普通卷积、深度卷积、步长 2 的 3 通道卷积，以及 17 通道深度卷积，逐项检查完整系统内存和输出字节 |
| 映射 | 完整请求流水级的全部寄存路径，以及每个输入到真实保存寄存器的连接路径 |

## 实测结果

数值测试使用上传环境中的 Verilator 5.054。

| 配置或算子 | 此版本周期 | 前一完整验证版本周期 | 原始上传参考周期 |
|---|---:|---:|---:|
| 8 通道前端，42 项任务 | 133,756 | 141,478 | — |
| 16 通道前端，42 项任务 | 159,642 | 163,232 | — |
| `conv3x3_s2_96_c3_o8` | 56,860 | 60,134 | 47,986 |
| `conv3x3_32_c16_o16` | 20,550 | 20,550 | 20,025 |
| `dw3x3_s1_48_c8` | 27,922 | 27,922 | 25,806 |
| `numeric_depthwise_11x13_c17_o17_s1_p1` | 6,610 | 6,982 | 4,948 |

前端参考来自相同输入向量和配置；算子参考提交及输入、输出散列保存在 `validation.json`。实际 DMA 完成 915 次接收、907 次完成和 8 次复位取消，核对 6,580 个有效输出元素。S8 和 S16 的单拍命中流均达到每周期一个响应。

| 完整请求流水级配置 | 逻辑 LUT | FF | 寄存器之间最长级数 | 全部输入及保存状态至寄存器最长级数 |
|---|---:|---:|---:|---:|
| 8 字节读取，深度 2 | 387 | 195 | 9 | 9 |
| 16 字节读取，深度 2 | 390 | 195 | 9 | 10 |

连接图完整且无组合环。此表的范围为请求流水级；前端和整个 SoC 使用各自完整连接图报告。

## 运行方法

在已提供 pyosys、slang、Icarus 与 FPGA 映射工具的环境中，从仓库根目录运行：

```bash
python3 test/future_request/check_state.py --out "$result_dir/state"
python3 test/frontend_pipeline/check_future_request_scope.py --out "$result_dir/scope"
python3 test/future_request/check_compatibility.py --out "$result_dir/compatibility"
python3 test/future_request/check_protocol.py --out "$result_dir/protocol"
python3 test/future_request/measure.py --out "$result_dir/mapping"
python3 test/window_dma/run.py --source-root "$PWD" --fpga --jobs 1 \
  --out "$result_dir/window_dma"
```

前端数值入口为 `test/frontend_pipeline/run_numeric.py`，仿真器为同目录的 `verilator_numeric.py`。算子入口为 `test/gemmini_comparison/run_storage_operators.py`。每次构建记录实际命令、配置、输入散列、全部源码散列及可执行文件散列；汇总程序核对当前源码与这些记录一致。

```bash
python3 test/future_request/collect.py \
  --reports "$result_dir" \
  --numeric-reference "$numeric_reference_dir" \
  --performance-reference "$performance_reference_dir" \
  --original-performance "$uploaded_reference_dir"
```

`validation.json` 按源码散列标识经过验证的设计。构建工具记录的构建前提交号用于说明继承来源，源码散列同时包含本功能的新增与修改文件。
