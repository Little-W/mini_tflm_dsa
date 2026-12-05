#!/usr/bin/env python3
"""对容量常量表与原始截断、向上取整、乘法表达式执行完整输入 SAT。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = ROOT/'verif/ps/cases/ps_capacity_limits'
if not (HERE/'reference.sv').is_file():
    HERE = ROOT/'verif/ps/cases/ps_capacity_limits'
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--bank-counts", type=int, nargs="+", default=[6, 7, 8, 9])
    parser.add_argument("--bank-bytes", type=int, nargs="+", default=[2048, 4096, 8192])
    parser.add_argument("--max-rows", type=int, default=1024)
    parser.add_argument("--frames-width", type=int, default=5)
    parser.add_argument("--worker", type=Path)
    args = parser.parse_args()
    try: base = resolve_build_directory(args.out)
    except ValueError as error: parser.error(str(error))
    if base == (ROOT/'build').resolve(): parser.error('输出不能为build根目录')
    if args.worker:
        script = args.worker.resolve()
        if not script.is_relative_to(base) or not script.is_file():
            parser.error('worker脚本必须位于输出目录内')
        from pyosys import libyosys
        libyosys.run_pass("script " + shlex.quote(str(script)))
        return
    if (not args.bank_counts or not args.bank_bytes or min(args.bank_counts)<1 or min(args.bank_bytes)<1 or
            len(set(args.bank_counts))!=len(args.bank_counts) or len(set(args.bank_bytes))!=len(args.bank_bytes) or
            args.max_rows<1 or args.frames_width<1):
        parser.error('配置必须为正且不能重复')
    try:
        base.mkdir(parents=True, exist_ok=False); out = base
    except FileExistsError:
        if not base.is_dir(): parser.error('输出路径不是目录')
        out = resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base))
    environment = tool_environment(out)
    os.environ.update(environment)
    print('OUTPUT_DIRECTORY',out,flush=True)
    sources = [ROOT / "rtl/npu/control/ps_capacity_limits.sv", HERE / "reference.sv"]
    tracked = sources + [Path(__file__).resolve(), ROOT/'veri/sim/build_paths.py']
    summary = {"method": "Yosys combinational SAT against original capacity arithmetic",
               "source_sha256": {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
                                  for path in tracked},
               "max_rows": args.max_rows, "frames_width": args.frames_width,
               "frame_codes": 1 << args.frames_width,
               "row_codes": 1 << args.max_rows.bit_length(),
               "bank_index_domain": "Every index in the original physical array, including zero and reserved entries",
               "slice_tile_codes": 1 << 32, "runs": []}
    for banks in args.bank_counts:
        for bank_bytes in args.bank_bytes:
            folder = out / f"banks{banks}_bytes{bank_bytes}"
            folder.mkdir(exist_ok=True)
            script = folder / "run.ys"
            script.write_text("read_slang --top ps_capacity_formal " +
                              f"-Gp_total_banks={banks} -Gp_bank_bytes={bank_bytes} " +
                              f"-Gp_max_rows={args.max_rows} -Gp_frames_width={args.frames_width} " +
                              " ".join(shlex.quote(str(path)) for path in sources) +
                              "\nprep -top ps_capacity_formal -flatten\nmemory_map\nopt_clean\n" +
                              "chformal -lower\nsat -prove-asserts -verify -show-inputs -show-outputs\n")
            with (folder / "formal.log").open("w") as stream:
                result = subprocess.run([sys.executable, str(Path(__file__).resolve()), "--out", str(out),
                                         "--worker", str(script)], cwd=folder, env=environment, stdout=stream, stderr=subprocess.STDOUT)
            log = (folder / "formal.log").read_text()
            passed = result.returncode == 0 and log.count("SAT proof finished - no model found: SUCCESS") == 1
            record = {"total_banks": banks, "bank_bytes": bank_bytes, "passed": passed}
            summary["runs"].append(record)
            summary["passed"] = False
            (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
            print(json.dumps(record), flush=True)
            if not passed:
                print(log[-12000:])
                raise SystemExit(1)
    if summary['source_sha256'] != {str(path.relative_to(ROOT)):hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}:
        raise RuntimeError('检查期间源码发生变化')
    summary['passed'] = (len(summary['runs'])==len(args.bank_counts)*len(args.bank_bytes) and
                         all(item['passed'] for item in summary['runs']))
    if not summary['passed']:
        raise RuntimeError('形式检查配置不完整')
    (out / 'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print(f"PS_CAPACITY_FORMAL_PASS runs={len(summary['runs'])}")


if __name__ == "__main__":
    main()
