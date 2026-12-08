# 部分和帧容量候选对照

此测试将当前 `ps_frame_store` 与显式提供的 `ps_frame_store_candidate` 逐周期比较。测试覆盖生产参数、非二次幂帧数、多行帧、帧复用、请求取消和同时读写。扩展测试使用独立存储模型核对回放数据。

```sh
python3 verif/ps/capacity_sync/run.py \
  --candidate build/verification/task_cfg_mulshare_round23/ps_capacity_sync/candidate.sv \
  --out build/verification/ps_capacity_sync_regression \
  --verilator /path/to/verilator
```

输出目录必须是尚不存在的 `build/` 子目录。脚本使用单个编译任务，记录输入摘要、测试日志和 `summary.json`。`check_four_state_model.py` 检查配置与复位条件的四态抽象模型，以及一组有限参数下的容量算术；它不运行四态 RTL 仿真。
