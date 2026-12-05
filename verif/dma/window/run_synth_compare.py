#!/usr/bin/env python3
"""单线程比较窗口合并器的综合资源。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment


def sha(path): return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--vivado',default='vivado')
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/dma_coalesce_candidate_a/synthesis')
    args=parser.parse_args()
    tool=shutil.which(args.vivado)
    if not tool: parser.error('vivado not found')
    tool=Path(tool).resolve()
    base=resolve_build_directory(args.out);base.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base));env=tool_environment(out)
    ref=ROOT/'build/verification/dma_coalesce_candidate_a/reference/s16_window_coalesce.sv'
    candidate=ROOT/'rtl/npu/dma/window/s16_window_coalesce.sv';script=HERE/'synth_compare.tcl'
    if sha(ref)!='3bb1d4febabc47d6160229c40bf58e53d5a98af20730e53ccc77b68976e10000':
        raise ValueError('参考实现摘要不匹配')
    files=[ref,candidate,script,Path(__file__).resolve(),ROOT/'veri/sim/build_paths.py',tool]
    before={str(path):sha(path) for path in files};results={}
    for name,source in (('reference',ref),('candidate',candidate)):
        work=out/name;work.mkdir()
        report=work/'utilization.rpt'
        cmd=[str(tool),'-mode','batch','-nojournal','-nolog','-source',str(script),
             '-tclargs',str(source),str(report)]
        result=subprocess.run(cmd,cwd=work,env=env,text=True,capture_output=True,timeout=3600)
        text=result.stdout+result.stderr;(work/'run.log').write_text(text)
        if result.returncode or 'COALESCE_SYNTH_COMPLETE' not in text or re.search(r'(?im)^\s*(?:ERROR:|CRITICAL WARNING:)',text):
            raise RuntimeError(f'综合失败：{work / "run.log"}')
        match=re.search(r'^\|\s*Slice LUTs\*?\s*\|\s*(\d+)',report.read_text(),re.M)
        if not match: raise RuntimeError(f'缺少查找表统计：{report}')
        results[name]={'lut':int(match.group(1)),'command':cmd,'report_sha256':sha(report)}
    if before!={str(path):sha(path) for path in files}: raise RuntimeError('综合期间输入发生变化')
    results['difference_lut']=results['candidate']['lut']-results['reference']['lut']
    (out/'summary.json').write_text(json.dumps({'passed':True,'inputs':before,'results':results},indent=2)+'\n')
    print('COALESCE_SYNTH_PASS '+json.dumps(results)+' output='+str(out))


if __name__=='__main__': main()
