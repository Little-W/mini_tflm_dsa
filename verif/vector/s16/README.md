# INT16 向量验证

本目录包含正式 RTL 的 INT16 测试入口、测试台及参考数据生成程序。所有生成文件和编译输出保存在项目的 `build` 目录内。

## 参考数据

```sh
python3 -B verif/vector/s16/generate_vectors.py
```

生成目录中的 `vectors.json` 记录输入和输出摘要。深度卷积数据包含 270 组通道数据和 32 组宽通道数据，后者共 784 个输出；池化数据包含 12 组。参考数据来自项目保存的改良 NMSIS 结果，本次生成只进行重排。

## 正式 RTL 测试

```sh
python3 -B verif/vector/s16/run.py --mode formal --case engine \
  --vectors build/verification/vector/s16/向量目录 --jobs 1
python3 -B verif/vector/s16/run.py --mode formal --case real_top --jobs 1
```

`engine` 测试使用正式共享量化模块和共享存储，检查深度卷积、八种故障与恢复、全部参考数据以及池化结果。`real_top` 测试使用正式顶层，显式启用 INT16 空间运算能力，检查两个连续任务、输出数据、跨页访问和中断确认。

`--case` 还支持目录中列出的单元测试名称，`--lint-only` 只进行静态检查。`linear` 测试入口需要完成诊断处理后才能运行。运行目录记录源文件摘要、工具版本和摘要、构建参数、日志以及结果；任何未经处理的工具诊断会使测试失败。

## 写回与窗口错误检查

```sh
python3 -B verif/vector/s16/run_bridge_window_checks.py \
  --bridge-source rtl/npu/conv/vector/s16_output_dma_bridge.sv \
  --verilator /path/to/verilator
```

写回测试检查写响应、背压、错误、中止、清除和复位；窗口测试检查部分响应后的错误、输出背压以及多个窗口的退休。`--bridge-source` 可指定待检查的桥接模块，运行目录保留输入摘要、工具信息及完整日志。
