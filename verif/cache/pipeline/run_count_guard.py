#!/usr/bin/env python3
"""验证单项缓存队列的溢出断言。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--verilator',required=True)
    args=parser.parse_args()
    simulator=shutil.which(args.verilator)
    if not simulator: parser.error('Verilator executable not found')
    simulator=Path(simulator).resolve()
    out,work,env=prepare_output(parser,args.out,'cache_count_guard',group='cache')
    sources=[ROOT/'rtl/npu/dma/cache/conv_read_cache.sv',ROOT/'rtl/npu/dma/cache/conv_sdp_ram.sv',
             ROOT/'rtl/npu/conv/axi_read/conv_axi_span_reader.sv',ROOT/'verif/conv/reuse/axi_counted_memory.sv',
             HERE/'tb_cache_pipeline.sv',HERE/'tb_cache_count_guard.sv']
    sources=runpy.run_path(str(ROOT/'verif/monitors/support/sources.py'))['with_observers'](sources)
    inputs=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['input_files'](sources,ROOT,
                                                                                  include_dirs=[ROOT/'include'])
    review_path=HERE/'reviewed_count_guard.json'
    inputs += [simulator,Path(__file__).resolve(),review_path,ROOT/'verif/monitors/support/sources.py',ROOT/'scripts/rtl/source_files.py']
    hashes={str(path.resolve()):sha(path) for path in inputs}
    command=[simulator,'--binary','--timing','--assert','--timescale','1ns/1ps','-Wno-fatal',
             '-DCONV_ASSERT','-DNPU_SIM_ASSERT','--top-module','tb_cache_count_guard',
             '--Mdir',out/'obj','-j','1',*sources]
    result=subprocess.run([str(item) for item in command],cwd=work,env=env,capture_output=True,text=True,timeout=600)
    (out/'build.log').write_text('COMMAND: '+repr([str(item) for item in command])+'\n'+result.stdout+result.stderr)
    diagnostics=[line for line in (result.stdout+result.stderr).splitlines()
                 if line.lstrip().startswith(('%Warning','%Error','Warning:')) or re.search(r'\bwarning:',line,re.I)]
    review=json.loads(review_path.read_text())
    if (sha(HERE/'tb_cache_count_guard.sv')!=review['fault_test_sha256'] or
        sha(HERE/'tb_cache_pipeline.sv')!=review['pipeline_test_sha256'] or
        sha(simulator)!=review['simulator_sha256']): raise RuntimeError('Diagnostic review scope changed')
    matched=[]
    for line in diagnostics:
        item=re.fullmatch(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)',line)
        if item:
            code,filename,row,column,message=item.groups()
            for expected in review['warnings']:
                if (Path(filename).resolve()==ROOT/expected['file'] and sha(filename)==expected['sha256'] and
                    int(row)==expected['line'] and int(column)==expected['column'] and
                    code==expected['code'] and message==expected['message'] and expected['reason']):
                    matched.append(line);break
    if result.returncode or len(matched)!=len(diagnostics) or len(matched)!=len(review['warnings']):
        raise RuntimeError(f'Build failed or diagnostics require review: {out / "build.log"}')
    binary=out/'obj/Vtb_cache_count_guard'
    cases=[]
    for fault,message in enumerate(('outstanding request count overflow','request queue count overflow',
                                     'response queue count overflow'),1):
        proc=subprocess.run([str(binary),f'+FAULT={fault}'],cwd=work,env=env,capture_output=True,text=True,timeout=60)
        text=proc.stdout+proc.stderr
        (out/f'fault_{fault}.log').write_text(text)
        if proc.returncode==0 or f'CACHE_COUNT_FAULT_INJECTED kind={fault}' not in text or message not in text:
            raise RuntimeError(f'Expected count guard did not fire: {out / f"fault_{fault}.log"}')
        cases.append({'fault':fault,'expected_assertion':message,'exit_code':proc.returncode})
    if any(sha(path)!=value for path,value in hashes.items()): raise RuntimeError('Test inputs changed')
    (out/'summary.json').write_text(json.dumps({'passed':True,'cases':cases,'source_sha256':hashes,
        'binary_sha256':sha(binary),'build_diagnostics':diagnostics,'reviewed_diagnostics':review},indent=2)+'\n')
    print('CACHE_COUNT_GUARD_PASS cases=3',flush=True)


if __name__=='__main__':
    main()
