"""为部分和回归隔离输出并核对NPU测试记录。"""
import hashlib
import os
from pathlib import Path
import re
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def prepare_output(path, inputs=()):
    base = resolve_build_directory(path)
    if base == (ROOT/'build').resolve():
        raise ValueError('输出不能为build根目录')
    for item in inputs:
        source = Path(item).resolve()
        if base.is_relative_to(source) or source.is_relative_to(base):
            raise ValueError('输出目录与输入路径重叠')
    try:
        base.mkdir(parents=True, exist_ok=False)
        out = base
    except FileExistsError:
        if not base.is_dir(): raise ValueError('输出路径不是目录')
        out = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=base))
    os.environ.update(tool_environment(out))
    print('OUTPUT_DIRECTORY', out, flush=True)
    return out


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def check_suite(result, out, cases):
    lines = (out / (result['name']+'.log')).read_text().splitlines()
    markers = [line for line in lines if line.startswith('CONV_NPU_PASS ')]
    return (result['passed'] and result['returncode']==0 and len(markers)==1 and
            bool(re.search(r'\btasks='+str(len(cases))+r'(?:\s|$)',markers[0])) and
            [row.get('task') for row in result['measurements']]==list(range(len(cases))) and
            all(row.get('error')==0 for row in result['measurements']))
