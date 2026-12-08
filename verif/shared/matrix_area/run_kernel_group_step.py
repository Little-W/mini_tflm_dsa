#!/usr/bin/env python3
"""Compare the kernel group stride candidate with the production module."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def execute(command, out, name, env):
    command = list(map(str, command))
    result = subprocess.run(command, cwd=out, env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, errors='replace', timeout=1200)
    (out / name).write_text('COMMAND: ' + json.dumps(command) + '\n' + result.stdout)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--backend', required=True, choices=('vcs', 'verilator'))
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--vcs', default='vcs')
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('output directory must be empty and below build')
    tool = shutil.which(args.vcs if args.backend == 'vcs' else args.verilator)
    if tool is None:
        parser.error('simulator executable not found')
    tool = str(Path(tool).resolve())
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    sources = [ROOT / 'rtl/npu/loaders/kernel/kernel_group_step.sv',
               HERE / 'kernel_group_step_candidate.sv', HERE / 'tb_kernel_group_step.sv']
    inputs = [*sources, Path(__file__).resolve(), ROOT / 'veri/sim/build_paths.py', Path(tool).resolve()]
    runner = ROOT / 'veri/sim/run_simv_lxc.sh'
    if args.backend == 'vcs':
        inputs.append(runner)
    before = {str(path): digest(path) for path in inputs}
    if args.backend == 'vcs':
        env['VCS'] = tool
        build = [tool, '-full64', '-sverilog', '-timescale=1ns/1ps', '-top', 'tb_kernel_group_step',
                 '-o', out / 'simv', *sources]
        simulation = ['bash', runner, out / 'simv']
    else:
        build = [tool, '--binary', '--timing', '--assert', '-Wno-CASEOVERLAP', '--timescale', '1ns/1ps', '--top-module',
                 'tb_kernel_group_step', '--Mdir', out / 'obj', '-j', '1', *sources]
        simulation = [out / 'obj/Vtb_kernel_group_step']
    compilation = execute(build, out, 'compile.log', env)
    result = execute(simulation, out, 'run.log', env) if compilation.returncode == 0 else None
    text = result.stdout if result else ''
    matches = re.findall(r'^KERNEL_GROUP_STEP_PASS cycles=(\d+) comparisons=(\d+) unknown_injections=(\d+)$', text, re.M)
    unchanged = all(path.is_file() and digest(path) == before[str(path)] for path in inputs)
    passed = (compilation.returncode == 0 and result is not None and result.returncode == 0 and
              len(matches) == 1 and matches[0][:2] == ('100000', '300000') and
              (int(matches[0][2]) > 0 if args.backend == 'vcs' else matches[0][2] == '0') and unchanged)
    report = {'passed': passed, 'backend': args.backend, 'results': matches,
              'build_returncode': compilation.returncode, 'run_returncode': result.returncode if result else None,
              'input_sha256': before, 'inputs_unchanged': unchanged}
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({'passed': passed, 'backend': args.backend, 'results': matches}))
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
