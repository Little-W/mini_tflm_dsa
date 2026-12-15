#!/usr/bin/env python3
"""证明关闭单项提前读取时，完整请求流水级的输出和保存状态保持一致。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    library = runpy.run_path(str(ROOT / 'test/request_write_timing/check.py'))
    reference_root = ROOT / 'test/request_write_timing/reference'
    original = reference_root / 'conv_im2col_request_pipeline_reference.sv'
    reference = out / original.name
    text = original.read_text()
    anchor = '  input wire logic i_stream,'
    assert text.count(anchor) == 1
    text = text.replace(anchor,
        '  input wire logic i_wait, // 提前读取关闭时保留的等待状态输入\n'
        '  input wire logic i_future, // 提前读取关闭时保留的下一项资格输入\n'
        '  input wire logic i_advance, // 提前读取关闭时保留的运行推进输入\n' + anchor)
    reference.write_text(text)
    resolve = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolve([ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv',
        ROOT / 'rtl/npu/conv/conv_im2col_request_pipeline.sv', reference,
        reference_root / 'conv_im2col_row_lookahead_reference.sv',
        reference_root / 'conv_im2col_request_payload_reference.sv'], ROOT)
    hashes = {str(path): digest(path) for path in sources}
    formal, four_state = [], []
    for index, parameters in enumerate(library['PROFILES']):
        for mode in ('generic', 'fpga'):
            formal.append(library['proof'](out, sources, parameters, mode))
        inputs, outputs = library['port_widths'](out, sources, parameters, index)
        bench = out / f'tb_{index}.sv'
        bench.write_text(library['bench'](inputs, outputs, parameters))
        for mode, flags in [('generic', []), ('fpga', ['-DXILINX_FPGA=1']),
                            ('synthesis', ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'])]:
            name = f'{mode}_{index}'
            binary, log = out / (name + '.vvp'), out / (name + '_four_state.log')
            library['execute'](['iverilog', '-g2012', *flags, '-s', 'tb', '-o', binary,
                                *sources, bench], out / (name + '_compile.log'))
            library['execute'](['vvp', binary], log)
            assert 'REQUEST_WRITE_FOUR_STATE_PASS' in log.read_text()
            values = {key: int(value) for key, value in re.findall(r'(\w+)=(\d+)', log.read_text())}
            four_state.append(dict(mode=mode, parameters=parameters, passed=True, **values,
                every_input_and_state_bit_all_four_states=True, log_sha256=digest(log)))
            print('FUTURE_DISABLED_FOUR_STATE_PASS ' + name, flush=True)
    assert all(digest(path) == expected for path, expected in hashes.items())
    report = dict(passed=True, future_request_enabled=False, input_constraints=[],
        compared='complete public outputs and stored state',
        reference_sha256=digest(original), reference_added_unused_ports=['i_wait','i_future','i_advance'],
        source_sha256=hashes, formal=formal, four_state=four_state)
    (out / 'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print('FUTURE_DISABLED_COMPATIBILITY_PASS', flush=True)


if __name__ == '__main__':
    main()
