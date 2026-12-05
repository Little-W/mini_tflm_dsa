#!/usr/bin/env python3
"""准备并检查指定版本的线性 DMA 参考源码。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
SOURCE = 'rtl/npu/dma/axi_linear_block_dma.sv'
TOP = ROOT / 'verif/dma/linear_context/linear_dma_4k_top.sv'
sys.dont_write_bytecode = True


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference', default='38f32d93')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--verilator', default='verilator')
    args = parser.parse_args()
    if args.reference.startswith('-') or ':' in args.reference:
        parser.error('参考版本格式无效')
    paths = runpy.run_path(str(ROOT / 'veri/sim/build_paths.py'))
    try:
        base = paths['resolve_build_directory'](args.out)
    except ValueError as error:
        parser.error(str(error))
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator not found: {args.verilator}')
    verilator = str(Path(executable).resolve())
    try:
        base.mkdir(parents=True, exist_ok=False)
        out = base
    except FileExistsError:
        if not base.is_dir():
            parser.error(f'Output is not a directory: {base}')
        out = paths['resolve_build_directory'](tempfile.mkdtemp(prefix='run-', dir=base))
    environment = paths['tool_environment'](out)
    print('REFERENCE_SOURCE_ROOT', out, flush=True)

    def capture(command, log):
        result = subprocess.run(command, cwd=out, env=environment, capture_output=True)
        log.write_bytes(result.stderr)
        if result.returncode:
            raise RuntimeError(f'命令执行失败：{log}')
        return result.stdout

    git_command = ['git', '-C', str(ROOT), 'rev-parse', '--verify', args.reference + '^{commit}']
    commit = capture(git_command, out / 'git_revision.log').decode().strip()
    tree_command = ['git', '-C', str(ROOT), 'ls-tree', '-r', '--name-only', commit, '--', 'rtl']
    tree = capture(tree_command, out / 'git_tree.log').decode().splitlines()
    candidates = [name for name in tree if Path(name).name == 'axi_linear_block_dma.sv']
    preferred = [name for name in (SOURCE, 'rtl/npu/dma/block/axi_linear_block_dma.sv') if name in candidates]
    if preferred:
        historical_source = preferred[0]
    elif len(candidates) == 1:
        historical_source = candidates[0]
    else:
        raise RuntimeError('无法唯一确定参考版本的线性DMA源码')
    source_command = ['git', '-C', str(ROOT), 'show', f'{commit}:{historical_source}']
    content = capture(source_command, out / 'git_source.log')
    source = out / SOURCE
    source.parent.mkdir(parents=True)
    source.write_bytes(content)
    local_sources = {source, TOP}
    historical_dependencies = {}
    source_text = re.sub(rb'//[^\n]*|/\*.*?\*/', b' ', content, flags=re.S)
    if re.search(rb'\bREGFILE\s*(?:#\s*\(|[A-Za-z_]\w*\s*\()', source_text):
        regfile_candidates = [name for name in tree if Path(name).name == 'REGFILE.v']
        if len(regfile_candidates) != 1:
            raise RuntimeError('无法唯一确定参考版本的REGFILE源码')
        regfile_name = regfile_candidates[0]
        regfile_command = ['git', '-C', str(ROOT), 'show', f'{commit}:{regfile_name}']
        regfile_content = capture(regfile_command, out / 'git_regfile.log')
        if not re.search(rb'\bmodule\s+REGFILE\b', regfile_content):
            raise RuntimeError('参考版本的REGFILE源码缺少模块定义')
        regfile = out / regfile_name
        regfile.parent.mkdir(parents=True, exist_ok=True)
        regfile.write_bytes(regfile_content)
        local_sources.add(regfile)
        historical_dependencies[regfile_name] = {'sha256': digest(regfile), 'command': regfile_command}

    dependency_script = ROOT / 'scripts/rtl/source_files.py'
    dependencies = runpy.run_path(str(dependency_script))
    rtl = dependencies['with_dependencies']([source, TOP, *sorted(local_sources - {source, TOP})], ROOT)
    inputs = dependencies['input_files'](rtl, ROOT)
    original_hashes = {}
    copied = {}
    for path in inputs:
        path = path.resolve()
        if path in local_sources:
            continue
        if not path.is_relative_to(ROOT) or not any(path.is_relative_to(ROOT / name)
                                                    for name in ('rtl', 'include', 'asic/rtl')):
            raise RuntimeError(f'参考源码依赖不在允许的源码目录：{path}')
        relative = path.relative_to(ROOT)
        destination = out / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        original_hashes[str(relative)] = digest(path)
        shutil.copyfile(path, destination)
        if digest(destination) != original_hashes[str(relative)]:
            raise RuntimeError(f'参考源码复制不一致：{relative}')
        copied[str(relative)] = digest(destination)

    import pyosys
    library = Path(pyosys.__file__).parent / 'share/xilinx/cells_sim.v'
    library_sha256 = digest(library)
    library_text = library.read_text()
    if digest(library) != library_sha256:
        raise RuntimeError('FPGA模型库在读取期间发生变化')
    match = re.search(r'^module LUT6_2\b.*?^endmodule', library_text, re.M | re.S)
    if match is None:
        raise RuntimeError('FPGA模型库缺少LUT6_2')
    model = out / 'lint/lut6_2.sv'
    model.parent.mkdir(parents=True)
    model.write_text(match[0] + '\n')
    version_command = [verilator, '--version']
    version = capture(version_command, out / 'verilator_version.log').decode().strip()
    tool_sha256 = digest(Path(verilator))
    top_sha256 = digest(TOP)
    source_sha256 = digest(source)
    model_sha256 = digest(model)
    rtl_copies = [path if path in local_sources else out / path.relative_to(ROOT)
                  for path in rtl]
    report = {'passed': False, 'reference': args.reference, 'reference_commit': commit,
              'reference_source_path': historical_source,
              'source_sha256': {SOURCE: source_sha256,
                                **{name: item['sha256'] for name, item in historical_dependencies.items()},
                                **copied},
              'historical_dependencies': historical_dependencies,
              'test_top': str(TOP), 'test_top_sha256': top_sha256,
              'primitive_library_sha256': library_sha256, 'primitive_model_sha256': model_sha256,
              'verilator': verilator, 'verilator_sha256': tool_sha256,
              'verilator_version': version, 'version_command': version_command,
              'git_revision_command': git_command, 'git_tree_command': tree_command,
              'git_source_command': source_command,
              'lint': []}
    manifest = out / 'source_manifest.json'
    manifest.write_text(json.dumps(report, indent=2) + '\n')
    for fpga in (False, True):
        for bus in (32, 64):
            name = ('fpga' if fpga else 'generic') + str(bus)
            folder = out / 'lint' / name
            folder.mkdir()
            command = [verilator, '--lint-only', '--assert', '-Wno-fatal',
                       '--top-module', 'linear_dma_4k_top', '--Mdir', str(folder / 'obj'),
                       f'-GBUS_WIDTH={bus}', '-I' + str(out / 'include'),
                       *(['-DSYNTHESIS=1', '-DXILINX_FPGA=1', str(model)] if fpga else []),
                       *map(str, rtl_copies)]
            entry = {'name': name, 'command': command, 'returncode': None}
            report['lint'].append(entry)
            manifest.write_text(json.dumps(report, indent=2) + '\n')
            result = subprocess.run(command, cwd=folder, env=environment,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            log = folder / 'lint.log'
            log.write_bytes(result.stdout)
            entry.update(returncode=result.returncode, log=str(log), log_sha256=digest(log))
            manifest.write_text(json.dumps(report, indent=2) + '\n')
            if result.returncode:
                raise RuntimeError(f'参考源码展开失败：{log}')
    if (digest(source) != source_sha256 or digest(TOP) != top_sha256 or
            digest(model) != model_sha256 or digest(library) != library_sha256 or
            digest(Path(verilator)) != tool_sha256 or
            any(digest(out / name) != item['sha256'] for name, item in historical_dependencies.items()) or
            any(digest(ROOT / name) != value or digest(out / name) != value
                for name, value in original_hashes.items())):
        raise RuntimeError('参考源码、工具或依赖在准备期间发生变化')
    report['passed'] = True
    manifest.write_text(json.dumps(report, indent=2) + '\n')


if __name__ == '__main__':
    main()
