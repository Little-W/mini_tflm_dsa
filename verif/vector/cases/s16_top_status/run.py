#!/usr/bin/env python3
"""在冻结的真实顶层上验证任务状态和 DMA 错误恢复。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SNAPSHOT = ROOT/'build/verification/s16_top_status/inputs_v6'
FROZEN_MANIFEST = ROOT/'build/verification/s16_top_status/inputs_v6_manifest.json'
sys.dont_write_bytecode = True


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify_snapshot(expected_digest):
    if digest(FROZEN_MANIFEST) != expected_digest:
        raise RuntimeError('冻结清单摘要不一致')
    expected = json.loads(FROZEN_MANIFEST.read_text())
    errors = [name for name, value in expected.items()
              if not (SNAPSHOT/name).is_file() or digest(SNAPSHOT/name) != value]
    if errors:
        raise RuntimeError(f'冻结输入发生变化: {errors[:8]}')
    if digest(Path(__file__)) != expected['test/s16_top_status/run.py']:
        raise RuntimeError('当前测试运行器与冻结运行器不一致')
    return len(expected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--lint-only', action='store_true')
    parser.add_argument('--manifest-sha256', required=True)
    parser.add_argument('--verilator', default=str(ROOT/'perf_lab/performance_environment_20261125/tools/verilator/bin/verilator'))
    args = parser.parse_args()
    build_root = (ROOT/'build').resolve()
    if args.out:
        out = args.out.resolve()
        if not out.is_relative_to(build_root) or out.exists():
            parser.error('--out 必须是 build 下尚不存在的目录')
        out.mkdir(parents=True)
    else:
        parent=build_root/'verification/s16_top_status'
        parent.mkdir(parents=True,exist_ok=True)
        out=Path(tempfile.mkdtemp(prefix='run-',dir=parent)).resolve()
    tmp=out/'tmp';tmp.mkdir()
    env={**os.environ,'TMPDIR':str(tmp),'PYTHONDONTWRITEBYTECODE':'1'}
    try:
        count=verify_snapshot(args.manifest_sha256)
    except (OSError,KeyError,RuntimeError) as exc:
        (out/'preflight_failure.log').write_text(str(exc)+'\n')
        raise
    sys.path.insert(0,str(SNAPSHOT/'scripts/rtl'))
    from source_files import input_files, with_dependencies
    npu=SNAPSHOT/'rtl/npu'
    packages=[npu/'conv/conv_im2col_pkg.sv',npu/'conv/vector_engine_pkg.sv']
    sources=packages+[p for p in sorted(npu.rglob('*.sv')) if p not in packages]+sorted(npu.rglob('*.v'))
    sources += [SNAPSHOT/'rtl/common'/name for name in (
        'memory/regfile.v','logic/onehot_check.sv','compare/add_equal.sv',
        'arithmetic/add3_equal.sv','arithmetic/parallel_prefix_add.sv','memory/pseudo_dual_port_ram.v')]
    sources += [SNAPSHOT/'rtl/axi_top/npu_axil_top.sv',SNAPSHOT/'rtl/axi_top/npu_axil_reg_if.sv',
                SNAPSHOT/'rtl/axi_top/s16_status_capture.sv',SNAPSHOT/'test/conv_npu/axi_memory.sv',
                SNAPSHOT/'test/s16_top_status/s16_top_assertions.sv',SNAPSHOT/'test/s16_top_status/tb.sv',
                SNAPSHOT/'test/monitors/requant_group_buffer_observer.sv']
    sources=with_dependencies(sources,SNAPSHOT)
    config=SNAPSHOT/'test/conv_npu/simulator.vlt'
    inputs=input_files(sources+[config,Path(__file__),SNAPSHOT/'test/s16_csr_tasks.svh',
                       FROZEN_MANIFEST,SNAPSHOT/'scripts/rtl/source_files.py'],SNAPSHOT,[SNAPSHOT/'test'])
    compiler=Path(shutil.which('g++')).resolve()
    verilator=Path(shutil.which(args.verilator) or args.verilator).resolve()
    inputs.extend([compiler,verilator,verilator.parent/'verilator_bin'])
    before={str(path):digest(path) for path in inputs}
    (out/'inputs_before.json').write_text(json.dumps(before,indent=2)+'\n')
    cmd=[args.verilator,'-O0','--lint-only' if args.lint_only else '--binary','--timing','--assert',
         '-sv','--top-module','s16_top_status_tb','-Wno-fatal',f'-I{SNAPSHOT/"include"}',
         f'-I{SNAPSHOT/"test"}',f'-I{npu/"ps_compact"}','-DNPU_S16_EXPERIMENT=1',
         '-DGEMPACT_PS_COMPRESS=1','-DGEMMORA_PS_POOL_BYTES=49152','-DGEMMORA_PS_FORCE_RAW=1']
    if not args.lint_only:
        cmd += ['--output-groups','0','--output-split','10000','--output-split-cfuncs','1000',
                '--Mdir',str(out/'obj'),'-j','1','-CFLAGS','-std=c++20 -O0',
                '-MAKEFLAGS','OPT_FAST=-O0 OPT_SLOW=-O0 OPT_GLOBAL=-O0 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E']
    cmd += [str(config),*[str(p) for p in sources]]
    with (out/'build.log').open('w') as log:
        log.write('COMMAND: '+repr(cmd)+'\n');log.flush()
        rc=subprocess.run(cmd,cwd=out,env=env,stdout=log,stderr=subprocess.STDOUT).returncode
    after={str(path):digest(path) for path in inputs}
    (out/'inputs_after.json').write_text(json.dumps(after,indent=2)+'\n')
    verified=before==after and verify_snapshot(args.manifest_sha256)==count
    (out/'manifest.json').write_text(json.dumps({'compile_exit':rc,'inputs_unchanged':verified,
        'frozen_files':count,'lint_only':args.lint_only},indent=2)+'\n')
    if rc or not verified:
        print(f'S16_TOP_STATUS_BUILD_FAILED exit={rc} unchanged={verified} output={out}')
        return 1
    if args.lint_only:
        print(f'S16_TOP_STATUS_LINT_PASS output={out}')
        return 0
    run=subprocess.run([str(out/'obj/Vs16_top_status_tb'),'+NO_RANDOM_WAIT'],cwd=out,env=env,
                       capture_output=True,text=True,timeout=300)
    (out/'run.log').write_text(run.stdout+run.stderr)
    print(run.stdout+run.stderr,flush=True)
    return 0 if run.returncode==0 and 'S16_TOP_STATUS_PASS' in run.stdout else 1


if __name__=='__main__':
    sys.exit(main())
