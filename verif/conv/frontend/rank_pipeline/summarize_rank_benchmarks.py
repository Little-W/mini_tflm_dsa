#!/usr/bin/env python3
"""核对并汇总隔离候选和参考版本的算子性能。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def records(path,prefix):
    lines=[line for line in path.read_text().splitlines() if line.startswith(prefix+' ')]
    if not lines: return None
    if len(lines)!=1: raise RuntimeError(f'Unexpected profile count in {path}')
    return {key:int(value) for key,value in re.findall(r'(\w+)=(\d+)',lines[0])}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference',type=Path,required=True)
    parser.add_argument('--candidate',type=Path,required=True)
    parser.add_argument('--reference-ar2',type=Path,required=True)
    parser.add_argument('--candidate-ar2',type=Path,required=True)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    reference,candidate=(p.resolve(strict=True) for p in (args.reference,args.candidate))
    ar2_ref,ar2_cand=(p.resolve(strict=True) for p in (args.reference_ar2,args.candidate_ar2))
    manifest=json.loads(args.manifest.resolve(strict=True).read_text())
    builds=[json.loads((path/'sim/build.json').read_text()) for path in (reference,candidate)]
    if not all(b['returncode']==0 and b['sources_unchanged_during_build'] for b in builds):
        raise RuntimeError('A build did not pass its source check')
    if builds[0]['profile']!=builds[1]['profile']: raise RuntimeError('Profiles differ')
    expect={'vector_pe_count':16,'quantization_lanes':16,'window_lanes':16,'shared_quant_enable':1,
            'shared_bank_count':9,'im2col_cache_bytes':65536,'cache_line_bytes':128}
    if any(builds[0]['profile'].get(key)!=value for key,value in expect.items()):
        raise RuntimeError('Profile differs from requested configuration')
    base_root,candidate_root=Path(manifest['baseline']),Path(manifest['candidate'])
    for name,digest in manifest['baseline_files_sha256'].items():
        if sha(base_root/name)!=digest: raise RuntimeError(f'Reference input changed: {name}')
        expected=manifest['candidate_modified_sha256'].get(name,digest)
        if sha(candidate_root/name)!=expected: raise RuntimeError(f'Candidate input changed: {name}')
    cases=sorted(path.name for path in (reference/'conv/cases').iterdir() if path.is_dir())
    if len(cases)!=6 or cases!=sorted(path.name for path in (candidate/'conv/cases').iterdir() if path.is_dir()):
        raise RuntimeError('Case collections differ')
    entries=[]
    for name in cases:
        paths=[run/'conv/cases'/name for run in (reference,candidate)]
        results=[json.loads((path/'result.json').read_text()) for path in paths]
        if not all(row['passed'] for row in results): raise RuntimeError('Simulation failure')
        for key in ('workload_manifest_sha256','configuration_words','output_sha256','observed_output_sha256'):
            if results[0][key]!=results[1][key]: raise RuntimeError(f'{name}: mismatch in {key}')
        data=[]
        for path,row in zip(paths,results):
            output=path/'canonical_output.bin'
            if sha(output)!=row['observed_output_sha256']: raise RuntimeError(f'{name}: output digest changed')
            data.append({'cycles':row['measurement']['cycles'],
                         'vector':records(path/'run.log','VECTOR_DW_PROFILE'),
                         'frontend':records(path/'run.log','CONV_FRONTEND_PROFILE'),
                         'output_sha256':sha(output),'run_log':str(path/'run.log')})
        entries.append({'case':name,'ar_min_interval':1,'reference':data[0],'candidate':data[1],
                        'cycle_change':data[1]['cycles']-data[0]['cycles']})
    ar=[json.loads((path/'summary.json').read_text()) for path in (ar2_ref,ar2_cand)]
    if not all(row['passed'] for row in ar) or ar[0]['output_sha256']!=ar[1]['output_sha256']:
        raise RuntimeError('AR interval two simulation differs')
    ardata=[]
    for row in ar:
        measurement={key:int(value) for key,value in re.findall(r'(\w+)=(\d+)',row['measurement'])}
        frontend={key:int(value) for key,value in re.findall(r'(\w+)=(\d+)',row['frontend_profile'])}
        ardata.append({'cycles':measurement['cycles'],'frontend':frontend,'output_sha256':row['output_sha256']})
    entries.append({'case':'exact_ar2_conv3x3_s2_96_c3_o8','ar_min_interval':2,'reference':ardata[0],
                    'candidate':ardata[1],'cycle_change':ardata[1]['cycles']-ardata[0]['cycles']})
    out,_,_=prepare_output(parser,args.out,'rank_benchmark_comparison',group='conv')
    summary={'passed':True,'profile':builds[0]['profile'],'cases':entries,
             'repo_manifest_sha256':sha(args.manifest),'reference_build_sha256':sha(reference/'sim/build.json'),
             'candidate_build_sha256':sha(candidate/'sim/build.json')}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('COMPARISON_DIRECTORY',out,flush=True)
    for row in entries:
        print(row['case'],row['reference']['cycles'],row['candidate']['cycles'],row['cycle_change'],flush=True)


if __name__=='__main__':
    main()
