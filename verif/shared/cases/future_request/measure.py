#!/usr/bin/env python3
"""映射启用单项提前读取的完整请求流水级及全部端口到保存状态路径。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import runpy
import sys

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))['with_dependencies']
    helper = runpy.run_path(str(ROOT / 'test/request_write_timing/measure.py'))
    sources = resolve([ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv',
                       ROOT / 'rtl/npu/conv/conv_im2col_request_pipeline.sv'], ROOT)
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in sources}
    rows = []
    for word_shift in (3, 4):
        folder = out / f'word_shift_{word_shift}'
        folder.mkdir(parents=True, exist_ok=True)
        parameters = dict(p_size=16, p_word_shift=word_shift, p_response_depth=2,
                          p_registered=1, p_lookahead=1, p_future_request=1)
        case = dict(top='conv_im2col_request_pipeline', parameters=parameters,
            configuration='完整请求流水级，连续像素与单项提前读取均启用',
            options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1'] +
                    [f'-G{key}={value}' for key, value in parameters.items()],
            sources=list(map(str, sources)))
        config = folder / 'cases.json'
        config.write_text(json.dumps({'current': case}, ensure_ascii=False, indent=2) + '\n')
        helper['run']([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py',
            '--case-config', config, '--cases', 'current', '--out', folder, '--through', 'pre_lut'],
            folder / 'pre.log')
        helper['run']([sys.executable, ROOT / 'scripts/fpga/remap_fpga_luts.py',
            '--source', folder / 'current', '--out', folder / 'current_mapped',
            '--mode', 'physical-cost', '--delay-target-ps', '6667', '--wire-delay-ps', '300',
            '--max-lut-inputs', '8', '--discard-abc9-temporaries'], folder / 'map.log')
        result = helper['inspect'](folder, 'current', 'conv_im2col_request_pipeline')
        rows.append(dict(parameters=parameters, **result))
        print(json.dumps(dict(word_shift=word_shift, resources=result['resources'],
            longest_register_path_cells=result['longest_register_path_cells'],
            all_inputs_and_state_to_register_depth=result['all_inputs_and_state_to_register_depth'])), flush=True)
    assert hashes == {name: digest(ROOT / name) for name in hashes}
    report = dict(passed=True, source_sha256=hashes, cases=rows,
        scope='完整模块内部寄存器之间，以及每一个计算输入到真实保存寄存器的连接图')
    (out / 'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
