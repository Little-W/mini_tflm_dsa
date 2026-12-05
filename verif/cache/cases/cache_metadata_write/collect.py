#!/usr/bin/env python3
"""核对本轮事件与完整缓存比较，并收集实际连接路径和源文件摘要。"""
import argparse
import gzip
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
ALIASES = [
    'w:*u_metadata.i_metadata_hit', 'w:*u_metadata.i_hit_selected',
    'w:*u_metadata.u_rank_hit.i_hit', 'w:*u_metadata.u_rank_hit.i_selected',
]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def check_sources(sources):
    for name, value in sources.items():
        path = Path(name) if Path(name).is_absolute() else ROOT / name
        assert digest(path) == value, name


def checked_log(folder, name, expected):
    path = folder / name
    if path.exists():
        raw = path.read_bytes()
    else:
        path = path.with_suffix(path.suffix + '.gz')
        raw = gzip.decompress(path.read_bytes())
    assert hashlib.sha256(raw).hexdigest() == expected, name
    return dict(path=str(path), original_sha256=expected, stored_sha256=digest(path))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', type=Path, required=True)
    args = parser.parse_args()
    reports = args.reports.resolve()
    paths = {name: reports / name / 'summary.json' for name in ('parent', 'events', 'mapping')}
    results = {name: json.loads(path.read_text()) for name, path in paths.items()}
    parent, events, mapping = (results[name] for name in ('parent', 'events', 'mapping'))
    assert parent['passed'] and events['passed']
    assert parent['input_constraints'] == events['input_constraints'] == []
    assert parent['renamed_combinational_aliases'] == ALIASES
    assert parent['parameters'] == mapping['parameters']
    assert {item['mode'] for item in parent['results']} == {'generic', 'synthesis'}
    assert all(item['passed'] and item['compared_bits'] > 0 for item in parent['results'])
    assert {item['ways'] for item in events['sat']} == {1, 2, 3, 4}
    assert all(item['passed'] for item in events['sat'])
    assert {item['mode'] for item in events['four_state']} == {'generic', 'synthesis'}
    assert all(item['passed'] and item['every_input_bit_all_four_states'] for item in events['four_state'])
    assert events['unknown_guard_and_fallback_identical']
    assert parent['source_sha256'] == events['source_sha256']
    check_sources(parent['source_sha256'])
    logs = []
    for item in parent['results']:
        logs.append(checked_log(reports / 'parent', item['mode'] + '.log', item['log_sha256']))
    for item in events['sat']:
        logs.append(checked_log(reports / 'events', 'ways' + str(item['ways']) + '.log', item['log_sha256']))
    for item in events['four_state']:
        logs.append(checked_log(reports / 'events', item['mode'] + '_four_state.log', item['log_sha256']))
    for label in ('reference', 'current'):
        result = mapping[label]
        assert result['graph_complete'] and not result['combinational_cycle_nodes']
        assert not result['observation_registers_in_resource_counts']
        check_sources(result['provenance']['source_sha256'])
        check_sources(result['provenance']['additional_source_sha256'])
    destination = HERE / 'results'
    destination.mkdir(exist_ok=True)
    for name, result in results.items():
        (destination / (name + '.json')).write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    for label in ('reference', 'current'):
        target = destination / (label + '_paths')
        target.mkdir(exist_ok=True)
        for path in sorted((reports / 'mapping' / (label + '_paths')).glob('*.json')):
            (target / path.name).write_bytes(path.read_bytes())
    summary = dict(passed=True, parameters=parent['parameters'], input_constraints=[],
        clocked_state_changed=False, compared='complete public outputs, stored state, and final events',
        renamed_combinational_aliases=ALIASES,
        complete_cache_equivalent_bits={item['mode']: item['compared_bits'] for item in parent['results']},
        event_sat_ways=[item['ways'] for item in events['sat']],
        event_four_state_checks=sum(item['checks'] for item in events['four_state']),
        four_state_scope='every input bit in all four states; eight control bits exhaustive in eight backgrounds',
        mapping=mapping, checked_logs=logs,
        report_sha256={name: digest(path) for name, path in paths.items()},
        source_sha256={str(Path(name).relative_to(ROOT)): value for name, value in parent['source_sha256'].items()})
    (HERE / 'validation.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(dict(passed=True, complete_cache_equivalent_bits=summary['complete_cache_equivalent_bits'],
                         event_four_state_checks=summary['event_four_state_checks']), ensure_ascii=False))


if __name__ == '__main__':
    main()
