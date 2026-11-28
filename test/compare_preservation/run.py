#!/usr/bin/env python3
"""比较分组属性选择前后的全部比较结果与坐标范围，并逐位检查四态输入。"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import runpy
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
WIDTHS = (1, 2, 3, 4, 5, 7, 16, 17, 23, 24, 25, 28, 29, 32, 35, 46, 47, 64)
COORDINATE_WIDTHS = (17, 18, 32, 35, 64)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, path):
    with path.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                       stderr=subprocess.STDOUT, check=True, timeout=240)


def comparator(width):
    variants = [
        ('default', {}),
        ('preserved', dict(p_preserve_groups=1)),
        ('equal_output', dict(p_preserve_groups=1, p_preserve_equal_output=0)),
        ('partial_less', dict(p_preserve_groups=1, p_preserve_partial_less=0)),
        ('less_only', dict(p_preserve_groups=1, p_preserve_equal_output=0,
                           p_preserve_partial_less=0)),
        ('parallel', dict(p_preserve_groups=1, p_preserve_equal_output=0,
                          p_preserve_partial_less=0, p_infer_arithmetic=0)),
    ]
    instances = []
    for index, (name, parameters) in enumerate(variants):
        options = [f'.p_width({width})'] + [f'.{key}({value})' for key, value in parameters.items()]
        instances.append('parallel_unsigned_compare #(' + ','.join(options) + ') u_' + name +
                         f'(.i_a,.i_b,.o_less(actual[{2*index+1}]),.o_equal(actual[{2*index}]));')
    for index, parameters in enumerate(({}, dict(p_preserve_groups=1),
                                        dict(p_preserve_groups=1, p_infer_arithmetic=0)), start=6):
        options = [f'.p_width({width})'] + [f'.{key}({value})' for key, value in parameters.items()]
        instances.append('parallel_unsigned_compare_reference #(' + ','.join(options) + ') u_reference_' +
                         str(index) + f'(.i_a,.i_b,.o_less(actual[{2*index+1}]),.o_equal(actual[{2*index}]));')
    return f'''module comparison(input logic [{2*width-1}:0] stimulus,
output logic equivalent,output wire [17:0] actual,expected);
wire [{width-1}:0] i_a,i_b;
assign {{i_a,i_b}}=stimulus;
{chr(10).join(instances)}
assign expected={{9{{i_a<i_b,i_a==i_b}}}};
assign equivalent=actual===expected;
endmodule
''', 2*width, len(variants)


def coordinate(width):
    return f'''module comparison(input logic [{3*width+16}:0] stimulus,
output logic equivalent,output wire [1:0] actual,expected);
wire [{width-1}:0] i_base,i_lower,i_upper;
wire i_block_cross;
wire [15:0] i_limit;
assign {{i_base,i_lower,i_upper,i_block_cross,i_limit}}=stimulus;
conv_coordinate_range #(.p_width({width})) u_range(
 .i_base,.i_lower,.i_upper,.i_block_cross,.o_valid(actual[0]));
conv_coordinate_range_reference #(.p_width({width})) u_reference_range(
 .i_base,.i_lower,.i_upper,.i_block_cross,.o_valid(expected[0]));
conv_coordinate_limit #(.p_width({width})) u_limit(
 .i_coordinate(i_base),.i_limit,.o_valid(actual[1]));
conv_coordinate_limit_reference #(.p_width({width})) u_reference_limit(
 .i_coordinate(i_base),.i_limit,.o_valid(expected[1]));
assign equivalent=actual===expected;
endmodule
''', 3*width+17, 2


def bench(width):
    exhaustive = 1 << (2*width) if width <= 6 else 0
    return f'''module tb;
localparam integer W={width};
logic [W-1:0] stimulus;
bit [W-1:0] seen_zero='0,seen_one='0,seen_x='0,seen_z='0;
wire equivalent;
integer checks=0;
int unsigned random_state=32'h41f3b6d2;
comparison dut(.stimulus,.equivalent);
function automatic int unsigned random_word;
 random_state^=random_state<<13;random_state^=random_state>>17;
 random_state^=random_state<<5;return random_state;
endfunction
function automatic logic value4(input integer value);
 case(value)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
task automatic check_value;
 #1;if(equivalent!==1'b1)$fatal(1,"COMPARE_PRESERVATION sample=%0d input=%h",checks,stimulus);
 for(integer b=0;b<W;b++)case(stimulus[b])
  1'b0:seen_zero[b]=1;1'b1:seen_one[b]=1;1'bx:seen_x[b]=1;1'bz:seen_z[b]=1;
 endcase
 checks++;
endtask
initial begin
 if($bits(stimulus)!=W)$fatal(1,"COMPARE_INPUT_WIDTH");
 for(integer pattern=0;pattern<{exhaustive};pattern++)begin
  for(integer b=0;b<W;b++)stimulus[b]=value4((pattern>>(2*b))&3);
  check_value();
 end
 for(integer kind=0;kind<6;kind++)for(integer b=0;b<W;b++)for(integer value=0;value<4;value++)begin
  for(integer k=0;k<W;k++)begin
   case(kind)
    0:stimulus[k]=0;1:stimulus[k]=1;2:stimulus[k]=1'(k);
    3:stimulus[k]=~1'(k);default:stimulus[k]=1'(random_word());
   endcase
  end
  stimulus[b]=value4(value);check_value();
 end
 for(integer sample=0;sample<8192;sample++)begin
  for(integer b=0;b<W;b++)begin
   stimulus[b]=1'(random_word());
   if((random_word()&15)==0)stimulus[b]=value4(2+(random_word()&1));
  end
  check_value();
 end
 if(!(&seen_zero) || !(&seen_one) || !(&seen_x) || !(&seen_z))
  $fatal(1,"COMPARE_INPUT_COVERAGE");
 $display("COMPARE_PRESERVATION_PASS checks=%0d input_bits=%0d",checks,W);$finish;
end
endmodule
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--jobs', type=int, default=2, choices=(1, 2, 3))
    parser.add_argument('--width', type=int, nargs='*', default=WIDTHS)
    parser.add_argument('--coordinate-width', type=int, nargs='*', default=COORDINATE_WIDTHS)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolve([ROOT/'rtl/common/parallel_unsigned_compare.sv',
        ROOT/'rtl/npu/conv/conv_coordinate_range.sv', ROOT/'rtl/npu/conv/conv_coordinate_limit.sv',
        *sorted((HERE/'reference').glob('*.sv'))], ROOT)
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in sources}
    cases = [(kind, width, mode) for kind, widths in [('compare', args.width),
                                                    ('coordinate', args.coordinate_width)]
             for width in widths for mode in ('generic', 'fpga')]

    def check(item):
        kind, width, mode = item
        folder = out/f'{kind}_{width}_{mode}'
        folder.mkdir(exist_ok=True)
        source, bits, variants = (comparator if kind == 'compare' else coordinate)(width)
        model, tb, script = folder/'comparison.sv', folder/'tb.sv', folder/'proof.ys'
        model.write_text(source)
        tb.write_text(bench(bits))
        flags = ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'] if mode == 'fpga' else []
        script.write_text('read_slang --top comparison '+shlex.join(flags+list(map(str,sources))+[str(model)])+
            '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
            'prep -top comparison -flatten\ncheck -assert\n'
            'sat -verify -prove equivalent 1 -show-inputs -show-outputs\n')
        execute([sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--worker', script], folder/'formal.log')
        assert 'SAT proof finished - no model found: SUCCESS!' in (folder/'formal.log').read_text()
        binary = folder/'simulation.vvp'
        execute(['iverilog','-g2012','-s','tb',*flags,'-o',binary,*sources,model,tb],folder/'compile.log')
        execute(['vvp',binary],folder/'four_state.log')
        match = re.search(r'COMPARE_PRESERVATION_PASS checks=(\d+) input_bits=(\d+)',
                          (folder/'four_state.log').read_text())
        assert match and int(match[2]) == bits
        result = dict(kind=kind,width=width,mode=mode,formal_passed=True,
            four_state_patterns=int(match[1]),input_bits=bits,variants=variants,
            every_input_bit_all_four_states=True,formal_sha256=digest(folder/'formal.log'),
            four_state_sha256=digest(folder/'four_state.log'))
        print(json.dumps(result),flush=True)
        return result

    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        results = list(pool.map(check,cases))
    assert hashes == {str(path.relative_to(ROOT)):digest(path) for path in sources}
    report = dict(passed=True,input_constraints=[],source_sha256=hashes,
                  verification_script_sha256=digest(__file__),cases=results)
    (out/'summary.json').write_text(json.dumps(report,indent=2)+'\n')


if __name__ == '__main__':
    main()
