#!/usr/bin/env python3
"""生成完整单拍窗口响应直接参与深度卷积的实验副本。"""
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


def replace(text,before,after):
    if text.count(before)!=1: raise RuntimeError(f'Expected one source pattern: {before}')
    return text.replace(before,after,1)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    parent_path=args.manifest.resolve(strict=True);parent=json.loads(parent_path.read_text())
    source=Path(parent['candidate']).resolve(strict=True)
    source_hashes={name:parent['candidate_modified_sha256'].get(name,value)
                   for name,value in parent['baseline_files_sha256'].items()}
    if any(sha(source/name)!=digest for name,digest in source_hashes.items()):
        raise RuntimeError('Source snapshot changed')
    out,_,_=prepare_output(parser,args.out,'vector_response_candidate',group='conv')
    reference,candidate=out/'reference',out/'candidate'
    for target in (reference,candidate):
        shutil.copytree(source,target,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
        (target/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
    name='rtl/npu/conv/vector/vector_engine.sv';path=candidate/name;text=path.read_text()
    text=replace(text,'  logic window_response_fault;',
                 '  logic window_response_fault;\n  logic dw_response_bypass;')
    text=replace(text,'  assign dw_group_last = compute_index + TILE_INDEX_W\'(PE_COUNT) >= TILE_INDEX_W\'(active);',
                 '''  // 完整单拍数据在接收边沿可直接作为当前组的计算输入。
  if (TILE == 16 && PE_COUNT == 16 && WINDOW_LANES == 16 && !p_input_bank_storage) begin : g_dw_response_bypass
    assign dw_response_bypass = depthwise && state_dw_execute && win_rsp_valid && win_rsp_ready &&
        win_rsp_last && !win_rsp_error && !window_response_fault && (win_rsp_col == 0) &&
        (window_received == 0) && (compute_index == 0) && (win_rsp_tag == read_bank) &&
        !input_ready[read_bank] && (win_rsp_mask == active_lane_mask);
  end else begin : g_no_dw_response_bypass
    assign dw_response_bypass = 1'b0;
  end
  assign dw_group_last = compute_index + TILE_INDEX_W'(PE_COUNT) >= TILE_INDEX_W'(active);''')
    text=replace(text,'state_dw_execute && !window_response_fault && dw_in_bounds && input_ready[read_bank] && weight_data_ready',
                 'state_dw_execute && !window_response_fault && dw_in_bounds && (input_ready[read_bank] || dw_response_bypass) && weight_data_ready')
    text=replace(text,"    assign pe_a[lane]=enabled ? input_lane[lane] : 16'sd0;",
                 """    if (TILE == 16 && PE_COUNT == 16 && WINDOW_LANES == 16 && !p_input_bank_storage) begin : g_dw_direct_operand
      assign pe_a[lane]=enabled ? (dw_response_bypass ? win_rsp_data[lane] : input_lane[lane]) : 16'sd0;
    end else begin : g_stored_operand
      assign pe_a[lane]=enabled ? input_lane[lane] : 16'sd0;
    end""")
    path.write_text(text)
    observer_name='verif/monitors/support/vector_engine_observer.sv'
    observer=candidate/observer_name;text=observer.read_text()
    text=replace(text,'  // 观察已就绪数据与后续请求的并存、返回等待和失败状态排空。',
                 '''  integer dw_direct_issues=0;
  always @(posedge vector_engine.clk)
    if (vector_engine.rst_n && vector_engine.dw_response_bypass && vector_engine.dw_issue_fire)
      dw_direct_issues++;
  final $display("VECTOR_RESPONSE_BYPASS_COVERAGE issues=%0d",dw_direct_issues);
  // 观察已就绪数据与后续请求的并存、返回等待和失败状态排空。''')
    text=replace(text,'''    assign product = 32'($signed(vector_engine.input_lane[p_lane_index])) *
        32'($signed(vector_engine.weight_lane[p_lane_index]));''',
                 '''    if (TILE == 16 && PE_COUNT == 16 && WINDOW_LANES == 16 && !p_input_bank_storage) begin : g_response_operand
      assign product = 32'($signed(vector_engine.dw_response_bypass ?
          vector_engine.win_rsp_data[p_lane_index] : vector_engine.input_lane[p_lane_index])) *
          32'($signed(vector_engine.weight_lane[p_lane_index]));
    end else begin : g_stored_operand
      assign product = 32'($signed(vector_engine.input_lane[p_lane_index])) *
          32'($signed(vector_engine.weight_lane[p_lane_index]));
    end''')
    text=replace(text,'''      assert(vector_engine.input_ready[vector_engine.read_bank]);
      assert(input_position[vector_engine.read_bank]==vector_engine.position && input_tap[vector_engine.read_bank]==vector_engine.tap);''',
                 '''      if (vector_engine.dw_response_bypass) begin
        assert(vector_engine.window_response_fire && vector_engine.win_rsp_last && !vector_engine.win_rsp_error);
        assert(vector_engine.win_rsp_tag==vector_engine.read_bank && !vector_engine.input_ready[vector_engine.read_bank]);
        assert(vector_engine.win_rsp_col==0 && vector_engine.window_received==0 && vector_engine.compute_index==0);
        assert(vector_engine.win_rsp_mask==vector_engine.active_lane_mask);
        assert(pending_input_position[vector_engine.read_bank]==vector_engine.position &&
               pending_input_tap[vector_engine.read_bank]==vector_engine.tap);
      end else begin
        assert(vector_engine.input_ready[vector_engine.read_bank]);
        assert(input_position[vector_engine.read_bank]==vector_engine.position && input_tap[vector_engine.read_bank]==vector_engine.tap);
      end''')
    observer.write_text(text)
    if any(sha(source/name)!=digest for name,digest in source_hashes.items()): raise RuntimeError('Source changed while copying')
    modified={name:sha(path),observer_name:sha(observer)}
    for rel,digest in source_hashes.items():
        if sha(reference/rel)!=digest or sha(candidate/rel)!=modified.get(rel,digest):
            raise RuntimeError(f'Unexpected source difference: {rel}')
    result={'source_manifest':str(parent_path),'source_manifest_sha256':sha(parent_path),'reference':str(reference),
            'candidate':str(candidate),'reference_files_sha256':source_hashes,'candidate_modified_sha256':modified,
            'generator_sha256':sha(Path(__file__))}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({key:value for key,value in result.items() if key!='reference_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
