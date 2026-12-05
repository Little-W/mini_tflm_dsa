#!/usr/bin/env python3
"""Run the formal INT16 real-top test with VCS and the vendor BUFGCE model."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.dont_write_bytecode=True
from support import ROOT,HERE,command,digest,hashes,output_directory,record_failures,write_json
from run import module_catalog,observers,check_real_top_records,input_files,with_dependencies

MODEL_ROOT='/home/yusen/opt/Xilinx/Vivado/2024.2/data/verilog/src'
LAUNCHER=ROOT/'veri/sim/run_simv_lxc.sh'
DIAGNOSTIC=re.compile(r'(?i)\b(?:warning|error|fatal)(?:\s*[-:\[]|\b)')


def launcher_command(arguments):
    return [str(LAUNCHER),*[str(value) for value in arguments]]


def reject_diagnostics(log):
    for number,line in enumerate(log.read_text(errors='replace').splitlines()[1:],2):
        if DIAGNOSTIC.search(line):raise ValueError(f'Unreviewed diagnostic in {log}:{number}: {line}')


def launcher_identity():
    dependencies=ROOT/'build/vcs/python_deps'
    return {'vcs':os.environ.get('VCS','vcs'),
            'container':os.environ.get('VCS_LXC_CONTAINER','almalinux8'),
            'user':os.environ.get('VCS_LXC_USER','yusen'),
            'python_deps_present':dependencies.is_dir(),
            'python_deps':hashes(path for path in dependencies.rglob('*') if path.is_file()) if dependencies.is_dir() else {}}


@record_failures('failure.json','summary.json')
def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path);parser.add_argument('--timeout',type=int,default=3600)
    parser.add_argument('--model-root',default=os.environ.get('VCS_UNISIM_ROOT',MODEL_ROOT))
    args=parser.parse_args(argv)
    if args.timeout<1:parser.error('Timeout must be positive')
    vcs=shutil.which(os.environ.get('VCS','vcs'))
    if vcs is None:parser.error('VCS is unavailable')
    with Path(vcs).open('rb') as stream:local_vcs=stream.read(4)==b'\x7fELF'
    if not local_vcs and 'VCS' in os.environ:
        parser.error('Explicit VCS wrappers cannot be verified against the launcher container')
    vcs_command=str(Path(vcs).resolve()) if local_vcs else 'vcs'
    out=output_directory(args.out);(out/'tmp').mkdir(exist_ok=True)
    catalog=module_catalog(ROOT)
    sources=[catalog['npu_axil_top'],catalog['s16_status_capture'],HERE/'s16_real_top_tb.sv',ROOT/'verif/conv/npu/axi_memory.sv']
    sources=observers(with_dependencies(sources,ROOT),ROOT)
    includes=[ROOT/'include',HERE,ROOT/'rtl/npu/ps_compact']
    extra=[Path(__file__),HERE/'run.py',HERE/'support.py',ROOT/'scripts/rtl/source_files.py',
           ROOT/'verif/monitors/support/sources.py',ROOT/'veri/sim/build_paths.py',ROOT/'verif/tflm/model_benchmark/support/operation_status.py',
           LAUNCHER,Path(vcs).resolve()]
    inputs=input_files([*sources,*extra],ROOT,includes)
    before=hashes(inputs);write_json(out/'inputs_before.json',before)
    launcher_before=launcher_identity();write_json(out/'launcher_before.json',launcher_before)
    report={'passed':False,'run_performed':False,'simulator':'VCS','source_root':str(ROOT),
            'clock_model':'UNISIM BUFGCE','model_root':args.model_root,
            'tool_selection':'local ELF' if local_vcs else 'launcher container PATH'}
    try:
        def execute(arguments,name):
            log=out/name
            command(launcher_command(arguments),log,timeout=args.timeout)
            reject_diagnostics(log)
            return log
        version=execute([vcs_command,'-ID'],'version.log')
        model_inputs=[str(Path(args.model_root)/'unisims/BUFGCE.v'),str(Path(args.model_root)/'glbl.v')]
        tool_hash=['/bin/sh','-c','set -eu; v=$(command -v "$1"); shift; v=$(readlink -f "$v"); h=${VCS_HOME:-$(dirname "$(dirname "$v")")}; exec sha256sum "$v" "$h/linux64/bin/vcs1" "$h/linux64/lib/libvirsim.so" "$@"','tool-inputs',vcs_command,*model_inputs]
        execute(tool_hash,'container_inputs_before.log')
        compiler_hash=['/bin/sh','-c','sha256sum "$(command -v gcc)" "$(command -v g++)"']
        execute(compiler_hash,'compiler_inputs_before.log')
        execute(['gcc','--version'],'gcc_version.log')
        execute(['g++','--version'],'gxx_version.log')
        compile_args=[vcs_command,'-full64','-sverilog','-timescale=1ns/1ps',
                      '-top','s16_real_top_tb','-top','glbl','-o',str(out/'simv'),'-Mdir='+str(out/'csrc'),
                      '+define+XILINX_CLK_WIZ_IP','+define+GEMPACT_PS_COMPRESS',
                      '+define+GEMMORA_PS_POOL_BYTES=49152','+define+GEMMORA_PS_FORCE_RAW=1',
                      *['+incdir+'+str(path) for path in includes],*sources,*model_inputs]
        execute(compile_args,'compile.log')
        report['run_performed']=True
        simulation=execute([out/'simv','+NO_RANDOM_WAIT'],'simulation.log')
        check_real_top_records('\n'.join(simulation.read_text().splitlines()[1:]))
        report.update(passed=True,executable_sha256=digest(out/'simv'),version=version.read_text())
    except subprocess.TimeoutExpired:
        report['container_process_status']='unconfirmed_after_timeout'
        raise
    finally:
        original_error=sys.exc_info()[0] is not None
        audit_error=None
        try:
            after=hashes(inputs);write_json(out/'inputs_after.json',after)
            report['inputs_unchanged']=before==after
            launcher_after=launcher_identity();write_json(out/'launcher_after.json',launcher_after)
            report['launcher_unchanged']=launcher_before==launcher_after
            before_log=out/'container_inputs_before.log'
            if before_log.is_file():
                command(launcher_command(tool_hash),out/'container_inputs_after.log',timeout=args.timeout)
                first=before_log.read_text().splitlines()[1:];last=(out/'container_inputs_after.log').read_text().splitlines()[1:]
                report['container_inputs_unchanged']=first==last
            else:report['container_inputs_unchanged']=False
            compiler_before=out/'compiler_inputs_before.log'
            if compiler_before.is_file():
                command(launcher_command(compiler_hash),out/'compiler_inputs_after.log',timeout=args.timeout)
                report['compiler_inputs_unchanged']=compiler_before.read_text().splitlines()[1:]==(out/'compiler_inputs_after.log').read_text().splitlines()[1:]
            else:report['compiler_inputs_unchanged']=False
        except Exception as error:
            audit_error=error
            report['audit_error']=str(error)
            if isinstance(error,subprocess.TimeoutExpired):report['container_process_status']='unconfirmed_after_timeout'
        finally:
            report['passed']=report['passed'] and all(report.get(key,False) for key in
                ('inputs_unchanged','launcher_unchanged','container_inputs_unchanged','compiler_inputs_unchanged'))
            write_json(out/'summary.json',report)
        if audit_error is not None and not original_error:raise audit_error
    if not report['passed']:raise ValueError('Verification did not pass')
    print(out)
    return 0


if __name__=='__main__':raise SystemExit(main())
