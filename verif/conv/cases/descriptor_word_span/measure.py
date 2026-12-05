#!/usr/bin/env python3
"""用输入和结果寄存器测量数据字范围检查的完整组合级数。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolver = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    cases, hashes = {}, {}
    for shift in (3, 4):
        for reference in (True, False):
            name = f'word{1 << shift}_' + ('reference' if reference else 'current')
            expression = (f"assign result=(32'(offset_q)+bytes_q <= 32'd{1 << shift});" if reference else
                          f'conv_descriptor_word_span #(.p_word_shift({shift})) u_span(\n'
                          ' .i_offset(offset_q),.i_bytes(bytes_q),.o_inside(result));')
            source = out/(name + '.sv')
            source.write_text(f'''// 完整输入和公开结果均连接寄存器。
module word_span_measure(
 input logic i_clk, // 计算输入和结果的采样时钟
 input logic [{shift-1}:0] i_offset, // 数据字中的字节偏移
 input logic [31:0] i_bytes, // 未限定范围的完整字节数
 output logic o_inside // 保存后的完整范围比较结果
);
logic [{shift-1}:0] offset_q;
logic [31:0] bytes_q;
logic result;
always_ff @(posedge i_clk)begin offset_q<=i_offset;bytes_q<=i_bytes;o_inside<=result;end
{expression}
endmodule
''')
            sources = resolver([source], ROOT)
            cases[name] = dict(top='word_span_measure', parameters={},
                               configuration='完整偏移、字节数和范围结果均寄存',
                               options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1'],
                               sources=list(map(str, sources)))
            hashes.update({str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in sources})
    config = out/'cases.json'
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2) + '\n')
    results = {}
    for name in cases:
        mapped = out/name
        commands = [[sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--case-config', config,
                     '--cases', name, '--out', out/'pre', '--through', 'pre_lut'],
                    [sys.executable, ROOT/'scripts/fpga/remap_fpga_luts.py', '--source', out/'pre'/name,
                     '--out', mapped, '--mode', 'physical-cost', '--delay-target-ps', '6667',
                     '--wire-delay-ps', '300', '--max-lut-inputs', '8', '--discard-abc9-temporaries']]
        for index, command in enumerate(commands):
            with (out/f'{name}_{index}.log').open('w') as stream:
                subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                               stderr=subprocess.STDOUT, check=True)
        metrics = json.loads((mapped/'metrics.json').read_text())
        verification = json.loads((mapped/'verification.json').read_text())
        if not metrics['paths']['graph_complete'] or not verification['passed']:
            raise RuntimeError('完整寄存器间组合图或映射功能检查未完成')
        results[name] = dict(resources=metrics['resources'], paths=metrics['paths'],
                             mapping_functionally_verified=True)
        print(name, metrics['resources']['logic_lut_cells'],
              metrics['paths']['longest_register_path_cells'], flush=True)
    if any(hashlib.sha256(Path(p).read_bytes()).hexdigest() != value for p, value in hashes.items()):
        raise RuntimeError('测量期间输入源码发生变化')
    (out/'summary.json').write_text(json.dumps(dict(passed=True, source_sha256=hashes, cases=results,
        clock_target_ps=6667, wire_delay_ps=300), ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
