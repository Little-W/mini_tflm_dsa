#!/usr/bin/env python3
"""Run an isolated directed Verilator test against repository RTL."""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def run(test_path, rtl_path, top, marker, entry_path, synthesis=False):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--verilator', default='verilator')
    args = parser.parse_args()
    tool = shutil.which(args.verilator)
    if not tool:
        parser.error('找不到 Verilator')
    out = resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('输出目录必须为空')
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    dep_path = ROOT / 'scripts/rtl/source_files.py'
    deps = runpy.run_path(str(dep_path))
    sources = deps['with_dependencies']([ROOT / rtl_path, ROOT / test_path], ROOT)
    files = deps['input_files'](sources, ROOT, [ROOT / 'include'])
    files += [Path(entry_path).resolve(), Path(__file__).resolve(), dep_path, ROOT / 'veri/sim/build_paths.py', Path(tool).resolve()]
    files = sorted(set(p.resolve() for p in files))
    digest = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
    before = {str(p): digest(p) for p in files}
    results = []
    for mode in (('generic', 'synthesis') if synthesis else ('generic',)):
        directory = out / mode
        directory.mkdir()
        definitions = ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'] if mode == 'synthesis' else []
        command = [str(Path(tool).resolve()), '--binary', '--timing', '--assert', '-Wno-fatal', '-j', '1',
                   *definitions, '--top-module', top, '--Mdir', str(directory / 'obj'), *map(str, sources)]
        with (directory / 'build.log').open('x') as log:
            built = subprocess.run(command, cwd=directory, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=600)
        executed = None
        if built.returncode == 0:
            executed = subprocess.run([str(directory / 'obj' / ('V' + top)), '+verilator+seed+978451'],
                                      cwd=directory, env=env, capture_output=True, text=True, timeout=120)
            (directory / 'run.log').write_text(executed.stdout + executed.stderr)
        passed = built.returncode == 0 and executed is not None and executed.returncode == 0 and marker in executed.stdout
        results.append({'mode': mode, 'passed': passed, 'build_returncode': built.returncode,
                        'run_returncode': executed.returncode if executed else None, 'build_command': command})
    unchanged = all(p.is_file() and digest(p) == before[str(p)] for p in files)
    report = {'passed': all(r['passed'] for r in results) and unchanged, 'results': results,
              'inputs_unchanged': unchanged, 'input_sha256': before}
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({'passed': report['passed'], 'results': results}, ensure_ascii=False), flush=True)
    return 0 if report['passed'] else 1
