#!/usr/bin/env python3
"""Compare an isolated frame-capacity candidate with the current frame store."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
SUPPORT=('prepare.py','prepare_parameters.py','prepare_extended.py','concurrent.cpp',
         'run_extended.sh','run_tests.sh','check_four_state_model.py')
def digest(path):return hashlib.sha256(path.read_bytes()).hexdigest()

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--candidate',required=True,type=Path,help='RTL module ps_frame_store_candidate')
    parser.add_argument('--out',required=True,type=Path,help='new directory under build/')
    parser.add_argument('--verilator',default='verilator')
    args=parser.parse_args()
    candidate=args.candidate.resolve()
    out=args.out.resolve()
    if not candidate.is_file():parser.error('candidate must be a regular file')
    if not out.is_relative_to((ROOT/'build').resolve()) or out==(ROOT/'build').resolve():
        parser.error('output must be a subdirectory of build/')
    if out.exists():parser.error('output directory must not already exist')
    verilator=shutil.which(args.verilator)
    if not verilator:parser.error('Verilator executable not found')
    out.mkdir(parents=True)
    for name in SUPPORT:shutil.copy2(HERE/name,out/name)
    shutil.copy2(candidate,out/'candidate.sv')
    env=os.environ.copy()
    env.update(PS_CAPACITY_ROOT=str(ROOT),PS_CAPACITY_WORK=str(out),
               PS_CAPACITY_VERILATOR=str(Path(verilator).resolve()),
               TMPDIR=str(out),TMP=str(out),TEMP=str(out))
    for name in ('prepare.py','prepare_parameters.py','prepare_extended.py'):
        subprocess.run([sys.executable,'-B',str(out/name)],cwd=out,env=env,check=True)
    inputs={candidate,ROOT/'rtl/npu/ps_compact/ps_frame_store.sv',Path(__file__).resolve(),
            ROOT/'scripts/rtl/source_files.py',Path(verilator).resolve()}
    inputs.update(HERE/name for name in SUPPORT)
    inputs.update(ROOT/'verif/ps/raw_store'/name for name in ('tb.sv','main.cpp'))
    for name in ('sources.txt','sources_nonpower.txt','extended_sources.txt',
                 'production_sources.txt','production_large_sources.txt'):
        inputs.update(Path(line) for line in (out/name).read_text().splitlines())
    before={str(path):digest(path) for path in sorted(inputs)}
    (out/'inputs_before.json').write_text(json.dumps(before,indent=2)+'\n')
    with (out/'model.log').open('w') as log:
        model=subprocess.run([sys.executable,'-B',str(out/'check_four_state_model.py')],
                             cwd=out,env=env,stdout=log,stderr=subprocess.STDOUT)
    with (out/'run.log').open('w') as log:
        tests=subprocess.run(['bash',str(out/'run_tests.sh')],cwd=out,env=env,
                             stdout=log,stderr=subprocess.STDOUT)
    after={str(path):digest(path) if path.is_file() else None for path in sorted(inputs)}
    (out/'inputs_after.json').write_text(json.dumps(after,indent=2)+'\n')
    summary={'passed':model.returncode==0 and tests.returncode==0 and before==after,
             'four_state_model_returncode':model.returncode,'verilator_returncode':tests.returncode,
             'inputs_unchanged':before==after,'input_count':len(before),
             'candidate_sha256':digest(candidate),'verilator':env['PS_CAPACITY_VERILATOR'],
             'four_state_rtl_simulation':False,'output_directory':str(out)}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print(json.dumps(summary),flush=True)
    return 0 if summary['passed'] else 1
if __name__=='__main__':raise SystemExit(main())
