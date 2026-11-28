#!/usr/bin/env python3
"""测量完整 IA 坐标更新及生产归约偏移连接的实际寄存器间组合路径。"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import runpy
import subprocess
import sys

from check import ROOT,HERE,digest


def wrapper(low,aligned,reference):
    module='ia_ordered_coordinate_update'+('_reference' if reference else '')
    parameters=f'.p_width(32),.p_low_width({low})'+('' if reference else ",.p_preserve_increment_groups(1'b0)")
    return f'''// 输入与完整比较结果均在同一时钟边沿保存。
module measurement(
 input logic i_clk, // 坐标比较采样时钟
 input logic i_update, // 接收新的坐标基值
 input logic [31:0] i_base, // 当前坐标基值
 input logic [31:0] i_next_base, // 待接收的坐标基值
 input logic [31:0] i_offset, // 原始请求偏移或归约分块编号
 output logic o_equal // 配置更新前后是否指向相同分块
);
logic update_q;
logic [31:0] base_q,next_base_q,offset_q;
wire [31:0] request_offset={('offset_q << '+str(low)) if aligned else 'offset_q'};
wire result;
always_ff @(posedge i_clk)begin
 update_q<=i_update;base_q<=i_base;next_base_q<=i_next_base;offset_q<=i_offset;o_equal<=result;
end
{module} #({parameters}) u_coordinate(
 .i_update(update_q),.i_base(base_q),.i_next_base(next_base_q),.i_offset(request_offset),.o_equal(result));
endmodule
'''


def execute(command,path):
    with path.open('w') as log:
        subprocess.run(list(map(str,command)),cwd=ROOT,stdout=log,stderr=subprocess.STDOUT,check=True)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',required=True,type=Path)
    args=parser.parse_args();out=args.out.resolve();out.mkdir(parents=True,exist_ok=True)
    resolve=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    cases={};hashes={}
    for low,aligned in ((3,True),(4,True),(4,False)):
        for reference in (True,False):
            name=f'low{low}_'+('aligned' if aligned else 'complete')+'_'+('reference' if reference else 'current')
            source=out/(name+'.sv');source.write_text(wrapper(low,aligned,reference))
            sources=resolve([source,*sorted((HERE/'reference').glob('*.sv'))],ROOT)
            cases[name]=dict(top='measurement',parameters={},options=['-D','SYNTHESIS=1','-D','XILINX_FPGA=1'],
                sources=list(map(str,sources)),configuration='完整计算输入与结果寄存器')
            hashes.update({str(p):digest(p) for p in sources})
    config=out/'cases.json';config.write_text(json.dumps(cases,ensure_ascii=False,indent=2)+'\n')
    records={}
    for name in cases:
        execute([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--case-config',config,
            '--cases',name,'--out',out/'pre','--through','pre_lut'],out/(name+'_pre.log'))
        mapped=out/(name+'_mapped')
        execute([sys.executable,ROOT/'scripts/fpga/remap_fpga_luts.py','--source',out/'pre'/name,
            '--out',mapped,'--mode','physical-cost','--delay-target-ps','6667',
            '--wire-delay-ps','300','--max-lut-inputs','8','--discard-abc9-temporaries'],out/(name+'_map.log'))
        metrics=json.loads((mapped/'metrics.json').read_text())
        assert metrics['paths']['graph_complete'] and not metrics['paths']['combinational_cycle_nodes']
        assert json.loads((mapped/'verification.json').read_text())['passed']
        records[name]=dict(resources=metrics['resources'],paths=metrics['paths'],
            mapping_functionally_verified=True,mapped_sha256=digest(mapped/'mapped.json'))
        print(json.dumps(dict(name=name,logic_lut=metrics['resources']['logic_lut_cells'],
            max_depth=metrics['paths']['longest_register_path_cells'])),flush=True)
    assert hashes=={p:digest(p) for p in hashes}
    (out/'summary.json').write_text(json.dumps(dict(passed=True,source_sha256=hashes,
        clock_target_ps=6667,wire_delay_ps=300,cases=records),ensure_ascii=False,indent=2)+'\n')


if __name__=='__main__':
    main()
