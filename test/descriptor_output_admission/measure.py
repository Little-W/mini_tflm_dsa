#!/usr/bin/env python3
"""测量实际阶段条件和下游接收能力至描述符接收、提交结果的完整路径。"""
from pathlib import Path
import argparse
import hashlib
import json
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
FIELDS = ['i_static_ready', 'i_prepared_valid', 'i_error', 'i_write_ready',
          'i_row_last', 'i_chunk_end', 'i_fast', 'i_configure', 'i_success', 'i_failure']


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def wrapper(registered, reference):
    suffix = '_reference' if reference else ''
    base = 'phase_base' if reference else 'unready_base'
    commit = 'phase_commit' if reference else 'unready_commit'
    phase_extra = '' if reference else ',.o_unready_base(unready_base),.o_unready_commit(unready_commit)'
    admission_module = 'conv_descriptor_response_admission_reference' if reference else 'conv_descriptor_run_admission'
    admission_ready = '' if reference else '.i_write_ready,'
    fields = '\n'.join(f'wire {field}=value_q[{index}];' for index, field in enumerate(FIELDS))
    return f'''// 所有阶段条件与下游接收能力先寄存，公开接收、提交结果再寄存。
module admission_measure(
 input logic i_clk, // 输入与结果的采样时钟
 input logic [18:0] i_value, // 阶段、配置和输出接收的完整独立条件
 output logic [1:0] o_result // 描述符接收与提交结果
);
logic [18:0] value_q;
logic [1:0] result;
logic [2:0] phase_base,phase_commit,unready_base,unready_commit;
logic phase_early;
always_ff @(posedge i_clk)begin value_q<=i_value;o_result<=result;end
{fields}
conv_descriptor_phase_context{suffix} u_phase(
 .i_current(value_q[13:10]),.i_check(value_q[14]),.i_read_pending(value_q[15]),
 .i_word_source(value_q[18:16]),.i_write_ready,.i_row_last,
 .o_base(phase_base),.o_commit(phase_commit),.o_early(phase_early){phase_extra});
{admission_module} #(.p_register_descriptor({registered})) u_admission(
 .i_static_ready,.i_prepared_valid,.i_error,.i_row_last,.i_chunk_end,.i_fast,.i_configure,.i_success,.i_failure,
 .i_early_output(phase_early),{admission_ready}.i_idle_context({base}[0]),
 .i_saved_output({base}[1]),.i_response_output({base}[2]),{'.i_commit_context('+commit+')' if reference else '.i_check(value_q[14])'},
 .o_ready(result[0]),.o_commit(result[1]));
endmodule
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    out = parser.parse_args().out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolver = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))
    cases, hashes = {}, {}
    for registered in (0, 1):
        for reference in (True, False):
            name = f'reg{registered}_' + ('reference' if reference else 'current')
            source = out / (name + '.sv')
            source.write_text(wrapper(registered, reference))
            sources = [source]
            if reference:
                sources += [ROOT / 'test/descriptor_output_admission' / f'{module}_reference.sv'
                            for module in ('conv_descriptor_phase_context', 'conv_descriptor_response_admission')]
            sources = resolver['with_dependencies'](sources, ROOT)
            hashes.update({str(path): digest(path) for path in sources})
            cases[name] = dict(top='admission_measure', parameters={},
                configuration='完整十九位阶段和输出接收条件，两个公开结果寄存',
                options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1'], sources=list(map(str, sources)))
    config = out / 'cases.json'
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2) + '\n')
    sys.path.insert(0, str(ROOT / 'scripts/fpga'))
    connected_paths = runpy.run_path(str(ROOT / 'scripts/fpga/netlist_metrics.py'))['connected_paths']
    results = {}
    for name in cases:
        commands = [
            [sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--case-config', config,
             '--cases', name, '--out', out / 'pre', '--through', 'pre_lut'],
            [sys.executable, ROOT / 'scripts/fpga/remap_fpga_luts.py', '--source', out / 'pre' / name,
             '--out', out / name, '--mode', 'physical-cost', '--delay-target-ps', '6667',
             '--wire-delay-ps', '300', '--max-lut-inputs', '8', '--discard-abc9-temporaries']]
        for stage, command in enumerate(commands):
            with (out / f'{name}_{stage}.log').open('w') as stream:
                subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                               stderr=subprocess.STDOUT, check=True)
        metrics = json.loads((out / name / 'metrics.json').read_text())
        verification = json.loads((out / name / 'verification.json').read_text())
        if not metrics['paths']['graph_complete'] or not verification['passed']:
            raise RuntimeError('完整连接图或映射功能检查未完成')
        module = json.loads((out / name / 'mapped.json').read_text())['modules']['admission_measure']
        bits = module['netnames']['value_q']['bits']
        inputs = {}
        fields = FIELDS + [f'i_current[{n}]' for n in range(4)] + ['i_check', 'i_read_pending']
        fields += [f'i_word_source[{n}]' for n in range(3)]
        for index, field in enumerate(fields):
            paths = connected_paths(module, root_filter=lambda _, cell, port, bit=bits[index]:
                                    bit in cell['connections'].get(port, []))
            inputs[field] = paths['longest_register_path_cells']
        results[name] = dict(resources=metrics['resources'], paths=metrics['paths'],
                            input_to_output_depth=inputs, mapping_functionally_verified=True)
        print(name, metrics['resources']['logic_lut_cells'],
              metrics['paths']['longest_register_path_cells'], inputs['i_write_ready'], flush=True)
    if any(digest(Path(path)) != value for path, value in hashes.items()):
        raise RuntimeError('测量期间源码发生变化')
    (out / 'summary.json').write_text(json.dumps(dict(passed=True, source_sha256=hashes,
        cases=results, mapping=dict(mode='physical-cost', delay_target_ps=6667,
                                   wire_delay_ps=300, max_lut_inputs=8)),
        ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
