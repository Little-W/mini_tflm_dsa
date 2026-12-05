# `ps_capacity_limits`

根据静态参数构建容量表。每行按四个 128 位字计算，表项为 `min(p_max_rows, floor(banks × floor((p_bank_bytes/16)/frames)/4))`。支持的存储体数量为 `p_total_banks-1`、`p_total_banks-2` 和 `p_total_banks-4`。`i_frames` 为零时 `o_frames_fit` 为高；`i_bank_count` 为零时两个输出均为高。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `i_frame_rows` | 输入 | `p_rows_width` | 一个待保留部分和帧的有效行数。 |
| `i_frames` | 输入 | `p_frames_width` | 同时保留的部分和帧数，用于索引容量表。 |
| `i_bank_count` | 输入 | 32 | 分配给部分和的物理存储块数。 |
| `i_frame_slice_tiles` | 输入 | 32 | 单条帧命令沿流式行方向处理的矩阵块数。 |
| `i_use_frame_commands` | 输入 | 1 | 置位时允许切片块数参与单命令容量检查。 |
| `o_frames_fit` | 输出 | 1 | 全部活动帧的行数满足所选存储体的容量，或满足上述空集合条件。 |
| `o_admission_fit` | 输出 | 1 | 单命令行数或允许的切片块数满足容量，或存储体数量为零。 |
