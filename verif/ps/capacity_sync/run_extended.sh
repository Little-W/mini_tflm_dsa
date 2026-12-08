#!/usr/bin/env bash
set -euo pipefail
root="${PS_CAPACITY_ROOT:?}"
base="${PS_CAPACITY_WORK:?}"
mode="$1"
case "$mode" in
  standard) flags=(); runargs=(); cpp="$root/verif/ps/raw_store/main.cpp"; source_file=extended_sources.txt;;
  large) flags=(-GMAX_FRAME_ROWS=256); runargs=(large); cpp="$root/verif/ps/raw_store/main.cpp"; source_file=extended_sources.txt;;
  concurrent) flags=(); runargs=(); cpp="$base/concurrent.cpp"; source_file=extended_sources.txt;;
  large_concurrent) flags=(-GMAX_FRAME_ROWS=256); runargs=(large); cpp="$base/concurrent.cpp"; source_file=extended_sources.txt;;
  production|production_v2) flags=(-GMAX_FRAME_ROWS=256); runargs=(); cpp="$base/production_concurrent.cpp"; source_file=production_sources.txt;;
  production_large|production_large_v2) flags=(-GMAX_FRAME_ROWS=256); runargs=(large); cpp="$base/production_concurrent.cpp"; source_file=production_large_sources.txt;;
  *) echo 'unsupported mode' >&2; exit 1;;
esac
out="$base/extended_$mode"
mkdir -p "$out/tmp"
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
mapfile -t sources < "$base/$source_file"
sources+=("$cpp" "$base/prepare_extended.py" "$base/candidate.sv" "$root/rtl/npu/ps_compact/ps_frame_store.sv")
sha256sum "${sources[@]}" > "$out/inputs_before.sha256"
"${PS_CAPACITY_VERILATOR:?}" \
  --cc --exe --build --assert -Wno-fatal -DPS_COMPARE_REFERENCE "${flags[@]}" \
  --top-module ps_raw_store_tb --Mdir "$out/obj" -j 1 \
  -CFLAGS '-std=c++20 -O1 -fsanitize=undefined' -LDFLAGS '-fsanitize=undefined' \
  "${sources[@]:0:${#sources[@]}-3}" >"$out/compile.log" 2>&1
"$out/obj/Vps_raw_store_tb" "${runargs[@]}" | tee "$out/run.log"
grep -q '^RAW_STORE_PASS' "$out/run.log"
sha256sum "${sources[@]}" > "$out/inputs_after.sha256"
cmp "$out/inputs_before.sha256" "$out/inputs_after.sha256"
