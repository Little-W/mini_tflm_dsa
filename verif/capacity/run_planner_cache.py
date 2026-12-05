#!/usr/bin/env python3
"""Verify address equivalence and independent RAW keys in the schedule cache."""
from pathlib import Path
import argparse
import hashlib
import json
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/capacity'))
from capacity_test_paths import prepare_output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--cc', default='gcc')
    args = parser.parse_args()
    out, work, env = prepare_output(parser, args.out, 'planner_cache')
    sources = [Path(__file__).resolve(), ROOT / 'verif/capacity/capacity_test_paths.py',
               ROOT / 'verif/capacity/cases/capacity/test_planner_cache.c']
    sources += list((ROOT / 'drivers').glob('*.h'))
    sources += list((ROOT / 'drivers/tflm/NMSIS/NN/Include').glob('*.h'))
    hashes = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}
    profiles = []
    for profile in ('standalone', 'nmsis'):
        binary = out / profile
        command = [args.cc, '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
                   '-Wno-unused-function', '-fsanitize=undefined', '-fno-sanitize-recover=all',
                   '-DDSA_MMIO_CUSTOM', '-DDSA_PS_COMPRESS=1', '-DDSA_PS_POOL_BYTES=12288']
        if profile == 'nmsis':
            command += ['-DTEST_NMSIS', '-I', str(ROOT / 'drivers/tflm/NMSIS/NN/Include')]
        command += ['-I', str(ROOT / 'drivers'), str(ROOT / 'verif/capacity/cases/capacity/test_planner_cache.c'),
                    '-o', str(binary)]
        compiled = subprocess.run(command, cwd=work, env=env, text=True, capture_output=True)
        (out / f'{profile}_build.log').write_text(compiled.stdout + compiled.stderr)
        if compiled.returncode:
            raise RuntimeError(compiled.stderr)
        result = subprocess.run([str(binary)], cwd=work, env=env, text=True, capture_output=True, timeout=60)
        (out / f'{profile}_run.log').write_text(result.stdout + result.stderr)
        print(profile, result.stdout, end='', flush=True)
        if result.returncode:
            raise RuntimeError(result.stderr or result.stdout)
        markers = re.findall(r'^PLANNER_CACHE_PASS hits=\d+ misses=\d+ independent_plans=\d+$', result.stdout, re.M)
        if len(markers) != 1:
            raise RuntimeError('Missing or repeated planner cache success result')
        profiles.append({'profile': profile, 'passed': True, 'observations': result.stdout.strip()})
    if hashes != {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}:
        raise RuntimeError('Planner cache inputs changed during verification')
    (out / 'summary.json').write_text(json.dumps({'passed': True, 'profiles': profiles,
                                                  'source_sha256': hashes}, indent=2) + '\n')


if __name__ == '__main__':
    main()
