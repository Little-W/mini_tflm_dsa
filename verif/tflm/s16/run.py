#!/usr/bin/env python3
"""Run the INT16 MMIO and NMSIS software dispatch tests on the host."""
import argparse
import hashlib
import json
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
sys.path.insert(0, str(ROOT / 'verif/tflm'))
from build_paths import resolve_build_directory, tool_environment
from compiler_inputs import compiler_inputs, merge_compiler_inputs, verify_compiler_inputs

TFLM = ROOT / 'drivers/tflm/tflm/tflite-micro'
TESTS = Path(__file__).resolve().parent
DOWNLOADS = TFLM / 'tensorflow/lite/micro/tools/make/downloads'
NN = ROOT / 'drivers/tflm/NMSIS/NN'
COMPAT = ROOT / 'verif/reference_inputs/s16_driver/host_nmsis_compat.h'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT / 'build/verification/tflm/s16')
    args = parser.parse_args()
    try:
        output = resolve_build_directory(args.out)
        if output == (ROOT / 'build').resolve():
            raise ValueError('Output must be a subdirectory of build')
    except ValueError as error:
        parser.error(str(error))
    compilers = {}
    for name in ('gcc', 'g++'):
        path = shutil.which(name)
        if path is None:
            parser.error(f'Compiler not found: {name}')
        compilers[name] = str(Path(path).resolve())
    output.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix='run-', dir=output)).resolve()
    env = tool_environment(out)
    print(f'output: {out}', flush=True)
    versions = {}
    for name, path in compilers.items():
        version = subprocess.run([path, '--version'], cwd=out, env=env,
                                 text=True, capture_output=True, check=True)
        versions[name] = {'path': path, 'version': version.stdout.strip()}
    versions['python'] = sys.version
    builds = [
        ('mmio_driver', 'gcc', ROOT / 'drivers/dsa_accel.c',
         ['-std=c11', '-Wall', '-Wextra', '-Werror', '-DDSA_MMIO_CUSTOM',
          '-DDSA_VECTOR_TIMEOUT=5', '-I', str(ROOT / 'drivers')]),
        ('mmio_test', 'gcc', TESTS / 's16_vector_mmio.c',
         ['-std=c11', '-Wall', '-Wextra', '-Werror', '-DDSA_MMIO_CUSTOM',
          '-DDSA_VECTOR_TIMEOUT=5', '-I', str(ROOT / 'drivers')]),
    ]
    pool_flags = ['-O2', '-std=c11', '-D__GNUC_PYTHON__', '-D__RISCV_FEATURE_UNALIGNED',
                  '-include', str(COMPAT), '-I', str(NN / 'Include')]
    for name in ('riscv_avgpool_s16', 'riscv_max_pool_s16'):
        builds.append((name, 'gcc', NN / 'Source/PoolingFunctions' / (name + '.c'), pool_flags))
    builds.append(('dispatch_test', 'g++', TESTS / 's16_dispatch_test.cc',
        ['-std=c++17', '-DNMSIS_NN', '-DDSA_NN_VECTOR_ENABLE=1', '-I', str(TFLM),
         '-I', str(DOWNLOADS / 'gemmlowp'), '-I', str(DOWNLOADS / 'flatbuffers/include'),
         '-I', str(NN / 'Include'), '-I', str(ROOT / 'drivers/tflm/NMSIS/Core/Include'),
         '-I', str(ROOT / 'drivers')]))
    inputs = {}
    commands = []
    build_log = out / 'build.log'

    def execute(command):
        commands.append(command)
        result = subprocess.run(command, cwd=out, env=env, text=True, capture_output=True)
        with build_log.open('a') as stream:
            stream.write('$ ' + shlex.join(command) + '\n' + result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(f'Command failed ({result.returncode}): {shlex.join(command)}\n{result.stderr}')

    for name, compiler, source, flags in builds:
        obj, dep = out / (name + '.o'), out / (name + '.d')
        command = [compilers[compiler], *flags, '-c', str(source), '-o', str(obj)]
        merge_compiler_inputs(inputs, compiler_inputs(command, out, env, out / 'dependencies.log'))
        execute([*command, '-MD', '-MF', str(dep), '-MT', '__dependency_target__'])
        text = dep.read_text().replace('\\\n', ' ')
        prefix = '__dependency_target__:'
        if not text.startswith(prefix):
            raise ValueError(f'Unexpected dependency file: {dep}')
        actual = {str((out / name.replace('$$', '$')).resolve(strict=True))
                  for name in shlex.split(text[len(prefix):], comments=False)}
        if not actual.issubset(inputs):
            raise ValueError(f'Unrecorded compiler inputs: {sorted(actual - inputs.keys())}')
    tests = {
        's16_vector_mmio': ('gcc', ['mmio_driver', 'mmio_test'], 'S16_VECTOR_MMIO_PASS'),
        's16_dispatch_test': ('g++', ['dispatch_test', 'riscv_avgpool_s16', 'riscv_max_pool_s16'],
                              'S16_DISPATCH_PASS'),
    }
    results = {}
    for name, (compiler, objects, marker) in tests.items():
        binary = out / name
        execute([compilers[compiler], *[str(out / (obj + '.o')) for obj in objects], '-o', str(binary)])
        run = subprocess.run([str(binary)], cwd=out, env=env, text=True, capture_output=True, timeout=60)
        (out / (name + '.log')).write_text(run.stdout + run.stderr)
        passed = run.returncode == 0
        results[name] = {'passed': passed, 'returncode': run.returncode,
                         'marker': marker if passed else None,
                         'executable_sha256': hashlib.sha256(binary.read_bytes()).hexdigest()}
        if passed:
            print(marker, flush=True)
        else:
            print(run.stdout + run.stderr, file=sys.stderr)
    verify_compiler_inputs(inputs)
    report = {'passed': all(result['passed'] for result in results.values()),
              'results': results, 'tools': versions, 'commands': commands,
              'compiler_input_sha256': dict(sorted(inputs.items()))}
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
