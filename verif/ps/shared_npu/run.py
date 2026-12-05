#!/usr/bin/env python3
"""Verify configurable IA/PS banks through the complete GEMM/im2col datapath."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / 'veri/sim'))
from verif.conv.npu import run as npu
from build_paths import resolve_build_directory, tool_environment


def input_bank_count(manifest, *, mode, lhs_s16, requested_banks=1):
    """根据实际输入格式选择满足共享读带宽的输入存储块数量。"""
    compact_enable = manifest.get("ia_compact_enable")
    if compact_enable not in (0, 1):
        raise RuntimeError("Simulator must record IA_COMPACT_ENABLE as zero or one")
    # IS 读取 INT8 权重流，WS 读取左操作数；非紧凑格式需要两个存储块。
    compact = bool(compact_enable and (mode or not lhs_s16))
    minimum = 1 if compact else 2
    return max(requested_banks, minimum)


def configure(directory, *, banks, r, w, control=0, bank_bytes=2048, bank_count=7, sync_tiling=False):
    path = directory / "config.mem"
    words = [int(value, 16) for value in path.read_text().split()]
    rows, cols = (words[5], words[3]) if words[8] else (words[3], words[5])
    row_tiles, col_tiles = (rows + 15) // 16, (cols + 15) // 16
    row_groups, col_groups = (row_tiles + r - 1) // r, (col_tiles + w - 1) // w
    words[6], words[7] = r, w
    words[30] = row_groups | (col_groups << 16)
    words[31] = ((row_tiles - 1) % r + 1) | (((col_tiles - 1) % w + 1) << 16)
    words[61], words[62] = control, banks
    path.write_text("".join(f"{value:08x}\n" for value in words))
    metadata = json.loads((directory / "case.json").read_text())
    if sync_tiling:
        metadata["requested_r"], metadata["requested_w"] = r, w
        metadata["tiling"] = dict(ia_reuse=r, w_reuse=w, row_groups=row_groups,
                                  col_groups=col_groups, row_tail_tiles=(row_tiles-1)%r+1,
                                  col_tail_tiles=(col_tiles-1)%w+1)
    metadata["shared_memory"] = dict(total_bytes=bank_bytes*bank_count, bank_bytes=bank_bytes,
        ia_banks=banks, ps_banks=bank_count-banks, r=r, w=w, ps_control=control)
    (directory / "case.json").write_text(json.dumps(metadata, indent=2) + "\n")
    return directory


def zero_operands(directory):
    words = [int(value, 16) for value in (directory / "config.mem").read_text().split()]
    image = npu.load_sparse(directory / "init.mem")
    for address, count in ((words[14], words[3]*words[4]),
                           (words[15], words[5]*words[4]),
                           (words[16], words[5]*4)):
        image[address:address+count] = bytes(count)
    golden = bytearray(image)
    for row in range(words[3]):
        address = words[17] + row * words[20]
        golden[address:address+words[5]] = bytes([words[23] & 255]) * words[5]
    npu.sparse_mem(directory / "init.mem", image)
    npu.sparse_mem(directory / "golden.mem", golden)
    npu.accumulator_mem(directory / "acc.mem", [0] * (words[3]*words[5]))


def generate(out):
    out.mkdir(parents=True, exist_ok=True)
    cases = []
    reference = npu.make_reference(out)

    def gemm(name, mode, banks, r, w, *, control=0, red=35, s16=False,
             out16=False, stream_rows=None, stream_cols=None, error=0):
        sr = 16*r + 5 if stream_rows is None else stream_rows
        sc = 16*w + 3 if stream_cols is None else stream_cols
        rows, cols = (sc, sr) if mode else (sr, sc)
        if error == 0:
            banks, r = 2, min(r, 4)
        directory = npu.precision_task(out, 16, name=name, rows=rows,
            reduction=red, columns=cols, dataflow=mode, lhs_s16=s16,
            output_s16=out16, expected_error=error)
        cases.append(configure(directory, banks=banks, r=r, w=w, control=control, sync_tiling=True))
        return directory

    for mode in (0, 1):
        flow = "is" if mode else "ws"
        for index, (banks, r, w, control) in enumerate(((1,4,2,1), (1,4,4,0),
                                     (2,8,1,1), (2,8,3,6),
                                     (2,8,5,10), (2,8,3,7),
                                     (4,8,1,0), (4,16,5,6),
                                     (4,16,7,10))):
            gemm(f"s8_{flow}_case{index}_b2_r4_w{w}_c{control}",
                 mode, banks, r, w, control=control)
        for index, (banks, r) in enumerate(((1,4), (2,8), (4,16))):
            gemm(f"single_k_{flow}_case{index}_b2_r4", mode, banks, r, 4,
                 red=16, control=1)
        gemm(f"single_k_large_directory_{flow}", mode, 4, 16, 16,
             red=16, control=1, stream_rows=261, stream_cols=259)
        directory = gemm(f"directory_pressure_{flow}", mode, 4, 8, 16,
            control=14, stream_rows=128, stream_cols=256)
        zero_operands(directory)

    gemm("s16_ws_b2", 0, 2, 4, 2, s16=True, control=1)
    gemm("s16_is_b2", 1, 1, 4, 2, s16=True, control=1)
    gemm("s16_is_b2_r4", 1, 2, 8, 3, s16=True, control=7)
    gemm("s16_output_b2", 0, 2, 4, 2, s16=True, out16=True, control=1)
    gemm("s16_single_k_b2", 0, 4, 8, 4, s16=True, red=16, control=1)
    gemm("s16_is_single_k_b2", 1, 4, 16, 4, s16=True, red=16, control=1)

    for mode in (0, 1):
        for index, (banks, r, w, control) in enumerate(((1,4,4,0), (2,8,3,6), (4,16,3,6))):
            directory = npu.task(out, 16, reference,
                name=f"conv_{mode}_case{index}_b2_r4", h=19, w=19, c=3,
                kh=3, kw=3, co=67, ph=1, pw=1, dataflow=mode,
                requested_r=2, requested_w=2, seed=9937)
            cases.append(configure(directory, banks=2, r=min(r, 4), w=w, control=control, sync_tiling=True))

    for name, banks, mode, s16, control in (
            ("invalid_ia_count",3,0,False,0),
            ("invalid_wide_ia_bandwidth",1,0,True,1),
            ("invalid_ps_bank_allocation",4,0,False,1),
            ("invalid_reserved_control",2,1,True,64)):
        gemm(name, mode, banks, 2, 2, s16=s16, control=control, error=1)
        gemm(name+"_recovery",0,2,4,2,control=1)
    return cases


def validated_binary(directory, *, expected_bus_width=None):
    directory = resolve_build_directory(directory)
    manifest = json.loads((directory / "build.json").read_text())
    binary = directory / "obj/Vtb_conv_npu"
    expected = dict(returncode=0, size=16, shared_bank_bytes=2048, shared_bank_count=7,
                    pool_bytes=12288, ps_compress=True, force_raw=False, lint_only=False,
                    sources_unchanged_during_build=True, ps_frame_count=16,
                    cache_ways=2, cache_line_bytes=16, address_width=19, vector_pe_count=16,
                    ps_storage_rows=0, oa_s16_fifo_banks_max=0, ia_compact_enable=0)
    if expected_bus_width is not None:
        expected['bus_width'] = expected_bus_width
    for key, value in expected.items():
        if manifest.get(key) != value:
            raise RuntimeError(f"Simulator {key} differs from {value}")
    if manifest.get('bus_width') not in (32, 64) or manifest.get('ia_compact_enable') not in (0, 1):
        raise RuntimeError('Simulator width or IA compact configuration is missing')
    if manifest.get('cache_sets') != npu.selected_config()['IM2COL_CACHE_BYTES'] // 32:
        raise RuntimeError('Simulator cache configuration differs')
    source_root = Path(manifest['source_root']).resolve()
    _, _, tracked = npu.source_files(source_root)
    current = {str(path.relative_to(source_root) if path.is_relative_to(source_root) else path.relative_to(ROOT)):
               hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    if manifest.get('source_sha256') != current:
        raise RuntimeError('Simulator sources differ from the build record')
    if not binary.is_file() or hashlib.sha256(binary.read_bytes()).hexdigest() != manifest.get("binary_sha256"):
        raise RuntimeError("Simulator executable differs from its build manifest")
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--jobs", type=int, default=1)
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--reuse-from", type=Path)
    parser.add_argument("--generate-only", action="store_true")
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--bus-width", type=int, choices=(32, 64))
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error('--jobs must be positive')
    if args.skip_build != (args.reuse_from is not None):
        parser.error('--skip-build requires --reuse-from, and vice versa')
    if args.generate_only and args.skip_build:
        parser.error('--generate-only cannot reuse a simulator')
    args.bus_width = npu.axi_data_width(args.bus_width)
    out = resolve_build_directory(args.out)
    if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('--out must be an empty subdirectory of build')
    reuse = resolve_build_directory(args.reuse_from) if args.reuse_from is not None else None
    if reuse is not None and (not reuse.is_dir() or out.is_relative_to(reuse) or reuse.is_relative_to(out)):
        parser.error('--reuse-from must be a separate existing simulator directory')
    out.mkdir(parents=True, exist_ok=True)
    tool_environment(out)
    if reuse is not None:
        binary = validated_binary(reuse, expected_bus_width=args.bus_width)
        preserved = {path: hashlib.sha256(path.read_bytes()).hexdigest()
                     for path in (reuse/'build.json', binary)}
    cases = generate(out / "cases")
    if len(cases) != 48 or len({directory.name for directory in cases}) != 48:
        raise RuntimeError('Expected 48 distinct shared-memory cases')
    if args.generate_only:
        print(f"Generated {len(cases)} shared-memory cases")
        return 0
    if reuse is None:
        npu.build(out / "sim",16,args.verilator,args.jobs,
                  ps_compress=True,pool_bytes=12288,bus_width=args.bus_width,
                  shared_bank_bytes=2048,shared_bank_count=7,ia_compact_enable=0)
        binary = validated_binary(out / 'sim', expected_bus_width=args.bus_width)
    result = npu.run_suite(binary,out,"shared_allocation",cases,False)
    if reuse is not None:
        if any(hashlib.sha256(path.read_bytes()).hexdigest() != value for path, value in preserved.items()):
            raise RuntimeError('Reused simulator files changed')
        validated_binary(reuse, expected_bus_width=args.bus_width)
    measurements = result["measurements"]
    pressure_checked = result["passed"] and any(directory.name.startswith("directory_pressure") for directory in cases) and all(
        measurements[index]["pressure_events"] > 0
        for index,directory in enumerate(cases)
        if directory.name.startswith("directory_pressure"))
    summary = dict(passed=result["passed"] and pressure_checked,
        expected_cases=len(cases), completed_cases=len(measurements),
        total_bytes=14336,bank_bytes=2048,physical_banks=7,bus_width=args.bus_width,
        int32_checks=sum(value["int32_checks"] for value in measurements),
        simulator_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
        simulator_directory=str(binary.parent.parent),
        suite=result,cases=[dict(name=directory.name,measurements=measurement)
                           for directory,measurement in zip(cases,measurements)])
    (out / "summary.json").write_text(json.dumps(summary,indent=2)+"\n")
    if not summary["passed"]:
        return 1
    print("SHARED_NPU_PASS", summary["completed_cases"], summary["int32_checks"])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
