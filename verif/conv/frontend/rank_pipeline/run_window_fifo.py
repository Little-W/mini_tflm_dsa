#!/usr/bin/env python3
"""检查窗口响应双项缓冲的顺序、标志和停顿行为。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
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
    parser.add_argument('--out',type=Path)
    parser.add_argument('--verilator',required=True)
    args=parser.parse_args()
    executable=shutil.which(args.verilator)
    if not executable: parser.error('Verilator executable not found')
    executable=Path(executable).resolve()
    out,work,env=prepare_output(parser,args.out,'window_response_fifo',group='conv')
    here=Path(__file__).resolve().parent
    sources=[here/'window_response_fifo2.sv',here/'tb_window_response_fifo2.sv',Path(__file__).resolve(),executable]
    hashes={str(path):sha(path) for path in sources}
    command=[executable,'--binary','--timing','--assert','--timescale','1ns/1ps','-Wno-fatal',
             '--top-module','tb_window_response_fifo2','--Mdir',out/'obj','-j','1',*sources[:2]]
    with (out/'build.log').open('w') as log:
        log.write('COMMAND: '+repr([str(part) for part in command])+'\n');log.flush()
        proc=subprocess.run([str(part) for part in command],cwd=work,env=env,stdout=log,
                            stderr=subprocess.STDOUT,timeout=120)
    diagnostics=[line for line in (out/'build.log').read_text(errors='replace').splitlines()
                 if line.lstrip().startswith(('%Warning','%Error','Warning:')) or
                 re.search(r'\bwarning:',line,re.IGNORECASE)]
    if proc.returncode or diagnostics:
        raise RuntimeError(f'Build failed or has unreviewed diagnostics: {out / "build.log"}')
    binary=out/'obj/Vtb_window_response_fifo2'
    proc=subprocess.run([str(binary)],cwd=work,env=env,capture_output=True,text=True,timeout=30)
    (out/'run.log').write_text(proc.stdout+proc.stderr)
    match=re.findall(r'^WINDOW_FIFO_PASS checks=(\d+) accepted=(\d+) delivered=(\d+) discarded=(\d+)$',proc.stdout,re.M)
    if proc.returncode or len(match)!=1 or int(match[0][3])!=2:
        raise RuntimeError(f'Incomplete response buffer verification: {out / "run.log"}')
    if any(sha(path)!=value for path,value in hashes.items()):
        raise RuntimeError('Input changed during verification')
    summary={'passed':True,'checks':int(match[0][0]),'accepted':int(match[0][1]),
             'delivered':int(match[0][2]),'discarded_on_reset':int(match[0][3]),
             'source_sha256':hashes,'build_diagnostics':diagnostics,
             'scope':'isolated two-entry response buffer'}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('WINDOW_FIFO_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
