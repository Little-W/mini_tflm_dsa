#!/usr/bin/env python3
"""记录正式源码与冻结性能参考源码的差异。"""
import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference-manifest',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    path=args.reference_manifest.resolve(strict=True)
    previous=json.loads(path.read_text())
    reference=Path(previous['reference']).resolve(strict=True)
    hashes=previous['reference_files_sha256']
    changes={name:sha(ROOT/name) for name,digest in hashes.items() if sha(ROOT/name)!=digest}
    allowed={'rtl/npu/dma/cache/conv_windowed_cache.sv',
             'rtl/npu/conv/vector/address/vector_engine_address.sv',
             'verif/monitors/support/vector_engine_observer.sv',
             'verif/conv/frontend/tools/diagnostics.py','verif/conv/frontend/tools/run_rtl.py',
             'verif/conv/frontend/tools/run_directed_rtl.py',
             'verif/conv/frontend/rank_pipeline/run_rank_full_comparison.py',
             'verif/conv/frontend/rank_pipeline/compare_frontend_diagnostics.py'}
    if set(changes)!=allowed: raise RuntimeError(f'Unexpected source changes: {set(changes)^allowed}')
    if any(sha(reference/name)!=digest for name,digest in hashes.items()):
        raise RuntimeError('Reference snapshot changed')
    out,_,_=prepare_output(parser,args.out,'production_comparison_manifest',group='conv')
    result={'source_manifest':str(path),'source_manifest_sha256':sha(path),
            'reference':str(reference),'candidate':str(ROOT),'reference_files_sha256':hashes,
            'candidate_modified_sha256':changes}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({key:value for key,value in result.items() if key!='reference_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
