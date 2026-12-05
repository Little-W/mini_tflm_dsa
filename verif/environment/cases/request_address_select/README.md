# 请求地址的末级选择

`conv_request_address_select` 将下一核位置、下一行和连续读取地址先按选择位归并，再将描述符地址与当前地址加入最终结果。完整的五路掩码与或语义保持，包括多个选择位同时有效，以及输入包含 X 或 Z 的情况。该模块用于 `conv_im2col_request_context.u_saved_address`，不增加寄存器或处理周期。

## 验证范围

- 选择器在 1、16、32、64 位下分别证明全部输出与五路掩码表达式、原分组选择器相等，不限制选择位互斥。
- 单个结果位穷举五个选择位和五个数据位的全部 1,048,576 种四态组合。
- 64 位选择器检查 8,192 组完整输入，325 个输入位均覆盖 0、1、X、Z。
- 完整请求上下文在坐标宽度 33、35、40 位，缓存行 16、128 字节，以及描述符寄存开关的 12 种组合下证明全部输出相等，并完成 8,192 组完整输入四态比较。

共完成 16 项形式证明和 1,064,960 次四态比较。请求的地址、像素、索引、输入行、输出行、纪元和索引有效位均纳入完整上下文检查。

## 寄存器之间的映射结果

输入和输出使用真实寄存器，测量包含所有输入位与完整 32 位结果。映射目标为 Xilinx 7 系列 LUT6 结构，设置 6,667 ps 目标延迟和 300 ps 导线估计延迟。

| 结构 | 逻辑 LUT | 触发器 | 全部路径最长级数 | 描述符地址到结果 | 描述符选择位到结果 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 五路通用分组选择 | 96 | 197 | 2 | 2 | 2 |
| 请求地址末级选择 | 64 | 197 | 2 | 1 | 1 |

两项映射的连接图均完整且不存在组合环路。该局部测量用于确认地址选择段的资源和深度，完整前端及 SoC 的组合级数由相应整体测量报告给出。

## 运行方法

在仓库根目录配置 Yosys/slang 和 Icarus 环境后运行：

```bash
python3 test/request_address_select/check.py --out /tmp/request_address/helper
python3 test/frontend_pipeline/check_request_context.py --out /tmp/request_address/context
python3 test/request_address_select/measure.py --out /tmp/request_address/mapping
python3 test/request_address_select/collect.py --reports /tmp/request_address --out test/request_address_select/validation.json
```

`validation.json` 保存参数、完整输入覆盖统计、资源计数、路径深度和所有生产源文件的 SHA-256。
