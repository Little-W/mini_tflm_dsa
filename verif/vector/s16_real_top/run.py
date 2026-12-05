#!/usr/bin/env python3
"""验证指定源码快照中的十六位空间运算真实顶层。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
DEFAULT_SOURCE = ROOT / 'build/verification/vector/shared_integration_v6'
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
sys.path.insert(0, str(ROOT / 'scripts/rtl'))
from build_paths import resolve_build_directory, tool_environment
from source_files import input_files, with_dependencies


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--source-root', type=Path, default=DEFAULT_SOURCE)
    parser.add_argument('--verilator', default=str(ROOT / 'perf_lab/performance_environment_20261125/tools/verilator/bin/verilator'))
    parser.add_argument('--lint-only', action='store_true')
    parser.add_argument('--jobs', type=int, default=1)
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error('--jobs must be positive')
    snapshot = args.source_root.resolve()
    if not (snapshot / 'rtl/npu').is_dir() or not (snapshot / 'test/s16_real_top_tb.sv').is_file():
        parser.error('--source-root must contain the RTL and s16_real_top_tb.sv')
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator not found: {args.verilator}')
    verilator = Path(executable).resolve()
    if args.out is None:
        parent = resolve_build_directory(ROOT / 'build/verification/vector/s16_real_top')
        parent.mkdir(parents=True, exist_ok=True)
        out = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=parent))
    else:
        out = resolve_build_directory(args.out)
        if out == (ROOT / 'build').resolve() or out == snapshot or out.is_relative_to(snapshot) or snapshot.is_relative_to(out):
            parser.error('--out must be separate from the source snapshot')
        if out.exists() and (not out.is_dir() or any(out.iterdir())):
            parser.error('--out must be an empty subdirectory of build')
        out.mkdir(parents=True, exist_ok=True)
    if out == snapshot or out.is_relative_to(snapshot) or snapshot.is_relative_to(out):
        parser.error('--out must be separate from the source snapshot')
    env = tool_environment(out)
    work = out / 'work'
    work.mkdir()
    npu = snapshot / 'rtl/npu'
    packages = [npu / 'conv/conv_im2col_pkg.sv', npu / 'conv/vector_engine_pkg.sv']
    sources = packages + [p for p in sorted(npu.rglob('*.sv')) if p not in packages] + sorted(npu.rglob('*.v'))
    sources += [snapshot / 'rtl/common' / name for name in (
        'memory/regfile.v', 'logic/onehot_check.sv', 'compare/add_equal.sv',
        'arithmetic/add3_equal.sv', 'arithmetic/parallel_prefix_add.sv', 'memory/pseudo_dual_port_ram.v')]
    sources += [snapshot / 'rtl/axi_top/npu_axil_top.sv', snapshot / 'rtl/axi_top/npu_axil_reg_if.sv',
                snapshot / 'rtl/axi_top/s16_status_capture.sv', ROOT / 'verif/conv/npu/axi_memory.sv',
                snapshot / 'test/s16_real_top_tb.sv', ROOT / 'verif/monitors/support/requant_group_buffer_observer.sv']
    sources = with_dependencies(sources, snapshot)
    config = ROOT / 'verif/conv/npu/simulator.vlt'
    inputs = input_files(sources + [config, Path(__file__).resolve(), snapshot / 'test/s16_csr_tasks.svh',
                         ROOT / 'scripts/rtl/source_files.py', ROOT / 'veri/sim/build_paths.py'],
                         snapshot, [snapshot / 'include', snapshot / 'test', npu / 'ps_compact'])
    before = {str(path): digest(path) for path in inputs}
    (out / 'inputs_before.json').write_text(json.dumps(before, indent=2) + '\n')
    cmd = [str(verilator), '-O0', '--lint-only' if args.lint_only else '--binary', '--timing', '--assert',
           '-sv', '--top-module', 's16_real_top_tb', '-Wno-fatal', f'-I{snapshot / "include"}',
           f'-I{snapshot / "test"}', f'-I{npu / "ps_compact"}', '-DNPU_S16_EXPERIMENT=1',
           '-DGEMPACT_PS_COMPRESS=1', '-DGEMMORA_PS_POOL_BYTES=49152', '-DGEMMORA_PS_FORCE_RAW=1']
    if not args.lint_only:
        cmd += ['--output-groups', '0', '--output-split', '10000', '--output-split-cfuncs', '1000',
                '--Mdir', str(out / 'obj'), '-j', str(args.jobs), '-CFLAGS', '-std=c++20 -O0',
                '-MAKEFLAGS', 'OPT_FAST=-O0 OPT_SLOW=-O0 OPT_GLOBAL=-O0 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E']
    cmd += [str(config), *(str(path) for path in sources)]
    with (out / 'build.log').open('w') as log:
        log.write('COMMAND: ' + repr(cmd) + '\n')
        log.flush()
        rc = subprocess.run(cmd, cwd=work, env=env, stdout=log, stderr=subprocess.STDOUT).returncode
    after = {str(path): digest(path) for path in inputs}
    (out / 'inputs_after.json').write_text(json.dumps(after, indent=2) + '\n')
    report = {'passed': False, 'source_root': str(snapshot), 'compile_command': cmd,
              'compile_exit': rc, 'inputs_unchanged': before == after,
              'verilator': str(verilator), 'verilator_sha256': digest(verilator),
              'lint_only': args.lint_only}
    if rc or before != after:
        (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
        return 1
    if args.lint_only:
        report['passed'] = True
        (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
        print('S16_REAL_TOP_LINT_PASS')
        return 0
    binary = out / 'obj/Vs16_real_top_tb'
    report['executable_sha256'] = digest(binary)
    run = subprocess.run([str(binary), '+NO_RANDOM_WAIT'], cwd=work, env=env,
                         capture_output=True, text=True, timeout=300)
    (out / 'run.log').write_text(run.stdout + run.stderr)
    final = {str(path): digest(path) for path in inputs}
    (out / 'inputs_after_run.json').write_text(json.dumps(final, indent=2) + '\n')
    report.update(run_exit=run.returncode, inputs_unchanged=before == after == final,
                  passed=run.returncode == 0 and 'S16_REAL_TOP_PASS' in run.stdout and before == after == final)
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
    print(run.stdout + run.stderr, flush=True)
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    sys.exit(main())
