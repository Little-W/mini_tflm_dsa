# 缓存元数据末级写入条件

本目录检查 `conv_windowed_cache` 的元数据资格分解。普通查询、未完成读取和旁路查询提前准备每路命中资格，`req_fire` 在 `conv_cache_metadata_way.i_hit_selected` 中参与最终事件。`conv_cache_metadata_rank_hit` 保留模块层级，使请求事件到 rank RAM 写使能只经过两个组合单元。

## 参考与参数

`reference/` 保存优化前的完整 `conv_windowed_cache.sv` 和 `conv_cache_metadata_rank_hit.sv`。`cases.py` 为参考实现优先选用这两个副本，其余依赖使用生产源文件。当前实现直接使用生产源文件。两个实现使用相同参数：

| 参数 | 值 |
|---|---:|
| `SETS` | 16 |
| `WAYS` | 2 |
| `LINE_BYTES` | 128 |
| `BUS_WIDTH` | 64 |
| `READ_WIDTH` | 64 |
| `DMA_MAX_BYTES` | 2048 |
| `CACHE_POLICY` | 3 |
| `DEMAND_DEPTH` | 2 |
| `p_defer_retire_shift` | 1 |
| `p_preview_request` | 1 |

## 验证范围

`check_parent.py` 比较实际 SoC 参数下的全部公开输出、存储状态和最终元数据写入事件。generic 模式使用 `-USYNTHESIS -UXILINX_FPGA`，synthesis 模式使用 `-DSYNTHESIS=1 -DXILINX_FPGA=1`；两种模式均不约束外部输入。

形式比较前去除层级保留属性，并隐藏以下四组纯组合端口别名的名称：

```text
w:*u_metadata.i_metadata_hit
w:*u_metadata.i_hit_selected
w:*u_metadata.u_rank_hit.i_hit
w:*u_metadata.u_rank_hit.i_selected
```

候选中，这些端口分别承载提前计算的资格和末级请求事件，单独取值发生改变。隐藏操作只影响内部别名的自动匹配，最终 `hit_update`、`rank_hit_update`、全部状态和公开输出继续参加比较。提前资格及其实例使用 `ready` 名称。

`check_events.py` 从实际参考和生产 RTL 提取最终元数据事件，比较 `i_metadata_hit && i_hit_selected`，并核对未知输入分支和回退表达式。`lookup_hit`、`lookup_way` 作为独立输入；SAT 覆盖 `WAYS=1,2,3,4`。四态检查采用 `WAYS=2`，所有实际输入位均覆盖 `0/1/X/Z`，八个控制位的 65,536 个四态组合分别在八种背景下穷举，并加入逐位与混合未知值检查。每种编译模式检查 524,536 项。

未知输入分支继续使用 `metadata_hit && lookup_way == WI'(metadata_way)`。由于 `metadata_hit` 包含 `req_fire`，末级再次与 `req_fire` 相与保持四态幂等性。

## 执行

在仓库根目录运行。Python 环境需要提供 `pyosys`，其中包含本工程使用的 `read_slang` 和 ABC9；`iverilog`、`vvp` 需要位于 `PATH`。

```bash
cache_metadata_reports_dir=../cache_metadata_write_reports
PYTHONDONTWRITEBYTECODE=1 python test/cache_metadata_write/check_events.py \
  --out "$cache_metadata_reports_dir/events"
PYTHONDONTWRITEBYTECODE=1 python test/cache_metadata_write/check_parent.py \
  --out "$cache_metadata_reports_dir/parent"
PYTHONDONTWRITEBYTECODE=1 python test/cache_metadata_write/measure.py \
  --out "$cache_metadata_reports_dir/mapping"
PYTHONDONTWRITEBYTECODE=1 python test/cache_metadata_write/collect.py \
  --reports "$cache_metadata_reports_dir"
```

`measure.py` 默认执行完整缓存的参考和当前映射，依次调用公共综合、LUT 映射工具及 `inspect_mapping.py`。完成路径检查后，默认压缩大型网表，并核对解压 SHA256；`--keep-netlists` 可以保留未压缩文件。

已有完整映射可以直接复用。下例使用保存的 `original`、`rank_ready` 目录，以及其同级的 `original_mapped`、`rank_ready_mapped`：

```bash
cache_metadata_saved_mapping=/path/to/cache_metadata_experiment
PYTHONDONTWRITEBYTECODE=1 python test/cache_metadata_write/measure.py \
  --out "$cache_metadata_reports_dir/mapping" \
  --reuse-reference "$cache_metadata_saved_mapping/original" \
  --reuse-current "$cache_metadata_saved_mapping/rank_ready"
```

复用模式核对完整参数、综合选项、所有选定源文件的内容摘要、综合器补充的公共源文件、检查点和映射图摘要，并确认映射工具的功能检查通过。随后直接读取已保存的 `.il.gz` 和 `.json.gz`，重新计算实际连接路径，不启动综合或重新映射。

`collect.py` 检查本轮验证结果和源文件摘要，核对原始日志或压缩日志，然后生成 `validation.json` 与 `results/`。保存内容包括完整缓存比较、最终事件检查、资源、路径以及各报告的 SHA256。

## 测量方法与结果

采用 `physical-cost` LUT 映射，参数为 `delay_target_ps=6667`、`wire_delay_ps=300`、`max_lut_inputs=8`。深度按实际相连的组合单元计数。所有模块输入除时钟外均作为独立起点，终点为实际寄存器和存储器端口。观察节点不计入资源。此结果来自映射，未执行布局布线。

| 项目 | 参考实现 | 当前实现 |
|---|---:|---:|
| `req_fire` 到 rank RAM WE | 4 | 2 |
| `req_valid` 到 rank RAM WE | 6 | 4 |
| 内部状态到 rank RAM WE | 9 | 8 |
| 全部输入及状态到 rank RAM WE | 9 | 8 |
| 内部状态到全部实际存储端口 | 10 | 10 |
| 全部输入及状态到全部实际存储端口 | 18 | 18 |
| 逻辑 LUT | 3129 | 3159 |
| 触发器 | 1923 | 1923 |
| CARRY4 | 51 | 51 |
| DSP48E1 | 17 | 17 |
| RAMB36E1 | 1 | 1 |
| RAMB18E1 | 26 | 26 |
| 分布式 RAM 占用的 LUT 位置 | 140 | 140 |
| MUXF7 | 130 | 139 |

当前实现中，`req_fire` 依次经过 `u_rank_hit` 的 LUT5 和 `u_rank_source.u_hit_write` 的 LUT3，然后到达 rank RAM 的 WE。内部最长路径仍为 `windowed_q` 到 `pf_hit_checked`，共 10 级。全部输入范围的最长路径仍为 `req_addr[7]` 到 `offer_next_range_q`，共 18 级。

完整缓存 generic 与 synthesis 分别证明 44,172 和 44,266 个 `$equiv` 位。四种 WAYS 的事件 SAT 全部通过，两种模式的四态函数检查合计 1,049,072 项通过。寄存器结构和请求周期保持不变。
