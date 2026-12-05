#!/usr/bin/env python3
"""比较 IA 坐标更新的完整结果，覆盖全部输入及相邻坐标保留选项。"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import runpy
import shlex
import sys

ROOT=Path(__file__).resolve().parents[2]
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT/'test/compare_leaf_preservation'))
from run import bench,digest,execute


def model(width,low):
    instances=[]
    for index,preserve in enumerate((0,1)):
        instances.append(f'''ia_ordered_coordinate_same #(.p_width({width}),.p_low_width({low}),
 .p_preserve_increment_groups({preserve})) u_same_{preserve}(
 .i_base_a(base),.i_base_b(next_base),.i_offset(offset),.o_equal(actual[{2*index}]));
ia_ordered_coordinate_update #(.p_width({width}),.p_low_width({low}),
 .p_preserve_increment_groups({preserve})) u_update_{preserve}(
 .i_update(update_value),.i_base(base),.i_next_base(next_base),.i_offset(offset),.o_equal(actual[{2*index+1}]));
''')
    return f'''module comparison(input logic [{3*width}:0] stimulus,
output logic equivalent,output wire [3:0] actual,expected);
wire [{width-1}:0] base,next_base,offset;
wire update_value;
wire [1:0] reference_value;
assign {{update_value,base,next_base,offset}}=stimulus;
{''.join(instances)}
ia_ordered_coordinate_same_reference #(.p_width({width}),.p_low_width({low})) u_same_reference(
 .i_base_a(base),.i_base_b(next_base),.i_offset(offset),.o_equal(reference_value[0]));
ia_ordered_coordinate_update_reference #(.p_width({width}),.p_low_width({low})) u_update_reference(
 .i_update(update_value),.i_base(base),.i_next_base(next_base),.i_offset(offset),.o_equal(reference_value[1]));
assign expected={{2{{reference_value}}}};
assign equivalent=actual===expected;
endmodule
'''


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',required=True,type=Path)
    args=parser.parse_args();out=args.out.resolve();out.mkdir(parents=True,exist_ok=True)
    resolve=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    sources=resolve([ROOT/'rtl/npu/loaders/ia/ia_ordered_coordinate_update.sv',
        *sorted((HERE/'reference').glob('*.sv'))],ROOT)
    tracked=sources+[ROOT/'rtl/npu/loaders/ia/ia_loader.sv',ROOT/'rtl/npu/loaders/ia/ia_loader_ctrl.sv']
    hashes={str(p.relative_to(ROOT)):digest(p) for p in tracked}
    parent=(ROOT/'rtl/npu/loaders/ia/ia_loader.sv').read_text()
    instance=re.search(r'ia_ordered_coordinate_update #\(([^;]+?)\) u_demand_q0_update\s*\(([^;]+?)\);',parent,re.S)
    assert instance and ".p_preserve_increment_groups(1'b0)" in instance[1]
    assert '.i_offset(request_q0)' in instance[2]
    request=re.search(r'assign request_q0 = [^;]+;',
                      (ROOT/'rtl/npu/loaders/ia/ia_loader_ctrl.sv').read_text())
    assert request and '<< LOG2_SIZE' in request[0]
    records=[]
    for width,low in ((8,2),(8,4),(16,4),(32,0),(32,3),(32,4),(64,4)):
        for mode,flags in [('generic',[]),('fpga',['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
            folder=out/f'width{width}_low{low}_{mode}';folder.mkdir(exist_ok=True)
            source,tb,ys=folder/'comparison.sv',folder/'tb.sv',folder/'proof.ys'
            source.write_text(model(width,low));tb.write_text(bench(3*width+1))
            ys.write_text('read_slang --top comparison '+shlex.join(flags+list(map(str,sources))+[str(source)])+
                '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
                'prep -top comparison -flatten\ncheck -assert\nsat -verify -prove equivalent 1\n')
            execute([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--worker',ys],folder/'formal.log')
            assert 'SAT proof finished - no model found: SUCCESS!' in (folder/'formal.log').read_text()
            binary=folder/'simulation.vvp'
            execute(['iverilog','-g2012','-s','tb',*flags,'-o',binary,*sources,source,tb],folder/'compile.log')
            execute(['vvp',binary],folder/'four_state.log')
            match=re.search(r'COMPARE_PRESERVATION_PASS checks=(\d+) input_bits=(\d+)',(folder/'four_state.log').read_text())
            assert match and int(match[2])==3*width+1
            record=dict(width=width,low_width=low,mode=mode,formal_passed=True,
                input_bits=3*width+1,four_state_patterns=int(match[1]),every_input_bit_all_four_states=True,
                formal_sha256=digest(folder/'formal.log'),four_state_sha256=digest(folder/'four_state.log'))
            records.append(record);print(json.dumps(record),flush=True)
    assert hashes=={str(p.relative_to(ROOT)):digest(p) for p in tracked}
    (out/'summary.json').write_text(json.dumps(dict(passed=True,input_constraints=[],
        source_sha256=hashes,verification_script_sha256=digest(__file__),
        production_instance=instance[0],request_coordinate_expression=request[0],cases=records),
        ensure_ascii=False,indent=2)+'\n')


if __name__=='__main__':
    main()
