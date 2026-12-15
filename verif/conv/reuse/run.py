#!/usr/bin/env python3
"""Count actual external AXI handshakes and byte addresses to verify reuse."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import argparse
import sys
import tempfile
import hashlib

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[2]
RTL=ROOT/'rtl/npu/conv'
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out',type=Path,default=ROOT/'build/verification/conv/reuse')
parser.add_argument('--verilator',default=os.environ.get('VERILATOR', 'verilator'))
args=parser.parse_args()
try: base=resolve_build_directory(args.out)
except ValueError as error: parser.error(str(error))
try:
    base.mkdir(parents=True,exist_ok=False)
    RESULTS=base
except FileExistsError:
    if not base.is_dir(): parser.error(f'Output is not a directory: {base}')
    RESULTS=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base))
print('OUTPUT_DIRECTORY',RESULTS,flush=True)
env=tool_environment(RESULTS)
for key in ('VERILATOR_BIN','VERILATOR_TEST_FLAGS','VERILATOR_ROOT','VERILATOR_GDB','VERILATOR_VALGRIND'):
    env.pop(key,None)
env['VERILATOR_BIN']='verilator_bin'
sim=shutil.which(args.verilator)
if not sim:
    report={'scope':'cache/frontend reuse measured on actual external AXI reads','status':'FAIL',
            'passed':False,'output_directory':str(RESULTS),'reason':'Verilator is required','runs':[]}
    (RESULTS/'status.json').write_text(json.dumps(report,indent=2))
    (RESULTS/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
    raise SystemExit('Verilator is required')
sim=str(Path(sim).resolve())
backend=Path(sim).parent/'verilator_bin'
report={'scope':'cache/frontend reuse measured on actual external AXI reads',
        'output_directory':str(RESULTS),'runs':[]}
sys.path.insert(0,str(ROOT/'verif/conv/frontend/tools'))
from diagnostics import review_warnings
manifests=[ROOT/'verif/conv/frontend/tests/reviewed_diagnostics.json', HERE/'reviewed_diagnostics.json']
fingerprint=HERE/'reviewed_configuration.json'
sources=[RTL/'conv_im2col_pkg.sv', RTL/'im2col/conv_im2col_frontend.sv']
import runpy
sources = runpy.run_path(str(ROOT / "verif/monitors/support/sources.py"))["with_observers"](sources)
objects=RESULTS/'objects'
objects.mkdir(parents=True,exist_ok=True)
for kind in ['frontend']:
    top=f'tb_conv_{kind}_reuse';build=objects/kind;build.mkdir(exist_ok=True)
    log=RESULTS/f'{kind}.log'
    semantic_options=['--timing','--assert','-DCONV_ASSERT','-DNPU_SIM_ASSERT','-Wall','-Wno-fatal']
    command=[sim,'--binary',*semantic_options,'-I'+str(ROOT/'include'),
             '--top-module',top,'--Mdir',str(build),'-j','1']
    command+=list(map(str,sources))+[str(HERE/'axi_counted_memory.sv'),str(HERE/f'{top}.sv')]
    status={'kind':kind,'status':'FAIL','command':command,'log':log.name}
    before=None
    try:
        review_config=json.loads(manifests[1].read_text())
        if (review_config.get('testbench_sha256') != hashlib.sha256((HERE/f'{top}.sv').read_bytes()).hexdigest()
                or review_config.get('verilator_options') != semantic_options):
            raise RuntimeError('测试台或仿真配置与已审核诊断不一致')
        config_hashes=review_config.get('configuration_sha256',{})
        required_config={'rtl/npu/conv/im2col/conv_im2col_frontend.sv',
                         'rtl/npu/conv/im2col/conv_im2col_pkg.sv','rtl/npu/conv/im2col/conv_im2col_frontend_pkg.sv'}
        if set(config_hashes)!=required_config or any(
                hashlib.sha256((ROOT/path).read_bytes()).hexdigest()!=value for path,value in config_hashes.items()):
            raise RuntimeError('设计配置与已审核诊断不一致')
        input_api=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
        rtl_inputs=[*sources, HERE/'axi_counted_memory.sv', HERE/f'{top}.sv']
        include_dirs=sorted({ROOT/'include',*(path.parent for path in rtl_inputs)})
        rtl_files=input_api['input_files'](rtl_inputs,ROOT,include_dirs)
        source_hashes={str(path.relative_to(ROOT)):hashlib.sha256(path.read_bytes()).hexdigest() for path in rtl_files}
        source_digest=hashlib.sha256(json.dumps(source_hashes,sort_keys=True,separators=(',',':')).encode()).hexdigest()
        source_order=hashlib.sha256(json.dumps([str(path.relative_to(ROOT)) for path in rtl_files],separators=(',',':')).encode()).hexdigest()
        actual={'top':top,'frontend_parameters':{'SIZE':4,'SLOT_W':2,'CACHE_SETS':2},
                'options':semantic_options,'binary_options':['--binary','-j','1'],
                'lint_options':['--lint-only','-j','1'],'include_dirs':['include'],
                'source_count':len(rtl_files),'source_set_sha256':source_digest,
                'source_order_sha256':source_order,
                'verilator_frontend_sha256':hashlib.sha256(Path(sim).read_bytes()).hexdigest(),
                'verilator_backend_sha256':hashlib.sha256(backend.read_bytes()).hexdigest()}
        if json.loads(fingerprint.read_text()) != actual:
            raise RuntimeError('诊断审核配置、源码或Verilator摘要不一致')
        tracked=[*rtl_files,Path(__file__).resolve(),*manifests,fingerprint,
                 ROOT/'verif/conv/frontend/tools/diagnostics.py',ROOT/'verif/monitors/support/sources.py',
                 ROOT/'scripts/rtl/source_files.py',ROOT/'veri/sim/build_paths.py',Path(sim),backend]
        before={str(path):hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
        report['simulator']=subprocess.check_output([sim,'--version'],cwd=RESULTS,env=env,text=True).strip()
        with log.open('w') as stream:
            lint=[*command];lint[1]='--lint-only'
            subprocess.run(lint,cwd=build,env=env,stdout=stream,stderr=subprocess.STDOUT,check=True)
        warnings=[line for line in log.read_text().splitlines() if line.startswith('%Warning')]
        pending=warnings
        for manifest in manifests:
            _,pending=review_warnings(pending,ROOT,manifest)
        if pending: raise RuntimeError(f'unreviewed lint diagnostics: {len(pending)}; see {log}')
        build_log=RESULTS/f'{kind}_build.log'
        with build_log.open('w') as stream:
            subprocess.run(command,cwd=build,env=env,stdout=stream,stderr=subprocess.STDOUT,check=True)
        build_warnings=[line for line in build_log.read_text().splitlines() if line.startswith('%Warning')]
        pending=build_warnings
        for manifest in manifests:
            _,pending=review_warnings(pending,ROOT,manifest)
        if pending: raise RuntimeError(f'unreviewed build diagnostics: {len(pending)}; see {build_log}')
        with log.open('a') as stream:
            subprocess.run([str(build/f'V{top}')],cwd=build,env=env,stdout=stream,stderr=subprocess.STDOUT,check=True,timeout=60)
        output=log.read_text()
        status.update(status='PASS',warnings=warnings,build_warnings=build_warnings,
                      summary=next(line for line in output.splitlines() if f'{kind.upper()}_REUSE_PASS' in line),
                      external_byte_counts=[line for line in output.splitlines() if '_EXTERNAL_BYTE ' in line],
                      cases=[line for line in output.splitlines() if '_REUSE_CASE ' in line])
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError,StopIteration) as exc:status['reason']=str(exc)
    finally:
        if before is not None:
            try:
                after={str(path):hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
                if before != after:
                    status.update(status='FAIL',reason='测试期间源码、审核清单或仿真工具发生变化')
            except OSError as exc:
                status.update(status='FAIL',reason='无法重新读取测试输入：'+str(exc))
    report['runs'].append(status)
report['status']='PASS' if all(run['status']=='PASS' for run in report['runs']) else 'FAIL'
report['passed']=report['status']=='PASS'
(RESULTS/'status.json').write_text(json.dumps(report,indent=2))
(RESULTS/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report,indent=2))
raise SystemExit(0 if report['status']=='PASS' else 1)
