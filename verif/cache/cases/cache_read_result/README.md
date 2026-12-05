# 同步 RAM 读取结果

## 模块作用

缓存把同步数据 RAM 的读出寄存器作为顺序响应的第一级。正式输入独立读取有效位和完整标签；接收边沿同时读取数据、保存命中资格与缓存路号。返回有效位由保存状态产生，完整地址比较在该边沿之前完成。

该结果仍属于请求队列中的首项。下一周期完成请求出队和元数据处理。消费者可以立即接收数据；出现返回背压时，数据和错误状态转存到现有响应队列。连续请求可以同时消费当前结果并保存下一结果。正式输入、预读输入、请求队列和响应队列继续保持接收顺序。

读取资格同时检查请求位置、响应顺序、地址范围、完整标签、有效位、填充替换状态及同步存储读写冲突。配置接收和复位清除有效状态。`DEMAND_DEPTH=1` 或 `p_preview_request=0` 时使用既有处理过程。

生产修改集中在四个文件：

| 文件 | 职责 |
| --- | --- |
| `conv_cache_metadata_way.sv` | 正式输入独立读取标签，并转发同周期有效位更新 |
| `conv_cache_request_path.sv` | 保存同步读取资格和路号，控制顺序消费及背压转存 |
| `conv_windowed_cache.sv` | 连接正式输入的标签、有效位与请求处理模块 |
| `conv_cache_read_result_status.sv` | 并行形成返回有效、成功和错误状态 |

实际 SoC 继续使用 16 组、2 路、128 字节缓存行、64 位读出和两项请求队列。性能环境使用 256 组、128 位读出、两项请求队列和 16 个向量 PE。数据存储、标签存储和逻辑单元均由可综合 RTL 推断。

## 正确性检查

```sh
python3 test/cache_read_result/check_protocol.py --mode fpga --out build/cache_read_result/protocol_fpga
python3 test/cache_read_result/check_protocol.py --mode generic --out build/cache_read_result/protocol_generic
python3 test/cache_read_result/check_capture.py --out build/cache_read_result/capture
python3 test/cache_read_result/check_metadata.py --out build/cache_read_result/metadata
python3 test/cache_read_result/check_return.py --out build/cache_read_result/return
```

真实缓存的十六项状态关系覆盖预读身份、正式接收、读取结果归属、请求处理、队列转存及返回状态。证明从实际复位过程开始，以无界归纳检查状态保持；外部输入不增加约束。

捕获资格使用完整自由输入比较全部状态和输出。元数据检查实例化生产模块及 `regfile`，与独立存储参考比较正式输入的标签和转发有效位。返回检查比较完整数据位、错误状态、成功及失败资格、消费事件和响应队列写入事件。三类检查均覆盖 generic 和 FPGA 宏模式，每个输入位分别注入 `0`、`1`、`X`、`Z`。

关闭预读和单项队列的兼容性由 `check_disabled.py` 检查。调用时通过 `--reference` 指定用于逐周期比较的提交，检查所有公开输出和共有寄存状态。

```sh
python3 test/cache_pipeline/run_queued_preview.py --mode fpga --jobs 1 --cache-sets 16 --depth 2 --read-width 64 --out build/cache_read_result/cache16
python3 test/cache_pipeline/run_queued_preview.py --mode fpga --jobs 1 --cache-sets 256 --depth 2 --read-width 128 --out build/cache_read_result/cache64k
python3 test/cache_pipeline/run_queued_preview.py --mode generic --jobs 1 --cache-sets 16 --depth 4 --read-width 128 --out build/cache_read_result/cache4
```

每组包含 27 项协议场景，并明确检查同步结果返回、背压转存和同周期重新装载的覆盖次数。集合检查包括最高组号、窗口索引、物理地址、填充和逐组清除。

已完成 19 项局部形式检查、12 项完整缓存逐周期比较、6 项真实缓存状态归纳和 630,440 次四态比较。完整缓存比较覆盖合计 150,939 个保存状态及输出位；三组缓存参数共完成 81 项协议场景。

## 数值与性能

8 通道和 16 通道前端分别通过 42 项独立 im2col 方程检查与 1,024 组配置检查，周期分别为 141,478 和 163,232。用例覆盖 S8、S16、不同空间参数、AXI 背压、输出背压、错误处理和重新配置。

上传性能环境采用 Verilator 5.054、16 个向量 PE、64 KiB 缓存、64 位总线、4,096 字节共享存储银行及 9 个银行。两个算子的所有系统存储输出字均与预期映像一致。

| 算子 | 上传参考版本周期 | 当前周期 | 周期变化 |
| --- | ---: | ---: | ---: |
| `conv3x3_32_c16_o16` | 20,025 | 20,550 | +2.62% |
| `dw3x3_s1_48_c8` | 25,806 | 27,922 | +8.20% |

窗口 DMA 使用官方 FPGA 存储模型完成 20 项场景，包括普通 DMA 并发、连续窗口、背压、错误排空、重新配置、复位取消和 S16。连续单拍 S8 与 S16 分别检查 256 项和 128 项请求，返回间隔均为一个周期。多拍场景的 512 次返回中，字内间隔为两个周期，描述符之间的最大间隔为三个周期。

## 完整连接测量

```sh
python3 test/frontend_pipeline/measure_frontend.py --out build/cache_read_result/frontend_mapping
python3 test/cache_response_ready/measure.py --out build/cache_read_result/cache_mapping
```

全前端映射包含所有端口与保存状态，得到 16,707 个逻辑 LUT、176 个分布式存储 LUT 和 7,405 个触发器。完整图没有组合环；当前最长寄存器路径为 14 级，来自描述符组范围和后续请求接收控制。新增同步结果的有效位与路号路径分别为 10 级和 8 级。

在相同 SoC 参数下，完整缓存为 3,249 个名义 LUT、1,972 个触发器，最长寄存器路径为 10 级。同步读取返回增加 95 个逻辑 LUT、40 个分布式存储 LUT 和 2 个触发器；数据 BRAM 与 DSP 数量保持。`rsp_ready` 和在途计数到返回有效、数据、错误状态均由寄存器分隔。

组合层数用于定位结构，150 MHz 的器件时序仍以目标 FPGA 的布局布线结果确认。`validation.json` 保存参数、源码校验值、形式检查、四态检查、协议、数值和映射结果。
