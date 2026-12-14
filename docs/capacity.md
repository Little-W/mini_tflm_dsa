# 统一 64 KiB 共享存储容量与延迟感知分区算法

本工程的通用及 ASIC 配置保存在 [`config/npu.mk`](../config/npu.mk)，FPGA 配置保存在 [`config/npu_fpga.mk`](../config/npu_fpga.mk)。两者均采用 16×16 脉动阵列、8 个 VCE 处理单元以及 4 KiB 原始输入窗口缓存；在面向边缘端推理的统一 64 KiB 片上 SRAM 架构中，8 个 8 KiB 物理存储体构成可按层动态划拨的共享存储池，由软件或 NPUC v2 离线编译器在输入激活缓存、部分和缓存与片上激活暂存区三者之间进行动态分区。`scripts/capacity` 负责计算缓冲数组及元数据容量，并通过 Verilator 展开统计完整顺序逻辑状态；物理 RAM 组织与复现命令见 [共享 RAM 映射](shared_ram_mapping.md)。

## 物理存储配置与统一 64 KiB 三路动态分区机制

### 通用与 FPGA 基础硬件参数

通用及 ASIC 配置文件 `config/npu.mk` 的默认参数如下：

```make
PCR_ENGINE ?= 1
SIZE ?= 16
NPU_AXI_DATA_WIDTH ?= 64
IM2COL_CACHE_BYTES ?= 4096
SHARED_BANK_BYTES ?= 2048
SHARED_BANK_COUNT ?= 9
IA_CACHE_BLOCKS ?= 2
IA_COMPACT_ENABLE ?= 0
PS_FRAME_COUNT ?= 4
AXI_READ_OUTSTANDING ?= 4
PS_POOL_BYTES ?= 16384
PS_FORCE_RAW ?= 1
CAPACITY_REPRESENTATION ?= raw32
```

共享数据总容量由 `SHARED_BANK_BYTES × SHARED_BANK_COUNT` 决定。`config/npu.mk` 默认提供 `2048 × 9 = 18432` 字节（18 KiB）；`config/npu_fpga.mk` 默认配置 7 个 8 KiB 存储体（56 KiB）及 `PS_POOL_BYTES=49152`；在统一 64 KiB 片上 SRAM 架构下，配置 8 个 8 KiB 存储体（`SHARED_BANK_BYTES=8192`、`SHARED_BANK_COUNT=8`，总计 65536 字节），每个 8 KiB 存储体在 Xilinx 7 系列 FPGA 上映射为 2 块 `RAMB36E1` 的全部数据位（另含 1024 字节独立奇偶校验位，不计入共享数据容量），在 ASIC 分支中则由 `smic40_sram_1r1w` 实例化 32 个 `RAMTP128X16` 宏单元实现。

| `SHARED_BANK_BYTES` | 每个存储体的 128 位行数 | `SHARED_BANK_COUNT = 6、7、8、9` 时的共享数据总容量 |
|---:|---:|---|
| `2048` | `128` | `12、14、16、18 KiB` |
| `4096` | `256` | `24、28、32、36 KiB` |
| `8192` | `512` | `48、56、64、72 KiB` |

`NPU_AXI_DATA_WIDTH` 支持 32 位与 64 位，默认 64 位（每拍 8 字节），控制 NPU AXI4 主端口、SoC 数据互连及主存接口宽度；AXI-Lite 控制接口固定为 32 位数据与 16 位地址，共享 SRAM 内部接口固定为 128 位宽度。`IM2COL_CACHE_BYTES` 支持 512 字节至 64 KiB 的 2 的幂次容量，默认 4 KiB（两路组相联、128 字节缓存行），完整配置说明见 [im2col 缓存容量配置](im2col_cache_configuration.md)。

### 统一 64 KiB 三路动态分区边界与硬件约束

在统一 64 KiB（8 个 8 KiB 存储体）架构下，物理存储体按顶部与底部两个区间执行三路动态划拨，总容量满足守恒约束：

$$B_{\text{IA}} + B_{\text{PS}} + B_{\text{scratch}} = B_{\text{total}} = 65536\text{ B} \quad (N_{\text{IA}} + N_{\text{PS}} + N_{\text{scratch}} = 8)$$

软件或离线编译器通过两个内存控制寄存器在层间动态调整分区：

1. **片上暂存区划拨（`NPU_REG_SHARED_SCRATCH_BANKS`，偏移 `0x118`）**：从物理存储体顶部划出 $N_{\text{scratch}} \in \{0, 1, 2, 3, 4, 5, 6\}$ 个存储体映射至本地地址空间 `0xF000_0000` 起（容量 0 至 48 KiB）。片上本地路由模块 `npu_local_sram_router` 为该地址段提供 1 周期读取延迟与 0 周期写入等待，用于驻留网络层间的中间激活张量。
2. **输入激活缓存与部分和缓存共享划拨（`NPU_REG_IA_BANKS`，偏移 `0x108`）**：剩余 $N_{\text{total}} - N_{\text{scratch}}$ 个底部存储体分配给脉动阵列的输入激活缓存与部分和缓存。合法的输入激活存储体数量受硬件掩码 `NPU_REG_IA_BANK_MASK`（`0x10C`）约束，须取 2 的幂次集合 $\{1, 2, 4\}$ 且保证至少保留 1 个存储体给部分和缓存（即 $N_{\text{IA}} \le N_{\text{total}} - N_{\text{scratch}} - 1$，$N_{\text{PS}} = N_{\text{total}} - N_{\text{scratch}} - N_{\text{IA}} \ge 1$）。

| 分区策略边界 | `scratch_banks` | 典型（输入激活 / 部分和 / 片上暂存区）组合 | 适用场景与行为特征 |
|---|---:|---|---|
| 零暂存全部供计算缓存 | `0` | `8K/56K/0K`、`16K/48K/0K`、`32K/32K/0K` | 全部 8 个存储体归输入激活缓存与部分和缓存使用，提供最大部分和目录行数（最高 896 行）与最大 $R$/$W$ 复用空间；适用于大通道矩阵乘或外部内存读取延迟较低的场景 |
| 均衡三路动态分区 | `1 ～ 5` | `8K/24K/32K`、`16K/16K/32K`、`8K/16K/40K` | 在容纳层间主干激活张量的同时，为多 $K$ 维度归约卷积保留充足的部分和双缓冲空间，抑制 `inplace_busy` 反压停顿 |
| 最大暂存极限分区 | `6` | `8K/8K/48K` | 顶部 48 KiB 全部划为片上暂存区，底部保留最小合法计算配额（1 个输入激活存储体与 1 个部分和存储体）；适用于高外部延迟环境或激活张量较大的网络层 |

跨层切换分区时，命令流引擎先执行一条 `DSA_CMD_OP_WAIT_IDLE` 等待前一层排空，再顺序写入新的 `NPU_REG_SHARED_SCRATCH_BANKS` 与 `NPU_REG_IA_BANKS`，切换过程不产生片上数据搬移。VCE 算子（深度可分离卷积、平均池化、最大池化、逐元素加法与 Softmax）绕过脉动阵列输入激活与部分和通路，其外部访存开销仅由片上暂存区容量与安全重叠策略决定。

各子存储空间的硬件微架构约束如下表所示：

| 约束项目 | 规格与数学条件 |
|---|---|
| 单个物理存储体端口 | 同步单读单写，每周期最多执行 1 次读与 1 次写 |
| 输入激活缓存容量与槽位尺寸 | $B_{\text{IA}} = N_{\text{IA}} \times B_{\text{bank}}$；紧凑 INT8（`IA_COMPACT_ENABLE=1`）每槽 256 字节，INT16（`IA_COMPACT_ENABLE=0`）每槽 512 字节 |
| 输入激活缓存双缓冲复用上界 | $R_{\max} = \max(1, \lfloor N_{\text{slots}} / 2 \rfloor)$，其中 $N_{\text{slots}} = B_{\text{IA}} / B_{\text{slot}}$ |
| 部分和缓存容量与目录上限 | $B_{\text{PS}} = N_{\text{PS}} \times B_{\text{bank}}$；部分和目录最大行数 `PS_DIR_ROWS = 1024`，实际行数上界 `ps_rows_cap = min(1024, B_PS / 64)` |
| 最大驻留帧数 | `PS_FRAME_COUNT = 16`（决定权重复用因子 $W$ 上界） |
| 输出环形缓冲与 FIFO | 统一 8 KiB 存储体架构下 `OUT_RING_BANKS = 8`，`output_banks_s8`、`output_banks_s16` 与 `oa_s8_fifo` 计入容量展开校验 |
| 32 位原始部分和记录宽度 | `PS_FORCE_RAW=1` 时每行固定 64 字节（16 个 INT32 通道）；压缩上界推导支持 32 字节（INT16）、48 字节（INT24）与 64 字节（INT32）三档 |

## 外部读取延迟敏感的容量分配参数计算算法

为了在不同外部存储介质（片上紧耦合存储器、同步 SRAM、伪静态随机存取存储器、低功耗双倍数据速率存储器与慢速动态随机存取存储器）下自动求得全局静态最优分区与逐层动态最优分区，`artifacts/sram_opt/sram_allocator.py` 与 `artifacts/sram_opt/sram_partition_opt.py` 建立了显式参数化的延迟感知容量分配算法。

### 外部访存时序配置（`MemoryTimingConfig`）

算法通过不可变配置结构 `MemoryTimingConfig` 统一注入存储层级时序与突发粒度：

| 参数名称 | 默认值 | 物理含义与典型取值 |
|---|---:|---|
| `ext_read_latency_cycles` ($L_{\text{ext,r}}$) | `8` | 外部 AXI4 读突发启动延迟（周期）；典型档位：`4`（片上紧耦合存储器）、`8`（同步 8 周期主存）、`16`（伪静态随机存取存储器）、`32`（低功耗双倍数据速率存储器）、`64`（慢速动态随机存取存储器或片上执行闪存） |
| `ext_write_latency_cycles` ($L_{\text{ext,w}}$) | `None` | 外部 AXI4 写突发延迟；未指定时默认取 $\max(1, \lfloor L_{\text{ext,r}} / 2 \rfloor)$ |
| `local_sram_read_latency` ($L_{\text{loc,r}}$) | `1` | 片上统一 SRAM 本地读取延迟（周期） |
| `local_sram_write_latency` ($L_{\text{loc,w}}$) | `0` | 片上统一 SRAM 本地写入等待（周期） |
| `axi_bus_bytes` ($B_{\text{axi}}$) | `8` | 外部 AXI4 数据总线每拍传输字节数（64 位总线为 8 字节） |
| `total_sram_bytes` / `bank_bytes` | `65536` / `8192` | 统一 SRAM 总容量与单存储体分配粒度（支持 8192、4096 或 2048 字节） |
| `wt_burst_bytes` / `ia_burst_bytes` / `oa_burst_bytes` / `vce_burst_bytes` | `256` / `128` / `64` / `128` | 权重 16×16 块、二维卷积输入激活、输出写回与 VCE 访存的典型突发粒度（字节） |

### 安全向后重叠放置模型与零写后读冲突校验

当单层输入激活 $A_{\text{in}}$ 与输出激活 $A_{\text{out}}$ 之和超过可用片上暂存区容量 $B_{\text{eff}} = \max(0, B_{\text{scratch}} - B_{\text{skip}})$（$B_{\text{skip}}$ 为残差分支等额外存活张量字节数）时，`compute_safe_overlap_formula` 依据 RTL 硬件扫描顺序推导零写后读冲突的最小向后偏移 $\Delta_{\min} = \text{src} - \text{dst}$ 与最小总占用 $S_{\min} = \max(A_{\text{out}}, A_{\text{in}} + \Delta_{\min})$：

- **二维卷积（`CONV_2D`）**：在权重驻留模式下每行组覆盖 $g_{\text{pix}} = 16 R$ 个输出像素（输入驻留模式且通道组数为 1 时 $g_{\text{pix}} = 16$，通道组数大于 1 时退化为互不重叠）。遍历所有像素组 $g$，计算当前组写上界 $w_{\text{hi}}(g) = p_1 \cdot C_{\text{out}}$ 与输入退役下界 $r_{\text{retire}}(g) = (i_{y,\min} W_{\text{in}} + i_{x,\min}) \cdot C_{\text{in}}$，取最坏差值并向上 64 字节对齐：
  $$\Delta_{\min} = \left\lceil \max_{g} \big(w_{\text{hi}}(g) - r_{\text{retire}}(g)\big) \right\rceil_{64}$$
- **深度可分离卷积与局部池化（`DEPTHWISE_CONV_2D`、`AVERAGE_POOL_2D`、`MAX_POOL_2D`）**：VCE 硬件采用“外层 16 通道块、内层光栅像素”循环顺序。依据通道模定理，只要偏移量满足 $\Delta_{\min} = k_{\min} \cdot C_{\text{in}}$（且向上微调 $k_{\min}$ 满足 8 字节对齐），其中 $k_{\min} = \max_p (p - r_{\text{retire\_pix}}(p) + 1)$，即可在数学上保证不同通道块之间不发生跨块写后读冲突。全局池化（$H_{\text{out}} = W_{\text{out}} = 1$）、全连接与 Softmax 退化为互不重叠放置。
- **逐元素残差加法（`ADD`）**：VCE 按 16 字节块原子执行读取张量 A、读取张量 B、执行量化加法并写回结果，支持输出原地覆盖输入张量 A（$\Delta_{\min} = 0, S_{\min} = 2 A_{\text{in}}$）。

`allocate_layer_scratchpad` 按可用容量 $B_{\text{eff}}$ 依次判定五种放置状态：`BOTH_DISJOINT`（输入输出互不重叠全驻留片上）、`BOTH_OVERLAP`（安全向后重叠全驻留片上）、`PARTIAL_IN`（仅输入驻留片上，输出写回片外）、`PARTIAL_OUT`（仅通用矩阵乘法或二维卷积输出驻留片上，输入自片外读取）与 `OFFCHIP`（输入输出均在片外）。启用 `--verify-war` 选项时，`verify_hardware_trajectory` 会按字节级模拟完整 RTL 读写轨迹，断言每个兼具读写的物理字节均满足首次写时间戳严格大于末次读时间戳（$\text{first\_write}[b] > \text{last\_read}[b]$）。

### 延迟感知周期代价模型

对于每个合法分区三元组 $(B_{\text{IA}}, B_{\text{PS}}, B_{\text{scratch}})$，算法分别对通用矩阵乘法与二维卷积层以及 VCE 算子层建立如下周期代价模型：

**1. 通用矩阵乘法与二维卷积层（`eval_gemm_partition`）**

对权重驻留与输入驻留两种数据流及合法的 2 的幂次输入复用因子 $R \in [1, R_{\max}]$，令流式维长度 $S_r$、固定维长度 $S_c$、瓦片数 $T_r = \lceil S_r / 16 \rceil$、$T_c = \lceil S_c / 16 \rceil$、$K_t = \lceil K_{\text{red}} / 16 \rceil$、行组有效行数 $\text{rows\_grp} = \min(S_r, 16R)$、行组数 $G_r = \lceil T_r / R \rceil$。

当 $K_t > 1$ 时，最大合法权重复用因子 $W$ 同时受 `PS_FRAME_COUNT`、目录容量与部分和字节容量约束：
$$W_{\max} = \min\!\left(16,\; T_c,\; \left\lfloor \frac{1024}{\text{rows\_grp}} \right\rfloor,\; \left\lfloor \frac{B_{\text{PS}}}{\text{rows\_grp} \cdot B_{\text{rec}}} \right\rfloor\right)$$
其中 $B_{\text{rec}} \in \{32, 48, 64\}$ 字节由前缀归约最大幅值决定。若单行组无法容纳于 $B_{\text{PS}}$，则回退至 16 行切片帧模式并计入切片惩罚 $T_{\text{slice}} = \lceil \text{rows\_grp}/16 \rceil \cdot 16 \cdot T_c \cdot K_t$。列组数 $G_c = \lceil T_c / W \rceil$。

在输入激活缓存 $K$ 维度历史容量 $C_K = \max(1, \lfloor N_{\text{slots}} / R \rfloor)$ 下，列组间流式操作数的重读深度为：
$$K_{\text{reload}} = \begin{cases} 0, & K_t \le C_K \\ K_{\text{red}}, & K_t \ge 2 C_K \\ (2(K_t - C_K) - 1) \cdot 16 + ((K_{\text{red}} - 1) \bmod 16) + 1, & C_K < K_t < 2 C_K \end{cases}$$

由此得到流式总读取量 $V_{\text{stream}} = S_r K_{\text{red}} + (G_c - 1) S_r K_{\text{reload}}$ 与固定端总读取量 $V_{\text{stat}} = G_r S_c K_{\text{red}}$。结合片上或片外放置结果，外部 AXI4 访存周期拆分为权重与片外激活两部分：
$$T_{\text{wt}} = \left\lceil \frac{W_{\text{read}} + P_{\text{bytes}} \cdot P_{\text{pass}}}{B_{\text{axi}}} \right\rceil + N_{\text{wt\_burst}} \cdot L_{\text{ext,r}}, \qquad T_{\text{wt\_exp}} = \left\lfloor N_{\text{wt\_burst}} \cdot L_{\text{ext,r}} \cdot \min\!\left(1,\; 0.55 \cdot \left(\frac{L_{\text{ext,r}}}{\text{rows\_grp} + L_{\text{ext,r}}} + 0.25\right)\right) \right\rfloor$$
$$T_{\text{act,r}} = \left\lceil \frac{A_{\text{eff,r}}}{B_{\text{axi}}} \right\rceil + \left\lceil \frac{A_{\text{eff,r}}}{B_{\text{ia\_burst}}} \right\rceil \cdot (L_{\text{ext,r}} - L_{\text{loc,r}}), \qquad T_{\text{act,w}} = \left\lceil \frac{A_{\text{off,w}}}{B_{\text{axi}}} \right\rceil + \left\lceil \frac{A_{\text{off,w}}}{B_{\text{oa\_burst}}} \right\rceil \cdot (L_{\text{ext,w}} - L_{\text{loc,w}})$$
其中二维卷积片外读字节 $A_{\text{eff,r}}$ 已乘以 8 KiB 图像转列窗口缓存系数。部分和排空反压停顿 $T_{\text{stall}}$ 比较重排量化排空时间 $4 W \cdot \text{rows\_grp}$ 与计算重叠时间（当 $B_{\text{PS}} \ge 2 W \cdot \text{rows\_grp} \cdot B_{\text{rec}}$ 时允许双缓冲覆盖全部 $K_t$ 轮，否则仅覆盖末轮），单层总估计周期为：
$$T_{\text{total}} = \max\!\big(T_{\text{compute}} + T_{\text{wt\_exp}} + \lfloor 0.42 T_{\text{act,r}} + 0.45 T_{\text{act,w}} \rfloor,\; T_{\text{wt}} + T_{\text{act,r}} + T_{\text{act,w}}\big) + T_{\text{stall}}$$

**2. VCE 算子层（`eval_vce_partition`）**

对深度可分离卷积、池化、逐元素加法与 Softmax 层，根据通道块数、输出像素数与卷积核点数计算本体计算周期 $T_{\text{vce\_compute}}$（深度可分离卷积叠加权重突发读周期），并按片上暂存区溢出字节数计算外部读、写延迟增量 $T_{\text{spill,r}}$ 与 $T_{\text{spill,w}}$，考虑访存与计算部分重叠系数 `0.48`，单层总周期为：
$$T_{\text{VCE}} = T_{\text{vce\_compute}} + \lfloor (T_{\text{spill,r}} + T_{\text{spill,w}}) \cdot 0.48 \rfloor$$

### 求解算法步骤与伪代码（`solve_model_sram_plan`）

离线规划入口 `solve_model_sram_plan(layers, hw_cfg, allow_vce_overlap, allow_gemm_overlap, verify_war)` 同时给出全局静态最优分区与逐层动态最优分区，具体流程如下：

```text
输入: 网络层列表 layers[0..L-1], 硬件时序配置 hw_cfg (含 ext_read_latency_cycles)
输出: 全局静态最优分区 static_plan, 逐层动态最优分区 dynamic_plan

1. 生成合法三路分区集合 P = legal_partitions(hw_cfg.total_sram_bytes, hw_cfg.bank_bytes):
   - ia_bytes 取 max(2048, bank_bytes) 起的 2 的幂次倍数，且 ia_bytes < total_sram_bytes
   - ps_bytes 取 max(4096, bank_bytes) 起的 bank_bytes 整数倍，且 ia_bytes + ps_bytes <= total_sram_bytes
   - scratch_bytes = total_sram_bytes - ia_bytes - ps_bytes

2. 全局静态最优分区求解:
   对每个候选分区 p = (ia, ps, scr) ∈ P:
     total_cyc(p) = sum_{l ∈ layers} eval_layer(l, ia, ps, scr, hw_cfg).total_cycles
   选择 (total_cyc(p), ia + ps, ia) 字典序最小的 p* 作为全局静态最优分区

3. 逐层动态最优分区求解:
   对每一层 l ∈ layers:
     在所有 p ∈ P 中评估 eval_layer(l, ia, ps, scr, hw_cfg)
     选择 (total_cycles, ia_bytes + ps_bytes, operand_bytes) 字典序最小的方案 e*
     若 verify_war 为真，对 e* 的 (in_sram_offset, out_sram_offset) 运行 verify_hardware_trajectory 断言 0-WAR
     导出硬件对齐参数:
       {ia_banks, ps_banks, ps_rows_cap, scratch_banks,
        ia_reuse, w_reuse, frame_slice_tiles,
        in_sram_offset, out_sram_offset, overlap_enabled, spill_to_ext}
```

### Verilator 实测校准点与外部延迟敏感性规律

该代价模型已针对 Verilator 8 周期外部读取延迟、8 KiB 存储体统一 64 KiB RTL 实测数据进行校准，五个实测参考点如下表所示：

| 模型与分区配置（输入激活 / 部分和 / 片上暂存区） | 对应存储体分配 | Verilator 实测周期 |
|---|---|---:|
| ResNet-8（`8K / 56K / 0K`） | `1 / 7 / 0` | `201,083` |
| ResNet-8（`8K / 24K / 32K`） | `1 / 3 / 4` | `182,741` |
| ResNet-8（`8K / 8K / 48K`） | `1 / 1 / 6` | `193,808` |
| MobileNetV1（`8K / 8K / 48K`，启用重叠） | `1 / 1 / 6` | `436,633` |
| MNIST CNN（`8K / 8K / 48K`） | `1 / 1 / 6` | `29,894` |

在不同外部读取延迟档位下，最优分区呈现如下转移规律：当 `ext_read_latency_cycles` 较低（如 4 至 8 周期）且网络以多 $K$ 维度归约卷积为主时（如 ResNet-8），为部分和缓存保留 24 KiB（3 个存储体）能够消除部分和反压并减少权重重读，使 `8K/24K/32K` 优于 `8K/8K/48K` 与 `8K/56K/0K`；当外部读取延迟升高（如 16 至 64 周期）或网络包含大尺寸中间激活与大量 VCE 深度可分离卷积层时（如 MobileNetV1），片外激活溢出带来的总线延迟代价随延迟升高而增大，求解器自动提高 `scratch_banks` 的分配权重，优先确保激活张量在片上以互不重叠或安全向后重叠方式驻留。

## 容量查询、自动配置与 `capacity-check` 验证流程

### RTL 展开统计与 `capacity-check` 校验

```bash
make capacity-show
make capacity-show NPU_CONFIG=config/npu_fpga.mk
make capacity-check
make capacity-test

python3 verif/capacity/cases/capacity/check_elaboration.py \
  --config config/npu.mk \
  --verilator /path/to/verilator \
  --output-root build/capacity/elaboration

NPU_CONFIG=config/npu_fpga.mk python3 verif/capacity/cases/capacity/check_elaboration.py \
  --verilator /path/to/verilator \
  --output-root build/capacity/fpga_elaboration
```

`make capacity-check` 与展开校验脚本对单个 `npu_axil_top` 统计全部顺序逻辑声明，逐项比对缓冲数组与解析模型，并核对计算阵列规模、VCE 处理单元数、共享存储体数量以及 `MATRIX_OUTPUT_BANKS` 寄存器能力。导出的 JSON 报告包含源码摘要、有效参数、各模块位数、共享 SRAM 映射及寄存器能力；修改 RTL 源码或 `config/*.mk` 后应重新运行 `make capacity-check`。

容量统计划分为两个统计范围：

| 统计范围 | 包含内容 |
|---|---|
| `buffer-ram` | 共享输入激活缓存、部分和缓存与片上暂存区数据存储、缓存标签、偏置与量化参数缓存、输出缓冲、二维卷积与 VCE 数据缓冲、请求与响应队列 |
| `logical-state` | 当前 RTL 展开后的全部顺序逻辑状态位，涵盖上述全部存储数组、处理单元寄存器、流水线寄存器、控制寄存器及门控状态 |

`buffer-ram` 统计逻辑位数，报告中的 `physical_shared_memory` 单独列出物理宏单元实例数、有效数据容量、未使用容量与 FPGA 奇偶校验容量；`logical-state` 仅统计状态位数，不包含组合逻辑面积，且 SoC 主存、PicoRV32 处理器与固件存储均不在 NPU 统计范围内。

### 交互式配置菜单与离线容量求解

```bash
make menuconfig
make capacity-solve MAX_RAM_KIB=64
make capacity-check

python3 scripts/capacity/solve.py --config config/npu.mk \
  --max-state-kib 64 --measure-state --verilator /path/to/verilator \
  --shape 128,256,64 --output build/capacity/solution.json
```

`make menuconfig` 提供基于 Python 标准库 `curses` 的交互界面：方向键移动，回车编辑参数，`O` 执行求解，`P` 查看各工作负载的存储体分配与调度结果，`S` 保存配置，`Q` 退出。`scripts/capacity/solve.py` 未传入 `--apply` 时仅导出 JSON 结果，传入 `--apply` 才会写回配置文件。自定义矩阵形状采用标准维度 `A[M,K] × B[K,N]`，默认工作负载清单位于 [`config/capacity_workloads.json`](../config/capacity_workloads.json)：

```bash
make capacity-solve MAX_RAM_KIB=64 SHAPES='128,256,64 512,128,128'
make capacity-solve MAX_RAM_KIB=64 REPRESENTATION=raw32
```

### 延迟扫描、零写后读冲突校验与 RTL 功能验证入口

除硬件容量展开校验外，可通过离线优化脚本执行外部延迟扫描、Verilator 校准比对与字节级零写后读冲突轨迹验证，并通过 `verif/` 测试套件验证硬件寄存器、紧凑输入激活格式与完整模型推理结果：

```bash
# 离线延迟感知分区校准、延迟扫描与 0-WAR 轨迹校验
python3 ../artifacts/sram_opt/sram_partition_opt.py --calibrate --verify-war
python3 ../artifacts/sram_opt/sram_partition_opt.py --sweep-latencies 4,8,16,32,64 --models all --verify-war
python3 ../artifacts/sram_opt/sram_allocator.py --ext-read-latency 8

# 硬件寄存器、紧凑输入激活缓存与 RTL 展开验证
python3 verif/ia/cases/ia_compact/run.py --loader-cache-blocks 64 --out build/ia_compact
python3 verif/ia/cases/ia_compact/run_prefetch.py --ordered-job --out build/ia_prefetch
python3 verif/capacity/run_shared_bank_registers.py --out build/capacity/registers
python3 verif/capacity/cases/capacity/check_elaboration.py --config config/npu_fpga.mk \
  --output-root build/capacity/elaboration
```

上述验证覆盖共享 SRAM 同周期读写访问、跨层动态分区寄存器、帧调度、紧凑输入激活格式以及 NPU 数值一致性；完整神经网络端到端仿真与基准测量流程见 [完整模型测试程序](../verif/tflm/model_benchmark/README.md)。
