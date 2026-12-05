# 矩阵任务控制与部分和帧调度

本章描述 `rtl/npu/control` 中的六个模块。`SIZE` 是阵列边长，`REG_WIDTH` 是配置和地址位宽；参数默认值属于综合配置。模块间的实例连接以当前 RTL 为准。

| 模块 | 功能 |
|---|---|
| [`npu_controller`](control/npu_controller.md) | 检查任务配置，控制输入和驻留操作数发送并报告完成。 |
| [`ps_window_scheduler`](control/ps_window_scheduler.md) | 调度部分和帧，保存累加进度并生成帧命令。 |
| [`npu_ia_issue_select`](control/npu_ia_issue_select.md) | 通过组合逻辑判断是否允许发送输入组。 |
| [`ps_capacity_limits`](control/ps_capacity_limits.md) | 检查部分和帧及单命令的物理存储容量。 |
| [`ps_scheduler_any`](control/ps_scheduler_any.md) | 对候选标记执行逻辑或归并。 |
| [`ps_scheduler_priority`](control/ps_scheduler_priority.md) | 选择最低编号的有效候选帧。 |
