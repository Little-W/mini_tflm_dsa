#!/usr/bin/env python3
"""Verify per-layer shared-memory allocation and prepared RAW32 policies."""
from pathlib import Path
import argparse
import hashlib
import json
import shlex
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[2]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

def prepare_output(parser, requested):
    if requested is None:
        parent=resolve_build_directory(ROOT/'build/verification/capacity/memory_policy')
        parent.mkdir(parents=True,exist_ok=True)
        out=Path(tempfile.mkdtemp(prefix='run-',dir=parent))
    else:
        out=resolve_build_directory(requested)
        if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
            parser.error('--out must be an empty subdirectory of build')
        out.mkdir(parents=True,exist_ok=True)
    work=out/'work';work.mkdir()
    return out,work,tool_environment(out)

def source_dependencies(command,work,env):
    result=subprocess.run(command[:-2]+['-MM'],cwd=work,env=env,text=True,capture_output=True,check=True)
    sources=set()
    for line in result.stdout.replace('\\\n',' ').splitlines():
        _,separator,dependencies=line.partition(':')
        if not separator: raise RuntimeError('Invalid compiler dependency output')
        sources.update((work/Path(path)).resolve() for path in shlex.split(dependencies))
    return sources

def source_hashes(paths):
    return {str(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path):hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(paths)}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args();out,work,env=prepare_output(parser,args.out)
    results=[]
    commands=[]
    for name,pcr,nmsis in [('standalone',0,False),('standalone_pcr',1,False),('nmsis',0,True),('nmsis_pcr',1,True)]:
        nn=ROOT/'drivers/tflm/NMSIS/NN'
        source=nn/'Source/ExtraAccFunctions/dsa_accel.c' if nmsis else ROOT/'drivers/dsa_accel.c'
        include=nn/'Include' if nmsis else ROOT/'drivers'
        binary=out/name
        command=['gcc','-std=c11','-O2','-Wall','-Wextra','-Werror','-Wno-unused-function',
            '-fsanitize=undefined','-fno-sanitize-recover=all','-DDSA_MMIO_CUSTOM',
            '-DDSA_PS_COMPRESS=1','-DDSA_PS_POOL_BYTES=12288',f'-DDSA_PCR_ENGINE={pcr}',
            *(['-DNPU_CONFIG_NPU_AXI_DATA_WIDTH=64'] if pcr else []),
            '-I',str(include),'-I',str(ROOT/'drivers'),str(ROOT/'verif/capacity/test_memory_policy.c'),str(source),'-o',str(binary)]
        commands.append((name,binary,command))
    sources={Path(__file__).resolve(),ROOT/'veri/sim/build_paths.py'}
    for _,_,command in commands:
        sources.update(source_dependencies(command,work,env))
    before=source_hashes(sources)
    for name,binary,command in commands:
        compiled=subprocess.run(command,cwd=work,env=env,text=True,capture_output=True)
        (out/f'{name}.build.log').write_text(compiled.stdout+compiled.stderr)
        if compiled.returncode: raise RuntimeError(compiled.stderr)
        run=subprocess.run([str(binary)],cwd=work,env=env,text=True,capture_output=True,timeout=60)
        (out/f'{name}.log').write_text(run.stdout+run.stderr)
        print(name,run.stdout,end='',flush=True)
        if run.returncode: raise RuntimeError(run.stderr)
        results.append(dict(profile=name,passed=True,observations=run.stdout.splitlines()))
    if source_hashes(sources)!=before: raise RuntimeError('Source changed during verification')
    (out/'summary.json').write_text(json.dumps(dict(passed=True,profiles=results,source_sha256=before,
                                                    sources_unchanged=True),indent=2)+'\n')

if __name__=='__main__': main()
