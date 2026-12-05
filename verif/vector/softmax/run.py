#!/usr/bin/env python3
"""Compare VCE Softmax RTL with TFLM RNE arithmetic and saved model outputs."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[3]
HERE=ROOT/'verif/vector/cases/vector_softmax'
sys.dont_write_bytecode=True
sys.path.insert(0, str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output
sys.path.insert(0, str(ROOT/'scripts/rtl'))
from source_files import input_files, with_dependencies
sys.path.insert(0, str(ROOT))
from verif.support.rtl_reference import current_rtl_path

TF=ROOT/'drivers/tflm/tflm/tflite-micro'

def command(argv,log):
    result=subprocess.run([str(x) for x in argv],cwd=log.parent,env=os.environ.copy(),capture_output=True,text=True,timeout=7200)
    log.write_text(result.stdout+result.stderr)
    if result.returncode:
        raise RuntimeError(str(log)+'\n'+(result.stdout+result.stderr)[-8000:])
    return result.stdout

def signed_values(base,record):
    data=(base/record['path']).read_bytes()
    if len(data)!=record['bytes'] or hashlib.sha256(data).hexdigest()!=record['sha256']:
        raise ValueError('Saved tensor identity differs: '+record['path'])
    return [x if x<128 else x-256 for x in data]

def prepare_replay(prepared,destination):
    records=[]
    if prepared:
        for manifest in sorted(prepared.glob('*/manifest.json')):
            data=json.loads(manifest.read_text());base=manifest.parent
            if data['rounding_mode']!='nearest_even':raise ValueError('Replay requires nearest-even references')
            graph={x['index']:x for x in data['graph']['nodes']}
            for sample in data['samples']:
                tensors={x['tensor_index']:x for x in sample['nodes']}
                tensors[sample['input']['tensor_index']]=sample['input']
                for record in sample['nodes']:
                    if record['op']!='SOFTMAX': continue
                    node=graph[record['index']];params=record['integer_parameters']
                    a=signed_values(base,tensors[node['inputs'][0]])
                    b=signed_values(base,record)
                    label=f"{data['name']}_{sample['sample_index']}_{record['index']}"
                    records.append([label,params['multiplier'],params['shift'],params['diff_min'],len(a),*a,*b])
    destination.write_text(''.join(' '.join(map(str,r))+'\n' for r in records))
    return len(records)

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--source-root',type=Path,default=ROOT)
    parser.add_argument('--prepared',type=Path)
    parser.add_argument('--depths',type=int,nargs='+',default=[16,32])
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--xilinx',action='store_true')
    parser.add_argument('--input-registered',action='store_true')
    parser.add_argument('--jobs',type=int,default=1)
    args=parser.parse_args()
    if args.jobs<1 or len(set(args.depths))!=len(args.depths) or any(d<1 or d>256 for d in args.depths):
        parser.error('--jobs must be positive and --depths must be unique values from 1 to 256')
    if args.prepared and not args.prepared.is_dir():parser.error('--prepared must be an existing directory')
    out,work,env=prepare_output(parser,args.out,'softmax',group='vector');os.environ.update(env)
    source_root=args.source_root.resolve()
    rtl_sources=[current_rtl_path(path, root=source_root) for path in (
        'rtl/npu/conv/vector/vector_softmax.sv',
        'rtl/npu/conv/vector/vector_softmax_accumulator.sv',
        'rtl/common/parallel_prefix_add.sv')]
    rtl_sources=with_dependencies(rtl_sources,source_root)
    reference_sources=[TF/'tensorflow/lite/kernels/internal/common.cc',
                       TF/'tensorflow/lite/kernels/internal/runtime_shape.cc',
                       TF/'tensorflow/lite/kernels/internal/quantization_util.cc']
    sources=input_files([*rtl_sources,HERE/'vector_softmax_test.sv'],source_root)
    sources += [*reference_sources,HERE/'main.cpp',Path(__file__).resolve(),ROOT/'verif/support/rtl_reference.py',
                ROOT/'scripts/rtl/source_files.py',ROOT/'verif/capacity/capacity_test_paths.py',
                ROOT/'veri/sim/build_paths.py']
    for directory in (TF/'tensorflow/lite/kernels/internal',TF/'tensorflow/lite/micro/kernels',
                      TF/'tensorflow/lite/micro/tools/make/downloads/gemmlowp'):
        if directory.is_dir():sources += list(directory.rglob('*.h'))
    if args.prepared:sources += [p for p in args.prepared.rglob('*') if p.is_file()]
    source_sha256={str(p.resolve()):hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(set(sources))}
    replay=out/'model_cases.txt';models=prepare_replay(args.prepared,replay);records=[]
    if args.prepared and models==0:raise RuntimeError('Prepared input contains no Softmax cases')
    includes=[TF,TF/'tensorflow/lite/micro/tools/make/downloads/gemmlowp']
    compile_options=['-DXILINX_FPGA'] if args.xilinx else []
    for depth in args.depths:
        folder=out/f'depth_{depth}';folder.mkdir(exist_ok=True)
        flags=['-std=c++17','-O2','-fsanitize=undefined','-fno-sanitize-recover=all',
               '-DTF_LITE_DISABLE_X86_NEON',f'-DTEST_MAX_DEPTH={depth}',*['-I'+str(p) for p in includes]]
        cmd=[args.verilator,'--cc','--exe','--build','-j',args.jobs,'-Wno-fatal',
             '--top-module','vector_softmax_test','--Mdir',folder/'obj',f'-GMAX_DEPTH={depth}',
             f'-GINPUT_REGISTERED={int(args.input_registered)}',
             '-CFLAGS',' '.join(flags),'-LDFLAGS','-fsanitize=undefined',
             *rtl_sources,HERE/'vector_softmax_test.sv',*compile_options,HERE/'main.cpp',
             *reference_sources]
        command(cmd,folder/'build.log')
        stdout=command([folder/'obj/Vvector_softmax_test',replay,folder/'model_replay.bin'],folder/'run.log')
        record=json.loads(stdout.strip().splitlines()[-1])
        if (record.get('passed') is not True or record.get('maximum_depth')!=depth or
                record.get('model_cases')!=models or
                any(not isinstance(record.get(key),int) or isinstance(record[key],bool) or record[key]<=0
                    for key in ('cases','elements','cycles','lut_requests'))):
            raise RuntimeError(f'Incomplete Softmax result for depth {depth}')
        binary_replay=(folder/'model_replay.bin').read_bytes()
        if (len(binary_replay)<12 or binary_replay[:8]!=b'VCESMX1\0' or
                struct.unpack_from('<I',binary_replay,8)[0]!=models):
            raise RuntimeError(f'Incomplete Softmax replay for depth {depth}')
        record['build_log_sha256']=hashlib.sha256((folder/'build.log').read_bytes()).hexdigest()
        record['run_log_sha256']=hashlib.sha256((folder/'run.log').read_bytes()).hexdigest()
        record['model_replay_sha256']=hashlib.sha256(binary_replay).hexdigest()
        records.append(record)
        print(stdout,end='',flush=True)
    result={'passed':len(records)==len(args.depths),'rounding_mode':'nearest_even','ubsan':True,'seed':20261115,
            'model_cases_per_configuration':models,'configurations':records,
            'input_registered':args.input_registered,
            'implementation':'Ordinary synthesizable RTL',
            'source_sha256':source_sha256}
    if any(hashlib.sha256(Path(name).read_bytes()).hexdigest()!=sha for name,sha in source_sha256.items()):
        raise RuntimeError('检查期间输入源码发生变化')
    (out/'summary.json').write_text(json.dumps(result,indent=2)+'\n')

if __name__=='__main__':main()
