#!/usr/bin/env python3
"""比较两个卷积通道范围模块，支持独立RTL源码目录。"""
import argparse,hashlib,json,runpy,shutil,subprocess,sys,tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[4];HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True;sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment
REL=Path('rtl/npu/conv/im2col/stream/group_ranges/conv_im2col_group_ranges.sv')


def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--reference-root',type=Path,default=ROOT);p.add_argument('--candidate-root',type=Path,required=True)
    p.add_argument('--verilator',default='verilator');p.add_argument('--out',type=Path,required=True)
    args=p.parse_args();reference=args.reference_root.resolve(strict=True);candidate=args.candidate_root.resolve(strict=True)
    executable=shutil.which(args.verilator)
    if not executable:p.error('Verilator不可用')
    tool=Path(executable).resolve();base=resolve_build_directory(args.out);base.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base));env=tool_environment(out)
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    reference_rtl=resolver['with_dependencies']([reference/REL],reference)
    candidate_rtl=resolver['with_dependencies']([candidate/REL],candidate)
    ref_text=(reference/REL).read_text();old='module conv_im2col_group_ranges #('
    if ref_text.count(old)!=1:raise RuntimeError('参考模块声明发生变化')
    renamed=out/'reference.sv';renamed.write_text(ref_text.replace(old,'module conv_im2col_group_ranges_reference #(',1))
    extra=[]
    for path in reference_rtl:
        if path==reference/REL:continue
        rel=path.relative_to(reference);alternate=candidate/rel
        if not alternate.is_file() or sha(path)!=sha(alternate):raise RuntimeError('参考和候选依赖不同: '+str(rel))
        if alternate not in candidate_rtl:extra.append(alternate)
    tb=HERE/'tb_ranges.sv';sources=[*candidate_rtl,*extra,renamed,tb]
    inputs=resolver['input_files'](sources,candidate)+reference_rtl+[tool,Path(__file__).resolve(),
        ROOT/'scripts/rtl/source_files.py',ROOT/'veri/sim/build_paths.py']
    hashes={str(path.resolve()):sha(path) for path in inputs};results=[]
    for lanes,contiguous in ((lanes,mode) for lanes in (1,2,4,8,16) for mode in (0,1)):
        dest=out/f'lanes{lanes}_contiguous{contiguous}';dest.mkdir();obj=dest/'obj'
        command=[str(tool),'--binary','--timing','--assert','--timescale','1ns/1ps',
          '--top-module','tb_ranges',f'-GLANES={lanes}',f'-GCONTIG={contiguous}','--Mdir',str(obj),'-j','1',*map(str,sources)]
        for n,cmd in enumerate((command,[str(obj/'Vtb_ranges')])):
            run=subprocess.run(cmd,cwd=dest,env=env,capture_output=True,text=True,timeout=1800)
            text=run.stdout+run.stderr;(dest/f'step{n}.log').write_text(text)
            if run.returncode or '%Warning-' in text or '%Error' in text:raise RuntimeError('运行失败或存在警告: '+str(dest/f'step{n}.log'))
        checks=4096*(lanes+1)+100000;marker=f'RANGE_SHARE_COMPARE_PASS checks={checks}'
        if run.stdout.count(marker)!=1:raise RuntimeError('测试结果标记缺失')
        results.append({'lanes':lanes,'contiguous':contiguous,'checks':checks,'command':command})
    if hashes!={name:sha(name) for name in hashes}:raise RuntimeError('验证期间输入发生变化')
    (out/'summary.json').write_text(json.dumps({'passed':True,'inputs':hashes,'results':results},indent=2)+'\n')
    print('RANGE_PARAMETER_COMPARE_PASS output='+str(out))


if __name__=='__main__':main()
