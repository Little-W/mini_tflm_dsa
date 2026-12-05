#!/usr/bin/env python3
"""比较两份已构建仿真程序的全部性能任务。"""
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


def profile(text,prefix):
    lines=[line for line in text.splitlines() if line.startswith(prefix+' ')]
    if len(lines)!=1: raise RuntimeError(f'Invalid profile: {prefix}')
    return {key:int(value) for key,value in re.findall(r'(\w+)=(\d+)',lines[0])}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference',type=Path,required=True)
    parser.add_argument('--candidate',type=Path,required=True)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    runner_hash=sha(Path(__file__).resolve())
    runs=[path.resolve(strict=True) for path in (args.reference,args.candidate)]
    manifest_path=args.manifest.resolve(strict=True);manifest=json.loads(manifest_path.read_text())
    roots=[Path(manifest['reference']),Path(manifest['candidate'])]
    source_hashes=manifest['reference_files_sha256'];changed=manifest['candidate_modified_sha256']
    def check_sources():
        for name,digest in source_hashes.items():
            if sha(roots[0]/name)!=digest or sha(roots[1]/name)!=changed.get(name,digest):
                raise RuntimeError(f'Source changed: {name}')
    check_sources()
    builds=[json.loads((run/'sim/build.json').read_text()) for run in runs]
    if any(x['returncode']!=0 or not x['sources_unchanged_during_build'] for x in builds):
        raise RuntimeError('Simulator build did not pass')
    if builds[0]['profile']!=builds[1]['profile']: raise RuntimeError('Hardware profiles differ')
    expected={'vector_pe_count':16,'quantization_lanes':16,'window_lanes':16,
              'shared_quant_enable':1,'shared_bank_count':9,'im2col_cache_bytes':65536,'cache_line_bytes':128}
    if any(builds[0]['profile'].get(key)!=value for key,value in expected.items()):
        raise RuntimeError('Hardware profile differs from requested values')
    commands=[]
    compiled_rtl=[]
    for index,(run,build) in enumerate(zip(runs,builds)):
        design={}
        for name,digest in build['source_sha256'].items():
            if sha(name)!=digest: raise RuntimeError(f'Build input changed: {name}')
            parts=Path(name).parts
            if 'rtl' in parts:
                rel=Path(*parts[parts.index('rtl'):]).as_posix()
                if rel in source_hashes:
                    expected=changed.get(rel,source_hashes[rel]) if index else source_hashes[rel]
                    if digest!=expected: raise RuntimeError(f'Build does not match source snapshot: {rel}')
                    design[rel]=digest
        if len(design)<100: raise RuntimeError('Incomplete RTL build evidence')
        compiled_rtl.append(design)
        first=(run/'conv/cases/common_conv3x3_s2_96_c3_o8/run.log').read_text().splitlines()[0]
        if not first.startswith('COMMAND: '): raise RuntimeError('Original run command missing')
        command=ast.literal_eval(first.removeprefix('COMMAND: '));binary=Path(command[0])
        if sha(binary)!=build['binary_sha256']: raise RuntimeError('Simulator binary changed')
        commands.append(command)
    if set(compiled_rtl[0])!=set(compiled_rtl[1]): raise RuntimeError('Compiled RTL file sets differ')
    historical=ROOT/'build/verification/performance_s16accum32/historical_comparison.csv'
    with historical.open(newline='') as stream: rows=list(csv.DictReader(stream))
    historical_hash=sha(historical)
    if len(rows)!=68 or len({(row['collection'],row['kind'],row['name']) for row in rows})!=68:
        raise RuntimeError('Unexpected historical workload list')
    out,work,env=prepare_output(parser,args.out,'performance_68_pair',group='conv')
    binaries={command[0]:sha(command[0]) for command in commands}
    entries=[];regressions=[]
    for row in rows:
        interval=2 if row['collection']=='exact_ar2' else 1
        case=(ROOT/row['candidate_case_dir']).resolve(strict=True)
        record=json.loads((case/'case.json').read_text())
        if record['output_sha256']!=row['candidate_output_sha256']:
            raise RuntimeError(f'Historical output mismatch: {case}')
        input_hashes={str(case/name):sha(case/name) for name in ('config.mem','init.mem','golden.mem','case.json')}
        for name in ('config.mem','init.mem','golden.mem'):
            if input_hashes[str(case/name)]!=record['files'][name]: raise RuntimeError(f'Workload changed: {case/name}')
        output_elements=record['output_elements'] if row['kind']=='conv' else record['m']*record['n']
        values=[]
        for label,original in zip(('reference','candidate'),commands):
            target=out/row['collection']/row['kind']/case.name/label;target.mkdir(parents=True)
            memory_path=target/'memory.bin'
            values_by_flag={'CONFIG':str(case/'config.mem'),'INIT':str(case/'init.mem'),
                'GOLDEN':str(case/'golden.mem'),'OUTPUT_DUMP':str(memory_path),'OUTPUT_BASE':'0',
                'OUTPUT_BYTES':str(524288*4),'AR_MIN_INTERVAL':str(interval)}
            command=[next(('+'+key+'='+value for key,value in values_by_flag.items()
                           if arg.startswith('+'+key+'=')),arg) for arg in original]
            with (target/'run.log').open('w') as log:
                log.write('COMMAND: '+repr(command)+'\n');log.flush()
                proc=subprocess.run(command,cwd=work,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=900)
            text=(target/'run.log').read_text(errors='replace')
            if proc.returncode: raise RuntimeError(f'Simulation failed: {target / "run.log"}')
            result=profile(text,'COMMON_OPERATOR_PASS');timing=profile(text,'COMMON_AR_INTERVAL')
            if timing['required']!=interval or (timing['accepted']>1 and timing['minimum']<interval):
                raise RuntimeError(f'Address interval mismatch: {target}')
            memory=memory_path.read_bytes();start=record['addresses']['c'];end=start+output_elements
            if len(memory)!=524288*4 or hashlib.sha256(memory[start:end]).hexdigest()!=record['output_sha256']:
                raise RuntimeError(f'Output mismatch: {target}')
            values.append({'cycles':result['cycles'],'output_sha256':sha(memory_path) if start==0 and end==len(memory) else hashlib.sha256(memory[start:end]).hexdigest(),
                           'memory_sha256':sha(memory_path),'run_log':str(target/'run.log')})
        if values[0]['memory_sha256']!=values[1]['memory_sha256']: raise RuntimeError(f'Full memory mismatch: {case}')
        if any(sha(path)!=digest for path,digest in input_hashes.items()): raise RuntimeError('Workload inputs changed')
        delta=values[1]['cycles']-values[0]['cycles']
        entry={'collection':row['collection'],'kind':row['kind'],'name':row['name'],'case':case.name,
               'interval':interval,'reference':values[0],'candidate':values[1],'cycle_change':delta,
               'historical_best_cycles':int(row['historical_best_cycles']),
               'candidate_vs_historical_best_percent':
                   (values[1]['cycles']-int(row['historical_best_cycles']))*100.0/int(row['historical_best_cycles']),
               'previous_current_cycles':int(row['candidate_cycles']),'input_sha256':input_hashes}
        if delta>0: regressions.append({'case':case.name,'cycles':delta})
        entries.append(entry);print(case.name,values[0]['cycles'],values[1]['cycles'],delta,flush=True)
    check_sources()
    if sha(Path(__file__).resolve())!=runner_hash: raise RuntimeError('Comparison runner changed')
    if sha(historical)!=historical_hash: raise RuntimeError('Historical workload list changed')
    for build in builds:
        if any(sha(path)!=digest for path,digest in build['source_sha256'].items()):
            raise RuntimeError('Build input changed during comparison')
    if any(sha(path)!=digest for path,digest in binaries.items()): raise RuntimeError('Simulator binary changed')
    summary={'passed':len(entries)==68 and not regressions,'case_count':len(entries),'regressions':regressions,
             'cases':entries,'profile':builds[0]['profile'],'source_manifest_sha256':sha(manifest_path),
             'historical_comparison_sha256':historical_hash,'binary_sha256':binaries,'runner_sha256':runner_hash}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('PERFORMANCE_68_PAIR_'+('PASS' if summary['passed'] else 'REGRESSIONS'),flush=True)
    return 0 if summary['passed'] else 1


if __name__=='__main__':
    raise SystemExit(main())
