"""为容量检查创建独立的构建目录和临时文件环境。"""
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def prepare_output(parser, requested, name, group='capacity'):
    try:
        if requested is None:
            parent = resolve_build_directory(ROOT / 'build/verification' / group / name)
            parent.mkdir(parents=True, exist_ok=True)
            out = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=parent))
        else:
            out = resolve_build_directory(requested)
            if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
                parser.error('--out must be an empty subdirectory of build')
            out.mkdir(parents=True, exist_ok=True)
        work = out / 'work'
        work.mkdir()
        env = tool_environment(out)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print('OUTPUT_DIRECTORY', out, flush=True)
    return out, work, env
