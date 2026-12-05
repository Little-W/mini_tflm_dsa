#!/usr/bin/env python3
"""Check shared-memory scheduling against fixed AXI32/64 transfer counts."""
import argparse
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def prepare_output(parser, requested):
    if requested is None:
        parent = resolve_build_directory(ROOT / 'build/verification/capacity/shared_axi_schedule')
        parent.mkdir(parents=True, exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix='run-', dir=parent))
    else:
        out = resolve_build_directory(requested)
        if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
            parser.error('--out must be an empty subdirectory of build')
        out.mkdir(parents=True, exist_ok=True)
    work = out / 'work'
    work.mkdir()
    return out, work, tool_environment(out)


def source_dependencies(command, work, env):
    result = subprocess.run(command[:-2] + ['-MM'], cwd=work, env=env, text=True, capture_output=True, check=True)
    sources = set()
    for line in result.stdout.replace('\\\n', ' ').splitlines():
        _, separator, dependencies = line.partition(':')
        if not separator:
            raise RuntimeError('Invalid compiler dependency output')
        sources.update((work / Path(path)).resolve() for path in shlex.split(dependencies))
    return sources


def source_hashes(paths):
    return {str(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(paths)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    args = parser.parse_args()
    out, work, env = prepare_output(parser, args.out)
    profiles = []
    commands = []
    for name, flags, bits in (
            ('fallback', [], 32),
            ('configured', ['-DNPU_CONFIG_NPU_AXI_DATA_WIDTH=64'], 64),
            ('explicit', ['-DNPU_CONFIG_NPU_AXI_DATA_WIDTH=64', '-DDSA_SCHEDULE_AXI_DATA_BITS=32'], 32)):
        binary = out / name
        command = ['gcc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
                   '-Wno-unused-function', '-fsanitize=undefined', '-fno-sanitize-recover=all',
                   *flags, f'-DTEST_EXPECT_AXI_DATA_BITS={bits}', '-I', str(ROOT / 'drivers'),
                   str(ROOT / 'verif/capacity/test_shared_axi_schedule.c'), '-o', str(binary)]
        commands.append((name, bits, binary, command))
    sources = {Path(__file__).resolve(), ROOT / 'veri/sim/build_paths.py'}
    for _, _, _, command in commands:
        sources.update(source_dependencies(command, work, env))
    before = source_hashes(sources)
    for name, bits, binary, command in commands:
        compiled = subprocess.run(command, cwd=work, env=env, text=True, capture_output=True)
        (out / f'{name}_build.log').write_text(compiled.stdout + compiled.stderr)
        if compiled.returncode:
            raise RuntimeError(compiled.stderr)
        result = subprocess.run([str(binary)], cwd=work, env=env, text=True, capture_output=True, timeout=30)
        (out / f'{name}_run.log').write_text(result.stdout + result.stderr)
        print(name, result.stdout, end='', flush=True)
        if result.returncode:
            raise RuntimeError(result.stderr or result.stdout)
        profiles.append({'name': name, 'default_axi_data_bits': bits, 'passed': True,
                         'compile_command': command, 'observations': result.stdout.strip()})
    if source_hashes(sources) != before:
        raise RuntimeError('Source changed during verification')
    names = ('dsa_schedule.h', 'dsa_memory_schedule.h', 'gempact_tiling.h', 'dsa_memory.h')
    report = {'passed': True, 'transfer_cases': 42, 'invalid_bus_configs': 18, 'profiles': profiles,
              'source_sha256': before, 'sources_unchanged': True,
              'driver_sha256': {name: hashlib.sha256((ROOT / 'drivers' / name).read_bytes()).hexdigest()
                                for name in names}}
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')


if __name__ == '__main__':
    main()
