#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$root"
dir=test/timing_examples/window_dma
out=build/timing_examples/window_dma
mkdir -p "$out"
verilator -O0 --binary --timing --assert --top-module window_tb --Mdir "$out/build-window" \
  "$dir/window_tb.sv" rtl/common/memory/regfile.v \
  rtl/npu/dma/window/conv_window_queue.sv rtl/npu/dma/window/conv_window_cols_range.sv \
  rtl/npu/dma/window/conv_window_cols_candidates.sv rtl/npu/dma/window/conv_window_cols_select.sv \
  rtl/npu/dma/window/conv_window_data_enable.sv rtl/npu/dma/window/conv_window_data_select.sv \
  rtl/npu/dma/window/conv_window_prepared_flag.sv > "$out/build-window.log" 2>&1
verilator -O0 --binary --timing --assert --top-module span_tb --Mdir "$out/build-span" \
  "$dir/span_tb.sv" rtl/npu/conv/axi_read/conv_axi_span_reader.sv > "$out/build-span.log" 2>&1
"$out/build-window/Vwindow_tb" > "$out/window-normal.log"
"$out/build-window/Vwindow_tb" +error > "$out/window-error.log"
"$out/build-span/Vspan_tb" > "$out/span-page.log"
python3 "$dir/check_wave.py"
printf 'Three simulations passed.\n'
