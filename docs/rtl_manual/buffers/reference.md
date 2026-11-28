# 缓冲与共享存储 RTL：模块参考

本文档覆盖 `rtl/npu/buffers` 下的全部 13 个 SystemVerilog 文件。IA 表示输入数据，PS 表示部分和。地址单位、有效周期和物理分配方式应按具体模块解释；参数默认值以相应模块的声明为准。架构图中的双向箭头汇总读写请求及返回数据。

各模块的功能、参数、端口表和插图见[模块索引](../buffers.md)。顶层四个文件为 `ps_buffer.sv`、`ia_ps_channel_ram.sv`、`ia_ps_shared_ram.sv` 和 `vector_shared_store.sv`；`partial_sum/` 包含两个文件，`shared/` 包含七个文件。目录外的 `ps_frame_store`、`regfile` 和 `smic40_sram_1r1w` 按本目录实际例化关系说明。
