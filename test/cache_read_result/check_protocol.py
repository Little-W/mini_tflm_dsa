#!/usr/bin/env python3
"""从真实复位状态证明缓存队首读取与响应队列的处理资格。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
PROFILES = {
    'one_way': dict(SETS=2, WAYS=1, LINE_BYTES=16, BUS_WIDTH=32, READ_WIDTH=32, DEMAND_DEPTH=2),
    'two_way': dict(SETS=2, WAYS=2, LINE_BYTES=16, BUS_WIDTH=32, READ_WIDTH=32, DEMAND_DEPTH=2),
    'four_entries': dict(SETS=4, WAYS=2, LINE_BYTES=32, BUS_WIDTH=64, READ_WIDTH=64, DEMAND_DEPTH=4),
}
PROPERTIES = r'''
  always_comb begin
    assert (!u_request_path.preview_selected_q || clearing ||
        work_request.in_range == (work_request.address >= base_q && work_request.address < end_q));
    assert (!preview_active || work_request.in_range == incoming_request.in_range);
    assert (!preview_active || work_request.address == incoming_request.address);
    assert (!preview_active || work_request.set_index == incoming_request.set_index);
    assert (!preview_active || accepted_request);
    assert (!(request_push && request_count == 0) || u_request_path.lookup_read_request == incoming_request);
    assert (!u_request_path.read_result_capture ||
        (request_push && fg_state == FG_IDLE && !bypass_q && incoming_request.in_range &&
         configured && !clearing && !cfg_valid && !spec_read_conflict));
    assert (!u_request_path.read_result_capture || u_request_path.lookup_read_request == incoming_request);
    assert (!u_request_path.read_result_valid ||
        (request_count == 1 && response_count == 0 &&
         (fg_state == FG_IDLE || fg_state == FG_RESP)));
    assert (!u_request_path.read_result_valid ||
        (req_fire && request_pop && lookup_hit && lookup_range && fast_hit_response));
    assert (!u_request_path.read_result_valid ||
        rsp_data == speculative_data[u_request_path.read_result_way]);
    assert (!(u_request_path.read_result_valid && rsp_ready) ||
        (consumed_response && !response_push && !response_pop));
    assert (!(u_request_path.read_result_valid && !rsp_ready) ||
        (response_push && !consumed_response && !response_pop));
    assert (rsp_valid == (response_count != 0 || u_request_path.read_result_valid));
    assert (rsp_success == (rsp_valid && !rsp_error));
    assert (rsp_failure == (rsp_valid && rsp_error));
  end
'''


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--profiles', nargs='+', choices=tuple(PROFILES), default=list(PROFILES))
    parser.add_argument('--mode', choices=('generic', 'fpga'), default='fpga')
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    source = ROOT / 'rtl/npu/dma/cache/conv_windowed_cache.sv'
    text = source.read_text()
    assert text.count('endmodule') == 1
    observed = out / 'cache_protocol.sv'
    observed.write_text(text.replace('endmodule', PROPERTIES + '\nendmodule'))
    resolver = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolver([observed], ROOT)
    hashes = {str(path): digest(path) for path in [source, *sources]}
    flags = ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'] if args.mode == 'fpga' else ['-USYNTHESIS', '-UXILINX_FPGA']
    results = []
    for name in args.profiles:
        params = {**PROFILES[name], 'p_preview_request': 1}
        options = flags + [f'-G{key}={value}' for key, value in params.items()]
        script, log = out / f'{name}.ys', out / f'{name}.log'
        commands = [
            'read_slang --top conv_windowed_cache ' + shlex.join([*options, *map(str, sources)]),
            'setattr -mod -unset keep_hierarchy', 'setattr -unset keep_hierarchy', 'setattr -unset keep',
            'prep -top conv_windowed_cache -flatten', 'delete -output conv_windowed_cache/w:*',
            'memory_map', 'async2sync', 'chformal -lower', 'opt -full', 'dffunmap', 'opt_clean -purge',
            'check -assert', 'sat -seq 2 -set-at 1 rst_n 0 -verify -prove-asserts -timeout 45',
            'sat -seq 2 -tempinduct -tempinduct-inductonly -maxsteps 5 -verify -prove-asserts -timeout 45',
        ]
        script.write_text('\n'.join(commands) + '\n')
        with log.open('w') as stream:
            subprocess.run([sys.executable, str(ROOT / 'scripts/fpga/open_fpga_synth.py'),
                            '--worker', str(script)], stdout=stream, stderr=subprocess.STDOUT,
                           check=True, timeout=180)
        log_text = log.read_text()
        if 'Induction step proven: SUCCESS' not in log_text:
            raise RuntimeError('缓存处理资格归纳证明未完成: ' + name)
        results.append(dict(name=name, parameters=params, passed=True, log_sha256=digest(log)))
        print('CACHE_READ_RESULT_PROTOCOL_PASS', name, flush=True)
    assert all(digest(Path(path)) == value for path, value in hashes.items())
    (out / 'summary.json').write_text(json.dumps(dict(
        passed=True, mode=args.mode, source_sha256=hashes, source_unchanged=True,
        properties=16, initialization='rst_n=0 at the first sampled edge', input_assumptions=[],
        actual_cache_state_and_input_logic=True, profiles=results,
    ), indent=2) + '\n')


if __name__ == '__main__':
    main()
