#!/usr/bin/env python3
"""Verify DiP weight rotation, shadow preloading, and complete matrix products."""
from pathlib import Path
import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
sys.path.insert(0,str(ROOT/'scripts/rtl'))
from build_paths import resolve_build_directory, tool_environment
from source_files import input_files, with_dependencies


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--jobs',type=int,default=1)
    args=parser.parse_args()
    if args.jobs < 1: parser.error('--jobs must be positive')
    executable=shutil.which(args.verilator)
    if not executable: parser.error(f'Verilator not found: {args.verilator}')
    args.verilator=str(Path(executable).resolve())
    if args.out is None:
        parent=resolve_build_directory(ROOT/'build/verification/compute/dip_weights')
        parent.mkdir(parents=True,exist_ok=True)
        out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=parent))
    else:
        out=resolve_build_directory(args.out)
        if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
            parser.error('--out must be an empty subdirectory of build')
        out.mkdir(parents=True,exist_ok=True)
    env=tool_environment(out)
    sources=with_dependencies([HERE/'tb.sv',ROOT/'rtl/npu/loaders/kernel/kernel_loader_buffer.sv',
             ROOT/'rtl/common/memory/regfile.v',ROOT/'rtl/npu/compute/ws_systolic_cell.sv',
             ROOT/'rtl/npu/compute/ws_systolic_array.sv'],ROOT)
    sources.append(HERE/'main.cpp')
    recorded_sources=input_files([Path(__file__).resolve(),ROOT/'veri/sim/build_paths.py',
                                  ROOT/'scripts/rtl/source_files.py',*sources],ROOT)
    hashes={str(path.relative_to(ROOT)):digest(path) for path in recorded_sources}
    results=[]
    for size,width in ((3,8),(4,16),(16,8),(16,16)):
        directory=out/f'n{size}_s{width}';directory.mkdir()
        flags=f'-std=c++17 -O1 -fsanitize=undefined -fno-sanitize-recover=all -DTEST_SIZE={size} -DTEST_WEIGHT_WIDTH={width}'
        command=[args.verilator,'--cc','--exe','--build','-j',str(args.jobs),'--assert','-Wno-fatal',
                 '--top-module','dip_weight_tb','--Mdir',str(directory/'obj'),
                 f'-GSIZE={size}',f'-GWEIGHT_WIDTH={width}','-CFLAGS',flags,
                 '-LDFLAGS','-fsanitize=undefined','-MAKEFLAGS','OPT_FAST=-O1 OPT_SLOW=-O0 OPT_GLOBAL=-O0',
                 *map(str,sources)]
        with (directory/'build.log').open('w') as log:
            result=subprocess.run(command,cwd=directory,env=env,stdout=log,stderr=subprocess.STDOUT)
        if result.returncode: raise RuntimeError(f'Build failed: {directory}/build.log')
        binary=directory/'obj/Vdip_weight_tb'
        result=subprocess.run([str(binary)],cwd=directory,env=env,text=True,capture_output=True,timeout=60)
        (directory/'run.log').write_text(result.stdout+result.stderr)
        if result.returncode: raise RuntimeError(result.stderr or result.stdout)
        record=json.loads(result.stdout.strip().splitlines()[-1]);assert record['passed']
        record['binary_sha256']=digest(binary);record['compile_command']=command
        results.append(record);print(result.stdout,end='',flush=True)
    assert hashes=={str(path.relative_to(ROOT)):digest(path) for path in recorded_sources}
    (out/'summary.json').write_text(json.dumps(dict(passed=True,source_sha256=hashes,results=results),indent=2)+'\n')


if __name__=='__main__':
    main()
