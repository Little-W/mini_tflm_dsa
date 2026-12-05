"""Run Verilator with exact, source-specific diagnostic review."""
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
from verif.conv.frontend.tools.diagnostics import review_profile_warnings, scope_sha256
from veri.sim.build_paths import resolve_build_directory, tool_environment

MANIFEST = HERE / 'reviewed_diagnostics.json'
OVERRIDES = ('VERILATOR_BIN', 'VERILATOR_ROOT', 'VERILATOR_TEST_FLAGS', 'VERILATOR_GDB', 'VERILATOR_VALGRIND')
WARNING = re.compile(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)')


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def clean_environment(environment):
    result = dict(environment)
    for name in OVERRIDES:
        result.pop(name, None)
    return result


def validate_command(command):
    for value in map(str, command[1:]):
        if re.match(r'^--?Wno-', value) and value != '-Wno-fatal':
            raise ValueError('Category-wide diagnostic suppression is prohibited: ' + value)
        if value in ('--waiver-output', '--waiver-multiline'):
            raise ValueError('Uncontrolled diagnostic waiver output is prohibited')


def tool_identity(frontend, version):
    if not isinstance(version, str) or not version.strip():
        raise ValueError('Verilator version must be recorded')
    frontend = Path(frontend).resolve(strict=True)
    backend = (frontend.parent / 'verilator_bin').resolve(strict=True)
    if not frontend.is_file() or not backend.is_file() or frontend == backend:
        raise ValueError('Verilator frontend and sibling backend must be distinct files')
    return dict(frontend=str(frontend), backend=str(backend), version=version,
                frontend_sha256=digest(frontend), backend_sha256=digest(backend))


def warning_key(line):
    match = WARNING.fullmatch(line)
    if match is None:
        raise ValueError('Unsupported diagnostic format: ' + line)
    code, filename, row, column, message = match.groups()
    path = Path(filename).resolve()
    if not path.is_relative_to(ROOT) or not path.is_file():
        raise ValueError('Diagnostic source is outside the reviewed repository: ' + filename)
    return code, str(path.relative_to(ROOT)), int(row), int(column), message


def review(warnings, manifest, scope):
    name, accepted, unexpected = review_profile_warnings(warnings, ROOT, manifest, scope)
    if unexpected:
        raise ValueError('Unreviewed Verilator diagnostics: ' + repr(unexpected))
    if name is None:
        return dict(profile=None, reviewed={}, occurrences=[])
    profile = next(item for item in json.loads(Path(manifest).read_text())['profiles'] if item['name'] == name)
    expected = Counter()
    entries = list(profile['warnings'])
    for group in profile.get('groups', []):
        entries += [dict(group, line=row, column=column) for row, column in group['locations']]
    for item in entries:
        count = item.get('occurrences', 1)
        if type(count) is not int or count < 1:
            raise ValueError('Diagnostic occurrence count must be a positive integer')
        key = (item['code'], item['file'], item['line'], item['column'], item['message'])
        expected[key] += count
    actual = Counter(warning_key(line) for line in warnings)
    if actual != expected:
        raise ValueError('Diagnostic occurrence counts differ from the reviewed profile')
    return dict(profile=name, reviewed=accepted,
                occurrences=[dict(code=key[0], file=key[1], line=key[2], column=key[3],
                                  message=key[4], count=count) for key, count in sorted(actual.items())])


def pending_profile(warnings, scope):
    counts = Counter(warning_key(line) for line in warnings)
    entries = []
    for key, count in sorted(counts.items()):
        if key[1] not in scope['source_sha256']:
            raise ValueError('Diagnostic source is not included in input hashes: ' + key[1])
        entries.append(dict(code=key[0], file=key[1], line=key[2], column=key[3], message=key[4],
                            source_sha256=scope['source_sha256'][key[1]], reason='', occurrences=count))
    return dict(name=scope['stage']+'-'+scope_sha256(scope)[:12], scope_sha256=scope_sha256(scope),
                scope_summary={key: scope[key] for key in ('top', 'simulator_kind', 'simulator_sha256',
                                                         'testbench_sha256', 'parameters')}, warnings=entries)


def run_verilator(command, *, cwd, env, inputs, top, testbench, output_root, stage,
                  review_manifest=MANIFEST, log=None):
    """Save diagnostics and stop before downstream build stages on any review failure."""
    command = list(map(str, command))
    validate_command(command)
    cwd = resolve_build_directory(cwd)
    output_root = resolve_build_directory(output_root)
    output_root.mkdir(parents=True, exist_ok=True)
    log = resolve_build_directory(log or output_root / (stage + '.log'))
    if not log.is_relative_to(output_root):
        raise ValueError('Diagnostic log must belong to its output directory')
    report_path = output_root / (stage + '_diagnostics.json')
    version_log = output_root / (stage + '_version.log')
    report = dict(passed=False, stage=stage, command=command, returncode=None)
    try:
        executable = shutil.which(command[0])
        if executable is None:
            raise ValueError('Verilator executable not found: ' + command[0])
        frontend = Path(executable).resolve(strict=True)
        backend = (frontend.parent / 'verilator_bin').resolve(strict=True)
        environment = tool_environment(cwd, clean_environment(env))
        environment['VERILATOR_BIN'] = str(backend)
        version = subprocess.run([str(frontend), '--version'], cwd=cwd, env=environment,
                                 text=True, capture_output=True, timeout=30, check=True)
        version_log.write_text(version.stdout + version.stderr)
        identity = tool_identity(frontend, version.stdout.strip())
        command[0] = identity['frontend']
        normalized = {}
        for filename, checksum in inputs.items():
            path = Path(filename)
            path = path.resolve() if path.is_absolute() else (ROOT / path).resolve()
            if digest(path) != checksum:
                raise ValueError('Diagnostic input source changed: ' + str(path))
            key = str(path.relative_to(ROOT)) if path.is_relative_to(ROOT) else str(path)
            normalized[key] = checksum
        testbench = Path(testbench).resolve()
        testbench_key = str(testbench.relative_to(ROOT))
        if testbench_key not in normalized:
            raise ValueError('Actual testbench must be included in diagnostic inputs')
        scope = dict(top=top, simulator_kind='verilator', simulator_sha256=identity['frontend_sha256'],
                     verilator_backend_sha256=identity['backend_sha256'], simulator_version=identity['version'],
                     testbench_sha256=normalized[testbench_key], source_sha256=normalized, stage=stage,
                     parameters=[value.replace(str(output_root), '<OUTPUT>') for value in command[1:]])
        report.update(command=command, tool=identity, scope=scope, scope_sha256=scope_sha256(scope))
        manifest_hash = digest(review_manifest)
        report['review_manifest_sha256'] = manifest_hash
        with log.open('w') as stream:
            stream.write('COMMAND: ' + repr(command) + '\n'); stream.flush()
            process = subprocess.run(command, cwd=cwd, env=environment, stdout=stream,
                                     stderr=subprocess.STDOUT, timeout=1800)
        report['returncode'] = process.returncode
        warnings = [line for line in log.read_text().splitlines() if line.startswith('%Warning')]
        report['warnings'] = warnings
        if process.returncode or any(line.startswith('%Error') for line in log.read_text().splitlines()):
            raise ValueError('Verilator failed; see ' + str(log))
        if tool_identity(identity['frontend'], identity['version']) != identity:
            raise ValueError('Verilator frontend or backend changed during execution')
        for filename, checksum in normalized.items():
            path = Path(filename) if Path(filename).is_absolute() else ROOT / filename
            if digest(path) != checksum:
                raise ValueError('Input source changed during diagnostic collection: ' + filename)
        if digest(review_manifest) != manifest_hash:
            raise ValueError('Diagnostic review manifest changed during execution')
        candidate = pending_profile(warnings, scope)
        try:
            report['review'] = review(warnings, review_manifest, scope)
        except ValueError:
            report['unreviewed_profile'] = candidate
            raise
        report['passed'] = True
    except Exception as error:
        report['error'] = str(error)
        raise
    finally:
        report_path.write_text(json.dumps(report, indent=2) + '\n')
    return report
