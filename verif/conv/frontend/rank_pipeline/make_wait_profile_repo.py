#!/usr/bin/env python3
"""生成前端等待周期的独立观察副本。"""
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
    path=args.manifest.resolve(strict=True);parent=json.loads(path.read_text())
    source=Path(parent['candidate']).resolve(strict=True)
    hashes={name:parent['candidate_modified_sha256'].get(name,value)
            for name,value in parent['baseline_files_sha256'].items()}
    if any(sha(source/name)!=digest for name,digest in hashes.items()): raise RuntimeError('Source snapshot changed')
    out,_,_=prepare_output(parser,args.out,'frontend_wait_profile',group='conv')
    repo=out/'repo'
    shutil.copytree(source,repo,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
    (repo/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
    rel='verif/monitors/support/conv_im2col_frontend_observer.sv'
    if not (repo/rel).is_file():rel='verif/shared/cases/monitors/conv_im2col_frontend_observer.sv'
    file=repo/rel;text=file.read_text()
    before='''endmodule
bind conv_im2col_frontend conv_im2col_frontend_observer'''
    after='''longint unsigned wait_total=0, wait_accept=0, wait_rank_valid=0;
longint unsigned wait_pending=0, wait_input_valid=0, wait_outstanding=0, wait_without_request=0;
longint unsigned wait_future=0, wait_lookahead=0, wait_ordinary=0, wait_prepared=0;
longint unsigned wait_row_eligible=0, wait_future_selected=0, wait_commit=0;
logic origin_future=0,origin_lookahead=0,origin_prepared=0,origin_row_eligible=0,origin_future_selected=0,origin_commit=0;
always @(posedge conv_im2col_frontend.clk) begin
  if (conv_im2col_frontend.rst_n && conv_im2col_frontend.u_request_pipeline.capture_ready &&
      conv_im2col_frontend.u_request_pipeline.o_request_valid) begin
    origin_future<=conv_im2col_frontend.u_request_pipeline.future_issue;
    origin_lookahead<=conv_im2col_frontend.u_request_pipeline.lookahead_issue;
    origin_prepared<=conv_im2col_frontend.tile_prepared_valid;
    origin_row_eligible<=conv_im2col_frontend.u_request_pipeline.i_row_eligible;
    origin_future_selected<=conv_im2col_frontend.u_request_pipeline.i_future;
    origin_commit<=conv_im2col_frontend.tile_commit;
  end
  if (conv_im2col_frontend.rst_n && conv_im2col_frontend.state==OBS_WAIT_WORD &&
      !conv_im2col_frontend.cache_rsp_valid) begin
    wait_total++;
    if (conv_im2col_frontend.rank_stage_valid && conv_im2col_frontend.cache_port_ready) begin
      wait_accept++;
      if (origin_lookahead) wait_lookahead++;
      else if (origin_future) wait_future++;
      else wait_ordinary++;
      if (origin_prepared) wait_prepared++;
      if (origin_row_eligible) wait_row_eligible++;
      if (origin_future_selected) wait_future_selected++;
      if (origin_commit) wait_commit++;
    end
    if (conv_im2col_frontend.rank_stage_valid) wait_rank_valid++;
    if (conv_im2col_frontend.request_pending) wait_pending++;
    if (conv_im2col_frontend.cache_req_valid) wait_input_valid++;
    if (conv_im2col_frontend.u_cache.g_window.u_window.outstanding_count!=0) wait_outstanding++;
    if (!conv_im2col_frontend.rank_stage_valid && !conv_im2col_frontend.request_pending &&
        conv_im2col_frontend.u_cache.g_window.u_window.outstanding_count==0) wait_without_request++;
  end
end
final if ($test$plusargs("FRONTEND_WAIT_PROFILE"))
  $display("FRONTEND_WAIT_PROFILE total=%0d accepted=%0d rank_valid=%0d pending=%0d input_valid=%0d outstanding=%0d without_request=%0d",
    wait_total,wait_accept,wait_rank_valid,wait_pending,wait_input_valid,wait_outstanding,wait_without_request);
final if ($test$plusargs("FRONTEND_WAIT_PROFILE"))
  $display("FRONTEND_WAIT_ORIGIN future=%0d lookahead=%0d ordinary=%0d prepared=%0d row_eligible=%0d future_selected=%0d commit=%0d",
    wait_future,wait_lookahead,wait_ordinary,wait_prepared,wait_row_eligible,wait_future_selected,wait_commit);
endmodule
bind conv_im2col_frontend conv_im2col_frontend_observer'''
    if text.count(before)!=1: raise RuntimeError('Observer module end changed')
    file.write_text(text.replace(before,after,1))
    if any(sha(source/name)!=digest for name,digest in hashes.items()): raise RuntimeError('Source changed while copying')
    for name,digest in hashes.items():
        if sha(repo/name)!=(sha(file) if name==rel else digest): raise RuntimeError(f'Unexpected source difference: {name}')
    result={'source_manifest':str(path),'source_manifest_sha256':sha(path),'repo':str(repo),
            'source_files_sha256':hashes,'instrumented_sha256':{rel:sha(file)}}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({key:value for key,value in result.items() if key!='source_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
