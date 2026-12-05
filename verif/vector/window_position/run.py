#!/usr/bin/env python3
"""Run the window-position comparison with Verilator or VCS."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'scripts/rtl'))
sys.path.insert(0, str(ROOT / 'veri/sim'))
from source_files import with_dependencies, input_files
from build_paths import resolve_build_directory, tool_environment


def digest(paths):
    return ''.join(f'{hashlib.sha256(path.read_bytes()).hexdigest()}  {path}\n' for path in paths)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--simulator', choices=('verilator', 'vcs'), required=True)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    try:
        out = resolve_build_directory(args.out)
        if out == (ROOT / 'build').resolve() or out.exists():
            raise ValueError('--out must be a new directory beneath build')
        executable = shutil.which(args.simulator)
        if not executable:
            raise ValueError(f'Cannot find {args.simulator}')
        tool = Path(executable).resolve()
        test = Path(__file__).resolve().with_name('window_position_control_address_tb.sv')
        sources = with_dependencies([ROOT / 'rtl/npu/conv/vector/control/vector_engine_control.sv',
                                     ROOT / 'rtl/npu/conv/vector/address/vector_engine_address.sv', test], ROOT)
        inputs = input_files([*sources, Path(__file__).resolve(), ROOT / 'scripts/rtl/source_files.py',
                              ROOT / 'veri/sim/build_paths.py', ROOT / 'veri/sim/run_simv_lxc.sh'], ROOT)
        out.mkdir(parents=True)
        env = tool_environment(out)
        env['VCS'] = str(tool)
        before, tool_before = digest(inputs), digest([tool])
        (out / 'inputs_before.sha256').write_text(before)
        (out / 'tools_before.sha256').write_text(tool_before)
        binary = out / 'simulation'
        if args.simulator == 'verilator':
            build = [str(tool), '--binary', '--timing', '--timescale-override', '1ns/1ps', '-j', '1', '--top-module',
                     'window_position_control_address_tb', '--Mdir', str(out / 'obj'),
                     '-o', str(binary), *map(str, sources)]
            version = [str(tool), '--version']
        else:
            build = [str(tool), '-full64', '-sverilog', '-timescale=1ns/1ps',
                     '-top', 'window_position_control_address_tb', '-Mdir=' + str(out / 'csrc'),
                     '-o', str(binary), *map(str, sources)]
            version = ['vcs', '-ID']
        container_hash = ['/bin/sh', '-c', 'set -eu; sha256sum "$(command -v vcs)" "$VCS_HOME/linux64/bin/vcs1" '
                          '"$VCS_HOME/linux64/lib/libvirsim.so" "$(command -v gcc)" "$(command -v g++)"']
        library_hash = ['/bin/sh', '-c', 'set -eu; ldd "$1" > runtime-libraries.txt; '
                        'if grep -q "not found" runtime-libraries.txt; then exit 1; fi; '
                        'awk \'/=> \\/|^ *\\// { for (i=1;i<=NF;i++) if ($i ~ /^\\//) print $i }\' '
                        'runtime-libraries.txt | sort -u | xargs -r sha256sum', 'sh', str(binary)]
        if args.simulator == 'vcs':
            commands = [('container_before.log', container_hash), ('version.log', version),
                        ('gcc_version.log', ['gcc', '--version']), ('gxx_version.log', ['g++', '--version']),
                        ('compile.log', build), ('libraries_before.log', library_hash),
                        ('run.log', [str(binary)]), ('libraries_after.log', library_hash),
                        ('container_after.log', container_hash)]
        else:
            commands = [('version.log', version), ('compile.log', build), ('run.log', [str(binary)])]
        try:
            for name, command in commands:
                with (out / name).open('w') as log:
                    actual = ([str(ROOT / 'veri/sim/run_simv_lxc.sh'), *map(str, command)]
                              if args.simulator == 'vcs' and name != 'compile.log' else command)
                    log.write('COMMAND: ' + repr(actual) + '\n')
                    log.flush()
                    result = subprocess.run(actual, cwd=out, env=env, text=True, errors='replace',
                                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                    log.write(result.stdout)
                    log.write(f'EXIT CODE: {result.returncode}\n')
                    if result.returncode:
                        raise subprocess.CalledProcessError(result.returncode, actual)
        finally:
            after, tool_after = digest(inputs), digest([tool])
            (out / 'inputs_after.sha256').write_text(after)
            (out / 'tools_after.sha256').write_text(tool_after)
        if before != after or tool_before != tool_after:
            raise RuntimeError('Sources or simulator changed during the test')
        if args.simulator == 'vcs':
            for name in ('container', 'libraries'):
                first = (out / f'{name}_before.log').read_text().splitlines()[1:]
                last = (out / f'{name}_after.log').read_text().splitlines()[1:]
                if not first or first != last:
                    raise RuntimeError(f'Container {name} changed during the test')
        diagnostic = re.compile(r'^\s*(?:%?(?:Warning|Error|Fatal)(?:-[\w-]+)?\s*:|'
                                r'(?:Warning|Error|Fatal)-\[|Critical Warning\s*:)', re.I)
        for path in sorted(out.rglob('*.log')):
            lines = [line for line in path.read_text(errors='replace').splitlines() if diagnostic.match(line)]
            if lines:
                raise RuntimeError(f'Diagnostics in {path}: {lines!r}')
        markers = [line for line in (out / 'run.log').read_text().splitlines()
                   if 'WINDOW_POSITION_CONTROL_ADDRESS_PASS' in line]
        if markers != ['WINDOW_POSITION_CONTROL_ADDRESS_PASS cycles=400']:
            raise RuntimeError(f'Invalid completion records: {markers!r}')
        print('WINDOW_POSITION_CONTROL_ADDRESS_PASS cycles=400', out)
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f'window position test failed: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
