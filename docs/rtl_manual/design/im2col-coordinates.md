# 卷积前端的坐标计算与数据输出

[设计解读索引](README.md) · [上一篇：完整处理过程](conv-overview.md) · [下一篇：窗口缓存与复用](window-cache-reuse.md)

## 1. 问题与设计目标

卷积计算需要按照输出位置、卷积核位置和输入通道依次取得样本。
隐式 im2col 前端将这些样本组织成可供后续计算使用的二维分块，
同时按需读取原始输入张量。
它接收的分块起点是两个整数 `tile_p0` 和 `tile_q0`，
因此首先需要把整数还原成空间坐标、卷积核坐标及组内通道，
再计算输入地址或产生填充值。

输出空间位置使用 `p` 表示，累加位置使用 `q` 表示。
前端输出的每个样本为 16 位有符号数；
一次输出传输可以由多个 `LANES` 通道提供相邻的累加位置。
下文先说明完整的数学关系，再说明分块、快速计算和字边界。

接口和参数见 [conv_im2col_frontend.sv](../../../rtl/npu/conv/im2col/conv_im2col_frontend.sv#L22)，
配置字段见 [conv_im2col_pkg.sv](../../../rtl/npu/conv/conv_im2col_pkg.sv#L5)。

## 2. 两个索引各自表示什么

假设输出图像的高、宽为 `output_h` 和 `output_w`，
卷积核的高、宽为 `kernel_h` 和 `kernel_w`，
本次配置每组使用 `group_c` 个输入通道。
可用的输出位置总数与每个输出位置的累加长度分别为：

```text
P = output_h * output_w
Q = kernel_h * kernel_w * group_c
```

其中 `0 <= p < P`，`0 <= q < Q`。`P` 由输出图像的空间尺寸决定；
`Q` 由卷积核覆盖的空间位置数和每组通道数决定。
这些尺寸由配置提供，前端检查非零、通道范围及乘积溢出等条件。
配置检查见 [conv_im2col_geometry.sv](../../../rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv#L1271)。

例如，`output_w=2` 时，`p` 先沿输出列递增，列号到达最后一列后回到零，并把输出行号加一：

```text
oy = p / output_w
ox = p % output_w
```

这里 `/` 表示非负整数除法，`%` 表示对应余数。因此 `p=3` 对应 `(oy, ox)=(1, 1)`。
输出位置的顺序见[输入图像与展开矩阵索引图](../figures/conv/im2col-index-example.png)。

对于 `q`，每个卷积核位置先枚举本组全部通道：

```text
tap = q / group_c
ch  = q % group_c
ky  = tap / kernel_w
kx  = tap % kernel_w
```

`ch` 是本组内部的通道位置；同一个 `(ky, kx)` 下，`ch` 从零递增至 `group_c-1`。
本组的最后一个通道取完后，`ch` 回到零，`kx` 加一；
`kx` 到达卷积核最后一列后回到零，`ky` 加一。
这种次序使同一输入像素内的相邻通道可连续读取。

## 3. 通道组与输入张量

NHWC 表示按批次、图像行、图像列和通道的顺序存放。本前端处理一个批次：一个像素的 `input_c` 个通道相邻存放，接着存放下一个像素。
配置中 `input_c` 是输入张量每个像素的总通道数，
`group_c` 是本次计算所需的组内通道数，
`group_offset` 是该组第一个通道在像素内部的元素偏移。
因此访问的实际输入通道为：

```text
input_channel = group_offset + ch
```

配置检查要求 `group_offset + group_c <= input_c`。
地址计算直接使用配置中的 `group_offset`。
`tile_group` 是分块描述符携带的组序号，
参与判断能否提前计算后续窗口，不另外增加地址中的通道偏移。
组基址计算见 [conv_group_base_address.sv](../../../rtl/npu/conv/im2col/geometry/conv_group_base_address.sv#L15)，
描述符组序号见 [conv_im2col_descriptor.sv](../../../rtl/npu/conv/im2col/descriptor/conv_im2col_descriptor.sv#L1348)。

## 4. 从输出位置计算输入坐标

`stride_h` 和 `stride_w` 指定相邻输出位置的输入坐标间距；
`dilation_h` 和 `dilation_w` 指定卷积核内相邻采样位置的间距。
`pad_top` 和 `pad_left` 将采样坐标相对于输入图像向上、向左移动。
当前输入行、列坐标为：

```text
iy = oy * stride_h + ky * dilation_h - pad_top
ix = ox * stride_w + kx * dilation_w - pad_left
```

坐标允许出现负数。例如，`oy=0`、`ky=0`、`pad_top=1` 时，`iy=-1`；
这代表该位置落在输入图像上方，需要填充。
前端按阶段保存乘积、和值和减法借位，
再形成带符号的完整输入坐标。
对应实现见 [conv_im2col_geometry.sv](../../../rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv#L1166)
和 [坐标相加与填充](../../../rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv#L1237)。

一个坐标必须同时满足以下条件才能从输入张量读取：

```text
0 <= iy < input_h
0 <= ix < input_w
```

两组条件缺一不可。输入坐标越界时，当前有效输出位置产生数值零，
不将越界坐标当成有效输入地址读取。
滑动窗口示意见[卷积核与输入图像](../figures/conv/im2col-window-example.png)。

## 5. NHWC 字节地址

对有效坐标，先把二维像素位置转换为像素序号，再选择该像素中的输入通道：

```text
pixel_index   = iy * input_w + ix
element_index = pixel_index * input_c + group_offset + ch
byte_address  = input_base + element_index * element_bytes
```

8 位输入的 `element_bytes=1`；16 位输入的 `element_bytes=2`。前端将像素通道乘积与 `group_offset` 转换为字节数，
加到 `input_base` 得到组起始地址；
再加上 `ch` 对应的字节偏移，得到当前通道地址。
相关计算见 [组基址](../../../rtl/npu/conv/im2col/geometry/conv_group_base_address.sv#L15)
和 [通道地址](../../../rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv#L332)。

地址寄存器和地址加法采用 32 位；配置阶段另外检查输入张量尺寸
及基址加张量大小的溢出。16 位输入要求 `input_base` 两字节对齐，
并要求 `input_offset=0`。

## 6. 分块和输出次序

分块描述符指定以下范围：

| 字段 | 作用 |
|---|---|
| `tile_p0` | 分块的第一个输出空间位置。 |
| `tile_q0` | 分块的第一个累加位置。 |
| `tile_rows` | 本分块包含的输出位置数。 |
| `tile_cols` | 每个输出位置的分块列数；为零时使用 `SIZE`。 |
| `tile_slot` | 本分块写入的目标存储槽。 |

第 `r` 行、第 `c` 列对应 `p=tile_p0+r`、`q=tile_q0+c`。
同一 `r` 下先输出该行的各列，再进入下一行。`wr_row` 和 `wr_col` 是分块内的行号及本次输出的第一列；
`wr_data[lane]` 保存该通道的数据，`wr_mask[lane]` 标识有效通道。
一个传输覆盖的列数可能小于 `LANES`，
因为分块的最后一列、通道组的最后一个通道、有效累加范围、窄输出宽度或缓存字边界
可能先于通道数达到上限。

当 `wr_valid && wr_ready` 在时钟上升沿同时成立时，
本次输出被目标接收，前端再按实际输出列数推进。
如果 `tile_q0` 仍在有效累加范围内，
但请求列数延伸至 `Q` 之后，末尾列可输出零以填满分块。
`tile_rows` 的空间范围检查和起点比较见
[conv_descriptor_extent.sv](../../../rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_extent.sv#L32)；
零列数的处理见 [conv_im2col_descriptor.sv](../../../rtl/npu/conv/im2col/descriptor/conv_im2col_descriptor.sv#L1042)。

## 7. 输入数据格式和补零

对有效的 8 位样本，格式化模块将字节作为有符号数扩展至 9 位，
与 `input_offset[8:0]` 相加，保留 9 位结果，
再按结果符号扩展至 16 位。
`input_offset` 是加法偏移；配置会检查其允许范围。
对 16 位输入，模块直接选取对应的 16 位有符号样本。当位置需要补零或对应输出通道未被掩码选中时，
格式化模块输出零；补零值不再叠加 `input_offset`。
因此，`wr_mask` 表示该输出通道是否属于本次分块传输，
有效通道也可以输出图像边界之外所需的零值。
实现见 [conv_stream_formatter.sv](../../../rtl/npu/conv/im2col/stream/formatter/conv_stream_formatter.sv#L23)
及 [conv_im2col_sample_offsets.sv](../../../rtl/npu/conv/im2col/stream/formatter/conv_im2col_sample_offsets.sv#L16)。
字数据选择与输出格式见[样本格式处理流程](../figures/conv/sample-format-flow.png)。

## 8. 完整计算例子

设输入图像高、宽均为 3，每像素 `input_c=4`；
本组 `group_c=2`、`group_offset=1`。
卷积核为 2×2，`stride_h=stride_w=2`，
`dilation_h=dilation_w=1`，`pad_top=pad_left=1`。
配置指定 `output_h=output_w=2`，输入基址为 `0x100`。
使用 8 位输入、`input_offset=0`，
并令输入中每个字节的数值等于它相对 `input_base` 的字节偏移。
这些数值均处于 8 位有符号数的非负范围。由此得到 `P=2*2=4`、`Q=2*2*2=8`。
选取 `tile_p0=0`、`tile_q0=0`、`tile_rows=2`、`tile_cols=8`、`tile_slot=0`，
并令 `SIZE=16`、`LANES=2`、`BUS_WIDTH=32`、`LINE_BYTES=16`、`tile_narrow=0`。
本例的缓存读取字为 4 字节，表中每对有效字节地址都位于同一读取字内。
图中按以下步骤组织这一算例：先从输入像素中选择实际通道 1、2，再将输出位置 `p=1` 对应的窗口按核位置和组内通道排列，最后形成分块的矩阵行。下表按每对通道列出坐标及结果，括号中的两个数字分别对应 `ch=0` 和 `ch=1`。

![依次选择输入通道组、提取窗口及组成展开矩阵](../figures/design/im2col-coordinate-example.png)

图中绿色位置始终表示输入 `(iy,ix,c)=(0,1,2)` 的样本值 6：它在窗口内属于核位置 `(1,0)` 的组内通道 1，进入展开矩阵的 `p=1、q=5`。橙色格子表示补零。窗口内每个核位置先排列组内通道 0，再排列组内通道 1。
[可编辑图源](../figures/design/im2col-coordinate-example.drawio) · [SVG 图片](../figures/design/im2col-coordinate-example.svg)

下一图用同一组参数继续展示 `p=1、q=5` 的取数过程。① 在输出图、卷积核及通道条带中定位编号；② 将核位置放入窗口，得到输入 `(0,1)`；③ 在该像素的四个 NHWC 字节中选择实际通道 2，对应地址 `0x106` 和样本 6；④ 将相邻 `q=4、5` 的样本 5、6 映射到本次输出的两个通道。图中步骤说明数值和数据的对应关系，实际输出由握手控制。

![从p和q逐步定位输入字节并形成输出通道及位置字段](../figures/design/im2col-coordinate-steps.png)

[可编辑图源](../figures/design/im2col-coordinate-steps.drawio) · [SVG](../figures/design/im2col-coordinate-steps.svg)

| `p` | `q` | `(oy,ox)` | `(ky,kx)` | `(iy,ix)` | 两个字节地址 | 两个输出样本 |
|---|---|---|---|---|---|---|
| 0 | 0、1 | (0,0) | (0,0) | (-1,-1) | 不读取 | (0,0) |
| 0 | 2、3 | (0,0) | (0,1) | (-1,0) | 不读取 | (0,0) |
| 0 | 4、5 | (0,0) | (1,0) | (0,-1) | 不读取 | (0,0) |
| 0 | 6、7 | (0,0) | (1,1) | (0,0) | `0x101`、`0x102` | (1,2) |
| 1 | 0、1 | (0,1) | (0,0) | (-1,1) | 不读取 | (0,0) |
| 1 | 2、3 | (0,1) | (0,1) | (-1,2) | 不读取 | (0,0) |
| 1 | 4、5 | (0,1) | (1,0) | (0,1) | `0x105`、`0x106` | (5,6) |
| 1 | 6、7 | (0,1) | (1,1) | (0,2) | `0x109`、`0x10a` | (9,10) |

以 `p=1`、`q=5` 为例，`(oy,ox)=(0,1)`，
`tap=5//2=2`、`ch=1`，所以 `(ky,kx)=(1,0)`；`//` 表示取整数商。
输入坐标为 `(iy,ix)=(0,1)`，有效像素序号为 1；
元素偏移是 `1*4+1+1=6`，字节地址为 `0x106`，输出为 6。
相邻 `q=4` 使用同一像素内的通道 1，地址为 `0x105`。假设缓存数据可用且目标持续就绪，按 `q` 递增排列的分块结果为：

```text
wr_row=0: 0, 0, 0, 0, 0, 0, 1, 2
wr_row=1: 0, 0, 0, 0, 5, 6, 9, 10
```

在本例的通道范围和数据字边界下，每次传输可提供表中的一对样本，
`wr_col` 分别为 0、2、4、6，`wr_mask` 的两个有效位均为 1。
图中的 `p=1、q=4/5` 这一次输出对应 `wr_slot=0`、`wr_row=1`、`wr_col=4`、`wr_mask=11₂`，`wr_data[0]=5`、`wr_data[1]=6`。其后仍有 `q=6/7`，所以本次 `wr_last=0`。
如果缓存返回或目标接收延迟，传输之间的周期数会变化；样本顺序由实际被接收的输出确定。

## 9. 初始解码与相邻位置的快速计算

描述符的 `p`、`q` 可以从任意合法起点开始，因此前端保留能够处理一般数值的解码过程。
`P_WAIT`、`Q_WAIT`、`K_WAIT` 使用计数、商和余数寄存器，
以输出宽度、组通道数或卷积核宽度为边界递增，
直到计数到达目标位置。
状态选择见 [conv_im2col_state_control.sv](../../../rtl/npu/conv/im2col/control/conv_im2col_state_control.sv#L64)，
计数更新见 [conv_im2col_runtime_registers.sv](../../../rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv#L644)。

前端也保存先前输出的坐标，以及该位置是否处于最后一列。
如果新位置可直接从已保存位置得到，
可以使用相邻位置、行首回绕或已保存窗口信息，
减少重新计算初始坐标所需的工作。
当 `group_c` 为二次幂时，`q` 的商和余数可用移位与低位取得；
`group_c=3` 且 `q<27` 时存在专用快速计算。
卷积核宽度满足二次幂条件，或者宽度为 3 且 `tap<9` 时，
核行、核列也可采用对应快速路径。
满足硬件代码中列出的条件时采用这些快速计算，其余情况使用通用解码。

对已经开始输出的分块，位置推进还能利用相邻关系：
同一组内继续取数时，更新通道号和地址；
本组通道全部取完后，转至下一个卷积核位置；
普通相邻输出位置使 `ox` 增一、`ix` 增加 `stride_w`；最后一列输出完成后回到第一列，并使 `oy` 增一。
普通相邻核位置使 `kx` 增一、`ix` 增加 `dilation_w`。
卷积核列到末尾时，下一位置需要把 `kx` 归零并推进 `ky`；
分块一行结束时，恢复该行起始 `q` 对应的通道与卷积核位置，
并推进到下一个输出空间位置。
根据是否到达最后一列或组内最后一个通道，决定能否继续使用已准备的坐标与地址，
见 [conv_im2col_stream_control.sv](../../../rtl/npu/conv/im2col/stream/control/conv_im2col_stream_control.sv#L35)
和 [conv_im2col_runtime_registers.sv](../../../rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv#L188)。

## 10. 为什么保存地址和检查数据字边界

计算一个输入位置需要多次乘加、填充判断和地址组合。输出同一像素的相邻通道时，如果每个通道都重新进行完整计算，
会重复处理相同的空间坐标和像素地址。
前端保存当前通道地址、行起点和卷积核位置对应的组基址，
使后续输出可在条件满足时直接增加通道偏移，
或者从保存的行起点、下一卷积核地址继续。

缓存按数据字提供多个字节，格式化模块根据当前地址低位选择在该数据字中的起始字节。前端保存已返回的数据字及其地址，
后续位置命中该字时可以继续使用保存的数据。
本次输出不能把有效样本延伸到当前数据字之外；
达到字边界后，需要选择已有可用字或发出后续读取请求。
16 位样本占两个字节，因此其字内覆盖范围与 8 位样本不同。
当发生填充时，输出零不依赖缓存字。

逐通道字范围与掩码计算见 [conv_im2col_stream.sv](../../../rtl/npu/conv/im2col/stream/conv_im2col_stream.sv#L760)；
缓存字复用与读取请求的关系见[地址推进与数据复用图](../figures/conv/im2col-data-reuse.png)。
