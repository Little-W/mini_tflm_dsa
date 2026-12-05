#!/usr/bin/env python3
"""使用 VCS 比较正式模块与参考模块的四态输出。"""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
PATHS = runpy.run_path(str(ROOT / "veri/sim/build_paths.py"))
SIMV_RUNNER = ROOT / "veri/sim/run_simv_lxc.sh"
CASES = [(0, 16, 64, 1), (1, 16, 32, 1), (2, 16, 64, 0),
         (3, 16, 32, 0), (4, 5, 64, 1), (5, 5, 32, 1),
         (6, 1, 32, 1), (7, 3, 64, 0)]


def hashes(paths):
    return {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}


def container_command(run, command):
    tmp = run / "tmp"
    setup = "cd " + shlex.quote(str(run)) + " && export " + " ".join(
        f"{name}={shlex.quote(str(tmp))}" for name in ("TMPDIR", "TMP", "TEMP"))
    setup += " && exec " + shlex.join([str(value) for value in command])
    return ["sudo", "-n", "lxc-attach", "-n", os.environ.get("VCS_LXC_CONTAINER", "almalinux8"),
            "--clear-env", "--", "/bin/su", "-", os.environ.get("VCS_LXC_USER", "yusen"), "-c", setup]


def execute(run, arguments, name, env, container=False):
    command = container_command(run, arguments) if container else [str(arg) for arg in arguments]
    path = run / name
    with path.open("w") as log:
        log.write("COMMAND: " + json.dumps(command) + "\n")
        log.flush()
        result = subprocess.run(command, cwd=run, env=env, text=True, errors="replace",
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        log.write(result.stdout)
    if result.returncode:
        raise RuntimeError(f"命令退出码 {result.returncode}，日志: {path}")
    return path.read_text(errors="replace").split("\n", 1)[1]


def validate(compile_log, simulation_log):
    expected = Counter({f"PASS case={case} entries={entries} bus={bus} parallel={parallel} cycles=2200": 1
                        for case, entries, bus, parallel in CASES})
    expected["PASS all configurations"] = 1
    observed = Counter(line.strip() for line in simulation_log.splitlines()
                       if line.strip().startswith("PASS "))
    if observed != expected:
        raise ValueError(f"通过标志不符合预期: {observed}")
    diagnostic = re.compile(r"\b(?:warning|error|fatal)(?:\s*[-:]|\s*\[|_error\b)", re.I)
    for label, text in (("compile", compile_log), ("simulation", simulation_log)):
        for number, line in enumerate(text.splitlines(), 1):
            if diagnostic.search(line):
                raise ValueError(f"未审核诊断 {label}:{number}: {line}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "build/verif/vector/quant_params_area")
    args = parser.parse_args()
    try:
        base = PATHS["resolve_build_directory"](args.out)
        base.mkdir(parents=True, exist_ok=True)
        run = Path(tempfile.mkdtemp(prefix="official-vcs-", dir=base))
        print(f"运行目录: {run}", flush=True)
        (run / "tmp").mkdir()
        vcs = shutil.which(os.environ.get("VCS", "vcs"))
        if not vcs:
            raise FileNotFoundError("找不到 VCS 可执行文件")
        kind = subprocess.run(["file", "-b", str(Path(vcs).resolve())], capture_output=True, text=True, check=True).stdout
        container = "ELF" not in kind
        utilities = [shutil.which(name) for name in (("sudo", "lxc-attach") if container else ())]
        if not all(utilities):
            raise FileNotFoundError("找不到容器执行工具")
        env = PATHS["tool_environment"](run)
        env["VCS"] = vcs
        files = [ROOT / "rtl/common/memory/regfile.v",
                 ROOT / "rtl/npu/conv/vector/operand/vector_quant_params.sv",
                 HERE / "vector_quant_params_reference.sv", HERE / "compare_tb.sv",
                 Path(__file__).resolve(), ROOT / "veri/sim/build_paths.py", SIMV_RUNNER, Path(vcs).resolve(),
                 *(Path(path).resolve() for path in utilities)]
        before = hashes(files)
        (run / "input_tool_sha256_before.json").write_text(json.dumps(before, indent=2) + "\n")
        try:
            source = (HERE / "compare_tb.sv").read_text()
            if source.count("    vector_quant_params #(") != 1 or source.count("    vector_quant_params_candidate #(") != 1:
                raise ValueError("测试台模块实例格式不符合预期")
            source = source.replace("    vector_quant_params #(", "    vector_quant_params_reference #(")
            source = source.replace("    vector_quant_params_candidate #(", "    vector_quant_params #(")
            tb = run / "compare_official_tb.sv"
            tb.write_text(source)
            container_hash = ["/bin/sh", "-c", 'sha256sum "$VCS_HOME/bin/vcs" "$VCS_HOME/linux64/bin/vcs1" "$VCS_HOME/linux64/lib/libvirsim.so" "$(command -v gcc)" "$(command -v g++)"']
            container_before = execute(run, container_hash, "backend_inputs_before.log", env, container)
            execute(run, ["/bin/sh", "-c", 'exec "$VCS_HOME/bin/vcs" -ID'], "vcs_version.log", env, container)
            execute(run, ["gcc", "--version"], "gcc_version.log", env, container)
            execute(run, ["g++", "--version"], "gxx_version.log", env, container)
            try:
                compile_args = [vcs, "-full64", "-sverilog", "-timescale=1ns/1ps",
                                "-top", "compare_tb", "-o", str(run / "simv"),
                                *(str(path) for path in files[:3]), str(tb)]
                logs = [execute(run, compile_args, "compile.log", env),
                        execute(run, ["bash", SIMV_RUNNER, run / "simv"], "simulation.log", env)]
            finally:
                container_after = execute(run, container_hash, "backend_inputs_after.log", env, container)
                if container_before != container_after:
                    raise RuntimeError("容器工具或运行库在运行期间发生变化")
            validate(*logs)
        finally:
            after = hashes(files)
            (run / "input_tool_sha256_after.json").write_text(json.dumps(after, indent=2) + "\n")
            if after != before:
                raise RuntimeError("输入文件或工具在运行期间发生变化")
        print("八种配置和总通过标志检查通过，未发现未审核诊断。")
        return 0
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"验证失败: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
