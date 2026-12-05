#!/usr/bin/env python3
"""Compare the shared multiplier against its cycle-accurate reference."""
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
    completed = subprocess.run([str(value) for value in command], cwd=out, env=env,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, errors='replace', timeout=1200)
    (out / name).write_text('COMMAND: ' + json.dumps([str(value) for value in command]) + '\n' + completed.stdout)
    return completed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--backend', required=True, choices=('vcs', 'verilator'))
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--vcs', default='vcs')
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('output directory must be empty')
    tool = shutil.which(args.vcs if args.backend == 'vcs' else args.verilator)
    if not tool:
        parser.error('simulator executable not found')
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    sources = [HERE / 'requant_multiplier_reference.sv',
               ROOT / 'rtl/npu/writeback/requant/requant_shared_multiplier.sv',
               HERE / 'tb_multiplier_equivalence.sv']
    inputs = [*sources, Path(__file__).resolve(), ROOT / 'veri/sim/build_paths.py', Path(tool).resolve()]
    simv_runner = ROOT / 'veri/sim/run_simv_lxc.sh'
    if args.backend == 'vcs':
        inputs.append(simv_runner)
    before = {str(path): digest(path) for path in inputs}
    if args.backend == 'vcs':
        env['VCS'] = tool
        command = [tool, '-full64', '-sverilog', '-timescale=1ns/1ps', '-top',
                   'tb_multiplier_equivalence', '-o', out / 'simv', *sources]
        simulation = ['bash', simv_runner, out / 'simv']
    else:
        command = [tool, '--binary', '--timing', '--timescale', '1ns/1ps', '--assert',
                   '--top-module', 'tb_multiplier_equivalence', '--Mdir', out / 'obj',
                   '-j', '1', *sources]
        simulation = [out / 'obj/Vtb_multiplier_equivalence']
    built = execute(command, out, 'build.log', env)
    run = execute(simulation, out, 'run.log', env) if built.returncode == 0 else None
    text = run.stdout if run else ''
    matches = re.findall(r'^MULTIPLIER_EQUIVALENCE_PASS steps=(\d+) unknown_checks=(\d+)$', text, re.M)
    diagnostics = [line for line in built.stdout.splitlines()
                   if line.startswith('%Warning') or line.startswith('%Error') or
                   re.match(r'^\s*(?:Warning|Error|Fatal)(?:[:\-\[]|\s)', line)]
    unchanged = all(path.is_file() and digest(path) == before[str(path)] for path in inputs)
    expected_unknown = 80 if args.backend == 'vcs' else 0
    passed = (built.returncode == 0 and run is not None and run.returncode == 0 and
              len(matches) == 1 and int(matches[0][0]) >= 3 and int(matches[0][1]) == expected_unknown and
              'MULTIPLIER_MISMATCH' not in text and not diagnostics and unchanged)
    result = {'passed': passed, 'backend': args.backend, 'comparison': matches,
              'build_returncode': built.returncode, 'run_returncode': run.returncode if run else None,
              'input_sha256': before, 'inputs_unchanged': unchanged, 'diagnostics': diagnostics}
    (out / 'summary.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({'passed': passed, 'backend': args.backend, 'comparison': matches}))
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
