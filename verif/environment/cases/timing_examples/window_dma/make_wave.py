#!/usr/bin/env python3
"""Create half-period WaveJSON lanes from pre-edge and post-edge observations."""
from pathlib import Path
import json

root = Path(__file__).resolve().parents[3]
logs = root / 'build/timing_examples/window_dma'
figures = root / 'docs/rtl_manual/figures/timing'
cases = [
    ('window-queue-pressure', 'window-normal', '窗口排队与响应暂停',
     ['req_valid','req_ready','req_tag','frontend_valid','frontend_ready','frontend_rsp_valid',
      'frontend_rsp_ready','rsp_valid','rsp_ready','rsp_tag','rsp_data0','rsp_last','busy']),
    ('window-error-order', 'window-error', '前端错误后的响应顺序',
     ['req_valid','req_ready','req_tag','frontend_active','frontend_error','rsp_valid','rsp_ready',
      'rsp_error','rsp_last','rsp_tag','rsp_mask','busy']),
    ('span-cross-page', 'span-page', '跨越 4 KiB 页边界的读取',
     ['req_valid','req_ready','req_addr','arvalid','arready','araddr','arlen','arsize',
      'rvalid','rready','rlast','rsp_valid','rsp_ready','rsp_word_addr','rsp_strb','rsp_last']),
]
vectors = {'req_tag','rsp_tag','rsp_data0','rsp_mask','req_addr','araddr','arlen','arsize','rsp_word_addr','rsp_strb'}

def visible(signal, row):
    if signal == 'req_tag' or signal == 'req_addr':
        return row['req_valid'] == '1'
    if signal in ('araddr','arlen','arsize'):
        return row['arvalid'] == '1'
    if signal == 'rlast':
        return row['rvalid'] == '1'
    if signal in ('rsp_tag','rsp_data0','rsp_mask','rsp_last','rsp_word_addr','rsp_strb'):
        return row['rsp_valid'] == '1'
    return True

for name, log, title, signals in cases:
    lines = (logs / (log + '.log')).read_text().splitlines()
    header = lines[0].split(',')
    before = [dict(zip(header, line.split(',')[1:])) for line in lines if line.startswith('ROW,')]
    after = [dict(zip(header, line.split(',')[1:])) for line in lines if line.startswith('AFTER,')]
    if len(before) != len(after) or not before:
        raise ValueError(f'{name}: missing observations')
    snapshots = [sample for pair in zip(before, after) for sample in pair]
    lanes = [{'name': 'clk', 'wave': 'n' + '.' * (len(before) - 1)}]
    for signal in signals:
        wave, labels, previous = '', [], None
        for sample in snapshots:
            value = sample[signal] if visible(signal, sample) else 'x'
            if value == previous:
                wave += '.'
            elif value == 'x':
                wave += 'x'
            elif signal in vectors:
                wave += '='
                labels.append((value.lstrip('0') or '0') if signal in ('req_addr', 'araddr', 'rsp_word_addr') else value)
            else:
                wave += value
            previous = value
        lane = {'name': 'rsp_data[0]' if signal == 'rsp_data0' else signal,
                'wave': wave, 'period': 0.5}
        if labels:
            lane['data'] = labels
        lanes.append(lane)
    diagram = {'signal': lanes, 'head': {'text': title, 'tock': 0}, 'config': {'hscale': 2}}
    (figures / (name + '.json5')).write_text(json.dumps(diagram, ensure_ascii=False, indent=2) + '\n')
    print(f'{name}: {len(before)} edge pairs')
