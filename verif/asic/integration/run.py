#!/usr/bin/env python3
"""运行 16 路 ASIC 配置的完整 NPU 数值与存储访问检查。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
DEFINES = ["SYNTHESIS=1", "ASIC_SYNTHESIS=1", "ASIC_SRAM=1"]


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def execute(command: list[str], path: Path, env: dict) -> None:
    with path.open("w") as log:
        result = subprocess.run(command, cwd=path.parent, env=env, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(str(path) + "\n" + path.read_text()[-8000:])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--source-root", type=Path, default=ROOT)
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--jobs", type=int, default=1)
    parser.add_argument("--build-timeout", type=int, default=7200)
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--lint-only", action="store_true")
    args = parser.parse_args()
    if args.skip_build:
        parser.error('--skip-build is unavailable: use a new output directory for a complete build')
    if args.jobs < 1 or args.build_timeout < 1:
        parser.error('--jobs and --build-timeout must be positive')
    source_root, out = args.source_root.resolve(), resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('--out must be an empty subdirectory of build')
    if source_root != ROOT and (out == source_root or out.is_relative_to(source_root) or source_root.is_relative_to(out)):
        parser.error('--out must be separate from the selected source tree')
    executable = shutil.which(args.verilator)
    if executable is None:
        raise RuntimeError("Cannot locate Verilator: " + args.verilator)
    executable = str(Path(executable).resolve())

    macro = ROOT / "verif/arithmetic/cases/requant_group_buffer_memory/sram_functional.sv"
    storage = source_root / "asic/rtl/smic40_sram_1r1w.sv"
    frame_observer = ROOT / "verif/ps/cases/frame_address/npu_observer.sv"
    required = [macro, storage, frame_observer, source_root / 'veri/flist/dut_axil.f',
                ROOT / 'verif/conv/npu/run.py', ROOT / 'verif/ps/capacity_limits/run.py',
                ROOT / 'verif/ps/writeback_cyclic/run.py', ROOT / 'verif/ps/cases/frame_address/run_npu.py',
                ROOT / 'verif/ps/shared_npu/run.py', ROOT / 'verif/monitors/support/observer_text.py']
    missing = [str(path) for path in required if not path.is_file()]
    if missing:
        raise FileNotFoundError('Required ASIC integration inputs are missing: ' + ', '.join(missing))
    required_hashes = {str(path): digest(path) for path in required}
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    observer_paths, observer_hashes = {}, {}
    observer_directory = out / "observers"
    observer_directory.mkdir(exist_ok=True)
    sys.path.insert(0, str(ROOT / "verif/monitors/support"))
    from observer_text import simulation_text
    for source in sorted((ROOT / "verif/monitors/support").glob("*.sv")):
        content = source.read_text()
        destination = observer_directory / source.name
        destination.write_text(simulation_text(content))
        observer_paths[str(source)] = str(destination)
        observer_hashes[str(source.relative_to(ROOT))] = {
            "source_sha256": digest(source), "model_sha256": digest(destination)}
    extra_sources = [macro, storage, frame_observer]
    extra_hashes = {str(path): digest(path) for path in extra_sources}
    wrapper = out / "verilator_asic"
    wrapper.write_text("#!" + sys.executable + "\nimport os, sys\n" +
        "observers = " + repr(observer_paths) + "\n" +
        "arguments = [observers.get(argument, argument) for argument in sys.argv[1:]]\n" +
        "command = " + repr([executable, *["-D" + value for value in DEFINES],
                              *map(str, extra_sources)]) + " + arguments\n" +
        "os.execv(command[0], command)\n")
    wrapper.chmod(0o755)
    command = [sys.executable, str(ROOT / "verif/conv/npu/run.py"),
        "--out", str(out / "npu"), "--source-root", str(source_root),
        "--verilator", str(wrapper), "--jobs", str(args.jobs),
        "--build-timeout", str(args.build_timeout), "--sizes", "16",
        "--bus-width", "64", "--address-width", "19", "--vector-pe-count", "16",
        "--cache-bytes", "4096", "--cache-line-bytes", "128",
        "--shared-bank-bytes", "8192", "--shared-bank-count", "7",
        "--ps-compress", "--force-raw", "--pool-bytes", "49152"]
    if args.skip_build:
        command.append("--skip-build")
    if args.lint_only:
        command.append("--lint-only")
    execute(command, out / "functional.log", env)
    paths = re.findall(r'^OUTPUT_DIRECTORY (.+)$', (out / 'functional.log').read_text(), re.MULTILINE)
    if len(paths) != 1:
        raise RuntimeError('NPU runner did not report exactly one output directory')
    npu_out = resolve_build_directory(Path(paths[0]))
    if not npu_out.is_relative_to(out / 'npu'):
        raise RuntimeError('NPU output directory is outside this run')
    build = json.loads((npu_out / "s16/build.json").read_text())
    if build.get('returncode') != 0 or not build.get('sources_unchanged_during_build'):
        raise RuntimeError('ASIC NPU build did not complete with unchanged sources')
    expected = {'size': 16, 'bus_width': 64, 'address_width': 19, 'vector_pe_count': 16,
                'shared_bank_bytes': 8192, 'shared_bank_count': 7, 'pool_bytes': 49152,
                'ps_compress': True, 'force_raw': True, 'cache_data_bytes': 4096, 'cache_line_bytes': 128}
    if any(build.get(key) != value for key, value in expected.items()):
        raise RuntimeError('NPU build does not match the selected independent ASIC configuration')
    results = {"build": build}
    if not args.lint_only:
        results["functional"] = json.loads((npu_out / "summary.json").read_text())
        sim = npu_out / "s16"
        binary = sim / 'obj/Vtb_conv_npu'
        if digest(binary) != build.get('binary_sha256'):
            raise RuntimeError('NPU executable differs from its build record')
        for name, script in (("capacity", "verif/ps/capacity_limits/run.py"),
                             ("output", "verif/ps/writeback_cyclic/run.py")):
            execute([sys.executable, str(ROOT / script), "--out", str(out / name),
                     "--sim", str(sim)], out / (name + ".log"), env)
            results[name] = json.loads((out / name / "summary.json").read_text())
        sys.path.insert(0, str(ROOT / "verif/ps/cases/frame_address"))
        from run_npu import packed_cases
        sys.path.insert(0, str(ROOT))
        from verif.ps.shared_npu.run import npu
        results["packed"] = npu.run_suite(binary, out, "packed",
            packed_cases(out / "packed", build), no_random=False, timeout=900)
        if not all(results[name]["passed"] for name in ("functional", "capacity", "output", "packed")):
            raise RuntimeError("ASIC numerical comparison failed")
    if extra_hashes != {str(path): digest(path) for path in extra_sources}:
        raise RuntimeError("ASIC model or observer changed during validation")
    if required_hashes != {str(path): digest(path) for path in required}:
        raise RuntimeError('ASIC integration inputs changed during validation')
    if not args.lint_only and digest(binary) != build['binary_sha256']:
        raise RuntimeError('NPU executable changed during validation')
    for name, hashes in observer_hashes.items():
        if digest(ROOT / name) != hashes["source_sha256"]:
            raise RuntimeError("Observer changed during validation: " + name)
        if digest(Path(observer_paths[str(ROOT / name)])) != hashes['model_sha256']:
            raise RuntimeError('Generated observer changed during validation: ' + name)
    coverage = []
    for path in sorted(out.rglob("*.log")):
        for line in path.read_text(errors="replace").splitlines():
            if line.startswith("FRAME_ADDRESS_NPU_PASS "):
                coverage.append({"log": str(path.relative_to(out)),
                    **{key: int(value) for key, value in re.findall(r"(\w+)=(\d+)", line)}})
    if not args.lint_only:
        required_counts = ('accepted', 'started', 'ws_frames', 'is_frames', 'packed_frames')
        if not coverage or any(any(key not in row for key in required_counts) for row in coverage):
            raise RuntimeError('Frame address observer records are missing or incomplete')
        if any(sum(row[key] for row in coverage) == 0 for key in required_counts):
            raise RuntimeError('Frame address observer did not cover all required frame categories')
    report = {"passed": True, "lint_only": args.lint_only,
        "simulation_defines": DEFINES, "source_root": str(source_root),
        "configuration": {"name": "independent_asic_7x8192_raw", **expected},
        "npu_output_directory": str(npu_out), "verilator": executable,
        "verilator_sha256": digest(Path(executable)),
        "integration_input_sha256": required_hashes,
        "foundry_model_used": False, "macro_model": "同步读、逐位写掩码及同址并发访问检查",
        "extra_source_sha256": extra_hashes, "observer_sha256": observer_hashes,
        "frame_start_delay_cycles": 12, "frame_coverage": coverage, "results": results}
    (out / "summary.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({"passed": True, "lint_only": args.lint_only,
        "tasks": results.get("functional", {}).get("task_count", 0),
        "int32_checks": results.get("functional", {}).get("int32_checks", 0)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
