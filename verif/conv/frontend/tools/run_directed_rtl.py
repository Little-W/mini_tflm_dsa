#!/usr/bin/env python3
"""Run self-checking AXI/control RTL benches and retain every lint diagnostic."""
import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = ROOT.parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(REPO_ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
sys.path.insert(0, str(ROOT/'tools'))
from diagnostics import _review_entries, scope_sha256
OUTPUT=REPO_ROOT/'build/verification/conv/frontend'
COMMON = [
    'rtl/conv_im2col_pkg.sv',  'rtl/conv_sdp_ram.sv', 'rtl/conv_next_use_predictor.sv',
    'rtl/conv_axi_span_reader.sv', 'rtl/conv_read_cache.sv', 'rtl/conv_im2col_frontend.sv',
]
RTL = REPO_ROOT / 'rtl/npu/conv'
COMMON = [str((RTL.parent / 'dma/cache' / Path(name).name if Path(name).name in {'conv_read_cache.sv', 'conv_sdp_ram.sv', 'conv_next_use_predictor.sv'} else RTL / 'axi_read' / Path(name).name if Path(name).name == 'conv_axi_span_reader.sv' else RTL / Path(name).name if Path(name).name == 'conv_im2col_pkg.sv' else RTL / 'im2col' / Path(name).name)) for name in COMMON]
import runpy
COMMON = [str(p) for p in runpy.run_path(str(REPO_ROOT / "verif/monitors/support/sources.py"))["with_observers"](COMMON)]
SEMANTIC_OPTIONS = ['--timing', '--assert', '-Wall', '-Wno-fatal', '-DCONV_ASSERT', '-DNPU_SIM_ASSERT']
PARAMETERS = {
    'span': {'BUS_WIDTH': 32, 'DMA_MAX_BYTES': 1024, 'MAX_REQUEST_BYTES': 65535},
    'control': {'SIZE': 4, 'SLOT_W': 2, 'CACHE_SETS': 2, 'CACHE_WAYS': 2,
                'LINE_BYTES': 16, 'BUS_WIDTH': 32, 'LANES': 2, 'NARROW_LANES': 4,
                'DMA_MAX_BYTES': 1024, 'CW': 2, 'RW': 3,
                'REGISTER_CACHE_REQUEST': 1, 'REGISTER_DESCRIPTOR': 0,
                'REGISTER_ROW_ADDRESS': 0, 'CACHE_RESPONSE_DEPTH': 1},
}
CONFIGURATION_FILES = {
    'span': {'rtl/npu/conv/axi_read/conv_axi_span_reader.sv'},
    'control': {'rtl/npu/conv/im2col/conv_im2col_frontend.sv', 'rtl/npu/conv/im2col/conv_im2col_pkg.sv'},
}


def run(test, simulator):
    top = {'span': 'tb_conv_axi_span_reader', 'control': 'tb_conv_control'}[test]
    log = OUTPUT / f'rtl_{test}.log'
    status_path = OUTPUT / f'rtl_{test}_status.json'
    status = {'scope': f'standalone {test} RTL', 'status': 'NOT_RUN', 'log': str(log)}
    if not simulator:
        status['reason'] = 'Verilator unavailable'
        status_path.write_text(json.dumps(status, indent=2))
        return status
    build = OUTPUT / 'objects' / test
    build.mkdir(exist_ok=True, parents=True)
    files = [str(RTL / 'axi_read/conv_axi_span_reader.sv')] if test == 'span' else COMMON
    testbench = ROOT / 'tests' / f'{top}.sv'
    manifest = ROOT / 'tests' / f'reviewed_directed_{test}.json'
    command = [simulator, '--binary', *SEMANTIC_OPTIONS, f'-I{REPO_ROOT / "include"}',
               '--top-module', top, '--Mdir', str(build), '-j', '1']
    command += files + [str(testbench)]
    status.update(command=command, simulator=simulator)
    try:
        dependency_api = runpy.run_path(str(REPO_ROOT / 'scripts/rtl/source_files.py'))
        dependencies = dependency_api['input_files']([*map(Path, files), testbench], REPO_ROOT,
                                                     include_dirs=[REPO_ROOT / 'include'])
        source_hashes = {str(path.resolve().relative_to(REPO_ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
                         for path in dependencies}
        simulator_sha256 = hashlib.sha256(Path(simulator).read_bytes()).hexdigest()
        reviewed_scopes = [json.loads(manifest.read_text())]
        additional = manifest.with_name(manifest.stem + '_additional.json')
        if additional.is_file():
            reviewed_scopes.extend(json.loads(additional.read_text())['profiles'])
        def scope_matches(scope):
            configuration = scope.get('configuration_sha256', {})
            return (scope.get('top') == top and scope.get('parameters') == PARAMETERS[test] and
                    scope.get('verilator_options') == SEMANTIC_OPTIONS and
                    scope.get('testbench_sha256') == hashlib.sha256(testbench.read_bytes()).hexdigest() and
                    set(configuration) == CONFIGURATION_FILES[test] and all(
                        hashlib.sha256((REPO_ROOT / name).read_bytes()).hexdigest() == value
                        for name, value in configuration.items()) and
                    ('simulator_sha256' not in scope or scope['simulator_sha256'] == simulator_sha256) and
                    ('source_sha256' not in scope or scope['source_sha256'] == source_hashes) and
                    ('runner_sha256' not in scope or scope['runner_sha256'] == hashlib.sha256(Path(__file__).read_bytes()).hexdigest()) and
                    ('diagnostics_sha256' not in scope or scope['diagnostics_sha256'] == hashlib.sha256((ROOT/'tools/diagnostics.py').read_bytes()).hexdigest()))
        matched = [scope for scope in reviewed_scopes if scope_matches(scope)]
        migrated = False
        migration = manifest.with_name(f'reviewed_directed_{test}_migration.json')
        if not matched and migration.is_file():
            record = json.loads(migration.read_text())
            current_scope = {'top': top, 'parameters': PARAMETERS[test], 'verilator_options': SEMANTIC_OPTIONS,
                'testbench_sha256': hashlib.sha256(testbench.read_bytes()).hexdigest(),
                'configuration_sha256': {name: hashlib.sha256((REPO_ROOT/name).read_bytes()).hexdigest()
                                         for name in CONFIGURATION_FILES[test]},
                'simulator_sha256': simulator_sha256, 'source_sha256': source_hashes,
                'runner_sha256': hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                'diagnostics_sha256': hashlib.sha256((ROOT/'tools/diagnostics.py').read_bytes()).hexdigest()}
            if scope_sha256(current_scope) == record['scope_sha256']:
                matched = [scope for scope in reviewed_scopes if scope_sha256(scope) == record['source_profile_sha256']]
                migrated = True
        if len(matched) != 1:
            raise RuntimeError('测试台、编译选项或参数配置与审核范围不一致')
        reviewed_scope = matched[0]
        tracked = dependencies
        tracked += [manifest, Path(__file__).resolve(), ROOT/'tools/diagnostics.py',
                     REPO_ROOT/'scripts/rtl/source_files.py']
        if additional.is_file(): tracked.append(additional)
        if migration.is_file(): tracked.append(migration)
        before = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
        with log.open('w') as stream:
            env = tool_environment(OUTPUT)
            subprocess.run(command, cwd=build, env=env, stdout=stream, stderr=subprocess.STDOUT, check=True)
            subprocess.run([str(build / f'V{top}')], cwd=build, env=env, stdout=stream,
                           stderr=subprocess.STDOUT, check=True, timeout=120)
        output = log.read_text()
        warnings = [line for line in output.splitlines() if line.startswith('%Warning')]
        status['warnings'] = warnings
        reviewed, unexpected = _review_entries(warnings, REPO_ROOT, reviewed_scope, migrated_monitors=migrated)
        status.update(reviewed_diagnostics=reviewed, unreviewed_diagnostics=unexpected)
        if unexpected:
            raise RuntimeError(f'unreviewed lint diagnostics: {unexpected}')
        if before != {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}:
            raise RuntimeError('测试期间源码或诊断清单发生变化')
        marker = f'RTL_{test.upper()}_PASS'
        if marker not in output:
            raise RuntimeError(f'{marker} absent')
        status.update(status='PASS', summary=next(line for line in output.splitlines() if marker in line))
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError) as exc:
        status.update(status='FAIL', reason=str(exc))
    status_path.write_text(json.dumps(status, indent=2))
    return status


def main():
    global OUTPUT
    parser = argparse.ArgumentParser()
    parser.add_argument('--test', choices=['span', 'control', 'all'], default='all')
    parser.add_argument('--out', type=Path, default=OUTPUT)
    parser.add_argument('--verilator', default='verilator')
    args = parser.parse_args()
    try:
        OUTPUT = resolve_build_directory(args.out)
    except ValueError as error:
        parser.error(str(error))
    if OUTPUT.exists():
        if not OUTPUT.is_dir():
            parser.error('输出位置必须为目录')
        OUTPUT = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=OUTPUT))
    else:
        OUTPUT.mkdir(parents=True)
    print('OUTPUT_DIRECTORY', OUTPUT, flush=True)
    simulator = shutil.which(args.verilator)
    simulator = str(Path(simulator).resolve()) if simulator else None
    results = [run(test, simulator) for test in (['span', 'control'] if args.test == 'all' else [args.test])]
    print(json.dumps(results, indent=2))
    return 0 if all(result['status'] == 'PASS' for result in results) else 1


if __name__ == '__main__':
    raise SystemExit(main())
