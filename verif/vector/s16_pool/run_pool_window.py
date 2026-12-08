#!/usr/bin/env python3
"""Run complete INT16 pooling windows against the formal vector engine."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(ROOT / 'verif/vector/s16'), str(ROOT / 'scripts/rtl'), str(ROOT / 'veri/sim')]
from run import module_catalog, observers
from source_files import with_dependencies
from build_paths import tool_environment


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', default='build/verification/s16_pool_window')
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--jobs', type=int, default=1)
    args = parser.parse_args()
    out = (ROOT / args.out).resolve()
    if out == (ROOT / 'build').resolve() or not out.is_relative_to((ROOT / 'build').resolve()):
        parser.error('--out must be strictly inside build/')
    tool = shutil.which(args.verilator)
    if not tool or args.jobs < 1:
        parser.error('Verilator and a positive job count are required')
    out.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix='run-', dir=out))
    env = tool_environment(folder)
    env['CCACHE_DISABLE'] = '1'
    commands = []
    print(f'Output: {folder}', flush=True)

    def execute(cmd, name):
        cmd = list(map(str, cmd)); commands.append(cmd)
        result = subprocess.run(cmd, cwd=folder, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, errors='replace')
        (folder / (name + '.log')).write_text(result.stdout)
        if result.returncode:
            raise RuntimeError(f'{name} exited {result.returncode}; see {folder / (name + ".log")}')
        return result.stdout

    try:
        catalog = module_catalog(ROOT)
        sources = [catalog[x] for x in ('vector_engine', 's16_dw_backend', 's16_spatial_qualification')]
        sources += [ROOT/'verif/vector/s16/engine/vector_engine_dma_top.sv', HERE/'pool_window_stalls.sv',
                    ROOT/'verif/vector/s16/engine/shared_quant_model.sv',
                    ROOT/'verif/reference_inputs/s16_address_prefetch_observer.sv']
        sources = observers(with_dependencies(sources, ROOT), ROOT)
        objects = []
        for i, name in enumerate(('reference.c', 'reference_add.c')):
            obj = folder / f'reference_{i}.o'
            execute(['gcc', '-std=c11', '-O2', '-c', ROOT/'verif/vector/s16/engine'/name, '-o', obj], f'compile_{i}')
            objects.append(obj)
        lib = folder/'libreference.a'
        execute(['ar', 'rcs', lib, *objects], 'archive')
        execute([tool, '--cc', '--exe', HERE/'pool_window_main.cpp', '-LDFLAGS', lib,
                 '-CFLAGS', '-std=c++20 -O0 -DTEST_TILE_SIZE=16 -DTEST_BUS_WIDTH=64',
                 '--build', '-j', args.jobs, '--Mdir', folder/'obj', '--output-split', '10000',
                 '--output-split-cfuncs', '1000', '-O0', '-Wno-fatal', '--assert', '--timescale', '1ns/1ps',
                 '--top-module', 'vector_engine_dma_top', f'-I{ROOT}/include', f'-I{ROOT}/verif/vector/s16',
                 f'-I{ROOT}/rtl/npu/ps_compact', '-DGEMPACT_PS_COMPRESS=1', '-DGEMMORA_PS_POOL_BYTES=49152',
                 '-DGEMMORA_PS_FORCE_RAW=1', '-GTILE=16', '-GPE_COUNT=8', '-GBUS_WIDTH=64',
                 '-GWINDOW_LANES=8', '-GSHARED_STORAGE_ENABLE=1', '-GSHARED_BANK_BYTES=8192',
                 '-GSHARED_BANK_COUNT=7', '-GSHARED_IA_BANKS=1', '-GREGISTER_DMA_BUS_ERROR=1',
                 ROOT/'verif/conv/npu/simulator.vlt', *sources], 'build')
        output = execute([folder/'obj/Vvector_engine_dma_top'], 'run')
        if output.splitlines().count('POOL_WINDOW_PASS cases=6') != 1:
            raise RuntimeError('missing completion record')
        stalls = re.findall(r'^POOL_STALLS ar=(\d+) aw=(\d+) w=(\d+)$', output, re.MULTILINE)
        if len(stalls) != 1 or min(map(int, stalls[0])) == 0:
            raise RuntimeError('missing read-address, write-address, or write-data stalls')
        print(output, end='')
        return 0
    except (OSError, RuntimeError) as exc:
        print(f'FAIL: {exc}', file=sys.stderr)
        return 1
    finally:
        (folder/'commands.json').write_text(json.dumps(commands, indent=2)+'\n')


if __name__ == '__main__':
    sys.exit(main())
