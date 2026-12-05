#!/usr/bin/env python3
"""Verify adjacent exact-range AXI spans with response-edge descriptor handoff."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--jobs',type=int,default=2)
    parser.add_argument('--out',type=Path,default=ROOT/'build/conv_span_handoff')
    parser.add_argument('--source-root',type=Path,default=ROOT,
                        help='包含待验证 RTL 的独立源码目录')
    args=parser.parse_args()
    paths=runpy.run_path(str(ROOT/'veri/sim/build_paths.py'))
    try:base=paths['resolve_build_directory'](args.out)
    except ValueError as error:parser.error(str(error))
    executable=shutil.which(args.verilator)
    if not executable:parser.error(f'Verilator not found: {args.verilator}')
    args.verilator=str(Path(executable).resolve())
    try:base.mkdir(parents=True,exist_ok=False);out=base
    except FileExistsError:
        if not base.is_dir():parser.error(f'Output is not a directory: {base}')
        out=paths['resolve_build_directory'](tempfile.mkdtemp(prefix='run-',dir=base))
    environment=paths['tool_environment'](out)
    print('OUTPUT_DIRECTORY',out,flush=True)
    source_root=args.source_root.resolve()
    dependency_script=ROOT/'scripts/rtl/source_files.py'
    dependencies=runpy.run_path(str(dependency_script))
    span_rtl=dependencies['with_dependencies']([source_root/'rtl/npu/conv/axi_read/conv_axi_span_reader.sv'],source_root)
    mux_rtl=dependencies['with_dependencies']([source_root/'rtl/npu/conv/axi_read/conv_axi_read_mux.sv'],source_root)
    sources=list(dict.fromkeys([*dependencies['input_files'](span_rtl,source_root),
             *dependencies['input_files'](mux_rtl,source_root),HERE/'main.cpp',HERE/'read_mux.cpp',
             Path(__file__).resolve(),dependency_script,ROOT/'veri/sim/build_paths.py']))
    def source_name(path):
        return str(path.relative_to(ROOT)) if path.is_relative_to(ROOT) else str(path)
    before={source_name(path):digest(path) for path in sources}
    build=[args.verilator,'--cc','--exe','--build','--assert','-DCONV_ASSERT','-Wno-fatal',
           '--top-module','conv_axi_span_reader','--Mdir',out/'obj','-j',args.jobs,
           '-CFLAGS','-std=c++17',*span_rtl,HERE/'main.cpp']
    with (out/'build.log').open('w') as log:
        subprocess.run(list(map(str,build)),cwd=out,env=environment,stdout=log,stderr=subprocess.STDOUT,check=True)
    binary=out/'obj/Vconv_axi_span_reader'
    with (out/'run.log').open('w') as log:
        subprocess.run([str(binary)],cwd=out,env=environment,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=120)
    text=(out/'run.log').read_text();print(text)
    match=re.search(r'SPAN_HANDOFF_PASS cases=(\d+) spans=(\d+) handoffs=(\d+) bytes=(\d+) errors=(\d+)',text)
    if not match or match.groups()[:3]!=('4','452','448'):
        raise RuntimeError('Incomplete span handoff result')
    mux_build=[args.verilator,'--cc','--exe','--build','--assert','-Wno-fatal',
               '--top-module','conv_axi_read_mux','--Mdir',out/'mux_obj','-j',args.jobs,
               '-CFLAGS','-std=c++17',*mux_rtl,HERE/'read_mux.cpp']
    with (out/'mux_build.log').open('w') as log:
        subprocess.run(list(map(str,mux_build)),cwd=out,env=environment,stdout=log,stderr=subprocess.STDOUT,check=True)
    mux_binary=out/'mux_obj/Vconv_axi_read_mux'
    with (out/'mux_run.log').open('w') as log:
        subprocess.run([str(mux_binary)],cwd=out,env=environment,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=120)
    mux_text=(out/'mux_run.log').read_text();print(mux_text)
    mux_match=re.search(r'READ_MUX_PASS cases=(\d+) bursts=(\d+) handoffs=(\d+) owner_changes=(\d+) stalled_retirements=(\d+) errors=(\d+)',mux_text)
    if not mux_match or mux_match.groups()[:2]!=('6','768'):
        raise RuntimeError('Incomplete read mux result')
    if before!={source_name(path):digest(path) for path in sources}:
        raise RuntimeError('Sources changed during verification')
    (out/'summary.json').write_text(json.dumps({'passed':True,'source_sha256':before,
        'cases':10,'span':{'cases':4,'spans':452,'handoffs':448,'bytes':int(match[4]),'errors':int(match[5]),
                          'binary_sha256':digest(binary),'build_command':list(map(str,build)),
                          'run_log_sha256':digest(out/'run.log'),'result':text.strip()},
        'read_mux':{'cases':6,'bursts':768,'handoffs':int(mux_match[3]),
                    'owner_changes':int(mux_match[4]),'stalled_retirements':int(mux_match[5]),
                    'errors':int(mux_match[6]),'binary_sha256':digest(mux_binary),
                    'build_command':list(map(str,mux_build)),
                    'run_log_sha256':digest(out/'mux_run.log'),'result':mux_text.strip()}},indent=2)+'\n')


if __name__=='__main__':
    main()
