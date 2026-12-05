#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check that hardware sources contain no testbench observation circuitry."""
from pathlib import Path
import argparse
import hashlib
import json
import re
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory

CPU_FILES = {'rtl/soc/cpu/picorv32_frontend.sv', 'rtl/soc/cpu/picorv32_npu.v'}
FORBIDDEN_SYNTHESIS_MACROS = {'FORMAL', 'DEBUG', 'DEBUGASM'}
OBSERVATION = re.compile(r'\bassert\b|\$(?:fatal|error|display|write|test\$plusargs|value\$plusargs)\b')


def clean_text(text):
    return re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"',
                  lambda match: '\n' * match.group(0).count('\n'), text, flags=re.S)


def check_synthesis_defines(defines):
    if defines is None:
        return ['Synthesis macro configuration was not supplied; CPU FORMAL/DEBUG safety is unverified']
    if any(not re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*', name) for name in defines):
        return ['Synthesis macro configuration contains invalid names']
    unsafe = sorted(FORBIDDEN_SYNTHESIS_MACROS.intersection(defines))
    if unsafe:
        return ['Synthesis enables CPU verification macros: ' + ', '.join(unsafe)]
    return ['Declared synthesis macros cannot establish the actual synthesis invocation']


def scan_guards(text, relative):
    """Conservatively track nested preprocessor branch requirements."""
    failures = []
    stack = []
    cpu = relative in CPU_FILES
    debug_definitions = set()
    lines = clean_text(text).splitlines()
    for number, line in enumerate(lines, 1):
        directive = re.match(r'^\s*`(ifdef|ifndef|elsif|else|endif)\b\s*(\w*)', line)
        if directive:
            operation, name = directive.groups()
            if operation in ('ifdef', 'ifndef'):
                if not name:
                    failures.append(f'{relative}:{number}: missing conditional macro')
                    continue
                stack.append({'tests': [(name, operation == 'ifdef')], 'else': False})
            elif not stack:
                failures.append(f'{relative}:{number}: unmatched conditional directive')
            elif operation == 'endif':
                stack.pop()
            elif operation == 'else':
                if stack[-1]['else']:
                    failures.append(f'{relative}:{number}: duplicate else')
                stack[-1]['else'] = True
            elif operation == 'elsif':
                if stack[-1]['else'] or not name:
                    failures.append(f'{relative}:{number}: invalid elsif')
                stack[-1]['tests'].append((name, True))
            continue
        requirements = {}
        for branch in stack:
            tests = branch['tests']
            active = [(name, not value) for name, value in tests] if branch['else'] else (
                [(name, not value) for name, value in tests[:-1]] + [tests[-1]])
            for name, value in active:
                requirements.setdefault(name, set()).add(value)
        if any(len(values) > 1 for values in requirements.values()):
            continue
        guarded = lambda name: requirements.get(name) == {True}
        define = re.match(r'^\s*`define\s+(\w+)', line)
        if cpu and define and define[1] == 'debug':
            if (re.fullmatch(r'\s*`define\s+debug\(debug_command\)\s+debug_command\s*', line) and guarded('DEBUG')):
                debug_definitions.add('enabled')
            elif (re.fullmatch(r'\s*`define\s+debug\(debug_command\)\s*', line) and requirements.get('DEBUG') == {False}):
                debug_definitions.add('disabled')
            else:
                failures.append(f'{relative}:{number}: unknown CPU debug macro definition')
            continue
        if not OBSERVATION.search(line):
            continue
        if guarded('NPU_SIM_ASSERT'):
            continue
        if cpu:
            if re.fullmatch(r'\s*`define\s+(?:PICORV32_FRONT_ASSERT\(condition\)\s+assert\(condition\)|assert\(assert_expr\)\s+assert\(assert_expr\))\s*', line) and guarded('FORMAL'):
                continue
            if re.fullmatch(r'\s*`define\s+assert\(assert_expr\)\s+empty_statement\s*', line) and requirements.get('FORMAL') == {False}:
                continue
            if guarded('FORMAL') and re.search(r'\bassert\s*\(', line) and not re.search(r'\$(?:fatal|error|display|write|test\$plusargs|value\$plusargs)\b', line):
                continue
            if (guarded('DEBUG') or guarded('DEBUGASM')) and re.search(r'\$display\s*\(', line) and not re.search(r'\$(?:fatal|error|write|test\$plusargs|value\$plusargs)\b|\bassert\b', line):
                continue
            if relative.endswith('/picorv32_npu.v') and re.match(r'^\s*`debug\(\s*\$display\s*\(', line) and not re.search(r'\$(?:fatal|error|write|test\$plusargs|value\$plusargs)\b|\bassert\b', line):
                if debug_definitions == {'enabled', 'disabled'}:
                    continue
        failures.append(f'{relative}:{number}: simulation assertion requires NPU_SIM_ASSERT')
    if stack:
        failures.append(f'{relative}: unterminated preprocessor condition')
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--synthesis-defines', nargs='*', default=None,
                        help='实际综合调用使用的完整宏名称列表；不提供时无法验证CPU宏')
    parser.add_argument('--source-only', action='store_true', help='只检查源码，不检查综合调用的宏配置')
    args = parser.parse_args()
    if args.out is None:
        parent = resolve_build_directory(ROOT/'build/verification/monitors/rtl_isolation')
        parent.mkdir(parents=True, exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix='run-', dir=parent))
    else:
        out = resolve_build_directory(args.out)
        if out == (ROOT/'build').resolve() or out.exists() and (not out.is_dir() or any(out.iterdir())):
            parser.error('Output directory must be empty and beneath build')
        out.mkdir(parents=True, exist_ok=True)
    if args.source_only and args.synthesis_defines is not None:
        parser.error('--source-only cannot be combined with --synthesis-defines')
    failures = [] if args.source_only else check_synthesis_defines(args.synthesis_defines)
    files = [p for p in (ROOT / 'rtl').rglob('*') if p.suffix in ('.sv', '.v')]
    files += list((ROOT / 'asic/rtl').glob('*.sv'))
    tracked = [*files, Path(__file__).resolve(), ROOT/'veri/sim/build_paths.py']
    before = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    for path in files:
        text = re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"',
                      lambda match: '\n' * match.group(0).count('\n'), path.read_text(), flags=re.S)
        for pattern in (r'\b(?:stat_\w+|(?:conv|vector|ps|win|frame)_stat_\w+)\b',
                        r'\btb_observer\b', r'\b\w*(?:trace_en|util_trace_en)\b'):
            match = re.search(pattern, text)
            if match:
                failures.append(f'{path.relative_to(ROOT)}: {match.group(0)}')
        failures.extend(scan_guards(path.read_text(), str(path.relative_to(ROOT))))
    unchanged = before == {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    if not files:failures.append('No RTL sources were found')
    if not unchanged:failures.append('RTL inputs changed during isolation checks')
    (out/'summary.json').write_text(json.dumps({'passed':not failures, 'files':len(files),
        'failures':failures, 'sources_unchanged':unchanged, 'source_sha256':before,
        'declared_synthesis_defines':args.synthesis_defines,
        'synthesis_macro_status':'not_checked' if args.source_only else 'unverified'}, indent=2)+'\n')
    if failures:
        raise SystemExit('\n'.join(failures))
    print(f'RTL_OBSERVATION_CHECK_PASS files={len(files)}')


if __name__ == '__main__':
    main()
