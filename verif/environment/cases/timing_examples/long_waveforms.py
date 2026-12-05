#!/usr/bin/env python3
"""Convert complete PRE/POST observations to editable official WaveJSON."""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIGURES = ROOT / 'docs/rtl_manual/figures/timing'
REPORTS = ROOT / 'build/timing_examples/long_render'
ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'


def display_name(signal):
    return signal['name'].rsplit('.', 1)[-1]


def lane_names(case):
    counts = {}
    for signal in case['signals']:
        name = display_name(signal)
        counts[name] = counts.get(name, 0) + 1
    return {signal['column']: signal['name'] if counts[display_name(signal)] > 1 else display_name(signal)
            for signal in case['signals']}


def display_title(case, view):
    if case['id'] != 'npu-gemm-conv':
        return view['title']
    if view['id'] == 'full':
        return 'NPU连续执行GEMM与普通卷积'
    phases = {'configuration': '配置与启动', 'read': '读取地址与等待',
              'read-return': '读取数据返回', 'array': '阵列输入与计算',
              'quantization': '量化数据返回', 'quant-transfer': '累加与量化的数据对应',
              'write': '结果写回与等待', 'completion': '完成与接收'}
    job, phase = view['id'].split('-', 1)
    operation = 'GEMM' if job == 'job1' else '普通卷积'
    return operation + '：' + phases.get(phase, view['title'])


def display_radix(signal):
    if signal['column'] in ('win_req_p0', 'win_req_q0', 'win_req_cols', 'fe_row', 'fe_col',
                            'queue_count', 'queue_active_count'):
        return 10
    return int(signal.get('display_radix', signal.get('radix', 10)))


def token(index):
    result = ''
    while True:
        result = ALPHABET[index % len(ALPHABET)] + result
        index = index // len(ALPHABET) - 1
        if index < 0:
            return result


def value(raw, signal):
    raw = str(raw).strip().lower()
    if raw in ('x', 'z') or any(character in raw.removeprefix('0x') for character in ('x', 'z')):
        return 'z' if raw == 'z' else 'x'
    radix = int(signal.get('radix', 10))
    number = int(raw, 16 if raw.startswith('0x') else radix)
    return number & ((1 << int(signal['width'])) - 1)


def samples(case):
    path = ROOT / case['csv']
    with path.open() as stream:
        rows = list(csv.DictReader(stream))
    assert rows and len(rows) % 2 == 0
    first = int(rows[0]['cycle'])
    for position, row in enumerate(rows):
        assert int(row['cycle']) == first + position // 2
        assert row['phase'].lower() == ('pre' if position % 2 == 0 else 'post')
        assert row['clk'] == ('0' if position % 2 == 0 else '1')
    for signal in case['signals']:
        assert signal['column'] in rows[0] and int(signal['width']) > 0
        if signal.get('valid'):
            assert signal['valid'] in rows[0]
    return rows, first


def observed(row, signal):
    if signal.get('valid') and value(row[signal['valid']], {'width': 1}) != 1:
        return 'x'
    return value(row[signal['column']], signal)


def make_diagram(case, rows, first, start, end, columns, title):
    subset = rows[2 * (start - first):2 * (end - first + 1)]
    assert len(subset) == 2 * (end - start + 1)
    count = end - start + 1
    signals = [{'name': 'clk', 'wave': 'n' + '.' * (count - 1)}]
    mappings = {}
    names = lane_names(case)
    node_count = 0
    for signal in case['signals']:
        column = signal['column']
        if column == 'clk' or column not in columns:
            continue
        wave, labels, previous, identifiers = '', [], None, {}
        markers = ['.'] * len(subset)
        values = [observed(row, signal) for row in subset]
        for position, current in enumerate(values):
            if current == previous:
                wave += '.'
            elif current in ('x', 'z'):
                wave += current
            elif int(signal['width']) == 1:
                wave += str(current)
            else:
                wave += '='
                text = signal.get('labels', {}).get(str(current))
                if text is None:
                    text = f'{current:X}' if display_radix(signal) == 16 else str(current)
                stop = position + 1
                while stop < len(values) and values[stop] == current:
                    stop += 1
                short = stop - position == 1
                if short:
                    assert node_count < 26, 'Split this view to keep boundary sample markers distinct'
                    text = chr(ord('a') + node_count)
                    node_count += 1
                    markers[position] = text
                elif len(text) > 4:
                    key = current, short
                    if key not in identifiers:
                        identifiers[key] = 'v' + token(len(identifiers))
                    text = identifiers[key]
                labels.append(text)
                key = str(text)
                assert key not in mappings.setdefault(column, {}) or mappings[column][key] == current
                mappings[column][key] = current
            previous = current
        lane = {'name': names[column], 'wave': wave, 'period': .5}
        if labels:
            lane['data'] = labels
        if any(marker != '.' for marker in markers):
            lane['node'] = ''.join(markers)
        signals.append(lane)
    diagram = {'signal': signals, 'head': {'text': title, 'tock': start},
               'foot': {'text': f'C{start}–C{end}；左半段PRE，右半段POST；上升沿位于中间'},
               'config': {'hscale': 1}}
    return diagram, mappings


def lanes(diagram):
    for item in diagram['signal']:
        if isinstance(item, list):
            for lane in item[1:]:
                yield item[0], lane
        else:
            yield '', item


def compare(diagram, mapping, case, rows, first, start, end):
    names = lane_names(case)
    definitions = {names[item['column']]: item for item in case['signals']}
    assert len(definitions) == len(case['signals'])
    compared = 0
    for group, lane in lanes(diagram):
        if lane['name'] == 'clk':
            assert lane['wave'] == 'n' + '.' * (end - start)
            continue
        definition = definitions[lane['name']]
        current, label_index = None, 0
        assert len(lane['wave']) == 2 * (end - start + 1)
        for index, character in enumerate(lane['wave']):
            if character == '=':
                current = mapping[definition['column']][str(lane['data'][label_index])]
                label_index += 1
            elif character != '.':
                current = character if character in ('x', 'z') else int(character)
            expected = observed(rows[2 * (start - first) + index], definition)
            assert current == expected, (lane['name'], start + index // 2, index % 2, current, expected)
            compared += 1
    return compared


def windows(view):
    start, end = int(view['start']), int(view['end'])
    assert start <= end
    pieces = max(1, math.ceil((end - start) / 15))
    size = math.ceil((end - start) / pieces)
    for index in range(pieces):
        begin = start + index * size
        yield begin, min(end, begin + size)


def additional_views(case, rows, first):
    if case['id'] != 'npu-gemm-conv':
        return []
    result = []
    for job in ('1', '2'):
        selected = [row for row in rows if row['phase'] == 'post' and row['job'] == job]
        accumulator = min(int(row['cycle']) for row in selected if row['acc_valid'] == '1')
        quantized = min(int(row['cycle']) for row in selected if row['quant_valid'] == '1')
        result.append({'id': f'job{job}-quant-transfer', 'title': '累加与量化的数据对应',
                       'start': max(first, accumulator - 3), 'end': quantized + 2,
                       'columns': ['ia_row', 'acc_valid', 'acc_lane0', 'quant_valid', 'quant_lane0']})
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('contract', type=Path)
    parser.add_argument('--create', action='store_true')
    parser.add_argument('--check', action='store_true')
    parser.add_argument('--replace-checked', type=Path)
    args = parser.parse_args()
    contract = json.loads(args.contract.read_text())
    assert contract['version'] == 1
    checked = {}
    if args.replace_checked:
        checked = {row['source']: row for row in json.loads(args.replace_checked.read_text())['figures']}
    all_results = []
    for case in contract['cases']:
        rows, first = samples(case)
        last = first + len(rows) // 2 - 1
        views = [{'id': 'full', 'title': case['title'], 'start': first, 'end': last,
                  'columns': [signal['column'] for signal in case['signals']], 'full': True}]
        for view in case['views'] + additional_views(case, rows, first):
            assert first <= int(view['start']) <= int(view['end']) <= last
            assert set(view['columns']) <= {signal['column'] for signal in case['signals']}
            ranges = list(windows(view))
            for index, (start, end) in enumerate(ranges):
                suffix = f'-{index+1}' if len(ranges) > 1 else ''
                views.append(dict(view, id=view['id'] + suffix, start=start, end=end))
        for view in views:
            diagram, mapping = make_diagram(case, rows, first, int(view['start']), int(view['end']),
                                             view['columns'], display_title(case, view))
            base = FIGURES / f'long-{case["id"]}-{view["id"]}'
            source = base.with_suffix('.json5')
            map_path = base.with_suffix('.data.json')
            if args.check:
                assert json.loads(source.read_text()) == diagram
                assert json.loads(map_path.read_text()) == mapping
            else:
                assert args.create or args.replace_checked
                if source.exists() or map_path.exists():
                    assert source.is_file() and map_path.is_file()
                    if json.loads(source.read_text()) != diagram or json.loads(map_path.read_text()) != mapping:
                        record = checked.get(str(source.relative_to(ROOT)))
                        assert record and hashlib.sha256(source.read_bytes()).hexdigest() == record['source_sha256'], f'Existing editable source differs: {source}'
                        assert hashlib.sha256(map_path.read_bytes()).hexdigest() == record['map_sha256']
                        source.write_text(json.dumps(diagram, ensure_ascii=False, indent=2) + '\n')
                        map_path.write_text(json.dumps(mapping, ensure_ascii=False, indent=2) + '\n')
                else:
                    source.parent.mkdir(parents=True, exist_ok=True)
                    source.write_text(json.dumps(diagram, ensure_ascii=False, indent=2) + '\n')
                    map_path.write_text(json.dumps(mapping, ensure_ascii=False, indent=2) + '\n')
            compared = compare(diagram, mapping, case, rows, first, int(view['start']), int(view['end']))
            all_results.append({'case': case['id'], 'id': view['id'], 'full': view.get('full', False),
                                'source': str(source.relative_to(ROOT)), 'first_cycle': view['start'],
                                'last_cycle': view['end'], 'compared_values': compared,
                                'source_sha256': hashlib.sha256(source.read_bytes()).hexdigest(),
                                'map_sha256': hashlib.sha256(map_path.read_bytes()).hexdigest(),
                                'csv_sha256': hashlib.sha256((ROOT / case['csv']).read_bytes()).hexdigest()})
    REPORTS.mkdir(parents=True, exist_ok=True)
    report = REPORTS / f'{args.contract.parent.name}-wave-check.json'
    report.write_text(json.dumps({'passed': True, 'contract': str(args.contract), 'figures': all_results},
                                 ensure_ascii=False, indent=2) + '\n')
    print('LONG_WAVE_PASS', len(all_results), 'views;', sum(row['compared_values'] for row in all_results), 'values')


if __name__ == '__main__':
    main()
