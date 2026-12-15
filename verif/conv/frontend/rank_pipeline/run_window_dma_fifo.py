#!/usr/bin/env python3
"""对实际窗口DMA运行参考与隔离缓冲候选。"""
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
REFERENCE=SNAPSHOT/'rtl/npu/dma/block/axi_dual_block_dma.sv'
REFERENCE_SHA='7adf3f6c40d7b3b720f97520d3f9399c5c3842b0f7880467aac317244ed01164'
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
    parser.add_argument('--coalesce',type=int,choices=[0,1],default=1)
    args=parser.parse_args()
    executable=shutil.which(args.verilator)
    if not executable: parser.error('Verilator executable not found')
    executable=Path(executable).resolve()
    manifest_path=args.candidate_manifest.resolve(strict=True)
    manifest=json.loads(manifest_path.read_text())
    candidate=Path(manifest['candidate']).resolve(strict=True)
    fifo=Path(manifest['fifo']).resolve(strict=True)
    if (sha(REFERENCE)!=REFERENCE_SHA or manifest['reference_sha256']!=REFERENCE_SHA or
        sha(candidate)!=manifest['candidate_sha256'] or sha(fifo)!=manifest['fifo_sha256']):
        raise RuntimeError('Reference or candidate digest differs from its manifest')
    out,work,env=prepare_output(parser,args.out,'window_dma_fifo',group='conv')
    observer_tool=runpy.run_path(str(ROOT/'verif/monitors/support/sources.py'))
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    common=[SNAPSHOT/'rtl/npu/conv/im2col/conv_im2col_pkg.sv',
            SNAPSHOT/'rtl/npu/vector/vector_engine_pkg.sv',ROOT/'verif/dma/ordered_window/window_dma_top.sv']
    profiles=[]
    for name,source in [('reference',REFERENCE),('candidate',candidate)]:
        target=out/name;target.mkdir()
        seeds=[*common,source]
        if name=='candidate': seeds.append(fifo)
        rtl=observer_tool['with_observers'](seeds,source_root=SNAPSHOT)
        cpp=ROOT/'verif/dma/ordered_window/cross_word.cpp'
        tracked=resolver['input_files'](rtl,SNAPSHOT,include_dirs=[SNAPSHOT/'include'])
        tracked += [cpp,Path(__file__).resolve(),manifest_path,HERE/'make_window_fifo_candidate.py',
                    ROOT/'scripts/rtl/source_files.py',ROOT/'verif/monitors/support/sources.py',
                    ROOT/'verif/capacity/capacity_test_paths.py',executable]
        hashes={str(path.resolve()):sha(path) for path in tracked}
        (target/'inputs.json').write_text(json.dumps(hashes,indent=2)+'\n')
        command=[executable,'--cc','--exe','--build','--timing','--assert','--timescale','1ns/1ps',
                 '--top-module','window_dma_top','-Wno-fatal','-GBUS_WIDTH=64','-GWINDOW_LANES=8',
                 f'-GS16_COALESCE={args.coalesce}','--Mdir',target/'obj','-j','1',
                 '--output-groups','0','--output-split','12000',
                 '-CFLAGS',f'-std=c++20 -DS16_COALESCE={args.coalesce}',f'-I{SNAPSHOT / "include"}',
                 ROOT/'verif/conv/npu/simulator.vlt',*rtl,cpp]
        with (target/'build.log').open('w') as log:
            log.write('COMMAND: '+repr([str(part) for part in command])+'\n');log.flush()
            proc=subprocess.run([str(part) for part in command],cwd=work,env=env,stdout=log,
                                stderr=subprocess.STDOUT,timeout=7200)
        diagnostics=[line for line in (target/'build.log').read_text(errors='replace').splitlines()
                     if line.lstrip().startswith(('%Warning','%Error','Warning:')) or
                     re.search(r'\bwarning:',line,re.IGNORECASE)]
        if proc.returncode or diagnostics:
            raise RuntimeError(f'Build failed or has unreviewed diagnostics: {target / "build.log"}')
        binary=target/'obj/Vwindow_dma_top'
        proc=subprocess.run([str(binary)],cwd=work,env=env,capture_output=True,text=True,timeout=300)
        (target/'run.log').write_text(proc.stdout+proc.stderr)
        marker=f'CROSS_WORD_PASS coalesce={args.coalesce} bus_width=64 lanes=8 channels=6'
        if proc.returncode or proc.stdout.splitlines().count(marker)!=1:
            raise RuntimeError(f'Incomplete window DMA comparison: {target / "run.log"}')
        if any(sha(path)!=value for path,value in hashes.items()):
            raise RuntimeError('Input changed during the window DMA comparison')
        profiles.append({'name':name,'binary_sha256':sha(binary),'build_diagnostics':diagnostics,
                         'source_sha256':hashes})
    (out/'summary.json').write_text(json.dumps({'passed':True,'coalesce':args.coalesce,
        'scope':'actual window DMA cross-word, backpressure, error and abort',
        'profiles':profiles},indent=2)+'\n')
    print('WINDOW_DMA_FIFO_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
