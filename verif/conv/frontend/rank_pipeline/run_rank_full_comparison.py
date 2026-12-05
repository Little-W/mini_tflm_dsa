#!/usr/bin/env python3
"""使用两份已构建的仿真程序核对全部卷积任务。"""
import argparse
import ast
import csv
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def profile(text,prefix,required=True):
    lines=[line for line in text.splitlines() if line.startswith(prefix+' ')]
    if not lines and not required: return None
    if len(lines)!=1: raise RuntimeError(f'Invalid profile: {prefix}')
    return {key:int(value) for key,value in re.findall(r'(\w+)=(\d+)',lines[0])}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference',type=Path,required=True)
    parser.add_argument('--candidate',type=Path,required=True)
    parser.add_argument('--interval1',type=Path,required=True)
    parser.add_argument('--interval2',type=Path,required=True)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    ref,cand=(path.resolve(strict=True) for path in (args.reference,args.candidate))
    manifest=json.loads(args.manifest.resolve(strict=True).read_text())
    roots=[Path(manifest.get('baseline',manifest.get('reference'))),Path(manifest['candidate'])]
    reference_hashes=manifest.get('baseline_files_sha256',manifest.get('reference_files_sha256'))
    if reference_hashes is None: raise RuntimeError('Reference source manifest is missing')
    for name,digest in reference_hashes.items():
        if sha(roots[0]/name)!=digest: raise RuntimeError(f'Reference source changed: {name}')
        if sha(roots[1]/name)!=manifest['candidate_modified_sha256'].get(name,digest):
            raise RuntimeError(f'Candidate source changed: {name}')
    builds=[json.loads((run/'sim/build.json').read_text()) for run in (ref,cand)]
    if not all(x['returncode']==0 and x['sources_unchanged_during_build'] for x in builds):
        raise RuntimeError('Simulator build did not pass')
    if builds[0]['profile']!=builds[1]['profile']: raise RuntimeError('Hardware profiles differ')
    expected_profile={'vector_pe_count':16,'quantization_lanes':16,'window_lanes':16,
                      'shared_quant_enable':1,'shared_bank_count':9,'im2col_cache_bytes':65536,'cache_line_bytes':128}
    if any(builds[0]['profile'].get(k)!=v for k,v in expected_profile.items()):
        raise RuntimeError('Hardware profile differs from the requested values')
    commands=[]
    for run in (ref,cand):
        log=run/'conv/cases/common_conv3x3_s2_96_c3_o8/run.log'
        first=log.read_text().splitlines()[0]
        if not first.startswith('COMMAND: '): raise RuntimeError('Original run command missing')
        command=ast.literal_eval(first.removeprefix('COMMAND: '))
        if not Path(command[0]).is_file(): raise RuntimeError('Simulator binary missing')
        commands.append(command)
    history_path=ROOT/'build/verification/performance_s16accum32/historical_comparison.csv'
    with history_path.open(newline='') as f:
        history={Path(row['candidate_case_dir']).name:row for row in csv.DictReader(f) if row['kind']=='conv'}
    cases=[]
    for interval,prepared in ((1,args.interval1.resolve(strict=True)),(2,args.interval2.resolve(strict=True))):
        paths=sorted(path for path in (prepared/'conv/cases').iterdir() if path.is_dir())
        if len(paths)!=(11 if interval==1 else 3): raise RuntimeError('Unexpected workload count')
        cases += [(interval,path) for path in paths]
    out,work,env=prepare_output(parser,args.out,'rank_benchmark_full',group='conv')
    binaries={str(Path(cmd[0])):sha(cmd[0]) for cmd in commands}
    entries=[]
    for interval,case in cases:
        record=json.loads((case/'case.json').read_text())
        if case.name not in history: raise RuntimeError(f'Historical case missing: {case.name}')
        previous=history[case.name]
        for filename in ('config.mem','init.mem','golden.mem'):
            if sha(case/filename)!=record['files'][filename]: raise RuntimeError(f'Workload changed: {case/filename}')
        if record['output_sha256']!=previous['candidate_output_sha256']:
            raise RuntimeError(f'Historical output mismatch: {case.name}')
        input_hashes={str(case/name):sha(case/name) for name in ('config.mem','init.mem','golden.mem','case.json')}
        values=[]
        for label,original in zip(('reference','candidate'),commands):
            target=out/str(interval)/case.name/label;target.mkdir(parents=True)
            output=target/'memory.bin'
            replacements={'CONFIG':str(case/'config.mem'),'INIT':str(case/'init.mem'),
                           'GOLDEN':str(case/'golden.mem'),'OUTPUT_DUMP':str(output),
                           'OUTPUT_BASE':'0',
                           'OUTPUT_BYTES':str(524288*4),'AR_MIN_INTERVAL':str(interval)}
            command=[next(('+'+key+'='+value for key,value in replacements.items()
                           if arg.startswith('+'+key+'=')),arg) for arg in original]
            with (target/'run.log').open('w') as log:
                log.write('COMMAND: '+repr(command)+'\n');log.flush()
                proc=subprocess.run(command,cwd=work,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=900)
            text=(target/'run.log').read_text(errors='replace')
            if proc.returncode: raise RuntimeError(f'Simulation failed: {target / "run.log"}')
            measured=profile(text,'COMMON_OPERATOR_PASS')
            timing=profile(text,'COMMON_AR_INTERVAL')
            if timing['required']!=interval or (timing['accepted']>1 and timing['minimum']<interval):
                raise RuntimeError(f'Address interval mismatch: {target}')
            if not output.is_file(): raise RuntimeError(f'Memory dump missing: {target}')
            memory=output.read_bytes()
            start=record['addresses']['c']; end=start+record['output_elements']
            if len(memory)!=524288*4 or hashlib.sha256(memory[start:end]).hexdigest()!=record['output_sha256']:
                raise RuntimeError(f'Output mismatch: {target}')
            values.append({'cycles':measured['cycles'],'measurement':measured,
                           'frontend':profile(text,'CONV_FRONTEND_PROFILE'),
                           'vector':profile(text,'VECTOR_DW_PROFILE',required=False),
                           'output_sha256':hashlib.sha256(memory[start:end]).hexdigest(),
                           'memory_sha256':hashlib.sha256(memory).hexdigest(),'run_log':str(target/'run.log')})
        if values[0]['memory_sha256']!=values[1]['memory_sha256']:
            raise RuntimeError(f'Full memory mismatch: {case.name}')
        if any(sha(path)!=digest for path,digest in input_hashes.items()):
            raise RuntimeError('Workload inputs changed')
        best=int(previous['historical_best_cycles'])
        entry={'case':case.name,'ar_min_interval':interval,'reference':values[0],'candidate':values[1],
               'cycle_change':values[1]['cycles']-values[0]['cycles'],
               'historical_best_cycles':best,'candidate_vs_historical_best_percent':
                   (values[1]['cycles']-best)*100.0/best,
               'greater_than_five_percent':values[1]['cycles']>best*1.05,'input_sha256':input_hashes}
        entries.append(entry)
        print(case.name,values[0]['cycles'],values[1]['cycles'],entry['cycle_change'],flush=True)
    if any(sha(path)!=value for path,value in binaries.items()): raise RuntimeError('Simulator binary changed')
    for name,digest in reference_hashes.items():
        if sha(roots[0]/name)!=digest or sha(roots[1]/name)!=manifest['candidate_modified_sha256'].get(name,digest):
            raise RuntimeError(f'Source changed during simulation: {name}')
    summary={'passed':True,'case_count':len(entries),'profile':builds[0]['profile'],'cases':entries,
             'repo_manifest_sha256':sha(args.manifest),'reference_build_sha256':sha(ref/'sim/build.json'),
             'candidate_build_sha256':sha(cand/'sim/build.json'),'binary_sha256':binaries,
             'historical_comparison_sha256':sha(history_path)}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('RANK_FULL_COMPARISON_PASS',flush=True)


if __name__=='__main__':
    main()
