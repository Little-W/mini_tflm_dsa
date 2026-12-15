#!/usr/bin/env python3
"""检查窗口顺序请求级的停顿和替换。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[4]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/capacity'))
from capacity_test_paths import prepare_output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--source-root',type=Path,default=ROOT)
    parser.add_argument('--case', choices=('stage', 'cancel', 'concurrent'), default='stage')
    args = parser.parse_args()
    simulator = shutil.which(args.verilator)
    if not simulator:
        parser.error('Verilator executable not found')
    simulator = Path(simulator).resolve()
    source_root=args.source_root.resolve(strict=True)
    tests=source_root/'verif/conv/frontend/rank_pipeline'
    out, work, env = prepare_output(parser, args.out, 'rank_stage', group='conv')
    if args.case == 'stage':
        top, marker, count = 'tb_rank_stage', 'RANK_STAGE_PASS', 13
        test_file=tests/'tb_rank_stage.sv'
        rtl = [source_root / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_rank_stage.sv', test_file]
    elif args.case == 'cancel':
        top, marker, count = 'tb_rank_cancel', 'RANK_CANCEL_PASS', 10
        sys.path.insert(0, str(ROOT / 'scripts/rtl'))
        from source_files import with_dependencies
        test_file=tests/'tb_rank_cancel.sv'
        rtl = with_dependencies([source_root / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv', test_file], source_root)
    else:
        top, marker, count = 'tb_concurrent_geometry', 'CONCURRENT_GEOMETRY_PASS', 0
        sys.path.insert(0, str(ROOT / 'scripts/rtl'))
        from source_files import with_dependencies
        test_file=tests/'tb_concurrent_geometry.sv'
        rtl = with_dependencies([source_root / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv',
                                 ROOT / 'verif/conv/reuse/axi_counted_memory.sv',
                                 test_file, tests/'rank_trace.sv'], source_root)
    reviews = Path(__file__).with_name('reviewed_diagnostics.json')
    sources = [*rtl, Path(__file__).resolve(), simulator, reviews]
    if args.case == 'concurrent':
        from source_files import input_files
        sources += input_files(rtl, source_root, include_dirs=[source_root / 'include'])
    sources = list(dict.fromkeys(path.resolve() for path in sources))
    hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}
    binary = out / ('obj/V' + top)
    with (out / 'build.log').open('w') as log:
        subprocess.run([str(simulator), '--binary', '--timing', '--assert', '--timescale', '1ns/1ps', '-Wno-fatal',
                        '-DCONV_ASSERT', '-DNPU_SIM_ASSERT',
                        f'-I{source_root / "include"}',
                        '--top-module', top, '--Mdir', str(out / 'obj'), '-j', '1',
                        *map(str, rtl)], cwd=work, env=env, stdout=log,
                       stderr=subprocess.STDOUT, check=True, timeout=7200 if args.case == 'concurrent' else 60)
    build_text = (out / 'build.log').read_text(errors='replace')
    diagnostics = [line for line in build_text.splitlines()
                   if line.lstrip().startswith(('%Warning', '%Error', 'Warning:')) or
                   re.search(r'\bwarning:', line, re.IGNORECASE)]
    allowed = [item for item in json.loads(reviews.read_text()) if item['case'] == args.case]
    matched = []
    for line in diagnostics:
        match = re.fullmatch(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)', line.strip())
        if match:
            code, filename, row, column, message = match.groups()
            path = Path(filename).resolve()
            for item in allowed:
                expected_file = (source_root / item['file']).resolve()
                if (path == expected_file and hashes.get(str(path)) == item['sha256'] and
                        hashlib.sha256(test_file.read_bytes()).hexdigest() == item['test_sha256'] and
                        hashes[str(simulator)] == item['verilator_sha256'] and
                        int(row) == item['line'] and int(column) == item['column'] and
                        code == item['code'] and message == item['message'] and item['reason']):
                    matched.append(line)
                    break
    if len(matched) != len(diagnostics) or len(matched) != len(allowed) or len(set(matched)) != len(matched):
        raise RuntimeError(f'Unreviewed or missing build diagnostics in {out / "build.log"}: {diagnostics}')
    result = subprocess.run([str(binary)], cwd=work, env=env, capture_output=True, text=True, timeout=60)
    (out / 'run.log').write_text(result.stdout + result.stderr)
    if args.case == 'concurrent':
        matches = re.findall(r'^CONCURRENT_GEOMETRY_PASS tiles=4 writes=208 stall_cycles=(\d+) starts_during_stall=(\d+) early_descriptors=(\d+) future_requests=(\d+) lookahead_requests=(\d+)$', result.stdout, re.M)
        passed = (len(matches) == 1 and int(matches[0][0]) > 0 and int(matches[0][2]) > 0 and
                  (int(matches[0][3]) > 0 or int(matches[0][4]) > 0))
    else:
        matches = re.findall(r'^' + marker + r' checks=(\d+)$', result.stdout, re.M)
        passed = matches == [str(count)]
    if result.returncode or not passed:
        raise RuntimeError(f'Incomplete rank stage result: {out / "run.log"}')
    if hashes != {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}:
        raise RuntimeError('Rank stage inputs changed during verification')
    (out / 'summary.json').write_text(json.dumps({'passed': True, 'result': matches[0],
                                                   'build_diagnostics': diagnostics, 'reviewed_diagnostics': allowed,
                                                   'source_root':str(source_root),'source_sha256': hashes}, indent=2) + '\n')
    print('RANK_' + args.case.upper() + '_RESULT PASS', flush=True)


if __name__ == '__main__':
    main()
