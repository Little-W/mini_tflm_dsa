# 完整长周期交互场景

[返回时序索引](README.md)

本节记录当前RTL的三个完整仿真场景，包含复位、配置、请求等待、实际数据返回和结束状态。完整图保留所有周期，离线页面支持横向滚动、缩放和编辑；正文放大关键阶段，使用相同的绝对周期编号。

| 场景 | 完整记录 | 主要过程 | 完整交互图 |
| --- | --- | --- | --- |
| 冷缓存与多通道返回 | C0至C146，共147周期 | 四项窗口排队、128字节填充、输出暂停、后续命中及全部返回 | [离线页面](../figures/timing/long-dma-cold-hit-full.html) · [SVG](../figures/timing/long-dma-cold-hit-full.svg) · [可编辑源文件](../figures/timing/long-dma-cold-hit-full.json5) |
| 读取错误与重新配置恢复 | C0至C199，共200周期 | AXI错误拍、四项错误响应排空、新配置及成功返回 | [离线页面](../figures/timing/long-dma-error-recovery-full.html) · [SVG](../figures/timing/long-dma-error-recovery-full.svg) · [可编辑源文件](../figures/timing/long-dma-error-recovery-full.json5) |
| NPU连续执行GEMM和普通卷积 | C0至C1325，共1326周期 | 启动、实际读取与计算、量化、写回、完成保持及下一任务 | [离线页面](../figures/timing/long-npu-gemm-conv-full.html) · [SVG](../figures/timing/long-npu-gemm-conv-full.svg) · [可编辑源文件](../figures/timing/long-npu-gemm-conv-full.json5) |

## 1. 周期、数据及显示方法

仿真时钟周期为10 ns。每个上升沿之前1 ns记录 `PRE`，之后1 ns记录 `POST`；外部刺激在下降沿改变。图中每个周期的左半段为 `PRE`，右半段为 `POST`，上升沿位于两者之间。`valid && ready` 在 `PRE` 同时成立时，该上升沿接收一次传输，寄存结果从同编号的 `POST` 查看。

信号使用RTL局部名称，完整实例层级见各场景的信号说明。阴影区域表示该时刻未展示有效载荷，数据有效条件由相应的 `valid` 指示。地址、原始数据和掩码使用十六进制；窗口行号、通道索引、维度及队列计数使用十进制。

`vA`、`vB` 等为较长数据的显示编号；`a`、`b` 等标出边界上的半周期采样。编号在每张图内独立，对应数值保存在同名 `.data.json` 中，原始值及位宽也可从CSV和信号说明查看。[全部阶段图与数据映射](long-scenarios-assets.md)提供每幅图的源文件、SVG、PNG和离线页面。

## 2. 冷缓存填充、多通道返回与连续命中

### 2.1 参数及数据组织

实际模块为 `axi_dual_block_dma`，内部连接窗口队列、卷积前端、缓存和AXI读取模块。窗口队列深度为4，窗口宽度为16通道；缓存为16组、每组2路、每行128字节，容量4 KiB；外部AXI接口为32位。描述符、行地址和缓存请求均经过寄存边界，缓存响应深度为2。

输入为NHWC格式的 `5×5×64` INT8张量，基址为 `0x1000`；卷积核为 `3×3`，步长为1，输出为 `3×3`。四个请求均选择输出位置 `p=4`，各返回16个通道，依次选择 `q=320、336、352、368`。这些请求对应输入像素 `(y=2,x=3)` 的四组通道。

| 通道索引q | 像素内通道 | 原始数据字节地址 |
| --- | --- | --- |
| 320 | 0至15 | `0x1340`至`0x134f` |
| 336 | 16至31 | `0x1350`至`0x135f` |
| 352 | 32至47 | `0x1360`至`0x136f` |
| 368 | 48至63 | `0x1370`至`0x137f` |

一次缓存读取取得128位原始INT8数据，窗口响应将16个样本分别符号扩展为16位，响应掩码为 `0xffff`。图中同时显示通道0与通道15，仿真逐一检查全部16个样本。地址 `a` 的输入字节为 `((a*29) ^ (a>>4) ^ (a>>8) ^ 0x5a) & 0xff`。

### 2.2 完整事件顺序

| 周期 | 实际事件 |
| --- | --- |
| C6 | 接收配置。 |
| C8、C10、C12、C14 | 依次接收四项带标签的窗口请求，队列最多保存4项。 |
| C37 | 第一次正式缓存查询发生缺失，准备填充该缓存行。 |
| C44 | 接收地址为 `0x1300` 的AXI读取请求，突发长度为32拍。 |
| C45至C81 | 完成32次读取数据传输，拍间包含存储模型给出的空隙。 |
| C90 | 接收第一组16通道响应；之前的响应暂停期间，数据、掩码、末拍和标签保持稳定。 |
| C105、C124、C143 | 后续三组通道命中缓存并依次被接收。 |
| C146 | 完整记录结束，四项请求均已返回。 |

32位接口每拍提供4字节，32拍填充128字节缓存行；该行覆盖 `0x1300`至`0x137f`。四个窗口请求使用其中后64字节。此次地址通道暂停2周期，窗口响应暂停4周期；有效的AXI读数据均被立即接收。

![配置与四个窗口排队](../figures/timing/long-dma-cold-hit-request-queue.png)

![缓存缺失与AXI地址接收](../figures/timing/long-dma-cold-hit-miss-address.png)

![填充结束及缓存返回](../figures/timing/long-dma-cold-hit-fill-end.png)

![输出暂停及首个窗口响应](../figures/timing/long-dma-cold-hit-response-stall.png)

![后续通道块命中缓存](../figures/timing/long-dma-cold-hit-subsequent-hit.png)

[完整CSV](../../../build/timing_examples/long_dma/cold.csv) · [信号与参数](../../../build/timing_examples/long_dma/trace_contract.json) · [检查结果](../../../build/timing_examples/long_dma/checks.json)

## 3. 读取错误、队列排空及重新配置恢复

本场景使用相同的真实DMA集成模块，先接收四项窗口请求，在第一个AXI突发的第六个有效返回拍注入错误，再完成错误响应和重新配置。恢复期间 `rst_n` 保持为1。

| 周期 | 实际事件 |
| --- | --- |
| C6 | 接收初始配置。 |
| C9、C11、C13、C15 | 接收四项窗口请求。 |
| C44 | 接收第一个AXI读取地址。 |
| C51 | 第六个有效返回拍携带读取错误。 |
| C81 | 首个突发的数据全部返回。 |
| C88至C91 | 标签0、1、2、3的四项错误响应依次被接收，掩码为0，错误标记和末拍均有效。 |
| C97 | 接收新配置。 |
| C99、C101 | 接收两项新的窗口请求。 |
| C135至C172 | 完成恢复后的第二次缓存行填充。 |
| C177、C196 | 两组正确数据依次被接收，逐项检查32个样本。 |

本场景共有64个AXI返回拍，其中一个拍带错误。四项错误响应完成后，新的配置清除相关错误状态，后续请求正常执行。

![AXI返回错误拍](../figures/timing/long-dma-error-recovery-error-beat.png)

![错误响应顺序与队列排空](../figures/timing/long-dma-error-recovery-error-drain.png)

![保持复位释放并重新配置](../figures/timing/long-dma-error-recovery-reconfigure.png)

![恢复后的正确响应及完成](../figures/timing/long-dma-error-recovery-recovery-complete.png)

[完整CSV](../../../build/timing_examples/long_dma/error.csv) · [测试程序与运行方法](../../../verif/environment/cases/timing_examples/long_dma/README.md)

## 4. NPU连续计算、量化与写回

### 4.1 计算任务及外部条件

本场景使用真实 `npu_top` 完成两项数值计算。矩阵阵列为 `16×16`，AXI接口为64位，共享存储为9个4 KiB存储体，窗口缓存为64 KiB。外接仿真RAM为131072个32位字，即512 KiB。存储模型按测试程序插入读取地址等待和数据空隙，写地址与写数据也会暂停接收。

| 任务 | 工作量 | 实际输出 | 从启动接收到完成首次可见 |
| --- | --- | --- | --- |
| GEMM | `M=16,N=16,K=16` | 256个INT8结果 | C9至C367，共359个周期编号 |
| 普通卷积 | `4×4×1`输入，`3×3`卷积核，填充1，步长1，4个输出通道 | `4×4×4`，64个INT8结果 | C379至C1310，共932个周期编号 |

每项任务均用独立整数参考计算生成预期结果，并比较整个RAM的131072个字，检查输出区域以及其他地址的内容。

### 4.2 启动、计算与量化

GEMM在C9接收启动，随后完成参数寄存、偏置和权重读取、输入供给、阵列计算与量化。卷积任务在C379接收启动，包含窗口生成、有效输入与填充值的处理。

![GEMM配置与启动](../figures/timing/long-npu-gemm-conv-job1-configuration.png)

![GEMM阵列输入](../figures/timing/long-npu-gemm-conv-job1-array.png)

![GEMM累加结果与量化返回](../figures/timing/long-npu-gemm-conv-job1-quant-transfer.png)

此配置在输出阶段加偏置。图中的 `acc_data_out[0]` 为阵列原始乘加结果，通道0的偏置为−9；参考结果按 `clip(RNE((acc_raw-9)/32),-128,127)` 计算，其中RNE为最邻近偶数舍入。

下表中的计算数值采用十进制。

| 任务 | 首个原始累加结果及周期 | 偏置 | 量化结果及周期 | 观测周期间隔 |
| --- | --- | --- | --- | --- |
| GEMM | 73，C208 POST | −9 | 2，C216 POST | 8 |
| 普通卷积 | 1，C1169 POST | −9 | 0，C1177 POST | 8 |

两个任务各有16项通道0的累加与量化结果逐一对应，32项数值均通过检查，并且每一对相隔8周期。上图的边界标记 `a` 对应C218 POST的原始累加值80，`b` 对应同周期的量化值2。

![普通卷积的累加与量化返回](../figures/timing/long-npu-gemm-conv-job2-quant-transfer.png)

### 4.3 写回、完成保持与后续任务

| 任务 | AR/R握手数 | AW/W/B握手数 | 有效写入字节 | 最后B响应 | 完成首次可见 | 完成被接收 |
| --- | --- | --- | --- | --- | --- | --- |
| GEMM | 3/72 | 16/32/16 | 256 | C364 | C367 POST | C372 |
| 普通卷积 | 15/20 | 16/24/16 | 64 | C1307 | C1310 POST | C1315 |

GEMM和卷积的写地址通道分别等待90和72周期，写数据通道分别等待18和10周期。测试确认所有外部事务完成后才产生完成状态，并检查 `done_valid` 在等待 `done_ready` 时保持，最终每项任务恰好完成一次。

![GEMM写地址与写数据等待](../figures/timing/long-npu-gemm-conv-job1-write.png)

![GEMM写响应完成及完成保持](../figures/timing/long-npu-gemm-conv-job1-completion.png)

![下一项普通卷积的配置与启动](../figures/timing/long-npu-gemm-conv-job2-configuration.png)

![普通卷积完成与接收](../figures/timing/long-npu-gemm-conv-job2-completion.png)

[完整CSV](../../../build/timing_examples/long_compute/trace.csv) · [参数及信号说明](../../../build/timing_examples/long_compute/trace_contract.json) · [数值和协议检查](../../../build/timing_examples/long_compute/validation.json) · [运行命令与源码摘要](../../../build/timing_examples/long_compute/execution.json)

## 5. 图源、检查与复现

三个场景均采用Verilator 5.040实际执行。图源由完整CSV生成，官方WaveDrom 3.6.2完成严格语法检查和渲染；完整图保留全部周期，32幅阶段图对应明确的周期范围。图源逐半周期检查180686个显示值；另有96个DMA输出样本、32项通道0量化对应数据，以及两个计算任务的整个RAM比较。

- [全部图形、可编辑源文件和数据映射](long-scenarios-assets.md)。
- [DMA数据检查](../../../build/timing_examples/long_dma/checks.json)、[计算数据检查](../../../build/timing_examples/long_compute/validation.json)。
- [时序图值检查](../../../build/timing_examples/long_render/render-validation.json)、[量化对应检查](../../../build/timing_examples/long_render/quantization-data-check.json)。
- [采样与信号说明格式](../../../verif/environment/cases/timing_examples/long_trace_schema.md)。
- [独立复核](../../../build/timing_examples/long_review/README.md)。

在工程根目录重新运行测试：

```bash
bash verif/environment/cases/timing_examples/long_dma/run.sh
python3 verif/environment/cases/timing_examples/long_compute/run.py
python3 verif/environment/cases/timing_examples/long_waveform_checks.py --trace build/timing_examples/long_compute/trace.csv
python3 verif/environment/cases/timing_examples/long_waveforms.py build/timing_examples/long_dma/trace_contract.json --check
python3 verif/environment/cases/timing_examples/long_waveforms.py build/timing_examples/long_compute/trace_contract.json --check
```

图形导出使用[静态字体来源与摘要](../../../build/timing_examples/long_render/font-source.json)中记录的Noto Sans CJK SC Medium；时序资料包同时保留字体和[许可](../../../build/timing_examples/long_render/NotoSansCJK-LICENSE.txt)。例如重新导出GEMM写回阶段：

```bash
node verif/environment/cases/timing_examples/long_render.mjs docs/rtl_manual/figures/timing/long-npu-gemm-conv-job1-write.json5
```
