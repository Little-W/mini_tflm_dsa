#!/usr/bin/env python3
"""在独立目录中运行固定的 Python 单元测试集合。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

SUITES = {'capacity': (ROOT/'verif/capacity/unit', 176),
          'performance': (ROOT/'verif/performance/unit', 74)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--suite', required=True, choices=sorted(SUITES))
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    directory, expected = SUITES[args.suite]
    out = resolve_build_directory(args.out)
    if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('输出目录必须为空')
    out.mkdir(parents=True, exist_ok=True)
    suite_sources = set(directory.glob('*.py'))
    tracked = [*suite_sources, Path(__file__).resolve(), ROOT/'veri/sim/build_paths.py']
    if args.suite == 'capacity':
        tracked += [*ROOT.glob('scripts/capacity/**/*.py'), ROOT/'Makefile', ROOT/'veri/sim/Makefile',
                    *ROOT.glob('config/*.mk'), *ROOT.glob('verif/capacity/*.py'),
                    *ROOT.glob('verif/conv/im2col_cache_config/*.py'),
                    *ROOT.glob('veri/python_model/*.py'), ROOT/'veri/python_model/cycle_probe.sv',
                    ROOT/'verif/conv/frontend/tools/diagnostics.py',
                    ROOT/'verif/capacity/reviewed_diagnostics.json']
    else:
        tracked += [*ROOT.glob('verif/performance/support/gemmini_comparison/**/*.py'),
                    *ROOT.glob('verif/performance/support/performance_analysis/*.py'), ROOT/'verif/performance/final/run.py']
    tracked = sorted(set(path.resolve() for path in tracked if path.is_file()))
    hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    command = [sys.executable, '-B', '-m', 'unittest', 'discover', '-s', str(directory), '-p', 'test_*.py', '-v']
    result = subprocess.run(command, cwd=out, env=tool_environment(out), stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    (out/'run.log').write_text(result.stdout)
    matches = re.findall(r'^Ran (\d+) tests? in ', result.stdout, re.MULTILINE)
    skipped = re.search(r'^OK\s*\([^\n]*skipped=(\d+)', result.stdout, re.MULTILINE)
    unchanged = (set(directory.glob('*.py')) == suite_sources and
                 all(path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == hashes[str(path)]
                     for path in tracked))
    count = int(matches[0]) if len(matches) == 1 else None
    report = {'suite': args.suite, 'passed': result.returncode == 0 and count == expected and
              skipped is None and unchanged, 'tests_run': count, 'expected_tests': expected,
              'tests_skipped': int(skipped[1]) if skipped else 0, 'exit_code': result.returncode,
              'inputs_unchanged': unchanged, 'input_sha256': hashes, 'command': command}
    (out/'summary.json').write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps({key: value for key, value in report.items() if key != 'input_sha256'}), flush=True)
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
