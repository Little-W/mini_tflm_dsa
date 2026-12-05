# 验证用例

本目录集中保存回归用例、测试台、参考模型及统一运行工具。按验证对象使用 `dma/`、`cache/`、`axi/`、`compute/`、`vector/`、`conv/`、`ia/`、`ps/`、`shared/`、`capacity/`、`arithmetic/`、`tflm/`、`performance/` 和 `asic/` 分组；共享运行适配器放在 `adapters/`，管理工具的单元测试放在 `tests/`。

`cases.json` 定义已登记的用例及其入口。使用以下命令从仓库根目录查看和运行：

```bash
make case-list
make case-inventory
make case-run CASE_ID=dma.abort CASE_ARGS='--verilator /path/to/verilator'
python3 verif/case_manager.py run dma.window_coalesce --seed 1 --bus-width 64
python3 verif/case_manager.py results --case dma.window_coalesce
python3 verif/case_manager.py run tflm.prepared_lifecycle --input sim=/path/to/simulator --input prepared=/path/to/models
```

用例运行目录、临时文件、二进制文件及日志位于 `build/verification/`。每次运行创建独立目录，并保存 `result.json` 与 `run.log`。测试入口负责检查数值、握手、比较数量及实际通过标志；管理工具检查入口退出状态和管理输入摘要。

`inventory` 供整理其余入口使用。源码快照、实验目录和生成目录均保留，并在清点结果中标明；只有已登记的用例可以由 `run` 执行。项目中的 `veri/` 继续提供 UVM 环境和仿真工具，公共观察器位于 `verif/monitors/support/`。
