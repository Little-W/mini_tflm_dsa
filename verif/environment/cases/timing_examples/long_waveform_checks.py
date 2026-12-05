#!/usr/bin/env python3
"""Check half-cycle mapping and measured accumulator-to-quantizer data."""
import argparse
import csv
import importlib.util
import json
from pathlib import Path
import unittest

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('long_waveforms', HERE / 'long_waveforms.py')
wave = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wave)


class MappingChecks(unittest.TestCase):
    def test_pre_post_value_changes(self):
        case = {'signals': [{'column': 'valid', 'name': 'valid', 'width': 1},
                            {'column': 'addr', 'name': 'addr', 'width': 32, 'radix': 16, 'valid': 'valid'}]}
        rows = [{'valid': '1', 'addr': '1340'}, {'valid': '1', 'addr': '1350'},
                {'valid': '1', 'addr': '1350'}, {'valid': '0', 'addr': '1360'}]
        diagram, mapping = wave.make_diagram(case, rows, 10, 10, 11, ['valid', 'addr'], 'test')
        self.assertEqual(diagram['head']['tock'], 10)
        self.assertEqual(diagram['signal'][0]['wave'], 'n.')
        self.assertEqual(diagram['signal'][1]['wave'], '1..0')
        self.assertEqual(diagram['signal'][2]['wave'], '==.x')
        self.assertEqual(wave.compare(diagram, mapping, case, rows, 10, 10, 11), 8)

    def test_data_identifiers(self):
        signal = {'column': 'value', 'name': 'value', 'width': 64, 'radix': 16}
        case = {'signals': [signal]}
        rows = [{'value': '1122334455667788'}, {'value': '1122334455667788'},
                {'value': 'a'}, {'value': 'a'}]
        diagram, mapping = wave.make_diagram(case, rows, 0, 0, 1, ['value'], 'test')
        self.assertEqual(diagram['signal'][1]['data'], ['vA', 'A'])
        self.assertEqual(wave.compare(diagram, mapping, case, rows, 0, 0, 1), 4)

    def test_scoped_signal_names(self):
        case = {'signals': [{'column': 'a', 'name': 'u_a.state', 'group': 'A', 'width': 2},
                            {'column': 'b', 'name': 'u_b.state', 'group': 'B', 'width': 2}]}
        rows = [{'a': '1', 'b': '2'}, {'a': '2', 'b': '1'}]
        diagram, mapping = wave.make_diagram(case, rows, 0, 0, 0, ['a', 'b'], 'test')
        self.assertEqual(wave.compare(diagram, mapping, case, rows, 0, 0, 0), 4)

    def test_window_ranges(self):
        ranges = list(wave.windows({'start': 0, 'end': 36}))
        self.assertEqual(ranges[0][0], 0)
        self.assertEqual(ranges[-1][1], 36)
        self.assertTrue(all(end - start + 1 <= 16 for start, end in ranges))
        self.assertTrue(all(left[1] == right[0] for left, right in zip(ranges, ranges[1:])))


def quantize(value):
    quotient, remainder = divmod(abs(value), 32)
    if remainder > 16 or (remainder == 16 and quotient % 2):
        quotient += 1
    return max(-128, min(127, -quotient if value < 0 else quotient))


def check_quantization(path):
    with path.open() as stream:
        rows = list(csv.DictReader(stream))
    results = []
    for job in ('1', '2'):
        subset = [row for row in rows if row['job'] == job and row['phase'] == 'post']
        inputs = [row for row in subset if row['acc_valid'] == '1']
        outputs = [row for row in subset if row['quant_valid'] == '1']
        assert len(inputs) == len(outputs) == 16
        config = [int(line, 16) for line in (path.parent / f'job{job}_config.mem').read_text().splitlines()]
        memory = [int(line, 16) for line in (path.parent / f'job{job}_init.mem').read_text().splitlines()]
        bias = memory[config[16] // 4]
        if bias & (1 << 31):
            bias -= 1 << 32
        delays = set()
        for input_row, output_row in zip(inputs, outputs):
            accumulator = int(input_row['acc_lane0'], 16)
            if accumulator & (1 << 31):
                accumulator -= 1 << 32
            assert quantize(accumulator + bias) & 255 == int(output_row['quant_lane0'], 16)
            delays.add(int(output_row['cycle']) - int(input_row['cycle']))
        assert len(delays) == 1
        results.append({'job': int(job), 'checked_lane_zero_values': len(inputs), 'lane_zero_bias': bias,
                        'first_accumulator_post': int(inputs[0]['cycle']),
                        'first_quantized_post': int(outputs[0]['cycle']),
                        'observed_cycle_difference': delays.pop()})
    target = wave.REPORTS / 'quantization-data-check.json'
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps({'passed': True, 'jobs': results}, indent=2) + '\n')
    print('QUANTIZATION_DATA_PASS', results)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--trace', type=Path)
    args = parser.parse_args()
    outcome = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(MappingChecks))
    if not outcome.wasSuccessful():
        raise SystemExit(1)
    if args.trace:
        check_quantization(args.trace)
