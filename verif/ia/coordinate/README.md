# IA 坐标候选验证

`run.py` 检查 IA 坐标候选的握手、取消、完整描述字段及坐标准备结果复用。VCS 运行四态场景，Verilator 运行二态场景；两者分别在 `build/verification/ia/coordinate/` 下创建独立目录。

```sh
python3 verif/ia/coordinate/run.py --backend vcs
python3 verif/ia/coordinate/run.py --backend verilator
```

`run_loader.py` 检查完整 IA Loader 的预取、缓存复用、请求阻塞和取消，分别支持普通任务和 `--ordered-job` 配置。该测试需要单线程构建，并与其他大型构建协调执行。
