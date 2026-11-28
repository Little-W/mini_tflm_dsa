# 卷积窗口复用与外部读取验证

从仓库根目录运行：

```sh
python3 test/conv_reuse/run.py
```

测试使用实际卷积前端和 AXI 存储模型，检查输出元素、窗口数据复用、任务切换、旁路和填充，并统计外部读取字节。报告与日志写入 `build/conv_reuse/`。

真实模型的输入几何与驱动分块可通过 `python3 test/conv_reuse/analyze_ia_geometry.py` 分析。IA 数据复用设计的评审见 [IA_REUSE_DESIGN_REVIEW.md](IA_REUSE_DESIGN_REVIEW.md)。
