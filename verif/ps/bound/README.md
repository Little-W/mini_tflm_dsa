# 部分和范围检查

入口检查有符号 INT8 权重的部分和范围，继续使用项目中的 C++ 测试源与公开驱动头文件。
普通权重与打包权重采用独立整数参考计算，并保留填充字节、输入端点以及非法参数检查。
成功结果要求程序返回零、JSON 中的 `passed=true`，并且全部检查数量和四种格式数量均为正数。

```sh
python3 -B verif/ps/bound/run.py
python3 -B verif/ps/bound/run.py --prepared /absolute/path/to/prepared/models
```

指定 prepared 模型时，继续检查 MNIST、VWW、KWS 和 ResNet8 的 Conv 与
FullyConnected 常量权重，遍历完整输入区间及所有保留的 K 前缀。
四个模型均须产生检查记录，普通格式与打包格式的范围结果须一致。

默认创建独立 build 运行目录；`--out` 可指定空的 build 子目录。
源文件和 prepared 模型保持只读，工作目录、编译对象、日志及工具临时文件均位于 build。
