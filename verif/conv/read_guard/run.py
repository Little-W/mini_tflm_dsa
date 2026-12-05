#!/usr/bin/env python3
"""Run the production read guard with an address-mapped AXI responder."""
import json
import runpy
from pathlib import Path
import shutil
import subprocess
import argparse
import sys
import tempfile

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[2]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out',type=Path,default=ROOT/'build/verification/conv/guard')
parser.add_argument('--verilator',default='verilator')
args=parser.parse_args()
try: base=resolve_build_directory(args.out)
except ValueError as error: parser.error(str(error))
try:
    base.mkdir(parents=True,exist_ok=False)
    RESULTS=base
except FileExistsError:
    if not base.is_dir(): parser.error(f'Output is not a directory: {base}')
    RESULTS=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base))
print('OUTPUT_DIRECTORY',RESULTS,flush=True)
env=tool_environment(RESULTS)
sim=shutil.which(args.verilator)
if not sim:
    status={'scope':'production conv_axi_read_guard standalone RTL','status':'FAIL','passed':False,
            'output_directory':str(RESULTS),'reason':'Verilator is required'}
    (RESULTS/'status.json').write_text(json.dumps(status,indent=2))
    (RESULTS/'summary.json').write_text(json.dumps(status,indent=2)+'\n')
    raise SystemExit('Verilator is required')
sim=str(Path(sim).resolve())
status={'scope':'production conv_axi_read_guard standalone RTL',
        'simulator':subprocess.check_output([sim,'--version'],cwd=RESULTS,env=env,text=True).strip(),
        'output_directory':str(RESULTS),'status':'FAIL'}
log=RESULTS/'guard.log'
build=RESULTS/'objects'
build.mkdir(parents=True,exist_ok=True)
sources=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies'](
    [ROOT/'rtl/npu/conv/axi_read/conv_axi_read_guard.sv',HERE/'tb_conv_axi_read_guard.sv'],ROOT)
command=[sim,'--binary','--timing','--assert','-DNPU_SIM_ASSERT','-Wall','-Wno-fatal',
         '--top-module','tb_conv_axi_read_guard','--Mdir',str(build),'-j','2',
         *map(str,sources)]
status['command']=command
try:
    with log.open('w') as stream:
        subprocess.run(command,cwd=build,env=env,stdout=stream,stderr=subprocess.STDOUT,check=True)
        subprocess.run([str(build/'Vtb_conv_axi_read_guard')],cwd=build,env=env,
                       stdout=stream,stderr=subprocess.STDOUT,check=True,timeout=60)
    text=log.read_text()
    warnings=[line for line in text.splitlines() if line.startswith('%Warning')]
    reviewed={'BLKSEQ','PROCASSINIT','UNUSEDSIGNAL','UNUSEDPARAM','SYNCASYNCNET'}
    unexpected=[line for line in warnings if line.split(':',1)[0].removeprefix('%Warning-') not in reviewed]
    if unexpected: raise RuntimeError(f'unreviewed lint diagnostics: {unexpected}')
    status['warnings']=warnings
    status['summary']=next(line for line in text.splitlines() if 'CONV_READ_GUARD_PASS' in line)
    status['status']='PASS'
except (OSError,RuntimeError,subprocess.SubprocessError,StopIteration) as exc:
    status['reason']=str(exc)
status['passed']=status['status']=='PASS'
(RESULTS/'status.json').write_text(json.dumps(status,indent=2))
(RESULTS/'summary.json').write_text(json.dumps(status,indent=2)+'\n')
print(json.dumps(status,indent=2))
raise SystemExit(0 if status['status']=='PASS' else 1)
