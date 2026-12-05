#!/usr/bin/env python3
"""Copy hash-checked original cycle-reference sources into a new build directory."""
import argparse
import json
from pathlib import Path
import shutil
import sys
sys.dont_write_bytecode=True
try:
    from . import run_shared as api
except ImportError:
    import run_shared as api


def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root',type=Path,required=True)
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args(argv)
    root=args.source_root.resolve();out=api.resolve_build_directory(args.out)
    protected=[api.ARCHIVE.resolve(),api.HERE.resolve(),root/'rtl',root/'include']
    if root!=api.ROOT:protected.append(root)
    for path in protected:
        if out.is_relative_to(path) or path.is_relative_to(out):raise RuntimeError('输出目录与只读参考或源码重叠')
    golden=json.loads(api.GOLDEN.read_text());sources={}
    for case in golden['cases'].values():
        for relative,expected in case['source_sha256'].items():
            if relative in sources and sources[relative]!=expected:raise RuntimeError('固定参考源码摘要不一致')
            sources[relative]=expected
    original=api.ARCHIVE.relative_to(api.ROOT)
    sources[str(original/'capture_golden.py')]=golden['capture_script_sha256']
    sources[str(original/'run_shared.py')]=golden['runner_sha256']
    for relative,expected in sources.items():
        path=(root/relative).resolve()
        if not path.is_relative_to(root) or api.digest(path)!=expected:raise RuntimeError('原始源码缺失或摘要不符: '+relative)
    out.mkdir(parents=True,exist_ok=False)
    for relative,expected in sources.items():
        target=out/relative;target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copyfile(root/relative,target)
        if api.digest(target)!=expected or api.digest(root/relative)!=expected:raise RuntimeError('归档期间源码发生变化')
    (out/'manifest.json').write_text(json.dumps({'passed':True,'source_root':str(root),'source_sha256':sources},indent=2)+'\n')
    return 0


if __name__=='__main__':raise SystemExit(main())
