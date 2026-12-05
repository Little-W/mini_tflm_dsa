# PS 存储的 SoC 模型测试

`run.py` 在完整 SoC 仿真中执行已准备的模型输入，并检查模型输出、任务状态和 PS 数据。`--configs raw adaptive --kind both` 包含两种存储配置以及性能和逐层检查。

运行需要已准备的模型目录、Verilator、RISC-V GCC、主机编译工具及指定版本的 PicoRV32 源码。所有新输出写入 `--out` 下独立的 `run-*` 目录，实际路径由 `OUTPUT_DIRECTORY` 显示。

`--reuse-from <目录>` 只读取已有运行目录或模拟器构建目录。工具核对当前源码、依赖、参数和模拟器摘要后，在新的运行目录重新执行全部所选任务。指定 `--firmware-root` 时，该目录作为只读输入，必须包含与当前源码和参数匹配的固件。`--resume` 不支持恢复已完成任务。
