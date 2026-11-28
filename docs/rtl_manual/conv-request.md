# 卷积请求与 AXI 读取

本分册说明卷积输入请求、预取、运行控制、共享算术以及 AXI 读取模块的接口与时序。各模块章节保留逐信号接口表、行为说明及相关插图。

| 章节 | 覆盖范围 | 模块数 |
|---|---|---:|
| [请求生成](conv-request/request.md) | `im2col/request` | 17 |
| [预取](conv-request/prefetch.md) | `im2col/prefetch` | 1 |
| [运行控制](conv-request/control.md) | `im2col/control` | 7 |
| [坐标与地址共享模块](conv-request/shared.md) | `im2col/shared` | 9 |
| [卷积根目录共享模块](conv-request/root.md) | `conv` 根目录共享辅助模块 | 6 |
| [AXI 读取](conv-request/axi-read.md) | `axi_read` | 6 |

图片可编辑源及导出图保存在 `figures/conv-request/` 目录；运行寄存器的完整接口表由相应模块章节链接。
