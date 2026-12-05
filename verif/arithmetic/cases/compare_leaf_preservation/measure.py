#!/usr/bin/env python3
"""用真实输入与输出寄存器测量比较器分组属性的资源和最长组合路径。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
CONFIGURATIONS = [('range',35),('limit',35),('guard',21),('guard',33),('less',16),('default',16)]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, path):
    with path.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                       stderr=subprocess.STDOUT, check=True)


def wrapper(kind, width, current):
    suffix = '' if current else '_reference'
    if kind == 'range':
        expression = f'''conv_coordinate_range{suffix} #(.p_width({width})) u_range(
 .i_base(a_q),.i_lower(b_q),.i_upper(c_q),.i_block_cross(cross_q),.o_valid(value[0]));
assign value[1]=1'b0;'''
    elif kind == 'limit':
        expression = f'''conv_coordinate_limit{suffix} #(.p_width({width})) u_limit(
 .i_coordinate(a_q),.i_limit(b_q[15:0]),.o_valid(value[0]));
assign value[1]=1'b0;'''
    elif kind == 'guard':
        parameters=f'.p_width({width})'+(",.p_preserve_equal_output(1'b0)" if current else '')
        expression=f"""logic unused_equal;
conv_guard_range_compare{suffix} #({parameters}) u_compare(
 .i_a(a_q),.i_b(b_q),.o_less(value[0]),.o_equal(unused_equal));
assign value[1]=1'b0;"""
    else:
        parameters = f'.p_width({width}),.p_preserve_groups(1\'b1),.p_infer_arithmetic(1\'b0)'
        if kind == 'less':
            parameters += ",.p_preserve_equal_output(1'b0),.p_preserve_partial_less(1'b0)"
            if current:parameters += ",.p_preserve_leaf_less(6'b111000)"
        equal = 'unused_equal' if kind == 'less' else 'value[1]'
        expression = f'''logic unused_equal;
parallel_unsigned_compare{suffix} #({parameters}) u_compare(
 .i_a(a_q),.i_b(b_q),.o_less(value[0]),.o_equal({equal}));
''' + ("assign value[1]=1'b0;" if kind == 'less' else '')
    return f'''// 输入操作数和完整公开结果均连接真实寄存器。
module measurement(
 input logic i_clk, // 输入与结果的采样时钟
 input logic [{width-1}:0] i_a, // 第一操作数
 input logic [{width-1}:0] i_b, // 第二操作数或区间下界
 input logic [{width-1}:0] i_c, // 区间上界
 input logic i_cross, // 区间跨越坐标高段
 output logic [1:0] o_value // 公开比较或坐标结果
);
logic [{width-1}:0] a_q,b_q,c_q;
logic cross_q;
wire [1:0] value;
always_ff @(posedge i_clk)begin
 a_q<=i_a;b_q<=i_b;c_q<=i_c;cross_q<=i_cross;o_value<=value;
end
{expression}
endmodule
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--resume', action='store_true')
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    base = [ROOT/'rtl/common/parallel_unsigned_compare.sv',
        ROOT/'rtl/npu/conv/conv_coordinate_range.sv',ROOT/'rtl/npu/conv/conv_coordinate_limit.sv',
        ROOT/'rtl/npu/conv/conv_guard_range_compare.sv',
        *sorted((HERE/'reference').glob('*.sv'))]
    cases = {}
    for kind, width in CONFIGURATIONS:
        for label in ('reference','current'):
            name = f'{kind}_{width}_{label}'
            source = out/(name+'.sv')
            source.write_text(wrapper(kind,width,label=='current'))
            sources = resolve([*base,source],ROOT)
            cases[name] = dict(top='measurement',parameters={},
                options=['-D','SYNTHESIS=1','-D','XILINX_FPGA=1'],
                sources=list(map(str,sources)),configuration='输入和输出均使用真实寄存器')
    config = out/'cases.json'
    config.write_text(json.dumps(cases,ensure_ascii=False,indent=2)+'\n')
    hashes = {str(path):digest(path) for path in resolve(base,ROOT)}
    summary = dict(source_sha256=hashes,scope='complete register-to-register graph',cases={})
    extra = ['--resume'] if args.resume else []
    for name, case in cases.items():
        execute([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--case-config',config,
            '--cases',name,'--out',out,'--through','pre_lut',*extra],out/(name+'_pre.log'))
        mapped = out/(name+'_mapped')
        execute([sys.executable,ROOT/'scripts/fpga/remap_fpga_luts.py','--source',out/name,
            '--out',mapped,'--mode','physical-cost','--delay-target-ps','6667',
            '--wire-delay-ps','300','--max-lut-inputs','8','--discard-abc9-temporaries',*extra],
            out/(name+'_map.log'))
        result = json.loads((mapped/'metrics.json').read_text())
        assert result['paths']['graph_complete']
        assert not result['paths']['combinational_cycle_nodes']
        verification=json.loads((mapped/'verification.json').read_text())
        assert verification['passed']
        summary['cases'][name] = dict(resources=result['resources'],
            longest_register_path_cells=result['paths']['longest_register_path_cells'],
            graph_complete=True,mapping_functionally_verified=True,mapped_sha256=digest(mapped/'mapped.json'))
        print(json.dumps(dict(name=name,logic_lut_cells=result['resources']['logic_lut_cells'],
            longest_register_path_cells=result['paths']['longest_register_path_cells'])),flush=True)
    assert hashes == {str(path):digest(path) for path in resolve(base,ROOT)}
    summary['passed']=True
    (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n')


if __name__=='__main__':
    main()
