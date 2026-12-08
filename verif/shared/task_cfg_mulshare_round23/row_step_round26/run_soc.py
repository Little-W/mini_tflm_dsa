#!/usr/bin/env python3
"""Run the prepared candidate SoC synthesis after resource coordination."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[4]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--prepared', required=True, type=Path)
    parser.add_argument('--vivado', default='vivado')
    args = parser.parse_args()
    out = resolve_build_directory(args.prepared)
    manifest = json.loads((out/'preparation.json').read_text())
    if manifest.get('prepared') is not True or manifest.get('replacement_count') != 1:
        raise RuntimeError('综合准备记录无效')
    for name, expected in manifest['inputs_sha256'].items():
        path = Path(name)
        if not path.is_file() or digest(path) != expected:
            raise RuntimeError(f'综合准备输入发生变化: {path}')
    if (out/'measurement').exists() or (out/'run.log').exists():
        raise RuntimeError('综合输出已存在；请先使用新的空目录重新准备')
    exe = shutil.which(args.vivado)
    if not exe: raise RuntimeError('未找到 Vivado')
    command = [str(Path(exe).resolve()), *manifest['run_command'][1:]]
    env = tool_environment(out)
    env['VIVADO_JOBS'] = '1'
    with (out/'run.log').open('x') as stream:
        result = subprocess.run(command, cwd=out, env=env, stdout=stream, stderr=subprocess.STDOUT)
    print(json.dumps({'returncode': result.returncode, 'log': str(out/'run.log'),
                      'measurement': str(out/'measurement')}), flush=True)
    return result.returncode


if __name__ == '__main__':
    raise SystemExit(main())
