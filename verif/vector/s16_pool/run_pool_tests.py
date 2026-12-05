#!/usr/bin/env python3
"""Run the INT16 pool regression and retain its inputs and logs under build/."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import tool_environment
RTL = ROOT / "rtl/npu/conv/vector/s16_pool"
TESTS = Path(__file__).resolve().parent
EXPECTED = {
    "s16_avg_pool_divider.sv": "2f451d3cf975a0334bda509e38a78a7873166f1fce7614ac1f25f3f7d2dc993d",
    "s16_avg_pool_parallel.sv": "01e2aaa932a5f482016789bd12ee6fcb709fe255507fefb26c38554904d08650",
    "s16_avg_pool_pipelined.sv": "238ee6b2182aeaec538869c3a92c97a82c3e61f84f9bbd5583520a4ca029dfef",
    "s16_pool_shared_finish.sv": "bed206f98465d0878cdac8f3749604e7e5f5a2de1cd4a0929def349bec6035ec",
    "s16_prefetch_coverage.sv": "717c020465f0b1219513eb0292fe94b7996db65083b55831f96d599e1783761f",
    "s16_spatial_pool_control.sv": "888dc584c32ce13af3becc1eb3e56eb11478c692ad5ffde90f5d5a7a606a434a",
    "s16_window_coverage.sv": "f999e0fdec8ec38466cca16f74a7168ea45857b0f39e8646e3c8d2e966e527ba",
    "pool_integration_tb.sv": "ab319ac6826491472fcdd87835df6428bc7abdb481e0d2fbe1a92a95f102e867",
    "pool_coverage_tb.sv": "ce52852c3ffff360766afafbe7ed337f1ef8fd574bd57013852f091220257ccd",
}
MARKERS = {
    "pool_integration_tb": "pool_integration_tb PASS results=10",
    "pool_coverage_tb": "pool_coverage_tb PASS",
}
DIAGNOSTIC = re.compile(r"(?:%\s*(?:Warning|Error)|\bwarning\b|\berror\b|\$fatal|Assertion failed)", re.I)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check_inputs():
    rtl = sorted(RTL.glob("*.sv"))
    files = rtl + [TESTS / (name + ".sv") for name in MARKERS]
    if {p.name for p in files} != set(EXPECTED):
        raise RuntimeError("RTL or test source file list differs from the verified inputs")
    hashes = {str(p.relative_to(ROOT)): digest(p) for p in files}
    for path in files:
        if hashes[str(path.relative_to(ROOT))] != EXPECTED[path.name]:
            raise RuntimeError(f"input digest mismatch: {path}")
    return rtl, files, hashes


def run(command, log, environment):
    result = subprocess.run(command, cwd=log.parent, env=environment, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, errors="replace")
    log.write_text(result.stdout, encoding="utf-8")
    if result.returncode:
        raise RuntimeError(f"command exited {result.returncode}; see {log}")
    if DIAGNOSTIC.search(result.stdout):
        raise RuntimeError(f"diagnostic detected; see {log}")
    return result.stdout


def check_marker(output, marker):
    if output.splitlines().count(marker) != 1:
        raise RuntimeError(f"expected exactly one complete marker: {marker}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", default="build/verification/s16_pool", help="output directory inside build/")
    parser.add_argument("--verilator", default="verilator", help="Verilator executable")
    args = parser.parse_args()
    build = (ROOT / "build").resolve()
    out = (ROOT / args.out).resolve()
    if out == build or not out.is_relative_to(build):
        parser.error("--out must name a directory strictly inside build/")
    executable = shutil.which(args.verilator)
    if executable is None:
        parser.error(f"executable not found: {args.verilator}")
    tool = Path(executable).resolve()
    out.mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix="run-", dir=out))
    environment = tool_environment(run_dir)
    metadata = {"verilator": str(tool), "verilator_sha256": digest(tool), "commands": []}
    print(f"Output: {run_dir}", flush=True)

    def execute(command, name):
        metadata["commands"].append(command)
        return run(command, run_dir / (name + ".log"), environment)

    try:
        rtl, files, hashes = check_inputs()
        metadata["sources_sha256"] = hashes
        metadata["runner_sha256"] = digest(Path(__file__).resolve())
        metadata["verilator_version"] = execute([str(tool), "--version"], "version").strip()
        execute([str(tool), "--lint-only", "--top-module", "s16_spatial_pool_control",
                 *map(str, rtl)], "lint")
        for tb, marker in MARKERS.items():
            obj = run_dir / (tb + "_obj")
            execute([str(tool), "--binary", "--timing", "-j", "1", "--top-module", tb,
                     "--Mdir", str(obj), str(TESTS / (tb + ".sv")), *map(str, rtl)], tb + "_build")
            output = execute([str(obj / ("V" + tb))], tb + "_run")
            check_marker(output, marker)
        _, _, after = check_inputs()
        if after != hashes or digest(tool) != metadata["verilator_sha256"]:
            raise RuntimeError("an input changed during the regression")
        metadata["status"] = "PASS"
        print("PASS: 2 testbenches; 10 pool results; 3 coverage scenarios")
        return 0
    except (OSError, RuntimeError) as exc:
        metadata["status"] = "FAIL"
        metadata["error"] = str(exc)
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1
    finally:
        (run_dir / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    sys.exit(main())
