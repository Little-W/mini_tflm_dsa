#!/usr/bin/env python3
"""验证窗口请求透明发送与停顿保存。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--backend',choices=('vcs','verilator'),default='verilator')
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--vcs',default='vcs')
    args=parser.parse_args()
    executable=shutil.which(args.vcs if args.backend=='vcs' else args.verilator)
    if not executable: parser.error(f'{args.backend} executable not found')
    executable=Path(executable).resolve()
    out,work,env=prepare_output(parser,args.out,'rank_window_bypass',group='conv')
    sources=[ROOT/'rtl/npu/conv/im2col/request/pipeline/conv_im2col_rank_stage.sv',
             HERE/'tb_rank_window_bypass.sv',Path(__file__).resolve(),executable]
    wrapper=ROOT/'veri/sim/run_simv_lxc.sh'
    if args.backend=='vcs': sources.append(wrapper)
    hashes={str(path):sha(path) for path in sources}
    if args.backend=='vcs':
        binary=out/'simv'
        command=[executable,'-full64','-sverilog','-timescale=1ns/1ps','+define+FOUR_STATE_CHECK',
                 '-top','tb_rank_window_bypass','-o',binary,*sources[:2]]
        env['VCS']=str(executable)
    else:
        binary=out/'obj/Vtb_rank_window_bypass'
        command=[executable,'--binary','--timing','--assert','--timescale','1ns/1ps','-Wno-fatal',
                 '--top-module','tb_rank_window_bypass','--Mdir',out/'obj','-j','1',*sources[:2]]
    proc=subprocess.run([str(part) for part in command],cwd=work,env=env,capture_output=True,text=True,timeout=300)
    build_text='COMMAND: '+repr([str(part) for part in command])+'\n'+proc.stdout+proc.stderr
    (out/'build.log').write_text(build_text)
    diagnostics=[line for line in build_text.splitlines()
                 if line.lstrip().startswith(('%Warning','%Error','Warning:')) or
                 re.search(r'\bwarning(?:-|:)',line,re.IGNORECASE)]
    if proc.returncode or diagnostics or not binary.is_file():
        raise RuntimeError(f'Build failed or has unreviewed diagnostics: {out / "build.log"}')
    run_command=[str(wrapper),str(binary)] if args.backend=='vcs' else [str(binary)]
    proc=subprocess.run(run_command,cwd=work,env=env,capture_output=True,text=True,timeout=60)
    (out/'run.log').write_text('COMMAND: '+repr(run_command)+'\n'+proc.stdout+proc.stderr)
    match=re.findall(r'^RANK_WINDOW_BYPASS_PASS checks=(\d+) accepted=(\d+) delivered=(\d+) discarded=(\d+)$',proc.stdout,re.M)
    expected_checks=19 if args.backend=='vcs' else 17
    if (proc.returncode or len(match)!=1 or int(match[0][0])!=expected_checks or int(match[0][3])!=1 or
        int(match[0][1])!=int(match[0][2])+int(match[0][3])):
        raise RuntimeError(f'Incomplete window bypass verification: {out / "run.log"}')
    if any(sha(path)!=value for path,value in hashes.items()):
        raise RuntimeError('Input changed during verification')
    (out/'summary.json').write_text(json.dumps({'passed':True,'backend':args.backend,
        'four_state_checks':args.backend=='vcs','checks':int(match[0][0]),
        'accepted':int(match[0][1]),'delivered':int(match[0][2]),'discarded_on_reset':int(match[0][3]),
        'source_sha256':hashes,'binary_sha256':sha(binary),'build_diagnostics':diagnostics},indent=2)+'\n')
    print('RANK_WINDOW_BYPASS_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
