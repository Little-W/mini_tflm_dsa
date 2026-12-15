#!/usr/bin/env python3
"""按 SoC 的实际前端参数综合并检查全部相连的寄存器路径。"""
from pathlib import Path
import argparse
import hashlib
import json
import runpy
import subprocess
import sys
import tarfile
from source_sections import read_module

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--resume', action='store_true')
    parser.add_argument('--require-depth', action='store_true')
    args = parser.parse_args()
    source, out = args.source_root.resolve(), args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    parameters = dict(SIZE=16, LANES=8, BUS_WIDTH=64, SLOT_W=6,
        CACHE_SETS=16, CACHE_WAYS=2, LINE_BYTES=128,
        REGISTER_DESCRIPTOR=1, REGISTER_ROW_ADDRESS=1, REGISTER_CACHE_REQUEST=1,
        CACHE_RESPONSE_DEPTH=2, DMA_MAX_BYTES=2048)
    resolver = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))
    resolve = resolver['with_dependencies']
    sources = resolve([source / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv',
                       read_module(source, 'frontend')[0]], source)
    inputs = resolver['input_files'](sources, source)
    hashes = {str(path.relative_to(source)): digest(path) for path in inputs}
    snapshot_path = out / 'source_snapshot.json'
    archive = out / 'source_inputs.tar.gz'
    if args.resume and snapshot_path.exists():
        snapshot = json.loads(snapshot_path.read_text())
        if snapshot['source_sha256'] != hashes or snapshot['parameters'] != parameters:
            raise RuntimeError('恢复测量时源文件或参数与已保存内容不一致')
        if digest(archive) != snapshot['source_archive_sha256']:
            raise RuntimeError('源文件归档与记录不一致')
    else:
        if snapshot_path.exists():
            raise RuntimeError('输出目录已有固定源码记录，请使用新的目录或恢复选项')
        with tarfile.open(archive, 'w:gz') as stream:
            for path in inputs:
                stream.add(path, arcname=str(path.relative_to(source)), recursive=False)
        snapshot = dict(revision=subprocess.check_output(
            ['git', 'rev-parse', 'HEAD'], cwd=source, text=True).strip(),
            parameters=parameters, source_sha256=hashes,
            source_archive_sha256=digest(archive))
        snapshot_path.write_text(json.dumps(snapshot, ensure_ascii=False, indent=2) + '\n')
    if any(digest(source / name) != value for name, value in hashes.items()):
        raise RuntimeError('归档期间源文件发生变化')
    case = dict(top='conv_im2col_frontend', parameters=parameters,
        configuration='16 行、8 通道、64 位读取、4 KiB 缓存、2 项需求队列的完整前端',
        options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1', '-I' + str(source / 'include')] +
                [f'-G{name}={value}' for name, value in parameters.items()],
        sources=list(map(str, sources)))
    config = out / 'cases.json'
    config.write_text(json.dumps({'frontend': case}, ensure_ascii=False, indent=2) + '\n')
    commands = [
        [sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--source-root', source,
         '--case-config', config, '--cases', 'frontend', '--out', out / 'pre', '--through', 'pre_lut'],
        [sys.executable, ROOT / 'scripts/fpga/remap_fpga_luts.py', '--source', out / 'pre/frontend',
         '--out', out / 'physical', '--mode', 'physical-cost', '--delay-target-ps', '6667',
         '--wire-delay-ps', '300', '--max-lut-inputs', '8', '--discard-abc9-temporaries'],
        [sys.executable, ROOT / 'scripts/fpga/netlist_metrics.py', out / 'physical/mapped.json',
         '--top', 'conv_im2col_frontend', '--out', out / 'expanded_metrics.json',
         '--register-origins', out / 'pre/frontend/pre_lut.il', '--path-limit', '20000',
         '--group-limit', '20000', '--minimum-path-cells', '11'],
    ]
    for index, command in enumerate(commands):
        if args.resume and index < 2:
            command.append('--resume')
        with (out / f'driver_{index}.log').open('w') as log:
            subprocess.run(list(map(str, command)), cwd=ROOT, stdout=log,
                           stderr=subprocess.STDOUT, check=True)
    result = json.loads((out / 'expanded_metrics.json').read_text())
    if not result['paths']['graph_complete'] or result['paths']['combinational_cycle_nodes']:
        raise RuntimeError('完整前端连接图不完整或包含组合环路')
    if any(digest(source / name) != value for name, value in hashes.items()):
        raise RuntimeError('测量期间源文件发生变化')
    (out / 'physical/critical_paths.json').write_text(json.dumps(result['paths'], indent=2) + '\n')
    summary = dict(revision=snapshot['revision'], parameters=parameters,
        graph_complete=True, source_sha256=hashes,
        source_archive_sha256=snapshot['source_archive_sha256'],
        mapped_sha256=digest(out / 'physical/mapped.json'),
        pre_lut_sha256=digest(out / 'pre/frontend/pre_lut.il'),
        resources=result['resources'],
        longest_register_path_cells=result['paths']['longest_register_path_cells'],
        register_path_requirement=result['register_path_requirement'],
        expanded_metrics_sha256=digest(out / 'expanded_metrics.json'),
        mapping=dict(mode='physical-cost', delay_target_ps=6667, wire_delay_ps=300, max_lut_inputs=8),
        measurement_source_sha256={name: digest(ROOT / name) for name in (
            'test/frontend_pipeline/measure_frontend.py', 'scripts/fpga/open_fpga_synth.py',
            'scripts/fpga/remap_fpga_luts.py', 'scripts/fpga/netlist_metrics.py',
            'scripts/fpga/lut_dependencies.py', 'scripts/rtl/source_files.py')})
    (out / 'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps({key: summary[key] for key in ('revision', 'resources',
        'longest_register_path_cells', 'register_path_requirement')}, ensure_ascii=False, indent=2))
    if args.require_depth and result['register_path_requirement']['met'] is not True:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
