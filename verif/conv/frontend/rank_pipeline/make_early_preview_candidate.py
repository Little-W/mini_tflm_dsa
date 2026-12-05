#!/usr/bin/env python3
"""生成窗口请求提前预读的独立性能候选。"""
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
    original={name:parent['candidate_modified_sha256'].get(name,value)
              for name,value in parent['reference_files_sha256'].items()}
    if any(sha(source/name)!=digest for name,digest in original.items()):
        raise RuntimeError('Input source snapshot changed')
    out,_,_=prepare_output(parser,args.out,'early_preview_candidate',group='conv')
    reference,candidate=out/'reference',out/'candidate'
    for target in (reference,candidate):
        shutil.copytree(source,target,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
        (target/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
    frontend_rel='rtl/npu/conv/im2col/conv_im2col_frontend.sv'
    frontend=candidate/frontend_rel
    text=frontend.read_text()
    before='''    .preview_valid(REGISTER_CACHE_REQUEST && cache_port_valid && rank_stage_ready),
    .preview_addr(request_addr_q),
    .preview_index_valid(request_index_valid_q),.preview_index(request_index_q),'''
    after='''    .preview_valid(REGISTER_CACHE_REQUEST && (c.windowed ?
        (request_capture_ready && !request_cancel) :
        (cache_port_valid && rank_stage_ready))),
    .preview_addr(c.windowed ? request_address_value : request_addr_q),
    .preview_index_valid(c.windowed ? req_index_valid : request_index_valid_q),
    .preview_index(c.windowed ? req_index : request_index_q),'''
    if text.count(before)!=1: raise RuntimeError('Preview connection changed')
    frontend.write_text(text.replace(before,after,1))
    if any(sha(source/name)!=digest for name,digest in original.items()):
        raise RuntimeError('Input source changed while copying')
    for name,digest in original.items():
        if sha(reference/name)!=digest or sha(candidate/name)!=(sha(frontend) if name==frontend_rel else digest):
            raise RuntimeError(f'Unexpected source difference: {name}')
    result={'source_manifest':str(parent_path),'source_manifest_sha256':sha(parent_path),
            'reference':str(reference),'candidate':str(candidate),'reference_files_sha256':original,
            'candidate_modified_sha256':{frontend_rel:sha(frontend)}}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({k:v for k,v in result.items() if k!='reference_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
