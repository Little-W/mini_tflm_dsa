# 部分和帧存储组合辅助模块

[返回部分和帧存储总览](../ps_compact.md)

本页汇总 `rtl/npu/ps_compact` 下配合 `ps_frame_store` 工作的七个组合逻辑辅助模块，涵盖地址递增、命令准备、读使能、就绪选择、块地址映射与容量检查。

## 包含模块

- [`ps_frame_address_increment`](#ps_frame_address_increment)
- [`ps_frame_prepare_branch`](#ps_frame_prepare_branch)
- [`ps_frame_prepare_enable`](#ps_frame_prepare_enable)
- [`ps_frame_ready_select`](#ps_frame_ready_select)
- [`ps_frame_read_enable`](#ps_frame_read_enable)
- [`ps_raw_address`](#ps_raw_address)
- [`ps_frame_store_capacity`](#ps_frame_store_capacity)

## `ps_frame_address_increment`


组合逻辑按参数 `p_width` 的位宽加一并自然回绕。

### 参数与端口

参数默认值：`p_width=12`。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_address` | 输入 | `[p_width-1:0]` | 当前行地址。 |
| `o_next` | 输出 | `[p_width-1:0]` | 递增一行并按位宽回绕后的地址。 |

## `ps_frame_prepare_branch`


此组合逻辑先检查已保存请求是否合法、容量是否足够，以及当前分支是否使能。在此基础上，以下四项至少满足一项时，输出 `o_ready`：请求用于初始化或访问另一帧；编码尚未完成；当前提交后本帧仍未完成；当前帧包含多行。

### 端口声明

此模块没有参数。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_request_qualified` | 输入 | 1 | 已保存请求合法且容量足够。 |
| `i_initial_or_other` | 输入 | 1 | 新请求初始化数据或访问不同帧编号。 |
| `i_encoder_done` | 输入 | 1 | 本周期完成一行提交。 |
| `i_commit_next_complete` | 输入 | 1 | 当前提交后本帧全部行完成。 |
| `i_single_row` | 输入 | 1 | 当前帧只有一行。 |
| `i_branch_enable` | 输入 | 1 | 当前命令状态允许选择此接收分支。 |
| `o_ready` | 输出 | 1 | 当前请求可由此分支接收。 |

## `ps_frame_prepare_enable`


此组合逻辑先检查已保存请求是否合法且容量足够。命令槽为空，或者当前帧控制已完成且读取及返回数据均已处理完毕时，输出 `o_eligible`，允许准备新帧。

### 端口声明

此模块没有参数。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_request_qualified` | 输入 | 1 | 已保存请求合法且容量足够。 |
| `i_command_present` | 输入 | 1 | 命令槽已保存帧命令。 |
| `i_control_complete` | 输入 | 1 | 当前帧控制状态满足完成条件。 |
| `i_data_idle` | 输入 | 1 | 同步读取和返回队列空闲。 |
| `o_eligible` | 输出 | 1 | 当前周期可以准备已保存的新帧。 |

## `ps_frame_ready_select`


当前请求有效且没有故障时，此组合逻辑检查三种接收条件：已保存命令完成读取准备；命令槽空闲且新帧准备完成；当前命令完成并且返回数据已处理完毕。任一条件成立时，输出 `o_ready`。

### 端口声明

此模块没有参数。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_request` | 输入 | 1 | 当前存在待接收的帧请求。 |
| `i_fault` | 输入 | 1 | 存储处于容量故障状态。 |
| `i_existing` | 输入 | 1 | 已保存且尚未接受的命令完成读取准备。 |
| `i_idle` | 输入 | 1 | 空闲命令槽满足新帧准备条件。 |
| `i_completing` | 输入 | 1 | 当前命令完成后可以接收新帧。 |
| `i_data_idle` | 输入 | 1 | 返回流水线与队列已清空。 |
| `o_ready` | 输出 | 1 | 当前帧请求可在本周期接收。 |

## `ps_frame_read_enable`


此组合逻辑检查当前请求是否允许读取第一行，或者当前请求与已接收命令是否允许继续读取后续行。当前周期接收命令时，还可在 `i_accept_permit` 允许的情况下启动后续读取；存在故障时禁止读取。`i_accept_permit` 默认值为 1。

### 端口声明

此模块没有参数。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_request` | 输入 | 1 | 当前帧请求仍然有效。 |
| `i_accept` | 输入 | 1 | 当前周期接受帧命令。 |
| `i_accept_permit` | 输入 | 1 | 当前执行模式允许接受命令使用存储，默认 `1'b1`。 |
| `i_accepted` | 输入 | 1 | 当前帧命令已经接受。 |
| `i_first_ready` | 输入 | 1 | 首行状态和同地址访问检查允许读取。 |
| `i_continue_ready` | 输入 | 1 | 后续行状态和缓冲空间允许读取。 |
| `i_fault` | 输入 | 1 | 存在存储容量或访问错误。 |
| `o_read_enable` | 输出 | 1 | 当前周期发出存储读取请求。 |

## `ps_raw_address`


组合逻辑对参数 `DIVISOR` 使用定点倒数估计商，若估计过大则修正商与余数；输入和商宽度为 `WIDTH`，余数为 3 位。

### 参数与端口

参数默认值：`WIDTH=13`、`DIVISOR=5`。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `linear` | 输入 | `[WIDTH-1:0]` | 原始部分和数据的线性存储字位置。 |
| `quotient` | 输出 | `[WIDTH-1:0]` | 线性位置除以 `DIVISOR` 的商，即块内地址。 |
| `remainder` | 输出 | `[2:0]` | 除法余数，即物理存储块编号。 |

## `ps_frame_store_capacity`


组合逻辑分别检查实际行与预留行的结束位置是否在物理容量内，每行按四个字计算。窄配置使用两个 `parallel_prefix_add` 比较，宽配置使用 64 位运算；当前 `ps_frame_store` 没有实例化该模块。

### 参数与端口

三个参数分别指定起始行、每块字数和块数的位宽。参数默认值：`p_initial_row_width=10`、`p_bank_words_width=10`、`p_bank_count_width=4`。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_initial_row` | 输入 | `[p_initial_row_width-1:0]` | 当前帧占用空间的起始行位置。 |
| `i_frame_rows` | 输入 | `[31:0]` | 当前帧实际有效行数。 |
| `i_reserve_rows` | 输入 | `[31:0]` | 当前帧要求保留的行容量。 |
| `i_bank_words` | 输入 | `[p_bank_words_width-1:0]` | 每块可用的 128 位字数。 |
| `i_bank_count` | 输入 | `[p_bank_count_width-1:0]` | 分配的物理存储块数。 |
| `o_rows_fit` | 输出 | 1 | 实际行范围与预留行范围均在物理容量内。 |
