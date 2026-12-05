# 长场景逐周期记录与时序图

## 时钟与采样

每个场景保存完整CSV。`cycle` 为连续的十进制上升沿编号，`phase` 分为 `pre`、`post`，每个编号各有一行。`pre` 记录上升沿之前已经稳定的输入及组合结果，`post` 记录该上升沿之后寄存器和组合结果已经稳定的值。10 ns周期可在上升沿前1 ns及后1 ns采样。

外部刺激在下降沿改变。CSV中的 `clk` 在 `pre` 行为0，在 `post` 行为1。图中每个周期分为两段，分别使用该周期的 `pre`、`post` 数据；时钟上升沿位于两段之间。寄存器结果显示在产生该结果的上升沿之后。采样时间用于获取稳定值，不表示器件传播延迟。

事件编号采用发生握手的上升沿：`valid && ready` 在 `pre` 行成立时，事件记在该行的 `cycle`。寄存结果从同一编号的 `post` 行查看。

## 场景说明文件

每个测试目录提供 `trace_contract.json`，采用如下结构。文件路径相对于工程根目录，`end` 为包含在图中的最后一个周期。

```json
{
  "version": 1,
  "cases": [
    {
      "id": "dma-cold-hit",
      "title": "冷缓存填充与后续命中",
      "csv": "build/timing_examples/long_dma/cold.csv",
      "clock_period_ns": 10,
      "parameters": {"BUS_WIDTH": 32, "WINDOW_LANES": 16},
      "signals": [
        {"column": "rst_n", "name": "rst_n", "width": 1, "group": "配置"},
        {"column": "arvalid", "name": "arvalid", "width": 1, "group": "AXI"},
        {"column": "araddr", "name": "araddr", "width": 32,
         "radix": 16, "valid": "arvalid", "group": "AXI"}
      ],
      "events": [{"cycle": 12, "name": "接受第一个读取地址"}],
      "views": [
        {"id": "address", "title": "地址接收与等待",
         "start": 8, "end": 19,
         "columns": ["rst_n", "arvalid", "araddr"]}
      ]
    }
  ]
}
```

`signals` 只列真实端口或内部信号，`name` 保留RTL英文名称。`column` 可以使用便于CSV记录的列名。位宽为1时使用 `0`、`1`、`x`、`z`；总线按 `radix` 解析，十六进制可以带 `0x` 前缀。状态编码可附 `labels` 对象，将整数编码映射到真实状态名。`valid` 指定数据的有效条件列；该条件为0时，在图中显示未指定区域。

`views` 用于生成正文中的关键阶段图，通常每幅覆盖8至16个连续周期。每个窗口使用原始绝对编号。完整WaveJSON、SVG与离线HTML保留所有周期；完整图较宽时，通过离线页面横向滚动和缩放阅读。图中使用RTL局部名称，名称重复时保留实例层级；契约始终记录完整采样名称。半周期的总线采样使用小写字母标记，较长的数据使用独立编号，同名 `.data.json` 保存数值映射。

检查程序逐项核对图源中的时钟、有效位、总线值与CSV。结果文件另外记录数据比较数量、握手与稳定性检查、任务完成数量、事件周期、RTL摘要和实际运行命令。
