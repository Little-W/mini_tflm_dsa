#!/usr/bin/env python3
"""生成输入槽提前预约的独立性能候选。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    parent_path=args.manifest.resolve(strict=True)
    parent=json.loads(parent_path.read_text())
    source=Path(parent['candidate']).resolve(strict=True)
    source_hashes={name:parent['candidate_modified_sha256'].get(name,value)
                   for name,value in parent['baseline_files_sha256'].items()}
    if any(sha(source/name)!=value for name,value in source_hashes.items()):
        raise RuntimeError('Source snapshot differs from the recorded digest')
    out,_,_=prepare_output(parser,args.out,'vector_early_candidate',group='conv')
    reference,candidate=out/'reference',out/'candidate'
    for target in (reference,candidate):
        shutil.copytree(source,target,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
        (target/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
    vector_rel='rtl/npu/conv/vector/address/vector_engine_address.sv'
    vector=candidate/vector_rel
    text=vector.read_text()
    replacements={
        '((p_pe_count < 16 && depthwise) || !input_ready[wf_bank])':
            '(depthwise || !input_ready[wf_bank])',
        '((p_pe_count < 16 && depthwise) || !input_ready[bank] || input_slot_release)':
            '((p_pe_count < 16 && depthwise) || (depthwise && !window_response_fault) || '
            '!input_ready[bank] || input_slot_release)',
    }
    for before,after in replacements.items():
        if text.count(before)!=1: raise RuntimeError(f'Expected one source condition: {before}')
        text=text.replace(before,after,1)
    vector.write_text(text)
    if any(sha(source/name)!=value for name,value in source_hashes.items()):
        raise RuntimeError('Source changed while creating candidate')
    for name,value in source_hashes.items():
        if sha(reference/name)!=value or sha(candidate/name)!=(sha(vector) if name==vector_rel else value):
            raise RuntimeError(f'Unexpected difference in source copy: {name}')
    summary={'source_manifest':str(parent_path),'source_manifest_sha256':sha(parent_path),
             'source_commit':parent['source_commit'],'reference':str(reference),'candidate':str(candidate),
             'reference_files_sha256':source_hashes,
             'candidate_modified_sha256':{vector_rel:sha(vector)}}
    (out/'manifest.json').write_text(json.dumps(summary,indent=2)+'\n')
    print(json.dumps({key:value for key,value in summary.items() if key!='reference_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
