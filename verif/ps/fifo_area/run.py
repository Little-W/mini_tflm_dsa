#!/usr/bin/env python3
"""Compare FIFO versions using VCS or Verilator."""
import hashlib
import argparse
import json
from pathlib import Path
import runpy
import subprocess

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
REFERENCE = HERE / 'reference_inputs/vec_s8_to_fifo_full.sv'
if not REFERENCE.is_file():
    REFERENCE = ROOT / 'verif/ps/fifo_area/reference_inputs/vec_s8_to_fifo_full.sv'
REFERENCE_HASH = '317c9ef05e84b6f117c69c6bdd8f13b06ef85a13a8f2339b39c716ea54b74179'
PATHS = runpy.run_path(str(ROOT / 'veri/sim/build_paths.py'))


def run(command, directory, label):
    directory.mkdir(parents=True, exist_ok=True)
    environment = PATHS['tool_environment'](directory)
    result = subprocess.run([str(x) for x in command], cwd=directory, env=environment,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    with (directory / (label + '.log')).open('w') as log:
        log.write('COMMAND: ' + json.dumps([str(x) for x in command]) + '\n')
        log.write(result.stdout.decode(errors='replace'))
    if result.returncode:
        raise RuntimeError(f'{label} failed ({result.returncode}): {directory / (label + ".log")}')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--backend', choices=('vcs', 'verilator'), required=True)
    args = parser.parse_args()
    OUT = args.out.resolve()
    if not OUT.is_relative_to((ROOT / 'build').resolve()) or OUT == (ROOT / 'build').resolve():
        raise RuntimeError('output must be a subdirectory of build')
    if OUT.exists() and any(OUT.iterdir()):
        raise RuntimeError('output directory must be empty: ' + str(OUT))
    OUT.mkdir(parents=True, exist_ok=True)
    data = REFERENCE.read_bytes()
    if hashlib.sha256(data).hexdigest() != REFERENCE_HASH:
        raise RuntimeError('reference source hash differs')
    renamed = data.decode().replace('module vec_s8_to_fifo_full #(',
                                    'module vec_s8_to_fifo_reference #(', 1)
    if renamed == data.decode():
        raise RuntimeError('reference module declaration missing')
    ref = OUT / 'reference.sv'
    ref.write_text(renamed)
    common = sorted((ROOT / 'rtl/common/arithmetic').glob('*.sv'))
    common += [ROOT / 'rtl/common/memory/regfile.v']
    common += sorted((ROOT / 'rtl/npu/writeback/common').glob('*.sv'))
    common += [ROOT / 'rtl/npu/writeback/s8' / name for name in (
        'vec_s8_fifo_group_end.sv', 'vec_s8_fifo_row_match.sv', 'vec_s8_fifo_read_enable.sv')]
    candidate = ROOT / 'rtl/npu/writeback/s8/vec_s8_to_fifo_full.sv'
    sources = common + [ref, candidate]
    source_hashes = {str(x): hashlib.sha256(x.read_bytes()).hexdigest()
                     for x in [*sources, HERE / 'tb_compare.sv', Path(__file__).resolve()]}
    modes = ('four_state', 'synthesis_defines') if args.backend == 'vcs' else ('synthesis_defines',)
    for mode in modes:
        folder = OUT / mode
        if args.backend == 'vcs':
            definitions = ['+define+SYNTHESIS'] if mode == 'synthesis_defines' else []
            run(['vcs', '-full64', '-sverilog', '-timescale=1ns/1ps', '-top', 'tb_compare',
                 *definitions, '-o', folder / 'simv', *sources, HERE / 'tb_compare.sv'], folder, 'compiler_console')
            run(['bash', ROOT / 'veri/sim/run_simv_lxc.sh', folder / 'simv'], folder, 'console')
        else:
            run(['verilator', '--binary', '--timing', '--assert', '-Wno-fatal', '-j', '1',
                 '--timescale-override', '1ns/1ps', '--top-module', 'tb_compare',
                 '--Mdir', folder / 'obj', '-DSYNTHESIS',
                 *sources, HERE / 'tb_compare.sv'], folder, 'compile')
            run([folder / 'obj/Vtb_compare'], folder, 'console')
        text = (folder / 'console.log').read_text()
        if text.count('FIFO_COMPARE_PASS banks=') != 8 or 'ALL_FIFO_COMPARE_PASS' not in text:
            raise RuntimeError('comparison success markers missing: ' + mode)
    if any(hashlib.sha256(Path(path).read_bytes()).hexdigest() != digest
           for path, digest in source_hashes.items()):
        raise RuntimeError('source changed during comparison')
    (OUT / 'inputs.json').write_text(json.dumps(source_hashes, indent=2) + '\n')
    print('FIFO_COMPARE_PASS', args.backend, OUT)


if __name__ == '__main__':
    main()
