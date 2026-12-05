"""Allocate build-only work and temporary directories for cache configuration tests."""
from pathlib import Path
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment


def prepare_output(parser,requested,name):
    if requested is None:
        parent=resolve_build_directory(ROOT/'build/verification/conv/im2col_cache_config'/name)
        parent.mkdir(parents=True,exist_ok=True)
        out=Path(tempfile.mkdtemp(prefix='run-',dir=parent))
    else:
        out=resolve_build_directory(requested)
        if out==(ROOT/'build').resolve() or out.exists() and (not out.is_dir() or any(out.iterdir())):
            parser.error('Output directory must be empty and beneath build')
        out.mkdir(parents=True,exist_ok=True)
    return out
