#!/usr/bin/env python3
"""Reproduce the fixed original cycle reference in a new build directory."""
import argparse
import gzip
import json
from pathlib import Path
import shutil
import sys
sys.dont_write_bytecode=True
try:
    from . import run_shared as api
except ImportError:
    import run_shared as api


def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root',type=Path,required=True)
    parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--verilator',default='verilator')
    args=parser.parse_args(argv)
    root=args.source_root.resolve();out=api.resolve_build_directory(args.out)
    golden=json.loads(api.GOLDEN.read_text());seed=golden['seed']
    protected=[api.ARCHIVE.resolve(),api.HERE.resolve(),root/'rtl',root/'include']
    if root!=api.ROOT:protected.append(root)
    for path in protected:
        if out.is_relative_to(path) or path.is_relative_to(out):raise RuntimeError('输出目录与只读参考或源码重叠')
    reference=golden['cases']['matrix_cycle_2']['source_sha256']
    for relative in ('rtl/npu/writeback/requant/vec_requant.sv','rtl/npu/writeback/requant/requant_compute_lane.sv'):
        if api.digest(root/relative)!=reference[relative]:raise RuntimeError('所选RTL与固定原实现摘要不一致')
    cases=[api.CASES[name] for name in ('matrix_cycle_2','matrix_cycle_16')]
    for case in cases:api.fixed_reference(case,seed)
    rtl=api.select_rtl(root,extended=False);tool=api.checked_tool(args.verilator)
    out.mkdir(parents=True,exist_ok=False)
    report={'passed':False,'seed':seed,'source_root':str(root),'fixed_reference':str(api.GOLDEN),'cases':{}}
    try:
        for case in cases:
            if not api.run_case(case,rtl,tool,seed,out,None,root):raise RuntimeError('原实现周期检查未通过')
            directory=out/case['id'];record=json.loads((directory/'result.json').read_text())
            compressed=directory/'stimulus.bin.gz'
            with (directory/'stimulus.bin').open('rb') as source,compressed.open('xb') as destination:
                with gzip.GzipFile(filename='',mode='wb',fileobj=destination,compresslevel=9,mtime=0) as encoded:
                    shutil.copyfileobj(source,encoded)
            report['cases'][case['id']]={'trace_fnv64':record['cycle_trace_fnv64'],
                'stimulus_sha256':record['stimulus_sha256'],'stimulus_compressed_sha256':api.digest(compressed),
                'binary_sha256':record['binary_sha256'],'source_sha256':record['inputs']}
        report['passed']=True
    finally:
        (out/'capture.json').write_text(json.dumps(report,indent=2)+'\n')
    return 0


if __name__=='__main__':raise SystemExit(main())
