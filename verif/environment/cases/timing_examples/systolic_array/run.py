#!/usr/bin/env python3
"""Verify the diagram's four-row connections and simultaneous weight prefetch."""
from pathlib import Path
import csv
import os
import subprocess

ROOT = Path(__file__).resolve().parents[3]
OUT = ROOT / 'build/systolic_diagram_review'
PACKAGE = ROOT / 'perf_lab/performance_environment_20261125/tools/verilator'
OUT.mkdir(parents=True, exist_ok=True)
environment = dict(os.environ, VERILATOR_ROOT=str(PACKAGE))
command = [str(PACKAGE / 'bin/verilator'), '--binary', '--timing', '--assert',
           '--timescale', '1ns/1ps', '--top-module', 'tb_diagram',
           '--Mdir', str(OUT / 'obj'), str(Path(__file__).with_name('tb_diagram.sv')),
           str(ROOT / 'rtl/npu/compute/ws_systolic_array.sv'),
           str(ROOT / 'rtl/npu/compute/ws_systolic_cell.sv')]
with (OUT / 'compile.log').open('w') as log:
    subprocess.run(command, env=environment, stdout=log, stderr=subprocess.STDOUT, check=True)
result = subprocess.run([str(OUT / 'obj/Vtb_diagram')], env=environment,
                        capture_output=True, text=True, check=True)
(OUT / 'simulation.log').write_text(result.stdout + result.stderr)
assert 'DIAGRAM_RTL_PASS' in result.stdout
lines = [line for line in result.stdout.splitlines() if line.startswith(('edge,', 'E'))]
assert len(list(csv.DictReader(lines))) == 4
(OUT / 'control.csv').write_text('\n'.join(lines) + '\n')
print('\n'.join(lines))
print('DIAGRAM_RTL_PASS')
