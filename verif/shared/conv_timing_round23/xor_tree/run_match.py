#!/usr/bin/env python3
"""Compare the reference and candidate equality functions with unknown bits."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[4];HERE=Path(__file__).resolve().parent
VCS=Path('/usr/local/bin/vcs');WRAPPER=ROOT/'veri/sim/run_simv_lxc.sh'
VERILATOR=ROOT/'perf_lab/performance_environment_20261125/tools/verilator/bin/verilator'
SOURCE=ROOT/'rtl/npu/conv/im2col/shared/conv_descriptor_match.sv';HELPER=HERE/'conv_cancel_tag_match.sv';TB=HERE/'tb_match_fourstate.sv'


def sha(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def main():
    base=ROOT/'build/verification/conv_timing_round23/xor_tree/match';base.mkdir(parents=True,exist_ok=True)
    out=Path(tempfile.mkdtemp(prefix='run-',dir=base));print('OUTPUT_DIRECTORY',out,flush=True)
    inputs={str(p):sha(p) for p in (SOURCE,HELPER,TB,Path(__file__),VCS,VERILATOR,WRAPPER)};results=[]
    for backend in ('vcs','verilator'):
        target=out/backend;target.mkdir();tmp=target/'tmp';tmp.mkdir()
        env=dict(os.environ,TMPDIR=str(tmp),TMP=str(tmp),TEMP=str(tmp),VCS=str(VCS))
        if backend=='vcs':
            binary=target/'simv';cmd=[VCS,'-full64','-sverilog','-timescale=1ns/1ps','-top','tb_match_fourstate','-o',binary,SOURCE,HELPER,TB]
        else:
            binary=target/'obj/Vtb_match_fourstate';cmd=[VERILATOR,'--binary','--timing','--assert','--timescale','1ns/1ps',
                '--top-module','tb_match_fourstate','--Mdir',target/'obj','-j','1',SOURCE,HELPER,TB]
        p=subprocess.run([str(x) for x in cmd],cwd=target,env=env,capture_output=True,text=True,timeout=600)
        (target/'build.log').write_text(p.stdout+p.stderr)
        if p.returncode:raise RuntimeError(f'Build failed: {target / "build.log"}')
        p=subprocess.run([str(x) for x in ([WRAPPER,binary] if backend=='vcs' else [binary])],
                         cwd=target,env=env,capture_output=True,text=True,timeout=120)
        text=p.stdout+p.stderr;(target/'run.log').write_text(text)
        if p.returncode or not re.search(r'^MATCH_FOURSTATE_PASS checks=10087$',text,re.M):raise RuntimeError(f'Test failed: {target}')
        results.append({'backend':backend,'checks':10087,'binary_sha256':sha(binary)});print(backend,'PASS',flush=True)
    if any(sha(path)!=digest for path,digest in inputs.items()):raise RuntimeError('Inputs changed')
    (out/'summary.json').write_text(json.dumps({'passed':True,'results':results,'input_sha256':inputs},indent=2)+'\n')


if __name__=='__main__':main()
