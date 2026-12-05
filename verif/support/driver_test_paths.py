"""为驱动测试创建独立的构建目录和临时目录。"""
import os
from pathlib import Path
import tempfile


def prepare_output(root, requested, name):
    build = (Path(root).resolve() / 'build').resolve()
    if requested is None:
        parent = build / 'verification/drivers/alias_cleanup/runs'
        parent.mkdir(parents=True, exist_ok=True)
        output = Path(tempfile.mkdtemp(prefix=name + '-', dir=parent)).resolve()
    else:
        output = Path(requested).resolve()
        if not output.is_relative_to(build):
            raise ValueError(f'测试输出目录必须位于 {build} 内: {output}')
        if output.exists() and any(output.iterdir()):
            raise FileExistsError(f'测试输出目录必须为空: {output}')
        output.mkdir(parents=True, exist_ok=True)
    temporary = output / 'tmp'
    temporary.mkdir(exist_ok=True)
    return output, {**os.environ, 'TMPDIR': str(temporary), 'TMP': str(temporary),
                    'TEMP': str(temporary), 'PYTHONDONTWRITEBYTECODE': '1', 'PYTHONOPTIMIZE': '0'}
