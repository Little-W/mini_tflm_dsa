#!/usr/bin/env python3
"""Real soc_axi_ram regression: narrow lanes, queues, errors and full-word throughput."""
import argparse
from contextlib import nullcontext
import hashlib
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT))
sys.dont_write_bytecode = True
from verif.support.rtl_reference import read_rtl_source

sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--first-read-latencies',type=int,nargs='+',default=[1,2,3,8,17])
    parser.add_argument('--baseline-commit', help='Run the unmodified RAM from this commit and retain its expected failure')
    parser.add_argument('--compare-reference', help='Compare each cycle against the production RAM from this Git revision')
    parser.add_argument('--allow-known-multidriven', action='store_true',
                        help='Allow the known Verilator dynamic-function-index warning; retain it in the report')
    parser.add_argument('--rtl-source', type=Path, default=ROOT/'verif/support/models/soc_axi_ram.sv')
    parser.add_argument('--synthesis', action='store_true', help='验证 SYNTHESIS 条件下的 RTL 分支')
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/conv/soc_ram')
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error('--jobs must be positive')
    args.first_read_latencies = list(dict.fromkeys(args.first_read_latencies))
    sim = shutil.which(args.verilator)
    if not sim:
        raise SystemExit('Verilator is required; no model substitutes for this test')
    sim = str(Path(sim).resolve())
    try:
        base = resolve_build_directory(args.out)
    except ValueError as error:
        parser.error(str(error))
    try:
        base.mkdir(parents=True, exist_ok=False)
        results = base
    except FileExistsError:
        if not base.is_dir():
            parser.error(f'Output is not a directory: {base}')
        results = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=base))
    env = tool_environment(results)
    print('OUTPUT_DIRECTORY', results, flush=True)
    report = {'scope': 'SoC AXI memory protocol', 'simulator': subprocess.check_output([sim, '--version'], cwd=results, env=env, text=True).strip(),
              'defines': ['SYNTHESIS=1'] if args.synthesis else [], 'runs': []}
    stem = 'baseline' if args.baseline_commit else 'modified'
    configurations = [(1031, 4)] if args.baseline_commit else [(1031, 4), (1024, 1), (1031, 3)]
    all_pass = True
    with nullcontext(results / 'objects') as temporary:
        temporary.mkdir(parents=True, exist_ok=True)
        source = args.rtl_source.resolve()
        if args.baseline_commit:
            source = temporary / 'soc_axi_ram.sv'
            historical_model = 'verif/support/models/soc_axi_ram.sv'
            exists = subprocess.run(['git', 'cat-file', '-e', f'{args.baseline_commit}:{historical_model}'],
                                    cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if exists.returncode:
                historical_model = 'test/models/soc_axi_ram.sv'
            source.write_bytes(read_rtl_source(f'{args.baseline_commit}:{historical_model}', cwd=ROOT))
            report['baseline_commit'] = args.baseline_commit
        # 每个配置使用独立编译目录，保存运行文件。
        report['source_sha256'] = hashlib.sha256(source.read_bytes()).hexdigest()
        report['source_file'] = str(args.rtl_source.resolve())
        report['testbench_sha256'] = hashlib.sha256((HERE / 'tb_soc_axi_ram_narrow.sv').read_bytes()).hexdigest()
        report['compile_jobs'] = args.jobs
        snapshot = results / 'source'
        snapshot.mkdir(exist_ok=True)
        resolver = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))
        sources = resolver['with_dependencies']([source], ROOT)
        compile_sources = []
        report['source_snapshot_sha256'] = {}
        for dependency in sources:
            relative = dependency.relative_to(ROOT) if dependency.is_relative_to(ROOT) else Path(dependency.name)
            saved = snapshot / relative
            saved.parent.mkdir(parents=True, exist_ok=True)
            saved.write_bytes(dependency.read_bytes())
            compile_sources.append(saved)
            report['source_snapshot_sha256'][str(relative)] = hashlib.sha256(saved.read_bytes()).hexdigest()
        if args.compare_reference:
            reference = read_rtl_source(f'{args.compare_reference}:rtl/soc/soc_axi_ram.sv', cwd=ROOT, text=True)
            original = 'module soc_axi_ram #('
            if reference.count(original) != 1:
                raise RuntimeError('Unable to identify reference RAM module')
            reference_path = snapshot / 'soc_axi_ram_reference.sv'
            reference_path.write_text(reference.replace(original, 'module soc_axi_ram_reference #(', 1))
            compile_sources.append(reference_path)
            report['reference_commit'] = args.compare_reference
            report['reference_sha256'] = hashlib.sha256(reference.encode()).hexdigest()
        for dw, dp, outstanding, latency in [(dw, dp, outstanding, latency) for dw in (32,64) for dp,outstanding in configurations for latency in (args.first_read_latencies if (dp,outstanding)==(1031,4) else [8])]:
            with nullcontext(temporary / f'dw{dw}_dp{dp}_o{outstanding}_l{latency}') as build:
                build.mkdir(parents=True, exist_ok=False)
                log = results / f'{stem}_dw{dw}_dp{dp}_o{outstanding}_l{latency}_build.log'
                command = [sim, '--binary', '--timing', '--assert', '-Wall', '-Wno-fatal',
                           '--top-module', 'tb_soc_axi_ram_narrow', f'-GFIRST_LATENCY={latency}', f'-GDW={dw}', f'-GDP={dp}', f'-GOUTSTANDING={outstanding}',
                           '--Mdir', str(build), '-j', str(args.jobs), *map(str, compile_sources),
                           str(HERE / 'tb_soc_axi_ram_narrow.sv')]
                if args.synthesis:
                    command.append('-DSYNTHESIS=1')
                if args.compare_reference:
                    command.append('-DRAM_COMPARE_REFERENCE=1')
                with log.open('w') as stream:
                    built = subprocess.run(command, cwd=build, env=env, stdout=stream, stderr=subprocess.STDOUT)
                if built.returncode:
                    report['runs'].append({'first_read_latency':latency,'data_bits':dw,'dp': dp, 'outstanding': outstanding, 'status': 'BUILD_FAIL', 'log': log.name})
                    all_pass = False
                    continue
                warnings = [line for line in log.read_text().splitlines() if line.startswith('%Warning')]
                reviewed = {'BLKSEQ', 'PROCASSINIT', 'UNUSEDSIGNAL', 'UNUSEDPARAM', 'SYNCASYNCNET'}
                unexpected = [line for line in warnings
                              if line.split(':', 1)[0].removeprefix('%Warning-') not in reviewed]
                if args.allow_known_multidriven:
                    unexpected = [line for line in unexpected if not (
                        line.startswith('%Warning-MULTIDRIVEN:') and
                        'soc_axi_ram' in line and '.__Vlvbound_' in line)]
                if unexpected:
                    report['runs'].append({'first_read_latency':latency,'data_bits':dw,'dp': dp, 'outstanding': outstanding, 'status': 'LINT_FAIL', 'warnings': unexpected})
                    all_pass = False
                    continue
                for no_random in ([1] if args.baseline_commit else [1, 0]):
                    log = results / f'{stem}_dw{dw}_dp{dp}_o{outstanding}_l{latency}_random{1-no_random}.log'
                    command = [str(build / 'Vtb_soc_axi_ram_narrow'), f'+NO_RANDOM={no_random}']
                    if not no_random:
                        command += ['+RAM_RAND_LAT=1', '+RAM_CMD_MAX_LAT=7', '+RAM_RSP_MAX_LAT=9', '+RAM_W_MAX_LAT=3']
                    with log.open('w') as stream:
                        ran = subprocess.run(command, cwd=build, env=env, stdout=stream, stderr=subprocess.STDOUT, timeout=60)
                    output = log.read_text()
                    passed = ran.returncode == 0 and 'SOC_RAM_NARROW_PASS' in output
                    all_pass &= passed
                    report['runs'].append({'first_read_latency':latency,'data_bits':dw,'dp': dp, 'outstanding': outstanding, 'random': not no_random,
                                           'status': 'PASS' if passed else 'FAIL', 'log': log.name,
                                           'warnings': warnings,
                                           'summary': next((line for line in output.splitlines() if 'SOC_RAM_NARROW_PASS' in line), output[-1000:])})
                    print(f'{stem} DW={dw} latency={latency} DP={dp} outstanding={outstanding} random={1-no_random}: {"PASS" if passed else "FAIL"}', flush=True)
    report['passed'] = all_pass
    (results / f'{stem}_status.json').write_text(json.dumps(report, indent=2))
    return 0 if all_pass else 1


if __name__ == '__main__':
    raise SystemExit(main())
