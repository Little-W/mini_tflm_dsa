#!/usr/bin/env python3
"""验证下游接收能力在描述符接收末级参与的完整关系。"""
from pathlib import Path
import hashlib
import json
import sys
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'test/frontend_pipeline'))
import check_descriptor_selection as verification
import check_response_admission as original


def cases():
    for name,ports,body,directed in original.cases():
        if name not in ('response_connected0','response_connected1','response_commit_connected'):
            continue
        body='logic [2:0] unused_base,unused_commit;\n'+body
        body=body.replace('.o_base(candidate_base),.o_commit(candidate_commit),.o_early(candidate_early)',
                          '.o_base(unused_base),.o_commit(unused_commit),.o_early(candidate_early),.o_unready_base(candidate_base),.o_unready_commit(candidate_commit)')
        body=body.replace('conv_descriptor_response_admission #','conv_descriptor_run_admission #')
        body=body.replace('.i_commit_context(candidate_commit)', '.i_check(i_state[4])')
        body=body.replace('.i_static_ready,.i_row_last,.i_error,','.i_static_ready,.i_row_last,.i_error,.i_write_ready,')
        yield name+'_late',ports,body,directed
    ports=[('i_current',4,'[3:0]'),('i_check',1,''),('i_read_pending',1,''),('i_word_source',3,'[2:0]'),
           ('i_write_ready',1,''),('i_row_last',1,''),('i_select',3,'[2:0]')]
    body="""logic [3:0] reference_mode;
logic [7:0] candidate,reference_value;
logic [2:0] unused_base,unused_commit;
logic unused_early;
always_comb begin
 reference_mode=i_current;
 if(i_check)begin
  if(i_read_pending)reference_mode=4'b1000;
  else if(|i_word_source)reference_mode=i_word_source[0] ? 4'b0100 : 4'b0010;
  else reference_mode=4'b0000;
 end
end
assign reference_value={2'b00,i_row_last && reference_mode[3],i_row_last && (|reference_mode[2:1]),reference_mode[0],
 i_row_last && reference_mode[3],i_row_last && (|reference_mode[2:1]),i_current[0]};
assign candidate[7:6]=2'b00;
conv_descriptor_phase_context u_candidate(.i_current,.i_check,.i_read_pending,.i_word_source,.i_write_ready,.i_row_last,
 .o_base(unused_base),.o_commit(unused_commit),.o_early(unused_early),.o_unready_base(candidate[2:0]),.o_unready_commit(candidate[5:3]));
assign actual=candidate[i_select];
assign expected=reference_value[i_select];
"""
    yield 'phase_unready',ports,body,''


if __name__=='__main__':
    frontend=ROOT/'rtl/npu/conv/conv_im2col_frontend.sv'
    source=frontend.read_text()
    for part in ['conv_descriptor_run_admission #','.i_write_ready(wr_ready)',
                 '.o_unready_base(phase_o_unready_base)', '.i_check(phase_i_check)',
                 '{phase_o_unready_base[0], phase_o_unready_base[1], phase_o_unready_base[2]}']:
        if part not in source:raise RuntimeError('前端接收条件连接与验证模型不一致：'+part)
    before=hashlib.sha256(frontend.read_bytes()).hexdigest()
    verification.cases=cases
    verification.main()
    if hashlib.sha256(frontend.read_bytes()).hexdigest()!=before:raise RuntimeError('前端连接在验证期间发生变化')
    out=Path(sys.argv[sys.argv.index('--out')+1])
    summary=json.loads((out/'summary.json').read_text())
    summary['source_sha256'][str(frontend.relative_to(ROOT))]=before
    (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n')
