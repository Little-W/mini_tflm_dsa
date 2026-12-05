# 前端请求处理的复杂时序示例

本节使用 [conv_im2col_request_pipeline.sv](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv) 展示三个请求交互。
每个示例分别复位后运行，时钟上升沿保存状态。
图中横轴每两格为一个时钟周期；编号 2、4、6 分别对应仿真记录中各示例的 `1`、`2`、`3` 三个上升沿。
编号 0 的上升沿处于复位状态，编号 1 附近释放复位并准备输入。
输入在所需上升沿之前稳定，寄存器结果在该上升沿之后更新。
图中地址的阴影部分表示当前内容未指定；地址寄存器本身没有复位。

测试参数为 `p_registered=1`、`p_response_depth=2`、`p_word_shift=2`、`p_lookahead=0`、`p_future_request=1`。
本测试直接连接请求处理模块，由测试程序提供缓存接收条件和取消条件，图中时序按这些输入条件给出。
测试使用 Verilator 对真实模块运行；[运行入口](../../../verif/environment/cases/timing_examples/frontend/run.sh)、[测试程序](../../../verif/environment/cases/timing_examples/frontend/frontend_tb.sv)、[编译记录](../../../build/timing_examples/frontend/compile.log)及[逐周期记录](../../../build/timing_examples/frontend/simulation.log)均可查看。
记录中 `PRE` 表示上升沿之前，`POST` 表示上升沿之后；记录中的 `valid`、`ready`、`req_v`、`req_r` 分别对应图中的 `i_request_valid`、`i_cache_ready`、`o_request_valid`、`o_request_ready`。
`SAMPLE` 记录覆盖图中编号 0 至 7 的全部区间；偶数编号在上升沿之后采样，奇数编号在下降沿和输入更新之后采样。
图中显示的信号由[核对程序](../../../verif/environment/cases/timing_examples/frontend/check_waveforms.py)逐项检查，共核对 274 个信号值；六个未指定的地址值不作比较。

## 一、缓存接收旧请求并保存新请求

**前提。** 请求寄存器最初为空，地址 `0x100` 的请求先进入寄存器，缓存最初不接收。
随后输入地址 `0x200` 并使缓存能够接收；没有错误和取消。
图中 `o_preview_valid` 为预读接口提供有效指示，地址在保存边沿之后变更。

| 图中上升沿 | 上升沿之前 | 上升沿之后 |
|---:|---|---|
| 2 | `i_request_valid=1`，`o_request_ready=1`，地址为 `0x100`。 | `o_pending=1`，`o_cache_valid=1`，`o_address=0x100`。 |
| 4 | 缓存接收条件和新的请求有效同时为高；缓存看到旧地址 `0x100`。 | `o_pending` 保持为高，`o_address` 更新为 `0x200`。 |
| 6 | 缓存继续能够接收，输入不再提供请求。 | 缓存接收 `0x200`，`o_pending` 清零。 |

关键条件为 `capture_ready = !o_pending || i_cache_ready || i_cancel`。
上升沿 4 之前，`i_cache_ready=1` 使请求寄存器能够接替；旧地址在该边沿被缓存采样，新地址在该边沿之后可见。
`o_preview_valid` 在请求位置允许写入时也可能为高；它单独为高并不表示存在有效正式请求。
本例中 `o_preview_valid` 在上升沿 6 之后仍为高，而 `o_pending` 已清零。

![缓存接收旧请求并保存新请求](../figures/timing/frontend-replace.png)

[可编辑源](../figures/timing/frontend-replace.json5) · [SVG](../figures/timing/frontend-replace.svg) · [离线查看](../figures/timing/frontend-replace.html)

本例对应 [请求处理 RTL](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv)、[运行入口](../../../verif/environment/cases/timing_examples/frontend/run.sh)和[仿真记录](../../../build/timing_examples/frontend/simulation.log)中的 `replace1` 至 `replace3`。

## 二、取消尚未发送的请求并保存下一请求

**前提。** 地址 `0x300` 已保存，缓存不接收。
测试随后直接将 `i_cancel` 置高，同时提供地址 `0x400`。
前端的一种实际用途是复用已存在的数据字；是否满足复用条件由上游逻辑决定，本例只验证请求处理模块收到取消条件后的行为。
实际取消条件的形成可参考 [conv_descriptor_read_state.sv](../../../rtl/npu/conv/im2col/descriptor/address/conv_descriptor_read_state.sv)。

| 图中上升沿 | 上升沿之前 | 上升沿之后 |
|---:|---|---|
| 2 | 输入请求有效，地址为 `0x300`，缓存不接收。 | 保存 `0x300`，请求对缓存有效。 |
| 4 | `i_cancel=1`，`o_cache_valid=0`，新地址为 `0x400`。 | 保存 `0x400`，`o_pending` 保持为高；取消条件仍为高，缓存请求仍被抑制。 |
| 6 | 取消条件已撤销，缓存能够接收，输入请求无效。 | 缓存接收 `0x400`，`o_pending` 清零。 |

`o_cache_valid = o_pending && !i_cancel`，因此取消条件为高期间，旧请求不会由此接口送入缓存。
`i_cancel` 还使 `capture_ready` 为高；此时新请求有效，所以请求位置可以在上升沿 4 保存新地址。
撤销取消条件之前，新保存的 `0x400` 同样不会对缓存显示为有效。

![取消待发送请求并保存下一请求](../figures/timing/frontend-cancel.png)

[可编辑源](../figures/timing/frontend-cancel.json5) · [SVG](../figures/timing/frontend-cancel.svg) · [离线查看](../figures/timing/frontend-cancel.html)

本例对应 [请求处理 RTL](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv)、[运行入口](../../../verif/environment/cases/timing_examples/frontend/run.sh)和[仿真记录](../../../build/timing_examples/frontend/simulation.log)中的 `cancel1` 至 `cancel3`。

## 三、提前保存请求后避免重复保存

**前提。** 当前运行项正在等待已有数据，`i_wait=1`、`i_future=1`，行请求没有占用请求寄存器。
缓存暂不接收，待提前保存的地址为 `0x500`。
提前请求条件由真实子模块 [conv_im2col_future_request.sv](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_future_request.sv) 产生。
图中 `future_issue` 和 `future_preissued` 是请求处理模块内部的实际信号。

| 图中上升沿 | 上升沿之前 | 上升沿之后 |
|---:|---|---|
| 2 | `future_issue=1`，请求位置为空。 | 保存 `0x500`，`o_pending=1`，`future_preissued=1`。 |
| 4 | 普通输入 `i_request_valid=1`，但 `future_preissued=1`，因此 `o_request_valid=0`；`i_advance=1`。 | 已保存请求保持；提前发出标志清零。 |
| 6 | 输入等待条件和普通请求已撤销，`i_cache_ready=1`。 | 缓存接收 `0x500`，`o_pending` 清零。 |

上升沿 4 之前，`o_request_ready=1` 可以表示运行项对应请求已提前保存，并不表示另一个请求进入寄存器。
测试程序将 `i_wait`、`i_future` 和 `i_request_valid` 保持到上升沿之后的下一个下降沿。
因此上升沿 4 后标志清零时，`future_issue` 和 `o_request_valid` 会暂时再次为高；此时缓存仍不接收、请求位置仍被占用，`o_request_ready=0`，并且下降沿之前没有新的上升沿保存重复请求。
下降沿后测试撤销这些输入，再于上升沿 6 接收已保存请求。

![提前保存请求后避免重复保存](../figures/timing/frontend-future.png)

[可编辑源](../figures/timing/frontend-future.json5) · [SVG](../figures/timing/frontend-future.svg) · [离线查看](../figures/timing/frontend-future.html)

本例对应 [请求处理 RTL](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv)、[运行入口](../../../verif/environment/cases/timing_examples/frontend/run.sh)和[仿真记录](../../../build/timing_examples/frontend/simulation.log)中的 `future1` 至 `future3`。
