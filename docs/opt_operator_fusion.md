# 算子融合与向量加法加速优化设计

本文档阐述本神经网络处理器（NPU）在算子融合与向量加法加速两项微架构优化上的硬件设计、片上共享暂存区驻留机制、软件接口与实测结果。内容涵盖提交 `e6114928` 引入的 F1-A 级联写回融合通路（`Conv2D + ADD_S8` 写回流水融合），以及提交 `c2178e4b`、`e7541ded` 与 `c1a7397f` 实现的逐元素 8 位有符号整数加法突发快速通路（`vector_add_s8_burst`）面积与时序协同优化。

## 一、F1-A 卷积与逐元素加法写回流水融合

### 1.1 残差网络访存瓶颈与写回融合设计动机

在 ResNet-8 等残差卷积神经网络中，每个残差块在主分支的第二次二维卷积（`Conv2D`）计算完成后，都需要将主分支输出张量 $A$ 与跳跃连接传递的残差张量 $B$ 执行逐元素量化加法（`ADD_S8`），再生成当前残差块的输出张量 $O$。在未启用写回融合的独立执行模式下，一次残差汇合必须拆分为两个独立的硬件任务：

1. 主分支卷积任务将长度为 $N$ 字节的中间结果张量 $A$ 经由输出写回单元（`oa_writer`）写入片外主存或片上共享存储区。
2. 独立向量加法任务重新启动数据搬运引擎，从存储区分别读取 $N$ 字节的张量 $A$ 与 $N$ 字节的残差张量 $B$，完成双输入尺度缩放、加法与重量化后，再向存储区写回 $N$ 字节的输出张量 $O$。

在上述两阶段流程中，残差汇合环节共产生 $4N$ 字节的张量级 AXI4 读写流量，其中针对中间张量 $A$ 的一次写入与一次重读共占用 $2N$ 字节带宽，且每次独立向量加法任务均带来额外的寄存器配置与流水线排空开销。

为消除中间张量 $A$ 的片外往返搬运并复用现有硬件资源，设计在提交 `e6114928` 中构建了 F1-A `Conv2D + ADD_S8` 写回流水融合机制。该机制将写回融合模块 `npu_fusion_add` 直接插入到输出打包单元（`requant_to_oa_packer`）与输出写回单元（`oa_writer`）之间，在卷积块完成自身重量化并进入写回流水的时刻，直接完成与预取残差块 $B$ 的融合加法，并将最终结果张量 $O$ 一次性写回存储区。整个融合过程仅需读取 $N$ 字节的残差张量 $B$ 与写出 $N$ 字节的结果张量 $O$，将残差汇合相关的张量级 AXI4 访存总量由 $4N$ 字节压缩至 $2N$ 字节，实现 50% 的残差访存流量削减。同时，该模块直接复用重量化引擎 `vec_requant` 中已有的 4 条量化计算通道以及卷积路径空闲时的深度卷积读取通道（`dw_rd`），不新增任何硬件乘法器与独立 DMA 引擎。

### 1.2 控制寄存器接口与位域定义

F1-A 写回融合机制的控制面由两部分寄存器共同构成：第一部分复用向量加法引擎原有的两个 32 位输入乘法器寄存器（地址 `0x0cc` 与 `0x0d4`），由顶层模块 `npu_axil_top.sv` 直接连接至融合数据通路的 `cfg_fuse_in1_mult` 与 `cfg_fuse_in2_mult` 端口；第二部分在寄存器接口模块 `npu_axil_reg_if.sv` 中新增 5 个连续的 32 位专用融合寄存器（地址 `0x15c` 至 `0x16c`）。各寄存器的地址、属性、复位值与位域编码如下表所示。

| 偏移地址 | 寄存器宏名（RTL / 驱动） | 位域 | 名称 | 读写属性 | 复位值 | 功能说明 |
|---|---|---|---|---|---|---|
| `0x0cc` | `REG_ADD_INPUT1_MULT` / `NPU_REG_VECTOR_ADD_INPUT1_MULT` | `[31:0]` | `fuse_in1_mult` | 读写 | `0x0000_0000` | 复用寄存器，主分支卷积输出张量 $A$ 的 32 位有符号 Q31 量化乘数 `input1_multiplier` |
| `0x0d4` | `REG_ADD_INPUT2_MULT` / `NPU_REG_VECTOR_ADD_INPUT2_MULT` | `[31:0]` | `fuse_in2_mult` | 读写 | `0x0000_0000` | 复用寄存器，残差分支张量 $B$ 的 32 位有符号 Q31 量化乘数 `input2_multiplier` |
| `0x15c` | `REG_FUSE_CTRL` / `NPU_REG_FUSE_CTRL` | `[0]` | `fuse_add_en` | 读写 | `1'b0` | 写回融合使能位；置 `1` 且非向量模式时开启融合，置 `0` 时提供 0 周期组合旁路 |
| `0x15c` | `REG_FUSE_CTRL` / `NPU_REG_FUSE_CTRL` | `[7:1]` | 保留位 | 只读 | `7'd0` | 保留字段，读取恒返回 `0` |
| `0x15c` | `REG_FUSE_CTRL` / `NPU_REG_FUSE_CTRL` | `[15:8]` | `fuse_out_zp` | 读写 | `8'h00` | 融合输出零点偏移 `output_offset`，8 位有符号整数 |
| `0x15c` | `REG_FUSE_CTRL` / `NPU_REG_FUSE_CTRL` | `[23:16]` | `fuse_act_min` | 读写 | `8'h80`（`-128`） | 融合后激活钳位下界 `activation_min`，8 位有符号整数 |
| `0x15c` | `REG_FUSE_CTRL` / `NPU_REG_FUSE_CTRL` | `[31:24]` | `fuse_act_max` | 读写 | `8'h7F`（`+127`） | 融合后激活钳位上界 `activation_max`，8 位有符号整数 |
| `0x160` | `REG_FUSE_RHS_BASE` / `NPU_REG_FUSE_RHS_BASE` | `[31:0]` | `fuse_rhs_base` | 读写 | `0x0000_0000` | 残差张量 $B$ 在系统地址空间中的 32 位字节基地址 `rhs_addr`（支持外部主存或 `0xF000_0000` 片上共享暂存区） |
| `0x164` | `REG_FUSE_ZP` / `NPU_REG_FUSE_ZP` | `[8:0]` | `fuse_in1_zp` | 读写 | `9'sd0` | 主分支输入零点偏移 `input1_offset`（即 $-z_A$），9 位有符号整数，覆盖 `[-128, +128]` |
| `0x164` | `REG_FUSE_ZP` / `NPU_REG_FUSE_ZP` | `[15:9]` | 保留位 | 只读 | `7'd0` | 保留字段，读取恒返回 `0` |
| `0x164` | `REG_FUSE_ZP` / `NPU_REG_FUSE_ZP` | `[24:16]` | `fuse_in2_zp` | 读写 | `9'sd0` | 残差分支输入零点偏移 `input2_offset`（即 $-z_B$），9 位有符号整数，覆盖 `[-128, +128]` |
| `0x164` | `REG_FUSE_ZP` / `NPU_REG_FUSE_ZP` | `[31:25]` | 保留位 | 只读 | `7'd0` | 保留字段，读取恒返回 `0` |
| `0x168` | `REG_FUSE_OUT_MULT` / `NPU_REG_FUSE_OUT_MULT` | `[31:0]` | `fuse_out_mult` | 读写 | `0x0000_0000` | 融合输出阶段的 32 位有符号 Q31 量化乘数 `output_multiplier` |
| `0x16c` | `REG_FUSE_OUT_SHIFT` / `NPU_REG_FUSE_OUT_SHIFT` | `[5:0]` | `fuse_s0_shift` | 读写 | `6'd0` | 主分支缩放阶段右移量 `s0 = (31 - input1_shift - left_shift) & 0x3F`，6 位无符号整数 |
| `0x16c` | `REG_FUSE_OUT_SHIFT` / `NPU_REG_FUSE_OUT_SHIFT` | `[7:6]` | 保留位 | 只读 | `2'd0` | 保留字段，读取恒返回 `0` |
| `0x16c` | `REG_FUSE_OUT_SHIFT` / `NPU_REG_FUSE_OUT_SHIFT` | `[13:8]` | `fuse_s1_shift` | 读写 | `6'd0` | 残差分支缩放阶段右移量 `s1 = (31 - input2_shift - left_shift) & 0x3F`，6 位无符号整数 |
| `0x16c` | `REG_FUSE_OUT_SHIFT` / `NPU_REG_FUSE_OUT_SHIFT` | `[15:14]` | 保留位 | 只读 | `2'd0` | 保留字段，读取恒返回 `0` |
| `0x16c` | `REG_FUSE_OUT_SHIFT` / `NPU_REG_FUSE_OUT_SHIFT` | `[21:16]` | `fuse_s2_shift` | 读写 | `6'd0` | 输出重量化阶段右移量 `s2 = (31 - output_shift) & 0x3F`，6 位无符号整数 |
| `0x16c` | `REG_FUSE_OUT_SHIFT` / `NPU_REG_FUSE_OUT_SHIFT` | `[31:22]` | 保留位 | 只读 | `10'd0` | 保留字段，读取恒返回 `0` |

在软件驱动层面，`drivers/dsa_cmd_stream.h`（第 184 行至第 245 行）为 Plan C 硬件命令流封装了两个内联构建函数：

- **`dsa_cmd_builder_emit_fuse_disable`**：向命令流写入 1 条单寄存器写指令，将 `NPU_REG_FUSE_CTRL`（`0x15c`）清零，用于在融合卷积层结束后关闭写回融合，防止后续普通卷积层误触发残差读取。
- **`dsa_cmd_builder_emit_conv_add_fused`**：以一条原子命令突发（`BURST_NEXT`）打包完整的一层融合卷积任务。该函数先计算突发指令总条数 `burst_cmds = p_conv->register_count + 10 + (has_spatial ? 1 : 0) + mem_policy_cmds`，随后依次发射二维卷积参数、存储分区策略以及上述 7 个融合寄存器（`0x0cc`、`0x0d4`、`0x160`、`0x164`、`0x168`、`0x16c` 与 `0x15c`），并在同一突发末尾写入 `NPU_REG_CTRL` 启动硬件执行。其中，`0x15c` 的打包编码为 `1u | (((uint32_t)(uint8_t)output_offset) << 8) | (((uint32_t)(uint8_t)activation_min) << 16) | (((uint32_t)(uint8_t)activation_max) << 24)`，`0x164` 的打包编码为 `(((uint32_t)input1_offset) & 0x1FFu) | ((((uint32_t)input2_offset) & 0x1FFu) << 16)`，`0x16c` 的打包编码为 `s0 | (s1 << 8) | (s2 << 16)`。

### 1.3 写回流水融合数据通路、协同调度与片上共享暂存区驻留机制

F1-A 写回融合的数据通路集成在 `rtl/npu/top/npu_output_pipeline.sv`、`rtl/npu/writeback/npu_fusion_add.sv` 与 `rtl/npu/writeback/requant/vec_requant.sv` 三个模块之中。整体结构与写回桥交互时序如下图所示。

![F1-A Conv2D 与 ADD_S8 写回融合数据通路](figures/f1a_conv_add_fusion.png)

![统一写回桥、双引擎共享重量化与 F1-A 写回融合架构](figures/ps_bridge_requant_f1a_arch.png)

当使能信号 `fuse_active`（定义为 `i_fuse_add_en` 为 `1` 且 `i_run_vector` 为 `0`）无效时，`npu_fusion_add` 进入 0 周期组合旁路状态，直接将输入侧的 `i_in_valid`、`i_in_data`、`i_in_mask` 透传至输出写回单元，并将 `i_out_ready` 反向透传至打包单元，不向非融合卷积层引入额外延迟。

当 `fuse_active` 有效时，写回融合模块通过两个解耦的状态机与重量化引擎、输出写回单元协同工作：

1. **残差块并行预取状态机（4 状态：`RD_IDLE -> RD_REQ -> RD_WAIT -> RD_DONE`）**：输出写回单元 `oa_writer` 在每个输出块准备就绪时，通过 `o_fuse_tile_ready`、`o_fuse_tile_offset`（当前块基地址相对输出基地址 `cfg_dst_base` 的字节偏移）、`o_fuse_row_stride`、`o_fuse_tile_rows`（最多 16 行）以及 `o_fuse_beats_per_row`（每行 1 拍或 2 拍 64 位数据）向 `npu_fusion_add` 同步块几何信息。融合模块在卷积阵列执行乘加与重量化期间，经由 `npu_top.sv` 中的复用器借用当前空闲的 `dw_rd` 读通道，从 `i_fuse_rhs_base + i_tile_offset` 异步预取残差块 $B$ 至本地缓冲 `buf_b_lo` 与 `buf_b_hi`（总容量 32 拍 × 64 位，即 256 字节）。当 `i_row_stride` 等于单行字节数且 `i_tile_rows > 1` 时，状态机自动置位 `rd_coalesce_q`，将二维分块读取合并为单次连续一维突发读取（`rows = 1`，`burst_len_m1 = total_beats - 1`），进一步降低仲裁与地址拍开销。
2. **片上共享暂存区（`0xF000_0000`）驻留与 `rd_bypass_guard` 协同机制**：当编译器或驱动将残差跳跃分支张量 $B$ 驻留于 64 KiB 片上共享暂存区（地址窗口 `0xF000_0000`）时，配置寄存器 `REG_FUSE_RHS_BASE` 直接填入片上共享暂存区的逻辑地址。`npu_fusion_add` 的 `dw_rd` 预取通道携带 `rd_bypass_guard` 标识，底层统一存储路由识别地址高 4 位为 `0xF` 后自动绕过外部 AXI4 访存范围守卫，直接从片上共享暂存区以低延迟返回残差块 $B$；与此同时，融合输出张量 $O$ 同样可由 `oa_writer` 写回至片上共享暂存区供下一层卷积消费。通过该驻留机制，主分支卷积输出 $A$ 在 `buf_a` 内部原地消化，残差分支 $B$ 与最终输出 $O$ 均驻留片上 SRAM，整条残差汇合链路不产生片外主存读写事务。
3. **主融合调度与量化通道分时复用状态机（5 状态：`ST_WAIT_TILE -> ST_COLLECT -> ST_COMPUTE -> ST_DRAIN -> ST_OUT`）**：
   - 在 `ST_COLLECT` 阶段，`npu_fusion_add` 逐拍接收来自 `requant_to_oa_packer` 的卷积输出块 $A$（最多 32 拍 × 64 位，共 256 字节）与对应字节使能掩码，分别存入 `buf_a_lo`、`buf_a_hi` 与 `buf_mask`。
   - 当重量化引擎 `vec_requant` 发出当前块的最后一次读取脉冲 `i_tile_fetch_last` 时，`npu_fusion_add` 将 `fuse_hold_fetch_q` 置 `1`，临时阻塞 `vec_requant` 启动下一个卷积块的取数请求，保证当前块清空量化流水线后不会产生总线冲突。
   - 当卷积块 $A$ 收集完毕（`collect_full`）、残差块 $B$ 预取完成（`st_rd_q == RD_DONE`）且重量化流水线完全排空（`i_rq_pipe_busy == 0`）后，状态机转入 `ST_COMPUTE`，经由 `npu_output_pipeline.sv` 中的通道复用器接管 `vec_requant` 的 4 条量化计算通道（`i_vec_add_*` 接口）。
   - `ST_COMPUTE` 将当前块按每组 4 个字节（对应 4 条并行通道，即半拍 64 位数据）划分为若干个包含 8 组的子批次（每个子批次处理 32 字节，最多 8 个子批次覆盖 256 字节），在每个子批次内依次完成 3 个计算阶段（`S0`、`S1`、`S2`），并在 `ST_DRAIN` 排空流水线。
   - 在 `ST_OUT` 阶段，融合模块将就地覆写回 `buf_a` 的最终融合结果逐拍送入 `oa_writer` 写回存储区，并在输出结束后清除 `fuse_hold_fetch_q`，放行 `vec_requant` 启动下一卷积块。

![ps_result_ring_bridge 主动窄 Fetch、下游反压冻结与 F1-A 分块暂停时序](figures/timing_ps_bridge_backpressure.png)

### 1.4 双路量化对齐、七级共享量化流水与 ResNet-8 数值演算

在 TensorFlow Lite for Microcontrollers（TFLM）的 INT8 参考实现中，逐元素量化加法 `ADD_S8` 对两路输入 $a, b \in [-128, 127]$ 的数学定义为：

$$x_1 = \operatorname{MultiplyByQuantizedMultiplier}\bigl((a + \text{off}_1) \ll L,\; M_1,\; r_1\bigr)$$

$$x_2 = \operatorname{MultiplyByQuantizedMultiplier}\bigl((b + \text{off}_2) \ll L,\; M_2,\; r_2\bigr)$$

$$y = \operatorname{clamp}\Bigl(\operatorname{MultiplyByQuantizedMultiplier}\bigl(x_1 + x_2,\; M_{\text{out}},\; r_{\text{out}}\bigr) + \text{off}_{\text{out}},\; \text{act}_{\min},\; \text{act}_{\max}\Bigr)$$

其中 $\text{off}_1 = -z_A$ 与 $\text{off}_2 = -z_B$ 为 9 位有符号输入零点偏移（取值范围 $[-128, +128]$），$L$ 为公共左移位宽（典型值为 20），$M_1, M_2, M_{\text{out}}$ 为 Q31 定点乘数，$r_1, r_2, r_{\text{out}}$ 为对应移位参数。

由于 $a + \text{off}_1$ 的数值严格落在 9 位有符号整数范围内（$[-256, +255]$），在 $L \le 22$ 的条件下，先左移 $L$ 位再乘以 Q31 定点乘数并右移 $31 - r_1$ 位，在算术上与直接用 9 位有符号扩展结果乘以同一 Q31 定点乘数再右移 $s_0 = 31 - r_1 - L$ 位完全等价。同理，残差分支与输出阶段的净右移位宽分别为 $s_1 = 31 - r_2 - L$ 与 $s_2 = 31 - r_{\text{out}}$。

硬件实现直接复用 `vec_requant.sv` 中 4 条完全相同的 `requant_compute_lane` 流水线（固定 7 级延迟，`REQUANT_LATENCY = 7`）：

- **第 0 级至第 2 级**：由 `requant_shared_multiplier` 完成 32 位 × 32 位有符号定点乘法，输出 64 位乘积。
- **第 3 级至第 4 级**：由 `requant_shift_pipeline` 执行粗粒度与细粒度算术右移，同时提取保护位与粘滞位，按向最近偶数舍入规则生成舍入增量。
- **第 5 级**：完成 35 位有符号加法 `quotient + offset + increment`，并将结果寄存输出至 `rounded_q`（通过 `o_vec_add_rounded` 端口在第 6 拍延迟处供融合模块采样）。
- **第 6 级**：执行 35 位有符号数与区间 $[\text{act}_{\min}, \text{act}_{\max}]$ 的饱和钳位截断，并将最终 INT8 整数写入 `o_out_s8`（通过 `i_vec_add_s8` 端口在第 7 拍延迟处供融合模块采样）。

在每个 8 组子批次内，`npu_fusion_add` 按以下 3 个阶段分时复用上述 4 条量化通道：

1. **阶段 `S0`（主分支尺度缩放）**：将 4 路输入 $a_k$ 符号扩展并加上 `fuse_in1_zp`，以参数 `(fuse_in1_mult, fuse_s0_shift, offset = 0)` 送入 `vec_requant`；在流水线跟踪位 `pipe_vld_q[6]` 有效时，将 `o_vec_add_rounded` 写入累加缓冲 `buf_acc[lane][slot]`（4 通道 × 8 槽 × 32 位）。
2. **阶段 `S1`（残差分支缩放与累加）**：将 4 路残差 $b_k$ 符号扩展并加上 `fuse_in2_zp`，以参数 `(fuse_in2_mult, fuse_s1_shift, offset = 0)` 送入 `vec_requant`。在延迟拍 `pipe_slot_q[5]` 处提前 1 周期预读 `buf_acc` 至寄存器 `acc_wb_rd_q`，在 `pipe_vld_q[6]` 有效时完成 32 位加法 `acc_wb_rd_q[lane] + i_vec_add_rounded[lane]` 并写回 `buf_acc[lane][slot]`，消除存储读访问与 32 位加法器串联的时序隐患。
3. **阶段 `S2`（输出重量化与饱和写回）**：从 `buf_acc` 读出累加结果，以参数 `(fuse_out_mult, fuse_s2_shift, offset = fuse_out_zp, [fuse_act_min, fuse_act_max])` 送入 `vec_requant`；在 `pipe_vld_q[7]` 有效时，直接将 4 字节打包结果 `i_vec_add_s8` 就地覆写回 `buf_a_lo` 或 `buf_a_hi`，无需额外开辟输出缓冲。

#### ResNet-8 Stage 1 `conv2_add0` 单元素逐步数值算例

以 ResNet-8 Stage 1 残差汇合点 `conv2_add0`（特征图 $32 \times 32 \times 16$，残差张量 $B$ 驻留于片上共享暂存区 `0xF000_4000`）中的 1 个输出通道为例，设 `left_shift = 20`，主分支卷积输出 `a = 42`（`fuse_in1_zp = 128`，`fuse_in1_mult = 0x4000_0000`，`input1_shift = 0`，故 `fuse_s0_shift = 31 - 0 - 20 = 11`），残差分支预取值 `b = -100`（`fuse_in2_zp = 128`，`fuse_in2_mult = 0x6000_0000`，`input2_shift = -1`，故 `fuse_s1_shift = 31 - (-1) - 20 = 12`），输出参数 `fuse_out_mult = 0x5000_0000`，`output_shift = -19`（`fuse_s2_shift = 31 - (-19) = 50`），`fuse_out_zp = -128`，激活区间 `[-128, 127]`：

| 融合阶段 | 硬件动作与输入 | 逐拍定点计算过程 | 寄存结果 |
| --- | --- | --- | --- |
| `ST_COLLECT` / `RD_WAIT` | 收集卷积输出 $A$ 并行经 `dw_rd` 读取片上共享暂存区 `0xF000_4000` 中的残差 $B$ | `buf_a[0] = 42`，`buf_b[0] = -100`（经 `rd_bypass_guard` 直读片上 SRAM） | `buf_a` / `buf_b` 就绪 |
| `ST_COMPUTE` 阶段 `S0` | 输入 `42 + 128 = 170`，乘数 `0x4000_0000`（$2^{30}$），右移 11 位 | $170 \times 2^{30} / 2^{11} = 170 \times 2^{19} = 89{,}128{,}960$（整除，RNE 进位 0） | `buf_acc[0] = 89,128,960` |
| `ST_COMPUTE` 阶段 `S1` | 输入 `-100 + 128 = 28`，乘数 `0x6000_0000`（$3 \times 2^{29}$），右移 12 位，与 `acc_wb_rd_q` 相加 | $28 \times 3 \times 2^{29} / 2^{12} = 84 \times 2^{17} = 11{,}010{,}048$；累加得 $89{,}128{,}960 + 11{,}010{,}048 = 100{,}139{,}008$ | `buf_acc[0] = 100,139,008` |
| `ST_COMPUTE` 阶段 `S2` | 输入 `100,139,008`，乘数 `0x5000_0000`（$5 \times 2^{28}$），右移 50 位，加零点 `-128` 并钳位 | $100{,}139{,}008 \times 5 \times 2^{28} / 2^{50} = 119.375$；RNE 取整为 `119`；加零点得 `119 + (-128) = -9` | 原地覆写 `buf_a[0] = -9`（`0xF7`） |
| `ST_OUT` | `oa_writer` 按 64 位拍写回至片上共享暂存区或主存 | 写入融合结果 `-9` 后清零 `fuse_hold_fetch_q` 放行下一分块 | 0-LSB 精确输出 |

上述三阶段共享流水与 TFLM 参考实现保持逐位一致，在全部算子与整网回归测试中均实现了零最低有效位（0-LSB）误差匹配。

### 1.5 ResNet-8 残差块访存削减、硬件资源开销与实测数据

根据模型打包脚本 `scripts/models/pack_resnet8_mobilenet_v2.py` 的拓扑定义，ResNet-8（CIFAR-10）网络包含 3 个残差汇合点，各残差块的张量尺寸与 AXI4 访存流量对比如下表所示。

| 残差融合层 | 特征图维度（$H \times W \times C$） | 单张量字节数 $N$ | 未融合流量（$4N$） | F1-A 融合流量（$2N$） | 节省流量（$2N$） | 流量降幅 |
|---|---|---:|---:|---:|---:|---:|
| Stage 1 `conv2_add0` | $32 \times 32 \times 16$ | 16,384 字节（16 KiB） | 65,536 字节 | 32,768 字节 | 32,768 字节 | -50.0% |
| Stage 2 `conv4_add1` | $16 \times 16 \times 32$ | 8,192 字节（8 KiB） | 32,768 字节 | 16,384 字节 | 16,384 字节 | -50.0% |
| Stage 3 `conv7_add2` | $8 \times 8 \times 64$ | 4,096 字节（4 KiB） | 16,384 字节 | 8,192 字节 | 8,192 字节 | -50.0% |
| **3 个残差块合计** | — | **28,672 字节（28 KiB）** | **114,688 字节（112 KiB）** | **57,344 字节（56 KiB）** | **57,344 字节（56 KiB）** | **-50.0%** |

在硬件面积与存储资源开销方面，`npu_fusion_add.sv`（453 行 RTL）未增加任何独立乘法器与 DMA 控制器，全部片上缓冲容量仅为 688 字节：包括 `buf_a_lo/hi`（32 × 64 位 = 256 字节，兼作输出缓冲）、`buf_b_lo/hi`（32 × 64 位 = 256 字节）、`buf_mask`（32 × 8 位 = 32 字节）、`buf_acc`（4 通道 × 8 槽 × 32 位 = 128 字节）以及 1 周期预读寄存器 `acc_wb_rd_q`（4 × 32 位 = 16 字节）。当与统一 64 KiB 三路动态分区片上共享暂存区（Scratchpad）及 Plan C 硬件命令流（NPUC v2）联合启用后，ResNet-8 的 3 次独立 `ADD_S8` 层调度被消除，片外临时缓冲区需求降至 `0` 字节。叠加 Phase 1 流水化与写回桥瘦身后，Verilator SoC 端到端单次推理周期进一步收敛至 ResNet-8 `183,764` 周期（相对 `580,823,340` 周期的纯软件参考实现达到 `3,160.70×` 加速比）、MobileNetV1 `422,216` 周期、MNIST CNN `28,562` 周期，全部测试保持 0-LSB 误差通过。

## 二、向量加法突发快速通路的面积与时序协同优化

对于无法与前级卷积融合的独立逐元素加法层（例如分支汇聚或非卷积后继加法），通用向量引擎原采用逐元素微调度方式，单次搬运与控制开销较高。设计通过提交 `c2178e4b`、`e7541ded` 与 `c1a7397f` 在 `rtl/npu/vector/vector_subsystem.sv` 中完成了 `vector_add_s8_burst` 突发快速通路的架构引入以及面向 ASIC 面积与 Artix-7 FPGA 时序的协同优化。

### 2.1 128 字节突发快速通路初版架构与资源瓶颈

在提交 `c2178e4b` 中，设计实现了 128 字节（16 拍 64 位数据，对应 32 组 4 通道数据）的 `vector_add_s8_burst` 突发快速通路。该通路通过 1 写 1 读分布式 RAM 缓冲（深度不超过 32 项）缓存 128 字节输入块与累加中间结果，并以预寄存级边界驱动 `vec_requant` 的 4 条共享量化通道，从而将 ResNet-8 中 3 个独立 `ADD_S8` 层的总耗时由 `132,170` 周期压缩至 `48,035` 周期（向量加法提速 `2.75×`），整网周期由 `332,820` 周期降至 `248,685` 周期（相对纯软件实现加速比由 `1,745.16×` 提升至 `2,335.58×`）。

然而，对该初版 128 字节突发通路执行 ASIC 标准单元综合（`cmos2` 工艺库）与 Artix-7（`xc7`）Yosys 组合逻辑深度审计后，暴露出三项工程约束问题：

1. **寄存器堆面积与多路复用器开销偏大**：128 字节块尺寸要求输入缓冲 `buf_a`、`buf_b`、输出缓冲与 32 项累加缓冲均维持较大深度与较宽读选择树，且模块内部寄存了完整的 `vector_engine_cfg_t` 结构体，导致单模块触发器数量达到 `11,907` 个、总门数达到 `106,448` GE。
2. **Artix-7 组合逻辑级数超出 13 级目标上限**：`vector_add_s8_burst` 主通路最差路径达到 14 级（`4.60 ns`，消耗 78 个 `RAM32M` 原语），且快速通路准入检查模块 `add_burst_elig_chk` 的 32 位地址重叠判断路径达到 15 级（`5.55 ns`），在 `cmos2` 下组合深度达 65 级。
3. **累加缓冲读回与 32 位加法串联**：在 `S1` 阶段，直接从多端口累加缓冲读出结果并串联 32 位加法器写回，形成了 `cmos2` 下 72 级的组合逻辑关键路径。

### 2.2 64 字节双子批次交错与面积时序协同优化措施

针对上述问题，提交 `e7541ded` 与提交 `c1a7397f` 对 `rtl/npu/vector/vector_subsystem.sv` 实施了五项协同优化措施：

1. **突发块粒度由 128 字节收缩至 64 字节并采用 2 × 8 组交错子批次**：将每轮突发块长度由 16 拍（128 字节）调整为 8 拍（64 字节，`CHUNK_BEATS = 8`，`SUB_GROUPS = 8`），将每个 64 字节块拆分为 2 个包含 8 组 4 通道数据的子批次（`sb_q` 取值 `0..1`，`slot_q` 取值 `0..7`）。该调整使 `buf_a`、`buf_b` 与 `buf_acc` 的深度减半，所有读多路复用器规模均严格控制在 8 选 1 以内。
2. **就地覆写复用 `buf_a` 与标量配置寄存精简**：取消独立输出缓冲区，在 `S2` 阶段将打包后的 8 位输出直接就地覆写回 `buf_a`（拆分为 `buf_a_lo` 与 `buf_a_hi`，总计 8 × 64 位），仅保留 `buf_b`（8 × 64 位）与 `buf_acc`（4 通道 × 8 槽 × 32 位）两处辅助缓冲。同时，移除冗余的完整 `vector_engine_cfg_t` 结构体寄存，仅保留融合加法实际需要的紧凑标量寄存器，并在 `c1a7397f` 中进一步将 `vec_add_offset_q` 收窄为 8 位有符号整数。
3. **1 周期提前预读 `buf_acc` 解耦存储读取与 32 位加法**：引入 `acc_wb_rd_q` 流水寄存级，在流水线跟踪索引 `pipe_slot_q[5]` 处提前 1 周期读出 `buf_acc[pipe_slot_q[5]]`，使 `pipe_slot_q[6]` 对应的写回累加级 `wb_s1` 仅需执行寄存器到寄存器的 32 位加法，将 `cmos2` 组合逻辑深度由 72 级降至 68 级，并将 Artix-7 主路径压低至 13 级。
4. **21 位窄位宽地址重叠准入检查（`add_burst_elig_chk`）**：针对 8 字节对齐且总长度小于 16 MiB（`length[31:24] == 0`）、基地址不位于顶部 16 MiB 页（`base[31:24]` 不全为 `1`）的张量，将快速通路源与目的地址重叠判据 `|O - A| >= length` 与 `|O - B| >= length` 收缩为 21 位无符号差值与 `length[23:3]` 的比较，并将检查结果寄存为 `add_burst_eligible_q`。该优化使 `add_burst_elig_chk` 的 `cmos2` 组合深度由 65 级降至 45 级，Artix-7 组合级数由 15 级降至 13 级（`4.55 ns`）。
5. **一维展平 `RAM32M` 映射与单读口共享（`c1a7397f`）**：将 `buf_acc[0:SUB_GROUPS-1]` 展平为一维 `p_add_lanes * 32` 位宽数组以稳定映射到 FPGA `RAM32M` 分布式存储原语，并使 `ST_WR_DATA` 与 `ST_RUN` 互斥共享同一个 `buf_a_raddr` 读端口，减少重复的分布式 RAM 读口拷贝。

### 2.3 ASIC 面积、Artix-7 时序与系统级 Verilator 实测对比

下表汇总了提交 `c2178e4b`（128 字节突发初版）、提交 `e7541ded`（64 字节协同优化版）在 ASIC `cmos2` 综合与 Artix-7 `xc7` 时序级数审计中的对比，以及叠加 F1-A、NPUC v2 与 Phase 1 流水化/写回桥瘦身（`c70e4e3f`）后的系统级 Verilator 0-LSB 仿真数据。

| 评估维度与指标 | 通用向量路径（优化前） | 128 字节突发初版（`c2178e4b`） | 64 字节协同优化版（`e7541ded`） | 叠加 F1-A、NPUC v2 与 Phase 1 瘦身（`c70e4e3f`） | 优化变化说明 |
|---|---:|---:|---:|---:|---|
| ASIC `cmos2` 触发器数（FF） | — | 11,907 | 2,708 | — | 相对 128 字节版降低 **77.3%** |
| ASIC `cmos2` 总面积（GE） | — | 106,448 | 29,928 | — | 相对 128 字节版降低 **71.9%** |
| ASIC `cmos2` 主通路组合深度 | — | 72 级 | 68 级 | — | 降低 4 级 |
| ASIC `cmos2` `add_burst_elig_chk` 深度 | — | 65 级 | 45 级 | — | 降低 20 级 |
| Artix-7 `xc7` `vector_add_s8_burst` 级数 | — | 14 级（4.60 ns） | 13 级（5.55 ns） | — | 满足 `<= 13` 级目标 |
| Artix-7 `xc7` `add_burst_elig_chk` 级数 | — | 15 级（5.55 ns） | 13 级（4.55 ns） | — | 满足 `<= 13` 级目标 |
| ResNet-8（CIFAR-10）推理周期 | 332,820 | 248,685 | 261,258 | 183,764 | 0-LSB 误差通过，融合与流水化消除独立加法与气泡 |
| ResNet-8 相对纯软件加速比 | 1,745.16× | 2,335.58× | 2,223.18× | 3,160.70× | 64 字节版以 5.1% 周期换取 71.9% 面积下降 |
| MobileNetV1（VWW）推理周期 | 473,389 | 473,389 | 473,389 | 422,216 | 0-LSB 误差通过，Phase 1-B 深度卷积与池化使整网推理缩短 51,173 周期 |
| MNIST CNN 推理周期 | 42,306 | 42,306 | 42,306 | 28,562 | 0-LSB 误差通过，无功能回退 |

上述数据表明：对于独立的逐元素 `ADD_S8` 算子，`vector_add_s8_burst` 从 128 字节突发收缩至 64 字节双子批次交错架构后，仅以 ResNet-8 整网 5.1%（`+12,573` 周期）的周期代价，换取了 `71.9%` 的 ASIC 门数缩减与 `77.3%` 的触发器缩减，并同时将 Artix-7 主数据通路与准入检查逻辑的组合级数收敛至 `<= 13` 级。进一步结合 F1-A `Conv2D + ADD_S8` 写回流水融合、片上共享暂存区驻留及 Phase 1 流水化优化后，残差块内的逐元素加法被吸收至卷积写回流水线之中，既将残差张量 AXI4 流量减半，又将 ResNet-8 的推理周期推进至 `183,764` 周期（`3,160.70×`），使融合路径与独立突发路径分别服务于残差融合场景与独立分支汇聚场景。
