# 通用 RTL 模块

本章覆盖 `rtl/common` 下的 26 个模块，按算术、比较、逻辑和存储分类。分类图表示各源码目录的模块数量。

![通用模块分类](figures/common/common-categories.png)

[可编辑的分类图](figures/common/common-categories.drawio)

除存储模块外，本章模块均为组合逻辑，没有时钟、复位或握手，输出随输入及组合传播延迟变化。各模块结构图中的箭头概括传递到下一功能组的信号，其中包括直接传递的输入；多行表示不同生成条件下的可选实现。端口及精确条件见对应章节和 RTL。

## 模块索引

- [算术模块](common/arithmetic.md)：加法、减法、条件加一及结果比较。
- [比较模块](common/compare.md)：加和比较、相等与无符号大小比较。
- [逻辑模块](common/logic.md)：归并、独热检查和选择。
- [存储模块](common/memory.md)：`regfile`、伪双端口和单端口存储器及读写时序。
