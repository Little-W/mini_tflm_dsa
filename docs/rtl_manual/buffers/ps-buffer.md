# `ps_buffer`

![部分和缓冲数据路径](../figures/buffers/ps-buffer-path.png)

图源：[ps-buffer-path.drawio](../figures/buffers/ps-buffer-path.drawio)。两个存储分支由编译条件和参数选择，最终结果数据由 `data_in` 直接送至 `acc_data_out`。

`ps_buffer.sv` 接收 `SIZE` 个 `DATA_WIDTH` 位有符号元素组成的行，默认分别为 16 和 32。`ia_row_valid` 标记输入行，`ia_calc_done` 标记最终累加；`acc_data_valid` 为两者的与。`data_out` 提供回放行；`tile_calc_over` 在最终累加行到达矩阵块末行或 `ia_l1_switch` 时有效，`stream_calc_over` 为 `ia_l1_switch && ia_calc_done`。

定义 `GEMPACT_PS_COMPRESS` 且 `SIZE=16`、`DATA_WIDTH=32` 时例化目录外的 `ps_frame_store u_store`；否则例化 `ps_buffer_wide_fifo u_ps_buffer_fifo`，并将外部 RAM 请求置零。当前帧存储使用原始 512 位行。帧存储分支中的 `direct_final_stream` 绕过存储读取，直接返回最终数据；FIFO 分支 `frame_ready` 恒为 1。各帧存储和回放条件以所选分支为准。

帧存储分支向存储器发送写入的条件为 `ia_row_valid && !frame_final_q && !direct_final_stream`；FIFO 分支的写入有效条件为 `ia_row_valid && !ia_calc_done`。帧存储分支在 `direct_final_stream` 有效时将 `replay_data_vec` 置零，最终结果由 `data_in` 直接送出。

![部分和最终输出时序](../figures/buffers/ps-buffer-final.png)

示例采用 `SIZE=16`，开始时行计数为零，连续输出两行，并在第二行切换输入分组。输出数据和有效信号为组合逻辑。图源：[JSON5](../figures/buffers/ps-buffer-final.json5)，[SVG](../figures/buffers/ps-buffer-final.svg)，[离线 HTML](../figures/buffers/ps-buffer-final.html)。

参数默认值：`SIZE=16`、`DATA_WIDTH=32`、`FRAME_COUNT=SIZE`、`MAX_IA_REUSE=2`、`STORAGE_ROWS=0`、`PS_EXTERNAL_RAM=0`、`p_fixed_ps_channels=1'b0`、`` PS_POOL_BYTES=`GEMMORA_PS_POOL_BYTES ``（宏未预先定义时为 12288）、`PS_BANK_BYTES=2048`、`PS_DIRECTORY_ROWS=FRAME_COUNT * MAX_IA_REUSE * SIZE`、`PS_RAM_ADDR_BITS=PS_EXTERNAL_RAM!=0 ? $clog2(PS_POOL_BYTES/16) : ($clog2(PS_POOL_BYTES/64)>0 ? $clog2(PS_POOL_BYTES/64) : 1)`。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `ps_store_cfg_valid` | 输入 | 1 | 接收存储配置；默认 `1'b0`。 |
| `ps_pool_bank_words` | 输入 | `[31:0]` | 每个物理 PS 块可使用的字数；默认 `PS_EXTERNAL_RAM!=0 ? PS_BANK_BYTES/16 : PS_POOL_BYTES/64`。 |
| `ps_pool_bank_count` | 输入 | `[31:0]` | 分配给 PS 的物理块数；默认 `PS_EXTERNAL_RAM!=0 ? PS_POOL_BYTES/PS_BANK_BYTES : 4`。 |
| `ps_directory_stride` | 输入 | `[31:0]` | 相邻帧的目录地址间隔；默认 `MAX_IA_REUSE*SIZE`。 |
| `ps_ram_read_en` | 输出 | `[3:0]` | 四个 PS 通道的读使能。 |
| `ps_ram_read_addr` | 输出 | `[PS_RAM_ADDR_BITS-1:0] [0:3]` | 四个 PS 通道的读地址。 |
| `ps_ram_read_data` | 输入 | `[127:0] [0:3]` | 四个通道同步返回的数据；默认 `'{default:'0}`。 |
| `ps_ram_write_en` | 输出 | `[3:0]` | 四个 PS 通道的写使能。 |
| `ps_ram_write_addr` | 输出 | `[PS_RAM_ADDR_BITS-1:0] [0:3]` | 四个 PS 通道的写地址。 |
| `ps_ram_write_data` | 输出 | `[127:0] [0:3]` | 四个 PS 通道的写数据。 |
| `data_in` | 输入 | `signed [DATA_WIDTH-1:0] [0:SIZE-1]` | 阵列产生的部分和行。 |
| `ia_row_valid` | 输入 | 1 | 当前输入行有效。 |
| `ia_calc_done` | 输入 | 1 | 当前有效行完成最终累加。 |
| `ia_tile_start` | 输入 | 1 | 提前两个周期标记矩阵块首行；本模块未使用。 |
| `ia_l1_switch` | 输入 | 1 | 输入复用分组边界切换。 |
| `send_ia_trigger` | 输入 | 1 | 启动就绪输入分组的行输出。 |
| `ia_is_init_data` | 输入 | 1 | 当前有效行属于部分和初始化阶段。 |
| `replay_enable` | 输入 | 1 | 允许读取保存的中间部分和。 |
| `direct_final_stream` | 输入 | 1 | 最终结果直接送入输出流水；默认 `1'b0`。 |
| `frame_request` | 输入 | 1 | 请求检查帧存储资源；默认 `1'b0`。 |
| `frame_id` | 输入 | `[ ((FRAME_COUNT > 1) ? $clog2(FRAME_COUNT) : 1)-1:0 ]` | 帧物理槽号；默认 `'0`。 |
| `frame_accept` | 输入 | 1 | 帧命令已接收；默认 `1'b0`。 |
| `frame_rows` | 输入 | `[31:0]` | 帧有效行数；默认 `32'd0`。 |
| `frame_reserve_rows` | 输入 | `[31:0]` | 本次帧命令预留行数；默认 `32'd0`。 |
| `frame_word_cap` | 输入 | `[2:0]` | 每行最多使用的 128 位字数；默认 `3'd4`。 |
| `frame_init` | 输入 | 1 | 首次累加并初始化部分和；默认 `1'b0`。 |
| `frame_final` | 输入 | 1 | 执行最终累加并输出；默认 `1'b0`。 |
| `force_raw` | 输入 | 1 | 强制使用原始 32 位格式；默认 `1'b0`。 |
| `frame_ready` | 输出 | 1 | 存储可接收帧命令。 |
| `frame_pressure` | 输出 | 1 | 剩余存储空间需要提前结束切片。 |
| `frame_complete` | 输出 | 1 | 帧读写处理完成。 |
| `data_out` | 输出 | `signed [DATA_WIDTH-1:0] [0:SIZE-1]` | 回送阵列的部分和行。 |
| `acc_data_out` | 输出 | `signed [DATA_WIDTH-1:0] [0:SIZE-1]` | 最终累加结果行。 |
| `acc_data_valid` | 输出 | 1 | 最终累加结果行有效。 |
| `tile_calc_over` | 输出 | 1 | 最终输出矩阵块计算完成。 |
| `stream_calc_over` | 输出 | 1 | 最终输出流计算完成。 |
| `capacity_fault` | 输出 | 1 | 容量配置或存储访问超限。 |
| `replay_ready` | 输出 | 1 | 已保存帧可开始回放。 |
