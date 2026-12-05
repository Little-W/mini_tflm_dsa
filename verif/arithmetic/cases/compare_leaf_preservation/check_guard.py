#!/usr/bin/env python3
"""检查读取地址比较的完整输出，并覆盖每个输入位的四种逻辑状态。"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import runpy
import shlex
import sys

from run import ROOT, HERE, bench, digest, execute


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolve([ROOT/'rtl/npu/conv/conv_guard_range_compare.sv',
                       HERE/'reference/conv_guard_range_compare_reference.sv',
                       HERE/'reference/parallel_unsigned_compare_reference.sv'], ROOT)
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in sources}
    results = []
    for width in (1, 3, 8, 21, 33, 35):
        for mode in ('generic', 'fpga'):
            folder = out/f'guard_{width}_{mode}'
            folder.mkdir(exist_ok=True)
            model, tb, script = folder/'comparison.sv', folder/'tb.sv', folder/'proof.ys'
            model.write_text(f'''module comparison(input logic [{2*width-1}:0] stimulus,
output logic equivalent,output wire [3:0] actual,expected);
wire [{width-1}:0] i_a,i_b;
wire [1:0] reference_value;
assign {{i_a,i_b}}=stimulus;
conv_guard_range_compare #(.p_width({width})) u_default(
 .i_a,.i_b,.o_less(actual[1]),.o_equal(actual[0]));
conv_guard_range_compare #(.p_width({width}),.p_preserve_equal_output(1'b0)) u_partial(
 .i_a,.i_b,.o_less(actual[3]),.o_equal(actual[2]));
conv_guard_range_compare_reference #(.p_width({width})) u_reference(
 .i_a,.i_b,.o_less(reference_value[1]),.o_equal(reference_value[0]));
assign expected={{2{{reference_value}}}};
assign equivalent=actual===expected;
endmodule
''')
            tb.write_text(bench(2*width))
            flags = ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'] if mode == 'fpga' else []
            script.write_text('read_slang --top comparison '+
                shlex.join(flags+list(map(str,sources))+[str(model)])+
                '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
                'prep -top comparison -flatten\ncheck -assert\n'
                'sat -verify -prove equivalent 1 -show-inputs -show-outputs\n')
            execute([sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--worker', script],
                    folder/'formal.log')
            assert 'SAT proof finished - no model found: SUCCESS!' in (folder/'formal.log').read_text()
            binary = folder/'simulation.vvp'
            execute(['iverilog','-g2012','-s','tb',*flags,'-o',binary,*sources,model,tb],
                    folder/'compile.log')
            execute(['vvp',binary],folder/'four_state.log')
            match = re.search(r'COMPARE_PRESERVATION_PASS checks=(\d+) input_bits=(\d+)',
                              (folder/'four_state.log').read_text())
            assert match and int(match[2]) == 2*width
            result = dict(width=width,mode=mode,formal_passed=True,
                four_state_patterns=int(match[1]),input_bits=2*width,
                every_input_bit_all_four_states=True,full_public_outputs_compared=True,
                formal_sha256=digest(folder/'formal.log'),
                four_state_sha256=digest(folder/'four_state.log'))
            print(json.dumps(result),flush=True)
            results.append(result)
    assert hashes == {str(path.relative_to(ROOT)):digest(path) for path in sources}
    (out/'summary.json').write_text(json.dumps(dict(passed=True,input_constraints=[],
        source_sha256=hashes,verification_script_sha256=digest(__file__),cases=results),
        indent=2)+'\n')


if __name__ == '__main__':
    main()
