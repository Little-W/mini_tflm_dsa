"""Record reserved build attempts and bound child-process execution."""
from contextvars import ContextVar
from functools import wraps
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile

_attempt = ContextVar('model_benchmark_attempt', default=None)


def reserve_attempt(out, marker):
    with (out / marker).open('x'):
        pass
    state = _attempt.get()
    if state is not None:
        state['out'] = out


def _write_status(path, status):
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent,
                                     prefix=path.name + '.', suffix='.tmp', delete=False) as stream:
        json.dump(status, stream, indent=2)
        stream.write('\n')
        temporary = Path(stream.name)
    temporary.replace(path)


def record_failures(failure_name, status_name):
    def decorate(function):
        @wraps(function)
        def wrapped(*args, **kwargs):
            state = {}
            token = _attempt.set(state)
            try:
                return function(*args, **kwargs)
            except Exception as error:
                if 'out' in state:
                    timed_out = isinstance(error, (subprocess.TimeoutExpired, TimeoutError))
                    code = 124 if timed_out else getattr(error, 'returncode', 1)
                    for name in (status_name, failure_name):
                        path = state['out'] / name
                        try:
                            previous = json.loads(path.read_text()) if path.is_file() else {}
                        except (OSError, ValueError):
                            previous = {}
                        if not isinstance(previous, dict):
                            previous = {}
                        prior_code = previous.get('returncode')
                        if isinstance(prior_code, int) and prior_code:
                            code = prior_code
                        timed_out = timed_out or code == 124
                        previous.update(passed=False, complete=False, status='failed',
                                        returncode=code, timed_out=timed_out,
                                        error=str(error), error_type=type(error).__name__)
                        _write_status(path, previous)
                raise
            finally:
                _attempt.reset(token)
        return wrapped
    return decorate


def run_process(args, *, timeout, **kwargs):
    with subprocess.Popen(args, start_new_session=True, **kwargs) as process:
        try:
            stdout, stderr = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired as error:
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                process.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                pass
            finally:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            stdout, stderr = process.communicate()
            error.output, error.stderr = stdout, stderr
            raise
    return subprocess.CompletedProcess(args, process.returncode, stdout, stderr)


def check_output(args, *, timeout=60, **kwargs):
    result = run_process(args, timeout=timeout, stdout=subprocess.PIPE, stderr=subprocess.PIPE, **kwargs)
    if result.returncode:
        raise subprocess.CalledProcessError(result.returncode, args, output=result.stdout, stderr=result.stderr)
    return result.stdout
