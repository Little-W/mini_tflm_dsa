#!/usr/bin/env python3
"""将提取的派生字段与仓库中的实际C++工具代码进行比较。"""
from pathlib import Path
import hashlib
import json
import subprocess
import shutil
import tempfile
import argparse
import sys

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
from extract_shapes import extract_catalogue
TFLM=ROOT/'drivers/tflm/tflm/tflite-micro'

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--models',type=Path,help='Explicit newly generated catalogue; omitted means extract TFLite now')
    output=ap.add_mutually_exclusive_group()
    output.add_argument('--out',type=Path,help='结果JSON文件，保留指定文件路径的用法')
    output.add_argument('--out-dir','--output-dir',dest='out_dir',type=Path,
                        help='输出根目录，每次创建独立run-*目录')
    args=ap.parse_args()
    try:
        if args.out_dir is not None:
            output_root=resolve_build_directory(args.out_dir)
            output_root.mkdir(parents=True,exist_ok=True)
            work=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=output_root))
            args.out=resolve_build_directory(work/'metadata_validation.json')
        else:
            args.out=resolve_build_directory(args.out or ROOT/'build/verification/conv/models/metadata_validation.json')
            if args.out.exists():
                ap.error(f'Output file already exists: {args.out}')
            args.out.parent.mkdir(parents=True,exist_ok=True)
            work=resolve_build_directory(tempfile.mkdtemp(prefix='metadata_validation-',dir=args.out.parent))
    except ValueError as error: ap.error(str(error))
    compiler=shutil.which('g++')
    if compiler is None: ap.error('C++ compiler not found: g++')
    compiler=str(Path(compiler).resolve())
    env=tool_environment(work)
    print(f'输出目录：{work}',flush=True)
    inventory_path=args.models.resolve() if args.models else resolve_build_directory(work/'models.json')
    if not args.models:
        with inventory_path.open('x') as stream:
            stream.write(json.dumps(extract_catalogue(),indent=2)+'\n')
    data=json.loads(inventory_path.read_text())
    activation_codes={'NONE':0,'RELU':1,'RELU_N1_TO_1':2,'RELU6':3}
    lines=[]
    for layer in data['layers']:
        if not layer['regular_int8']:continue
        q=layer['quantization']
        for i,(mult,shift) in enumerate(zip(q['multipliers'],q['shifts'])):
            ws=q['filter']['scale'][i if len(q['filter']['scale'])>1 else 0]
            lines.append(f"Q {q['input']['scale'][0]:.17g} {ws:.17g} {q['output']['scale'][0]:.17g} {mult} {shift}")
        lines.append(f"A {activation_codes[layer['fused_activation']]} {q['output']['scale'][0]:.17g} "
                     f"{layer['output_offset']} {layer['activation_min']} {layer['activation_max']}")
        pad=layer['padding']
        fields=[1 if pad['mode']=='SAME' else 2,*layer['input_shape'][1:3],*layer['filter_shape'][1:3],
                *layer['stride_hw'],*layer['dilation_hw'],*layer['output_shape'][1:3],
                pad['top'],pad['left'],pad['bottom'],pad['right']]
        lines.append('P '+' '.join(map(str,fields)))
    sources=[HERE/'verify_metadata.cc',TFLM/'tensorflow/lite/kernels/internal/quantization_util.cc',
             TFLM/'tensorflow/lite/kernels/kernel_util.cc']
    with tempfile.TemporaryDirectory(prefix='conv_model_metadata_',dir=env['TMPDIR']) as temp:
        binary=Path(temp)/'verify_metadata'
        command=[compiler,'-std=c++17','-O2','-DTF_LITE_STATIC_MEMORY','-DTFLITE_SINGLE_ROUNDING=0',
                 '-ffunction-sections','-fdata-sections','-Wl,--gc-sections','-I',str(TFLM),
                 *map(str,sources),'-o',str(binary)]
        build=subprocess.run(command,cwd=temp,env=env,capture_output=True,text=True)
        build_log=resolve_build_directory(work/'metadata_validation_build.log')
        with build_log.open('x') as stream:
            stream.write('$ '+' '.join(command)+'\n'+build.stdout+build.stderr)
        if build.returncode:raise SystemExit(build.stderr)
        result=subprocess.run([str(binary)],cwd=temp,env=env,input='\n'.join(lines)+'\n',capture_output=True,text=True,check=True)
        print(result.stdout,end='')
        assert 'MODEL_METADATA_ORACLE_PASS' in result.stdout
    status={'verification_level':'Derived quantization, activation range and padding against actual repository TFLite C++ utilities; no inference',
             'passed':True,'result':result.stdout.strip(),
             'output_directory':str(work),'models_json':str(inventory_path),'build_log':str(build_log),
             'models_json_sha256':hashlib.sha256(inventory_path.read_bytes()).hexdigest(),
             'compiler':subprocess.check_output([compiler,'--version'],cwd=work,env=env,text=True).splitlines()[0],
            'source_sha256':{str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sources+[Path(__file__).resolve()]}}
    with args.out.open('x') as stream:
        stream.write(json.dumps(status,indent=2)+'\n')

if __name__=='__main__':
    main()
