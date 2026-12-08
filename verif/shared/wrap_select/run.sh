#!/usr/bin/env bash
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
out="$root/build/verification/round26/vivado_warnings/wrap_select/reproducible"
mkdir -p "$out/ccache"
export CCACHE_DIR="$out/ccache"
verilator --binary --timing -Wno-fatal --top-module tb_wrap_select \
  --Mdir "$out/obj" \
  "$root/rtl/npu/conv/im2col/geometry/conv_im2col_wrap_update_select.sv" \
  "$root/verif/shared/wrap_select/tb_wrap_select.sv" > "$out/build.log" 2>&1
"$out/obj/Vtb_wrap_select" > "$out/run.log" 2>&1
cat "$out/run.log"
