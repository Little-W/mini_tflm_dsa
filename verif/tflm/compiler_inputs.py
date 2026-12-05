"""Record compiler-discovered C and C++ source and header inputs."""
import hashlib
from pathlib import Path
import shlex
import subprocess


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def compiler_inputs(command, cwd, env, log):
    sources = [Path(arg) for arg in command[1:] if Path(arg).suffix in ('.c', '.cc', '.cpp') and not arg.startswith('-')]
    if not sources:
        raise ValueError('Compilation command has no source files')
    source_names = {str(path) for path in sources}
    flags = []
    index = 1
    while index < len(command):
        arg = command[index]
        if arg == '-o':
            index += 2
            continue
        if arg not in source_names and not arg.startswith('-Wl,'):
            flags.append(arg)
        index += 1
    inputs = {}
    with Path(log).open('a') as stream:
        for source in sources:
            dependency_command = [command[0], *flags, '-M', '-MT', '__dependency_target__', str(source)]
            result = subprocess.run(dependency_command, cwd=cwd, env=env, text=True, capture_output=True)
            stream.write('$ ' + shlex.join(dependency_command) + '\n' + result.stderr)
            if result.returncode:
                raise RuntimeError('Compiler dependency discovery failed: ' + str(source))
            prefix = '__dependency_target__:'
            text = result.stdout.replace('\\\n', ' ')
            if not text.startswith(prefix):
                raise ValueError('Unexpected compiler dependency format')
            for name in shlex.split(text[len(prefix):], comments=False):
                path = Path(name.replace('$$', '$'))
                path = (path if path.is_absolute() else Path(cwd) / path).resolve(strict=True)
                if not path.is_file():
                    raise ValueError('Compiler dependency is not a regular file: ' + str(path))
                checksum = digest(path)
                if str(path) in inputs and inputs[str(path)] != checksum:
                    raise ValueError('Compiler input changed during discovery: ' + str(path))
                inputs[str(path)] = checksum
    return inputs


def verify_compiler_inputs(inputs):
    for name, checksum in inputs.items():
        path = Path(name)
        if not path.is_file() or digest(path) != checksum:
            raise ValueError('Compiler input changed: ' + name)


def merge_compiler_inputs(inputs, discovered):
    for name, checksum in discovered.items():
        if name in inputs and inputs[name] != checksum:
            raise ValueError('Compiler input changed between builds: ' + name)
        inputs[name] = checksum
