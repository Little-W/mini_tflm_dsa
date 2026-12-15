#!/usr/bin/env python3
"""Exercise shared IA/PS allocation registers with actual AXI-Lite transactions."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT=Path(__file__).resolve().parents[2]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output
from diagnostic_review import check as check_diagnostics, tool_environment as verilator_environment, tool_identity, verify_tool


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    executable=shutil.which(args.verilator)
    if not executable:parser.error('Verilator not found')
    executable=str(Path(executable).resolve())
    out,work,env=prepare_output(parser,args.out,'shared_bank_registers')
    env=verilator_environment(env)
    version=subprocess.check_output([executable,'--version'],cwd=work,env=env,text=True).strip()
    tool=tool_identity(executable,version)
    sources=[ROOT/'rtl/npu/conv/im2col/conv_im2col_pkg.sv',ROOT/'rtl/axi_top/npu_axil_reg_if.sv',
             ROOT/'verif/capacity/cases/capacity/tb_shared_bank_registers.sv']
    dependencies=sources+[Path(__file__).resolve(),ROOT/'verif/capacity/diagnostic_review.py',
                          ROOT/'verif/conv/frontend/tools/diagnostics.py',ROOT/'verif/capacity/reviewed_diagnostics.json',
                          ROOT/'verif/capacity/capacity_test_paths.py',ROOT/'veri/sim/build_paths.py']
    before={str(p.relative_to(ROOT)):sha(p) for p in dependencies}
    command=[executable,'--binary','--timing','--assert','--top-module','tb_shared_bank_registers',
             '-Wall','-Wno-fatal','--Mdir',str(out/'obj'),'-j','1',
             '--output-groups','0','--output-split','10000','--output-split-cfuncs','1000',
             '-CFLAGS','-std=c++20 -O0 -fsanitize=undefined -fno-sanitize-recover=all',
             '-MAKEFLAGS','OPT_FAST=-O0 OPT_SLOW=-O0',
             '-LDFLAGS','-fsanitize=undefined',*map(str,sources)]
    start=time.monotonic()
    with (out/'build.log').open('w') as log:
        status=subprocess.run(command,cwd=work,env=env,stdout=log,stderr=subprocess.STDOUT)
    if status.returncode:
        raise RuntimeError((out/'build.log').read_text()[-8000:])
    scope_inputs={name:value for name,value in before.items() if name!='verif/capacity/reviewed_diagnostics.json'}
    diagnostics=check_diagnostics(out/'build.log',command,tool,scope_inputs,'tb_shared_bank_registers',out)
    binary=out/'obj/Vtb_shared_bank_registers'
    run=subprocess.run([str(binary)],cwd=work,env=env,capture_output=True,text=True,timeout=30)
    (out/'run.log').write_text(run.stdout+run.stderr)
    if run.returncode:
        raise RuntimeError(run.stdout+run.stderr)
    result=[json.loads(s) for s in run.stdout.splitlines() if s.startswith('{"passed":')]
    if len(result)!=1 or not result[0]['passed']:
        raise RuntimeError('Missing successful register result')
    after={str(p.relative_to(ROOT)):sha(p) for p in dependencies}
    if before!=after:
        raise RuntimeError('Register sources changed during testing')
    verify_tool(tool)
    report=dict(**result[0],source_sha256=before,sources_unchanged=True,
        compile_command=command,run_command=[str(binary)],binary_sha256=sha(binary),
        undefined_behavior_sanitizer=True,diagnostics=diagnostics,elapsed_seconds=time.monotonic()-start)
    (out/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({k:report[k] for k in ('passed','profiles','register_reads','register_writes',
                                          'rejected_writes','checks','elapsed_seconds')}))


if __name__=='__main__':
    main()
