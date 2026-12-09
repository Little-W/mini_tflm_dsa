#!/usr/bin/env python3
"""Run the SystemVerilog compute-core test against production RTL."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
sys.path.insert(0, str(ROOT / 'scripts/rtl'))
from build_paths import resolve_build_directory, tool_environment
from source_files import input_files, with_dependencies


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def tool_hashes(verilator, env):
    """记录实际编译所用的前端、C++后端和构建工具。"""
    frontend = Path(verilator).resolve()
    binary_name = env.get('VERILATOR_BIN') or 'verilator_bin'
    binary = frontend.parent / binary_name
    if not binary.is_file():
        binary = Path(shutil.which(binary_name, path=env.get('PATH')) or '')
    compiler_name = env.get('CXX') or 'g++'
    compiler = shutil.which(compiler_name, path=env.get('PATH'))
    if not compiler or not binary.is_file():
        raise RuntimeError('Cannot identify Verilator frontend or C++ compiler')
    compiler = str(Path(compiler).resolve())
    tools = {'verilator': frontend, 'verilator_bin': binary, 'cxx': Path(compiler)}
    for name in ('make', 'ccache'):
        path = shutil.which(name, path=env.get('PATH'))
        if path: tools[name] = Path(path)
    for name in ('cc1plus', 'as', 'ld'):
        value = subprocess.check_output([compiler, '-print-prog-name='+name], env=env, text=True).strip()
        path = Path(value) if Path(value).is_absolute() else Path(shutil.which(value, path=env.get('PATH')) or '')
        if not path.is_file(): raise RuntimeError(f'Cannot identify compiler tool: {name}')
        tools[name] = path
    return {name: digest(path.resolve()) for name, path in tools.items()}


def review_diagnostics(text, scope, profile_path):
    """仅接受完整配置和源码匹配的逐项编译诊断。"""
    warnings = [line.strip() for line in text.splitlines() if
                line.lstrip().startswith(('%Warning', 'Warning-[')) or
                line.lstrip().lower().startswith('warning:') or
                re.search(r'^.+?:\s*warning:', line, re.I)]
    profiles = json.loads(profile_path.read_text())['profiles']
    encoded = json.dumps(scope, sort_keys=True, separators=(',', ':'), ensure_ascii=True).encode()
    selected = [profile for profile in profiles if profile['scope_sha256'] == hashlib.sha256(encoded).hexdigest()]
    if len(selected) > 1: raise RuntimeError('Duplicate diagnostic profile')
    if selected and selected[0].get('configuration') != {key:scope[key] for key in
            ('top','size','k','seed','ia_start_delay','compressed_store','jobs')}:
        raise RuntimeError('Diagnostic profile configuration differs from scope')
    reviewed = []
    seen = set()
    for warning in warnings:
        match = re.fullmatch(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)', warning)
        if not match or not selected:
            raise RuntimeError(f'Unreviewed compile diagnostic: {warning}')
        code, source, line, column, message = match.groups()
        path = Path(source).resolve()
        if not path.is_relative_to(ROOT): raise RuntimeError(f'Unreviewed compile diagnostic: {warning}')
        key = dict(code=code, file=str(path.relative_to(ROOT)), line=int(line), column=int(column), message=message)
        fingerprint = (code, str(path), int(line), int(column), message)
        if fingerprint in seen: raise RuntimeError(f'Duplicate compile diagnostic: {warning}')
        seen.add(fingerprint)
        entries = [entry for entry in selected[0]['warnings'] if all(entry.get(k)==v for k,v in key.items())]
        if len(entries)!=1 or not entries[0].get('reason'):
            raise RuntimeError(f'Unreviewed compile diagnostic: {warning}')
        reviewed.append(key | {'reason':entries[0]['reason']})
    return reviewed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--out', type=Path)
    parser.add_argument('--sizes', type=int, nargs='+', default=[4, 8, 16])
    parser.add_argument('--k', type=int)
    parser.add_argument('--seed', type=int, default=42)
    parser.add_argument('--ia-start-delay', type=int, choices=(0, 1), default=1)
    parser.add_argument('--jobs', type=int, default=1)
    args = parser.parse_args()
    if args.jobs < 1 or any(size not in (4, 8, 16) for size in args.sizes):
        parser.error('--jobs must be positive and --sizes must use 4, 8, or 16')
    if args.k is not None and args.k < 1:
        parser.error('--k must be positive')
    if len(set(args.sizes)) != len(args.sizes):
        parser.error('--sizes must not contain duplicates')
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator executable not found: {args.verilator}')
    args.verilator = str(Path(executable).resolve())
    if args.out is None:
        parent = resolve_build_directory(ROOT / 'build/verification/compute_core')
        parent.mkdir(parents=True, exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix='run-', dir=parent))
    else:
        out = resolve_build_directory(args.out)
        if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
            parser.error('--out must be an empty subdirectory of build')
        out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    sources = [HERE / 'tb_compute_core_if.sv', HERE / 'compute_core_test.sv',
               HERE / 'tb_compute_core.sv', ROOT / 'rtl/npu/compute/compute_core.sv',
               ROOT / 'rtl/npu/compute/bias_mux.sv', ROOT / 'rtl/npu/buffers/ps_buffer.sv',
               ROOT / 'rtl/common/memory/pseudo_dual_port_ram.v',
               ROOT / 'rtl/common/memory/regfile.v',
               ROOT / 'rtl/common/arithmetic/parallel_prefix_add.sv',
               ROOT / 'rtl/npu/compute/ws_systolic_array.sv',
               ROOT / 'rtl/npu/compute/ws_systolic_cell.sv',
               ROOT / 'rtl/npu/ps_compact/ps_adaptive_encoder.sv', ROOT / 'rtl/npu/ps_compact/ps_adaptive_decoder.sv',
               ROOT / 'rtl/npu/ps_compact/ps_frame_store.sv']
    sources = with_dependencies(sources, ROOT)
    recorded = input_files([Path(__file__).resolve(), HERE / 'gen_mats.py', ROOT / 'Makefile',
                            ROOT / 'veri/sim/build_paths.py', ROOT / 'scripts/rtl/source_files.py',
                            *sources], ROOT, [ROOT / 'rtl/npu/ps_compact'])
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in recorded}
    profile_path = HERE / 'reviewed_diagnostics.json'
    profile_hash = digest(profile_path)
    tools = tool_hashes(args.verilator, env)
    tool_environment_keys = ('PATH', 'CXX', 'CC', 'AR', 'RANLIB', 'CXXFLAGS', 'CPPFLAGS', 'LDFLAGS',
                             'MAKEFLAGS', 'MFLAGS', 'GNUMAKEFLAGS', 'OBJCACHE', 'OPT_FAST', 'OPT_SLOW',
                             'OPT_GLOBAL', 'VM_PARALLEL_BUILDS', 'CCACHE_DISABLE', 'CCACHE_PREFIX',
                             'CCACHE_DIR', 'CCACHE_BASEDIR', 'CCACHE_CONFIGPATH', 'PERL5OPT',
                             'VERILATOR_ROOT', 'VERILATOR_BIN', 'VERILATOR_TEST_FLAGS')
    compiler_env = {key: env.get(key) for key in tool_environment_keys}
    results, builds = [], []
    for size in args.sizes:
        k = args.k if args.k is not None else 3 * size + 3
        for compressed in ([False, True] if size == 16 else [False]):
            directory = out / f'size{size}_k{k}_{"codec" if compressed else "fifo"}'
            directory.mkdir(parents=True)
            data = directory / 'data'
            data.mkdir()
            generate = [sys.executable, str(HERE / 'gen_mats.py'), '--size', str(size),
                         '--k', str(k), '--seed', str(args.seed)]
            subprocess.run(generate, cwd=data, env=env, check=True, capture_output=True, text=True)
            data_hashes = {path.name: digest(path) for path in sorted(data.iterdir()) if path.is_file()}
            command = [args.verilator, '--binary', '--timing', '--assert', '-Wno-fatal',
                       '--top-module', 'tb_compute_core', '--Mdir', str(directory / 'obj'),
                       '--output-split', '10000', '-j', str(args.jobs),
                       '-CFLAGS', '-O0', '-I' + str(ROOT / 'rtl/npu/ps_compact')]
            if compressed:
                command.append('-GPS_COMPRESS_ENABLE=1')
            command += [str(data / 'test_params_pkg.sv'), *map(str, sources)]
            scope = dict(top='tb_compute_core', size=size, k=k, seed=args.seed,
                         ia_start_delay=args.ia_start_delay, compressed_store=compressed,
                         jobs=args.jobs, source_sha256=hashes, generated_data_sha256=data_hashes,
                         tool_sha256=tools, compiler_environment=compiler_env,
                         compile_flags=['--binary','--timing','--assert','-Wno-fatal',
                                        '--output-split','10000','-CFLAGS','-O0',
                                        '-GPS_COMPRESS_ENABLE=1' if compressed else ''])
            with (directory / 'compile.log').open('w') as log:
                build = subprocess.run(command, cwd=directory, env=env, stdout=log, stderr=subprocess.STDOUT)
            if build.returncode:
                raise RuntimeError(f'Compilation failed: {directory / "compile.log"}')
            reviewed = review_diagnostics((directory / 'compile.log').read_text(), scope, profile_path)
            binary = directory / 'obj/Vtb_compute_core'
            builds.append(dict(size=size, k=k, compressed_store=compressed, command=command,
                               diagnostic_scope=scope, reviewed_diagnostics=reviewed,
                               binary=str(binary), binary_sha256=digest(binary),
                               generated_package_sha256=digest(data / 'test_params_pkg.sv'),
                               generated_data_sha256=data_hashes))
            for raw in ((0, 1) if compressed else (1,)):
                run_command = [str(binary), '+DATA_DIR=' + str(data), f'+PS_FORCE_RAW={raw}',
                               f'+IA_START_DELAY={args.ia_start_delay}']
                run = subprocess.run(run_command, cwd=directory, env=env, capture_output=True, text=True, timeout=120)
                log = directory / f'run_raw{raw}.log'
                log.write_text(run.stdout + run.stderr)
                if run.returncode or 'PASS: compute_core matched' not in run.stdout:
                    raise RuntimeError(f'Compute-core test failed: {log}')
                match = re.search(r'COMPUTE_CORE_RESULT (\{[^\n]+\})', run.stdout)
                if not match:
                    raise RuntimeError(f'Missing comparison counts: {log}')
                result = json.loads(match.group(1))
                result.update(passed=True, command=run_command, log=str(log), log_sha256=digest(log))
                results.append(result)
                print(json.dumps({key: result[key] for key in ('passed', 'size', 'k', 'compressed_store',
                                                               'force_raw', 'partial_values', 'replay_values', 'output_values')}), flush=True)
            if data_hashes != {path.name: digest(path) for path in sorted(data.iterdir()) if path.is_file()}:
                raise RuntimeError(f'Generated test data changed during verification: {data}')
    for name, value in hashes.items():
        if digest(ROOT / name) != value:
            raise RuntimeError(f'Source changed during verification: {name}')
    if digest(profile_path)!=profile_hash or tool_hashes(args.verilator, env)!=tools:
        raise RuntimeError('Diagnostic profile or compiler tools changed during verification')
    report = dict(passed=True, sources_unchanged=True, source_sha256=hashes,
                  diagnostic_profile_sha256=profile_hash, compiler_tool_sha256=tools,
                  ia_start_delay=args.ia_start_delay,
                  builds=builds, results=results, cases=len(results),
                  partial_values=sum(row['partial_values'] for row in results),
                  replay_values=sum(row['replay_values'] for row in results),
                  output_values=sum(row['output_values'] for row in results))
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({key: report[key] for key in ('passed', 'cases', 'partial_values', 'replay_values', 'output_values')}))


if __name__ == '__main__':
    main()
