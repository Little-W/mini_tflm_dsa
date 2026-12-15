#!/usr/bin/env python3
"""Run actual shared-cache RTL using DW's channel/position/tap descriptor order."""
import argparse,hashlib,json,re,runpy,shutil,subprocess,sys,tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True

def main():
    p=argparse.ArgumentParser();p.add_argument('--cache-sets',type=int,default=128)
    p.add_argument('--no-prefetch',action='store_true')
    p.add_argument('--verilator',default='verilator');p.add_argument('--out',type=Path)
    a=p.parse_args();pf=not a.no_prefetch
    paths=runpy.run_path(str(ROOT/'veri/sim/build_paths.py'))
    try:base=paths['resolve_build_directory'](a.out or ROOT/f'build/windowed_cache/s{a.cache_sets}_pf{int(pf)}')
    except ValueError as error:p.error(str(error))
    executable=shutil.which(a.verilator)
    if not executable:p.error(f'Verilator not found: {a.verilator}')
    try:base.mkdir(parents=True,exist_ok=False);out=base
    except FileExistsError:
        if not base.is_dir():p.error(f'Output is not a directory: {base}')
        out=paths['resolve_build_directory'](tempfile.mkdtemp(prefix='run-',dir=base))
    environment=paths['tool_environment'](out);print('OUTPUT_DIRECTORY',out,flush=True)
    files=[ROOT/'rtl/npu/conv/im2col/conv_im2col_pkg.sv',ROOT/'rtl/npu/conv/im2col/conv_im2col_frontend.sv']
    files += [ROOT/'verif/conv/reuse/axi_counted_memory.sv',HERE/'tb_windowed_cache.sv']
    files = runpy.run_path(str(ROOT / "verif/monitors/support/sources.py"))["with_observers"](files)
    reviewed_file=HERE/'reviewed_warnings.json'
    exceptions=json.loads(reviewed_file.read_text())
    for item in exceptions:
        path=(ROOT/item['file']).resolve()
        if not path.is_relative_to(ROOT) or not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest()!=item['sha256']:
            raise RuntimeError('已审核诊断的源码发生变化: '+item['file'])
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    tracked=resolver['input_files'](files,ROOT,include_dirs=[ROOT/'include'])
    tracked += [Path(__file__).resolve(),reviewed_file,ROOT/'verif/monitors/support/sources.py',ROOT/'scripts/rtl/source_files.py',ROOT/'veri/sim/build_paths.py']
    source_sha={str(path.relative_to(ROOT)):hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    cmd=[str(Path(executable).resolve()),'--binary','--timing','--assert','-DCONV_ASSERT','-DNPU_SIM_ASSERT','-I'+str(ROOT/'include'),'-Wall','-Wno-fatal','--top-module','tb_windowed_cache',f'-GCACHE_SETS={a.cache_sets}',f"-GPREFETCH=1'b{int(pf)}",'--Mdir',str(out/'obj'),'-j','2',
         '--output-groups','0','--output-split','12000','-CFLAGS','-std=c++20 -O1',
         '-MAKEFLAGS','OPT_FAST=-O1 OPT_SLOW=-O0 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E',*map(str,files)]
    with (out/'build.log').open('w') as f:subprocess.run(cmd,cwd=out,env=environment,stdout=f,stderr=subprocess.STDOUT,check=True)
    warnings=[line for line in (out/'build.log').read_text().splitlines() if line.startswith('%Warning')]
    reviewed={'UNUSEDSIGNAL','UNUSEDPARAM','BLKSEQ','PROCASSINIT','SYNCASYNCNET'}
    def matches_reviewed(warning):
        match=re.match(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)',warning)
        if not match:return False
        kind,filename,line,column,message=match.groups()
        raw=Path(filename);path=(raw if raw.is_absolute() else out/raw).resolve()
        if not path.is_relative_to(ROOT) or not path.is_file():return False
        name=str(path.relative_to(ROOT));sha=hashlib.sha256(path.read_bytes()).hexdigest()
        return any(item['file']==name and item['sha256']==sha and item['line']==int(line) and
                   item['column']==int(column) and item['code']==kind and item['message']==message and
                   item['reason'] for item in exceptions)
    bad=[w for w in warnings if w.split(':',1)[0].removeprefix('%Warning-') not in reviewed and not matches_reviewed(w)]
    if bad:raise RuntimeError('lint diagnostics: '+repr(bad))
    with (out/'run.log').open('w') as f:subprocess.run([str(out/'obj/Vtb_windowed_cache')],cwd=out,env=environment,stdout=f,stderr=subprocess.STDOUT,check=True,timeout=180)
    text=(out/'run.log').read_text();assert 'WINDOW_CACHE_PASS' in text
    rows=[]
    for line in text.splitlines():
        if line.startswith('WINDOW_CACHE_CASE '):
            row=dict(re.findall(r'(\w+)=([^ ]+)',line));rows.append({k:(v if k=='name' else float(v) if '.' in v else int(v)) for k,v in row.items()});print(line)
    expected={'dw32_c8_k3_s1','dw16_c16_k3_s1','dw32_c16_k3_s2','dw16_c32_k3_s1',
              'dw8_c64_k3_s1','dw8_c128_k3_s2','dw9x11_c7_k5_d2_s2',
              'pointwise8_c16_k1','pointwise1_c3_k1'}
    if len(rows)!=len(expected) or {row.get('name') for row in rows}!=expected:
        raise RuntimeError('窗口缓存测试数量或名称不完整')
    if any(hashlib.sha256((ROOT/name).read_bytes()).hexdigest()!=digest for name,digest in source_sha.items()):
        raise RuntimeError('Sources changed during verification')
    (out/'results.json').write_text(json.dumps({'status':'PASS','bus_bits':32,'cache_data_bytes':a.cache_sets*32,
        'prefetch':pf,'source_sha256':source_sha,
        'binary_sha256':hashlib.sha256((out/'obj/Vtb_windowed_cache').read_bytes()).hexdigest(),'cases':rows},indent=2)+'\n')
    print('WINDOW_CACHE_PASS '+str(out/'results.json'))
if __name__=='__main__':main()
