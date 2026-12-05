#!/usr/bin/env python3
"""Compile and run a small VCS test using the shared launcher."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import tool_environment

LAUNCHER = ROOT / 'veri/sim/run_simv_lxc.sh'
SOURCE = Path(__file__).with_name('tiny_tb.sv').resolve()


def select_compiler(vcs, native, container_vcs):
    if native:
        return vcs
    if not container_vcs:
        raise ValueError('Specify --container-vcs for a VCS wrapper')
    return container_vcs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--container-vcs', help='VCS executable inside the selected container')
    args = parser.parse_args()
    vcs = shutil.which(os.environ.get('VCS', 'vcs'))
    if not vcs:
        raise RuntimeError('VCS executable not found')
    vcs = str(Path(vcs).resolve())
    native = 'ELF' in subprocess.check_output(['file', '-b', vcs], text=True)
    compiler = select_compiler(vcs, native, args.container_vcs)
    if not native:
        container = os.environ.get('VCS_LXC_CONTAINER', 'almalinux8')
        status = subprocess.check_output(['sudo', '-n', 'lxc-info', '-n', container, '-s'], text=True)
        if status.split()[-1:] != ['RUNNING']:
            raise RuntimeError(f'Container {container} is not running')
    out = ROOT / 'build/vcs_compat_real'
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    env['VCS'] = vcs
    binary = out / 'simv'
    compile_command = [str(LAUNCHER), '/bin/bash', '-c', 'exec "$@"', 'vcs-compile',
                       compiler, '-full64', '-sverilog', '-top', 'tiny_tb',
                       '-Mdir=' + str(out / 'csrc'), '-o', str(binary), str(SOURCE)]
    for name, command in [('compile', compile_command),
                          ('run', [str(LAUNCHER), str(binary), '+launcher_check'])]:
        result = subprocess.run(command, cwd=out, env=env, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        (out / f'{name}.log').write_text(result.stdout)
        if result.returncode:
            raise RuntimeError(f'{name} failed with status {result.returncode}; see {out / (name + ".log")}')
        if name == 'run' and 'VCS_LAUNCHER_TEST_PASSED' not in result.stdout:
            raise RuntimeError('Simulation did not report success')
    print(f'VCS test passed; logs: {out}')


if __name__ == '__main__':
    main()
