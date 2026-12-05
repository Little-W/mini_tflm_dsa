#!/usr/bin/env python3
"""Run the 64-bit AXI INT16 cross-word window cases in both response modes."""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'verif/conv/frontend/tools'))
from diagnostics import review_warnings


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def command(arguments, log, cwd, environment):
    with log.open('w') as stream:
        stream.write('$ ' + ' '.join(map(str, arguments)) + '\n')
        stream.flush()
        subprocess.run(list(map(str, arguments)), cwd=cwd, env=environment,
                       stdout=stream, stderr=subprocess.STDOUT, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT/'build/verification/dma/ordered_window_cross_word')
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--jobs', type=int, default=2)
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error('--jobs must be positive')
    paths = runpy.run_path(str(ROOT/'veri/sim/build_paths.py'))
    try:
        out = paths['resolve_build_directory'](args.out)
    except ValueError as error:
        parser.error(str(error))
    out.mkdir(parents=True, exist_ok=False)
    environment = paths['tool_environment'](out)
    conv = ROOT/'rtl/npu/conv'
    sources = [conv/'conv_im2col_pkg.sv', conv/'vector_engine_pkg.sv']
    sources += [path for path in sorted(conv.rglob('*.sv')) if path not in sources]
    sources += sorted((ROOT/'rtl/npu/dma').rglob('*.sv'))
    sources += [ROOT/'rtl/common/memory/pseudo_dual_port_ram.v',
                HERE/'window_dma_top.sv', HERE/'cross_word.cpp']
    sources = runpy.run_path(str(ROOT/'verif/monitors/support/sources.py'))['with_observers'](sources)
    dependencies = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    inputs = dependencies['input_files'](sources, ROOT, include_dirs=(ROOT/'include',))
    inputs += [ROOT/'verif/conv/npu/simulator.vlt']
    source_hashes = {str(path.relative_to(ROOT)): digest(path) for path in inputs}
    source_set_sha256 = hashlib.sha256(json.dumps(source_hashes, sort_keys=True,
                                                   separators=(',', ':')).encode()).hexdigest()
    manifest = HERE/'reviewed_cross_word_diagnostics.json'
    configuration = json.loads(manifest.read_text())['configuration']
    verilator_path = shutil.which(args.verilator)
    if not verilator_path:
        raise RuntimeError('Verilator executable was not found')
    frontend = Path(verilator_path).resolve()
    backend = (frontend.parent/'verilator_bin').resolve()
    if not backend.is_file():
        raise RuntimeError('Verilator backend was not found beside its frontend')
    options = ['--cc', '--exe', '--timing', '--timescale', '1ns/1ps', '--assert',
               '--top-module', 'window_dma_top', '-Wno-fatal']
    generation = ['--output-groups', '0', '--output-split', '12000']
    actual_configuration = {
        'top': 'window_dma_top', 'bus_width': 64, 'window_lanes': 8,
        'coalesce_modes': [0, 1], 'verilator_options': options,
        'generation_options': generation, 'cxx_standard': '-std=c++20',
        'source_set_sha256': source_set_sha256,
        'verilator_frontend_sha256': digest(frontend), 'verilator_backend_sha256': digest(backend)
    }
    if configuration != actual_configuration:
        raise RuntimeError('测试配置、源码或Verilator摘要与已审核诊断不一致')
    # The frontend selects this backend; ignore environment overrides of tool selection and flags.
    for key in ('VERILATOR_BIN', 'VERILATOR_TEST_FLAGS', 'VERILATOR_ROOT', 'VERILATOR_GDB', 'VERILATOR_VALGRIND'):
        environment.pop(key, None)
    environment['VERILATOR_BIN'] = 'verilator_bin'
    inputs += [Path(__file__).resolve(), ROOT/'verif/monitors/support/sources.py',
               ROOT/'scripts/rtl/source_files.py', ROOT/'veri/sim/build_paths.py',
               ROOT/'verif/conv/frontend/tools/diagnostics.py', manifest, frontend, backend]
    hashes = {str(path): digest(path) for path in inputs}
    results = []
    unreviewed = []
    for enabled in (0, 1):
        folder = out/('merged' if enabled else 'split')
        folder.mkdir()
        obj = folder/'obj'
        command([frontend, *options,
                 '-GBUS_WIDTH=64', '-GWINDOW_LANES=8', f'-GS16_COALESCE={enabled}',
                 '--Mdir', obj, *generation,
                 '-CFLAGS', f'-std=c++20 -DS16_COALESCE={enabled}', '-I'+str(ROOT/'include'),
                 ROOT/'verif/conv/npu/simulator.vlt', *sources], folder/'elaborate.log', folder, environment)
        warnings = [line for line in (folder/'elaborate.log').read_text().splitlines()
                    if line.startswith('%Warning')]
        reviewed, pending = review_warnings(warnings, ROOT, manifest)
        unreviewed += [{'coalesce': bool(enabled), 'warning': line} for line in pending]
        command(['make', '-C', obj, '-f', 'Vwindow_dma_top.mk', '-j', args.jobs,
                 'OPT_FAST=-O1', 'OPT_SLOW=-O0', 'OPT_GLOBAL=-O1', 'VK_PCH_I_FAST=',
                 'VK_PCH_I_SLOW=', 'CFG_CXXFLAGS_PCH=-E'], folder/'compile.log', folder, environment)
        compile_warnings = [line for line in (folder/'compile.log').read_text().splitlines()
                            if '%Warning' in line or 'warning:' in line or 'error:' in line]
        unreviewed += [{'coalesce': bool(enabled), 'warning': line} for line in compile_warnings]
        status = 0
        try:
            command([obj/'Vwindow_dma_top'], folder/'run.log', folder, environment)
        except subprocess.CalledProcessError as error:
            status = error.returncode
        text = (folder/'run.log').read_text()
        marker = f'CROSS_WORD_PASS coalesce={enabled} bus_width=64 lanes=8 channels=6'
        results.append({'coalesce': bool(enabled), 'log': str(folder/'run.log'),
                         'reviewed_diagnostics': reviewed,
                        'returncode': status, 'passed': status == 0 and text.splitlines().count(marker) == 1})
    if any(digest(path) != value for path, value in hashes.items()):
        raise RuntimeError('Inputs changed during the run')
    passed = not unreviewed and all(result['passed'] for result in results)
    (out/'summary.json').write_text(json.dumps({'passed': passed, 'runs': results, 'source_sha256': hashes,
                                               'unreviewed_diagnostics': unreviewed}, indent=2)+'\n')
    if not passed:
        raise RuntimeError('测试失败或诊断尚未逐项审核')
    print('CROSS_WORD_MODES_PASS', out)


if __name__ == '__main__':
    main()
