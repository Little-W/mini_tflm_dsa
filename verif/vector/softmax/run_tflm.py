#!/usr/bin/env python3
"""Test Softmax Prepare, dispatch, fallback, allocation and MMIO validation."""
import argparse
import json
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[3]
HERE=ROOT/'verif/vector/cases/vector_softmax'
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT))
sys.path.insert(0,str(ROOT/'verif/tflm'))
from verif.support.driver_test_paths import prepare_output
from compiler_inputs import compiler_inputs, merge_compiler_inputs, verify_compiler_inputs
TF=ROOT/'drivers/tflm/tflm/tflite-micro'
NN=ROOT/'drivers/tflm/NMSIS/NN'

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args()
    if args.out.resolve() == (ROOT/'build').resolve():parser.error('--out must be a subdirectory of build')
    out,env=prepare_output(ROOT,args.out,'softmax')
    records=[]
    inputs={}
    for enabled in (0,1):
        executable=out/f'tflm_softmax_{enabled}'
        includes=[ROOT/'drivers',NN/'Include',TF,
                  TF/'tensorflow/lite/micro/tools/make/downloads/gemmlowp',
                  TF/'tensorflow/lite/micro/tools/make/downloads/flatbuffers/include']
        sources=[HERE/'test_tflm.cc',
                 TF/'tensorflow/lite/micro/kernels/softmax.cc',
                 TF/'tensorflow/lite/micro/kernels/softmax_common.cc',
                 TF/'tensorflow/lite/micro/kernels/kernel_util.cc',
                 TF/'tensorflow/lite/micro/micro_context.cc',
                 TF/'tensorflow/lite/micro/micro_utils.cc',
                 TF/'tensorflow/lite/kernels/internal/common.cc',
                 TF/'tensorflow/lite/kernels/internal/runtime_shape.cc',
                 TF/'tensorflow/lite/kernels/internal/quantization_util.cc']
        command=['g++','-std=c++17','-O2','-fsanitize=address,undefined','-fno-sanitize-recover=all',
                 '-ffunction-sections','-fdata-sections','-Wl,--gc-sections',
                 '-DDSA_MMIO_CUSTOM=1','-DDSA_SOFTMAX_TIMEOUT=16','-DDSA_NN_RUNTIME_CONTROL=1',
                 f'-DDSA_NN_VECTOR_ENABLE={enabled}','-DTF_LITE_STRIP_ERROR_STRINGS',
                 '-DTF_LITE_DISABLE_X86_NEON',*['-I'+str(p) for p in includes],
                 *map(str,sources),'-o',str(executable)]
        merge_compiler_inputs(inputs,compiler_inputs(command,out,env,out/'dependencies.log'))
        build=subprocess.run(command,cwd=out,env=env,text=True,capture_output=True)
        (out/f'build_{enabled}.log').write_text(build.stdout+build.stderr)
        if build.returncode:raise RuntimeError(build.stderr)
        run=subprocess.run([str(executable)],cwd=out,text=True,capture_output=True,
                           env={**env,'ASAN_OPTIONS':'detect_leaks=0'})
        (out/f'run_{enabled}.log').write_text(run.stdout+run.stderr)
        if run.returncode:raise RuntimeError(run.stdout+run.stderr)
        if len(re.findall(r'^SOFTMAX_TFLM_DRIVER_PASS hardware_compiled='+str(enabled)+r'$',run.stdout,re.MULTILINE))!=1:
            raise RuntimeError('Missing or invalid Softmax pass record')
        print(run.stdout,end='',flush=True)
        records.append({'hardware_compiled':bool(enabled),'passed':True})
    summary={'passed':True,'ubsan':True,'asan':True,'configurations':records,
             'coverage':['prepare_allocation','batched_hardware_dispatch','runtime_mask',
                         'software_compile','capacity_fallback','capability_fallback','in_place_fallback',
                         'hardware_error','driver_capabilities','driver_spans','driver_aliases',
                         'driver_busy','driver_timeout','driver_registers','arena_configuration_pointer',
                         'prepare_allocation_failure','prepare_reuses_configuration_and_lut',
                         'invoke_without_shape_or_tensor_lookup','invoke_without_allocation',
                         'prepared_cross_row_overlap','prepared_second_row_failure',
                         'prepared_configuration_immutable','dynamic_tensor_addresses']}
    source_paths=[*sources,ROOT/'drivers/dsa_softmax.h',NN/'Include/riscv_nn_prepared.h',
                  TF/'tensorflow/lite/micro/kernels/nmsis_nn/prepared.h',Path(__file__).resolve()]
    summary['sources']={str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest()
                        for p in source_paths}
    verify_compiler_inputs(inputs)
    summary['compiler_input_sha256']=inputs
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')

if __name__=='__main__':main()
