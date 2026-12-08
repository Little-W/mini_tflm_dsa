# 通道范围阈值共享验证

`run.py` 使用参考和候选源码目录，比较 1、2、4、8、16 通道及两种通道连续性配置下的全部范围输出。每种配置覆盖低位边界及 100,000 组随机输入，保存测试命令、输入摘要和日志。

`model.py` 核对 RTL 中参与变换的表达式，枚举四态逻辑组合以及前端 1 至 16 通道的阈值边界。该模型针对范围比较逻辑，不能替代完整前端仿真或物理实现检查。

```bash
python3 -B verif/conv/cases/group_range_threshold_share/run.py \
  --reference-root . --candidate-root <候选源码目录> --out build/verification/group_range_threshold_share
python3 -B verif/conv/cases/group_range_threshold_share/model.py \
  --reference-root . --candidate-root <候选源码目录> --out build/verification/group_range_threshold_share/model.json
```
