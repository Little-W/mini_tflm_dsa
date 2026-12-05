#!/usr/bin/env python3
"""检查 TFLM Makefile 的源码定位、构建路径和数据生成。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
MAKEFILE = ROOT / 'drivers/tflm/tflm/Makefile'
TFLM = ROOT / 'drivers/tflm/tflm/tflite-micro'
NN = ROOT / 'drivers/tflm/NMSIS/NN'
CORE = ROOT / 'drivers/tflm/NMSIS/Core'


def directory_state(directory):
    files = [path for path in directory.glob('*.py') if path.is_file()]
    cache = directory/'__pycache__'
    if cache.exists():
        files.extend(path for path in cache.rglob('*') if path.is_file())
    return {str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in files}


def main():
    if not __debug__:
        raise RuntimeError('This regression requires Python assertions')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT/'build/verification/tflm/path_tests')
    args = parser.parse_args()
    try:
        parent = resolve_build_directory(args.out)
        if parent == (ROOT/'build').resolve(): raise ValueError('输出不能为build根目录')
        try:
            parent.mkdir(parents=True, exist_ok=False); base = parent
        except FileExistsError:
            if not parent.is_dir(): raise ValueError('输出路径不是目录')
            base = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=parent))
    except ValueError as error:
        parser.error(str(error))
    print('OUTPUT_DIRECTORY',base,flush=True)
    work, out, tmp = base/'work', base/'output', base/'tmp'
    work.mkdir()
    probe = base/'compiler_probe.py'
    probe.write_text('import json,os,sys\n'
                     'with open(os.environ["TFLM_PROBE_LOG"],"a") as f:\n'
                     ' f.write(json.dumps([os.getcwd(),os.environ.get("TMPDIR")])+"\\n")\n'
                     'os.execvp(sys.argv[1],sys.argv[1:])\n')
    probe_log = base/'compiler_probe.log'
    env = {**tool_environment(base),
           'TFLM_PROBE_LOG': str(probe_log)}
    tools = TFLM/'tensorflow/lite/micro/tools'
    before = directory_state(tools)
    command = ['make', '-f', str(MAKEFILE), f'BUILD_DIR={out}']

    def run(args, *, success=True):
        result = subprocess.run(command + args, cwd=work, env=env, text=True,
                                capture_output=True, timeout=120)
        if (result.returncode == 0) != success:
            raise RuntimeError(result.stdout + result.stderr)
        return result

    source_cpp = TFLM/'tensorflow/lite/micro/micro_log.cc'
    source_c = NN/'Source/ExtraAccFunctions/riscv_nn_dsa.c'
    object_cpp = out/source_cpp.relative_to('/').with_suffix('.o')
    object_c = out/source_c.relative_to('/').with_suffix('.o')
    generated = out/'genfiles/tensorflow/lite/micro/models/keyword_scrambled_model_data.cc'

    # 绝对源码、输出和库目标均可从单独的工作目录使用。
    overrides = [f'TENSORFLOW_ROOT={TFLM}/', f'NMSIS_NN_ROOT={NN}',
                 f'NMSIS_CORE_ROOT={CORE}', 'USE_NMSIS_NN=1',
                 f'CC=python3 {probe} cc', f'CXX=python3 {probe} g++']
    dry = run(['-n', *overrides, 'MICROLITE_OBJS=', 'MICROLITE_KERNEL_OBJS=',
               'MICROLITE_NMSIS_OBJS=', str(out/'libtflite-micro.a')])
    assert str(out/'libtflite-micro.a') in dry.stdout
    run([*overrides, str(object_cpp), str(object_c), 'generate_all_data'])
    assert object_cpp.is_file() and object_c.is_file()
    records = [json.loads(line) for line in probe_log.read_text().splitlines()]
    assert len(records) == 2 and all(record == [str(out), str(tmp)] for record in records)
    library = out/'libtflite-micro.a'
    run([*overrides, f'MICROLITE_OBJS={object_cpp}', 'MICROLITE_KERNEL_OBJS=',
         f'MICROLITE_NMSIS_OBJS={object_c}', str(library)])
    members = subprocess.check_output(['ar', 't', str(library)], cwd=out, env=env, text=True)
    assert set(members.splitlines()) == {'micro_log.o', 'riscv_nn_dsa.o'}
    inspect = "inspect-flags: ; @printf '%s\\n' '$(COMMON_FLAGS)'"
    flags = run(['-s', 'USE_NMSIS_NN=0', '--eval='+inspect, 'inspect-flags']).stdout
    assert '-DNMSIS_NN' not in flags
    flags = run(['-s', 'USE_NMSIS_NN=1', '--eval='+inspect, 'inspect-flags']).stdout
    assert '-DNMSIS_NN' in flags and '-DDSA_NN_VECTOR_ENABLE=1' in flags
    assert generated.is_file() and generated.with_suffix('.h').is_file()
    assert 'tensorflow/lite/micro/models/keyword_scrambled_model_data.h' in generated.read_text()
    assert (out/'genfiles/tensorflow/lite/micro/examples/person_detection/testdata/person_image_data.cc').is_file()
    subprocess.run(['g++', '-std=c++17', f'-I{out}/genfiles', '-c', str(generated),
                    '-o', str(out/'generated_array_test.o')], cwd=out, env=env,
                   check=True, timeout=120)
    assert directory_state(tools) == before

    # 输出目录必须位于仓库 build 内，即使路径经由符号链接也要检查。
    rejected = subprocess.run(['make', '-f', str(MAKEFILE), 'BUILD_DIR=/tmp/tflm-invalid',
                               '--eval=probe: ; @true', 'probe'], cwd=work, env=env,
                              capture_output=True, text=True, timeout=120)
    assert rejected.returncode != 0 and 'BUILD_DIR must be a subdirectory' in rejected.stderr
    escape = base/'escape'; escape.symlink_to('/tmp', target_is_directory=True)
    rejected = subprocess.run(['make', '-f', str(MAKEFILE), f'BUILD_DIR={escape}/tflm-invalid',
                               '--eval=probe: ; @true', 'probe'], cwd=work, env=env,
                              capture_output=True, text=True, timeout=120)
    assert rejected.returncode != 0 and 'BUILD_DIR must be a subdirectory' in rejected.stderr
    generated_escape = base/'generated_escape'; generated_escape.mkdir()
    (generated_escape/'genfiles').symlink_to('/tmp', target_is_directory=True)
    rejected = subprocess.run(['make', '-f', str(MAKEFILE), f'BUILD_DIR={generated_escape}',
                               '--eval=probe: ; @true', 'probe'], cwd=work, env=env,
                              capture_output=True, text=True, timeout=120)
    assert rejected.returncode != 0 and 'GENERATED_DIR must be a subdirectory' in rejected.stderr
    (base/'summary.json').write_text(json.dumps({'passed':True,'output_directory':str(base)},indent=2)+'\n')
    print(f'TFLM_MAKEFILE_PATHS_PASS output={base}')


if __name__ == '__main__':
    main()
