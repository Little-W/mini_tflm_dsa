#!/usr/bin/env python3
"""Extract concise timing, resource, path, and implementation data from Vivado reports."""
from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path
import re
import sys


NUMBER = re.compile(r'[-+]?(?:(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?|\.\d+)')
RESOURCE_NAMES = {
    'slice_luts': ('Slice LUTs', 'CLB LUTs'),
    'slice_registers': ('Slice Registers', 'CLB Registers'),
    'dsps': ('DSPs', 'DSP48E1'),
    'bram_tiles': ('Block RAM Tile',),
    'ramb36': ('RAMB36/FIFO', 'RAMB36'),
    'ramb18': ('RAMB18',),
}
REPORT_CANDIDATES = {
    'utilization': ('fpga_top_utilization_routed.rpt', 'soc_top_utilization.rpt', 'utilization.rpt'),
    'timing_summary': ('fpga_top_timing_summary_routed.rpt', 'soc_top_timing_summary.rpt', 'timing_summary.rpt'),
    'timing_path': ('fpga_top_timing_paths_routed.rpt', 'soc_top_timing_paths.rpt', 'timing_paths.rpt'),
    'targeted_path': ('wide_error_paths.rpt', 'targeted_timing_paths.rpt'),
    'endpoints': ('soc_top_endpoints.tsv', 'fpga_top_endpoints.tsv', 'endpoints.tsv'),
    'core_clock': ('fpga_top_core_clock.tsv', 'soc_top_core_clock.tsv'),
    'route_status': ('fpga_top_route_status.rpt', 'route_status.rpt'),
    'drc': ('fpga_top_drc.rpt', 'drc.rpt'),
    'implementation_checks': ('implementation_checks.tsv',),
    'measurement': ('measurement.json',),
}


def number(value):
    return float(value.replace(',', '').strip())


def _numeric_tokens(line):
    tokens = []
    for token in line.replace('|', ' ').split():
        if NUMBER.fullmatch(token):
            tokens.append(number(token))
    return tokens


def parse_utilization(path):
    values = {}
    with Path(path).open(encoding='utf-8', errors='replace') as stream:
        for line in stream:
            fields = [field.strip() for field in line.split('|')]
            if len(fields) < 4 or fields[0] or fields[-1]:
                continue
            label = re.sub(r'\s*\*\s*$', '', fields[1])
            if NUMBER.fullmatch(fields[2]):
                values[label] = number(fields[2])
    result = {}
    for key, names in RESOURCE_NAMES.items():
        for label in names:
            if label in values:
                value = values[label]
                result[key] = value if key == 'bram_tiles' else int(value)
                break
    if 'bram_tiles' not in result and {'ramb36', 'ramb18'} <= result.keys():
        result['bram_tiles'] = result['ramb36'] + result['ramb18'] / 2
    return result


def _summary_values(values, offset=0):
    fields = ('wns_ns', 'tns_ns', 'failing_endpoints', 'endpoints')
    result = {}
    for index, field in enumerate(fields):
        value = values[offset + index]
        result[field] = int(value) if field in ('failing_endpoints', 'endpoints') else value
    return result


def parse_timing_summary(path):
    result = {'scope': None, 'max': None, 'min': None, 'pulse': None}
    in_design_summary = False
    design_header_seen = False
    in_intra_clock = False
    with Path(path).open(encoding='utf-8', errors='replace') as stream:
        for line in stream:
            if 'Design Timing Summary' in line:
                in_design_summary = True
                design_header_seen = False
                in_intra_clock = False
                continue
            if in_design_summary:
                if 'WNS(ns)' in line and 'TNS Failing Endpoints' in line:
                    design_header_seen = True
                    continue
                if design_header_seen:
                    values = _numeric_tokens(line)
                    if len(values) >= 12:
                        result.update(scope='design', max=_summary_values(values, 0),
                                      min=_summary_values(values, 4), pulse=_summary_values(values, 8))
                        return result
            if 'Intra Clock Table' in line:
                in_intra_clock = True
                continue
            if 'Inter Clock Table' in line or 'Other Path Groups Table' in line:
                in_intra_clock = False
            if in_intra_clock:
                tokens = line.replace('|', ' ').split()
                if len(tokens) < 9 or NUMBER.fullmatch(tokens[0]):
                    continue
                values = _numeric_tokens(' '.join(tokens[1:]))
                if len(values) >= 8:
                    result.update(scope='intra_clock', max=_summary_values(values, 0),
                                  pulse=_summary_values(values, 4))
                    return result
    return result


def parse_timing_path(path):
    result = None
    started = False
    with Path(path).open(encoding='utf-8', errors='replace') as stream:
        for line in stream:
            if not started:
                match = re.search(r'Slack\s+\((VIOLATED|MET)\)\s*:\s*([-+\d.,]+)\s*ns', line)
                if not match:
                    continue
                result = {'status': match.group(1).lower(), 'slack_ns': number(match.group(2))}
                started = True
                continue
            for label, key in (('Source', 'startpoint'), ('Destination', 'endpoint'), ('Path Type', 'path_type')):
                match = re.match(rf'\s*{label}:\s*(.+?)\s*$', line)
                if match:
                    result[key] = match.group(1)
            match = re.search(r'Data Path Delay:\s*([-+\d.,]+)\s*ns', line)
            if match:
                result['data_path_delay_ns'] = number(match.group(1))
            match = re.search(r'Logic Levels:\s*(\d+)', line)
            if match:
                result['logic_levels'] = int(match.group(1))
            match = re.search(r'Requirement:\s*([-+\d.,]+)\s*ns', line)
            if match:
                result['requirement_ns'] = number(match.group(1))
            if all(key in result for key in ('startpoint', 'endpoint', 'data_path_delay_ns', 'logic_levels')):
                return result
    return result


def parse_core_clock(path):
    with Path(path).open(encoding='utf-8', errors='replace', newline='') as stream:
        row = next(csv.DictReader(stream, delimiter='\t'), None)
    if row is None:
        return None
    result = {}
    for key in ('clock', 'period_ns', 'clock_kind', 'definition_frequency_mhz',
                'definition_period_ns', 'source_pin', 'source_cell', 'source_ref'):
        value = row.get(key)
        if value not in (None, ''):
            try:
                result[key] = float(value) if key in ('period_ns', 'definition_frequency_mhz', 'definition_period_ns') else value
            except ValueError:
                result[key] = value
    return result


def parse_endpoint_sample(path):
    count = 0
    worst = None
    max_levels = None
    with Path(path).open(encoding='utf-8', errors='replace', newline='') as stream:
        for row in csv.DictReader(stream, delimiter='\t'):
            if row.get('delay_type') != 'max':
                continue
            count += 1
            levels = int(row['logic_levels'])
            slack = number(row['slack_ns'])
            max_levels = levels if max_levels is None else max(max_levels, levels)
            if worst is None or slack < worst['slack_ns']:
                worst = {'slack_ns': slack, 'logic_levels': levels,
                         'startpoint': row['startpoint'], 'endpoint': row['endpoint']}
    return {'sampled_paths': count, 'maximum_observed_logic_levels': max_levels,
            'worst_sampled_path': worst}


def parse_unconstrained(path):
    patterns = {
        'inputs_without_delay': re.compile(r'There (?:are|is)\s+(\d+)\s+input ports? with no input delay specified', re.I),
        'inputs_without_delay_false_path': re.compile(
            r'There (?:are|is)\s+(\d+)\s+input ports? with no input delay but user has a false path constraint', re.I),
        'outputs_without_delay': re.compile(r'There (?:are|is)\s+(\d+)\s+ports? with no output delay specified', re.I),
        'internal_endpoints_without_delay': re.compile(r'There (?:are|is)\s+(\d+)\s+pins? that are not constrained for maximum delay', re.I),
        'registers_without_clock': re.compile(r'There (?:are|is)\s+(\d+)\s+register/latch pins? with no clock', re.I),
    }
    result = {}
    with Path(path).open(encoding='utf-8', errors='replace') as stream:
        for line in stream:
            for key, pattern in patterns.items():
                match = pattern.search(line)
                if match:
                    result[key] = int(match.group(1))
    return result


def parse_route_status(path):
    matches = []
    pattern = re.compile(r'(?:route\s+status|fully routed|unrouted|routing completed|router completed)', re.I)
    with Path(path).open(encoding='utf-8', errors='replace') as stream:
        for line in stream:
            if pattern.search(line):
                text = line.strip()
                if text and text not in matches:
                    matches.append(text)
    return matches[:8]


def parse_drc(path):
    counts = {'fatal_errors': 0, 'errors': 0, 'critical_warnings': 0, 'warnings': 0}
    severity_keys = {'fatal error': 'fatal_errors', 'error': 'errors',
                     'critical warning': 'critical_warnings', 'warning': 'warnings'}
    in_summary = False
    recognized = False
    with Path(path).open(encoding='utf-8', errors='replace') as stream:
        for line in stream:
            if re.search(r'\bChecks found:\s*0\b', line, re.I):
                recognized = True
            fields = [field.strip() for field in line.strip().strip('|').split('|')]
            if len(fields) >= 4 and fields[0].lower() == 'rule' and fields[1].lower() == 'severity':
                in_summary = True
                recognized = True
                continue
            if in_summary and re.match(r'\s*2\.\s+REPORT DETAILS', line, re.I):
                break
            if in_summary and len(fields) >= 4 and fields[1].lower() in severity_keys:
                value = fields[-1].replace(',', '')
                if value.isdigit():
                    counts[severity_keys[fields[1].lower()]] += int(value)
    return counts if recognized else None


def _find(directory, kind):
    return next((directory / name for name in REPORT_CANDIDATES[kind]
                 if (directory / name).is_file()), None)


def _compact_timing(timing):
    if not isinstance(timing, dict):
        return None
    result = {}
    for kind in ('max', 'min', 'pulse'):
        row = timing.get(kind)
        if not isinstance(row, dict):
            result[kind] = None
            continue
        result[kind] = {key: row.get(key) for key in
                        ('wns_ns', 'tns_ns', 'failing_endpoints', 'endpoints') if key in row}
        sample = row.get('sample')
        if isinstance(sample, dict):
            result[kind]['sample'] = {
                'sampled_paths': sample.get('sampled_paths'),
                'maximum_observed_logic_levels': sample.get('maximum_observed_logic_levels'),
                'worst_sampled_path': sample.get('worst_sampled_path'),
            }
    return result


def summarize_directory(path):
    directory = Path(path).resolve()
    if not directory.is_dir():
        raise ValueError(f'Not a report directory: {directory}')
    files = {kind: _find(directory, kind) for kind in REPORT_CANDIDATES}
    measurement = json.loads(files['measurement'].read_text()) if files['measurement'] else {}
    resources = measurement.get('resources') or (
        parse_utilization(files['utilization']) if files['utilization'] else None)
    timing = _compact_timing(measurement.get('timing'))
    clock = measurement.get('core_clock') or (
        parse_core_clock(files['core_clock']) if files['core_clock'] else None)
    unconstrained = parse_unconstrained(files['timing_summary']) if files['timing_summary'] else {}
    if timing is None and files['timing_summary']:
        timing = parse_timing_summary(files['timing_summary'])
    if files['endpoints']:
        endpoint_sample = parse_endpoint_sample(files['endpoints'])
    else:
        endpoint_sample = None
    path_summary = parse_timing_path(files['timing_path']) if files['timing_path'] else None
    targeted_path = parse_timing_path(files['targeted_path']) if files['targeted_path'] else None
    if path_summary is None and isinstance(timing, dict):
        path_summary = next((timing.get(kind, {}).get('sample', {}).get('worst_sampled_path')
                             for kind in ('max', 'min')
                             if isinstance(timing.get(kind), dict) and
                             isinstance(timing[kind].get('sample'), dict) and
                             timing[kind]['sample'].get('worst_sampled_path')), None)
    checks = {}
    if files['implementation_checks']:
        with files['implementation_checks'].open(encoding='utf-8', errors='replace', newline='') as stream:
            checks = {row['check']: row['value'] for row in csv.DictReader(stream, delimiter='\t')}
    return {
        'directory': str(directory),
        'stage': measurement.get('stage'),
        'resources': resources,
        'timing': timing,
        'clock': clock,
        'worst_path': path_summary,
        'targeted_path': targeted_path,
        'endpoint_sample': endpoint_sample,
        'unconstrained': unconstrained or None,
        'route_status': parse_route_status(files['route_status']) if files['route_status'] else None,
        'drc': parse_drc(files['drc']) if files['drc'] else None,
        'implementation_checks': checks or None,
        'files': {key: file.name for key, file in files.items() if file is not None},
    }


def _fmt(value, unit=''):
    return 'n/a' if value is None else f'{value}{unit}'


def render_text(rows):
    lines = []
    for row in rows:
        resources = row.get('resources') or {}
        timing = row.get('timing') or {}
        max_timing = timing.get('max') or {}
        path = row.get('worst_path') or {}
        fields = [
            row['directory'],
            f"LUT={_fmt(resources.get('slice_luts'))}",
            f"FF={_fmt(resources.get('slice_registers'))}",
            f"DSP={_fmt(resources.get('dsps'))}",
            f"WNS={_fmt(max_timing.get('wns_ns'), ' ns')}",
            f"TNS={_fmt(max_timing.get('tns_ns'), ' ns')}",
        ]
        if max_timing.get('failing_endpoints') is not None:
            fields.append(f"setup_fail={max_timing['failing_endpoints']}/{_fmt(max_timing.get('endpoints'))}")
        min_timing = timing.get('min') or {}
        if min_timing.get('wns_ns') is not None:
            fields.append(f"WHS={_fmt(min_timing.get('wns_ns'), ' ns')}")
        clock = row.get('clock') or {}
        frequency = clock.get('configured_frequency_mhz') or clock.get('definition_frequency_mhz')
        period = clock.get('configured_period_ns') or clock.get('definition_period_ns') or clock.get('period_ns')
        if frequency is not None or period is not None:
            fields.append(f"clock={_fmt(frequency, ' MHz')}/{_fmt(period, ' ns')}")
        if path:
            fields.append(f"path={_fmt(path.get('startpoint'))} -> {_fmt(path.get('endpoint'))}")
            fields.append(f"delay={_fmt(path.get('data_path_delay_ns'), ' ns')}")
            fields.append(f"levels={_fmt(path.get('logic_levels'))}")
            if path.get('requirement_ns') is not None:
                fields.append(f"requirement={_fmt(path.get('requirement_ns'), ' ns')}")
        if row.get('targeted_path'):
            target = row['targeted_path']
            fields.append(f"target={_fmt(target.get('endpoint'))} slack={_fmt(target.get('slack_ns'), ' ns')}")
        if row.get('unconstrained'):
            fields.append('unconstrained=' + ','.join(
                f'{key}:{value}' for key, value in sorted(row['unconstrained'].items())))
        if row.get('route_status'):
            fields.append('route=' + '; '.join(row['route_status']))
        if row.get('drc'):
            drc = row['drc']
            fields.append(f"DRC={drc['fatal_errors']} fatal errors/{drc['errors']} errors/"
                          f"{drc['critical_warnings']} critical warnings/{drc['warnings']} warnings")
        lines.append(' | '.join(fields))
    return '\n'.join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', action='append', required=True, type=Path,
                        help='Vivado report directory; may be supplied more than once')
    parser.add_argument('--format', choices=('text', 'json'), default='text')
    parser.add_argument('--out', type=Path, help='Optional output file; parent directories are not created')
    args = parser.parse_args()
    try:
        rows = [summarize_directory(path) for path in args.directory]
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as error:
        parser.error(str(error))
    output = render_text(rows) if args.format == 'text' else json.dumps(rows, indent=2, ensure_ascii=False)
    if args.out:
        args.out.write_text(output + '\n', encoding='utf-8')
    print(output)


if __name__ == '__main__':
    main()
