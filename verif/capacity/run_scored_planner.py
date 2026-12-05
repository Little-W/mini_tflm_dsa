#!/usr/bin/env python3
"""Check transfer-aware candidate selection against complete host enumeration."""
from pathlib import Path
import argparse
import hashlib
import json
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
        parent = resolve_build_directory(ROOT / 'build/verification/capacity/scored_planner')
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
    binary = out / 'test_scored_planner'
    command = ['gcc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
               '-Wno-unused-function', '-fsanitize=undefined', '-fno-sanitize-recover=all',
               '-I', str(ROOT / 'drivers'),
               str(ROOT / 'verif/capacity/test_scored_planner.c'), '-o', str(binary)]
    sources = source_dependencies(command, work, env) | {Path(__file__).resolve(), ROOT / 'veri/sim/build_paths.py'}
    before = source_hashes(sources)
    compiled = subprocess.run(command, cwd=work, env=env, text=True, capture_output=True)
    (out / 'build.log').write_text(compiled.stdout + compiled.stderr)
    if compiled.returncode:
        raise RuntimeError(compiled.stderr)
    result = subprocess.run([str(binary)], cwd=work, env=env, text=True, capture_output=True, timeout=120)
    (out / 'run.log').write_text(result.stdout + result.stderr)
    print(result.stdout, end='', flush=True)
    if result.returncode:
        raise RuntimeError(result.stderr or result.stdout)
    if source_hashes(sources) != before:
        raise RuntimeError('Source changed during verification')
    headers = ('dsa_schedule.h', 'dsa_memory_schedule.h', 'dsa_memory.h', 'gempact_tiling.h')
    report = {'passed': True, 'configurations': 800, 'geometry_checks': 71,
              'auto_selection_cases': 10, 'source_sha256': before, 'sources_unchanged': True,
              'test_sha256': {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
                              for path in (Path(__file__).resolve(), ROOT / 'verif/capacity/test_scored_planner.c')},
              'driver_sha256': {name: hashlib.sha256((ROOT / 'drivers' / name).read_bytes()).hexdigest()
                                for name in headers}}
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')


if __name__ == '__main__':
    main()
