# TFLM 片上微调系统级仿真

本目录提供两组共 6 个端到端片上微调系统级仿真用例：原有的 3 组同任务数字识别单层微调（`digits` 套件），以及新增的 3 组跨领域多层实际神经网络片上微调（`real_nn` 套件）。固件以 C 语言管理训练样本与 LCV-QZO-Int 更新流程，C++ 桥接层通过 TFLM 双解释器（冻结骨干网络 + 可训练分类头）调用 INT8 模型，PicoRV32 在生产级 SoC 仿真平台中驱动 NPU 执行卷积、深度可分离卷积、平均池化、全连接、Softmax、权重在线扰动、硬件动量累计与权重原地写回。

## 数据集与用例

### 1. 数字识别单层微调套件（`--suite digits`）

| Case ID | 用例 | 图像来源 | 网络结构 | 本地训练样本 | 独立评估样本 |
| --- | --- | --- | --- | ---: | ---: |
| 1 | `usps` | 邮政信封中的 16×16 灰度手写数字 | `FC(64->10) -> Softmax` | 10 类 × 10 | 10 类 × 24 |
| 2 | `mnist_m` | 叠加自然图像背景的 RGB 手写数字 | `FC(64->10) -> Softmax` | 10 类 × 10 | 10 类 × 24 |
| 3 | `svhn` | 街景门牌中的 32×32 RGB 数字裁剪图 | `FC(64->10) -> Softmax` | 10 类 × 10 | 10 类 × 24 |

### 2. 多层实际神经网络微调套件（`--suite real_nn`）

| Case ID | 用例 | 公开数据集与场景 | TFLM + NPU 网络结构 | 可训练分类头 | 本地训练样本 | 独立评估样本 |
| --- | --- | --- | --- | ---: | ---: | ---: |
| 4 | `fashion_cnn` | Fashion-MNIST（传感器对比度/曝光偏移） | `Conv2D(1->4, 3×3, s2, ReLU) -> AvgPool2D(2×2) -> Reshape(64) -> FC(64->10) -> Softmax` | 640 B（10×64） | 10 类 × 10 | 10 类 × 12 |
| 5 | `kmnist_dscnn` | KMNIST（褪色纸张对比度偏移） | `Conv2D(1->4, 3×3, s2, ReLU) -> DepthwiseConv2D(3×3, ReLU) -> AvgPool2D(2×2) -> Reshape(64) -> FC(64->10) -> Softmax` | 640 B（10×64） | 10 类 × 10 | 10 类 × 12 |
| 6 | `uci_har_mlp` | UCI HAR 智能手机 IMU（跨受试者个性化，未见受试者 2） | `FC(64->32, ReLU) -> FC(32->6) -> Softmax` | 192 B（6×32） | 6 类 × 10 | 6 类 × 20 |

数字套件的样本均转换为 8×8 单通道 INT8 输入；`fashion_cnn` 与 `kmnist_dscnn` 使用 16×16 单通道 INT8 输入；`uci_har_mlp` 从 561 维实测加速度计与陀螺仪特征中按训练集 ANOVA F-score 选取前 64 维并量化为 INT8，直接针对测试集中未见受试者 2 进行跨用户个性化微调（无人工失真）。运行者应遵守各公开数据集的许可与使用条款，本仓库不提交任何原始数据副本。

数据来源：

- [USPS 数据集说明与 OpenML 下载](https://www.openml.org/d/41082)
- [MNIST-M 数据集发布页](https://github.com/zumpchke/keras_mnistm/releases/tag/1.0)
- [SVHN 官方数据页](https://ufldl.stanford.edu/housenumbers/)
- [MNIST 数据镜像说明与 IDX 文件](https://github.com/cvdfoundation/mnist)
- [Fashion-MNIST 官方仓库（MIT）](https://github.com/zalandoresearch/fashion-mnist)
- [KMNIST 官方数据页（CC BY-SA 4.0）](https://codh.rois.ac.jp/kmnist/dataset/kmnist/)
- [UCI HAR 数据集页（CC BY 4.0）](https://archive.ics.uci.edu/dataset/240/human+activity+recognition+using+smartphones)

## 模型与片上微调流程

- **双解释器执行架构**：对于多层网络用例，冻结的骨干网络（`backbone.tflite`）与可训练分类头（`head.tflite`）共享 96 KB TFLM Arena（各 48 KB）。评估阶段对每条样本执行完整 `backbone -> head` NPU 推理；训练阶段每步先在 `NPU_ZO_MODE_NORMAL` 下用骨干网络提取该批样本的 INT8 特征，再在 `NPU_ZO_PERTURB_ENABLE` 下对分类头执行 4 个 LFSR 方向的在线权重扰动评估，随后通过 4 次 `NPU_ZO_MODE_EMA` 和 1 次 `NPU_ZO_MODE_UPDATE` 完成动量累计与分类头权重原地更新。
- **训练损失与指标**：损失定义为目标类别概率短缺量 `255 - p_q`（`p_q` 为量化 Softmax 输出解码后的无符号概率值）。每个用例执行 10 步微调（共 50 次硬件更新命令：40 次 EMA + 10 次权重更新），结果记录微调前后的平均损失、独立评估集准确率、实际变更权重字节数、NPU 作业数与 SoC 总运行周期，并导出微调后的 `final_model.tflite`。

## 运行方式

依赖 Python 3、NumPy、SciPy、Pillow、PyTorch、Verilator、GNU RISC-V 交叉编译器以及仓库内的 TFLM、NMSIS-NN 与 PicoRV32 源码。

运行全部 6 个用例：

```sh
python3 verif/tflm/onchip_learning/run.py \
  --gcc /path/to/riscv64-unknown-elf-gcc \
  --jobs 8
```

仅运行新增的 3 个多层实际神经网络用例（或指定子集与复用已编译仿真器）：

```sh
python3 verif/tflm/onchip_learning/run.py \
  --suite real_nn \
  --gcc /path/to/riscv64-unknown-elf-gcc \
  --jobs 8
```

数据与模型准备步骤也可独立执行：

```sh
python3 verif/tflm/onchip_learning/prepare_real_nn_cases.py \
  --out build/zo_onchip_learning/cache/real_nn_datasets \
  --raw build/zo_onchip_learning/cache/raw/real_nn
```
