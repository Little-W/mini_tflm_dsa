#!/usr/bin/env python3
"""检查完整宽度函数、实际回绕连接及任意保存状态的四态更新。"""
import argparse
import importlib.util
import json
from pathlib import Path
import runpy
import shlex
import sys

from models import HERE, ROOT, GEOMETRY, FRONTEND, configurations, digest, model, unchanged_scope

sys.path.insert(0, str(ROOT/'test/frontend_unused_groups'))
spec = importlib.util.spec_from_file_location('group_check', ROOT/'test/frontend_unused_groups/check.py')
common = importlib.util.module_from_spec(spec)
spec.loader.exec_module(common)


def complete_group_inputs():
    return '''
 // 穷举每个分组的全部四态输入，再穷举三个分组的结果分类。
 for(integer group_index=0;group_index<3;group_index++)begin
  integer group_bits;
  group_bits=group_index==2?4:6;
  for(integer encoded=0;encoded<(1<<(2*group_bits));encoded++)begin
   stimulus='0;
   for(integer bit_index=0;bit_index<group_bits;bit_index++)begin
    case((encoded>>(2*bit_index))&3)
     0:stimulus[group_index*6+bit_index]=1'b0;
     1:stimulus[group_index*6+bit_index]=1'b1;
     2:stimulus[group_index*6+bit_index]=1'bx;
     3:stimulus[group_index*6+bit_index]=1'bz;
    endcase
   end
   check_value();
  end
 end
 for(integer encoded=0;encoded<64;encoded++)begin
  for(integer group_index=0;group_index<3;group_index++)begin
   for(integer bit_index=0;bit_index<(group_index==2?4:6);bit_index++)begin
    case((encoded>>(2*group_index))&3)
     0:stimulus[group_index*6+bit_index]=1'b0;
     1:stimulus[group_index*6+bit_index]=1'b1;
     2:stimulus[group_index*6+bit_index]=1'bx;
     3:stimulus[group_index*6+bit_index]=1'bz;
    endcase
   end
  end
  check_value();
 end
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    scope = unchanged_scope()
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    hashes = {str(path): digest(path) for path in (GEOMETRY, FRONTEND,
              *sorted((HERE/'reference').glob('*')), ROOT/'rtl/npu/conv/im2col/geometry/conv_im2col_wrap_state.sv')}
    rows = []
    for case in configurations():
        folder = out/case['name']
        folder.mkdir(exist_ok=True)
        source = folder/'comparison.sv'
        source.write_text(model(case))
        sources = resolve([source], ROOT)
        hashes.update({str(path): digest(path) for path in sources})
        simulation_sources = []
        for path in sources:
            target = folder/('simulation_'+path.name)
            target.write_text(path.read_text().replace('parameter int unsigned', 'parameter integer')
                              .replace('localparam int unsigned', 'localparam integer'))
            simulation_sources.append(target)
        body = common.bench(case)
        extra = 0
        if case['name'] == 'width_nonzero':
            marker = " stimulus='x;check_value();stimulus='z;check_value();"
            body = body.replace(marker, complete_group_inputs()+marker)
            extra = 8512
        bench = folder/'tb.sv'
        bench.write_text(body)
        checks = 32*sum(width for _, width in case['ports'])+514+extra
        for name, options in (('generic', []), ('fpga', ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'])):
            script = folder/(name+'.ys')
            definitions = options if options else ['-USYNTHESIS', '-UXILINX_FPGA']
            script.write_text(shlex.join(['read_slang', *definitions, '--top', 'comparison', *map(str, sources)])+
                '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
                'prep -top comparison -flatten\ncheck -assert\nsat -verify -prove equivalent 1\n')
            log = folder/(name+'_formal.log')
            common.execute([sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--worker', script], log)
            if 'SAT proof finished - no model found: SUCCESS!' not in log.read_text():
                raise RuntimeError('完整回绕函数证明未完成')
            binary = folder/(name+'.vvp')
            common.execute(['iverilog', '-g2012', *options, '-s', 'tb', '-o', binary,
                            *simulation_sources, bench], folder/(name+'_build.log'))
            run_log = folder/(name+'_four_state.log')
            common.execute(['vvp', binary], run_log)
            if f'UNUSED_GROUPS_PASS checks={checks}' not in run_log.read_text():
                raise RuntimeError('四态回绕结果比较未完成')
            rows.append(dict(name=case['name'], mode=name, output_bits=case['width'], formal_passed=True,
                four_state_comparisons=checks, coverage=common.coverage.result(run_log, dict(case['ports'])),
                formal_log_sha256=digest(log), four_state_log_sha256=digest(run_log)))
            print('ROW_WRAP_PASS', case['name'], name, 'checks='+str(checks), flush=True)
    if any(digest(path) != expected for path, expected in hashes.items()):
        raise RuntimeError('检查期间生产或参考源码发生变化')
    report = dict(passed=True, source_sha256=hashes, unchanged_scope=scope,
                  input_assumptions=[], state_assumptions=[], excluded_outputs=[],
                  formal_properties=len(rows), four_state_comparisons=sum(row['four_state_comparisons'] for row in rows),
                  group_exhaustive_comparisons_per_mode=8512, cases=rows)
    (out/'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')
    print('ROW_WRAP_COMPLETE', report['formal_properties'], report['four_state_comparisons'], flush=True)


if __name__ == '__main__':
    main()
