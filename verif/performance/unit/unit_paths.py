"""Create isolated temporary directories for performance unit tests."""
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory


def temporary_directory():
    requested = os.environ.get('TMPDIR')
    try:
        parent = resolve_build_directory(requested) if requested else None
    except ValueError:
        parent = None
    if parent is None or parent == (ROOT / 'build').resolve():
        parent = resolve_build_directory(ROOT / 'build/verification/performance/unit/tmp')
    parent.mkdir(parents=True, exist_ok=True)
    return tempfile.TemporaryDirectory(prefix='unit-', dir=parent)
