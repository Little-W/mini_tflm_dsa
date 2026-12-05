#!/usr/bin/env python3
"""生成空返回队列直接发送命中结果的实验副本。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys

ROOT=Path(__file__).resolve().parents[3]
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
    source_manifest=args.manifest.resolve(strict=True)
    parent=json.loads(source_manifest.read_text())
    source=Path(parent['candidate']).resolve(strict=True)
    source_hashes=parent.get('reference_files_sha256',parent.get('baseline_files_sha256'))
    if source_hashes is None: raise RuntimeError('Input source hashes missing')
    original={name:parent['candidate_modified_sha256'].get(name,value)
              for name,value in source_hashes.items()}
    if any(sha(source/name)!=digest for name,digest in original.items()):
        raise RuntimeError('Input source snapshot changed')
    cache_rel='rtl/npu/dma/cache/conv_windowed_cache.sv'
    old=(source/cache_rel).read_text()
    old_assertions='''    assert(outstanding_count<=DQ_CW'(DEMAND_DEPTH));
    assert(request_count<=DQ_CW'(DEMAND_DEPTH));
    assert(response_count<=DQ_CW'(DEMAND_DEPTH));'''
    new_assertions='''    if (!(cfg_valid && cfg_ready)) begin
      if (accepted_request && !consumed_response)
        assert({1'b0,outstanding_count} < (DQ_CW+1)'(DEMAND_DEPTH))
          else $error("outstanding request count overflow");
      if (request_push && !request_pop)
        assert({1'b0,request_count} < (DQ_CW+1)'(DEMAND_DEPTH))
          else $error("request queue count overflow");
      if (response_push && !response_pop)
        assert({1'b0,response_count} < (DQ_CW+1)'(DEMAND_DEPTH))
          else $error("response queue count overflow");
    end'''
    current=(ROOT/cache_rel).read_text()
    if old!=current and (old.count(old_assertions)!=1 or old.replace(old_assertions,new_assertions,1)!=current):
        raise RuntimeError('Production cache differs beyond the assertion update')
    out,_,_=prepare_output(parser,args.out,'direct_hit_candidate',group='cache')
    reference,candidate=out/'reference',out/'candidate'
    for target in (reference,candidate):
        shutil.copytree(source,target,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
        (target/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
        shutil.copy2(ROOT/cache_rel,target/cache_rel)
    hashes=dict(original);hashes[cache_rel]=sha(ROOT/cache_rel)
    path_rel='rtl/npu/dma/cache/request/conv_cache_request_path.sv'
    path=candidate/path_rel
    text=path.read_text()
    before='''    conv_cache_read_result_status #(.p_count_width(DQ_CW)) u_status (
      .i_response_count(response_count), .i_saved_error(saved_response_error),
      .i_read_valid(read_result_valid), .o_valid(rsp_valid),
      .o_success(rsp_success), .o_failure(rsp_failure)
    );
    assign rsp_data = read_result_valid ? speculative_data[read_result_way] : saved_response_data;
    assign rsp_error = read_result_valid ? 1'b0 : saved_response_error;
    assign response_push = core_rsp_valid && core_rsp_ready && !read_result_consumed;'''
    after='''    logic buffered_valid, buffered_success, buffered_failure, direct_hit_response;
    conv_cache_read_result_status #(.p_count_width(DQ_CW)) u_status (
      .i_response_count(response_count), .i_saved_error(saved_response_error),
      .i_read_valid(read_result_valid), .o_valid(buffered_valid),
      .o_success(buffered_success), .o_failure(buffered_failure)
    );
    assign direct_hit_response = response_count == 0 && !read_result_valid && regular_fast_hit_response;
    assign rsp_valid = buffered_valid || direct_hit_response;
    assign rsp_success = buffered_success || direct_hit_response;
    assign rsp_failure = buffered_failure;
    assign rsp_data = read_result_valid ? speculative_data[read_result_way] :
                      direct_hit_response ? core_rsp_data : saved_response_data;
    assign rsp_error = (read_result_valid || direct_hit_response) ? 1'b0 : saved_response_error;
    assign response_push = core_rsp_valid && core_rsp_ready && !read_result_consumed &&
        !(direct_hit_response && rsp_ready);'''
    if text.count(before)!=1: raise RuntimeError('Response selection changed')
    path.write_text(text.replace(before,after,1))
    if any(sha(source/name)!=digest for name,digest in original.items()):
        raise RuntimeError('Input source changed while copying')
    for name,digest in hashes.items():
        if sha(reference/name)!=digest or sha(candidate/name)!=(sha(path) if name==path_rel else digest):
            raise RuntimeError(f'Unexpected source difference: {name}')
    result={'source_manifest':str(source_manifest),'source_manifest_sha256':sha(source_manifest),
            'reference':str(reference),'candidate':str(candidate),'reference_files_sha256':hashes,
            'candidate_modified_sha256':{path_rel:sha(path)}}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({key:value for key,value in result.items() if key!='reference_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
