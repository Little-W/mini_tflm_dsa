#!/usr/bin/env python3
"""生成前端参数的独立测量副本。"""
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
    parser.add_argument('--mode',choices=('descriptor0','row0','depth1'),required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    manifest_path=args.manifest.resolve(strict=True)
    parent=json.loads(manifest_path.read_text())
    source=Path(parent['candidate']).resolve(strict=True)
    hashes={name:parent['candidate_modified_sha256'].get(name,value)
            for name,value in parent['baseline_files_sha256'].items()}
    if any(sha(source/name)!=value for name,value in hashes.items()): raise RuntimeError('Source snapshot changed')
    out,_,_=prepare_output(parser,args.out,'frontend_parameter_candidate',group='conv')
    reference,candidate=out/'reference',out/'candidate'
    for target in (reference,candidate):
        shutil.copytree(source,target,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
        (target/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
    rel='rtl/npu/dma/block/axi_dual_block_dma.sv';file=candidate/rel;text=file.read_text()
    before,after={'descriptor0':(".REGISTER_DESCRIPTOR(1'b1)",".REGISTER_DESCRIPTOR(1'b0)"),
                  'row0':(".REGISTER_ROW_ADDRESS(1'b1)",".REGISTER_ROW_ADDRESS(1'b0)"),
                  'depth1':('.CACHE_RESPONSE_DEPTH(2)','.CACHE_RESPONSE_DEPTH(1)')}[args.mode]
    if text.count(before)!=1: raise RuntimeError('Frontend parameter connection changed')
    file.write_text(text.replace(before,after,1))
    if any(sha(source/name)!=value for name,value in hashes.items()): raise RuntimeError('Source changed while copying')
    for name,value in hashes.items():
        if sha(reference/name)!=value or sha(candidate/name)!=(sha(file) if name==rel else value):
            raise RuntimeError(f'Unexpected source difference: {name}')
    result={'source_manifest':str(manifest_path),'source_manifest_sha256':sha(manifest_path),'mode':args.mode,
            'reference':str(reference),'candidate':str(candidate),'reference_files_sha256':hashes,
            'candidate_modified_sha256':{rel:sha(file)}}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({key:value for key,value in result.items() if key!='reference_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
