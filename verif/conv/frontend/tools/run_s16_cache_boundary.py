#!/usr/bin/env python3
"""验证 INT16 输入跨缓存字、缓存行及页面边界时的前端输出。"""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--verilator',required=True)
    args=parser.parse_args();out=resolve_build_directory(args.out)
    if out==(ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('输出目录必须为空')
    tool=shutil.which(args.verilator)
    if not tool:parser.error('找不到 Verilator')
    out.mkdir(parents=True,exist_ok=True);env=tool_environment(out);env['CCACHE_DISABLE']='1'
    vectors=out/'vectors.txt'
    generate=[sys.executable,'-B',str(ROOT/'verif/conv/frontend/tests/gen_s16_cache_boundary.py'),'--out',str(vectors)]
    with (out/'vectors.log').open('x') as log:
        generated=subprocess.run(generate,cwd=out,env=env,stdout=log,stderr=subprocess.STDOUT)
    if generated.returncode:return generated.returncode
    frontend=ROOT/'verif/conv/frontend/tools/run_rtl.py'
    sources=[Path(p) for p in runpy.run_path(str(frontend))['FILES']]
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    tracked=resolver['input_files'](sources,ROOT,[ROOT/'include'])
    tracked+= [Path(__file__).resolve(),ROOT/'verif/conv/frontend/tests/gen_s16_cache_boundary.py',
               ROOT/'verif/conv/frontend/model/conv_model.py',vectors,Path(tool).resolve()]
    tracked=list(dict.fromkeys(p.resolve() for p in tracked))
    digest=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
    before={str(p):digest(p) for p in tracked}
    obj=out/'obj';binary=obj/'Vtb_conv_im2col_frontend'
    command=[str(Path(tool).resolve()),'--binary','--timing','--assert','-Wall','-Wno-fatal',
             f'-I{ROOT / "include"}','-DCONV_ASSERT','-DNPU_SIM_ASSERT','--top-module','tb_conv_im2col_frontend',
             '-GSIZE=16','-GCACHE_SETS=16','-GCACHE_WAYS=2','-GLINE_BYTES=128','-GUSE_TILE_PATH=0',
             '-GLANES=8','-GBUS_WIDTH=64','-GNARROW_MODE=0','-GPREFETCH=1','-GWINDOWED=1',
             '--Mdir',str(obj),'-j','1',*map(str,sources)]
    with (out/'build.log').open('x') as log:
        built=subprocess.run(command,cwd=out,env=env,stdout=log,stderr=subprocess.STDOUT)
    executed=None
    if built.returncode==0:
        executed=subprocess.run([str(binary),f'+VECTORS={vectors}'],cwd=out,env=env,capture_output=True,text=True,timeout=180)
        (out/'run.log').write_text(executed.stdout+executed.stderr)
    text=executed.stdout if executed else ''
    unchanged=all(p.is_file() and digest(p)==before[str(p)] for p in tracked)
    passed=(built.returncode==0 and executed is not None and executed.returncode==0 and
            text.count('RTL_FRONTEND_JOB_PASS')==8 and 'RTL_FRONTEND_PASS jobs=8' in text and unchanged)
    warnings=[line for line in (out/'build.log').read_text().splitlines() if line.startswith('%Warning')]
    report={'passed':passed,'build_returncode':built.returncode,'run_returncode':executed.returncode if executed else None,
            'jobs':8,'tiles':16,'inputs_unchanged':unchanged,'input_sha256':before,
            'build_command':command,'diagnostic_review':'not performed','warnings':warnings}
    (out/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({'passed':passed,'jobs':8,'tiles':16,'warnings':len(warnings)}),flush=True)
    return 0 if passed else 1


if __name__=='__main__':raise SystemExit(main())
