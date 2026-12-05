#!/usr/bin/env python3
"""检查32位操作数缓存与64位总线完整响应。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/operand_read')
    parser.add_argument('--verilator',default='verilator')
    args=parser.parse_args()
    executable=shutil.which(args.verilator)
    if not executable: parser.error('Verilator not found')
    executable=Path(executable).resolve()
    try:
        parent=resolve_build_directory(args.out)
        if parent==(ROOT/'build').resolve(): raise ValueError('输出不能为build根目录')
        parent.mkdir(parents=True,exist_ok=True)
        out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=parent))
    except ValueError as error:
        parser.error(str(error))
    env=tool_environment(out)
    compiler=shutil.which(env.get('CXX') or 'g++',path=env.get('PATH'))
    engine_name=env.get('VERILATOR_BIN') or 'verilator_bin'
    engine=executable.parent/engine_name
    if not engine.is_file():
        engine=Path(shutil.which(engine_name,path=env.get('PATH')) or '')
    make=shutil.which('make',path=env.get('PATH'))
    if not compiler or not engine.is_file() or not make:
        parser.error('Verilator backend, make or C++ compiler not found')
    sources=[Path(__file__).resolve(),HERE/'tb_operand_read_cache.sv',
             ROOT/'rtl/npu/dma/operand_read_cache.sv',ROOT/'veri/sim/build_paths.py']
    source_hash={str(path.relative_to(ROOT)):digest(path) for path in sources}
    tools={'verilator':executable,'verilator_bin':engine.resolve(),
           'cxx':Path(compiler).resolve(),'make':Path(make).resolve()}
    for name in ('cc1plus','as','ld'):
        found=subprocess.check_output([compiler,'-print-prog-name='+name],env=env,text=True).strip()
        path=Path(found) if Path(found).is_absolute() else Path(shutil.which(found,path=env.get('PATH')) or '')
        if not path.is_file(): parser.error(f'Compiler tool not found: {name}')
        tools[name]=path.resolve()
    tool_hash={name:digest(path) for name,path in tools.items()}
    cases=[]
    for width in (32,64):
        directory=out/f'w{width}';directory.mkdir()
        command=[str(executable),'--binary','--timing','--assert','-DNPU_SIM_ASSERT',
                 '--top-module','tb_operand_read_cache',f'-GDW={width}',
                 '--Mdir',str(directory/'obj'),'-j','1',str(sources[1]),str(sources[2])]
        built=subprocess.run(command,cwd=directory,env=env,text=True,capture_output=True)
        build_log=built.stdout+built.stderr
        (directory/'build.log').write_text(build_log)
        if built.returncode or re.search(r'(?im)^\s*(?:%Warning|Warning(?:-|:)|.*?:\s*warning:)',build_log):
            raise RuntimeError(f'编译失败或存在未审核诊断：{directory / "build.log"}')
        binary=directory/'obj/Vtb_operand_read_cache'
        runs=[]
        for prefetch in (0,1):
            result=subprocess.run([str(binary),f'+PREFETCH={prefetch}'],cwd=directory,env=env,text=True,capture_output=True,timeout=60)
            log=directory/f'run_prefetch{prefetch}.log'
            log.write_text(result.stdout+result.stderr)
            marker=f'OPERAND_READ_PASS width={width} prefetch={prefetch} commands={3 if width==32 else 7}'
            if result.returncode or result.stdout.count(marker)!=1:
                raise RuntimeError(f'测试失败：{log}')
            runs.append(dict(prefetch=prefetch,log_sha256=digest(log)))
        cases.append(dict(width=width,command=command,binary_sha256=digest(binary),
                          build_sha256=digest(directory/'build.log'),runs=runs))
    if source_hash!={str(path.relative_to(ROOT)):digest(path) for path in sources} or \
       tool_hash!={name:digest(path) for name,path in tools.items()}:
        raise RuntimeError('测试期间源码或工具发生变化')
    summary=dict(passed=True,source_sha256=source_hash,tool_sha256=tool_hash,cases=cases)
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print(f'OPERAND_READ_REGRESSION_PASS output={out} cases={len(cases)}')


if __name__=='__main__':
    main()
