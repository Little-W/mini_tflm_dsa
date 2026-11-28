#!/usr/bin/env python3
"""映射完整缓存，或核对已完成映射的源文件后重新计算实际连接路径。"""
import argparse
from collections import Counter
import gzip
import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
ENV = dict(os.environ, PYTHONDONTWRITEBYTECODE='1')


def digest(path, decompress=False):
    path = Path(path)
    opener = gzip.open if decompress and path.suffix == '.gz' else open
    value = hashlib.sha256()
    with opener(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def available(path):
    return path if path.exists() else path.with_suffix(path.suffix + '.gz')


def run(command, log):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=ROOT, env=ENV,
                       stdout=stream, stderr=subprocess.STDOUT, check=True)


def verify_inputs(case, source, mapped):
    manifest = json.loads((mapped / 'manifest.json').read_text())
    original = json.loads((source / 'manifest.json').read_text())
    for key in ('top', 'parameters', 'options'):
        assert manifest[key] == case[key] == original[key], key
    assert manifest['sources_sha256'] == original['sources_sha256']
    expected = {name: digest(name) for name in case['sources']}
    required = Counter(expected.values())
    measured = Counter(manifest['sources_sha256'].values())
    assert not required - measured, 'Mapped RTL differs from the selected source files'
    # 内容相同的参考副本允许更换路径；综合器补充的公共源文件仍逐个核对。
    remaining = required.copy()
    additional = {}
    for name, value in manifest['sources_sha256'].items():
        if remaining[value]:
            remaining[value] -= 1
        else:
            path = Path(name) if Path(name).is_absolute() else ROOT / name
            assert digest(path) == value, name
            additional[str(path)] = value
    mapping = manifest['lut_mapping']
    assert mapping['mode'] == 'physical-cost'
    assert mapping['delay_target_ps'] == 6667 and mapping['wire_delay_ps'] == 300
    assert mapping['max_lut_inputs'] == 8 and mapping['functional_verification_required']
    stage = json.loads((mapped / 'mapping_stage.json').read_text())
    graph = available(mapped / 'mapped.json')
    assert digest(graph, decompress=True) == stage['mapped_json_sha256']
    checkpoint = available(source / 'pre_lut.il')
    stages = json.loads((source / 'stages.json').read_text())
    assert digest(checkpoint, decompress=True) == stages['02_pre_lut']['output_sha256']
    assert digest(checkpoint, decompress=True) == manifest['pre_lut_origin']['sha256']
    result = json.loads((mapped / 'summary.json').read_text())
    assert result['functional_verification']['passed']
    assert digest(mapped / 'manifest.json') == result['manifest_sha256']
    return dict(source_sha256=expected, additional_source_sha256=additional,
                source_manifest_sha256=digest(source / 'manifest.json'),
                mapping_manifest_sha256=digest(mapped / 'manifest.json'),
                mapping_stage_sha256=digest(mapped / 'mapping_stage.json'),
                checkpoint_sha256=stages['02_pre_lut']['output_sha256'],
                mapped_sha256=stage['mapped_json_sha256'],
                functional_verification=result['functional_verification'],
                source_directory=str(source), mapped_directory=str(mapped))


def compress_outputs(source, mapped):
    records = []
    for path in (source / 'elaborated.il', source / 'pre_lut.il',
                 mapped / 'mapped.json', mapped / 'mapped.v'):
        if not path.exists():
            continue
        value = digest(path)
        compressed = path.with_suffix(path.suffix + '.gz')
        with path.open('rb') as input_stream, gzip.open(compressed, 'wb', compresslevel=6) as output:
            shutil.copyfileobj(input_stream, output)
        assert digest(compressed, decompress=True) == value
        records.append(dict(original_path=str(path), original_sha256=value,
                            original_bytes=path.stat().st_size,
                            compressed_path=str(compressed), compressed_sha256=digest(compressed),
                            compressed_bytes=compressed.stat().st_size))
        path.unlink()
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--resume', action='store_true')
    parser.add_argument('--reuse-reference', type=Path,
                        help='已完成的参考 pre_lut 目录；映射目录为其同级的 NAME_mapped')
    parser.add_argument('--reuse-current', type=Path,
                        help='已完成的生产 pre_lut 目录；与 --reuse-reference 一起使用')
    parser.add_argument('--keep-netlists', action='store_true', help='新映射完成后保留未压缩网表')
    args = parser.parse_args()
    if bool(args.reuse_reference) != bool(args.reuse_current):
        parser.error('复用时必须同时提供参考与生产映射目录')
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    cases = runpy.run_path(str(HERE / 'cases.py'))['cases'](ROOT)
    inspect = runpy.run_path(str(HERE / 'inspect_mapping.py'))['inspect']
    config = out / 'cases.json'
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2) + '\n')
    reused = bool(args.reuse_reference)
    locations = dict(reference=args.reuse_reference, current=args.reuse_current)
    summary = dict(parameters=cases['current']['parameters'],
                   mapping_mode='physical-cost', depth_unit='combinational cells',
                   reused_completed_mapping=reused, placed_and_routed=False)
    compressed = []
    for label, case in cases.items():
        source = locations[label].resolve() if reused else out / label
        mapped = source.with_name(source.name + '_mapped')
        if not reused:
            resume = ['--resume'] if args.resume else []
            run([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--case-config', config,
                 '--cases', label, '--out', out, '--through', 'pre_lut', *resume],
                out / (label + '_pre.log'))
            run([sys.executable, ROOT / 'scripts/fpga/remap_fpga_luts.py', '--source', source,
                 '--out', mapped, '--mode', 'physical-cost', '--delay-target-ps', '6667',
                 '--wire-delay-ps', '300', '--max-lut-inputs', '8',
                 '--discard-abc9-temporaries', *resume], out / (label + '_map.log'))
        records = verify_inputs(case, source, mapped)
        result = inspect(source, mapped, out / (label + '_paths'))
        assert result['mapped_sha256'] == records['mapped_sha256']
        result['provenance'] = records
        summary[label] = result
        if not reused and not args.keep_netlists:
            compressed.extend(compress_outputs(source, mapped))
        print(label, json.dumps(dict(paths={name: value['depth'] for name, value in result['paths'].items()},
                                    logic_lut_cells=result['resources']['logic_lut_cells'])), flush=True)
    if compressed:
        (out / 'compressed_netlists.json').write_text(json.dumps(
            dict(verified_decompressed_sha256=True, files=compressed), indent=2) + '\n')
    (out / 'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
