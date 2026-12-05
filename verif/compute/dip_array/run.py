#!/usr/bin/env python3
"""Check DiP row timing and matrix products for several array sizes and widths."""
from __future__ import annotations
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run_one(out, verilator, size, data_bits, weight_bits):
    directory = out / f"size{size}_s{data_bits}_w{weight_bits}"
    directory.mkdir(parents=True)
    env = tool_environment(directory)
    sources = [ROOT / "rtl/npu/compute/ws_systolic_array.sv",
               ROOT / "rtl/npu/compute/ws_systolic_cell.sv", HERE / "tb.sv",
               HERE / "array_test.cpp", Path(__file__).resolve(), ROOT / 'veri/sim/build_paths.py']
    before = {str(path.relative_to(ROOT)): digest(path) for path in sources}
    rules = directory / "compile_rules.mk"
    rules.write_text("%.o: %.cpp\n\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_FAST) -c -o $@ $<\n"
                     "$(VK_OBJS_FAST): %.o: %.cpp\n\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_FAST) -c -o $@ $<\n"
                     "$(VK_OBJS_SLOW): %.o: %.cpp\n\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_SLOW) -c -o $@ $<\n"
                     "$(VK_GLOBAL_OBJS): %.o: %.cpp\n\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_GLOBAL) -c -o $@ $<\n")
    command = [verilator, "--cc", "--exe", "--build", "--assert", "-j", "1", "-Wno-fatal",
               "--top-module", "dip_array_tb", "--Mdir", str(directory / "obj"),
               f"-GSIZE={size}", f"-GDATA_IN_WIDTH={data_bits}", f"-GWEIGHT_WIDTH={weight_bits}",
               "--output-groups", "0", "--output-split", "10000", "-CFLAGS",
               f"-std=c++17 -O1 -fsanitize=undefined -fno-sanitize-recover=all -DTEST_SIZE={size} "
               f"-DTEST_DATA_BITS={data_bits} -DTEST_WEIGHT_BITS={weight_bits}",
               "-LDFLAGS", "-fsanitize=undefined", "-MAKEFLAGS",
               f"OPT_FAST=-O1 OPT_SLOW=-O0 OPT_GLOBAL=-O0 VM_DEFAULT_RULES=0 -f {rules}",
               *map(str, sources[:4])]
    with (directory / "compile.log").open("w") as log:
        result = subprocess.run(command, cwd=directory, env=env, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"Compilation failed: {directory / 'compile.log'}")
    binary = directory / "obj/Vdip_array_tb"
    result = subprocess.run([str(binary)], cwd=directory, env=env, text=True, capture_output=True)
    (directory / "run.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f"Array test failed: {directory / 'run.log'}: {result.stdout}{result.stderr}")
    report = json.loads(result.stdout.strip().splitlines()[-1])
    if not report["passed"] or any(digest(ROOT / name) != value for name, value in before.items()):
        raise RuntimeError("Array test failed or its source changed during compilation")
    report.update(source_sha256=before, binary_sha256=digest(binary), compile_command=command,
                  run_command=[str(binary)], undefined_behavior_sanitizer=True)
    (directory / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--sizes", nargs="+", type=int, default=[2, 3, 4, 8, 16])
    parser.add_argument("--jobs", type=int, choices=(1, 2, 3), default=1)
    args = parser.parse_args()
    if any(size < 1 for size in args.sizes) or len(set(args.sizes)) != len(args.sizes):
        parser.error('--sizes must contain distinct positive values')
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator not found: {args.verilator}')
    args.verilator = str(Path(executable).resolve())
    if args.out is None:
        parent = resolve_build_directory(ROOT / 'build/verification/compute/dip_array')
        parent.mkdir(parents=True, exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix='run-', dir=parent))
    else:
        out = resolve_build_directory(args.out)
        if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
            parser.error('--out must be an empty subdirectory of build')
        out.mkdir(parents=True, exist_ok=True)
    work = [(size, a, b) for size in args.sizes for a, b in ((8, 8), (16, 8), (16, 16))]
    reports = []
    with ThreadPoolExecutor(max_workers=args.jobs) as executor:
        futures = [executor.submit(run_one, out, args.verilator, *item) for item in work]
        for future in as_completed(futures):
            report = future.result()
            reports.append(report)
            print(json.dumps({key: value for key, value in report.items()
                              if key not in ("source_sha256", "compile_command", "run_command")}), flush=True)
    result = dict(passed=all(report["passed"] for report in reports),
                  expected_configurations=len(work), completed_configurations=len(reports),
                  cases=sum(report["cases"] for report in reports),
                  checked_values=sum(report["checked_values"] for report in reports),
                  results=sorted(reports, key=lambda report: (report["size"], report["data_bits"], report["weight_bits"])))
    (out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
