#!/usr/bin/env python3
"""使用四态仿真检查缓存命中直接响应。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root',type=Path,required=True)
    parser.add_argument('--vcs',default='/usr/local/bin/vcs')
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    executable=shutil.which(args.vcs)
    if not executable: parser.error('VCS executable not found')
    vcs=Path(executable).resolve();source_root=args.source_root.resolve(strict=True)
    out,work,env=prepare_output(parser,args.out,'cache_direct_hit_vcs',group='cache')
    sources=[source_root/'rtl/npu/dma/cache/conv_read_cache.sv',
             source_root/'rtl/npu/dma/cache/conv_sdp_ram.sv',
             source_root/'rtl/npu/conv/axi_read/conv_axi_span_reader.sv',
             ROOT/'verif/conv/reuse/axi_counted_memory.sv',HERE/'tb_cache_pipeline.sv']
    sources=runpy.run_path(str(ROOT/'verif/monitors/support/sources.py'))['with_observers'](
        sources,source_root=source_root,observer_root=ROOT/'verif/monitors/support')
    inputs=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['input_files'](
        sources,source_root,include_dirs=[source_root/'include'])
    wrapper=ROOT/'veri/sim/run_simv_lxc.sh'
    inputs += [vcs,wrapper,Path(__file__).resolve(),ROOT/'verif/monitors/support/sources.py',ROOT/'scripts/rtl/source_files.py']
    hashes={str(path.resolve()):sha(path) for path in inputs}
    binary=out/'simv'
    command=[vcs,'-full64','-sverilog','-timescale=1ns/1ps','+define+CONV_ASSERT+NPU_SIM_ASSERT',
             '-pvalue+tb_cache_pipeline.DEMAND_DEPTH=2','-pvalue+tb_cache_pipeline.HIT_LATENCY=1',
             '-top','tb_cache_pipeline','-o',binary,*sources]
    env['VCS']=str(vcs)
    proc=subprocess.run([str(item) for item in command],cwd=work,env=env,capture_output=True,text=True,timeout=1800)
    text=proc.stdout+proc.stderr
    (out/'build.log').write_text('COMMAND: '+repr([str(item) for item in command])+'\n'+text)
    diagnostics=[line for line in text.splitlines() if line.lstrip().startswith(('Warning:','Error:')) or
                 re.search(r'\bwarning(?:-|:)',line,re.I)]
    if proc.returncode or diagnostics or not binary.is_file():
        raise RuntimeError(f'Build failed or diagnostics require review: {out / "build.log"}')
    proc=subprocess.run([str(wrapper),str(binary)],cwd=work,env=env,capture_output=True,text=True,timeout=300)
    (out/'run.log').write_text(proc.stdout+proc.stderr)
    marker=[line for line in proc.stdout.splitlines() if line.startswith('CACHE_PIPELINE_PASS ')]
    if proc.returncode or len(marker)!=1 or 'tests=14 ' not in marker[0] or 'demand_depth=2 ' not in marker[0]:
        raise RuntimeError(f'Cache verification failed: {out / "run.log"}')
    if any(sha(path)!=digest for path,digest in hashes.items()): raise RuntimeError('Input source changed')
    (out/'summary.json').write_text(json.dumps({'passed':True,'backend':'vcs','result':marker[0],
        'source_sha256':hashes,'binary_sha256':sha(binary),'build_diagnostics':diagnostics},indent=2)+'\n')
    print('CACHE_DIRECT_HIT_VCS_PASS',flush=True)


if __name__=='__main__':
    main()
