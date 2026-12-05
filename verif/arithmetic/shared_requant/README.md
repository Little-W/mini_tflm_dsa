# 共享重量化验证管理

本目录管理共享重量化的 NMSIS 数值、请求仲裁以及固定矩阵周期检查，
与同级的独立通道测试分别运行。生产 RTL 和测试项目目录均保持不变。

## 输入与覆盖

管理入口读取原项目目录中的测试清单和固定参考：

```text
test/common_area_opt/shared_requant/standard/cases.json
test/common_area_opt/shared_requant/standard/golden_cycles.json
test/common_area_opt/shared_requant/standard/golden_cycles_v2.json
test/common_area_opt/shared_requant/standard/reference/matrix_cycle_2.bin.gz
test/common_area_opt/shared_requant/standard/reference/matrix_cycle_16.bin.gz
```

这些文件只读。目录中的 NMSIS C++ 生成程序、宿主兼容头文件和共享测试台
保存了原验证源码，NMSIS 计算继续使用项目中的现有头文件。

| 项目 | 覆盖 |
| --- | --- |
| `nmsis_1/2/3/16` | 分别使用 1、2、3、16 个计算通道；每项 201784 个 NMSIS INT16 样本；保留 INT8 计算、背压、仲裁、取消标签和模式切换 |
| `matrix_cycle_2/16` | 2 或 16 个计算通道；逐周期检查 ready、valid、数据以及 WS、IS、INT8、INT16 模式 |

所有六项均保留。`--case all` 严格要求完整共享请求接口，包括 INT16 请求、
返回及取消端口。所选 RTL 缺少任意要求时会明确失败。

## 正式 RTL 的矩阵周期检查

当前正式模块保留旧矩阵输入接口，并使用共享乘法器；宽位输入在旧接口中置零。
矩阵周期检查先检查所需参数和端口，再检查独立固定输入参考。
固定参考的 seed、压缩数据摘要、解压后摘要、周期数以及硬件参数均须一致。
运行后还会比较实际逐拍输入摘要和输出观测摘要。

```sh
python3 -B verif/arithmetic/shared_requant/run.py --case matrix_cycle_2
python3 -B verif/arithmetic/shared_requant/run.py --case matrix_cycle_16
python3 -B verif/arithmetic/shared_requant/run.py --list
```

固定矩阵周期检查使用 seed=978451。其他 seed 可用于 NMSIS 数值和仲裁项目，
矩阵周期项目要求使用其固定参考 seed。
当前正式模块没有完整 INT16 扩展握手，因此不能用其执行全部六项。

完整共享接口的独立工程可通过 `--rtl-root` 指定。该选项要求完整 RTL 工程根目录，
依赖也从该工程读取，避免混入另一目录的实现。

```sh
python3 -B verif/arithmetic/shared_requant/run.py --case all \
  --rtl-root /absolute/path/to/complete/rtl/project \
  --out build/verification/arithmetic/shared_requant_full
```

省略 `--out` 时创建独立 build 运行目录；指定时该目录必须尚不存在。
生成参考数据、压缩数据、测试程序、编译对象、日志及临时文件均保存在 build 内。
每项结果保存工具、源文件、固定参考和二进制文件摘要。

## 共享乘法器逐周期比较

两种参数接收方式均与固定参考实现逐周期比较。VCS 检查数值、使能暂停和
X/Z 输入；Verilator 检查相同的二态数值及使能序列。

```sh
python3 verif/case_manager.py run arithmetic.requant_multiplier_vcs
python3 verif/case_manager.py run arithmetic.requant_multiplier_verilator
```

验证结果、输入摘要、编译日志和仿真日志均保存在 `build/verification/cases/`。

## 原始参考管理

两个管理工具分别复现固定原实现，以及按原记录摘要复制相关源码。
它们要求明确指定源目录和新的 build 输出目录，保持已有参考数据不变。

```sh
python3 -B verif/arithmetic/shared_requant/capture_golden.py \
  --source-root /absolute/path/to/original/project --out build/reference_reproduction
python3 -B verif/arithmetic/shared_requant/archive_original_sources.py \
  --source-root /absolute/path/to/original/project --out build/reference_sources
```

复现工具检查原实现 RTL 摘要，并使用已有固定输入和周期记录验证结果。
输出保存至新的目录，不更新原项目目录中的 JSON 或压缩参考文件。
