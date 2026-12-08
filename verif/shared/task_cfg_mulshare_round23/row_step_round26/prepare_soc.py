#!/usr/bin/env python3
"""Prepare a SoC synthesis script that replaces only the row-step module."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[4]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('输出目录必须是 build 下的空目录')
    original = ROOT/'rtl/npu/loaders/ia/ia_row_step_register.sv'
    candidate = HERE/'row_step_candidate.sv'
    script = ROOT/'scripts/fpga/vivado_synth_soc.tcl'
    sources_tcl = ROOT/'fpga/vivado/tflm_ai_dsa_soc/scripts/sources.tcl'
    expected = {'reference': 'c05c7c063a88ab941276513af9f6d427cf5990e462099b70a2dc1394a52f0024',
                'candidate': 'cf7e4bee57e5def7a84fd02fe5d6208d8004017da35fab6db5c907b552e1bd7a'}
    if digest(original) != expected['reference'] or digest(candidate) != expected['candidate']:
        raise RuntimeError('参考或候选源码摘要与验证版本不一致')
    out.mkdir(parents=True, exist_ok=True)
    content, count = re.subn(r'\bmodule\s+ia_row_step_register_candidate\b',
                             'module ia_row_step_register', candidate.read_text(), count=1)
    if count != 1: raise RuntimeError('候选模块名未能替换')
    override = out/'ia_row_step_register.sv'
    override.write_text(content)
    tcl = script.read_text()
    head = 'set script_dir [file dirname [file normalize [info script]]]\nset repo_root  [file normalize [file join $script_dir ../..]]'
    if tcl.count(head) != 1: raise RuntimeError('综合脚本路径声明已变化')
    tcl = tcl.replace(head, f'set script_dir [file normalize {{{ROOT}/scripts/fpga}}]\nset repo_root [file normalize {{{ROOT}}}]')
    marker = 'set xdc_file [file join $out_dir soc_top_150mhz.xdc]'
    if tcl.count(marker) != 1: raise RuntimeError('综合脚本替换位置已变化')
    replacement = f'''set override_original [file normalize {{{original}}}]
set override_candidate [file normalize {{{override}}}]
set replaced 0
set adjusted_sources {{}}
foreach source_file $rtl_files {{
    if {{[file normalize $source_file] eq $override_original}} {{
        lappend adjusted_sources $override_candidate
        incr replaced
    }} else {{ lappend adjusted_sources $source_file }}
}}
if {{$replaced != 1}} {{ error "Expected exactly one row-step source, found $replaced" }}
set rtl_files $adjusted_sources

'''
    tcl = tcl.replace(marker, replacement + marker)
    marker = 'foreach source_file [glob -directory [file join $repo_root fpga vivado tflm_ai_dsa_soc scripts] *.tcl] {'
    if tcl.count(marker) != 1: raise RuntimeError('输入摘要扩展位置已变化')
    tcl = tcl.replace(marker, f'lappend measurement_sources $override_original {{{script}}} {{{Path(__file__).resolve()}}} {{{candidate}}}\n' + marker)
    patched = out/'vivado_synth_soc_candidate.tcl'
    patched.write_text(tcl)
    check = out/'check_sources.tcl'
    check.write_text(f'''source {{{sources_tcl}}}
set expected [file normalize {{{original}}}]
set count 0
foreach file $design_sources {{ if {{[file normalize $file] eq $expected}} {{ incr count }} }}
if {{$count != 1}} {{ error "row-step source count: $count" }}
puts "ROW_STEP_SOURCE_COUNT=$count"
''')
    result = subprocess.run(['tclsh', str(check)], cwd=out, capture_output=True, text=True)
    (out/'check_sources.log').write_text(result.stdout+result.stderr)
    if result.returncode or 'ROW_STEP_SOURCE_COUNT=1' not in result.stdout:
        raise RuntimeError('来源列表检查失败，详见 check_sources.log')
    inputs = [original, candidate, override, script, patched, sources_tcl, check,
              Path(__file__).resolve(), HERE/'run_soc.py']
    manifest = {'prepared': True, 'vivado_executed': False,
                'inputs_sha256': {str(path):digest(path) for path in inputs},
                'replacement_count': 1, 'target_module': 'ia_row_step_register',
                'source_list_check': result.stdout.strip(),
                'run_command': ['vivado', '-mode', 'batch', '-source', str(patched), '-tclargs', str(out/'measurement')],
                'environment': {'VIVADO_JOBS': '1'}}
    (out/'preparation.json').write_text(json.dumps(manifest, indent=2)+'\n')
    print(json.dumps({'prepared': True, 'vivado_executed': False, 'output':str(out)}))


if __name__ == '__main__':
    main()
