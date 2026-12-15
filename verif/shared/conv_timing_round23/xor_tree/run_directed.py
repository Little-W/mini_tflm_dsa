#!/usr/bin/env python3
"""Compare the descriptor cancellation, rank stage and full cache together."""
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[4]
HERE=Path(__file__).resolve().parent
REFERENCE=ROOT/'rtl/npu/conv/im2col/descriptor/address/conv_descriptor_read_state.sv'
CANDIDATE=HERE/'conv_descriptor_read_state.sv'
HELPER=HERE/'conv_cancel_tag_match.sv'
TB=HERE/'tb_rank_cache_cancel.sv'
VCS=Path('/usr/local/bin/vcs')
VERILATOR=ROOT/'perf_lab/performance_environment_20261125/tools/verilator/bin/verilator'
WRAPPER=ROOT/'veri/sim/run_simv_lxc.sh'


def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    base=ROOT/'build/verification/conv_timing_round23/xor_tree/directed';base.mkdir(parents=True,exist_ok=True)
    out=Path(tempfile.mkdtemp(prefix='run-',dir=base));print('OUTPUT_DIRECTORY',out,flush=True)
    dep=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    sources=dep([ROOT/'rtl/npu/conv/im2col/conv_im2col_pkg.sv',TB],ROOT)
    if sources.count(REFERENCE)!=1:raise RuntimeError('Expected reference module exactly once')
    tracked={str(p):sha(p) for p in [*sources,CANDIDATE,HELPER,Path(__file__),VCS,VERILATOR,WRAPPER]}
    results=[]
    for backend in ('vcs','verilator'):
        traces=[];diagnostics=[]
        for variant in ('reference','candidate'):
            target=out/backend/variant;target.mkdir(parents=True);tmp=target/'tmp';tmp.mkdir()
            env=dict(os.environ,TMPDIR=str(tmp),TMP=str(tmp),TEMP=str(tmp),VCS=str(VCS),PYTHONDONTWRITEBYTECODE='1')
            files=[CANDIDATE if variant=='candidate' and p==REFERENCE else p for p in sources]
            if variant=='candidate':files.append(HELPER)
            if backend=='vcs':
                binary=target/'simv';cmd=[VCS,'-full64','-sverilog','-timescale=1ns/1ps',
                    '-top','tb_rank_cache_cancel','-o',binary,*files]
            else:
                binary=target/'obj/Vtb_rank_cache_cancel';cmd=[VERILATOR,'--binary','--timing','--assert','-Wno-fatal',
                    '--timescale','1ns/1ps','--top-module','tb_rank_cache_cancel','--Mdir',target/'obj','-j','1',*files]
            p=subprocess.run([str(x) for x in cmd],cwd=target,env=env,capture_output=True,text=True,timeout=1200)
            build=p.stdout+p.stderr;(target/'build.log').write_text(build)
            if p.returncode:raise RuntimeError(f'Build failed: {target / "build.log"}')
            diagnostics.append(sorted(line for line in build.splitlines() if line.startswith('%Warning')))
            cmd=[WRAPPER,binary] if backend=='vcs' else [binary]
            p=subprocess.run([str(x) for x in cmd],cwd=target,env=env,capture_output=True,text=True,timeout=600)
            text=p.stdout+p.stderr;(target/'run.log').write_text(text)
            if p.returncode or not re.search(r'^RANK_CACHE_CANCEL_PASS cancels=[1-9]\d* responses=1 requests=1$',text,re.M):
                raise RuntimeError(f'Directed simulation failed: {target / "run.log"}')
            traces.append([line for line in text.splitlines() if line.startswith(('CANCEL_TRACE ','CACHE_TRACE '))])
            results.append({'backend':backend,'variant':variant,'binary_sha256':sha(binary),'cycles':len(traces[-1])})
        if traces[0]!=traces[1] or not traces[0]:raise RuntimeError(f'{backend} traces differ')
        if diagnostics[0]!=diagnostics[1]:raise RuntimeError(f'{backend} diagnostics differ')
        print(backend,'RANK_CACHE_CANCEL_PASS',len(traces[0]),flush=True)
    if any(sha(path)!=digest for path,digest in tracked.items()):raise RuntimeError('Input changed')
    (out/'summary.json').write_text(json.dumps({'passed':True,'results':results,'input_sha256':tracked},indent=2)+'\n')


if __name__=='__main__':main()
