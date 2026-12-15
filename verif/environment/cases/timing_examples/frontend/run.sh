#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"
OUT=build/timing_examples/frontend
mkdir -p "$OUT"
verilator --binary --timing --assert -O0 -Wno-TIMESCALEMOD --top-module frontend_tb --Mdir "$OUT/obj" \
  rtl/npu/conv/im2col/conv_im2col_pkg.sv \
  rtl/common/logic/all_reduce.sv rtl/common/logic/zero_reduce.sv \
  rtl/common/arithmetic/conditional_increment.sv \
  rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_format_match.sv \
  rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_lookahead_issue.sv \
  rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_row_lookahead.sv \
  rtl/npu/conv/im2col/request/pipeline/conv_im2col_future_request.sv \
  rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_preissued.sv \
  rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_write_enable.sv \
  rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_data_select.sv \
  rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_payload.sv \
  rtl/npu/conv/im2col/request/pipeline/conv_request_index_register.sv \
  rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv \
  test/timing_examples/frontend/frontend_tb.sv > "$OUT/compile.log" 2>&1
"$OUT/obj/Vfrontend_tb" | tee "$OUT/simulation.log"
