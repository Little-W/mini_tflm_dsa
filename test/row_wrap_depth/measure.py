#!/usr/bin/env python3
"""测量宽度判断及实际回绕寄存器之间的完整路径。"""
import argparse
import gzip
import hashlib
import importlib.util
import json
from pathlib import Path
import runpy
import sys

from models import ROOT, HERE, GEOMETRY, FRONTEND, PORTS, connected_module, digest, unchanged_scope

sys.path.insert(0, str(ROOT/'test/frontend_unused_groups'))
spec = importlib.util.spec_from_file_location('group_measure', ROOT/'test/frontend_unused_groups/measure.py')
common = importlib.util.module_from_spec(spec)
spec.loader.exec_module(common)
sys.path.insert(0, str(ROOT/'scripts/fpga'))
from netlist_metrics import connected_paths, register_origins


def wrapper(current):
    label = 'current' if current else 'reference'
    ports = [(name, width) for name, width in PORTS if name != 'saved_wrap']
    declarations = '\n'.join(f' input logic [{width-1}:0] {name}, // {name} 的完整输入'
                             for name, width in ports)
    registers = '\n'.join(f'logic [{width-1}:0] r_{name};' for name, width in ports)
    assignments = '\n'.join(f' r_{name}<={name};' for name, _ in ports)
    connections = ','.join(f'.{name}(r_{name})' for name, _ in ports)
    return f'''// 保存全部输入和组合结果，并保留生产回绕寄存器的真实更新路径。
module measurement(
 input logic clk, // 输入与生产回绕状态的采样时钟
{declarations}
 output logic [75:0] o_result // 完整位置、行候选和生产回绕状态
);
{registers}
logic [75:0] result;
always_ff @(posedge clk)begin
{assignments}
 o_result[75:3]<=result[75:3];
end
assign o_result[2:0]=result[2:0];
connected_{label} u_model(.clk(clk),{connections},.result(result));
endmodule
''' + connected_module(current, 1, physical=True)


def width_wrapper(current):
    expression = 'conv_output_width_nonzero u_width(.i_width(width_q),.o_nonzero(nonzero));' if current else \
        "assign nonzero=width_q!=16'd0;"
    return f'''// 保存完整宽度与非零结果，观察全部输入位到结果的组合级数。
module measurement(
 input logic clk, // 采样时钟
 input logic [15:0] width_value, // 完整输出宽度
 output logic result // 已保存的非零结果
);
logic [15:0] width_q;
logic nonzero;
always_ff @(posedge clk)begin width_q<=width_value;result<=nonzero;end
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
    scope = unchanged_scope()
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    hashes = {str(path): digest(path) for path in (GEOMETRY, FRONTEND, *sorted((HERE/'reference').glob('*')))}
    cases = {}
    for current in (False, True):
        label = 'current' if current else 'reference'
        for kind in ('width', 'connected'):
            name = kind+'_'+label
            source = out/(name+'.sv')
            source.write_text(width_wrapper(current) if kind == 'width' else wrapper(current))
            sources = resolve([source], ROOT)
            hashes.update({str(path): digest(path) for path in sources})
            cases[name] = dict(top='measurement', parameters={}, sources=list(map(str, sources)),
                options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1'], configuration='完整输入和结果寄存器及生产回绕寄存器')
    config = out/'cases.json'
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2)+'\n')
    rows = {}
    compressed_path = out/'compressed_files.json'
    compressed = json.loads(compressed_path.read_text()) if args.resume and compressed_path.exists() else []
    for name in cases:
        mapped = out/(name+'_mapped')
        reusable = args.resume and (mapped/'metrics.json').exists()
        if reusable:
            manifest = json.loads((out/'pre'/name/'manifest.json').read_text())
            for path, expected in manifest['sources_sha256'].items():
                if digest(ROOT/path) != expected:
                    raise RuntimeError('已保存映射的输入源码发生变化：'+path)
        else:
            common.execute([sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--case-config', config,
                '--cases', name, '--out', out/'pre', '--through', 'pre_lut'], out/(name+'_pre.log'))
            common.execute([sys.executable, ROOT/'scripts/fpga/remap_fpga_luts.py', '--source', out/'pre'/name,
                '--out', mapped, '--mode', 'physical-cost', '--delay-target-ps', '6667',
                '--wire-delay-ps', '300', '--max-lut-inputs', '8', '--discard-abc9-temporaries'], out/(name+'_map.log'))
        metrics = json.loads((mapped/'metrics.json').read_text())
        if not metrics['paths']['graph_complete'] or metrics['paths']['combinational_cycle_nodes']:
            raise RuntimeError('完整映射图未完成或包含组合环路')
        mapped_bytes = (mapped/'mapped.json').read_bytes() if (mapped/'mapped.json').exists() else \
            gzip.decompress((mapped/'mapped.json.gz').read_bytes())
        row = dict(resources=metrics['resources'], longest_register_path_cells=metrics['paths']['longest_register_path_cells'],
                   mapped_sha256=hashlib.sha256(mapped_bytes).hexdigest(), graph_complete=True)
        if name.startswith('connected'):
            design = json.loads(mapped_bytes)
            module = design['modules']['measurement']
            pre_lut = out/'pre'/name/'pre_lut.il'
            if not pre_lut.exists():
                pre_lut = pre_lut.with_name(pre_lut.name+'.gz')
            for cell, origin in register_origins(pre_lut).items():
                if cell in module['cells']:
                    module['cells'][cell].setdefault('attributes', {})['fpga_register_origin'] = origin
            targeted = {}
            for source in ('r_output_width', 'r_cfg_width'):
                paths = connected_paths(module, limit=5, group_limit=5,
                    root_filter=lambda n,c,p,s=source: c.get('attributes',{}).get('fpga_register_origin','').startswith(s+' '),
                    sink_filter=lambda n,c,p: 'u_wrap_state.o_wrap' in c.get('attributes',{}).get('fpga_register_origin',''))
                if not paths['graph_complete']:
                    raise RuntimeError('输出宽度到回绕寄存器的图未完成')
                if not paths['register_to_register_paths']:
                    raise RuntimeError('未找到输出宽度到实际回绕寄存器的路径')
                targeted[source] = paths
            (mapped/'width_to_wrap_paths.json').write_text(json.dumps(targeted, ensure_ascii=False, indent=2)+'\n')
            row['width_to_wrap_depth'] = {key: value['longest_register_path_cells'] for key,value in targeted.items()}
        rows[name] = row
        common.compress_completed(out/'pre'/name, compressed)
        common.compress_completed(mapped, compressed)
        (out/'compressed_files.json').write_text(json.dumps(compressed, ensure_ascii=False, indent=2)+'\n')
        print(name, row['resources']['logic_lut_cells'], row['longest_register_path_cells'], row.get('width_to_wrap_depth'), flush=True)
    if any(digest(path) != expected for path, expected in hashes.items()):
        raise RuntimeError('映射期间源文件发生变化')
    report = dict(passed=True, source_sha256=hashes, unchanged_scope=scope, cases=rows)
    (out/'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')


if __name__ == '__main__':
    main()
