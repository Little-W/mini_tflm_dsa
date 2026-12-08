#!/usr/bin/env python3
"""Run the three-divider concurrency test using native Verilator."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
out = root / 'build/verification/s16_pool_concurrent'
out.mkdir(parents=True, exist_ok=True)
run = Path(tempfile.mkdtemp(prefix='run-', dir=out))
tool = shutil.which('verilator')
if not tool:
    raise SystemExit('verilator not found')
env = dict(os.environ, TMPDIR=str(run), CCACHE_DISABLE='1')
rtl = root / 'rtl/npu/conv/vector/s16_pool'
sources = [rtl / name for name in ('s16_avg_pool_divider.sv', 's16_avg_pool_pipelined.sv',
                                    's16_avg_pool_parallel.sv', 's16_pool_shared_finish.sv')]
cmd = [tool, '--binary', '--timing', '-j', '1', '--top-module', 'concurrent_tb',
       '--Mdir', str(run / 'obj'), str(Path(__file__).with_name('concurrent_tb.sv')),
       *map(str, sources)]
print('Output:', run, flush=True)
for name, command in [('version', [tool, '--version']), ('build', cmd),
                      ('test', [str(run / 'obj/Vconcurrent_tb')])]:
    print('Command:', ' '.join(command), flush=True)
    result = subprocess.run(command, cwd=run, env=env, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT)
    (run / (name + '.log')).write_text(result.stdout, encoding='utf-8')
    print(result.stdout, end='', flush=True)
    if result.returncode:
        raise SystemExit(result.returncode)
    if name == 'test' and 'concurrent_tb PASS requests=5' not in result.stdout:
        raise SystemExit('PASS marker missing')
