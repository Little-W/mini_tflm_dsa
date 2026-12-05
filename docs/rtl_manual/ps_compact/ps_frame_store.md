# `ps_frame_store`

[返回模块索引](../ps_compact.md)

`ps_buffer.g_compressed.u_store` 实例使用 `ps_frame_store`，该分支需要定义 `GEMPACT_PS_COMPRESS`，并且 `SIZE=16`、`DATA_WIDTH=32`。每行包含 16 个 32 位元素，元素 `i` 位于行向量的 `[i*32 +: 32]`。

![部分和帧接收条件](../figures/ps_compact/ps-frame-ready-flow.png)

可编辑图源：[ps-frame-ready-flow.drawio](../figures/ps_compact/ps-frame-ready-flow.drawio) · [SVG](../figures/ps_compact/ps-frame-ready-flow.svg)。图示输入值确定时的 `frame_ready` 组合选择：`ready_existing` 表示已准备且尚未接收的命令，`ready_prepare_idle` 表示空闲命令槽满足新帧准备条件，`ready_prepare_complete` 与 `complete_data_idle` 共同表示当前命令可以在数据通路清空时完成交接。新请求的帧范围、长度和可用容量在请求捕获时计算并保存。

![部分和帧请求准备条件](../figures/ps_compact/ps-frame-prepare-flow.png)

准备条件图源：[ps-frame-prepare-flow.drawio](../figures/ps_compact/ps-frame-prepare-flow.drawio) · [SVG](../figures/ps_compact/ps-frame-prepare-flow.svg)。两张图的判断均为同一周期内的组合逻辑。准备条件的具体输入如下：

- `ready_existing` 要求 `command_present && !command_accepted && (frame_init_q || read_index != 0)`。
- `request_qualified_q` 在请求捕获时保存请求合法性与容量检查的结果；单行最终提交冲突由 `encoder_done && commit_next_complete_q && frame_single_row_q` 判断，初始化请求或请求不同帧时不受此冲突阻止。
- `complete_control_eligible` 要求当前命令已接收且输入结束，回放未处于等待、运行或启动状态，并且提交与回放分别满足当前帧类型的完成条件。
- `complete_data_idle` 要求 `ram_read_valid=0`、`decoder_done=0`、`decoded_count=0` 且 `decoder_inflight=0`。

该模块维护帧有效标志、帧长度、请求准备状态、读写位置和回放队列。当前实现将 `write_data` 原样登记到 `encode_commit_packet`，分为四个 128 位字写入存储；返回字重新拼接后写入 `u_decoded`。虽然内部信号沿用编码和解码命名，模块没有实例化 `ps_adaptive_encoder` 或 `ps_adaptive_decoder`，`frame_word_cap` 和 `force_raw_i` 也没有参与当前存储通路。

## 参数与接口

| 参数 | 默认值 | 作用 |
|---|---:|---|
| `MAX_FRAME_ROWS`, `FRAME_COUNT` | 47、16 | 每帧最大行数和帧槽数。 |
| `POOL_BYTES`, `BANK_BYTES` | 4096、2048 | 存储池容量与外部存储块大小，单位为字节。 |
| `DECODE_FIFO_ROWS` | 8 | 回放行队列深度。 |
| `EXTERNAL_RAM`, `p_fixed_ps_channels` | 0、0 | 选择外部存储和固定部分和通道地址。 |
| `DIRECTORY_ROWS`, `RAM_ADDR_BITS` | `FRAME_COUNT * MAX_FRAME_ROWS`、由存储模式决定 | 目录行数参数及 RAM 地址位宽；当前模块中 `DIRECTORY_ROWS` 未参与其他表达式。 |

端口的方向、声明位宽和含义见[完整端口声明](#完整端口声明)。

## 操作与时序

1. `frame_request` 的描述在满足配置、命令槽和故障条件时保存。行数需大于零，且不超过 `MAX_FRAME_ROWS` 和目录步长；初始化请求要求目标帧可初始化，后续请求要求帧存在且长度匹配。容量检查以每行四个 128 位字计算，同时指定初始化和最终累加的请求直接通过容量检查。
2. 内部 RAM 模式复位后可用；外部 RAM 模式通过 `cfg_valid` 开始配置，在下一周期登记配置。合法配置要求块数至少为 4 且不超过物理块数、块字数和目录步长非零并且各不超过对应上限。
3. `frame_accept && frame_accept_permit` 接受命令。非最终帧在 `write_valid` 有效且命令已经接受时捕获写入行，下一周期提交四个字；`write_frame_end` 标记输入结束。最终帧不进行此写入。
4. 非初始化帧可预取；同步 RAM 返回的四个字组成一行存入同步读 `regfile`。队列及在途读取共同受预取额度限制。`replay_trigger` 在回放准备好并且命令已接受时启动回放，`replay_valid` 对应输出行。回放过程中若不能连续消费，`capacity_fault` 置位。
5. 控制完成、输入结束、提交完成以及读取和回放相关队列空闲后，`frame_complete` 输出一个周期。完成时，最终累加清除该帧有效标志，否则保留帧和长度。单行同帧交接避免最后一次写入与首次读取在同一周期访问相同地址。
6. 非法帧请求、未满足接收条件却接收命令、异常帧结束、回放缺行及非法配置可置位 `capacity_fault`；复位或帧记录清除时更新该状态。取消未接受请求会释放准备状态，并保留已提交帧。

固定通道外部 RAM 模式以行号作为各通道地址；其他模式按四个字旋转物理块。4、8 块使用移位和掩码，5、6、7 块使用三个 `ps_raw_address` 实例。模块还实例化 `ps_frame_read_enable`、`ps_frame_prepare_enable`、三个 `ps_frame_prepare_branch`、`ps_frame_ready_select`、两个条件生成的 `ps_frame_address_increment`、`regfile`、`add_equal` 和 `parallel_prefix_add`。其中 `add_equal`、`parallel_prefix_add` 和 `regfile` 位于本目录之外。

### 单行帧写入时序

下图展示复位完成后，内部 RAM 模式下初始化并写入单行帧的过程。条件为 `EXTERNAL_RAM=0`、`cfg_valid=0`、`frame_id=0`、`frame_rows=1`、`frame_reserve_rows=1`、`frame_init=1`、`frame_final=0`、`frame_accept_permit=1`、`replay_trigger=0`。

![单行帧写入时序](../figures/ps_compact/ps_frame_store_write.png)

时序图文件：[JSON5](../figures/ps_compact/ps_frame_store_write.json5)、[SVG](../figures/ps_compact/ps_frame_store_write.svg)、[PNG](../figures/ps_compact/ps_frame_store_write.png)、[HTML](../figures/ps_compact/ps_frame_store_write.html)。

## 完整端口声明

下表中的位宽按源代码声明列出；`1` 表示未声明位范围的单比特端口。数组维度单独保留，方向均相对于所属模块。

参数默认值：`MAX_FRAME_ROWS=47`、`FRAME_COUNT=16`、`POOL_BYTES=4096`、`BANK_BYTES=2048`、`DECODE_FIFO_ROWS=8`、`EXTERNAL_RAM=0`、`p_fixed_ps_channels=1'b0`、`DIRECTORY_ROWS=FRAME_COUNT * MAX_FRAME_ROWS`、`RAM_ADDR_BITS=EXTERNAL_RAM!=0 ? $clog2(POOL_BYTES/16) : ($clog2(POOL_BYTES/64)>0 ? $clog2(POOL_BYTES/64) : 1)`。

| 端口 | 方向 | 声明位宽或维度 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效异步复位。 |
| `cfg_valid` | 输入 | 1 | 配置有效，默认 `1'b0`。 |
| `cfg_pool_bank_words` | 输入 | `[31:0]` | 每块可用的 128 位字数，默认 `EXTERNAL_RAM!=0 ? BANK_BYTES/16 : POOL_BYTES/64`。 |
| `cfg_pool_bank_count` | 输入 | `[31:0]` | 分配的物理存储块数，默认 `EXTERNAL_RAM!=0 ? POOL_BYTES/BANK_BYTES : 4`。 |
| `cfg_directory_stride` | 输入 | `[31:0]` | 相邻帧的目录行地址间隔，默认 `MAX_FRAME_ROWS`。 |
| `ram_read_en` | 输出 | `[3:0]` | 四个存储通道的读使能。 |
| `ram_read_addr` | 输出 | `[RAM_ADDR_BITS-1:0] [0:3]` | 四个通道的读取地址，后一个维度为非打包数组。 |
| `ram_read_data` | 输入 | `[127:0] [0:3]` | 四个通道同步返回的数据，后一个维度为非打包数组，默认 `'{default:'0}`。 |
| `ram_write_en` | 输出 | `[3:0]` | 四个存储通道的写使能。 |
| `ram_write_addr` | 输出 | `[RAM_ADDR_BITS-1:0] [0:3]` | 四个通道的写入地址，后一个维度为非打包数组。 |
| `ram_write_data` | 输出 | `[127:0] [0:3]` | 四个通道的写入数据，后一个维度为非打包数组。 |
| `frame_request` | 输入 | 1 | 请求检查当前帧的存储资源。 |
| `frame_accept` | 输入 | 1 | 接受当前帧命令。 |
| `frame_accept_permit` | 输入 | 1 | 允许当前执行模式接受命令使用存储，默认 `1'b1`。 |
| `frame_id` | 输入 | `[ ((FRAME_COUNT > 1) ? $clog2(FRAME_COUNT) : 1)-1:0 ]` | 当前帧的物理槽号。 |
| `frame_rows` | 输入 | `[31:0]` | 当前帧的有效行数。 |
| `frame_reserve_rows` | 输入 | `[31:0]` | 当前帧命令要求预留的行数。 |
| `frame_word_cap` | 输入 | `[2:0]` | 每行最多占用的 128 位字数，默认 `3'd4`；当前存储通路未使用。 |
| `frame_init` | 输入 | 1 | 标记首次累加及部分和初始化。 |
| `frame_final` | 输入 | 1 | 标记最终累加及结果输出。 |
| `force_raw_i` | 输入 | 1 | 选择原始 32 位格式；当前存储通路未使用。 |
| `frame_ready` | 输出 | 1 | 当前帧命令满足接收条件。 |
| `frame_pressure` | 输出 | 1 | 剩余存储容量产生提前结束当前切片的压力。 |
| `capacity_fault` | 输出 | 1 | 容量配置或存储访问故障。 |
| `frame_complete` | 输出 | 1 | 当前帧的读写处理完成。 |
| `write_valid` | 输入 | 1 | 待写入的完整部分和行有效。 |
| `write_data` | 输入 | `[511:0]` | 待保存的 16 个 32 位部分和元素。 |
| `write_frame_end` | 输入 | 1 | 当前写入行结束该帧的结果流。 |
| `replay_trigger` | 输入 | 1 | 启动当前已保存帧的顺序回放。 |
| `replay_data` | 输出 | `[511:0]` | 回放的完整部分和行。 |
| `replay_valid` | 输出 | 1 | 当前回放行有效。 |
