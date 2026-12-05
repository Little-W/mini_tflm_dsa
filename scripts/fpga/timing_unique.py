#!/usr/bin/env python3
"""Select worst setup paths with distinct endpoint pins from Vivado reports."""

import argparse
import csv
from collections import defaultdict
from decimal import Decimal, InvalidOperation
from pathlib import Path
import re
import sys


FIELDS = ('delay_type', 'clock', 'clock_period_ns', 'startpoint', 'endpoint', 'slack_ns', 'logic_levels')
PROJECT_ROOT = Path(__file__).resolve().parents[2]
SLACK = re.compile(r'^Slack \([^)]*\)\s*:\s*(\S+)ns\b')
INDEX = re.compile(r'^===== Endpoint (\d+): (.+) =====$')
SCOPES = (
    ('cpu', ('u_picorv32',)), ('axi', ('g_npu_axi_timing_buffer', 'u_cpu_axi_read_pingpong', 'u_cpu_axi_write_pingpong', 'u_axi_sim_ram')),
    ('control', ('u_npu_axil_reg_if', 'u_npu_controller', 'u_frame_address')),
    ('scheduler', ('u_scheduler',)), ('dma', ('u_block_dma_arbiter',)),
    ('im2col', ('g_im2col.u_frontend',)), ('vector', ('g_vector_engine.u_engine',)),
    ('requant', ('u_vec_requant',)), ('compute', ('u_compute_core',)),
    ('ia_loader', ('u_ia_loader',)), ('kernel_loader', ('u_kernel_loader',)),
    ('ps_storage', ('u_ps_buffer',)), ('shared_storage', ('g_shared_ia_ps', 'u_vector_shared_store')),
    ('s16_backend', ('u_s16_backend',)),
)


def number(value, name):
    try:
        result = Decimal(value)
    except InvalidOperation as exc:
        raise ValueError(f'invalid {name}: {value!r}') from exc
    if not result.is_finite():
        raise ValueError(f'invalid {name}: {value!r}')
    return result


def scope(path):
    # Prefer the deepest named scope when hierarchical scopes overlap.
    parts = path.split('/')
    for part in reversed(parts):
        for label, names in SCOPES:
            if any(name in part for name in names):
                return label
    for i, part in enumerate(parts[:-1]):
        if part == 'u_npu_top' and i + 1 < len(parts) - 1:
            return 'other:' + parts[i + 1]
    return 'other:' + (parts[0] if len(parts) > 1 else 'top')


def load_report(path):
    indices, details = {}, []
    current = None
    with path.open(encoding='utf-8') as stream:
        for line_no, line in enumerate(stream, 1):
            line = line.rstrip('\n\r')
            m = INDEX.match(line)
            if m:
                i, endpoint = int(m[1]), m[2]
                if i in indices:
                    raise ValueError(f'duplicate report index {i}')
                indices[i] = endpoint
            m = SLACK.match(line)
            if m:
                if current is not None:
                    details.append(current)
                current = {'slack': number(m[1], 'report slack'), 'line': line_no}
            elif current is not None:
                for key, label in (('startpoint', 'Source:'), ('endpoint', 'Destination:')):
                    stripped = line.strip()
                    if stripped.startswith(label):
                        if key in current:
                            raise ValueError(f'duplicate {label} at line {line_no}')
                        current[key] = stripped[len(label):].strip()
    if current is not None:
        details.append(current)
    if sorted(indices) != list(range(1, len(indices) + 1)) or len(indices) != len(details):
        raise ValueError('report index and detail counts disagree')
    lookup = defaultdict(list)
    for i, detail in enumerate(details, 1):
        if not detail.get('startpoint') or detail.get('endpoint') != indices[i]:
            raise ValueError(f'report index {i} does not match detail')
        lookup[(detail['startpoint'], detail['endpoint'], detail['slack'])].append((i, detail['line']))
    return lookup


def process(table, report, output, count=500):
    if count < 1:
        raise ValueError('count must be positive')
    build = (PROJECT_ROOT / 'build').resolve()
    output = output.resolve()
    if not output.is_relative_to(build) or output == build:
        raise ValueError('output directory must be inside build')
    lookup = load_report(report)
    rows = []
    with table.open(encoding='utf-8', newline='') as stream:
        reader = csv.DictReader(stream, delimiter='\t')
        if tuple(reader.fieldnames or ()) != FIELDS:
            raise ValueError('unexpected TSV header')
        for line, row in enumerate(reader, 2):
            if None in row or any(not row[key] for key in FIELDS):
                raise ValueError(f'invalid TSV row {line}')
            if row['delay_type'] != 'max' or number(row['clock_period_ns'], 'clock period') <= 0:
                raise ValueError(f'invalid timing type or clock period at row {line}')
            if not row['logic_levels'].isdigit():
                raise ValueError(f'invalid logic levels at row {line}')
            row['_slack'] = number(row['slack_ns'], 'slack')
            key = (row['startpoint'], row['endpoint'], row['_slack'])
            if key not in lookup or not lookup[key]:
                raise ValueError(f'no matching detail for row {line}')
            row['_index'], row['_line'] = lookup[key].pop(0)
            rows.append(row)
    chosen = {}
    for row in rows:
        old = chosen.get(row['endpoint'])
        if old is None or row['_slack'] < old['_slack']:
            chosen[row['endpoint']] = row
        elif row['_slack'] == old['_slack'] and any(row[k] != old[k] for k in FIELDS if k != 'slack_ns'):
            raise ValueError(f'conflicting equal-slack paths for endpoint {row["endpoint"]}')
    if len(chosen) < count:
        raise ValueError(f'insufficient unique endpoints: {len(chosen)}; required {count}')
    selected = sorted(chosen.values(), key=lambda r: (r['_slack'], r['endpoint'], r['startpoint']))[:count]
    output.mkdir(parents=True, exist_ok=True)
    destinations = [output / 'selected.tsv', output / 'module_pairs.tsv']
    if any(p.resolve() in (table.resolve(), report.resolve()) for p in destinations):
        raise ValueError('output would overwrite an input')
    with destinations[0].open('w', encoding='utf-8', newline='') as stream:
        fields = ('report_index', 'report_line', 'source_module', 'destination_module') + FIELDS
        writer = csv.DictWriter(stream, fieldnames=fields, delimiter='\t', extrasaction='ignore', lineterminator='\n')
        writer.writeheader()
        for row in selected:
            row.update(report_index=row['_index'], report_line=row['_line'], source_module=scope(row['startpoint']), destination_module=scope(row['endpoint']))
            writer.writerow(row)
    groups = defaultdict(list)
    for row in selected:
        groups[(row['source_module'], row['destination_module'])].append(row)
    with destinations[1].open('w', encoding='utf-8', newline='') as stream:
        fields = ('source_module', 'destination_module', 'count', 'worst_slack_ns', 'report_index', 'report_line', 'startpoint', 'endpoint')
        writer = csv.DictWriter(stream, fieldnames=fields, delimiter='\t', lineterminator='\n')
        writer.writeheader()
        for (source, destination), group in sorted(groups.items(), key=lambda item: (-len(item[1]), item[0])):
            worst = group[0]
            writer.writerow(dict(source_module=source, destination_module=destination, count=len(group), worst_slack_ns=worst['slack_ns'], report_index=worst['_index'], report_line=worst['_line'], startpoint=worst['startpoint'], endpoint=worst['endpoint']))
    return len(rows), len(chosen), len(selected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--table', required=True, type=Path)
    parser.add_argument('--report', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--count', type=int, default=500)
    args = parser.parse_args()
    try:
        rows, unique, selected = process(args.table, args.report, args.output, args.count)
    except (OSError, ValueError, csv.Error) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 1
    print(f'input={rows} unique_endpoints={unique} selected={selected}; each endpoint keeps its worst sampled path')
    return 0


if __name__ == '__main__':
    sys.exit(main())
