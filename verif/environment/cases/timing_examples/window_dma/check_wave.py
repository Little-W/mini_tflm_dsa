#!/usr/bin/env python3
"""Compare displayed half-period values with both edge observations."""
from pathlib import Path
import json

root = Path(__file__).resolve().parents[3]
records = root / 'build/timing_examples/window_dma'
figures = root / 'docs/rtl_manual/figures/timing'
cases = [('window-queue-pressure', 'window-normal'),
         ('window-error-order', 'window-error'), ('span-cross-page', 'span-page')]
for diagram, record in cases:
    lines = (records / (record + '.log')).read_text().splitlines()
    columns = lines[0].split(',')
    before = [dict(zip(columns, line.split(',')[1:])) for line in lines if line.startswith('ROW,')]
    after = [dict(zip(columns, line.split(',')[1:])) for line in lines if line.startswith('AFTER,')]
    post = [line.split(',')[1:] for line in lines if line.startswith('POST,')]
    if not before or len(before) != len(after) or len(after) != len(post):
        raise ValueError(f'{diagram}: incomplete observations')
    for b, a, p in zip(before, after, post):
        if b['cycle'] != a['cycle'] or a['cycle'] != p[0]:
            raise ValueError(f'{diagram}: cycle numbering mismatch')
        if record.startswith('window'):
            if a['rsp_tag'] != p[3] or a['busy'] != p[4] or int(a['frontend_active']) != int(int(p[2]) != 0):
                raise ValueError(f'{diagram}: post-edge window state mismatch')
        elif a['busy'] != p[3] or a['req_ready'] != p[4] or int(a['rsp_word_addr'], 16) != (int(p[2], 16) & ~7):
            raise ValueError(f'{diagram}: post-edge range-reader state mismatch')
    samples = [sample for pair in zip(before, after) for sample in pair]
    source = json.loads((figures / (diagram + '.json5')).read_text())
    for lane in source['signal']:
        if lane['name'] == 'clk':
            continue
        signal, wave = lane['name'], lane['wave']
        signal = {'rsp_data[0]': 'rsp_data0'}.get(signal, signal)
        if signal not in columns:
            raise ValueError(f'{diagram}: missing trace signal {signal}')
        if lane.get('period') != 0.5 or len(wave) != len(samples):
            raise ValueError(f'{diagram}: incorrect half-period scale for {signal}')
        labels = lane.get('data', [])
        label_index = 0
        previous = None
        for half, character in enumerate(wave):
            if character == '.':
                value = previous
            elif character in '23456789=':
                value = labels[label_index]
                label_index += 1
            else:
                value = character
            previous = value
            if value == 'x':
                row = samples[half]
                qualifier = ('req_valid' if signal in ('req_tag', 'req_addr') else
                             'arvalid' if signal in ('araddr', 'arlen', 'arsize') else
                             'rvalid' if signal == 'rlast' else
                             'rsp_valid' if signal in ('rsp_tag', 'rsp_data0', 'rsp_mask', 'rsp_last', 'rsp_word_addr', 'rsp_strb') else None)
                if qualifier is None or row[qualifier] != '0':
                    raise ValueError(f'{diagram} cycle {half//2} phase {half%2} {signal}: unexpected masked value')
                continue
            actual = samples[half][signal]
            base = 16 if signal in ('rsp_data0', 'rsp_mask', 'req_addr', 'araddr', 'rsp_word_addr', 'rsp_strb') else 10
            if int(value, base) != int(actual, base):
                raise ValueError(f'{diagram} cycle {half//2} phase {half%2} {signal}: {value} != {actual}')
    print(f'{diagram}: {len(before)} edge pairs match')
