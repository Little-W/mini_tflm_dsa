# 描述符运行阶段与下游接收条件

`conv_descriptor_phase_context` 同时提供完整阶段条件和独立于下游接收能力的阶段候选。保存字、填充与缓存响应分别使用同一套运行状态译码；空闲提交按照描述符检查状态选择。

`conv_descriptor_run_admission` 共用这些阶段候选，分别形成普通接收、准备项提交和空槽提前接收结果。两个 `conv_descriptor_output_accept` 实例把下游接收能力、列末条件及完整输出类型放在五输入函数内，随后与配置和快速描述符许可合并。所有公开接收和提交周期保持一致。

## 运行

```bash
python3 test/frontend_pipeline/check_response_admission.py --out build/descriptor_output_admission/ports
python3 test/descriptor_output_admission/check.py --out build/descriptor_output_admission/connected
python3 test/frontend_pipeline/check_future_request_scope.py --out build/descriptor_output_admission/future_scope
python3 test/descriptor_output_admission/measure.py --out build/descriptor_output_admission/mapping
```

## 完整逻辑检查

原有阶段和接收端口完成 7 项形式检查及 57,344 次四态比较。新的阶段候选和实际接收、提交关系完成 4 项形式检查及 32,768 次四态比较。所有控制输入独立变化，包含状态组合、描述符检查、首字等待、输出背压、缓存响应以及准备槽状态，实际输入位逐位覆盖 `0/1/X/Z`。

真实前端连接下，等待阶段提前读取与最后输出、描述符接收、首字读取和提交之间的 12 项互斥关系全部成立。两种运行入口与 6 个可满足请求来源均完成检查。

## 阶段条件至真实结果寄存器

| 描述符寄存 | 参考逻辑 LUT | 当前逻辑 LUT | 参考最长级数 | 当前最长级数 | 下游接收条件参考级数 | 下游接收条件当前级数 |
|---|---:|---:|---:|---:|---:|---:|
| 关闭 | 18 | 12 | 4 | 5 | 4 | 2 |
| 启用 | 20 | 14 | 6 | 5 | 6 | 2 |

生产模式启用描述符寄存。列末条件至结果仍为 2 级，快速复用、配置接收及静态许可至结果各为 1 级。测量包含完整阶段模块和接收模块，19 个独立输入及两个公开结果均连接寄存器，完整组合图无环，映射功能比较通过。

逐项形式、四态、真实连接和来源散列保存在 `validation.json`；完整资源与各输入深度保存在 `mapping.json`。
