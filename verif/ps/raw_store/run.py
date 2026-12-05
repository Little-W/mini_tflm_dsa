#!/usr/bin/env python3
"""Check RAW32 frame storage against saved input rows and an external RAM model."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'scripts/rtl'))
sys.path.insert(0, str(ROOT/'veri/sim'))
from source_files import input_files, with_dependencies
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def code(text):
    return re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', ' ', text, flags=re.S)


def historical_reference(revision, out, env, source_root):
    """Collect and rename a complete, isolated historical RTL dependency group."""
    archive = subprocess.run(['git', '-C', str(ROOT), 'archive', '--format=tar', revision, 'rtl'],
                             cwd=out, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    files, definitions, catalog = {}, {}, {}
    with tarfile.open(fileobj=io.BytesIO(archive.stdout), mode='r:') as tar:
        for entry in tar:
            path = Path(entry.name)
            if not entry.isfile() or path.suffix not in ('.v', '.sv'):
                continue
            text = tar.extractfile(entry).read().decode('utf-8')
            files[entry.name] = text
            names = re.findall(r'\b(?:module|package)\s+(\w+)\b', code(text))
            if len(names) != len(set(names)):
                raise RuntimeError(f'历史源文件包含重复模块: {entry.name}')
            definitions[entry.name] = set(names)
            for name in names:
                catalog.setdefault(name, []).append(entry.name)
    candidates = catalog.get('ps_frame_store', [])
    if len(candidates) != 1:
        raise RuntimeError('历史版本的 ps_frame_store 定义不存在或不唯一')
    current_names = set()
    for path in (source_root/'rtl').rglob('*'):
        if path.suffix in ('.v', '.sv') and path.is_file():
            current_names.update(re.findall(r'\b(?:module|package)\s+(\w+)\b', code(path.read_text())))
    selected, pending = set(), [candidates[0]]
    while pending:
        path = pending.pop()
        if path in selected:
            continue
        text = files[path]
        if re.search(r'`include\b', code(text)):
            raise RuntimeError(f'历史源文件包含未解析的 include: {path}')
        directives = set(re.findall(r'`([A-Za-z_]\w*)', code(text)))
        unsupported = directives - {'default_nettype', 'timescale', 'ifdef', 'ifndef',
                                    'elsif', 'else', 'endif', 'resetall'}
        if unsupported:
            raise RuntimeError(f'历史源文件包含未解析的宏: {path}: {sorted(unsupported)}')
        selected.add(path)
        tokens = set(re.findall(r'\b[A-Za-z_]\w*\b', code(text)))
        missing = (tokens & current_names) - catalog.keys()
        if missing:
            raise RuntimeError(f'历史模块定义不完整: {path}: {sorted(missing)}')
        for name in sorted(tokens & catalog.keys()):
            if len(catalog[name]) != 1:
                raise RuntimeError(f'历史模块定义不唯一: {name}')
            if catalog[name][0] not in selected:
                pending.append(catalog[name][0])
    names = set().union(*(definitions[path] for path in selected))
    rename = {name: ('ps_frame_store_ref' if name == 'ps_frame_store' else name+'_historical')
              for name in names}
    if len(set(rename.values())) != len(rename) or set(rename.values()) & current_names:
        raise RuntimeError('历史模块重命名发生冲突')
    pattern = re.compile(r'\b(?:'+'|'.join(re.escape(name) for name in sorted(names, key=len, reverse=True))+r')\b')
    reference = out/'ps_frame_store_ref.sv'
    reference.write_text('\n'.join(pattern.sub(lambda match: rename[match.group()], files[path])
                                   for path in sorted(selected)))
    return reference, {path: hashlib.sha256(files[path].encode()).hexdigest() for path in sorted(selected)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--jobs', type=int, default=1)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--large', action='store_true', help='Fill every data-bank word, including a 256-row frame')
    parser.add_argument('--reference', help='Compare every output cycle against this git revision')
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error('--jobs must be positive')
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator not found: {args.verilator}')
    verilator = str(Path(executable).resolve())
    source_root = args.source_root.resolve()
    out = resolve_build_directory(args.out)
    if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('--out must be an empty subdirectory of build')
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    rtl = with_dependencies([HERE/'tb.sv', source_root/'rtl/npu/ps_compact/ps_frame_store.sv'], source_root)
    tracked = input_files(rtl + [HERE/'main.cpp', Path(__file__).resolve(),
                          ROOT/'scripts/rtl/source_files.py', ROOT/'veri/sim/build_paths.py'], source_root)
    hashes = {str(path): digest(path) for path in tracked}
    compile_sources = rtl + [HERE/'main.cpp']
    reference_hash = None
    reference_sources = {}
    if args.reference:
        reference, reference_sources = historical_reference(args.reference, out, env, source_root)
        reference_hash = digest(reference)
        compile_sources.append(reference)
    command = [verilator, '--cc', '--exe', '--build', '--assert', '-Wno-fatal',
               '--top-module', 'ps_raw_store_tb', '--Mdir', str(out/'obj'),
               '-j', str(args.jobs), '-CFLAGS', '-std=c++20 -O1 -fsanitize=undefined',
               '-LDFLAGS', '-fsanitize=undefined', *map(str, compile_sources)]
    if args.large:
        command.append('-GMAX_FRAME_ROWS=256')
    if args.reference:
        command.append('-DPS_COMPARE_REFERENCE')
    with (out/'compile.log').open('w') as log:
        subprocess.run(command, cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    binary = out/'obj/Vps_raw_store_tb'
    result = subprocess.run([str(binary), *(['large'] if args.large else [])], cwd=out, env=env,
                            text=True, capture_output=True)
    (out/'run.log').write_text(result.stdout+result.stderr)
    if result.returncode or 'RAW_STORE_PASS' not in result.stdout:
        raise RuntimeError('RAW32 verification failed; see run.log')
    if any(digest(Path(path)) != value for path, value in hashes.items()):
        raise RuntimeError('Source files changed during verification')
    if args.reference and digest(reference) != reference_hash:
        raise RuntimeError('Historical reference changed during verification')
    summary = dict(passed=True, source_sha256=hashes, binary_sha256=digest(binary),
                   reference=args.reference, reference_sha256=reference_hash,
                   reference_source_sha256=reference_sources, compile_command=command,
                   result=result.stdout.strip())
    (out/'summary.json').write_text(json.dumps(summary, indent=2)+'\n')
    print(result.stdout, end='')


if __name__ == '__main__':
    main()
