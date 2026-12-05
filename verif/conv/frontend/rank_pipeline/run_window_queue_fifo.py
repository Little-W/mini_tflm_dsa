#!/usr/bin/env python3
"""验证真实窗口队列与双项响应缓冲的组合。"""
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
HERE=Path(__file__).resolve().parent
SNAPSHOT=ROOT/'build/verification/soc_synthesis_snapshots/snapshot-u8ncx_h8'
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--verilator',required=True)
    parser.add_argument('--candidate-manifest',type=Path,required=True)
    args=parser.parse_args()
    executable=shutil.which(args.verilator)
    if not executable: parser.error('Verilator executable not found')
    executable=Path(executable).resolve()
    manifest_path=args.candidate_manifest.resolve(strict=True)
    manifest=json.loads(manifest_path.read_text())
    fifo=Path(manifest['fifo']).resolve(strict=True)
    if sha(fifo)!=manifest['fifo_sha256']: raise RuntimeError('FIFO digest differs from manifest')
    out,work,env=prepare_output(parser,args.out,'window_queue_fifo',group='conv')
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    sources=resolver['with_dependencies']([SNAPSHOT/'rtl/npu/dma/window/conv_window_queue.sv',fifo,
                                           HERE/'tb_window_queue_fifo.sv'],SNAPSHOT)
    tracked=resolver['input_files'](sources,SNAPSHOT,include_dirs=[SNAPSHOT/'include'])
    tracked += [Path(__file__).resolve(),manifest_path,ROOT/'scripts/rtl/source_files.py',
                ROOT/'verif/capacity/capacity_test_paths.py',executable]
    hashes={str(path.resolve()):sha(path) for path in tracked}
    (out/'inputs.json').write_text(json.dumps(hashes,indent=2)+'\n')
    command=[executable,'--binary','--timing','--assert','--timescale','1ns/1ps','-Wno-fatal',
             '--top-module','tb_window_queue_fifo','--Mdir',out/'obj','-j','1',*sources]
    with (out/'build.log').open('w') as log:
        log.write('COMMAND: '+repr([str(part) for part in command])+'\n');log.flush()
        proc=subprocess.run([str(part) for part in command],cwd=work,env=env,stdout=log,
                            stderr=subprocess.STDOUT,timeout=600)
    diagnostics=[line for line in (out/'build.log').read_text(errors='replace').splitlines()
                 if line.lstrip().startswith(('%Warning','%Error','Warning:')) or
                 re.search(r'\bwarning:',line,re.IGNORECASE)]
    if proc.returncode or diagnostics:
        raise RuntimeError(f'Build failed or has unreviewed diagnostics: {out / "build.log"}')
    binary=out/'obj/Vtb_window_queue_fifo'
    proc=subprocess.run([str(binary)],cwd=work,env=env,capture_output=True,text=True,timeout=30)
    (out/'run.log').write_text(proc.stdout+proc.stderr)
    marker='WINDOW_QUEUE_FIFO_PASS accepted=5 launches=5 beats=8 errors=1'
    if proc.returncode or proc.stdout.splitlines().count(marker)!=1:
        raise RuntimeError(f'Incomplete window queue verification: {out / "run.log"}')
    if any(sha(path)!=value for path,value in hashes.items()):
        raise RuntimeError('Input changed during verification')
    (out/'summary.json').write_text(json.dumps({'passed':True,'marker':marker,
        'scope':'actual window queue with isolated response buffer','build_diagnostics':diagnostics,
        'source_sha256':hashes,'binary_sha256':sha(binary)},indent=2)+'\n')
    print('WINDOW_QUEUE_FIFO_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
