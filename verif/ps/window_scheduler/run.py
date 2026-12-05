#!/usr/bin/env python3
"""使用独立模型检查完整帧与切片帧的 PS 窗口调度。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'scripts/rtl'))
sys.path.insert(0, str(ROOT / 'veri/sim'))
from source_files import input_files, with_dependencies
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--rtl', type=Path)
    parser.add_argument('--test-dir', type=Path, default=HERE)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--fpga', action='store_true')
    parser.add_argument('--reuse-build', action='store_true')
    parser.add_argument('--reuse-from', type=Path)
    args = parser.parse_args()
    source_root = args.source_root.resolve()
    rtl = (args.rtl or source_root / 'rtl/npu/control/ps_window_scheduler.sv').resolve()
    test_dir = args.test_dir.resolve()
    if args.reuse_build != (args.reuse_from is not None):
        parser.error('--reuse-build requires --reuse-from, and vice versa')
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator not found: {args.verilator}')
    args.verilator = str(Path(executable).resolve())
    if args.out is None:
        parent = resolve_build_directory(ROOT / 'build/verification/ps/window_scheduler')
        parent.mkdir(parents=True, exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix='run-', dir=parent))
    else:
        out = resolve_build_directory(args.out)
        if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
            parser.error('--out must be an empty subdirectory of build')
        out.mkdir(parents=True, exist_ok=True)
    reuse = resolve_build_directory(args.reuse_from) if args.reuse_from is not None else None
    if reuse is not None and (not reuse.is_dir() or out.is_relative_to(reuse) or reuse.is_relative_to(out)):
        parser.error('--reuse-from must be an existing separate build directory')
    env = tool_environment(out)
    reports = {}
    version = subprocess.check_output([args.verilator, '--version'], cwd=out, env=env, text=True).strip()
    for name, cpp in [('unsliced', 'window_scheduler_test.cpp'),
                      ('sliced', 'window_scheduler_fragment_test.cpp')]:
        target = out / name
        target.mkdir()
        case_env = tool_environment(target)
        helper = source_root / 'rtl/common/logic/onehot_check.sv'
        storage = source_root / 'rtl/common/memory/regfile.v'
        prefix_adder = source_root / 'rtl/common/arithmetic/parallel_prefix_add.sv'
        comparator = source_root / 'rtl/common/compare/unsigned_compare.sv'
        # 编译文件与源码摘要共用完整依赖列表，独立参考文件中的模块定义优先保留。
        rtl_sources = with_dependencies([
            rtl, helper, storage, prefix_adder, comparator,
            HERE / 'window_scheduler_tb.sv', ROOT / 'verif/monitors/support/ps_window_scheduler_observer.sv',
        ], source_root)
        sources = input_files(rtl_sources + [test_dir / cpp, test_dir / 'window_scheduler_ref.hpp',
                              Path(__file__).resolve(), ROOT / 'scripts/rtl/source_files.py',
                              ROOT / 'veri/sim/build_paths.py'], source_root, [test_dir])
        hashes = {str(path): digest(path) for path in sources}
        binary = (reuse / name if reuse is not None else target) / 'obj/Vps_window_scheduler'
        command = [args.verilator, '--cc', '--exe', '--build', '--assert', '-j', '1',
                   '--top-module', 'window_scheduler_tb', '--prefix', 'Vps_window_scheduler', '--Mdir', str(target / 'obj'),
                   '-Wno-fatal', '--output-groups', '0',
                   '-CFLAGS', '-std=c++17 -O1 -fsanitize=undefined -fno-sanitize-recover=all',
                   '-LDFLAGS', '-fsanitize=undefined', '-MAKEFLAGS',
                   '-B OPT_FAST=-O1 OPT_SLOW=-O1 OPT_GLOBAL=-O1 '
                   'VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E']
        if args.fpga:
            command += ['-DXILINX_FPGA=1']
        command += [str(path) for path in rtl_sources] + [str(test_dir / cpp)]
        started = time.monotonic()
        if args.reuse_build:
            previous = json.loads((reuse / name / 'summary.json').read_text())
            if (previous.get('passed') is not True or previous['source_sha256'] != hashes or
                    previous['binary_sha256'] != digest(binary) or
                    previous.get('fpga', False) != args.fpga):
                raise RuntimeError(f'{name}: saved executable differs from current sources')
            command = previous['compile_command']
            reuse_files = (reuse / name / 'summary.json', reuse / name / 'compile.log', binary)
            reuse_hashes = {path: digest(path) for path in reuse_files}
            shutil.copyfile(reuse / name / 'compile.log', target / 'compile.log')
        else:
            with (target / 'compile.log').open('w') as log:
                result = subprocess.run(command, cwd=target, env=case_env, stdout=log, stderr=subprocess.STDOUT)
            if result.returncode:
                raise RuntimeError(f'{name}: compilation failed; see {target / "compile.log"}')
        result = subprocess.run([str(binary)], text=True, capture_output=True, cwd=target, env=case_env)
        (target / 'run.log').write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(f'{name}: {result.stdout}{result.stderr}')
        report = json.loads(result.stdout.strip().splitlines()[-1])
        if not report['passed'] or hashes != {str(path): digest(path) for path in sources}:
            raise RuntimeError(f'{name}: validation failed or source files changed')
        if reuse is not None and any(digest(path) != value for path, value in reuse_hashes.items()):
            raise RuntimeError(f'{name}: reused build files changed')
        commands = [line for line in (target / 'compile.log').read_text().splitlines()
                    if ' -c ' in line and ' -o ' in line]
        if not commands or any('-fsanitize=undefined' not in line for line in commands):
            raise RuntimeError(f'{name}: a translation unit lacks UBSan')
        report.update(source_sha256=hashes, binary_sha256=digest(binary),
                      rtl_source_files=[str(path) for path in rtl_sources],
                      compile_command=command, run_command=[str(binary)],
                      undefined_behavior_sanitizer=True, sanitized_translation_units=len(commands),
                      elapsed_seconds=time.monotonic() - started, verilator=version, fpga=args.fpga,
                      reuse_from=str(reuse) if reuse is not None else None,
                      input_format='One matrix row contains zero to four 128-bit words; per-bank reservation uses reserve_rows.')
        (target / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
        reports[name] = report
        print(json.dumps({'test': name, **{key: value for key, value in report.items()
                                         if key not in ('source_sha256', 'compile_command')}}), flush=True)
    summary = dict(passed=True, cases=sum(r['cases'] for r in reports.values()),
                   commands=sum(r['commands'] for r in reports.values()), tests=reports)
    (out / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')


if __name__ == '__main__':
    main()
