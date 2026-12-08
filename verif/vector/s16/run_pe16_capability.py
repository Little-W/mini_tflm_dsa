#!/usr/bin/env python3
"""Check the current PE8 and PE16 INT16 configuration qualification."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
sys.dont_write_bytecode=True
from support import ROOT,HERE,command,digest,hashes,output_directory,record_failures,write_json
sys.path.insert(0,str(ROOT/'scripts/rtl'))
from source_files import input_files,with_dependencies


@record_failures('failure.json','summary.json')
def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root',type=Path,default=ROOT)
    parser.add_argument('--verilator',default='verilator');parser.add_argument('--out',type=Path)
    args=parser.parse_args(argv)
    root=args.source_root.resolve()
    tool=shutil.which(args.verilator)
    if not root.is_dir() or tool is None:parser.error('Source root or Verilator unavailable')
    tool=Path(tool).resolve();backend=tool.parent/'verilator_bin'
    sources=with_dependencies([HERE/'s16_pe16_capability_tb.sv',root/'rtl/npu/conv/vector/vector_config_check.sv',
                               root/'rtl/npu/conv/vector/s16_spatial_qualification.sv'],root)
    inputs=input_files([*sources,Path(__file__),HERE/'support.py',ROOT/'scripts/rtl/source_files.py',tool,
                        *([backend] if backend.is_file() else [])],root,[root/'include',HERE])
    out=output_directory(args.out,readonly=([root] if root!=ROOT else []))
    before=hashes(inputs);write_json(out/'inputs_before.json',before)
    version=subprocess.run([str(tool),'--version'],capture_output=True,text=True,check=True)
    if version.stderr:raise ValueError('Verilator version emitted diagnostics')
    write_json(out/'tools.json',{'frontend':str(tool),'frontend_sha256':digest(tool),
               'backend_sha256':digest(backend) if backend.is_file() else None,'version':version.stdout.strip()})
    result={'passed':False,'source_root':str(root),'run_performed':False}
    try:
        command([tool,'--binary','--timing','--assert','--timescale','1ns/1ps','--top-module','s16_pe16_capability_tb',
                 '--Mdir',out/'obj',f'-I{root / "include"}',*sources],out/'build.log')
        result['run_performed']=True
        command([out/'obj/Vs16_pe16_capability_tb'],out/'run.log')
        expected='S16_PE16_CAPABILITY_PASS spatial_rejected=3 s8_accepted=1 linear_config_accepted=1 checks=5'
        if (out/'run.log').read_text().splitlines().count(expected)!=1:raise ValueError('Missing or duplicate completion record')
        result['passed']=True
    finally:
        after=hashes(inputs);write_json(out/'inputs_after.json',after)
        result['inputs_unchanged']=before==after;result['passed'] &= result['inputs_unchanged']
        write_json(out/'summary.json',result)
    if not result['passed']:raise ValueError('Verification did not pass')
    print(out)
    return 0


if __name__=='__main__':raise SystemExit(main())
