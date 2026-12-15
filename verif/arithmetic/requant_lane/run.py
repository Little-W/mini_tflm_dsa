#!/usr/bin/env python3
"""验证正式共享重量化通道的 INT8 与 NMSIS INT16 计算。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--verilator', default='verilator')
    args = parser.parse_args()
    tool = shutil.which(args.verilator)
    if not tool:
        parser.error('找不到 Verilator')
    out = resolve_build_directory(args.out)
    if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('输出目录必须为空')
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    dependencies = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    sources = [ROOT/'rtl/npu/writeback/requant/requant_pkg.sv',
               ROOT/'rtl/npu/writeback/requant/requant_shared_multiplier.sv',
               ROOT/'rtl/npu/writeback/requant/requant_compute_lane.sv',
               ROOT/'verif/arithmetic/requant_lane/tb_shared_lane.sv']
    sources = dependencies['with_dependencies'](sources, ROOT)
    inputs = dependencies['input_files'](sources, ROOT, [ROOT/'include'])
    inputs += [Path(__file__).resolve(), ROOT/'scripts/rtl/source_files.py', ROOT/'veri/sim/build_paths.py']
    inputs = sorted(set(path.resolve() for path in inputs))
    before = {str(path): digest(path) for path in inputs}
    command = [str(Path(tool).resolve()), '--binary', '--timing', '--timescale', '1ns/1ps', '--assert', '-Wno-fatal',
               '--top-module', 'tb_shared_lane', '--Mdir', str(out/'obj'), '-j', '1', *map(str, sources)]
    with (out/'build.log').open('w') as log:
        build = subprocess.run(command, cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=600)
    run = None
    if build.returncode == 0:
        run = subprocess.run([str(out/'obj/Vtb_shared_lane'), '+verilator+seed+978451'],
                             cwd=out, env=env, capture_output=True, text=True, timeout=120)
        (out/'run.log').write_text(run.stdout+run.stderr)
    text = run.stdout if run else ''
    matches = re.findall(r'共享量化流水测试通过 samples=(\d+)', text)
    count = int(matches[0]) if len(matches) == 1 else 0
    unchanged = all(path.is_file() and digest(path) == before[str(path)] for path in inputs)
    warnings = [line for line in (out/'build.log').read_text().splitlines()
                if line.startswith('%Warning') or 'warning:' in line or 'error:' in line]
    passed = build.returncode == 0 and run is not None and run.returncode == 0 and count == 1001 and unchanged and not warnings
    report = {'passed': passed, 'checks': count, 'expected_checks': 1001,
              'build_returncode': build.returncode, 'run_returncode': run.returncode if run else None,
              'inputs_unchanged': unchanged, 'input_sha256': before, 'build_command': command,
              'unreviewed_diagnostics': warnings}
    (out/'summary.json').write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps({'passed': passed, 'checks': count}), flush=True)
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
