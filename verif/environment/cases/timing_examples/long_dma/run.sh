#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
OUT="$ROOT/build/timing_examples/long_dma"
python3 "$ROOT/test/timing_examples/long_dma/prepare.py"
verilator --version > "$OUT/version.log"
verilator --binary --timing --assert -Wno-fatal --top-module long_dma_tb \
  -DSYNTHESIS=1 -DASIC_SYNTHESIS=1 -I"$ROOT/include" -I"$ROOT/asic/rtl" \
  --output-split 12000 --output-groups 0 -CFLAGS '-O1 -std=c++20' \
  -MAKEFLAGS 'OPT_FAST=-O1 OPT_SLOW=-O1 OPT_GLOBAL=-O1 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E' \
  --Mdir "$OUT/obj" -j 1 -f "$OUT/sources.f" > "$OUT/compile.log" 2> "$OUT/compile-stderr.log"
printf 'direct\n' > "$OUT/compile-job-id.txt"
"$OUT/obj/Vlong_dma_tb" +scenario=1 "+trace=$OUT/cold.csv" > "$OUT/cold.log" 2>&1
"$OUT/obj/Vlong_dma_tb" +scenario=2 "+trace=$OUT/error.csv" > "$OUT/error.log" 2>&1
python3 "$ROOT/test/timing_examples/long_dma/build_contract.py" > "$OUT/check.log"
