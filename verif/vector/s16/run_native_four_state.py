#!/usr/bin/env python3
"""Run four-state INT16 candidate checks with an explicitly selected native VCS."""
import argparse
from pathlib import Path
import re
import sys
sys.dont_write_bytecode=True
from support import ROOT,HERE,command,digest,hashes,output_directory,record_failures,write_json
sys.path.insert(0,str(ROOT/'scripts/rtl'))
from source_files import input_files,with_dependencies

CASES={
    'bridge':('bridge_history_four_state_tb','BRIDGE_HISTORY_FOUR_STATE_PASS known=3 unknown=9'),
    'dma':('dma_clear_four_state_tb','DMA_CLEAR_FOUR_STATE_PASS known=2 unknown=3'),
}


def native_executable(path):
    path=Path(path)
    if not path.is_absolute() or not path.is_file():raise ValueError('Native VCS must be an existing absolute path')
    with path.open('rb') as stream:
        if stream.read(4)!=b'\x7fELF':raise ValueError('Native VCS must be an ELF executable; wrappers are not permitted')
    return path.resolve()


def check_diagnostics(log):
    for number,line in enumerate(log.read_text(errors='replace').splitlines()[1:],2):
        if re.search(r'\b(?:warning|error|fatal)\b',line,re.I):
            raise ValueError(f'Unreviewed diagnostic {log}:{number}: {line}')


@record_failures('failure.json','summary.json')
def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--vcs',type=Path,required=True)
    parser.add_argument('--bridge-source',type=Path,required=True)
    parser.add_argument('--dma-source',type=Path,required=True)
    parser.add_argument('--case',nargs='+',choices=CASES,default=list(CASES))
    parser.add_argument('--out',type=Path);args=parser.parse_args(argv)
    if len(set(args.case))!=len(args.case):parser.error('Duplicate cases')
    try:tool=native_executable(args.vcs)
    except ValueError as error:parser.error(str(error))
    bridge=args.bridge_source.resolve();dma=args.dma_source.resolve()
    if not bridge.is_file() or not dma.is_file():parser.error('Both candidate sources must exist')
    out=output_directory(args.out,readonly=(bridge,dma));rows=[]
    for name in args.case:
        top,marker=CASES[name];folder=out/name;folder.mkdir()
        sources=[HERE/(top+'.sv'),bridge,ROOT/'rtl/npu/conv/vector/s16_output_packer.sv']
        if name=='dma':sources.extend((HERE/'bridge_arbiter_busy_tb.sv',dma,ROOT/'rtl/npu/dma/block/axi_block_dma_arbiter.sv'))
        sources=with_dependencies(sources,ROOT)
        inputs=input_files([*sources,Path(__file__),HERE/'support.py',ROOT/'scripts/rtl/source_files.py',tool],ROOT,[ROOT/'include',HERE])
        before=hashes(inputs);write_json(folder/'inputs_before.json',before)
        row={'case':name,'passed':False,'run_performed':False,'four_state':True,'vcs_sha256':digest(tool)}
        try:
            command([tool,'-full64','-sverilog','-timescale=1ns/1ps','+define+FOUR_STATE_TEST',
                     '-top',top,'-Mdir='+str(folder/'csrc'),'-o',folder/'simv',
                     '+incdir+'+str(ROOT/'include'),'+incdir+'+str(HERE),*sources],folder/'build.log')
            check_diagnostics(folder/'build.log')
            row['run_performed']=True
            command([folder/'simv'],folder/'run.log');check_diagnostics(folder/'run.log')
            found=[line for line in (folder/'run.log').read_text().splitlines() if line.startswith(marker.split()[0])]
            if found!=[marker]:raise ValueError('Missing or duplicate four-state completion record')
            if name=='dma' and (folder/'run.log').read_text().splitlines().count('BRIDGE_ARBITER_BUSY_PASS clients=5 delayed_write_response=1')!=1:
                raise ValueError('DMA test did not complete all arbiter read clients')
            row['passed']=True
        finally:
            after=hashes(inputs);write_json(folder/'inputs_after.json',after)
            row['inputs_unchanged']=before==after;row['passed'] &= row['inputs_unchanged']
            write_json(folder/'summary.json',row)
        if not row['passed']:raise ValueError('Verification failed: '+name)
        rows.append(row)
    write_json(out/'summary.json',{'passed':all(row['passed'] for row in rows),'tests':rows})
    print(out)
    return 0


if __name__=='__main__':raise SystemExit(main())
