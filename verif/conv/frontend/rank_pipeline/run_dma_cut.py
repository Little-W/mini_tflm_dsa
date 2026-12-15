#!/usr/bin/env python3
"""对实际DMA和前端分别运行参考与隔离候选，并检查输出。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[4]
HERE = Path(__file__).resolve().parent
SNAPSHOT = ROOT/'build/verification/soc_synthesis_snapshots/snapshot-cxiksygo'
REFERENCE = SNAPSHOT/'rtl/npu/dma/block/axi_dual_block_dma.sv'
REFERENCE_SHA = '7adf3f6c40d7b3b720f97520d3f9399c5c3842b0f7880467aac317244ed01164'
CANDIDATE_SHA = 'd566d15f00e129a57f24d27c3f7e09d7c6f543b3f1b9e8c8a5f835ddc8a4ce6f'
sys.dont_write_bytecode = True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--verilator',required=True)
    parser.add_argument('--candidate',type=Path,required=True)
    args=parser.parse_args()
    simulator=shutil.which(args.verilator)
    if not simulator: parser.error('Verilator executable not found')
    simulator=Path(simulator).resolve()
    candidate=args.candidate.resolve(strict=True)
    if sha(REFERENCE)!=REFERENCE_SHA or sha(candidate)!=CANDIDATE_SHA:
        raise RuntimeError('DMA source digest differs from the reviewed candidate')
    out,work,env=prepare_output(parser,args.out,'dma_image_cut',group='conv')
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    all_inputs={}
    profiles=[]
    for name,source,define in [('reference',REFERENCE,0),('candidate',candidate,1)]:
        target=out/name
        target.mkdir()
        seeds=[SNAPSHOT/'rtl/npu/conv/im2col/conv_im2col_pkg.sv',source,
               ROOT/'verif/conv/reuse/axi_counted_memory.sv',HERE/'tb_dma_image_cut.sv',HERE/'rank_trace.sv']
        rtl=resolver['with_dependencies'](seeds,SNAPSHOT)
        tracked=resolver['input_files'](rtl,SNAPSHOT,include_dirs=[SNAPSHOT/'include'])
        tracked += [Path(__file__).resolve(),ROOT/'scripts/rtl/source_files.py',
                    ROOT/'verif/capacity/capacity_test_paths.py',
                    HERE/'make_image_cut_candidate.py',candidate.parent/'manifest.json',simulator]
        hashes={str(path.resolve()):sha(path) for path in tracked}
        (target/'inputs.json').write_text(json.dumps(hashes,indent=2)+'\n')
        all_inputs.update(hashes)
        command=[simulator,'--binary','--timing','--assert','--timescale','1ns/1ps','-Wno-fatal',
                 '-DCONV_ASSERT','-DNPU_SIM_ASSERT',f'-DIMAGE_CUT={define}',f'-I{SNAPSHOT / "include"}',
                 '--top-module','tb_dma_image_cut','--Mdir',target/'obj','-j','1',*rtl]
        with (target/'build.log').open('w') as log:
            log.write('COMMAND: '+repr([str(part) for part in command])+'\n');log.flush()
            proc=subprocess.run([str(part) for part in command],cwd=work,env=env,stdout=log,
                                stderr=subprocess.STDOUT,timeout=7200)
        diagnostics=[line for line in (target/'build.log').read_text(errors='replace').splitlines()
                     if line.lstrip().startswith(('%Warning','%Error','Warning:')) or
                     re.search(r'\bwarning:',line,re.IGNORECASE)]
        if proc.returncode or diagnostics:
            raise RuntimeError(f'Build failed or has unreviewed diagnostics: {target / "build.log"}')
        binary=target/'obj/Vtb_dma_image_cut'
        proc=subprocess.run([str(binary)],cwd=work,env=env,capture_output=True,text=True,timeout=300)
        (target/'run.log').write_text(proc.stdout+proc.stderr)
        marker=re.findall(r'^DMA_IMAGE_CUT_PASS candidate=(\d+) accepted=3 writes=32 done=4 cycles=(\d+)$',proc.stdout,re.M)
        values=re.findall(r'^DMA_IMAGE_VALUE slot=(\d+) col=(\d+) data=(-?\d+)$',proc.stdout,re.M)
        trace=re.findall(r'^RANK_TRACE_SUMMARY (.+)$',proc.stdout,re.M)
        latency=re.findall(r'^DMA_IMAGE_LATENCY transition=(\d+) ordinary=(\d+)$',proc.stdout,re.M)
        if (proc.returncode or len(marker)!=1 or int(marker[0][0])!=define or len(values)!=32 or
                len(set(values))!=32 or len(trace)!=1 or latency!=[(str(define),'0')]):
            raise RuntimeError(f'Incomplete DMA comparison: {target / "run.log"}')
        counters={key:int(value) for key,value in re.findall(r'(\w+)=(\d+)',trace[0])}
        if counters.get('matching_owner',0)==0 or counters.get('mismatching_owner',0) or counters.get('missing_owner',0):
            raise RuntimeError(f'Predictor ownership mismatch or missing coverage: {target / "run.log"}')
        if any(sha(path)!=value for path,value in hashes.items()):
            raise RuntimeError('Inputs changed during the DMA comparison')
        profiles.append({'name':name,'cycles':int(marker[0][1]),'values':values,'issue_latency':latency[0],
                         'binary_sha256':sha(binary),'build_diagnostics':diagnostics,'trace_counts':counters})
    if sorted(profiles[0]['values']) != sorted(profiles[1]['values']):
        raise RuntimeError('DMA reference and candidate produced different outputs')
    summary={'passed':True,'scope':'actual DMA and frontend, linear-to-image transition',
             'simulator':str(simulator),'simulator_version':subprocess.check_output([str(simulator),'--version'],text=True).strip(),
             'source_sha256':all_inputs,'profiles':profiles}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('DMA_IMAGE_CUT_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
