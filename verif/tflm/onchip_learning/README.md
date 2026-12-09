# TFLM 数字识别片上微调仿真

本目录提供三组同任务、不同图像来源的少样本微调测试。固件以 C 语言选择训练样本并执行 LCV-QZO-Int 更新，C++ 接口调用 TFLM INT8 模型，PicoRV32 在生产 SoC 仿真平台中驱动 NPU 完成全连接推理、权重扰动、动量计算以及权重写回。

## 数据集

| 用例 | 图像来源 | 本地训练样本 | 独立评估样本 |
| --- | --- | ---: | ---: |
| USPS | 邮政信封中的 16×16 灰度手写数字 | 10 类 × 10 | 10 类 × 24 |
| MNIST-M | 叠加自然图像背景的 RGB 手写数字 | 10 类 × 10 | 10 类 × 24 |
| SVHN | 街景门牌中的 32×32 RGB 数字裁剪图 | 10 类 × 10 | 10 类 × 24 |

三组样本均转换为 8×8 单通道 INT8 输入。USPS 使用按类别固定随机种子的分层划分；MNIST-M 与 SVHN 分别从其训练划分和测试划分取样。SVHN 官方页面注明数据仅用于非商业用途。MNIST-M 发布页提供数据归档，但未列明数据许可。运行者应遵守各数据来源的使用条款，本项目不将原始数据副本加入版本库。

来源：

- [USPS 数据集说明与 OpenML 下载](https://www.openml.org/d/41082)
- [MNIST-M 数据集发布页](https://github.com/zumpchke/keras_mnistm/releases/tag/1.0)
- [SVHN 官方数据页](https://ufldl.stanford.edu/housenumbers/)
- [MNIST 数据镜像说明与 IDX 文件](https://github.com/cvdfoundation/mnist)

## 模型与训练过程

模型先使用 MNIST 的 60,000 张训练图像训练一个 64 输入、10 输出的全连接分类器，再导出为 INT8 TFLite。NPU 通过 TFLM 的全连接算子执行分类，并由 TFLM Softmax 生成数字类别概率。权重维度为 10×64，C 训练程序对其执行 10 步微调，每步采用 10 个类别均衡样本和 4 个扰动方向。每个用例执行 40 次硬件动量更新和 10 次硬件权重更新。

训练损失定义为目标类别概率的短缺量 `255 - p_q`，其中 `p_q` 是量化 Softmax 输出解码后的无符号概率值。仿真结果记录微调前后的平均损失、准确率、变化的权重数量、NPU 作业数量及运行周期。

## 运行

依赖 Python 3、NumPy、SciPy、Pillow、PyTorch、Verilator、GNU RISC-V 交叉编译器和仓库内的 TFLM、NMSIS-NN 及 PicoRV32 源码。默认交叉编译器路径适用于当前工作环境；其他环境可通过参数指定编译器。

首次运行会自动下载 MNIST、USPS、MNIST-M 与 SVHN 数据，生成基础模型和三组转换后输入。原始数据与转换文件保存在 `build/zo_onchip_learning/cache/`，不会加入版本库。

```sh
python3 verif/tflm/onchip_learning/run.py \
  --gcc /path/to/riscv64-unknown-elf-gcc \
  --jobs 8
```

公开数据、转换结果和固件目标文件缓存在 `build/zo_onchip_learning/cache/`。每次运行建立独立目录，并在其中保存 SoC 仿真日志、最终 TFLite 模型以及汇总文件。可以用 `--out` 与 `--cache` 指定其他 `build/` 子目录。

主要输出为 `summary.json`，每个用例的独立仿真报告位于相应目录下的 `result.json` 与 `sim/summary.json`。数据准备步骤也可单独执行：

```sh
python3 verif/tflm/onchip_learning/build_base.py \
  --out build/zo_onchip_learning/cache/base_model \
  --raw build/zo_onchip_learning/cache/raw/mnist

python3 verif/tflm/onchip_learning/prepare_data.py \
  --out build/zo_onchip_learning/cache/datasets \
  --raw build/zo_onchip_learning/cache/raw/domains \
  --model build/zo_onchip_learning/cache/base_model/mnist_8x8_fc_int8.tflite
```
