#!/usr/bin/env python3
"""记录 SIZE16 前端预测和缓存请求，并核对独立数值结果。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[4]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, log, work, env, timeout):
    with log.open('w') as stream:
        stream.write('COMMAND: ' + repr(list(map(str, command))) + '\n')
        stream.flush()
        result = subprocess.run(list(map(str, command)), cwd=work, env=env, stdout=stream,
                                stderr=subprocess.STDOUT, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f'Command failed ({result.returncode}): {log}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--verilator', required=True)
    parser.add_argument('--stall-cycles', type=int, default=0)
    args = parser.parse_args()
    if args.stall_cycles < 0:
        parser.error('--stall-cycles must not be negative')
    out, work, env = prepare_output(parser, args.out, 'rank_trace', group='conv')
    executable = Path(args.verilator).resolve(strict=True)
    frontend = ROOT / 'verif/conv/frontend'
    runner = runpy.run_path(str(frontend/'tools/run_rtl.py'))
    sources = [Path(path) for path in runner['FILES']] + [HERE/'rank_trace.sv']
    if args.stall_cycles:
        sources.append(HERE/'rank_ready_stall.sv')
    resolver = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    inputs = resolver['input_files'](sources, ROOT, include_dirs=[ROOT/'include'])
    inputs += [Path(__file__).resolve(), executable, ROOT/'veri/sim/build_paths.py',
               ROOT/'verif/capacity/capacity_test_paths.py', ROOT/'scripts/rtl/source_files.py',
               ROOT/'verif/monitors/support/sources.py', frontend/'tools/run_rtl.py',
               frontend/'tests/gen_rtl_vectors.py', frontend/'tests/run_model_tests.py',
               frontend/'model/conv_model.py']
    inputs = sorted(set(path.resolve() for path in inputs))
    before = {str(path): sha(path) for path in inputs}
    (out/'inputs.json').write_text(json.dumps(before, indent=2)+'\n')
    version = subprocess.check_output([str(executable), '--version'], cwd=work, env=env, text=True).strip()
    vectors = out/'vectors.txt'
    execute([sys.executable, frontend/'tests/gen_rtl_vectors.py', '--size', '16', '--out', vectors],
            out/'vectors.log', work, env, 120)
    command = [executable, '--binary', '--timing', '--assert', '-Wall', '-Wno-fatal',
               '-DCONV_ASSERT', '-DNPU_SIM_ASSERT', f'-I{ROOT / "include"}',
               '--top-module', 'tb_conv_im2col_frontend', '-GSIZE=16', '-GCACHE_SETS=8',
               '-GCACHE_WAYS=2', '-GLINE_BYTES=16', '-GUSE_TILE_PATH=0', '-GLANES=2',
               '-GBUS_WIDTH=32', '-GNARROW_MODE=0', '-GPREFETCH=1', '-GWINDOWED=0',
               '-GNATIVE_SCHED_R=1', '-GNATIVE_SCHED_GROUPS=1', '--Mdir', out/'obj', '-j', '1',
               *sources]
    execute(command, out/'build.log', work, env, 7200)
    binary = out/'obj/Vtb_conv_im2col_frontend'
    sim_command = [binary, f'+VECTORS={vectors}']
    if args.stall_cycles:
        sim_command.append(f'+RANK_STALL={args.stall_cycles}')
    execute(sim_command, out/'run.log', work, env, 1800)
    text = (out/'run.log').read_text(errors='replace')
    passes = re.findall(r'^RTL_FRONTEND_PASS jobs=(\d+)\b.*$', text, re.M)
    rows = re.findall(r'^RTL_FRONTEND_JOB_PASS job=(\d+)\b.*$', text, re.M)
    summaries = re.findall(r'^RANK_TRACE_SUMMARY (.+)$', text, re.M)
    if passes != ['42'] or len(rows)!=42 or set(map(int,rows))!=set(range(42)) or len(summaries)!=1:
        raise RuntimeError('Frontend numerical results or trace summary are incomplete')
    counters = {name:int(value) for name,value in re.findall(r'(\w+)=(\d+)', summaries[0])}
    if args.stall_cycles and (text.count('RANK_READY_STALL_BEGIN') != 1 or
                              text.count('RANK_READY_STALL_END') != 1 or
                              counters.get('stage_stall_cycles',0) == 0):
        raise RuntimeError('The requested ready stall did not reach the rank stage')
    after = {str(path):sha(path) for path in inputs}
    if before != after:
        raise RuntimeError('Inputs changed during the trace')
    result = {'numerical_passed': True, 'diagnostics_reviewed': False, 'simulator': str(executable),
              'simulator_version': version, 'input_sha256': before, 'vector_sha256': sha(vectors),
              'binary_sha256': sha(binary), 'run_log_sha256': sha(out/'run.log'),
              'trace_counts': counters, 'injected_ready_stall_cycles': args.stall_cycles,
              'trace_scope': 'sequential frontend vectors, registered descriptor disabled'}
    (out/'summary.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(result,indent=2),flush=True)


if __name__=='__main__':
    main()
