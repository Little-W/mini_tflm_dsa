#!/usr/bin/env python3
"""生成空请求寄存器在窗口模式下直接发送的实验副本。"""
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
    if text.count(before)!=1: raise RuntimeError(f'Source pattern occurs {text.count(before)} times: {before}')
    return text.replace(before,after,1)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--expanded',action='store_true')
    parser.add_argument('--fetch-only',action='store_true')
    parser.add_argument('--virtual-fetch',action='store_true')
    parser.add_argument('--tag-qualified',action='store_true')
    args=parser.parse_args()
    if args.fetch_only and not args.expanded: parser.error('--fetch-only requires --expanded')
    if args.virtual_fetch and not args.fetch_only: parser.error('--virtual-fetch requires --fetch-only')
    if args.tag_qualified and not args.virtual_fetch: parser.error('--tag-qualified requires --virtual-fetch')
    manifest_path=args.manifest.resolve(strict=True);parent=json.loads(manifest_path.read_text())
    source=Path(parent['candidate']).resolve(strict=True)
    hashes={name:parent['candidate_modified_sha256'].get(name,value)
            for name,value in parent['baseline_files_sha256'].items()}
    if any(sha(source/name)!=digest for name,digest in hashes.items()): raise RuntimeError('Source snapshot changed')
    out,_,_=prepare_output(parser,args.out,'request_fallthrough_candidate',group='conv')
    reference,candidate=out/'reference',out/'candidate'
    for target in (reference,candidate):
        shutil.copytree(source,target,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
        (target/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
    pipeline='rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv'
    future='rtl/npu/conv/im2col/request/pipeline/conv_im2col_future_request.sv'
    frontend='rtl/npu/conv/im2col/conv_im2col_frontend.sv'
    test='verif/conv/frontend/rank_pipeline/tb_rank_cancel.sv'
    path=candidate/pipeline;text=path.read_text()
    text=replace(text,'  input wire logic i_cancel, // 当前保存请求可以复用已有数据字',
                 '  input wire logic i_cancel, // 当前保存请求可以复用已有数据字\n'
                 '  input wire logic i_direct_consumed, // 直接发送的请求已被后续级接收\n'
                 '  input wire logic i_prepared_valid, // 已存在尚未提交的准备描述符\n'
                 '  input wire logic i_config_valid, // 新配置正在等待接收')
    if args.fetch_only:
        text=replace(text,'  input wire logic i_config_valid, // 新配置正在等待接收',
                     '  input wire logic i_config_valid, // 新配置正在等待接收\n'
                     '  input wire logic i_direct_valid, // 运行项当前数据字需要读取')
    text=replace(text,'  logic future_issue, future_preissued, request_preissued;',
                 '  logic future_issue, future_preissued, future_preissued_raw, request_preissued;')
    text=replace(text,'.o_issue(future_issue), .o_preissued(future_preissued)',
                 '.o_issue(future_issue), .o_preissued(future_preissued), .o_preissued_raw(future_preissued_raw)')
    text=replace(text,'  output logic o_cache_valid, // 缓存端口的正式请求有效',
                 '  output logic o_cache_valid, // 缓存端口的正式请求有效\n'
                 '  output logic o_direct_eligible, // 当前普通请求可直接进入后续级')
    text=replace(text,'  assign o_cache_valid = p_registered ? o_pending && !i_cancel : o_request_valid;',
                 '  assign o_cache_valid = p_registered ? o_pending && !i_cancel : o_request_valid;\n'
                 '  assign o_direct_eligible = p_registered && i_configuration.windowed && !o_pending &&\n'
                 '      !i_cancel && !i_error && !i_response_failure && !i_config_valid && !i_tile_commit &&\n'
                 '      !i_prepared_valid && !lookahead_active && !lookahead_preissued_candidate && !i_row_eligible &&\n'
                 '      !future_preissued_raw && !i_future && i_request_valid;')
    if args.expanded:
        text=replace(text,'!lookahead_preissued_candidate && !i_row_eligible &&\n      !future_preissued_raw && !i_future && i_request_valid;',
                     '!lookahead_preissued_candidate && (!i_row_eligible || !i_stream) &&\n'
                     '      !future_preissued_raw && (!i_future || !i_wait) && i_request_valid;')
    if args.fetch_only:
        text=replace(text,'!lookahead_preissued_candidate && (!i_row_eligible || !i_stream) &&\n'
                     '      !future_preissued_raw && (!i_future || !i_wait) && i_request_valid;',
                     '!lookahead_preissued_candidate && !future_preissued_raw && i_direct_valid;')
    text=replace(text,'        o_pending <= p_registered && o_request_valid;',
                 '        o_pending <= p_registered && o_request_valid && !i_direct_consumed;')
    path.write_text(text)
    path=candidate/future;text=path.read_text()
    text=replace(text,'  output logic o_preissued // 当前运行项的下一次读取已经保存',
                 '  output logic o_preissued, // 当前运行项的下一次读取已经保存\n'
                 '  output logic o_preissued_raw // 保存的预约状态')
    text=replace(text,'    logic issued_q;','    logic issued_q;\n    assign o_preissued_raw = issued_q;')
    text=replace(text,"    assign o_preissued = 1'b0;",
                 "    assign o_preissued = 1'b0;\n    assign o_preissued_raw = 1'b0;")
    path.write_text(text)
    path=candidate/frontend;text=path.read_text()
    text=replace(text,'  logic cache_port_valid;','  logic cache_port_valid, registered_cache_port_valid;\n'
                 '  logic request_direct_eligible, request_direct_consumed;\n'
                 '  logic [31:0] request_direct_index;')
    text=replace(text,'.i_request_y_q(request_y_q),',
                 '.i_request_y_q(request_direct_eligible ? request_y[15:0] : request_y_q),')
    text=replace(text,'.i_request_valid(stream_cache_req_valid), .i_cache_ready(rank_stage_ready), .i_cancel(request_cancel),',
                 '.i_request_valid(stream_cache_req_valid), .i_cache_ready(rank_stage_ready), .i_cancel(request_cancel),\n'
                 '    .i_direct_consumed(request_direct_consumed), .i_prepared_valid(tile_prepared_valid), .i_config_valid(cfg_valid),')
    if args.expanded:
        text=replace(text,'.i_direct_consumed(request_direct_consumed), .i_prepared_valid(tile_prepared_valid), .i_config_valid(cfg_valid),',
                     '.i_direct_consumed(request_direct_consumed),\n'
                     '    .i_prepared_valid(tile_prepared_valid && prepared_single_word &&\n'
                     '                      (prepared_read_pending || prepared_word_ready)), .i_config_valid(cfg_valid),')
    if args.fetch_only:
        text=replace(text,'(prepared_read_pending || prepared_word_ready)), .i_config_valid(cfg_valid),',
                     '(prepared_read_pending || prepared_word_ready)), .i_config_valid(cfg_valid),\n'
                     '    .i_direct_valid(state[$clog2(FETCH)] && !current_word_hit),')
    if args.virtual_fetch:
        text=replace(text,'.i_direct_valid(state[$clog2(FETCH)] && !current_word_hit),',
                     '.i_direct_valid(REGISTER_DESCRIPTOR && operation_state[$clog2(FETCH)] && !current_word_hit),')
    if args.tag_qualified:
        text=replace(text,'  logic [31:0] request_direct_index;',
                     '''  logic [31:0] request_direct_index;
  logic request_direct_tag_distinct;
  always_comb begin
    request_direct_tag_distinct = 1'b0;
    case (addr[31:p_word_shift] == prepared_word_tag)
      1'b0: request_direct_tag_distinct = 1'b1;
      default: begin end
    endcase
  end''')
        text=replace(text,'(prepared_read_pending || prepared_word_ready)), .i_config_valid(cfg_valid),',
                     '(prepared_read_pending || prepared_word_ready) && !request_direct_tag_distinct), .i_config_valid(cfg_valid),')
    text=replace(text,'.o_cache_valid(cache_port_valid), .o_pending(request_pending), .o_preview_valid(unused_preview_valid),',
                 '.o_cache_valid(registered_cache_port_valid), .o_direct_eligible(request_direct_eligible),\n'
                 '    .o_pending(request_pending), .o_preview_valid(unused_preview_valid),')
    text=replace(text,'  // 将请求地址、顺序和配置上下文一起保存，防止停顿期间产生跨项混合。',
                 '''  assign cache_port_valid = registered_cache_port_valid || request_direct_eligible;
  assign request_direct_consumed = request_direct_eligible && rank_stage_ready;
  always_comb begin
    request_direct_index = req_index;
    case (^{request_pixel_value, short_pixel_q, window_index_shift_q, req_index})
      1'b0, 1'b1: request_direct_index = request_pixel_value >> (window_index_shift_q & {5{short_pixel_q}});
      default: begin end
    endcase
  end
  // 将请求地址、顺序和配置上下文一起保存，防止停顿期间产生跨项混合。''')
    text=replace(text,'''    .i_data({REGISTER_CACHE_REQUEST ? request_addr_q : cache_req_addr,
             REGISTER_CACHE_REQUEST ? request_index_q : req_index,
             REGISTER_CACHE_REQUEST ? request_epoch_q : req_epoch,
             request_rank, REGISTER_CACHE_REQUEST ? request_progress_q : request_output_y,
             REGISTER_CACHE_REQUEST ? request_index_valid_q : req_index_valid,
             REGISTER_CACHE_REQUEST ? request_geometry_q : geometry_tile,
             REGISTER_CACHE_REQUEST ? request_event_first_q :
               (geometry_tile && cache_req_addr[3:0] == 4'd0)}),''',
                 '''    .i_data({request_direct_eligible ? request_address_value : (REGISTER_CACHE_REQUEST ? request_addr_q : cache_req_addr),
             request_direct_eligible ? request_direct_index : (REGISTER_CACHE_REQUEST ? request_index_q : req_index),
             request_direct_eligible ? req_epoch : (REGISTER_CACHE_REQUEST ? request_epoch_q : req_epoch),
             request_rank, request_direct_eligible ? request_output_y : (REGISTER_CACHE_REQUEST ? request_progress_q : request_output_y),
             request_direct_eligible ? req_index_valid : (REGISTER_CACHE_REQUEST ? request_index_valid_q : req_index_valid),
             request_direct_eligible ? (incoming_context ? incoming_geometry : geometry_tile) : (REGISTER_CACHE_REQUEST ? request_geometry_q : geometry_tile),
             request_direct_eligible ? ((incoming_context ? incoming_geometry : geometry_tile) && cache_req_addr[3:0]==0) :
               (REGISTER_CACHE_REQUEST ? request_event_first_q : (geometry_tile && cache_req_addr[3:0] == 4'd0))}),''')
    for name,expr in [('request_addr_q','request_address_value'),('request_index_q','request_direct_index'),
                      ('request_epoch_q','req_epoch'),('request_index_valid_q','req_index_valid')]:
        text=replace(text,f'.i_{name}({name}),',f'.i_{name}(request_direct_eligible ? {expr} : {name}),')
    text=replace(text,'.preview_addr(request_addr_q),',
                 '.preview_addr(request_direct_eligible ? request_address_value : request_addr_q),')
    text=replace(text,'.preview_index_valid(request_index_valid_q),.preview_index(request_index_q),',
                 '.preview_index_valid(request_direct_eligible ? req_index_valid : request_index_valid_q),\n'
                 '    .preview_index(request_direct_eligible ? request_direct_index : request_index_q),')
    path.write_text(text)
    path=candidate/test;text=path.read_text()
    text=replace(text,'.i_cancel(cancel),',
                 '.i_cancel(cancel), .i_direct_consumed(1\'b0), .i_prepared_valid(1\'b0), .i_config_valid(configure),')
    if args.fetch_only:
        text=replace(text,'.i_config_valid(configure),',
                     '.i_config_valid(configure), .i_direct_valid(1\'b0),')
    text=replace(text,'.o_cache_valid(cache_valid),',
                 '.o_cache_valid(cache_valid), .o_direct_eligible(),')
    path.write_text(text)
    testbench=Path(__file__).with_name('tb_request_fallthrough.sv')
    testbench_text=testbench.read_text()
    if not args.fetch_only:
        testbench_text=replace(testbench_text,'.i_direct_valid(valid && !wait_word && !stream),','')
    (candidate/'verif/conv/frontend/rank_pipeline/tb_request_fallthrough.sv').write_text(testbench_text)
    observer_name='verif/monitors/support/conv_im2col_frontend_observer.sv'
    observer=candidate/observer_name;text=observer.read_text()
    text=replace(text,'''endmodule
bind conv_im2col_frontend conv_im2col_frontend_observer''',
                 '''`ifdef NPU_SIM_ASSERT
  always @(posedge conv_im2col_frontend.clk) begin
    if (conv_im2col_frontend.rst_n && conv_im2col_frontend.request_direct_eligible) begin
      assert(!conv_im2col_frontend.request_pending && !conv_im2col_frontend.request_cancel);
      assert(conv_im2col_frontend.u_request_pipeline.o_request_valid && conv_im2col_frontend.request_capture_ready);
      assert(!(conv_im2col_frontend.tile_prepared_valid && conv_im2col_frontend.prepared_single_word &&
               (conv_im2col_frontend.prepared_read_pending || conv_im2col_frontend.prepared_word_ready)));
      assert(!conv_im2col_frontend.u_request_pipeline.future_issue &&
             !conv_im2col_frontend.u_request_pipeline.lookahead_issue &&
             !conv_im2col_frontend.u_request_pipeline.request_preissued);
    end
  end
`endif
endmodule
bind conv_im2col_frontend conv_im2col_frontend_observer''')
    if args.tag_qualified:
        text=replace(text,'''      assert(!(conv_im2col_frontend.tile_prepared_valid && conv_im2col_frontend.prepared_single_word &&
               (conv_im2col_frontend.prepared_read_pending || conv_im2col_frontend.prepared_word_ready)));''',
                     '''      assert(conv_im2col_frontend.request_address_value==conv_im2col_frontend.addr);
      assert(!(conv_im2col_frontend.tile_prepared_valid && conv_im2col_frontend.prepared_single_word &&
               (conv_im2col_frontend.prepared_read_pending || conv_im2col_frontend.prepared_word_ready) &&
               !conv_im2col_frontend.request_direct_tag_distinct));''')
    observer.write_text(text)
    if any(sha(source/name)!=digest for name,digest in hashes.items()): raise RuntimeError('Source changed during copying')
    changed={name:sha(candidate/name) for name in (pipeline,future,frontend,test,observer_name)}
    for name,digest in hashes.items():
        if sha(reference/name)!=digest or sha(candidate/name)!=changed.get(name,digest):
            raise RuntimeError(f'Unexpected source difference: {name}')
    result={'source_manifest':str(manifest_path),'source_manifest_sha256':sha(manifest_path),
            'expanded':args.expanded,'fetch_only':args.fetch_only,'virtual_fetch':args.virtual_fetch,
            'tag_qualified':args.tag_qualified,
            'reference':str(reference),'candidate':str(candidate),'reference_files_sha256':hashes,
            'candidate_modified_sha256':changed,'direct_testbench_sha256':sha(candidate/'verif/conv/frontend/rank_pipeline/tb_request_fallthrough.sv')}
    (out/'manifest.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({key:value for key,value in result.items() if key!='reference_files_sha256'},indent=2),flush=True)


if __name__=='__main__':
    main()
