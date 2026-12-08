#!/usr/bin/env python3
"""对照正式RTL和指定隔离候选的INT16深度卷积窗口测试。"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode=True
ROOT=Path(__file__).resolve().parents[3]
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--candidate-bridge',type=Path,required=True)
    parser.add_argument('--candidate-dma',type=Path,required=True)
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--jobs',type=int,default=1)
    parser.add_argument('--out',default='build/verification/s16_dw_window_compare')
    args=parser.parse_args();out=resolve_build_directory(args.out)
    if out==(ROOT/'build').resolve():parser.error('输出目录不得为build根目录')
    for path in (args.candidate_bridge,args.candidate_dma):
        if not path.is_file():parser.error(f'候选源码不存在: {path}')
    out.mkdir(parents=True,exist_ok=True);folder=Path(tempfile.mkdtemp(prefix='run-',dir=out))
    env=tool_environment(folder);env['CCACHE_DISABLE']='1';reports={}
    print('Output:',folder,flush=True)
    for variant in ('reference','candidate'):
        command=[sys.executable,'-B',str(ROOT/'verif/vector/s16/run_dw_window_boundary.py'),
                 '--out',str(folder/variant),'--verilator',args.verilator,'--jobs',str(args.jobs),'--all-cases']
        if variant=='candidate':command+=['--candidate-bridge',str(args.candidate_bridge.resolve()),
                                          '--candidate-dma',str(args.candidate_dma.resolve())]
        with (folder/(variant+'_driver.log')).open('x') as log:
            result=subprocess.run(command,cwd=ROOT,env=env,stdout=log,stderr=subprocess.STDOUT,text=True)
        dirs=[p for p in (folder/variant).iterdir() if p.is_dir() and p.name.startswith('run-')]
        if len(dirs)!=1 or not (dirs[0]/'summary.json').is_file():
            reports[variant]={'returncode':result.returncode,'summary':None}
        else:
            reports[variant]={'returncode':result.returncode,'directory':str(dirs[0]),
                              'summary':json.loads((dirs[0]/'summary.json').read_text())}
        print(f'{variant} returncode={result.returncode}',flush=True)
    result={'reference':reports['reference'],'candidate':reports['candidate']}
    (folder/'comparison.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({'reference_returncode':reports['reference']['returncode'],
                      'candidate_returncode':reports['candidate']['returncode']}),flush=True)
    return 0 if all(reports[v]['returncode']==0 for v in reports) else 1


if __name__=='__main__':raise SystemExit(main())
