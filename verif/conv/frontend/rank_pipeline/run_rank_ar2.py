#!/usr/bin/env python3
"""复用已验证的独立仿真程序，测试读地址间隔为二的卷积任务。"""
import argparse
import ast
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run',type=Path,required=True)
    parser.add_argument('--case-dir',type=Path)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    run=args.run.resolve(strict=True)
    original=run/'conv/cases/common_conv3x3_s2_96_c3_o8'
    case=args.case_dir.resolve(strict=True) if args.case_dir else original
    source_log=original/'run.log'
    result_path=case/('case.json' if args.case_dir else 'result.json')
    result=json.loads(result_path.read_text())
    if not args.case_dir and not result['passed']: raise RuntimeError('Input run did not pass')
    for name in ('config.mem','init.mem','golden.mem'):
        if sha(case/name)!=result['files'][name]: raise RuntimeError(f'Workload file changed: {name}')
    first=source_log.read_text().splitlines()[0]
    if not first.startswith('COMMAND: '): raise RuntimeError('Input command is missing')
    command=ast.literal_eval(first.removeprefix('COMMAND: '))
    if command.count('+AR_MIN_INTERVAL=1')!=1: raise RuntimeError('Unexpected source interval')
    if len([x for x in command if x.startswith('+OUTPUT_DUMP=')])!=1:
        raise RuntimeError('Unexpected output command')
    out,work,env=prepare_output(parser,args.out,'rank_benchmark_ar2',group='conv')
    output=out/'canonical_output.bin'
    replacements={'CONFIG':'config.mem','INIT':'init.mem','GOLDEN':'golden.mem'}
    command=['+AR_MIN_INTERVAL=2' if x=='+AR_MIN_INTERVAL=1' else
             '+OUTPUT_DUMP='+str(output) if x.startswith('+OUTPUT_DUMP=') else
             next(('+'+key+'='+str(case/name) for key,name in replacements.items()
                   if x.startswith('+'+key+'=')),x) for x in command]
    tracked=[Path(command[0]),case/'config.mem',case/'init.mem',case/'golden.mem',
             result_path,run/'sim/build.json',Path(__file__).resolve()]
    hashes={str(path):sha(path) for path in tracked}
    with (out/'run.log').open('w') as log:
        log.write('COMMAND: '+repr(command)+'\n');log.flush()
        proc=subprocess.run(command,cwd=work,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=900)
    text=(out/'run.log').read_text(errors='replace')
    passes=[line for line in text.splitlines() if line.startswith('COMMON_OPERATOR_PASS ')]
    intervals=[line for line in text.splitlines() if line.startswith('COMMON_AR_INTERVAL ')]
    profiles=[line for line in text.splitlines() if line.startswith('CONV_FRONTEND_PROFILE ')]
    if proc.returncode or len(passes)!=1 or len(intervals)!=1 or 'required=2' not in intervals[0] or len(profiles)!=1:
        raise RuntimeError(f'AR interval two simulation failed: {out / "run.log"}')
    if not output.is_file() or sha(output)!=result['output_sha256']:
        raise RuntimeError('Output differs from validated reference')
    if any(sha(path)!=value for path,value in hashes.items()):
        raise RuntimeError('Simulation input changed')
    (out/'summary.json').write_text(json.dumps({'passed':True,'measurement':passes[0],
        'frontend_profile':profiles[0],'interval':intervals[0],'output_sha256':sha(output),
        'input_sha256':hashes},indent=2)+'\n')
    print('RANK_BENCHMARK_AR2_PASS',flush=True)


if __name__=='__main__':
    main()
