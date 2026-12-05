#!/usr/bin/env python3
"""Reproduce the actual frontend/adapter/cache parameter and protocol regression."""
from concurrent.futures import ThreadPoolExecutor
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = ROOT.parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(REPO_ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
OUTPUT=REPO_ROOT/'build/verification/conv/frontend'
CONFIGS = [
    (4,128,2,16,False), (8,128,2,16,False), (16,128,2,16,False),
    (4,128,2,16,True), (4,2,1,8,False), (8,2,2,32,False),
    (16,2,1,32,True), (16,2,2,256,False),
]


def run(config, simulator):
    size,sets,ways,line,path = config
    name=f'rtl_s{size}_sets{sets}_ways{ways}_line{line}'+('_path' if path else '')
    name+='_bus32_lanes2_pf0_win0'
    case=OUTPUT/name
    case.mkdir(parents=True,exist_ok=False)
    args=[sys.executable,str(ROOT/'tools/run_rtl.py'),'--verilator',simulator,'--out',str(case),'--size',str(size),'--cache-sets',str(sets),
          '--cache-ways',str(ways),'--line-bytes',str(line)]+(['--tile-path'] if path else [])
    with (case/'driver.log').open('w') as stream:
        process=subprocess.run(args,cwd=case,env=tool_environment(case),stdout=stream,stderr=subprocess.STDOUT)
    status_path=case/f'{name}_status.json'
    if process.returncode or not status_path.exists():
        return {'config':config,'status':'FAIL','driver_log':str(case/'driver.log')}
    status=json.loads(status_path.read_text())
    output=Path(status['log']).read_text()
    status['summary']=next(line for line in output.splitlines() if 'RTL_FRONTEND_PASS' in line)
    return status


def main():
    global OUTPUT
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,default=OUTPUT)
    parser.add_argument('--verilator',default='verilator')
    args=parser.parse_args()
    try: base=resolve_build_directory(args.out)
    except ValueError as error: parser.error(str(error))
    try:
        base.mkdir(parents=True, exist_ok=False)
        OUTPUT=base
    except FileExistsError:
        if not base.is_dir(): parser.error(f'Output is not a directory: {base}')
        OUTPUT=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base))
    print('OUTPUT_DIRECTORY',OUTPUT,flush=True)
    simulator=shutil.which(args.verilator)
    if not simulator:
        report={'scope':'standalone frontend, tile adapter, exact AXI span, and control RTL; not original NPU end-to-end',
                'status':'FAIL','passed':False,'output_directory':str(OUTPUT),'reason':'Verilator is required','runs':[]}
        (OUTPUT/'frontend_rtl_suite_status.json').write_text(json.dumps(report,indent=2))
        (OUTPUT/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
        raise SystemExit('Verilator is required')
    simulator=str(Path(simulator).resolve())
    version=subprocess.check_output([simulator,'--version'],cwd=OUTPUT,env=tool_environment(OUTPUT),text=True).strip()
    with ThreadPoolExecutor(max_workers=1) as executor:
        statuses=list(executor.map(lambda config: run(config,simulator),CONFIGS))
    directed=OUTPUT/'directed'
    directed.mkdir(exist_ok=False)
    directed_output=directed/'artifacts'
    with (directed/'driver.log').open('w') as stream:
        process=subprocess.run([sys.executable,str(ROOT/'tools/run_directed_rtl.py'),'--verilator',simulator,'--out',str(directed_output)],cwd=directed,env=tool_environment(directed),
                               stdout=stream,stderr=subprocess.STDOUT)
    for test in ['span','control']:
        path=directed_output/f'rtl_{test}_status.json'
        statuses.append(json.loads(path.read_text()) if path.exists() else {'test':test,'status':'FAIL'})
    passed=process.returncode==0 and all(item['status']=='PASS' for item in statuses)
    report={'scope':'standalone frontend, tile adapter, exact AXI span, and control RTL; not original NPU end-to-end',
            'status':'PASS' if passed else 'FAIL','passed':passed,'output_directory':str(OUTPUT),
            'simulator_version':version,'runs':statuses}
    (OUTPUT/'frontend_rtl_suite_status.json').write_text(json.dumps(report,indent=2))
    (OUTPUT/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
    for item in statuses: print(item.get('summary',item),flush=True)
    print(report['status'],version)
    return 0 if passed else 1


if __name__=='__main__': raise SystemExit(main())
