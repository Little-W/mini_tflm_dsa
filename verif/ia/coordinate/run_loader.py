#!/usr/bin/env python3
"""检查输入加载器预取、缓存复用及请求取消。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
sys.path.insert(0,str(ROOT/'scripts/rtl'))
from build_paths import resolve_build_directory,tool_environment
from source_files import with_dependencies,input_files


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/ia/loader_coordinate')
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--ordered-job',action='store_true')
    args=parser.parse_args()
    simulator=shutil.which(args.verilator)
    if not simulator: parser.error('Verilator not found')
    simulator=Path(simulator).resolve()
    parent=resolve_build_directory(args.out)
    if parent==(ROOT/'build').resolve(): parser.error('输出不能为build根目录')
    parent.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=parent));env=tool_environment(out)
    rtl=with_dependencies([HERE/'ia_loader_tb.sv',ROOT/'verif/support/models/ia_shared_ram_model.sv',
        ROOT/'rtl/npu/loaders/ia/ia_loader.sv',ROOT/'verif/ia/cases/ia_request_stage/request_observer.sv'],ROOT)
    cpp=ROOT/'verif/conv/cases/frontend_vivado150/ia_test.cpp'
    files=input_files([Path(__file__).resolve(),ROOT/'veri/sim/build_paths.py',
                       ROOT/'scripts/rtl/source_files.py',*rtl,cpp],ROOT)
    hashes={str(path.relative_to(ROOT)):digest(path) for path in files}
    simulator_hash=digest(simulator)
    command=[str(simulator),'--cc','--exe','--build','--assert','-j','1','-Wno-fatal',
             '--top-module','ia_prefetch_tb',f'-GORDERED_JOB={int(args.ordered_job)}',
             '--Mdir',str(out/'obj'),'-CFLAGS','-std=c++17 -O1 -fsanitize=undefined -fno-sanitize-recover=all'+
             (' -DORDERED_JOB_TEST' if args.ordered_job else ''),'-LDFLAGS','-fsanitize=undefined',
             *map(str,rtl),str(cpp)]
    build=subprocess.run(command,cwd=out,env=env,text=True,capture_output=True,timeout=7200)
    log=build.stdout+build.stderr;(out/'compile.log').write_text(log)
    if build.returncode or re.search(r'(?im)^\s*(?:%Warning|Warning(?:-|:)|.*?:\s*warning:)',log):
        raise RuntimeError(f'编译失败或存在未审核诊断：{out / "compile.log"}')
    binary=out/'obj/Via_prefetch_tb';reports=[]
    for sustained in (False,True):
        run_command=[str(binary)]+(['--sustained-grant'] if sustained else [])
        result=subprocess.run(run_command,cwd=out,env=env,text=True,capture_output=True,timeout=600)
        log_path=out/('sustained.log' if sustained else 'blocked.log')
        log_path.write_text(result.stdout+result.stderr)
        rows=[json.loads(line) for line in result.stdout.splitlines() if line.startswith('{')]
        required=('commands','value_checks','demand_dma_requests','prefetch_dma_requests','cache_hits',
                  'cache_hits_during_prefetch','different_k_tail_hits','init_while_prefetch_active',
                  'output_cycles_during_prefetch','padding_value_checks','cancelled_requests')
        if (result.returncode or len(rows)!=1 or rows[0].get('passed') is not True or
            rows[0].get('sustained_grant') is not sustained or
            any(rows[0].get(name,0)<=0 for name in required)):
            raise RuntimeError(f'测试失败或覆盖不完整：{log_path}')
        reports.append(rows[0] | {'log_sha256':digest(log_path),'command':run_command})
    if hashes!={str(path.relative_to(ROOT)):digest(path) for path in files} or digest(simulator)!=simulator_hash:
        raise RuntimeError('测试期间源码或工具发生变化')
    (out/'summary.json').write_text(json.dumps(dict(passed=True,ordered_job=args.ordered_job,
        source_sha256=hashes,simulator_sha256=simulator_hash,binary_sha256=digest(binary),
        compile_command=command,runs=reports),indent=2)+'\n')
    print(f'IA_LOADER_PREFETCH_PASS ordered={int(args.ordered_job)} runs=2 output={out}')


if __name__=='__main__':
    main()
