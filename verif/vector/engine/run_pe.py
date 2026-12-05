#!/usr/bin/env python3
"""验证共享16位PE乘法器与精确32位乘积组装。"""
from pathlib import Path
import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

def run(command, log):
    log = resolve_build_directory(log)
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open('x') as stream:
        stream.write('$ ' + ' '.join(map(str, command)) + '\n')
        stream.flush()
        completed = subprocess.run(list(map(str, command)), cwd=log.parent, env=tool_environment(log.parent),
                                   stdout=stream, stderr=subprocess.STDOUT)
    if completed.returncode:
        raise RuntimeError(log.read_text()[-12000:])

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--out', type=Path, default=ROOT / 'build/vector_pe')
    parser.add_argument('--jobs', type=int, default=1)
    args = parser.parse_args()
    try:
        output_root = resolve_build_directory(args.out)
    except ValueError as error:
        parser.error(str(error))
    executable = shutil.which(args.verilator)
    if executable is None:
        parser.error(f'Verilator executable not found: {args.verilator}')
    args.verilator = str(Path(executable).resolve())
    output_root.mkdir(parents=True, exist_ok=True)
    folder = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=output_root))
    print(f'输出目录：{folder}', flush=True)
    sources = [ROOT / 'rtl/npu/conv/vector/vector_pe.sv', HERE / 'pe_main.cpp', Path(__file__).resolve(),
               ROOT / 'veri/sim/build_paths.py']
    identity = {str(src.relative_to(ROOT)): hashlib.sha256(src.read_bytes()).hexdigest() for src in sources}
    run([args.verilator, '--cc', '--exe', '--assert', '--top-module', 'vector_pe',
         '--Mdir', folder / 'obj', '-Wno-fatal', '--output-groups', '0',
         '-CFLAGS', '-std=c++17 --param=ggc-min-expand=5 --param=ggc-min-heapsize=4096',
         sources[0], sources[1]], folder / 'verilate.log')
    run(['make', '-C', folder / 'obj', '-f', 'Vvector_pe.mk', '-j', args.jobs,
         'OPT_FAST=-O1', 'OPT_SLOW=-O0', 'OPT_GLOBAL=-O1', 'VK_PCH_I_FAST=',
         'VK_PCH_I_SLOW=', 'CFG_CXXFLAGS_PCH=-E'], folder / 'build.log')
    if any(hashlib.sha256((ROOT / src).read_bytes()).hexdigest() != digest for src, digest in identity.items()):
        raise RuntimeError('Source identity changed during compilation')
    executable = resolve_build_directory(folder / 'obj/Vvector_pe')
    run([executable], folder / 'functional.log')
    output = (folder / 'functional.log').read_text()
    match = re.search(r'VECTOR_PE_PASS comparisons=(\d+) full_products=(\d+)', output)
    if not match:
        raise RuntimeError('Verification result is incomplete')
    summary = {'passed': True, 'output_directory': str(folder), 'executable': str(executable),
               'multipliers_per_pe': 1, 'multiplier_input_bits': 16,
               'comparisons': int(match[1]), 'full_products': int(match[2]),
               'source_sha256': identity,
               'executable_sha256': hashlib.sha256(executable.read_bytes()).hexdigest(),
               'verilator': subprocess.check_output([args.verilator, '--version'], cwd=folder,
                                                    env=tool_environment(folder), text=True).strip()}
    with (folder / 'summary.json').open('x') as stream:
        stream.write(json.dumps(summary, indent=2) + '\n')
    print(output, end='')

if __name__ == '__main__':
    main()
