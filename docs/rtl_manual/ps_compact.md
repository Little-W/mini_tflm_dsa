# 部分和帧存储与自适应编码

本章覆盖 `rtl/npu/ps_compact` 下的 10 个 SystemVerilog 模块。每行包含 16 个 32 位元素，元素 `i` 位于行向量的 `[i*32 +: 32]`。各页面列出模块行为、参数及逐信号端口声明；声明位宽 `1` 表示未声明位范围的单比特端口，数组维度单独列出，方向均相对于所属模块。

| 模块 | 功能 |
|---|---|
| [`ps_frame_store`](ps_compact/ps_frame_store.md) | 部分和帧存储、读取与回放。 |
| [`ps_adaptive_encoder`](ps_compact/ps_adaptive_encoder.md) | 独立的部分和行自适应编码器。 |
| [`ps_adaptive_decoder`](ps_compact/ps_adaptive_decoder.md) | 独立的部分和行自适应解码器。 |
| [`ps_frame_address_increment`](ps_compact/ps_frame_address_increment.md) | 行地址递增。 |
| [`ps_frame_prepare_branch`](ps_compact/ps_frame_prepare_branch.md) | 判断各分支是否允许准备帧命令。 |
| [`ps_frame_prepare_enable`](ps_compact/ps_frame_prepare_enable.md) | 帧命令准备使能。 |
| [`ps_frame_ready_select`](ps_compact/ps_frame_ready_select.md) | 选择帧请求的接收条件。 |
| [`ps_frame_read_enable`](ps_compact/ps_frame_read_enable.md) | 帧读取使能选择。 |
| [`ps_raw_address`](ps_compact/ps_raw_address.md) | 线性存储位置到块地址的转换。 |
| [`ps_frame_store_capacity`](ps_compact/ps_frame_store_capacity.md) | 实际行和预留行的容量检查。 |

后七个模块均为组合逻辑。`ps_frame_store` 当前的存储通路以及独立编解码器之间的关系见各模块页面。
