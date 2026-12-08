#!/usr/bin/env python3
"""运行生产存储配置的16 PE、68项INT8算子测试。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',default='build/verification/performance_pe16_68')
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--reference-root',type=Path,default=ROOT/'perf_lab/current_design_comparison_20261128/current_npu/support/reference')
    parser.add_argument('--workloads',type=Path,default=ROOT/'perf_lab/performance_environment_20261125/inputs')
    args=parser.parse_args();out=resolve_build_directory(args.out);tool=shutil.which(args.verilator)
    if out==(ROOT/'build').resolve() or not tool:parser.error('需要独立输出目录和Verilator')
    out.mkdir(parents=True,exist_ok=True);folder=Path(tempfile.mkdtemp(prefix='run-',dir=out))
    env=tool_environment(folder);env['CCACHE_DISABLE']='1';records=[];sources={};outputs={}
    digest=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
    print('Output:',folder,flush=True)
    try:
        for stage,workload,interval,expected in [('operators','common',1,36),('supplementary','supplementary',1,26),('exact_ar2','exact_ar2',2,6)]:
            if shutil.disk_usage(ROOT).free<2*1024**3:raise RuntimeError('可用空间不足2 GiB')
            dest=folder/stage
            cmd=[sys.executable,'-B',str(ROOT/'verif/performance/operators/run.py'),'--repo',str(ROOT),
                 '--reference-root',str(args.reference_root.resolve()),'--workloads',str(args.workloads.resolve()/workload),
                 '--out',str(dest),'--verilator',str(Path(tool).resolve()),'--jobs','1','--bank-bytes','8192',
                 '--bank-count','7','--cache-bytes','4096','--pe-count','16','--synthesis','--fpga',
                 '--ar-min-interval',str(interval),'--plusarg','CONV_FRONTEND_PROFILE']
            with (folder/(stage+'_driver.log')).open('x') as log:
                process=subprocess.Popen(cmd,cwd=ROOT,env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
                while True:
                    try:code=process.wait(timeout=10);break
                    except subprocess.TimeoutExpired:
                        if shutil.disk_usage(ROOT).free<2*1024**3:
                            os.killpg(process.pid,signal.SIGTERM);process.wait();raise RuntimeError('可用空间不足2 GiB')
            p=dest/'results/summary.json';summary=json.loads(p.read_text()) if p.is_file() else {}
            record={'stage':stage,'returncode':code,'expected':expected,'case_count':summary.get('case_count'),'command':cmd}
            records.append(record)
            if code or not summary.get('passed') or summary.get('case_count')!=expected:raise RuntimeError(stage+'测试未通过')
            build=json.loads((dest/'results/sim/build.json').read_text())
            for name,h in build['source_sha256'].items():
                if name in sources and sources[name]!=h:raise RuntimeError('构建输入不一致: '+name)
                sources[name]=h
            for group in ('gemm','conv'):
                path=dest/'results'/group/'summary.json'
                if not path.is_file():continue
                data=json.loads(path.read_text());profile=data['profile']
                if (profile['vector_pe_count'],profile['window_lanes'],profile['shared_bank_bytes'],profile['shared_bank_count'],
                    profile['im2col_cache_bytes'],profile['bus_width'])!=(16,16,8192,7,4096,64):
                    raise RuntimeError('运行参数不符: '+stage+'/'+group)
                for case in data['cases']:
                    output=dest/'results'/group/'cases'/case['name']/'canonical_output.bin'
                    outputs[f"{stage}/{group}/{case['name']}"]={'sha256':digest(output),'cycles':case['measurement']['cycles']}
            print('FINISH',stage,'cases',expected,flush=True)
        unchanged=all(Path(name).is_file() and digest(Path(name))==h for name,h in sources.items())
        result={'passed':unchanged and len(outputs)==68,'inputs_unchanged':unchanged,'stages':records,
                'case_count':len(outputs),'source_sha256':sources,'outputs':outputs,
                'runner_sha256':digest(Path(__file__)),'verilator_sha256':digest(Path(tool).resolve())}
        (folder/'summary.json').write_text(json.dumps(result,indent=2)+'\n')
        print('RESULT',json.dumps({'passed':result['passed'],'cases':len(outputs)}),flush=True)
        return 0 if result['passed'] else 1
    except (OSError,RuntimeError) as error:
        (folder/'failure.json').write_text(json.dumps({'error':str(error),'stages':records},indent=2)+'\n')
        print('FAIL:',error,file=sys.stderr);return 1


if __name__=='__main__':raise SystemExit(main())
