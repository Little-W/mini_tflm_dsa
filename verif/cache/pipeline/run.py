#!/usr/bin/env python3
"""Verify ordered outstanding requests and synchronous shared-cache responses."""
import argparse
import hashlib
import json
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--verilator', default=shutil.which('verilator') or 'verilator')
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--fpga', action='store_true')
    parser.add_argument('--bus-width', type=int, choices=[32, 64], default=32)
    parser.add_argument('--read-width', type=int, choices=[32, 64, 128], default=32)
    parser.add_argument('--line-bytes', type=int, choices=[16, 32, 64, 128, 256], default=16)
    parser.add_argument('--cache-bytes', type=int,
                        help='Keep total data storage fixed while varying line size and ways')
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--out', type=Path, default=ROOT / 'build/cache_pipeline')
    parser.add_argument('--profiles', nargs='+', default=['4:2', '2:2', '4:1', '1:2'])
    parser.add_argument('--expected-hit-latency',type=int,choices=(1,2),
                        help='指定被测配置的缓存命中延迟')
    args = parser.parse_args()
    if args.read_width//8>args.line_bytes:
        parser.error('Read width must fit within one cache line')
    paths = runpy.run_path(str(ROOT / 'veri/sim/build_paths.py'))
    try:
        base = paths['resolve_build_directory'](args.out)
    except ValueError as error:
        parser.error(str(error))
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator not found: {args.verilator}')
    args.verilator = str(Path(executable).resolve())
    try:
        base.mkdir(parents=True, exist_ok=False)
        args.out = base
    except FileExistsError:
        if not base.is_dir():
            parser.error(f'Output is not a directory: {base}')
        args.out = paths['resolve_build_directory'](tempfile.mkdtemp(prefix='run-', dir=base))
    environment = paths['tool_environment'](args.out)
    print('OUTPUT_DIRECTORY', args.out, flush=True)
    sources = [(ROOT / 'rtl/npu/dma' / name if name.startswith('cache/') else ROOT / 'rtl/npu/conv' / name) for name in
               ['cache/conv_read_cache.sv', 'cache/conv_sdp_ram.sv', 'axi_read/conv_axi_span_reader.sv']]
    sources += [ROOT / 'verif/conv/reuse/axi_counted_memory.sv',
                HERE / 'tb_cache_pipeline.sv']
    sources = runpy.run_path(str(ROOT / "verif/monitors/support/sources.py"))["with_observers"](sources)
    candidate_root = args.source_root.resolve()
    sources = [candidate_root / path.relative_to(ROOT)
               if path.is_relative_to(ROOT) and path.relative_to(ROOT).parts[0] == 'rtl' else path
               for path in sources]
    reviewed_file=HERE/'reviewed_warnings.json'
    exceptions=json.loads(reviewed_file.read_text())
    for item in exceptions:
        path=(candidate_root/item['file']).resolve()
        if not path.is_relative_to(candidate_root) or not path.is_file() or digest(path)!=item['sha256']:
            raise RuntimeError('已审核诊断的源码发生变化: '+item['file'])
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    tracked=resolver['input_files'](sources,candidate_root,include_dirs=[candidate_root/'include'])
    tracked += [Path(__file__),reviewed_file,ROOT/'verif/monitors/support/sources.py',ROOT/'scripts/rtl/source_files.py',ROOT/'veri/sim/build_paths.py']
    hashes = {str(path): digest(path) for path in tracked}
    profiles = []
    for profile in args.profiles:
        depth, ways = map(int, profile.split(':'))
        sets=8 if args.cache_bytes is None else args.cache_bytes//(ways*args.line_bytes)
        if (sets<2 or sets&(sets-1) or
                (args.cache_bytes is not None and sets*ways*args.line_bytes!=args.cache_bytes)):
            parser.error('Cache capacity requires a power-of-two set count >=2')
        out = args.out / f'd{depth}_w{ways}'
        try:
            out.mkdir(parents=True, exist_ok=False)
        except FileExistsError:
            out = paths['resolve_build_directory'](tempfile.mkdtemp(prefix=f'd{depth}_w{ways}-', dir=args.out))
        command = [args.verilator, '--binary', '--timing', '--assert', '-DCONV_ASSERT','-DNPU_SIM_ASSERT',
                   *(['-DXILINX_FPGA=1'] if args.fpga else []),
                   '-Wall', '-Wno-fatal', '--top-module', 'tb_cache_pipeline',
                   f'-GDEMAND_DEPTH={depth}', f'-GCACHE_WAYS={ways}',
                   f'-GCACHE_SETS={sets}', f'-GLINE_BYTES={args.line_bytes}',
                   f'-GBUS_WIDTH={args.bus_width}', f'-GREAD_WIDTH={args.read_width}',
                   *([f'-GHIT_LATENCY={args.expected_hit_latency}'] if args.expected_hit_latency else []),
                   '--Mdir', str(out / 'obj'), '-j', str(args.jobs),
                   '--output-groups', '0', '-CFLAGS', '-std=c++20 -O1',
                   '-MAKEFLAGS', 'OPT_FAST=-O1 OPT_SLOW=-O0 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E',
                   *map(str, sources)]
        with (out / 'build.log').open('w') as log:
            subprocess.run(command, cwd=out, env=environment, stdout=log, stderr=subprocess.STDOUT, check=True)
        warnings = [line for line in (out / 'build.log').read_text().splitlines()
                    if line.startswith('%Warning')]
        reviewed = {'UNUSEDSIGNAL', 'UNUSEDPARAM', 'BLKSEQ', 'PROCASSINIT', 'SYNCASYNCNET'}
        if depth == 1:
            reviewed.add('CMPCONST')
        # 忙状态端口可悬空，RAM 样式字符串按参数宽度补齐。
        allowed_named = (
            r"%Warning-PINCONNECTEMPTY: .*conv_windowed_cache\.sv:.*empty reference: 'busy'$",
            r"%Warning-WIDTHEXPAND: .*regfile\.v:.*VAR 'p_ram_style' expects 128 bits .* generates 40 bits\.$",
        )
        def matches_reviewed(line):
            match=re.match(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)',line)
            if not match:return False
            code,filename,row,column,message=match.groups()
            raw=Path(filename);path=(raw if raw.is_absolute() else out/raw).resolve()
            if not path.is_relative_to(candidate_root) or not path.is_file():return False
            name=str(path.relative_to(candidate_root));sha=digest(path)
            return any(item['file']==name and item['sha256']==sha and item['line']==int(row) and
                       item['column']==int(column) and item['code']==code and item['message']==message and
                       item['reason'] for item in exceptions)
        unexpected = [line for line in warnings
                       if line.split(':', 1)[0].removeprefix('%Warning-') not in reviewed
                       and not any(re.fullmatch(pattern, line) for pattern in allowed_named) and not matches_reviewed(line)]
        if unexpected:
            raise RuntimeError(f'Unreviewed diagnostics: {unexpected}')
        binary = out / 'obj/Vtb_cache_pipeline'
        with (out / 'run.log').open('w') as log:
            subprocess.run([str(binary)], cwd=out, env=environment, stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=120)
        text = (out / 'run.log').read_text()
        cases = []
        result = None
        for line in text.splitlines():
            if line.startswith(('CACHE_PIPELINE_CASE ', 'CACHE_PIPELINE_PASS ')):
                fields = dict(re.findall(r'(\w+)=([^ ]+)', line))
                row = {key: value if key == 'name' else int(value) for key, value in fields.items()}
                if line.startswith('CACHE_PIPELINE_CASE '):
                    cases.append(row)
                else:
                    result = row
                print(line, flush=True)
        names = [case['name'] for case in cases]
        if (result is None or len(cases) != 14 or len(set(names)) != 14 or
                result.get('tests') != 14 or 'window_rank_boundary_backpressure' not in names or
                'window_rank_replacement_boundary' not in names):
            raise RuntimeError('Incomplete RTL scenarios')
        profiles.append({'passed': True, 'depth': depth, 'ways': ways, 'sets': sets,
                         'cache_bytes':sets*ways*args.line_bytes,
                          'binary_sha256': digest(binary),
                          'hit_latency_cycles': args.expected_hit_latency or (2 if depth > 1 else 1),
                         'result': result, 'cases': cases})
    for name, value in hashes.items():
        if digest(Path(name)) != value:
            raise RuntimeError(f'Source changed during verification: {name}')
    result = {'passed': True, 'source_sha256': hashes,
              'xilinx_fpga': args.fpga,
              'bus_width': args.bus_width, 'read_width': args.read_width, 'profiles': profiles,
              'line_bytes':args.line_bytes,
              'hit_counter_definition': 'Cache line resident at external request acceptance',
              'lookup_counter_definition': 'Cache line resident when queued request reaches lookup'}
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / 'summary.json').write_text(json.dumps(result, indent=2) + '\n')
    print(args.out / 'summary.json', flush=True)


if __name__ == '__main__':
    main()
