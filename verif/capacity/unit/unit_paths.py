"""为容量单元测试创建隔离的临时目录。"""
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

_RUN = None


def configure_temporary_files():
    global _RUN
    if _RUN is not None:
        return _RUN
    requested = os.environ.get('TMPDIR')
    try:
        parent = resolve_build_directory(requested) if requested else None
    except ValueError:
        parent = None
    if parent is None or parent == (ROOT / 'build').resolve():
        parent = resolve_build_directory(ROOT / 'build/verification/capacity/unit')
    parent.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix='run-', dir=parent))
    environment = tool_environment(run)
    os.environ.update(environment)
    tempfile.tempdir = environment['TMPDIR']
    _RUN = run
    return _RUN


def make_inspection_command(directory):
    if directory != 'veri/sim':
        return ['make', '--no-print-directory', '-C', str(ROOT / directory)]
    base = resolve_build_directory(ROOT / 'build/verification/uvm')
    base.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix='capacity-unit-', dir=base))
    work = run / 'work'
    work.mkdir()
    return ['make', '--no-print-directory', '-C', str(work),
            '-f', str(ROOT / 'veri/sim/Makefile'), f'UVM_BUILD_ROOT={run}']
