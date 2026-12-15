#!/usr/bin/env python3
"""验证窗口请求直接发送的独立实验。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo',type=Path,required=True)
    parser.add_argument('--backend',choices=('vcs','verilator'),required=True)
    parser.add_argument('--case',choices=('direct','cancel'),default='direct')
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--vcs',default='/usr/local/bin/vcs')
    parser.add_argument('--out',type=Path)
    args=parser.parse_args();repo=args.repo.resolve(strict=True)
    executable=shutil.which(args.vcs if args.backend=='vcs' else args.verilator)
    if not executable: parser.error('Simulator executable not found')
    simulator=Path(executable).resolve()
    out,work,env=prepare_output(parser,args.out,'request_fallthrough',group='conv')
    if args.case=='direct':
        test=repo/'verif/conv/frontend/rank_pipeline/tb_request_fallthrough.sv'
        top,marker,count='tb_request_fallthrough','REQUEST_FALLTHROUGH_PASS',19
    else:
        test=Path(__file__).with_name('tb_window_direct_cancel.sv')
        top,marker,count='tb_window_direct_cancel','WINDOW_DIRECT_CANCEL_PASS',12
    rtl=runpy.run_path(str(repo/'scripts/rtl/source_files.py'))['with_dependencies'](
        [repo/'rtl/npu/conv/im2col/conv_im2col_pkg.sv',test],repo)
    wrapper=ROOT/'veri/sim/run_simv_lxc.sh'
    tracked=[*rtl,simulator,Path(__file__).resolve(),repo/'scripts/rtl/source_files.py']
    if args.backend=='vcs': tracked.append(wrapper)
    hashes={str(path.resolve()):sha(path) for path in tracked}
    if args.backend=='vcs':
        binary=out/'simv';command=[simulator,'-full64','-sverilog','-timescale=1ns/1ps',
                                   '-top',top,'-o',binary,*rtl];env['VCS']=str(simulator)
    else:
        binary=out/'obj'/('V'+top)
        command=[simulator,'--binary','--timing','--assert','--timescale','1ns/1ps','-Wno-fatal',
                 '--top-module',top,'--Mdir',out/'obj','-j','1',*rtl]
    proc=subprocess.run([str(item) for item in command],cwd=work,env=env,capture_output=True,text=True,timeout=600)
    build=proc.stdout+proc.stderr;(out/'build.log').write_text(build)
    diagnostics=[line for line in build.splitlines() if line.lstrip().startswith(('%Warning','%Error','Warning:')) or
                 re.search(r'\bwarning(?:-|:)',line,re.I)]
    if proc.returncode or diagnostics: raise RuntimeError(f'Build failed or has diagnostics: {out / "build.log"}')
    cmd=[str(wrapper),str(binary)] if args.backend=='vcs' else [str(binary)]
    proc=subprocess.run(cmd,cwd=work,env=env,capture_output=True,text=True,timeout=120)
    text=proc.stdout+proc.stderr;(out/'run.log').write_text(text)
    if proc.returncode or not re.search(r'^'+marker+r' checks='+str(count)+r'$',text,re.M):
        raise RuntimeError(f'Experiment failed: {out / "run.log"}')
    if any(sha(path)!=digest for path,digest in hashes.items()): raise RuntimeError('Sources changed')
    (out/'summary.json').write_text(json.dumps({'passed':True,'backend':args.backend,'case':args.case,'checks':count,
        'source_sha256':hashes,'binary_sha256':sha(binary)},indent=2)+'\n')
    print('REQUEST_FALLTHROUGH_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
