# Continuous NPU computation timing

Run from the repository root:

```sh
python3 test/timing_examples/long_compute/run.py
```

The example executes two tasks on the same `npu_top` instance without an intervening reset:

1. INT8 GEMM: 16 output rows, 16 output channels and reduction length 16.
2. INT8 Conv2D: NHWC input 4×4×1, 3×3 kernel, stride 1, padding 1 and four output channels.

Both tasks use signed integer inputs and weights, signed 32-bit bias, round-to-nearest-even division by 32 and signed INT8 clipping. The Python reference computes every output using scalar dot products. The SystemVerilog scenario compares all 131072 memory words after each task, including output data and unchanged memory outside the destination. It also checks output byte counts, drained AXI transactions, successful status, completion persistence during receiver delay and exactly one completion assertion and acceptance per task.

The generator reuses the current verified NPU instantiation and compilation source list. Its separate AXI memory retains rising-edge transaction accounting and drives external ready and response signals on falling edges. Deterministic memory waits exercise AR, AW and W backpressure. Control and configuration inputs also change on falling edges. Production RTL and existing tests remain unchanged.

All generated files are under `build/timing_examples/long_compute`:

- [trace.csv](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/trace.csv): every cycle, with `pre` at rising edge minus 1 ns and `post` at rising edge plus 1 ns.
- [trace_contract.json](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/trace_contract.json): version 1 signal descriptions, actual events and suggested ten-cycle views.
- [trace_analysis.json](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/trace_analysis.json): detailed sampling descriptions and per-task event lists.
- [validation.json](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/validation.json): independent CSV transaction, payload stability and input stability checks.
- [execution.json](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/execution.json): exact build/run commands, return codes, source SHA-256 values, tool version and Git revision.
- [tb_long_compute.sv](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/tb_long_compute.sv), [axi_memory.sv](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/axi_memory.sv), `job*_config.mem`, `job*_init.mem`, `job*_golden.mem`: complete generated simulation inputs.
- [build.log](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/build.log), [run.log](/media/proj_tmp/tflm_ai_dsa/build/timing_examples/long_compute/run.log): actual Verilator compilation and execution output.

Handshake events refer to the rising edge whose `pre` sample has both valid and ready asserted. `done_assert_post` identifies the edge producing a completion assertion, visible in its `post` sample. `completion_latency_cycles` measures accepted start to that assertion; `acceptance_latency_cycles` includes the receiver's completion wait. The scenario's `JOB_PASS` log records when the falling-edge control process observes completion.
