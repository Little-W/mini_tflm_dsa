# 输入激活加载器

![输入激活加载器实例连接](../figures/loaders/ia-instances.png)

可编辑图源：[ia-instances.drawio](../figures/loaders/ia-instances.drawio)。输入激活加载器顶层模块 `ia_loader` 将控制器输出的启动信号以及槽位范围信号寄存一级之后送入缓存管理器，槽位范围由基址信号与槽位掩码共同计算得到。

## 模块功能与子模块组成

输入激活加载器 `ia_loader` 根据输入矩阵尺寸与复用分组参数生成输入分块装载请求，管理缓存槽位状态、已完成分块标签以及后台预取流程，并向脉动计算阵列连续输出完整的输入激活（IA）行。模块内部实例化三个主要子模块：

1. 控制器 `u_ctrl`（模块名 `ia_loader_ctrl`）：负责外层 L2 分组、内层 L1 分组、权重复用次数以及输入复用次数的多级循环遍历，并调度分块装载请求与发送许可。
2. 缓存管理器 `u_cache_mgr`（模块名 `ia_loader_cache_mgr`）：负责排列外部 DMA 返回的字节通道数据，驱动外部共享存储器的读写端口，并在发送阶段将完整输入激活行连续读出至脉动计算阵列。物理存储阵列位于加载器外部。
3. 坐标候选提示器 `u_coord_candidate`（模块名 `ia_candidate_hint`）：负责提前推测下一待装载分块的二维坐标 `(p0, q0)` 并输出候选提示接口 `o_coord_hint_*`，同时在正式请求确认后绑定 `o_coord_final_*`，用于辅助卷积图像展开前端提前解析地址。

在矩阵引擎实例 `npu_matrix_engine.u_ia_loader` 中，参数 `ORDERED_JOB`、`p_register_dma_request` 与 `p_dma_source_layout` 均设置为 `1`，共享写入级的开启状态由顶层参数决定。帧模式接口同时提供坐标基址、槽位基址、缓存保留控制以及预取控制。顶层状态机采用顺序编码（`(* fsm_encoding = "sequential" *)`），包含 `IDLE (2'b00)`、`INIT (2'b11)` 与 `RUN (2'b01)` 三个状态。

## 主要接口说明

各端口的方向、位宽以及功能定义见 [ia_loader 完整端口表](ia-ports.md#ia_loader)。

## 面积与控制逻辑瘦身设计

结合当前寄存器传输级源代码，`ia_loader`、`ia_loader_ctrl` 与 `ia_loader_cache_mgr` 在寄存器开销、组合逻辑深度以及扇出控制方面包含以下六项结构瘦身机制：

1. **动态预取描述符精简（`prefetch_dyn_descriptor_t`）**：顶层后台预取寄存器仅保存随分块变化的动态字段（`base_addr`、`rows`、`cols`、`p0`、`q0`、`burst` 与 `slot`），静态任务参数直接复用当前配置寄存器 `cfg_*`，相比保存完整描述符减少约 232 个触发器。
2. **数据路径计数器去异步复位与位宽收窄**：在 `ia_loader_ctrl` 中，数据路径寄存器与循环计数器（`w_cur_r`、`l2_group_last_idx`、`l2_row_base`、`tl_*_r`、`load_ia_cursor`、`wr_slot_ptr`、`slot_rows_reg`、`l2_idx`、`l1_idx`、`w_cnt`、`ia_idx` 以及 `ps_frame_rows_q`）均移除了异步复位端，仅在状态机寄存器与控制标志位（`state`、`ia_data_valid_int`、`blk_valid`、`blk_busy`、`prefetch_active`、`in_l1_output`、`load_ia_req_int`、`send_group_ready_r`、`bias_switch_int`、`tl_start_r` 与 `request_unchanged_r`）上保留异步低有效复位。同时，分块计数位宽收窄为 `LOAD_CNT_W = $clog2(SLOT_BLOCKS + 1)`，用于 `ia_idx`、`load_ia_cursor`、`load_tiles_done`、`pf_r_target` 与 `load_r_target`；权重循环计数位宽收窄为 `W_CNT_W = $clog2(PS_FRAME_COUNT) + 1`，用于 `w_cnt` 与 `w_cur_r`。
3. **纯移位相加步长计算（`ia_row_step_register`）**：`ia_loader_ctrl` 将分块步长与分组步长的乘数计算限定在支持的复用因子集合 `{1, 2, 4, 8, 16, 25, 32, 64}` 内，其中 25 倍采用 `(x << 4) + (x << 3) + x` 实现，其余 2 的幂次采用左移实现，省去 2 个 DSP48E1 乘法器模块。
4. **无进位保留加法坐标比对与零组合延迟输出**：`ia_loader_ctrl` 在生成分支 `g_request_q0_match` 中使用无进位保留加法恒等式 `(a + b) == c (mod 2^W) <=> &(csa_s ^ csa_c)` 判定 `request_q0_matches`，消除长进位链。部分和（PS）帧行数寄存器 `ps_frame_rows_q` 与 `is_last_l2_group` 在同一时钟沿预先更新，直接提供零组合逻辑延迟的输出。
5. **拆分标签比对与请求未变快路径**：在非有序模式（`ORDERED_JOB == 0`）下，顶层通过 `g_split_tag_match` 将缓存标签比对拆分为并行子段比较，并结合 `request_unchanged_r` 标志在请求参数未变化时直接复用已有判定结果，缩短关键路径。
6. **紧凑格式严格编译门控与有效通道写寄存**：在 `ia_loader_cache_mgr` 中，紧凑格式使能条件 `p_compact_supported` 严格限定为 `COMPACT_S8 != 0 && DATA_WIDTH == 16`，关闭时由综合工具移除全部字节偏移恢复加法与移位逻辑；写入寄存级 `g_port_write_stage` 仅对实际有效通道数 `INPUT_LANES = min(DMA_LANES, 16)` 布置寄存器，消除高位冗余触发器；读出地址路径 `g_read_register` 采用原生加法器替代旧版阴影前缀加法器。

## 工作行为与时序流程

1. 加载器处于空闲状态时，外部接口通过 `init_cfg` 脉冲写入本次任务的矩阵维度、基址与步长参数，模块内部随后在初始化拍计算分块数量与尾部边界。紧凑格式配置 `cfg_compact` 仅在 `p_compact_supported` 为真且零点偏移量位于 `-127` 至 `128` 之间时生效；生效时输入数据按单字节存入外部存储器，读出阶段自动恢复偏移量。
2. 当控制器存在待装载的输入分块时，控制器持续拉高 `load_ia_req`。在 `load_ia_granted` 有效且目标槽位空闲的时钟上升沿，加载器登记当前请求。当前配置下外部请求经过一级寄存，仲裁授予信号必须与已登记的请求同时有效才能触发装载。若缓存标签命中，加载器直接完成本次分块需求而不发起总线读取；若标签未命中，顶层通过 `ext_dma_start` 向共享读 DMA 发起外部读取，并在整块传输完成后更新可复用标签。
3. 当脉动阵列侧发出 `send_ia_trigger` 且加载器输出 `ia_data_valid` 为高电平时，整组发送流程启动。顶层将 `cache_l1_start` 以及槽位范围信号寄存一级之后送入 `u_cache_mgr`。缓存管理器连续读出每个槽位的有效行，并保持 `ia_row_valid` 与行数据 `ia_out`、首行初始化标志以及末行累加标志在节拍上严格对齐。`ia_tile_start` 在对应首个有效行出现之前提前 2 个时钟周期拉高。支持紧凑格式时读出控制标志经过 3 级寄存（`p_read_stages = 3`），否则经过 2 级寄存（`p_read_stages = 2`）。输出端口不设逐行反压信号 `ready`。
4. 外部拉高 `cache_flush` 时，加载器清除全部缓存标签与后台预取上下文。在运行过程中若已发起后台预取，上层切换新任务配置前必须等待 `prefetch_idle` 拉高。后台预取的开启同时受限于缓存保留策略、矩阵维度、分组大小以及可用槽位容量。

### 控制器装载请求时序

![输入装载请求时序](../figures/loaders/ia_request_timing.png)

可编辑图源：[WaveJSON 源文件](../figures/loaders/ia_request_timing.json5) · [SVG](../figures/loaders/ia_request_timing.svg)。

该波形对应 `ia_loader_ctrl` 内部控制接口，每个刻度代表相邻时钟上升沿之间的一个时钟周期。在第 4 个刻度的时钟上升沿，条件 `load_issue = can_start_load && load_ia_req && load_ia_granted && !tl_start` 成立，控制器在随后的一个时钟周期内输出高电平脉冲 `tl_start`。图中的仲裁等待周期数仅为示例，内部信号 `load_ia_req` 在后续分块全部完成之前可以保持有效。输入信号 `load_ia_granted` 由顶层缓存命中逻辑与外部 DMA 仲裁结果共同驱动。

## 内部组成模块清单

顶层文件 `ia_loader.sv` 合并了 8 个辅助子模块与坐标候选提示模块 `ia_candidate_hint`，`ia_loader_ctrl.sv` 内部合并了步长寄存模块 `ia_row_step_register`，旧版独立的 `ia_buffer_wrapper` 未被实例化。各内部模块的端口与行为如下表所示：

| 模块名称 | 主要输入与输出信号 | 功能行为与时序特征 |
| :--- | :--- | :--- |
| `ia_loader_ctrl` | 输入配置参数、`load_ia_granted`、`tl_tile_done`、`cache_tile_done`、`cache_l1_done`；输出 `tl_*`、`cache_l1_*`、`ia_data_valid` 与帧状态 | 执行五态控制（`S_IDLE`、`S_INIT`、`S_LOAD`、`S_SEND`、`S_DONE`），遍历 L2、L1、权重与输入复用计数，管理槽位有效与占用标志，支持预取与发送并行重叠。 |
| `ia_loader_cache_mgr` | 输入 DMA 写口 `wr_*`、`l1_*`、槽位行数、外部 SRAM 读数据；输出 SRAM 读写命令、`ia_out` 与完成标记 | 排列有效通道数据与字节掩码，按连续地址读出整行并对齐有效、初始化与结束标志；读出标志流水深度随 `p_compact_supported` 取 3 级或 2 级。 |
| `ia_candidate_hint` | 输入当前与下一分块坐标基础参数；输出 `o_coord_hint_*`、`o_coord_final_*` | 推测下一待装载分块的 `(p0, q0)` 坐标供卷积展开前端预解析，并在正式请求握手时绑定最终坐标描述符。 |
| `ia_row_step_register` | 输入 `i_enable`、`i_tile_packed`、`i_use_16bits`、`i_reuse_num`、`i_row_stride`、`i_packed_tiles`；输出 `o_tile_step`、`o_group_step` | 在使能时钟沿寄存分块步长与分组步长，采用纯移位相加电路支持 1、2、4、8、16、25、32、64 倍复用，其余数值默认按 1 倍处理。 |
| `ia_address_add` | 输入 `i_base`、`i_step`；输出 `o_address` | 组合逻辑计算定宽模地址加法。 |
| `ia_burst_decrement` | 输入 `i_beats`；输出 `o_length` | 组合逻辑计算传输拍数减 1 并截取低 8 位作为 AXI 突发长度编码。 |
| `ia_completion_select` | 输入 `i_events`、`i_ready`；输出 `o_ready` | 按分块退休与完成事件多路选择预先计算好的就绪结果。 |
| `ia_data_ready_select` | 输入 `i_eligible`、`i_clear_output`、`i_output_active`、`i_send_trigger`、`i_current_valid`、`i_output_done`；输出 `o_data_valid` | 按清除、启动、完成的固定优先级组合生成整组发送许可信号。 |
| `ia_ordered_coordinate` | 输入当前与下一 `p/q` 基址、偏移、`i_update`、`i_p_target`；输出 `o_p_match`、`o_update_match` | 纯组合逻辑比较有序模式下的当前 P 坐标以及配置更新前后的 P、Q 分块位置。 |
| `ia_ordered_coordinate_equal` | 输入 `i_a`、`i_b`、`i_target`；输出 `o_equal` | 比较定宽坐标和去除低位索引后的高位分块编号。 |
| `ia_ordered_coordinate_same` | 输入 `i_base_a`、`i_base_b`、`i_offset`；输出 `o_equal` | 判定两个基址加上相同偏移后是否落入同一分块。 |
| `ia_ordered_coordinate_update` | 输入 `i_update`、`i_base`、`i_next_base`、`i_offset`；输出 `o_equal` | 判定配置更新前后是否仍指向同一分块；未发生配置更新时输出恒为有效。 |

## 控制器状态转换与缓存行读取条件

下图展示 `ia_loader_ctrl` 五态状态机的主要状态转换关系。处于 `S_LOAD` 状态时，分块装载流程与整组发送流程可以并行推进；处于 `S_SEND` 状态且转换条件均不满足时，状态机维持当前状态。

![ia_loader_ctrl 状态转换](../figures/loaders/ia_ctrl-flow.png)

可编辑图源：[ia_ctrl-flow.drawio](../figures/loaders/ia_ctrl-flow.drawio) · [SVG](../figures/loaders/ia_ctrl-flow.svg)。控制器从 `S_SEND` 返回 `S_LOAD` 的完整判定条件为 `cache_tile_done && !last_send && ia_iter_last && w_iter_last && !(prefetch_active && l1_load_complete)`；若当前分组发送结束且下一分组的后台预取已经完成，控制器保持在 `S_SEND` 状态以继续发送下一分组。

![输入缓存行读取条件](../figures/loaders/ia-cache-read-flow.png)

可编辑图源：[ia-cache-read-flow.drawio](../figures/loaders/ia-cache-read-flow.drawio) · [SVG](../figures/loaders/ia-cache-read-flow.svg)。缓存管理器通过 `start_issue_now = l1_start && !l1_issue_active` 启动新一轮读出，通过 `issue_row_idx_inc_now == issue_rows_now` 判定当前槽位的最后一行。读出地址、行有效标志、首行初始化标志与末行完成标志分别经过寄存流水线，并与外部共享存储器的同步读数据严格对齐；输出完成信号 `tile_done` 与 `l1_done` 均由寄存后的行标志产生。
