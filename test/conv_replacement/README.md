# 卷积请求轨迹与几何预测验证

本目录包含卷积请求轨迹生成、几何预测参考模型和预测器测试。
完整卷积 DMA 与 NPU 验证入口分别见 `test/conv_dma` 和 `test/conv_npu`。

```sh
python3 test/conv_replacement/trace_model.py
python3 test/conv_replacement/geometry_oracle.py
python3 test/conv_replacement/predictor_test.py --verilator verilator
```
