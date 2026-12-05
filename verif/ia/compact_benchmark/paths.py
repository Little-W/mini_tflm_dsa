"""为基准测试分配独立的构建输出目录。"""
from pathlib import Path
import os
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def allocate_output(path, inputs=()):
    base = resolve_build_directory(path)
    for item in inputs:
        if item is None:
            continue
        source = Path(item).resolve()
        if base.is_relative_to(source) or source.is_relative_to(base):
            raise ValueError(f'输出目录与输入路径重叠: {base}, {source}')
    try:
        base.mkdir(parents=True, exist_ok=False)
        return base
    except FileExistsError:
        if not base.is_dir():
            raise ValueError(f'输出路径不是目录: {base}')
        return resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=base))


def activate_output(out):
    os.environ.update(tool_environment(out))
    os.chdir(out)
    print('OUTPUT_DIRECTORY', out, flush=True)
