#!/usr/bin/env python3
"""Run the four-state INT16 split-accumulator check with VCS."""
import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode=True
ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT/'verif/vector/s16'))
from support import command,digest,hashes,output_directory,record_failures,write_json

RTL=ROOT/'rtl/npu/conv/vector/s16_dw_vector_accum_grouped.sv'
TEST=HERE/'tb_32bit_split.sv'
SIM_RUNNER=ROOT/'veri/sim/run_simv_lxc.sh'


@record_failures('failure.json','summary.json')
def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--vcs',default='vcs')
    parser.add_argument('--out',type=Path)
    parser.add_argument('--timeout',type=int,default=600)
    args=parser.parse_args(argv)
    vcs=shutil.which(args.vcs)
    if vcs is None:parser.error('VCS is unavailable')
    vcs=Path(vcs).resolve()
    out=output_directory(args.out,readonly=(HERE,RTL,TEST,SIM_RUNNER))
    inputs=hashes((Path(__file__),RTL,TEST,SIM_RUNNER,ROOT/'verif/vector/s16/support.py'))
    write_json(out/'inputs_before.json',inputs)
    command([vcs,'-full64','-sverilog','-timescale=1ns/1ps','-top','tb_32bit_split',
             '-o','simv',RTL,TEST],out/'compile.log',timeout=args.timeout)
    command([SIM_RUNNER,'./simv'],out/'run.log',timeout=args.timeout)
    output=(out/'run.log').read_text()
    if output.count('S16_ACCUM_32BIT_SPLIT_PASS')!=1:
        raise ValueError('VCS output did not contain exactly one completion record')
    final=hashes(Path(path) for path in inputs)
    write_json(out/'inputs_after.json',final)
    report={'passed':inputs==final,'run_performed':True,'simulator':'VCS',
            'vcs':str(vcs),'vcs_sha256':digest(vcs),'completion':'S16_ACCUM_32BIT_SPLIT_PASS'}
    write_json(out/'summary.json',report)
    if inputs!=final:raise ValueError('Verification inputs changed during execution')
    print(out)
    return 0


if __name__=='__main__':raise SystemExit(main())
