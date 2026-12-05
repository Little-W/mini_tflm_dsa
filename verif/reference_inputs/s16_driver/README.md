# INT16 向量驱动接口草案

此目录提供独立的资格检查和执行分发程序。调用者提供已经识别的设备信息、可供 DMA 使用的字节地址、张量元数据，以及 TFLM 生成的逐通道乘数和移位量。输入、输出和参数缓冲区必须在执行期间保持有效；CPU 指针和 DMA 地址应访问相同的数据。

## 设备能力

- 保持 `0x0b8` 的既有能力信息及版本不变。
- 扩展能力寄存器使用字节地址 `0x0f8`，bit 0 表示符合 NMSIS 数值规则的 INT16 深度卷积，bit 1 表示 INT16 池化。
- 仅在调用者确认设备支持读取此地址时访问扩展寄存器。扩展位为零、读取失败或者设备未被识别时执行软件参考函数。
- `VECTOR_OP` 的 bit 8 表示 INT16 空间输入与输出。深度卷积偏置为每通道一个小端 INT64，并且首地址满足 8 字节对齐。

## 检查与执行

当前草案仅处理单批次。多批次请求直接交给软件参考函数，保留各批次的输入和输出。深度卷积要求通道倍数为 1、输入及输出通道数相同、量化零点为零，并使用 INT16 输入、INT8 权重和可选 INT64 偏置。每个乘数必须非负，每个移位量在 −31 至 30 范围内。偏置需要留出最坏乘积和所需的 INT64 数值范围。

池化要求输入和输出的量化零点相同、scale 的绝对差不大于 `1e-6`，并且每个窗口至少覆盖一个输入位置。程序检查有效地址区间、数据对齐和输出缓冲区与输入及参数缓冲区之间的独立性。

调用者应提前检查 TFLM 张量类型、量化参数和可访问内存。硬件执行前，平台必须确认 CPU 指针和 DMA 地址访问相同数据，保证偏置和量化数组对 CPU 可见，并取得全部输入、权重、偏置、量化数组和输出缓冲区的排他保护，禁止 CPU 和其他 DMA 修改这些数据；保护覆盖全部通道检查和硬件执行，直至 DMA 停止。保护函数无法提供此保证时，整个任务使用软件函数。多批次任务直接使用软件函数。

非一致性缓存系统应提供发送前和完成后的缓存处理函数。发送前函数负责使输入和参数对 DMA 可见，并保护输出缓冲区及其相邻缓存行；完成后函数负责使 DMA 输出对 CPU 可见。硬件函数仅在写回完成且 DMA 停止后返回成功。启动后的失败保留排他保护，由调用者确认 DMA 已停止后释放，且不再自动执行软件函数。

## 运行测试

从项目根目录执行：

```sh
t="$PWD/drivers/tflm/tflm/tflite-micro"
g="$t/tensorflow/lite/micro/tools/make/downloads/gemmlowp"
d="$PWD/test/matrix_area_opt/s16_driver"
gcc -std=c11 -Wall -Wextra -Werror -I. -c "$d/s16_driver.c" -o "$d/s16_driver.o"
g++ -std=c++17 -O2 -Wall -Wextra -Werror -I. -I"$t" -I"$g" \
  "$d/test_s16_driver.cpp" "$d/s16_driver.o" \
  "$t/tensorflow/lite/kernels/internal/common.cc" -o "$d/test_s16_driver" -lm
"$d/test_s16_driver"
```

测试中的设备使用模拟回调，数值计算调用仓库中的 TFLM 参考函数。正式设备能力位需要在完整硬件实现及系统测试通过后启用。

## 正式驱动接口及 NMSIS 包装

`formal_candidate/` 保存正式驱动的独立副本，INT16 空间运算通过既有 `dsa_vector_config_t` 和 `dsa_vector_execute()` 提交。`s16_nmsis_adapter.c` 提供与该驱动相连的执行回调，以及 NMSIS INT16 深度卷积的范围检查。具备扩展能力的硬件须按 NMSIS 规则将 Q31 乘数舍入至 Q15，再完成有符号缩放和限幅。移位量须在 −31 至 7 范围内，并且偏置与最坏乘积和处于 −2^47 至 2^47−1 范围内；其他情况保留调用者提供的 NMSIS 软件函数。

模拟寄存器测试编译并运行独立副本中的 `dsa_accel.c`：

```sh
d="$PWD/test/matrix_area_opt/s16_driver"
gcc -std=c11 -O1 -Wall -Wextra -Werror -DDSA_MMIO_CUSTOM -DDSA_VECTOR_TIMEOUT=5 \
  -DDSA_VECTOR_ALLOW_PROTECTED_S16=1 \
  -I"$d/formal_candidate" "$d/formal_candidate/dsa_accel.c" \
  "$d/test_formal_mmio.c" -o "$d/test_formal_mmio"
"$d/test_formal_mmio"
```

`test_integrated_nmsis.cpp` 将资格检查、NMSIS 软件函数、正式驱动副本和模拟寄存器组合测试。`compare_tflm_nmsis.cpp` 分别调用仓库中的两种深度卷积函数，检查兼容量化参数的结果。

`s16_nmsis_bind.c` 使用 NMSIS 现有参数、张量维度及数据指针构造请求；平台负责提供 CPU 指针到 DMA 地址的转换函数。Prepare 阶段应保存输入、输出与权重的量化信息，并检查所有权重零点；仅在全部权重零点为零时允许对应请求进入硬件资格检查。绑定失败时应直接调用原有 NMSIS 内核。

正式驱动副本默认禁止空间 INT16 启动。仅在平台已实现并验证排他保护及范围检查后，才可通过 `DSA_VECTOR_ALLOW_PROTECTED_S16=1` 启用受保护调用。`dsa_vector_execute_marked` 报告启动寄存器是否已写入，确保启动后的错误不会触发软件重复执行。
