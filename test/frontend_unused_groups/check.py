#!/usr/bin/env python3
"""检查分组保留属性的完整输出、实际父模块连接和逐位四态输入。"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shlex
import subprocess
import sys

from cases import HERE, ROOT, configurations, model

sys.path.insert(0, str(ROOT / 'test/frontend_pipeline'))
import four_state_coverage as coverage


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, log):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                       stderr=subprocess.STDOUT, timeout=180, check=True)


def bench(case):
    ports = case['ports']
    width = sum(size for _, size in ports)
    names = ','.join(name for name, _ in ports)
    declarations = '\n'.join(f'logic [{size-1}:0] {name};' for name, size in ports)
    return f'''module tb;
{declarations}
logic [{case['width']-1}:0] actual,expected;
logic equivalent;
logic [{width-1}:0] stimulus,context_value;
integer rng=32'h628e9a17;
integer checks=0;
comparison dut(.*);
function automatic integer random_word;
 rng=rng^(rng<<13);rng=rng^(rng>>17);rng=rng^(rng<<5);return rng;
endfunction
''' + coverage.declarations(width) + f'''
task automatic check_value;
 {{{names}}}=stimulus;
 #1;
 if(equivalent!==1'b1)$fatal(1,"Group result mismatch actual=%h expected=%h input=%h",actual,expected,stimulus);
 checks++;
''' + coverage.sample(width) + '''
endtask
initial begin
''' + coverage.initialize(width, names) + f'''
 for(integer context_index=0;context_index<8;context_index++)begin
  for(integer bit_index=0;bit_index<{width};bit_index++)context_value[bit_index]=1'(random_word());
  case(context_index)
   0:context_value='0;1:context_value='1;
   2:for(integer bit_index=0;bit_index<{width};bit_index++)context_value[bit_index]=1'(bit_index);
   3:for(integer bit_index=0;bit_index<{width};bit_index++)context_value[bit_index]=!1'(bit_index);
   default:begin end
  endcase
  for(integer changed_bit=0;changed_bit<{width};changed_bit++)begin
   for(integer state_index=0;state_index<4;state_index++)begin
    stimulus=context_value;
    case(state_index)
     0:stimulus[changed_bit]=1'b0;1:stimulus[changed_bit]=1'b1;
     2:stimulus[changed_bit]=1'bx;3:stimulus[changed_bit]=1'bz;
    endcase
    check_value();
   end
  end
 end
 for(integer sample=0;sample<512;sample++)begin
  for(integer bit_index=0;bit_index<{width};bit_index++)begin
   case(random_word()&3)
    0:stimulus[bit_index]=1'b0;1:stimulus[bit_index]=1'b1;
    2:stimulus[bit_index]=1'bx;3:stimulus[bit_index]=1'bz;
   endcase
  end
  check_value();
 end
 stimulus='x;check_value();stimulus='z;check_value();
''' + coverage.finish(width) + '''
 $display("UNUSED_GROUPS_PASS checks=%0d",checks);
 $finish;
end
endmodule
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--cases', nargs='*')
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))['with_dependencies']
    source_hashes = {}
    rows = []
    inputs = [ROOT / 'rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv', ROOT / 'rtl/npu/conv/im2col/stream/conv_im2col_stream.sv']
    for path in inputs:
        source_hashes[str(path)] = digest(path)
    for case in configurations():
        if args.cases and case['name'] not in args.cases:
            continue
        folder = out / case['name']
        folder.mkdir(exist_ok=True)
        source = folder / 'comparison.sv'
        source.write_text(model(case))
        sources = resolve([source, *sorted((HERE / 'reference').glob('*.sv'))], ROOT)
        simulation_sources = []
        for path in sources:
            source_hashes[str(path)] = digest(path)
            copy = folder / ('simulation_' + path.name)
            copy.write_text(path.read_text().replace('parameter int unsigned', 'parameter integer')
                            .replace('localparam int unsigned', 'localparam integer'))
            simulation_sources.append(copy)
        testbench = folder / 'tb.sv'
        testbench.write_text(bench(case))
        for mode, definitions in (('generic', []), ('fpga', ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'])):
            script = folder / (mode + '.ys')
            read_options = definitions if definitions else ['-USYNTHESIS', '-UXILINX_FPGA']
            script.write_text(shlex.join(['read_slang', *read_options, '--top', 'comparison', *map(str, sources)])+
                '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
                'prep -top comparison -flatten\ncheck -assert\nsat -verify -prove equivalent 1\n')
            log = folder / (mode + '_formal.log')
            execute([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--worker', script], log)
            if 'SAT proof finished - no model found: SUCCESS!' not in log.read_text():
                raise RuntimeError('全部输出形式比较未完成')
            binary = folder / (mode + '.vvp')
            execute(['iverilog', '-g2012', *definitions, '-s', 'tb', '-o', binary,
                     *simulation_sources, testbench], folder / (mode + '_build.log'))
            run_log = folder / (mode + '_four_state.log')
            execute(['vvp', binary], run_log)
            checks = 32*sum(size for _, size in case['ports'])+514
            if f'UNUSED_GROUPS_PASS checks={checks}' not in run_log.read_text():
                raise RuntimeError('四态输出比较未完成')
            rows.append(dict(name=case['name'], mode=mode, output_bits=case['width'], formal_passed=True,
                four_state_comparisons=checks, coverage=coverage.result(run_log, dict(case['ports'])),
                formal_log_sha256=digest(log), four_state_log_sha256=digest(run_log)))
        print('UNUSED_GROUPS_PASS', case['name'], flush=True)
        (out / 'progress.json').write_text(json.dumps(rows, ensure_ascii=False, indent=2)+'\n')
    if any(digest(path) != expected for path, expected in source_hashes.items()):
        raise RuntimeError('检查期间输入源码发生变化')
    report = dict(passed=True, reference_revision='737cf568', input_assumptions=[],
                  selection_encoding_assumptions=[], excluded_outputs=[], excluded_state=[],
                  source_sha256=source_hashes, cases=rows, formal_properties=len(rows),
                  four_state_comparisons=sum(row['four_state_comparisons'] for row in rows))
    (out / 'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')
    print(f'UNUSED_GROUPS_COMPLETE formal={len(rows)} four_state={report["four_state_comparisons"]}', flush=True)


if __name__ == '__main__':
    main()
