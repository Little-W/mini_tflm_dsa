"""Require individually reviewed Verilator diagnostics for each configuration."""
import hashlib
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'verif/conv/frontend/tools'))
from diagnostics import review_profile_warnings

MANIFEST = ROOT / 'verif/capacity/reviewed_diagnostics.json'
TOOL_OVERRIDES = ('VERILATOR_BIN', 'VERILATOR_TEST_FLAGS', 'VERILATOR_ROOT',
                  'VERILATOR_GDB', 'VERILATOR_VALGRIND')


def tool_environment(environment):
    result = dict(environment)
    for name in TOOL_OVERRIDES:
        result.pop(name, None)
    result['VERILATOR_BIN'] = 'verilator_bin'
    return result


def tool_identity(frontend, version):
    frontend = Path(frontend).resolve(strict=True)
    backend = (frontend.parent / 'verilator_bin').resolve(strict=True)
    if not frontend.is_file() or not backend.is_file() or frontend == backend:
        raise ValueError('Verilator frontend or sibling backend is invalid')
    return {'frontend': str(frontend), 'backend': str(backend),
            'frontend_sha256': hashlib.sha256(frontend.read_bytes()).hexdigest(),
            'backend_sha256': hashlib.sha256(backend.read_bytes()).hexdigest(),
            'version': version}


def verify_tool(identity):
    if tool_identity(identity['frontend'], identity['version']) != identity:
        raise ValueError('Verilator frontend or backend changed during execution')


def check(log, command, identity, inputs, top, output_root):
    warnings = [line for line in Path(log).read_text().splitlines() if line.startswith('%Warning')]
    verify_tool(identity)
    scope = {'top': top, 'simulator_kind': 'verilator',
             'simulator_sha256': identity['frontend_sha256'],
             'verilator_backend_sha256': identity['backend_sha256'],
             'simulator_version': identity['version'], 'testbench_sha256': inputs.get(
                 'verif/capacity/cases/capacity' + top + '.sv'),
             'parameters': [str(value).replace(str(output_root), '<OUTPUT>') for value in command[1:]],
             'source_sha256': inputs}
    if warnings:
        profile, reviewed, unexpected = review_profile_warnings(warnings, ROOT, MANIFEST, scope)
        if unexpected:
            raise RuntimeError('Unreviewed Verilator diagnostics: ' + repr(unexpected))
    else:
        profile, reviewed = None, {}
    return {'profile': profile, 'scope': scope, 'warnings': warnings, 'reviewed': reviewed}
