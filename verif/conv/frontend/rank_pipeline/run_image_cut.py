#!/usr/bin/env python3
"""对照图像描述符发送路径的寄存候选。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[4]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--verilator', required=True)
    args = parser.parse_args()
    simulator = shutil.which(args.verilator)
    if not simulator:
        parser.error('Verilator executable not found')
    simulator = Path(simulator).resolve()
    out, work, env = prepare_output(parser, args.out, 'image_cut', group='conv')
    bench = Path(__file__).with_name('tb_image_cut.sv').resolve()
    sources = [bench, Path(__file__).resolve(), simulator]
    hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}
    binary = out/'obj/Vtb_image_cut'
    command = [str(simulator),'--binary','--timing','--assert','--timescale','1ns/1ps',
               '-Wno-fatal','--top-module','tb_image_cut','--Mdir',str(out/'obj'),'-j','1',str(bench)]
    with (out/'build.log').open('w') as log:
        result = subprocess.run(command,cwd=work,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=120)
    build = (out/'build.log').read_text(errors='replace')
    diagnostics = [line for line in build.splitlines() if line.lstrip().startswith(('%Warning','%Error','Warning:'))
                   or re.search(r'\bwarning:',line,re.IGNORECASE)]
    if result.returncode or diagnostics:
        raise RuntimeError(f'Build failed or has unreviewed diagnostics: {out / "build.log"}')
    result = subprocess.run([str(binary)],cwd=work,env=env,capture_output=True,text=True,timeout=30)
    (out/'run.log').write_text(result.stdout+result.stderr)
    matches = re.findall(r'^IMAGE_CUT_PASS checks=(\d+) accepted=6 delivered=5$',result.stdout,re.M)
    if result.returncode or len(matches)!=1:
        raise RuntimeError(f'Incomplete candidate comparison: {out / "run.log"}')
    if hashes != {str(path):hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}:
        raise RuntimeError('Test inputs changed during execution')
    summary = {'passed':True,'checks':int(matches[0]),'accepted':6,'delivered':5,
               'scope':'isolated admission and descriptor-flow model',
               'build_diagnostics':diagnostics,'source_sha256':hashes}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('IMAGE_CUT_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
