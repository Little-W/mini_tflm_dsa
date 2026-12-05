#!/usr/bin/env python3
"""Exercise synchronous partial-sum frame replay and circular storage."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'veri/sim'))
sys.path.insert(0, str(ROOT/'scripts/rtl'))
from build_paths import resolve_build_directory, tool_environment
from source_files import input_files, with_dependencies


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rtl', type=Path, default=ROOT/'rtl/npu/buffers/partial_sum/ps_buffer_wide_fifo.sv')
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--out', type=Path)
    args = parser.parse_args()
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator not found: {args.verilator}')
    args.verilator = str(Path(executable).resolve())
    if args.out is None:
        parent = resolve_build_directory(ROOT/'build/verification/ps/buffer_replay')
        parent.mkdir(parents=True, exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix='run-', dir=parent))
    else:
        out = resolve_build_directory(args.out)
        if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
            parser.error('--out must be an empty subdirectory of build')
        out.mkdir(parents=True, exist_ok=True)
    rtl_sources = with_dependencies([args.rtl.resolve(), HERE/'top.sv'], ROOT)
    sources = input_files([*rtl_sources, HERE/'main.cpp', Path(__file__).resolve(),
                           ROOT/'scripts/rtl/source_files.py', ROOT/'veri/sim/build_paths.py'], ROOT)
    hashes = {str(path): digest(path) for path in sources}
    records = []
    for depth, frames, length in [(7, 1, 3), (17, 3, 7), (16, 2, 7)]:
        case_out = out/f'depth{depth}_frames{frames}'
        case_out.mkdir()
        env = tool_environment(case_out)
        generate = [args.verilator, '--cc', '--exe', '--assert', '-Wno-fatal',
                    '--top-module', 'ps_replay_top', '--Mdir', str(case_out/'obj'),
                    f'-GDEPTH={depth}', f'-GFRAME_COUNT={frames}', f'-GMAX_FRAME_LEN={length}',
                    '-CFLAGS', f'-std=c++17 -DTEST_DEPTH={depth} -DTEST_FRAMES={frames} -DTEST_MAX_LEN={length}',
                    *map(str, [path for path in sources if path.suffix in ('.sv', '.v', '.cpp')])]
        compile_command = ['make', '-C', str(case_out/'obj'), '-f', 'Vps_replay_top.mk',
                           '-j', '1', 'OPT_FAST=-O1', 'OPT_SLOW=-O0', 'OPT_GLOBAL=-O1']
        for command, name in [(generate, 'generate.log'), (compile_command, 'compile.log')]:
            with (case_out/name).open('w') as stream:
                result = subprocess.run(command, cwd=case_out, env=env, stdout=stream, stderr=subprocess.STDOUT)
            if result.returncode:
                print((case_out/name).read_text()[-5000:])
                return result.returncode
        binary = case_out/'obj/Vps_replay_top'
        run = subprocess.run([str(binary)], cwd=case_out, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        (case_out/'run.log').write_text(run.stdout)
        print(run.stdout.strip(), flush=True)
        passed = run.returncode == 0 and 'PS_REPLAY_PASS' in run.stdout
        records.append(dict(passed=passed, depth=depth, frames=frames, max_frame_len=length,
                            generate_command=generate, compile_command=compile_command,
                            binary_sha256=digest(binary), returncode=run.returncode,
                            counters={key: int(value) for key, value in re.findall(r'(\w+)=(\d+)', run.stdout)}))
        if not passed:
            break
    unchanged = hashes == {str(path): digest(path) for path in sources}
    passed = unchanged and len(records) == 3 and all(record['passed'] for record in records)
    (out/'summary.json').write_text(json.dumps(dict(passed=passed, source_sha256=hashes,
        sources_unchanged_during_run=unchanged, runs=records), indent=2)+'\n')
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
