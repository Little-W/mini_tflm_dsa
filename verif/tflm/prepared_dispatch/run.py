#!/usr/bin/env python3
"""Validate prepared DMA submissions through both production driver frontends."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
SUPPORT = ROOT/'verif/tflm/cases/prepared_dispatch'
NN = ROOT / 'drivers/tflm/NMSIS/NN'
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT/'verif/tflm'))
from verif.support.driver_test_paths import prepare_output
from compiler_inputs import compiler_inputs, merge_compiler_inputs, verify_compiler_inputs
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out', type=Path, required=True)
parser.add_argument('--legacy-is', type=int, choices=(0,1), default=1)
args = parser.parse_args()
if args.out.resolve() == (ROOT/'build').resolve():
    parser.error('--out must be a subdirectory of build')
OUT, ENV = prepare_output(ROOT, args.out, 'prepared')
print(f'output: {OUT}', flush=True)
reports = {}
inputs = {}
for name, driver in [('standalone', ROOT / 'drivers/dsa_accel.c'),
                     ('nmsis', NN / 'Source/ExtraAccFunctions/dsa_accel.c')]:
    command = ['gcc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
               '-fsanitize=undefined', '-fno-sanitize-recover=all',
               '-ffunction-sections', '-fdata-sections', '-DDSA_MMIO_CUSTOM',
               '-DDSA_MATMUL_TIMEOUT=8', f'-DDSA_ENABLE_IS_MODE={args.legacy_is}']
    if name == 'nmsis':
        command += ['-DTEST_NMSIS', '-include', str(ROOT/'verif/conv/cases/conv_driver/host_compat.h'),
                    '-I', str(NN/'Include')]
    command += ['-I', str(ROOT/'drivers'), str(driver),
                str(SUPPORT/'test_prepared.c'),
                '-Wl,--gc-sections', '-o', str(OUT/name)]
    merge_compiler_inputs(inputs, compiler_inputs(command, OUT, ENV, OUT/'dependencies.log'))
    build = subprocess.run(command, cwd=OUT, env=ENV, text=True, capture_output=True)
    (OUT/f'{name}_build.log').write_text('$ '+' '.join(command)+'\n'+build.stdout+build.stderr)
    if build.returncode:
        print(build.stdout+build.stderr)
        raise SystemExit(build.returncode)
    run = subprocess.run([str(OUT/name)], cwd=OUT, env=ENV, text=True, capture_output=True, timeout=60)
    (OUT/f'{name}_run.log').write_text(run.stdout+run.stderr)
    print(run.stdout+run.stderr, end='')
    if run.returncode:
        raise SystemExit(run.returncode)
    matches = re.findall(r'^PREPARED_DISPATCH_PASS checks=(\d+) descriptor_bytes=(\d+)$', run.stdout, re.MULTILINE)
    if len(matches) != 1 or not all(int(value) > 0 for value in matches[0]):
        raise SystemExit('Missing or invalid PREPARED_DISPATCH_PASS record')
    reports[name] = {'passed': True,
                     'result': run.stdout.strip(), 'build_command': command}
tf = ROOT/'drivers/tflm/tflm/tflite-micro'
downloads = tf/'tensorflow/lite/micro/tools/make/downloads'
command = ['g++', '-std=c++17', '-O2', '-Wall', '-Wextra', '-Wno-unused-parameter',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
           '-ffunction-sections', '-fdata-sections', '-Wl,--gc-sections',
           '-DDSA_NN_RUNTIME_CONTROL=1', '-DTF_LITE_STRIP_ERROR_STRINGS',
           '-DTF_LITE_DISABLE_X86_NEON',
           *['-I'+str(p) for p in (ROOT/'drivers', NN/'Include', tf,
                                   downloads/'gemmlowp', downloads/'flatbuffers/include')],
           str(SUPPORT/'test_bindings.cc'),
           str(tf/'tensorflow/lite/micro/kernels/kernel_util.cc'),
           '-o', str(OUT/'bindings')]
merge_compiler_inputs(inputs, compiler_inputs(command, OUT, ENV, OUT/'dependencies.log'))
build = subprocess.run(command, cwd=OUT, env=ENV, text=True, capture_output=True)
(OUT/'bindings_build.log').write_text('$ '+' '.join(command)+'\n'+build.stdout+build.stderr)
if build.returncode:
    print(build.stdout+build.stderr)
    raise SystemExit(build.returncode)
run = subprocess.run([str(OUT/'bindings')], cwd=OUT, text=True, capture_output=True,
                     timeout=60, env={**ENV,'ASAN_OPTIONS':'detect_leaks=0'})
(OUT/'bindings_run.log').write_text(run.stdout+run.stderr)
print(run.stdout+run.stderr, end='')
if run.returncode:
    raise SystemExit(run.returncode)
matches = re.findall(r'^PREPARED_BINDINGS_PASS allocations=(\d+) initializations=(\d+) submissions=(\d+) fallbacks=(\d+)$', run.stdout, re.MULTILINE)
if len(matches) != 1 or int(matches[0][0]) == 0:
    raise SystemExit('Missing or invalid PREPARED_BINDINGS_PASS record')
reports['bindings'] = {'passed': True,
                       'result': run.stdout.strip(), 'build_command': command}
verify_compiler_inputs(inputs)
reports['source_sha256'] = inputs
(OUT/'summary.json').write_text(json.dumps(reports, indent=2)+'\n')
