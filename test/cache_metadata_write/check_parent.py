#!/usr/bin/env python3
"""比较实际 SoC 参数下缓存全部公开输出、存储状态及最终写入事件。"""
import argparse
import runpy
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

sys.dont_write_bytecode=True
ROOT=Path(__file__).resolve().parents[2]
HERE=Path(__file__).resolve().parent
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out',type=Path,required=True)
args=parser.parse_args()
RESULTS=args.out.resolve();RESULTS.mkdir(parents=True,exist_ok=True)
ENV=dict(os.environ,PYTHONDONTWRITEBYTECODE='1')
configuration=runpy.run_path(str(HERE/'cases.py'))['cases'](ROOT)
original=configuration['reference']
candidate=configuration['current']
assert original['parameters']==candidate['parameters']
sources={'reference':original['sources'],'current':candidate['sources']}
hashes={path:hashlib.sha256(Path(path).read_bytes()).hexdigest() for paths in sources.values() for path in paths}
parameters=original['parameters']
# 这些纯组合别名表示提前计算的资格；比较保留最终写入事件、全部状态及公开输出。
renamed_combinational=' '.join((
    'w:*u_metadata.i_metadata_hit', 'w:*u_metadata.i_hit_selected',
    'w:*u_metadata.u_rank_hit.i_hit', 'w:*u_metadata.u_rank_hit.i_selected'))
summary=dict(parameters=parameters,input_constraints=[],renamed_combinational_aliases=renamed_combinational.split(),
             compared='complete public outputs and stored state',source_sha256=hashes,results=[],passed=False)
for mode,flags in [('generic',['-USYNTHESIS','-UXILINX_FPGA']),
                   ('synthesis',['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
    options=[f'-G{name}={value}' for name,value in parameters.items()]
    commands=[]
    for label,paths in sources.items():
        commands += ['read_slang --top conv_windowed_cache '+shlex.join(flags+options+paths),
            'setattr -mod -unset keep_hierarchy','setattr -unset keep_hierarchy',
            'prep -top conv_windowed_cache -flatten','memory_map','async2sync','opt -full',
            'rename -hide '+renamed_combinational,'rename -top '+label,'design -stash '+label]
    commands += ['design -copy-from reference -as reference reference',
        'design -copy-from current -as current current','equiv_make reference current proof',
        'hierarchy -top proof','opt -full','equiv_simple -short -seq 1','select *',
        'equiv_induct -seq 2','equiv_simple -seq 1','opt_clean','equiv_status -assert']
    script=RESULTS/(mode+'.ys');log=RESULTS/(mode+'.log')
    script.write_text('\n'.join(commands)+'\n')
    with log.open('w') as stream:
        subprocess.run([sys.executable,str(ROOT/'scripts/fpga/open_fpga_synth.py'),'--worker',str(script)],
            cwd=ROOT,env=ENV,stdout=stream,stderr=subprocess.STDOUT,check=True,timeout=600)
    text=log.read_text()
    counts=re.findall(r'Found (\d+) \$equiv cells',text)
    assert counts and 'Equivalence successfully proven!' in text
    summary['results'].append(dict(mode=mode,passed=True,compared_bits=int(counts[-1]),
        log_sha256=hashlib.sha256(log.read_bytes()).hexdigest()))
    print('CACHE_METADATA_PARENT_PASS '+mode+' bits='+counts[-1],flush=True)
assert all(hashlib.sha256(Path(path).read_bytes()).hexdigest()==value for path,value in hashes.items())
summary['passed']=True
(RESULTS/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
