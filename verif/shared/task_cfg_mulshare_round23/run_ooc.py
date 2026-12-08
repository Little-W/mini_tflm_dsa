#!/usr/bin/env python3
"""Prepare or run sequential Vivado OOC measurements for task configuration."""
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
sys.path.insert(0, str(ROOT / 'scripts/rtl'))
from source_files import input_files, with_dependencies


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def parse_reports(directory):
    utilization = (directory / 'utilization.rpt').read_text()
    timing = (directory / 'timing_summary.rpt').read_text()
    result = {}
    for label, key in [('Slice LUTs*', 'lut'), ('Slice Registers', 'ff'),
                       ('Block RAM Tile', 'bram_tiles'), ('DSPs', 'dsp')]:
        match = re.search(r'\|\s*' + re.escape(label) + r'\s*\|\s*([0-9.]+)', utilization)
        if not match:
            raise RuntimeError(f'missing {label} in {directory}')
        result[key] = float(match.group(1))
    match = re.search(r'WNS\(ns\)\s+TNS\(ns\).*\n\s*-+[^\n]*\n\s*([-+0-9.]+)\s+([-+0-9.]+)', timing)
    if not match:
        raise RuntimeError(f'missing setup WNS/TNS in {directory}')
    result['wns_ns'], result['tns_ns'] = map(float, match.groups())
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--vivado', default='vivado')
    parser.add_argument('--prepare-only', action='store_true', help='write input manifest without executing Vivado')
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('output must be an empty directory under build')
    tool = shutil.which(args.vivado)
    if not tool:
        parser.error('Vivado executable not found')
    tool = Path(tool).resolve(strict=True)
    original = ROOT / 'rtl/npu/top/npu_task_configuration.sv'
    candidate = HERE / 'npu_task_configuration_candidate.sv'
    tcl = HERE / 'ooc.tcl'
    sources = with_dependencies([original, candidate], ROOT)
    inputs = input_files(sources, ROOT, [ROOT / 'include'])
    inputs += [tcl, Path(__file__).resolve(), ROOT/'scripts/rtl/source_files.py', ROOT/'veri/sim/build_paths.py', tool]
    inputs = list(dict.fromkeys(path.resolve() for path in inputs))
    before = {str(path): digest(path) for path in inputs}
    out.mkdir(parents=True, exist_ok=True)
    source_list = out / 'sources.txt'
    source_list.write_text(''.join(str(path.resolve()) + '\n' for path in sources))
    commands = {}
    for label, top in [('reference', 'npu_task_configuration'), ('candidate', 'npu_task_configuration_candidate')]:
        directory = out / label
        directory.mkdir()
        commands[label] = [str(tool), '-mode', 'batch', '-source', str(tcl), '-log', str(directory/'vivado.log'),
                           '-journal', str(directory/'vivado.jou'), '-tclargs', str(ROOT), str(source_list), top]
    manifest = {'inputs_sha256': before, 'source_list_sha256': digest(source_list), 'source_files': list(map(str, sources)),
                'part': 'xc7a200tfbg484-3', 'clock_period_ns': 6.667, 'input_delay_ns': 0,
                'output_delay_ns': 0, 'generics_and_defines': str(tcl), 'commands': commands,
                'sequence': ['reference', 'candidate']}
    (out/'manifest.json').write_text(json.dumps(manifest, indent=2)+'\n')
    if args.prepare_only:
        print(json.dumps({'prepared': True, 'vivado_executed': False, 'output': str(out)}))
        return 0
    results = {}
    for label in ('reference', 'candidate'):
        directory = out / label
        with (directory/'stdout.log').open('w') as log:
            result = subprocess.run(commands[label], cwd=directory, env=tool_environment(directory),
                                    stdout=log, stderr=subprocess.STDOUT, timeout=7200)
        if result.returncode:
            raise RuntimeError(f'{label} Vivado failed: {result.returncode}; see {directory / "stdout.log"}')
        results[label] = parse_reports(directory)
    unchanged = all(path.is_file() and digest(path) == before[str(path)] for path in inputs)
    unchanged = unchanged and digest(source_list) == manifest['source_list_sha256']
    report = {'passed': unchanged, 'inputs_unchanged': unchanged, 'results': results}
    (out/'summary.json').write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps(report), flush=True)
    return 0 if unchanged else 1


if __name__ == '__main__':
    raise SystemExit(main())
