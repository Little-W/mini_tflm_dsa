"""Build and call the scalar TFLM INT8 Softmax reference in an owned directory."""
from __future__ import annotations
import ctypes as C
import hashlib
import json
import math
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path[:0]=[str(ROOT/'verif/tflm/model_benchmark/support'),str(ROOT/'veri/sim')]
from build_paths import resolve_build_directory,tool_environment
from build_firmware import dependency_files
from operation_status import check_output,record_failures,reserve_attempt,run_process


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def _json(path,value):
    with tempfile.NamedTemporaryFile(mode='w',dir=path.parent,prefix=path.name+'.',suffix='.tmp',delete=False) as stream:
        json.dump(value,stream,indent=2);stream.write('\n');temporary=Path(stream.name)
    temporary.replace(path)


@record_failures('reference_failure.json','reference.json')
def _build(parent,compiler,readonly):
    parent=resolve_build_directory(parent,root=ROOT)
    protected=(*readonly,HERE,ROOT/'verif/arithmetic/software_rne',ROOT/'drivers/tflm')
    for path in protected:
        path=Path(path).resolve()
        if parent.is_relative_to(path) or path.is_relative_to(parent):
            raise ValueError('Softmax reference output overlaps a read-only input')
    parent.mkdir(parents=True,exist_ok=True)
    out=Path(tempfile.mkdtemp(prefix='reference-',dir=parent))
    reserve_attempt(out,'.reference.lock')
    environment=tool_environment(out)
    executable=shutil.which(str(compiler))
    if executable is None:raise ValueError('C++ compiler is unavailable: '+str(compiler))
    executable=Path(executable).resolve()
    tf=ROOT/'drivers/tflm/tflm/tflite-micro'
    sources=[ROOT/'verif/arithmetic/software_rne/native.cc',HERE/'softmax_bridge.cc',
             tf/'tensorflow/lite/kernels/internal/common.cc',
             tf/'tensorflow/lite/kernels/internal/runtime_shape.cc',
             tf/'tensorflow/lite/kernels/internal/quantization_util.cc']
    sources=[path.resolve() for path in sources]
    includes=[ROOT/'drivers/tflm/NMSIS/NN/Include',tf,
              tf/'tensorflow/lite/micro/tools/make/downloads/gemmlowp']
    flags=['-std=c++17','-O2','-g','-fPIC','-DTF_LITE_DISABLE_X86_NEON',
           '-DTFLITE_SINGLE_ROUNDING=0','-DDSA_NN_VECTOR_ENABLE=0',
           '-DDSA_NN_CONV_ENABLE=0','-DDSA_NN_FC_ENABLE=0',*['-I'+str(path) for path in includes]]
    manifest={'format':'tflm-int8-softmax-reference-v1','passed':False,'status':'building',
              'rounding_mode':'nearest_even','source_root':str(ROOT),'commands':[],
              'compiler':{'path':str(executable),'sha256':digest(executable),
                  'version':check_output([str(executable),'--version'],cwd=out,env=environment,text=True,timeout=60)}}
    def invoke(command,name):
        command=[str(value) for value in command]
        manifest['commands'].append(command);_json(out/'reference.json',manifest)
        with (out/name).open('x') as log:
            process=run_process(command,timeout=1800,cwd=out,env=environment,stdout=log,stderr=subprocess.STDOUT)
        if process.returncode:raise subprocess.CalledProcessError(process.returncode,command)
    dependencies={Path(__file__).resolve()};scanned=[]
    for index,source in enumerate(sources):
        dep=out/f'source_{index}.d'
        invoke([executable,*flags,'-M','-MT',f'unit_{index}.o','-MF',dep,source],f'dependencies_{index}.log')
        current=set(dependency_files(dep,cwd=out));current.add(source)
        dependencies.update(current);scanned.append(current)
    before={str(path):digest(path) for path in sorted(dependencies)}
    snapshots={}
    for path in sorted(dependencies):
        relative=(Path('repository')/path.relative_to(ROOT) if path.is_relative_to(ROOT)
                  else Path('external')/hashlib.sha256(str(path).encode()).hexdigest()/path.name)
        target=out/'inputs'/relative;target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copyfile(path,target)
        if digest(target)!=before[str(path)]:raise ValueError('Reference input changed while being copied')
        snapshots[str(target.relative_to(out))]=digest(target)
    manifest.update(input_sha256=before,snapshot_sha256=snapshots)
    objects=[]
    for index,source in enumerate(sources):
        obj=out/f'unit_{index}.o'
        dep=out/f'compiled_{index}.d'
        invoke([executable,*flags,'-MD','-MF',dep,'-c',source,'-o',obj],f'compile_{index}.log')
        if set(dependency_files(dep,cwd=out))!=scanned[index]:
            raise ValueError('Reference include dependencies changed during compilation')
        objects.append(obj)
    library=out/'softmax_reference.so'
    invoke([executable,'-shared','-Wl,-z,defs','-Wl,-Bsymbolic',*objects,'-o',library],'link.log')
    if digest(executable)!=manifest['compiler']['sha256'] or any(digest(path)!=sha for path,sha in before.items()):
        raise ValueError('Compiler or reference sources changed during compilation')
    manifest.update(passed=True,status='built',returncode=0,library_sha256=digest(library),
                    object_sha256={path.name:digest(path) for path in objects})
    _json(out/'reference.json',manifest)
    return out,manifest


class SoftmaxReference:
    def __init__(self,parent=None,compiler='g++',*,readonly=()):
        self.parent=parent or ROOT/'build/verification/tflm/model_benchmark/softmax_reference'
        self.compiler=compiler;self.readonly=tuple(readonly);self.out=None;self.calls=[]

    def _ensure(self):
        if self.out is None:
            self.out,self.manifest=_build(self.parent,self.compiler,self.readonly)
            self.manifest_sha256=digest(self.out/'reference.json')
        if not getattr(self,'_ready',False):
            self._check()
            self.library=C.CDLL(str(self.out/'softmax_reference.so'),mode=C.RTLD_LOCAL)
            pointer=C.POINTER(C.c_int8)
            self.library.check_tflm_softmax.argtypes=[C.c_int32,C.c_int,C.c_int,pointer,pointer,C.c_int]
            self.library.check_tflm_softmax.restype=None
            self.library.model_softmax_parameters.argtypes=[C.c_double,C.c_double,C.POINTER(C.c_int32),C.POINTER(C.c_int),C.POINTER(C.c_int)]
            self.library.model_softmax_parameters.restype=C.c_int
            self.library.check_tflm_round.argtypes=[C.c_double];self.library.check_tflm_round.restype=C.c_double
            if [self.library.check_tflm_round(value) for value in (2.5,3.5,-2.5,-3.5)]!=[2.0,4.0,-2.0,-4.0]:
                raise ValueError('Reference library does not use nearest-even rounding')
            self._ready=True
        self._check()

    def _check(self):
        if (digest(self.out/'reference.json')!=self.manifest_sha256 or
                digest(self.out/'softmax_reference.so')!=self.manifest['library_sha256'] or
                any(digest(path)!=sha for path,sha in self.manifest['input_sha256'].items()) or
                any(digest(self.out/path)!=sha for path,sha in self.manifest['snapshot_sha256'].items()) or
                any(digest(self.out/path)!=sha for path,sha in self.manifest['object_sha256'].items())):
            raise ValueError('Softmax reference inputs or artifacts changed')

    def evaluate(self,values,parameters,*,beta,input_scale):
        import numpy as np
        array=np.asarray(values)
        if (array.dtype.kind not in ('i','u') or array.ndim<1 or any(size<=0 for size in array.shape) or
                array.shape[-1]>4095 or np.any(array<-128) or np.any(array>127)):
            raise ValueError('Softmax requires nonempty INT8 rows with at most 4095 channels')
        if not math.isfinite(beta) or not math.isfinite(input_scale) or beta<=0 or input_scale<=0:
            raise ValueError('Invalid Softmax scaling')
        self._ensure()
        multiplier=C.c_int32();shift=C.c_int();diff=C.c_int()
        status=self.library.model_softmax_parameters(beta,input_scale,C.byref(multiplier),C.byref(shift),C.byref(diff))
        actual={'multiplier':multiplier.value,'shift':shift.value,'diff_min':diff.value}
        if status or actual!=parameters:raise ValueError('Softmax parameters differ from TFLM preprocessing')
        source=np.array(array,dtype=np.int8,order='C',copy=True);result=np.empty_like(source)
        input_bytes=source.tobytes()
        evaluations=self.out/'evaluations';evaluations.mkdir(exist_ok=True)
        directory=Path(tempfile.mkdtemp(prefix='call-',dir=evaluations))
        with (directory/'input.bin').open('xb') as stream:stream.write(input_bytes)
        depth=source.shape[-1]
        for row,output in zip(source.reshape(-1,depth),result.reshape(-1,depth)):
            self.library.check_tflm_softmax(actual['multiplier'],actual['shift'],actual['diff_min'],
                row.ctypes.data_as(C.POINTER(C.c_int8)),output.ctypes.data_as(C.POINTER(C.c_int8)),depth)
        self._check()
        if source.tobytes()!=input_bytes:raise ValueError('Softmax reference modified its input tensor')
        with (directory/'output.bin').open('xb') as stream:stream.write(result.tobytes())
        call={'directory':str(directory),'status':'computed','shape':list(source.shape),'parameters':actual,
              'beta':float(beta),'input_scale':float(input_scale),
              'input_sha256':hashlib.sha256(input_bytes).hexdigest(),
              'output_sha256':hashlib.sha256(result.tobytes()).hexdigest()}
        _json(directory/'evaluation.json',call)
        self.calls.append(call)
        _json(self.out/'evaluations.json',{'calls':self.calls,'library_sha256':self.manifest['library_sha256']})
        return result

    @property
    def receipt(self):
        if self.out is None:return None
        self._check()
        return {'manifest':str(self.out/'reference.json'),'manifest_sha256':self.manifest_sha256,
                'library_sha256':self.manifest['library_sha256'],'calls':list(self.calls)}
