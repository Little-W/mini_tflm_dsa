#!/usr/bin/env python3
"""Verify a selected INT16 write bridge and window error handling with Verilator."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
sys.dont_write_bytecode=True
from support import ROOT,HERE,command,digest,hashes,output_directory,record_failures,write_json
sys.path.insert(0,str(ROOT/'scripts/rtl'))
from source_files import input_files,with_dependencies

CASES={
    'bridge':('bridge_completion_tb','BRIDGE_COMPLETION_PASS normal=1 delayed_response=1 busy=1 backpressure=1 error=1 abort=1 repeat_abort=1 flush=1 flush_response=1 reset=1'),
    'window':('window_error_backpressure_tb','WINDOW_ERROR_BACKPRESSURE_PASS partial=1 no_last=1 stalled=1 error_windows=3 empty_error=1 drained=1 reset=1'),
    'arbiter':('bridge_arbiter_busy_tb','BRIDGE_ARBITER_BUSY_PASS clients=5 delayed_write_response=1'),
    'history':('bridge_history_four_state_tb','BRIDGE_HISTORY_TWO_STATE_PASS known=3'),
    'dma_clear':('dma_clear_four_state_tb','DMA_CLEAR_TWO_STATE_PASS known=2'),
}


@record_failures('failure.json','summary.json')
def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bridge-source',type=Path,required=True)
    parser.add_argument('--dma-source',type=Path)
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--case',nargs='+',choices=CASES,default=['bridge','window','arbiter'])
    parser.add_argument('--out',type=Path);args=parser.parse_args(argv)
    if len(set(args.case))!=len(args.case):parser.error('Duplicate cases')
    bridge=args.bridge_source.resolve()
    if not bridge.is_file():parser.error('Bridge source does not exist')
    dma=args.dma_source.resolve() if args.dma_source else None
    if 'dma_clear' in args.case and (dma is None or not dma.is_file()):parser.error('dma_clear requires --dma-source')
    tool=shutil.which(args.verilator)
    if tool is None:parser.error('Verilator is unavailable')
    tool=Path(tool).resolve();backend=tool.parent/'verilator_bin'
    out=output_directory(args.out,readonly=tuple(path for path in (bridge,dma) if path is not None));rows=[]
    version=subprocess.run([str(tool),'--version'],capture_output=True,text=True,check=True)
    if version.stderr:raise ValueError('Verilator version emitted diagnostics')
    write_json(out/'tools.json',{'frontend':str(tool),'frontend_sha256':digest(tool),
               'backend_sha256':digest(backend) if backend.is_file() else None,'version':version.stdout.strip()})
    for name in args.case:
        top,marker=CASES[name];folder=out/name;folder.mkdir()
        sources=[HERE/(top+'.sv')]
        if name in ('bridge','arbiter','history','dma_clear'):sources.extend((bridge,ROOT/'rtl/npu/conv/vector/s16_output_packer.sv'))
        else:sources.extend((ROOT/'rtl/npu/dma/window/conv_window_queue.sv',ROOT/'rtl/npu/dma/window/s16_window_coalesce.sv'))
        if name=='arbiter':sources.append(ROOT/'rtl/npu/dma/block/axi_block_dma_arbiter.sv')
        if name=='dma_clear':sources.extend((HERE/'bridge_arbiter_busy_tb.sv',dma,ROOT/'rtl/npu/dma/block/axi_block_dma_arbiter.sv'))
        sources=with_dependencies(sources,ROOT)
        inputs=input_files([*sources,Path(__file__),HERE/'support.py',ROOT/'scripts/rtl/source_files.py',tool,
                            *([backend] if backend.is_file() else [])],ROOT,[ROOT/'include',HERE])
        before=hashes(inputs);write_json(folder/'inputs_before.json',before)
        flags=['--binary','--timing','--assert','--timescale','1ns/1ps','--top-module',top,
               f'-I{ROOT / "include"}',f'-I{HERE}']
        audit_path={'arbiter':HERE/'reviewed_arbiter_busy.json',
                    'dma_clear':HERE/'reviewed_dma_clear.json'}.get(name)
        audit_before=digest(audit_path) if audit_path is not None and audit_path.is_file() else None
        reviewed=None
        if audit_before is not None:
            audit=json.loads(audit_path.read_text())
            identity=hashlib.sha256(json.dumps(before,sort_keys=True,separators=(',',':')).encode()).hexdigest()
            expected={'input_set_sha256':identity,'flags':flags,'frontend_sha256':digest(tool),
                      'backend_sha256':digest(backend) if backend.is_file() else None}
            if audit.get('configuration')==expected:
                reviewed={(item['message'],item['instance']) for item in audit['diagnostics']}
        row={'case':name,'passed':False,'run_performed':False}
        try:
            command([tool,*(['-Wno-fatal'] if reviewed is not None else []),*flags,
                     '--Mdir',folder/'obj',*sources],folder/'build.log',reviewed=reviewed)
            row['run_performed']=True
            command([folder/'obj'/('V'+top)],folder/'run.log')
            lines=(folder/'run.log').read_text().splitlines()[1:]
            if [line for line in lines if line.startswith(marker.split()[0])]!=[marker]:
                raise ValueError('Missing, altered or duplicate completion record')
            if name=='dma_clear' and lines.count('BRIDGE_ARBITER_BUSY_PASS clients=5 delayed_write_response=1')!=1:
                raise ValueError('DMA test did not complete all arbiter read clients')
            row['passed']=True
        finally:
            after=hashes(inputs);write_json(folder/'inputs_after.json',after)
            row['inputs_unchanged']=before==after
            row['audit_sha256']=audit_before
            row['audit_unchanged']=audit_before==(digest(audit_path) if audit_path is not None and audit_path.is_file() else None)
            row['passed'] &= row['inputs_unchanged'] and row['audit_unchanged']
            write_json(folder/'summary.json',row)
        if not row['passed']:raise ValueError('Verification failed: '+name)
        rows.append(row)
    write_json(out/'summary.json',{'passed':all(row['passed'] for row in rows),'tests':rows})
    print(out)
    return 0


if __name__=='__main__':raise SystemExit(main())
