#!/usr/bin/env python3
"""综合完整请求流水级，统计字段保存条件和地址来源选择的实际连接深度。"""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / 'scripts/fpga'))
from netlist_metrics import connected_paths, register_origins


def run(command, log):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), stdout=stream, stderr=subprocess.STDOUT,
                       cwd=ROOT, check=True)


def inspect(folder, label, top):
    path = folder / (label + '_mapped/mapped.json')
    module = json.loads(path.read_text())['modules'][top]
    for name, origin in register_origins(folder / label / 'pre_lut.il', top).items():
        if name in module['cells']:
            module['cells'][name].setdefault('attributes', {})['fpga_register_origin'] = origin
    # 提前请求覆盖标志只添加图观察端点，保留生产综合的原始资源统计。
    preissued = module['netnames'].get('lookahead_preissued')
    if preissued is not None:
        module['ports']['lookahead_preissued'] = dict(direction='output', bits=preissued['bits'])
    next_bit = max(bit for cell in module['cells'].values() for bits in cell['connections'].values()
                   for bit in bits if isinstance(bit, int)) + 1
    # 端口观察寄存器仅作为图算法的起终点，资源来自原始生产网表。
    for name, port in module['ports'].items():
        if name in ('i_clk', 'i_rst_n'):
            continue
        is_input = port['direction'] == 'input'
        for index, bit in enumerate(port['bits']):
            module['cells'][f'observe_{name}_{index}'] = dict(
                type='FDRE', parameters={}, attributes={'fpga_register_origin': 'port.' + name},
                port_directions=dict(C='input', CE='input', R='input', D='input', Q='output'),
                connections=dict(C=module['ports']['i_clk']['bits'], CE=['1'], R=['0'],
                                 D=[next_bit if is_input else bit], Q=[bit if is_input else next_bit]))
            next_bit += 1
    targets = [
        ('i_request_valid', 'port.o_capture_ready', 'D'),
        ('i_request_valid', 'o_progress', 'CE'),
        ('i_request_valid', 'o_address', 'CE'),
        ('i_address', 'o_address', 'D'),
        ('i_seed_address', 'o_address', 'D'),
        ('i_pixel', 'u_request_index_register.pixel_q', 'D'),
        ('i_seed_pixel', 'u_request_index_register.pixel_q', 'D'),
        ('i_row_eligible', 'o_address', 'D'),
        ('i_row_eligible', 'u_request_index_register.pixel_q', 'D'),
        ('i_row_eligible', 'o_progress', 'CE'),
        ('i_configuration', 'o_address', 'D'),
        ('i_configuration', 'o_progress', 'CE'),
        ('i_tile_commit', 'port.lookahead_preissued', 'D'),
        ('i_tile_commit', 'port.o_request_ready', 'D'),
    ]
    results = {}
    for source, target, port in targets:
        key = source + '_to_' + target + '_' + port
        if target == 'port.lookahead_preissued' and preissued is None:
            results[key] = None
            continue
        def root_filter(name, cell, pin):
            return cell.get('attributes', {}).get('fpga_register_origin') == 'port.' + source

        def sink_filter(name, cell, pin):
            origin = cell.get('attributes', {}).get('fpga_register_origin', '')
            return pin == port and (origin == target or origin.startswith(target + ' '))

        report = connected_paths(module, limit=4, group_limit=4,
                                 root_filter=root_filter, sink_filter=sink_filter)
        assert report['graph_complete'] and not report['combinational_cycle_nodes']
        (folder / (label + '_' + key + '.json')).write_text(json.dumps(report, indent=2) + '\n')
        results[key] = report['longest_register_path_cells']
    metrics = json.loads((folder / (label + '_mapped/metrics.json')).read_text())
    complete = connected_paths(module, limit=20, group_limit=20,
        sink_filter=lambda name, cell, pin: not name.startswith('observe_') and pin in ('D', 'CE'))
    assert complete['graph_complete'] and not complete['combinational_cycle_nodes']
    (folder / (label + '_all_inputs_and_state.json')).write_text(json.dumps(complete, indent=2) + '\n')
    return dict(paths=results, resources=metrics['resources'],
                longest_register_path_cells=metrics['paths']['longest_register_path_cells'],
                all_inputs_and_state_to_register_depth=complete['longest_register_path_cells'],
                graph_complete=metrics['paths']['graph_complete'],
                mapped_sha256=hashlib.sha256(path.read_bytes()).hexdigest())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--resume', action='store_true')
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))['with_dependencies']
    parameters = dict(p_size=16, p_word_shift=3, p_response_depth=2, p_registered=1, p_lookahead=1)
    cases = {}
    for label, top, source in [
        ('reference', 'conv_im2col_request_pipeline_reference',
         HERE / 'reference/conv_im2col_request_pipeline_reference.sv'),
        ('current', 'conv_im2col_request_pipeline', ROOT / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv'),
    ]:
        sources = [ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv', source]
        if label == 'reference':
            sources.append(HERE / 'reference/conv_im2col_request_payload_reference.sv')
            sources.append(HERE / 'reference/conv_im2col_row_lookahead_reference.sv')
        sources = resolve(sources, ROOT)
        cases[label] = dict(top=top, parameters=parameters,
            options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1'] +
                    [f'-G{key}={value}' for key, value in parameters.items()],
            sources=list(map(str, sources)), configuration='完整请求流水级，普通请求与连续读取同时保留')
    config = out / 'cases.json'
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2) + '\n')
    extra = ['--resume'] if args.resume else []
    summary = {}
    for label, case in cases.items():
        run([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--case-config', config,
             '--cases', label, '--out', out, '--through', 'pre_lut', *extra], out / (label + '_pre.log'))
        run([sys.executable, ROOT / 'scripts/fpga/remap_fpga_luts.py', '--source', out / label,
             '--out', out / (label + '_mapped'), '--mode', 'physical-cost',
             '--delay-target-ps', '6667', '--wire-delay-ps', '300', '--max-lut-inputs', '8',
             '--discard-abc9-temporaries', *extra], out / (label + '_map.log'))
        summary[label] = inspect(out, label, case['top'])
        print(label, json.dumps(summary[label]), flush=True)
    (out / 'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
