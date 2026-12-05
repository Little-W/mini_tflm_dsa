#!/usr/bin/env python3
"""为缓存请求和返回事件生成独立观察副本。"""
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
    manifest_path=args.manifest.resolve(strict=True)
    parent=json.loads(manifest_path.read_text())
    source=Path(parent['candidate']).resolve(strict=True)
    hashes={name:parent['candidate_modified_sha256'].get(name,value)
            for name,value in parent['baseline_files_sha256'].items()}
    if any(sha(source/name)!=digest for name,digest in hashes.items()): raise RuntimeError('Source snapshot changed')
    out,_,_=prepare_output(parser,args.out,'cache_request_profile',group='cache')
    repo=out/'repo'
    shutil.copytree(source,repo,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
    (repo/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
    rel='verif/monitors/support/conv_windowed_cache_observer.sv'
    if not (repo/rel).is_file():rel='verif/shared/cases/monitors/conv_windowed_cache_observer.sv'
    file=repo/rel;text=file.read_text()
    before='''  parameter int TB_WAYS=0
);'''
    after='''  parameter int TB_WAYS=0,
  parameter int TB_DEMAND_DEPTH=0,
  parameter bit TB_PREVIEW=0
);'''
    if text.count(before)!=1: raise RuntimeError('Observer parameter list changed')
    text=text.replace(before,after,1)
    before='''endmodule
bind conv_windowed_cache conv_windowed_cache_observer #('''
    after='''if (TB_DEMAND_DEPTH>1 && TB_PREVIEW) begin : g_request_profile
  longint unsigned accepted=0, preview_selected=0, preview_match=0, preview_active=0;
  longint unsigned incoming_hit=0, captured=0, blocked_source=0, blocked_sequence=0, blocked_port=0;
  longint unsigned blocked_foreground=0, request_queued=0, regular_hit=0, returned=0;
  always @(posedge conv_windowed_cache.clk) if (conv_windowed_cache.rst_n) begin
    if (conv_windowed_cache.accepted_request) begin
      accepted++;
      if (conv_windowed_cache.u_request_path.preview_source_select) preview_selected++;
      if (conv_windowed_cache.u_request_path.g_queued_preview_active.preview_match) preview_match++;
      if (conv_windowed_cache.u_request_path.preview_active) preview_active++;
      if (conv_windowed_cache.request_push) request_queued++;
      if (|conv_windowed_cache.u_request_path.g_read_result.incoming_hits) begin
        incoming_hit++;
        if (!conv_windowed_cache.u_request_path.g_read_result.read_uses_incoming) blocked_source++;
        if (!conv_windowed_cache.u_request_path.g_read_result.sequence_ready) blocked_sequence++;
        if (!conv_windowed_cache.u_request_path.g_read_result.read_port_ready) blocked_port++;
        if (conv_windowed_cache.fg_state != 0) blocked_foreground++;
      end
    end
    if (conv_windowed_cache.u_request_path.read_result_capture) captured++;
    if (conv_windowed_cache.u_request_path.regular_fast_hit_response) regular_hit++;
    if (conv_windowed_cache.rsp_valid && conv_windowed_cache.rsp_ready) returned++;
  end
  final if ($test$plusargs("CACHE_REQUEST_PROFILE"))
    $display("CACHE_REQUEST_PROFILE accepted=%0d preview_selected=%0d preview_match=%0d preview_active=%0d queued=%0d incoming_hit=%0d captured=%0d blocked_source=%0d blocked_sequence=%0d blocked_port=%0d blocked_foreground=%0d regular_hit=%0d returned=%0d",
      accepted,preview_selected,preview_match,preview_active,request_queued,incoming_hit,captured,
      blocked_source,blocked_sequence,blocked_port,blocked_foreground,regular_hit,returned);
end
endmodule
bind conv_windowed_cache conv_windowed_cache_observer #('''
    if text.count(before)!=1: raise RuntimeError('Observer module end changed')
    text=text.replace(before,after,1)
    before='''  .TB_SI(32'(SI)),
  .TB_WAYS(32'(WAYS))'''
    after='''  .TB_SI(32'(SI)),
  .TB_WAYS(32'(WAYS)),
  .TB_DEMAND_DEPTH(DEMAND_DEPTH),
  .TB_PREVIEW(p_preview_request)'''
    if text.count(before)!=1: raise RuntimeError('Observer binding changed')
    file.write_text(text.replace(before,after,1))
    if any(sha(source/name)!=digest for name,digest in hashes.items()): raise RuntimeError('Source changed while copying')
    for name,digest in hashes.items():
        if sha(repo/name)!=(sha(file) if name==rel else digest): raise RuntimeError(f'Unexpected source difference: {name}')
    result={'source_manifest':str(manifest_path),'source_manifest_sha256':sha(manifest_path),
            'repo':str(repo),'source_files_sha256':hashes,'instrumented_sha256':{rel:sha(file)}}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({key:value for key,value in result.items() if key!='source_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
