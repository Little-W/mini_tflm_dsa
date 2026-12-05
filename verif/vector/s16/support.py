"""Keep INT16 verification outputs separate from source and reference inputs."""
import hashlib
import json
from pathlib import Path
import re
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path[:0]=[str(ROOT/'veri/sim'),str(ROOT/'verif/tflm/model_benchmark/support')]
from build_paths import resolve_build_directory,tool_environment
from operation_status import record_failures,reserve_attempt,run_process


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def hashes(paths):
    return {str(path):digest(path) for path in sorted({Path(path).resolve() for path in paths})}


def write_json(path,value):
    with tempfile.NamedTemporaryFile(mode='w',dir=path.parent,prefix=path.name+'.',suffix='.tmp',delete=False) as stream:
        json.dump(value,stream,indent=2);stream.write('\n');temporary=Path(stream.name)
    temporary.replace(path)


def output_directory(requested,*,readonly=(),prefix='run-'):
    protected=[HERE.resolve(),(ROOT/'rtl').resolve(),(ROOT/'include').resolve(),
               *(Path(path).resolve() for path in readonly)]
    if requested is None:
        parent=resolve_build_directory(ROOT/'build/verification/vector/s16')
        if any(parent.is_relative_to(path) for path in protected):
            raise ValueError('Output parent belongs to a read-only input')
        parent.mkdir(parents=True,exist_ok=True)
        out=Path(tempfile.mkdtemp(prefix=prefix,dir=parent))
    else:
        out=resolve_build_directory(requested)
        if any(out.is_relative_to(path) or path.is_relative_to(out) for path in protected):
            raise ValueError('Output directory overlaps a read-only input')
        out.mkdir(parents=True,exist_ok=False)
    reserve_attempt(out,'.attempt.lock')
    return out


def command(argv,log,*,timeout=1800,reviewed=None):
    import subprocess
    argv=[str(value) for value in argv]
    with log.open('x') as stream:
        stream.write('COMMAND: '+repr(argv)+'\n');stream.flush()
        result=run_process(argv,timeout=timeout,cwd=log.parent,env=tool_environment(log.parent),
                           stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,errors='replace')
        stream.write(result.stdout or '')
    if result.returncode:raise subprocess.CalledProcessError(result.returncode,argv)
    text=log.read_text()
    if reviewed is not None:
        lines=text.splitlines()[1:];seen=[]
        for index,line in enumerate(lines):
            if line.startswith('%Warning'):
                note=lines[index+1].strip() if index+1<len(lines) else ''
                seen.append((line,note))
        if any(item not in reviewed for item in seen):
            raise ValueError('Unreviewed Verilator diagnostic in '+str(log))
        text='\n'.join(line for line in lines if not line.startswith('%Warning'))
    if re.search(r'(?im)^(?:%Warning|%Error|%Info|-Info:)|\b(?:warning|error):',text):
        raise ValueError('Unreviewed diagnostic in '+str(log))
