#!/usr/bin/env python3
"""生成同源的基准与窗口透明发送候选，供独立性能测量。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--base-manifest',type=Path)
    parser.add_argument('--production',action='store_true')
    args=parser.parse_args()
    previous=json.loads(args.base_manifest.resolve(strict=True).read_text()) if args.base_manifest else None
    source_root=Path(previous['baseline']).resolve(strict=True) if previous else ROOT
    if previous and any(sha(source_root/name)!=digest for name,digest in previous['baseline_files_sha256'].items()):
        raise RuntimeError('Recorded source snapshot changed')
    source_dirs=['rtl','drivers','config','scripts','include','veri/sim','veri/flist','veri/top_regression',
                 'verif/performance/support/gemmini_comparison','verif/ps/cases/ps_compression',
                 'verif/ps/support/ps_compression','verif/monitors/support','verif/support/models','verif/conv/npu']
    optional=('verif/conv/frontend','verif/capacity')
    source_dirs += [name for name in optional if (source_root/name).is_dir() or (ROOT/name).is_dir()]
    out,_,_=prepare_output(parser,args.out,'rank_benchmark_repos',group='conv')
    baseline=out/'baseline';candidate=out/'candidate'
    baseline.mkdir();candidate.mkdir()
    origins={}
    for name in source_dirs:
        source=source_root/name if (source_root/name).is_dir() else ROOT/name
        if not source.is_dir(): raise RuntimeError(f'Missing input directory: {source}')
        ignored=['__pycache__','*.pyc']
        if name=='drivers': ignored.append('tflm')
        shutil.copytree(source,baseline/name,ignore=shutil.ignore_patterns(*ignored))
        origins.update({str(path.relative_to(baseline)):source/path.relative_to(baseline/name)
                        for path in (baseline/name).rglob('*') if path.is_file()})
    source_hashes={str(path.relative_to(baseline)):sha(path) for path in baseline.rglob('*') if path.is_file()}
    if any(sha(origins[name])!=digest for name,digest in source_hashes.items()):
        raise RuntimeError('Source changed during snapshot creation')
    frontend_rel='rtl/npu/conv/im2col/conv_im2col_frontend.sv'
    original_frontend=(baseline/frontend_rel).read_text()
    before='    .i_clk(clk), .i_rst_n(rst_n), .i_valid(cache_port_valid), .o_ready(rank_stage_ready),'
    after='    .i_clk(clk), .i_rst_n(rst_n), .i_bypass(c.windowed), .i_valid(cache_port_valid), .o_ready(rank_stage_ready),'
    disabled='    .i_clk(clk), .i_rst_n(rst_n), .i_bypass(1\'b0), .i_valid(cache_port_valid), .o_ready(rank_stage_ready),'
    integrated=original_frontend.count(after)==1
    if integrated:
        (baseline/frontend_rel).write_text(original_frontend.replace(after,disabled,1))
    elif original_frontend.count(before)!=1:
        raise RuntimeError('Frontend no longer matches candidate transformation')
    copied={str(path.relative_to(baseline)):sha(path) for path in baseline.rglob('*') if path.is_file()}
    for name in source_dirs:
        shutil.copytree(baseline/name,candidate/name,ignore=shutil.ignore_patterns('__pycache__','*.pyc'))
    for root in (baseline,candidate):
        (root/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
    frontend=candidate/frontend_rel
    stage=candidate/'rtl/npu/conv/im2col/request/pipeline/conv_im2col_rank_stage.sv'
    text=frontend.read_text()
    transformed_frontend=text.replace(disabled if integrated else before,after,1)
    if integrated:
        frontend.write_text(transformed_frontend)
        if transformed_frontend!=original_frontend: raise RuntimeError('Integrated frontend copy changed')
    elif args.production:
        actual_frontend=ROOT/'rtl/npu/conv/im2col/conv_im2col_frontend.sv'
        actual_stage=ROOT/'rtl/npu/conv/im2col/request/pipeline/conv_im2col_rank_stage.sv'
        if actual_frontend.read_text()!=transformed_frontend:
            raise RuntimeError('Production frontend differs from the recorded single-point change')
        production_stage=actual_stage.read_bytes()
        frontend.write_text(transformed_frontend)
        stage.write_bytes(production_stage)
        if actual_frontend.read_text()!=transformed_frontend or actual_stage.read_bytes()!=production_stage:
            raise RuntimeError('Production RTL changed while creating the snapshot')
    else:
        frontend.write_text(transformed_frontend)
        bypass=(HERE/'rank_stage_window_bypass.sv').read_text()
        if bypass.count('module rank_stage_window_bypass #(')!=1:
            raise RuntimeError('Window bypass module definition is ambiguous')
        stage.write_text(bypass.replace('module rank_stage_window_bypass #(',
                                        'module conv_im2col_rank_stage #(',1))
    if any(sha(origins[name])!=digest for name,digest in source_hashes.items()):
        raise RuntimeError('Source changed while creating benchmark variants')
    modified={str(path.relative_to(candidate)):sha(path) for path in (frontend,stage)}
    commit=previous['source_commit'] if previous else subprocess.check_output(
        ['git','rev-parse','HEAD'],cwd=ROOT,text=True).strip()
    result={'source_commit':commit,'baseline':str(baseline),'candidate':str(candidate),
            'baseline_files_sha256':copied,'candidate_modified_sha256':modified,
            'production_snapshot':args.production or integrated,
            'generator_sha256':sha(Path(__file__)),'bypass_source_sha256':sha(HERE/'rank_stage_window_bypass.sv')}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({key:value for key,value in result.items() if key!='baseline_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
