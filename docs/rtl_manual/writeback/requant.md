# 重新量化

S8 和 S16 分别表示 8 位和 16 位有符号结果。激活限幅将结果限制在配置的最小值和最大值之间。正向饱和表示计算结果超过可表示的最大值时，输出该最大值。当前写回量化子系统已切换为主动窄 Fetch 七级流水线架构（移除原 16 宽内部 `requant_group_buffer`），并在矩阵计算引擎、向量计算引擎（VCE）及 F1-A 写回残差融合单元之间实现多客户端互斥复用。

![统一写回桥、双引擎共享重量化与 F1-A 写回融合架构](../../figures/ps_bridge_requant_f1a_arch.png)

![量化计算通道的输出选择](../figures/writeback/requant-clamp-flow.png)

图源：[requant-clamp-flow.drawio](../figures/writeback/requant-clamp-flow.drawio) · [SVG](../figures/writeback/requant-clamp-flow.svg)。该图展示 `requant_compute_lane` 在 `i_clear=0` 且 `i_en=1` 的上升沿如何同时选择 S8 与 S16 输出。激活边界比较具有优先级；选择边界时分别截取对应位宽的低位，否则按各自的整数范围饱和。复位或 `i_clear` 清零输出；`i_en=0` 时保持寄存值。

## `vec_requant` 主动窄 Fetch 与多客户端复用

源码：[`rtl/npu/writeback/requant/vec_requant.sv`](../../../rtl/npu/writeback/requant/vec_requant.sv)。模块将阵列宽度 `VLEN`（默认 16）与内部量化通道数 `p_compute_lanes`（`npu_top` 默认收敛至 4 通道，模块头默认 8 通道，支持 4/8 通道参数化）解耦，支持逐张量与逐通道参数，并按配置产生 S8 与可选 S16 窄流输出。

1. **主动窄 Fetch 协议与两级输入寄存**：模块通过 `o_fetch_req`、`o_fetch_row_sel`、`o_fetch_batch_sel`、`o_fetch_row_done` 与 `o_fetch_tile_done` 主动向 `ps_result_ring_bridge` 拉取每拍 `p_compute_lanes` 路 32 位累加值。在 `o_fetch_req && i_fetch_grant` 边沿锁存响应对齐参数与掩码，到达的 `i_fetch_rsp_data` 先写入两项全寄存输入缓冲（`in_buf_*_q` 与 `skid_*_q`），消除 BRAM 读口到乘法器的组合直连。
2. **下游反压冻结**：全局推进条件为 `pipe_advance = !o_out_valid || i_out_ready`。下游 `requant_to_oa_packer` 拉低 `i_out_ready` 时，七级量化通道与共享边带移位链同拍冻结，已在途的 1 拍响应由 `skid_*_q` 吸收并立即暂停 `o_fetch_req`。
3. **五类互斥客户端复用**：
   - 矩阵 GEMM/Conv2D（WS 与 IS 模式）：经 `ps_result_ring_bridge` 主动拉取，IS 模式使用 `p_compute_lanes` 组同步读参数 bank（`u_is_mul`/`u_is_amt`）。
   - VCE 深度可分离卷积（DW）`DW_CONV_2D` 与 Phase 1-B 4 通道倒数 `AVGPOOL_S8`：经 `ps_result_ring_bridge` 两项直通队列主动拉取，参数经 `i_dw_param_we` 直装双槽参数表（槽 0 复用 `ws_mul_q/ws_amt_q`，槽 1 使用 `dw_mul_slot1_q/dw_amt_slot1_q`）。
   - S16 深度卷积标量宽模式（`i_s16_req_*` / `o_s16_rsp_*`）：独占通道 0，接收 64 位累加值与 Q15 系数。
   - VCE 标量旁路（`i_vec_scalar_*` / `o_vec_scalar_*`）：独占通道 0，服务于串行平均池化、Softmax 与零阶更新 `zo_upd`（含 8 位随机舍入 `i_vec_scalar_sr_en`）。
   - 并行 `ADD_S8`/`ADD_S16` 与 F1-A 写回融合（`i_vec_add_*` / `o_vec_add_rounded`）：占用全部 `p_compute_lanes` 通道执行三阶段 `S0/S1/S2` 量化计算。
4. **面积与控制集瘦身（提交 `c1a7397f`）**：
   - `vec_requant.sv` 将纯配置载荷寄存器、DMA 参数装载地址/计数器、分块坐标及 `rsp_ws_mul_q`/`rsp_ws_amt_q` 移出异步复位块；边带移位链（`pipe_s16_q`、`pipe_row_last_q`、`pipe_is_dw_q`、`pipe_dw_tag_q`、`pipe_mask_q`）与 `requant_compute_lane.sv` 中的 `lane_enable_q`/`s8_q`/`s16_q` 去除异步复位，自动映射为 `SRL16E` 并削减 `FDCE` 扇出。
   - 当 `VLEN == 2 * p_compute_lanes` 时启用 2-bank 专用参数选择 `g_rsp_ws_2bank`，消除宽索引多路器。
   - `requant_shared_multiplier.sv` 对标准通道（`p_enable_wide == 0`）采用 32/16 进位选择加法器（`g_cpa_32_16`，8 个 `CARRY4`，深度不超过 12），仅宽模式 Lane 0（`p_enable_wide == 1`）保留 16/16/16 进位选择（`g_cpa_16x3`，4 个 `CARRY4`，深度不超过 10）。

![ps_result_ring_bridge 主动窄 Fetch、下游反压冻结与 F1-A 分块暂停时序](../../figures/timing_ps_bridge_backpressure.png)

### 计算通道暂停示例

![量化通道使能暂停时序](../figures/writeback/requant-enable-stall.png)

图示 `requant_compute_lane` 的 `i_en` 暂停两拍，假定流水初始为空且 `i_clear` 保持无效。输入在刻度 2 的上升沿采样，第七个使能边沿为刻度 10，随后 `o_valid` 有效。[WaveJSON 源文件](../figures/writeback/requant-enable-stall.json5) · [SVG](../figures/writeback/requant-enable-stall.svg) · [离线交互页面](../figures/writeback/requant-enable-stall.html)。

## 量化运算组件

| 模块及源码 | 接口、功能与周期 |
|---|---|
| [`requant_pkg`](../../../rtl/npu/writeback/requant/requant_pkg.sv) | 定义 `REQUANT_LATENCY = 7`。`requant_prepare_multiplier(value, use_s16)` 对 S16 乘数执行向最近偶数舍入（Round-to-Nearest-Even）与正向饱和；`requant_prepare_amount(value, use_s16)` 计算带范围处理的右移位宽。 |
| [`requant_compute_lane`](../../../rtl/npu/writeback/requant/requant_compute_lane.sv) | 单通道 7 级量化流水线；支持 `p_enable_wide`（Lane 0 64 位宽输入与范围检查）、`p_external_bounds`（外部共享偏移与边界移位链）及 `p_enable_scalar_bypass`（Lane 0 标量旁路、8 位随机舍入与 3:2 CSA 12/12/11 并行限幅 `g_scalar_clamp_csa`）。 |
| [`requant_shared_multiplier`](../../../rtl/npu/writeback/requant/requant_shared_multiplier.sv) | 3 级四路 16 位部分积乘法器（3:2 CSA + 标准通道 32/16 CPA 或 Lane 0 16/16/16 CPA），输出 64 位有符号完整乘积。 |
| [`requant_shift_pipeline`](../../../rtl/npu/writeback/requant/requant_shift_pipeline.sv) | 2 级粗（32/16/8 位）与细（4/2/1 位）算术右移流水线，输出 34 位有符号商 `o_quotient` 与最近偶数（或随机舍入）增量 `o_increment`。 |
| [`requant_round_add`](../../../rtl/npu/writeback/writeback_helpers.sv) | 组合计算 `i_a + i_b + i_increment`，输出定宽 `o_sum`，用于量化商、输出零点与舍入位求和。 |
| [`ps_result_ring_bridge`](../../../rtl/npu/writeback/ps_result_ring_bridge.sv) | 共享部分和（PS）SRAM 4-bank 环形结果池与 DW 两项直通队列；提交 `c70e4e3f` 瘦身后 LUT6 由 `1,207` 降至 `815`（`-32.5%`）、MUXF7 由 `28` 降至 `14`、`max_lvl` 由 `11` 降至 `8`。 |

## 模块端口表

位宽保留 RTL 的参数表达式；`signed` 表示有符号元素，非打包数组维度列于元素位宽之后。

<!-- writeback-ports-begin -->

### `vec_requant` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 量化计算与参数装载的工作时钟 |
| `rst_n` | 输入 | `1 位` | 低有效异步复位 |
| `init_cfg` | 输入 | `1 位` | 保存量化配置并初始化参数与计算状态 |
| `cfg_per_channel` | 输入 | `1 位` | 启用逐通道乘数和移位参数 |
| `cfg_dataflow_mode` | 输入 | `1 位` | 量化参数排列方式，1 表示输入驻留（IS） |
| `cfg_s16` | 输入 | `1 位` | 启用 16 位量化输出 |
| `activation_min_in` | 输入 | `signed [31:0]` | 量化结果的有符号激活下限 |
| `activation_max_in` | 输入 | `signed [31:0]` | 量化结果的有符号激活上限 |
| `dst_offset_in` | 输入 | `signed [31:0]` | 量化结果的输出零点偏移 |
| `multiplier_in` | 输入 | `signed [31:0]` | 逐张量量化乘数或逐通道乘数表首地址 |
| `shift_in` | 输入 | `signed [31:0]` | 逐张量量化移位量或逐通道移位表首地址 |
| `k` | 输入 | `[31:0]` | 输出矩阵行数 |
| `m` | 输入 | `[31:0]` | 输出矩阵列数 |
| `ia_reuse_num_in` | 输入 | `[31:0]` | 输出行分块按输入复用组推进的次数 |
| `load_quant_req` | 输出 | `1 位` | 请求逐通道量化参数装载 DMA 资源 |
| `load_quant_granted` | 输入 | `1 位` | 参数装载 DMA 请求已获授予 |
| `quant_params_valid` | 输出 | `1 位` | 当前所需逐通道量化参数已准备完成 |
| `dma_start` | 输出 | `1 位` | 启动当前量化参数 DMA 读取 |
| `dma_base_addr` | 输出 | `[REG_WIDTH-1:0]` | 当前乘数表或移位表的读取字节地址 |
| `dma_burst_len_m1` | 输出 | `[7:0]` | 当前参数 DMA 传输拍数减一 |
| `dma_raw_data` | 输入 | `[BUS_WIDTH-1:0]` | DMA 返回的原始量化参数数据拍 |
| `dma_raw_valid` | 输入 | `1 位` | DMA 返回的参数数据拍有效 |
| `i_fetch_avail` | 输入 | `1 位` | `ps_result_ring_bridge` 指示存在可读累加数据 |
| `i_fetch_is_dw` | 输入 | `1 位` | 当前可读数据来自 VCE DW / 4 通道 AvgPool 队列 |
| `i_fetch_dw_count` | 输入 | `[4:0]` | 当前 VCE 队列项的有效通道数 |
| `o_fetch_req` | 输出 | `1 位` | 主动窄 Fetch 读取请求 |
| `o_fetch_row_sel` | 输出 | `[3:0]` | 当前请求的行内偏移选择 |
| `o_fetch_batch_sel` | 输出 | `[1:0]` | 当前请求的 `p_compute_lanes` 批次选择 |
| `o_fetch_row_done` | 输出 | `1 位` | 本拍 Fetch 为当前行的最后一个批次 |
| `o_fetch_tile_done` | 输出 | `1 位` | 本拍 Fetch 为当前分块的最后一个批次 |
| `o_pipe_busy` | 输出 | `1 位` | 指示输入缓冲或七级量化流水线存在在途数据 |
| `i_fetch_grant` | 输入 | `1 位` | 桥接器已接收本拍 Fetch 请求 |
| `i_fetch_rsp_valid` | 输入 | `1 位` | 1 拍后返回的 Fetch 读响应数据有效 |
| `i_fetch_rsp_data` | 输入 | `signed [31:0] [p_compute_lanes]` | 1 拍后返回的 `p_compute_lanes` 路 32 位累加值 |
| `i_fetch_rsp_is_dw` | 输入 | `1 位` | 当前响应数据属于 VCE 直通队列 |
| `i_dw_meta_tag` | 输入 | `1 位` | 与响应对齐的 VCE 请求槽位标签 |
| `i_dw_meta_mask` | 输入 | `[p_compute_lanes-1:0]` | 与响应对齐的 VCE 有效通道掩码 |
| `i_dw_meta_offset` | 输入 | `signed [31:0]` | 与响应对齐的 VCE 输出零点 |
| `i_dw_meta_min` | 输入 | `signed [31:0]` | 与响应对齐的 VCE 激活下限 |
| `i_dw_meta_max` | 输入 | `signed [31:0]` | 与响应对齐的 VCE 激活上限 |
| `i_dw_param_we` | 输入 | `1 位` | VCE 逐通道参数直装写使能 |
| `i_dw_param_wr_slot` | 输入 | `1 位` | VCE 参数直装目标槽位（0 或 1） |
| `i_dw_param_rd_slot` | 输入 | `1 位` | VCE 参数读取槽位（0 或 1） |
| `i_dw_param_mul` | 输入 | `signed [31:0] [VLEN]` | VCE 逐通道 Q31 乘数数组 |
| `i_dw_param_right` | 输入 | `[5:0] [VLEN]` | VCE 逐通道右移位宽数组 |
| `i_dw_enable` | 输入 | `1 位` | 向量引擎激活标志 |
| `i_s16_req_valid` | 输入 | `1 位` | S16 标量宽模式量化请求有效 |
| `i_s16_flush` | 输入 | `1 位` | 清空 S16 标量宽模式在途状态 |
| `o_s16_req_ready` | 输出 | `1 位` | Lane 0 可接收 S16 标量宽模式请求 |
| `o_s16_idle` | 输出 | `1 位` | S16 标量宽模式流水线空闲 |
| `i_s16_req_tag` | 输入 | `[4:0]` | S16 请求标签 |
| `i_s16_req_value` | 输入 | `signed [63:0]` | S16 64 位有符号累加值 |
| `i_s16_req_multiplier` | 输入 | `signed [31:0]` | S16 Q31/Q15 乘数 |
| `i_s16_req_shift` | 输入 | `signed [6:0]` | S16 移位指数 |
| `i_s16_req_minimum` | 输入 | `signed [15:0]` | S16 激活下限 |
| `i_s16_req_maximum` | 输入 | `signed [15:0]` | S16 激活上限 |
| `o_s16_rsp_valid` | 输出 | `1 位` | S16 标量宽模式响应有效 |
| `i_s16_rsp_ready` | 输入 | `1 位` | 下游可接收 S16 响应 |
| `o_s16_rsp_tag` | 输出 | `[4:0]` | S16 响应标签 |
| `o_s16_rsp_data` | 输出 | `signed [15:0]` | S16 裁剪结果 |
| `o_s16_rsp_error` | 输出 | `1 位` | S16 范围合法性错误标志 |
| `i_vec_scalar_en` | 输入 | `1 位` | VCE Lane 0 标量旁路使能 |
| `i_vec_scalar_shift_only` | 输入 | `1 位` | 标量旁路纯移位模式标志 |
| `i_vec_scalar_value` | 输入 | `signed [31:0]` | 标量旁路 32 位输入值 |
| `i_vec_scalar_multiplier` | 输入 | `signed [31:0]` | 标量旁路 32 位乘数 |
| `i_vec_scalar_shift` | 输入 | `[5:0]` | 标量旁路右移位数 |
| `i_vec_scalar_sr_en` | 输入 | `1 位` | 标量旁路 8 位随机舍入使能 |
| `i_vec_scalar_sr_rand8` | 输入 | `[7:0]` | 标量旁路 8 位随机舍入字节 |
| `i_vec_scalar_offset` | 输入 | `signed [31:0]` | 标量旁路输出零点 |
| `i_vec_scalar_min` | 输入 | `signed [31:0]` | 标量旁路激活下限 |
| `i_vec_scalar_max` | 输入 | `signed [31:0]` | 标量旁路激活上限 |
| `o_vec_scalar_product` | 输出 | `signed [63:0]` | 标量旁路 64 位乘法抽头输出 |
| `o_vec_scalar_floor_s8` | 输出 | `signed [7:0]` | 纯移位向下取整 8 位结果 |
| `o_vec_scalar_shift_rounded_s8` | 输出 | `signed [7:0]` | 纯移位舍入 8 位结果 |
| `o_vec_scalar_clamped_s8` | 输出 | `signed [7:0]` | 标量旁路并行限幅 8 位结果 |
| `i_vec_add_en` | 输入 | `1 位` | 并行 `ADD_S8`/`ADD_S16` 与 F1-A 复用使能 |
| `i_vec_add_valid` | 输入 | `1 位` | 并行加法输入拍有效 |
| `i_vec_add_s16` | 输入 | `1 位` | 并行加法 16 位模式标志 |
| `i_vec_add_value` | 输入 | `signed [31:0] [p_compute_lanes]` | 并行加法各通道 32 位输入值 |
| `i_vec_add_multiplier` | 输入 | `signed [31:0]` | 并行加法共享 Q31 乘数 |
| `i_vec_add_shift` | 输入 | `[5:0]` | 并行加法共享右移位宽 |
| `i_vec_add_offset` | 输入 | `signed [31:0]` | 并行加法输出零点 |
| `i_vec_add_min` | 输入 | `signed [31:0]` | 并行加法激活下限 |
| `i_vec_add_max` | 输入 | `signed [31:0]` | 并行加法激活上限 |
| `o_vec_add_rounded` | 输出 | `signed [31:0] [p_compute_lanes]` | 第 6 拍导出的各通道 32 位舍入中间结果 |
| `o_out_valid` | 输出 | `1 位` | 下游窄流量化输出有效 |
| `i_out_ready` | 输入 | `1 位` | 下游 `requant_to_oa_packer` 接收就绪 |
| `o_out_s8` | 输出 | `signed [7:0] [p_compute_lanes]` | 裁剪后的 `p_compute_lanes` 路 S8 结果 |
| `o_out_s16` | 输出 | `signed [15:0] [p_compute_lanes]` | 裁剪后的 `p_compute_lanes` 路 S16 结果 |
| `o_out_mask` | 输出 | `[p_compute_lanes-1:0]` | 本拍各输出通道的有效掩码 |
| `o_out_s16_mode` | 输出 | `1 位` | 本拍输出为 S16 格式 |
| `o_out_row_last` | 输出 | `1 位` | 本拍为当前行的最后一批输出 |
| `o_out_is_dw` | 输出 | `1 位` | 本拍输出属于 VCE DW / AvgPool 路径 |
| `o_out_dw_tag` | 输出 | `1 位` | 本拍输出对应的 VCE 槽位标签 |
| `o_out_half_lanes` | 输出 | `1 位` | 指示本拍仅低半数通道有效 |

### `requant_compute_lane` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 工作时钟 |
| `rst_n` | 输入 | `1 位` | 低有效异步复位 |
| `i_en` | 输入 | `1 位` | 推进本通道量化流水寄存器 |
| `i_clear` | 输入 | `1 位` | 同步清除当前量化流水有效状态 |
| `i_valid` | 输入 | `1 位` | 当前输入待量化累加结果有效 |
| `i_lane_enable` | 输入 | `1 位` | 当前通道参与本次量化运算 |
| `i_value` | 输入 | `signed [31:0]` | 32 位有符号累加值 |
| `i_wide_mode` | 输入 | `1 位` | 宽输入模式选择（1 表示 NMSIS 64 位累加值与 Q15 系数） |
| `i_wide_value` | 输入 | `signed [63:0]` | NMSIS 宽模式 64 位有符号累加值 |
| `i_wide_shift` | 输入 | `signed [6:0]` | NMSIS 量化位移（用于范围合法性检查） |
| `i_multiplier` | 输入 | `signed [31:0]` | 32 位有符号量化乘数 |
| `i_amount` | 输入 | `[6:0]` | 乘积的总算术右移位数 |
| `i_s16` | 输入 | `1 位` | 16 位输出格式选择 |
| `i_dst_offset` | 输入 | `signed [31:0]` | 输出零点偏移 |
| `i_activation_min` | 输入 | `signed [31:0]` | 激活下限 |
| `i_activation_max` | 输入 | `signed [31:0]` | 激活上限 |
| `o_valid` | 输出 | `1 位` | 量化流水输出有效 |
| `o_wide_error` | 输出 | `1 位` | NMSIS 宽模式范围无效错误标志 |
| `o_s8` | 输出 | `signed [7:0]` | 裁剪后的 8 位有符号结果 |
| `o_s16` | 输出 | `signed [15:0]` | 裁剪后的 16 位有符号结果 |
| `i_scalar_bypass_en` | 输入 | `1 位` | 标量旁路使能（仅 `p_enable_scalar_bypass=1`） |
| `i_scalar_shift_only` | 输入 | `1 位` | 标量旁路纯移位模式 |
| `i_scalar_shift_val` | 输入 | `signed [31:0]` | 标量旁路纯移位输入值 |
| `i_scalar_sr_en` | 输入 | `1 位` | 8 位随机舍入使能 |
| `i_scalar_sr_rand8` | 输入 | `[7:0]` | 8 位随机舍入字节 |
| `i_scalar_offset` | 输入 | `signed [31:0]` | 标量旁路输出零点 |
| `i_scalar_min` | 输入 | `signed [31:0]` | 标量旁路激活下限 |
| `i_scalar_max` | 输入 | `signed [31:0]` | 标量旁路激活上限 |
| `o_scalar_product` | 输出 | `signed [63:0]` | 标量旁路 64 位乘积抽头 |
| `o_rounded` | 输出 | `signed [31:0]` | 第 6 拍寄存的 32 位舍入结果 |
| `o_scalar_floor_s8` | 输出 | `signed [7:0]` | 标量旁路向下取整 8 位结果 |
| `o_scalar_shift_rounded_s8` | 输出 | `signed [7:0]` | 标量旁路移位舍入 8 位结果 |
| `o_scalar_clamped_s8` | 输出 | `signed [7:0]` | 标量旁路限幅 8 位结果 |

### `requant_shared_multiplier` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 工作时钟 |
| `i_en` | 输入 | `1 位` | 流水线推进使能 |
| `i_wide_mode` | 输入 | `1 位` | 宽输入模式选择（1 表示 48×16 宽乘法） |
| `i_value` | 输入 | `signed [31:0]` | 常规 Q31 模式 32 位有符号累加值 |
| `i_wide_value` | 输入 | `signed [63:0]` | 宽模式 64 位有符号累加值 |
| `i_multiplier` | 输入 | `signed [31:0]` | 32 位有符号量化乘数 |
| `o_product` | 输出 | `signed [63:0]` | 3 级流水寄存后的 64 位有符号完整乘积 |

### `requant_shift_pipeline` 与 `requant_round_add` 端口

| 模块 | 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|---|
| `requant_shift_pipeline` | `clk` / `i_en` | 输入 | `1 位` | 工作时钟与两级右移流水推进使能 |
| `requant_shift_pipeline` | `i_product` | 输入 | `signed [63:0]` | 待舍入的 64 位有符号乘积 |
| `requant_shift_pipeline` | `i_amount` | 输入 | `[6:0]` | 总算术右移位数 |
| `requant_shift_pipeline` | `o_quotient` | 输出 | `signed [33:0]` | 右移后保留的 34 位有符号商 |
| `requant_shift_pipeline` | `o_increment` | 输出 | `1 位` | 最近偶数（或随机舍入）进位增量 |
| `requant_round_add` | `i_a` / `i_b` | 输入 | `[p_width-1:0]` | 量化商与输出零点偏移的有符号扩展值 |
| `requant_round_add` | `i_increment` | 输入 | `1 位` | 1 位舍入增量 |
| `requant_round_add` | `o_sum` | 输出 | `[p_width-1:0]` | 定宽求和结果 |

<!-- writeback-ports-end -->
