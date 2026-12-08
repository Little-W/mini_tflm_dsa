#!/usr/bin/env bash
set -euo pipefail
root="${PS_CAPACITY_ROOT:?}"
base="${PS_CAPACITY_WORK:?}"
mkdir -p "$base/tmp"
export TMPDIR="$base/tmp" TMP="$base/tmp" TEMP="$base/tmp"
for mode in production nonpower; do
  if [[ "$mode" == production ]]; then list=sources.txt; else list=sources_nonpower.txt; fi
  mapfile -t sources < "$base/$list"
  sha256sum "${sources[@]}" > "$base/${mode}_before.sha256"
  "${PS_CAPACITY_VERILATOR:?}" \
    --binary --timing --assert -Wno-fatal --timescale 1ns/1ps --top-module tb_capacity \
    --Mdir "$base/obj_$mode" -j 1 "${sources[@]}" >"$base/${mode}_compile.log" 2>&1
  "$base/obj_$mode/Vtb_capacity" | tee "$base/${mode}_run.log"
  grep -q '^PS_CAPACITY_COMPARE_PASS' "$base/${mode}_run.log"
  sha256sum "${sources[@]}" > "$base/${mode}_after.sha256"
  cmp "$base/${mode}_before.sha256" "$base/${mode}_after.sha256"
done
for mode in concurrent large_concurrent production_v2 production_large_v2; do
  bash "$base/run_extended.sh" "$mode"
done
echo PS_CAPACITY_SYNC_TESTS_PASS
