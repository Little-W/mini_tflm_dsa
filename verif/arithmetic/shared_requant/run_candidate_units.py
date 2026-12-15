#!/usr/bin/env python3
"""Compare isolated requantization candidate units with supported simulators."""
import argparse
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CASES = {
    "multiplier": ("tb_requant_multiplier_candidate", [
        ROOT / "rtl/npu/writeback/requant/requant_shared_multiplier.sv",
        HERE / "requant_multiplier_candidate.sv",
        HERE / "tb_requant_multiplier_candidate.sv",
    ], "MULTIPLIER_CANDIDATE_PASS"),
    "wide_error": ("tb_requant_wide_error_candidate", [
        HERE / "requant_wide_error_candidate.sv",
        HERE / "tb_requant_wide_error_candidate.sv",
    ], "WIDE_ERROR_CANDIDATE_PASS"),
    "factor_input": ("tb_factor_input_miter", [
        ROOT / "rtl/npu/writeback/requant/requant_shared_multiplier.sv",
        ROOT / "build/verification/requant_factor_isolated_20261205/multiplier_candidate.sv",
        HERE / "tb_factor_input_miter.sv",
    ], "FACTOR_MITER_PASS"),
    "shared_miter": ("tb_shared_dw", [
        ROOT / "rtl/npu/writeback/requant/requant_pkg.sv",
        ROOT / "rtl/common/arithmetic/parallel_prefix_add.sv",
        ROOT / "rtl/common/compare/unsigned_compare.sv",
        ROOT / "rtl/common/compare/add_equal_reduce.sv",
        ROOT / "rtl/common/memory/regfile.v",
        *sorted((ROOT / "rtl/npu/writeback/requant").glob("*.sv")),
        ROOT / "build/verification/requant_factor_isolated_20261205/requant_shared_multiplier_candidate.sv",
        ROOT / "build/verification/requant_factor_isolated_20261205/requant_compute_lane_candidate.sv",
        ROOT / "build/verification/requant_factor_isolated_20261205/vec_requant_candidate.sv",
        ROOT / "build/verification/requant_factor_isolated_20261205/tb_shared_miter.sv",
    ], "共享 DW 量化通过"),
}


def hashes(paths):
    return {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}


def run(command, cwd, log):
    with log.open("w") as output:
        output.write("$ " + shlex.join(map(str, command)) + "\n")
        output.flush()
        result = subprocess.run(list(map(str, command)), cwd=cwd, text=True, errors="replace",
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        output.write(result.stdout)
        if result.returncode:
            raise subprocess.CalledProcessError(result.returncode, command, output=result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", choices=("verilator", "vcs"), required=True)
    parser.add_argument("--executable", required=True)
    parser.add_argument("--container-vcs", help="VCS executable inside the selected container")
    parser.add_argument("--case", choices=tuple(CASES), required=True)
    parser.add_argument("--lanes", type=int, choices=(2, 16), default=2)
    args = parser.parse_args()
    executable = shutil.which(args.executable)
    if not executable:
        raise RuntimeError("simulator executable not found")
    executable = Path(executable).resolve(strict=True)
    top, sources, marker = CASES[args.case]
    parent = ROOT / "build/verification/arithmetic/requant_candidate_units"
    parent.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix=args.case + "-", dir=parent)).resolve()
    simv_runner = ROOT / "veri/sim/run_simv_lxc.sh"
    inputs = [*sources, Path(__file__).resolve(), executable]
    if args.simulator == "vcs":
        inputs.append(simv_runner)
    before = hashes(inputs)
    binary = out / "simulation"
    env_tmp = (out / "tmp")
    env_tmp.mkdir()
    os.environ.update(TMPDIR=str(env_tmp), TMP=str(env_tmp), TEMP=str(env_tmp))
    if args.simulator == "verilator":
        command = [executable, "--binary", "--timing", "--assert", "--timescale", "1ns/1ps",
                   "-j", "1", "--top-module", top, "--Mdir", out / "obj", "-o", binary,
                   *([f"-GLANES={args.lanes}"] if args.case == "shared_miter" else []), *sources]
        simulation = [binary]
    else:
        os.environ["VCS"] = str(executable)
        kind = subprocess.check_output(["file", "-b", str(executable)], text=True)
        if "ELF" in kind:
            compiler = str(executable)
        elif args.container_vcs:
            compiler = args.container_vcs
        else:
            raise RuntimeError("--container-vcs is required when VCS is a wrapper")
        command = [simv_runner, "/bin/bash", "-c", 'exec "$@"', "vcs-compile", compiler,
                   "-full64", "-sverilog", "-timescale=1ns/1ps", "+define+FOUR_STATE", "-top", top,
                   "-Mdir=" + str(out / "csrc"), "-o", binary,
                   *([f"-pvalue+{top}.LANES={args.lanes}"] if args.case == "shared_miter" else []), *sources]
        simulation = [simv_runner, binary]
    try:
        if args.simulator == "vcs":
            provenance = [simv_runner, "/bin/sh", "-c",
                'set -eu; : "${VCS_HOME:?VCS_HOME is required}"; '
                'sha256sum "$VCS_HOME/bin/vcs" "$VCS_HOME/linux64/bin/vcs1" '
                '"$VCS_HOME/linux64/lib/libvirsim.so" "$(command -v gcc)" "$(command -v g++)"']
            run(provenance, out, out / "tool_inputs_before.log")
            run([simv_runner, "/bin/sh", "-c", '"$VCS_HOME/bin/vcs" -ID'], out, out / "vcs_version.log")
            run([simv_runner, "gcc", "--version"], out, out / "gcc_version.log")
            run([simv_runner, "g++", "--version"], out, out / "gxx_version.log")
        run(command, out, out / "build.log")
        run(simulation, out, out / "simulation.stdout.log")
        if marker not in (out / "simulation.stdout.log").read_text():
            raise RuntimeError("test pass marker missing")
        if args.simulator == "vcs":
            run(provenance, out, out / "tool_inputs_after.log")
            before_tools = (out / "tool_inputs_before.log").read_text().splitlines()[1:]
            after_tools = (out / "tool_inputs_after.log").read_text().splitlines()[1:]
            if before_tools != after_tools:
                raise RuntimeError("simulator or compiler changed during simulation")
    finally:
        if hashes(inputs) != before:
            raise RuntimeError("input changed during simulation")
    print("PASS", args.simulator, args.case, out)


if __name__ == "__main__":
    main()
