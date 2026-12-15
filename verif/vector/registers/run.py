#!/usr/bin/env python3
"""验证向量计算寄存器、字节写入与任务互斥。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
sys.path.insert(0, str(ROOT))
from build_paths import resolve_build_directory, tool_environment
from scripts.rtl.source_files import input_files, with_dependencies


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--out', type=Path, default=ROOT / 'build/vector_engine_regs')
    parser.add_argument('--capable', type=int, choices=[0, 1], default=1)
    parser.add_argument('--pool-max-taps', type=int, default=256)
    parser.add_argument('--legacy-parameters', action='store_true')
    args = parser.parse_args()
    executable = shutil.which(args.verilator)
    if executable or '/' in args.verilator:
        args.verilator = str(Path(executable or args.verilator).resolve())
    output_root = resolve_build_directory(args.out)
    output_root.mkdir(parents=True, exist_ok=True)
    out = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=output_root))
    environment = tool_environment(out)
    print(f'输出目录：{out}', flush=True)
    sources = [ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv',
               ROOT / 'rtl/axi_top/npu_axil_reg_if.sv',
               HERE / 'tb_vector_engine_regs.sv']
    sources = with_dependencies(sources, ROOT)
    dependencies = input_files(sources, ROOT) + [Path(__file__).resolve(),
                    ROOT / 'scripts/rtl/source_files.py', ROOT / 'veri/sim/build_paths.py']
    hashes = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in dependencies}
    cmd = [args.verilator, '--cc', '--exe', '--main', '--timing', '--timescale', '1ns/1ps', '--assert', '-Wno-fatal',
           '--top-module', 'tb_vector_engine_regs', '--Mdir', str(out / 'obj'),
           '--output-groups', '0', '--output-split', '12000',
           '-CFLAGS', '-std=c++17 --param=ggc-min-expand=5 --param=ggc-min-heapsize=4096',
           f'-GCAPABLE={args.capable}', f'-GPOOL_LIMIT={args.pool_max_taps}',
           *(['-DVECTOR_REGS_LEGACY_PARAMETERS'] if args.legacy_parameters else []),
           *[str(p) for p in sources]]
    make_cmd = ['make', '-C', str(out / 'obj'), '-f', 'Vtb_vector_engine_regs.mk', '-j', '1',
                'OPT_FAST=-O0', 'OPT_SLOW=-O0', 'OPT_GLOBAL=-O0',
                'VK_PCH_I_FAST=', 'VK_PCH_I_SLOW=', 'CFG_CXXFLAGS_PCH=-E']
    with (out / 'build.log').open('w') as stream:
        stream.write('COMMAND: ' + shlex.join(cmd) + '\n'); stream.flush()
        build = subprocess.run(cmd, cwd=out, env=environment, stdout=stream, stderr=subprocess.STDOUT)
        if build.returncode == 0:
            stream.write('COMMAND: ' + shlex.join(make_cmd) + '\n'); stream.flush()
            build = subprocess.run(make_cmd, cwd=out, env=environment, stdout=stream, stderr=subprocess.STDOUT)
    if build.returncode:
        print((out / 'build.log').read_text()[-8000:])
        return build.returncode
    diagnostics = [line for line in (out / 'build.log').read_text().splitlines()
                   if line.lstrip().startswith(('%Warning', '%Error', 'Warning:')) or 'warning:' in line.lower()]
    if diagnostics:
        print('未审核的编译诊断：\n' + '\n'.join(diagnostics))
        return 1
    run = subprocess.run([str(out / 'obj/Vtb_vector_engine_regs')],
                         cwd=out, env=environment, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (out / 'run.log').write_text(run.stdout)
    unchanged = hashes == {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in dependencies}
    expected_checks = 318 if args.legacy_parameters else 326
    markers = re.findall(r'^VECTOR_ENGINE_REGS_PASS checks=(\d+) starts=(\d+)$', run.stdout, re.M)
    passed = run.returncode == 0 and markers == [(str(expected_checks), '1')] and unchanged
    (out / 'summary.json').write_text(json.dumps({
        'passed': passed, 'returncode': run.returncode, 'expected_checks': expected_checks,
        'capable': args.capable, 'pool_max_taps': args.pool_max_taps,
        'legacy_parameters': args.legacy_parameters,
        'source_sha256': hashes, 'sources_unchanged_during_build': unchanged,
        'binary_sha256': hashlib.sha256((out / 'obj/Vtb_vector_engine_regs').read_bytes()).hexdigest(),
        'build_command': cmd, 'make_command': make_cmd,
        'result': run.stdout.strip()}, indent=2) + '\n')
    print(run.stdout)
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
