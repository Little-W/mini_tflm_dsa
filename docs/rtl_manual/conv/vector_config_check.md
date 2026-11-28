# `vector_config_check`

[卷积模块总览](../conv.md)

## 功能与时序

模块分阶段检查 `cfg` 的字段、运算尺寸及地址范围。`start` 启动检查，`ready` 表示可接收请求，`done` 表示检查完成，`error` 表示检查失败；调用方在 `done` 有效之前保持 `cfg` 稳定。`i_input_range` 选择输入张量读取方式对应的受检范围；`kernel_count`、`position_count`、`input_bytes`、`output_bytes`、`weight_bytes` 返回计算结果，`o_read_end[4]` 给出四个读取区间不包含的右端点。时序状态包括 `CALCULATE`、`CAPTURE`、`FIELDS`、范围选择与比较，以及 `COMPLETE`。

## 逐信号接口

来源：`rtl/npu/conv/vector/vector_config_check.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效复位输入。 |
| `start` | 输入 | `1` | 启动一次向量任务配置检查。 |
| `i_input_range` | 输入 | `1` | 为输入张量读取方式选择受检地址区间。 |
| `cfg` | 输入 | `$bits(vector_engine_pkg::vector_engine_cfg_t)` | 检查完成前保持稳定的向量任务配置。 |
| `ready` | 输出 | `1` | 能够接收新的配置检查请求。 |
| `done` | 输出 | `1` | 本次配置检查完成。 |
| `error` | 输出 | `1` | 配置字段、尺寸或地址范围检查失败。 |
| `kernel_count` | 输出 | `[31:0]` | 卷积核或池化窗口包含的位置总数。 |
| `position_count` | 输出 | `[31:0]` | 输出图像的空间位置总数。 |
| `input_bytes` | 输出 | `[63:0]` | 输入数据需要占用的总字节数。 |
| `output_bytes` | 输出 | `[63:0]` | 输出数据需要占用的总字节数。 |
| `weight_bytes` | 输出 | `[63:0]` | 深度卷积权重需要占用的总字节数。 |
| `o_read_end` | 输出 | `[32:0]；数组 [4]` | 四个受检读取区间的右端地址，不包含该地址。 |
