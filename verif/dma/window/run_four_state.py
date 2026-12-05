#!/usr/bin/env python3
"""Run the four-state DMA and window cases in the standard build tree."""
import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import signal
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
PATHS = runpy.run_path(str(ROOT / "veri/sim/build_paths.py"))
DEPENDENCIES = runpy.run_path(str(ROOT / "scripts/rtl/source_files.py"))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def execute(command, cwd, environment, log_path, timeout):
    with log_path.open("w", encoding="utf-8") as log:
        log.write("COMMAND: " + json.dumps([str(arg) for arg in command]) + "\n")
        log.flush()
        process = subprocess.Popen([str(arg) for arg in command], cwd=cwd, env=environment,
                                   stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            status = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
            raise RuntimeError(f"测试超时：{log_path}")
    if status:
        raise RuntimeError(f"命令退出码为 {status}：{log_path}")


def run_case(case, args, out, environment):
    case_dir = out / case["id"]
    case_dir.mkdir()
    explicit = [ROOT / name for name in case["sources"]]
    for source in explicit:
        if not source.is_file():
            raise FileNotFoundError(source)
    sources = DEPENDENCIES["with_dependencies"](explicit, ROOT)
    tracked = DEPENDENCIES["input_files"](sources, ROOT, include_dirs=[ROOT / "rtl/npu/ps_compact"])
    tracked += [Path(__file__).resolve(), HERE / "four_state_cases.json",
                ROOT / "scripts/rtl/source_files.py", ROOT / "veri/sim/build_paths.py",
                ROOT / "veri/sim/run_checked.py"]
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in dict.fromkeys(tracked)}
    compile_cmd = [args.xvlog, "-sv", "-d", "CONV_ASSERT", "-d", "NPU_SIM_ASSERT",
                   "-i", str(ROOT / "include"), "-i", str(ROOT / "rtl/npu/ps_compact"), *sources]
    execute(compile_cmd, case_dir, environment, case_dir / "compile.log", case["timeout_seconds"])
    snapshot = case["id"]
    elaborate_cmd = [args.xelab, case["top"], "-s", snapshot, "-timescale", "1ns/1ps",
                     "-debug", "typical", "--mt", "off"]
    parameters = {}
    for name, value in case["parameters"].items():
        parameters[name] = args.bus_width if value == "bus_width" else value
        elaborate_cmd += ["-generic_top", f"{name}={parameters[name]}"]
    execute(elaborate_cmd, case_dir, environment, case_dir / "elaborate.log", case["timeout_seconds"])
    sim_cmd = [args.xsim, snapshot, "-testplusarg", f"SEED={args.seed}", "-runall"]
    checked_cmd = [sys.executable, ROOT / "veri/sim/run_checked.py", "--log", case_dir / "run.log",
                   "--cwd", case_dir, "--pass", case["pass_marker"], "--", *sim_cmd]
    execute(checked_cmd, case_dir, environment, case_dir / "run_checked.log", case["timeout_seconds"])
    text = (case_dir / "run.log").read_text(encoding="utf-8", errors="replace")
    if "Fatal:" in text or "FATAL_ERROR" in text or re.search(r"^ERROR:\s*\[", text, re.MULTILINE):
        raise RuntimeError(f"仿真报告错误：{case_dir / 'run.log'}")
    lines = [line for line in text.splitlines() if case["pass_marker"] in line]
    if len(lines) != 1:
        raise RuntimeError(f"通过标记数量错误：{case_dir / 'run.log'}")
    expected = case["expected"]
    count = re.search(r"\b" + re.escape(expected["field"]) + r"=(\d+)\b", lines[0])
    if not count or int(count.group(1)) != expected["count"]:
        raise RuntimeError(f"完成数量错误：{case_dir / 'run.log'}")
    for extra in case.get("additional_expected", []):
        count = re.search(r"\b" + re.escape(extra["field"]) + r"=(\d+)\b", lines[0])
        if not count or int(count.group(1)) != extra["count"]:
            raise RuntimeError(f"测试覆盖数量错误：{case_dir / 'run.log'}")
    if hashes != {name: digest(ROOT / name) for name in hashes}:
        raise RuntimeError("测试期间源码发生变化")
    result = {"id": case["id"], "top": case["top"], "passed": True,
              "seed": args.seed, "seeded": case["seeded"], "bus_width": args.bus_width,
              "parameters": parameters, "expected": expected,
              "additional_expected": case.get("additional_expected", []), "timeout_seconds": case["timeout_seconds"],
              "sources": hashes, "compile_command": list(map(str, compile_cmd)),
              "elaborate_command": list(map(str, elaborate_cmd)), "simulation_command": list(map(str, sim_cmd)),
              "checked_command": list(map(str, checked_cmd)),
              "log": str(case_dir / "run.log")}
    (case_dir / "summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(f"{case['id']}: 通过，{expected['field']}={expected['count']}，日志 {case_dir / 'run.log'}")
    return result


def main():
    cases = json.loads((HERE / "four_state_cases.json").read_text())["cases"]
    by_id = {case["id"]: case for case in cases}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", choices=["all", *by_id], default="all")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--bus-width", type=int, choices=(32, 64), default=64)
    parser.add_argument("--out", type=Path, default=ROOT / "build/verification/dma_four_state")
    parser.add_argument("--xvlog", default="xvlog")
    parser.add_argument("--xelab", default="xelab")
    parser.add_argument("--xsim", default="xsim")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()
    if args.seed < 0 or args.seed > 2147483647:
        parser.error("--seed must be between 0 and 2147483647")
    if args.list:
        print(json.dumps(cases, ensure_ascii=False, indent=2))
        return 0
    try:
        output_root = PATHS["resolve_build_directory"](args.out)
    except ValueError as error:
        parser.error(str(error))
    for option in ("xvlog", "xelab", "xsim"):
        executable = shutil.which(getattr(args, option))
        if not executable:
            parser.error(f"{option} executable not found: {getattr(args, option)}")
        setattr(args, option, str(Path(executable).resolve()))
    output_root.mkdir(parents=True, exist_ok=True)
    run_name = datetime.now().strftime("%Y%m%d_%H%M%S_%f") + f"_{os.getpid()}"
    out = output_root / run_name
    out.mkdir()
    environment = PATHS["tool_environment"](out)
    selected = cases if args.case == "all" else [by_id[args.case]]
    try:
        results = [run_case(case, args, out, environment) for case in selected]
    except (OSError, ValueError, RuntimeError) as error:
        (out / "summary.json").write_text(json.dumps({"passed": False, "error": str(error)}, ensure_ascii=False, indent=2) + "\n")
        print(f"验证失败：{error}", file=sys.stderr)
        return 1
    (out / "summary.json").write_text(json.dumps({"passed": True, "cases": results}, ensure_ascii=False, indent=2) + "\n")
    print(f"验证结果：{out / 'summary.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
