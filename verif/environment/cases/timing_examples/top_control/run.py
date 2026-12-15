#!/usr/bin/env python3
"""Run the register-interface examples and render their recorded signals."""
import csv
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
BUILD = ROOT / 'build/timing_examples/top_control'
FIGURES = ROOT / 'docs/rtl_manual/figures/timing'
SKILL = Path('/home/yusen/.config/dsh-desktop/harness/skills/wavedrom-gen')

CASES = {
    'split_write': ('top-split-write', '顶层寄存器接口：写地址与数据分别到达', [
        's_axil_awvalid', 's_axil_awready', 's_axil_wvalid', 's_axil_wready',
        'awvalid_q', 'wvalid_q', 'write_commit', 's_axil_bvalid', 's_axil_bready']),
    'start_complete': ('top-start-complete', '顶层寄存器接口：启动与完成', [
        'write_commit', 'calc_start', 'npu_sa_ready', 'npu_busy', 'npu_done_valid',
        'npu_done_ready', 'done_sticky', 'irq']),
    'complete_clear': ('top-complete-clear', '顶层寄存器接口：完成与状态清除', [
        's_axil_awvalid', 's_axil_wvalid', 'write_commit', 'npu_done_valid',
        'npu_done_ready', 'npu_busy', 'done_sticky', 'irq', 's_axil_bvalid']),
}


def run(command, cwd, log):
    with log.open('w') as output:
        subprocess.run(command, cwd=cwd, stdout=output, stderr=subprocess.STDOUT, check=True)


def wave(values):
    assert all(value in ('0', '1') for value in values)
    return ''.join(value if index == 0 or value != values[index - 1] else '.'
                   for index, value in enumerate(values))


def main():
    BUILD.mkdir(parents=True, exist_ok=True)
    FIGURES.mkdir(parents=True, exist_ok=True)
    compile_cmd = [
        'verilator', '--binary', '--timing', '--assert', '-O0', '-Wno-TIMESCALEMOD',
        '--top-module', 'tb_top_control', '--Mdir', str(BUILD / 'obj'), '-j', '2',
        str(ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv'),
        str(ROOT / 'rtl/axi_top/npu_axil_reg_if.sv'), str(HERE / 'tb_top_control.sv'),
    ]
    run(compile_cmd, ROOT, BUILD / 'compile.log')
    run([str(BUILD / 'obj/Vtb_top_control')], BUILD, BUILD / 'simulation.log')
    assert 'TOP_CONTROL_PASS' in (BUILD / 'simulation.log').read_text()
    with (BUILD / 'trace.csv').open(newline='') as file:
        rows = list(csv.DictReader(file))
    for case, (name, title, fields) in CASES.items():
        subset = [row for row in rows if row['scenario'] == case]
        before = [row for row in subset if row['phase'] == 'before']
        after = [row for row in subset if row['phase'] == 'after']
        assert len(before) == len(after) and len(before) > 1
        assert [int(row['edge']) for row in before] == list(range(1, len(before) + 1))
        signals = [{'name': 'clk', 'wave': '0' + 'P' * len(before)}]
        for field in fields:
            samples = [row[field] for row in before] + [after[-1][field]]
            signals.append({'name': field, 'wave': wave(samples)})
        document = {'signal': signals, 'head': {'text': title, 'tick': 0},
                    'foot': {'text': '上升沿编号与仿真记录中的 edge 一致'},
                    'config': {'hscale': 2}}
        path = FIGURES / (name + '.json5')
        path.write_text(json.dumps(document, ensure_ascii=False, indent=2) + '\n')
        run(['node', str(SKILL / 'scripts/validate-wavejson.mjs'), '--input', str(path), '--strict'],
            ROOT, BUILD / (name + '-validate.log'))
        run(['node', str(ROOT / 'test/timing_examples/render_timing.mjs'), str(path)],
            ROOT, BUILD / (name + '-render.log'))
    print('TOP_CONTROL_PASS: 3 examples; ' + str(BUILD / 'trace.csv'))


if __name__ == '__main__':
    main()
