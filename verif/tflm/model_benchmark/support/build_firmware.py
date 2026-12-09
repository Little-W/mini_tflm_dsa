#!/usr/bin/env python3
"""Build a software or hardware TFLM/NMSIS RV32 firmware.

Models and inputs are loaded separately. A trace firmware observes each operator
through the existing MicroProfilerInterface; timing uses the ordinary firmware.
"""
from __future__ import annotations
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
sys.path.insert(0, str(ROOT))
from scripts.capacity.config import selected_config
sys.path.insert(0, str(HERE))
from operation_status import check_output, record_failures, reserve_attempt, run_process
TFLM = ROOT / 'drivers/tflm/tflm/tflite-micro'
NN = ROOT / 'drivers/tflm/NMSIS/NN'
SOC = ROOT / 'veri/soc_csrc'
RAM_BYTES = 2 * 1024 * 1024


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def write_json(path, data):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(json.dumps(data, indent=2) + '\n')


def run(command, log, *, timeout=1800):
    log = resolve_build_directory(log)
    log.parent.mkdir(parents=True, exist_ok=True)
    command = [str(x) for x in command]
    with Path(log).open('w') as stream:
        stream.write('COMMAND: ' + shlex.join(command) + '\n')
        stream.flush()
        try:
            p = run_process(command, cwd=log.parent, env=tool_environment(log.parent),
                            stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
        except subprocess.TimeoutExpired:
            stream.write('\nHOST_TIMEOUT\n')
            raise
    if p.returncode:
        error = RuntimeError(f'{log}\n{Path(log).read_text()[-7000:]}')
        error.returncode = p.returncode
        raise error


def abi_fields(name):
    text = (HERE / 'full_network_abi.h').read_text()
    match = re.search(r'#define FULL_NETWORK_' + name + r'_FIELDS\(X\)(.*?)(?=\n\n)', text, re.S)
    if not match:
        raise ValueError('missing ABI field macro: ' + name)
    return re.findall(r'X\((\w+)\)', match.group(1))


def abi_constant(name):
    text = (HERE / 'full_network_abi.h').read_text()
    match = re.search(r'^#define FULL_NETWORK_' + re.escape(name) +
                      r'\s+(0x[0-9a-fA-F]+|[0-9]+)u?\s*$', text, re.M)
    if not match:
        raise ValueError('missing ABI constant: ' + name)
    return int(match.group(1), 0)


def compiler_sibling(gcc, suffix):
    path = str(Path(shutil.which(str(gcc)) or gcc).resolve())
    if not path.endswith('gcc'):
        raise ValueError('--gcc must name an executable ending in gcc')
    return path[:-3] + suffix


def sources():
    micro = TFLM / 'tensorflow/lite/micro'
    result = []
    for sub in ('', 'arena_allocator', 'memory_planner', 'tflite_bridge'):
        result += [p for p in (micro / sub).glob('*.cc')
                   if not any(word in p.stem for word in ('test', 'benchmark', 'fake_', 'mock_'))]
    result += [p for p in (TFLM / 'tensorflow').rglob('*') if p.suffix in ('.c', '.cc')
               and '/micro/' not in str(p) and '/experimental/' not in str(p)
               and not any(word in p.stem for word in ('test', 'benchmark'))]
    kernels = ['kernel_util.cc', 'micro_tensor_utils.cc', 'conv_common.cc',
               'fully_connected_common.cc', 'depthwise_conv_common.cc', 'pooling_common.cc',
               'reshape.cc', 'reshape_common.cc', 'softmax.cc', 'softmax_common.cc',
               'add.cc', 'add_common.cc']
    kernels += ['nmsis_nn/conv.cc', 'nmsis_nn/depthwise_conv.cc',
                'nmsis_nn/fully_connected.cc', 'nmsis_nn/pooling.cc']
    result += [micro / 'kernels' / name for name in kernels]
    result += list((NN / 'Source').glob('*/*.c'))
    return sorted(set(result))


def _make_words(text):
    words, word = [], []
    index = 0
    while index < len(text):
        char = text[index]
        if char == '#':
            break
        if char == '\\' and index + 1 < len(text):
            following = text[index + 1]
            if following.isspace() or following in '\\#:':
                word.append(following)
                index += 2
                continue
        if char == '$':
            if index + 1 < len(text) and text[index + 1] == '$':
                word.append('$')
                index += 2
                continue
            raise ValueError('Make variables are not supported in dependency files')
        if char.isspace():
            if word:
                words.append(''.join(word))
                word = []
        else:
            word.append(char)
        index += 1
    if word:
        words.append(''.join(word))
    return words


def dependency_files(path, *, cwd=None):
    """Read GCC dependency rules, escaped filenames and optional empty -MP rules."""
    path = Path(path).resolve()
    work = Path(cwd).resolve() if cwd is not None else path.parent
    text = path.read_text().replace('\\\r\n', ' ').replace('\\\n', ' ')
    dependencies = None
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        escaped, separator = False, None
        for index, char in enumerate(line):
            if escaped:
                escaped = False
            elif char == '\\':
                escaped = True
            elif char == '#':
                break
            elif char == ':':
                separator = index
                break
        if separator is None:
            raise ValueError('Dependency rule has no target separator')
        targets = _make_words(line[:separator])
        prerequisites = _make_words(line[separator + 1:])
        if not targets or any(value in ('|', ';') for value in prerequisites):
            raise ValueError('Unsupported dependency rule')
        if dependencies is None:
            if not prerequisites:
                raise ValueError('The main dependency rule is empty')
            dependencies = prerequisites
        elif prerequisites or any(target not in dependencies for target in targets):
            raise ValueError('Only empty GCC -MP rules may follow the main rule')
    if dependencies is None:
        raise ValueError('Dependency file has no rules')
    return list(dict.fromkeys((work / value).resolve() for value in dependencies))


def _cache_record(meta, default_object, default_log, source, expected_command):
    try:
        record = json.loads(meta.read_text())
        if not isinstance(record, dict):
            return None
        obj = Path(record.get('object_path', default_object)).resolve()
        log = Path(record.get('log_path', default_log)).resolve()
        root = meta.parent.resolve()
        if not obj.is_relative_to(root) or not log.is_relative_to(root) or not log.is_file():
            return None
        dependencies = record['dependencies']
        if not isinstance(dependencies, dict) or str(source.resolve()) not in dependencies:
            return None
        command = record['command']
        if not isinstance(command, list) or not all(isinstance(value, str) for value in command):
            return None
        normalized = list(command)
        expected = list(map(str, expected_command))
        for flag in ('-MF', '-o'):
            index = normalized.index(flag) + 1
            destination = Path(normalized[index]).resolve()
            if not destination.is_relative_to(root):
                return None
            if flag == '-o' and destination != obj:
                return None
            normalized[index] = flag
            expected[expected.index(flag) + 1] = flag
        if normalized != expected or digest(obj) != record['object_sha256']:
            return None
        if not all(isinstance(name, str) and Path(name).is_absolute() and
                   isinstance(value, str) and re.fullmatch('[0-9a-f]{64}', value) and
                   Path(name).is_file() and digest(name) == value for name, value in dependencies.items()):
            return None
        return record, obj, log
    except (OSError, ValueError, TypeError, KeyError, IndexError):
        return None


@record_failures('build_failure.json', 'firmware.json')
def build_firmware(out, gcc, *, hardware=True, trace=False, runtime_root=None,
                   jobs=1, object_cache=None, arena_bytes=512*1024,
                   ps_pool_bytes=0, force_raw=False, adaptive_window=True, dataflow=2,
                   application_source=None, extra_sources=(), extra_compile_flags=(),
                   link_options=(),
                   ia_cache_blocks=None, ps_frame_count=None):
    selected = selected_config()
    if ia_cache_blocks is None:
        ia_cache_blocks = selected['IA_CACHE_BLOCKS'] if ps_pool_bytes else 4
    if ps_frame_count is None:
        ps_frame_count = selected['PS_FRAME_COUNT'] if ps_pool_bytes else 16
    if ia_cache_blocks < 1 or not 1 <= ps_frame_count <= 64:
        raise ValueError('Invalid IA cache or partial-sum frame count')
    out = resolve_build_directory(out)
    cache = resolve_build_directory(object_cache or out.parent/'firmware_objects')
    if cache.is_relative_to(out) or out.is_relative_to(cache):
        raise ValueError('Firmware output and object cache must be separate directories')
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        raise FileExistsError('Firmware output directory must be empty: ' + str(out))
    reserve_attempt(out, '.firmware.lock')
    cache.mkdir(parents=True, exist_ok=True)
    environment = tool_environment(out)
    gcc = str(Path(shutil.which(str(gcc)) or gcc).resolve())
    gxx, ar, nm, objcopy, readelf = [compiler_sibling(gcc, n) for n in
                                   ('g++', 'ar', 'nm', 'objcopy', 'readelf')]
    common = ['-O3', '-g0', '-march=rv32im_zicsr', '-mabi=ilp32',
              '-ffreestanding', '-fno-builtin', '-ffunction-sections', '-fdata-sections',
              '-fno-unwind-tables', '-DNDEBUG', '-DTF_LITE_STRIP_ERROR_STRINGS',
              '-DTF_LITE_DISABLE_X86_NEON', '-DDSA_TILE_SIZE=16',
              f'-DDSA_IA_CACHE_BLOCKS={ia_cache_blocks}', f'-DDSA_PS_FRAME_COUNT={ps_frame_count}',
              '-DDSA_PCR_ENGINE=0', f'-DDSA_PS_POOL_BYTES={ps_pool_bytes}',
              f'-DDSA_PS_COMPRESS={int(ps_pool_bytes != 0)}',
              f'-DDSA_PS_FORCE_RAW={int(force_raw)}',
              f'-DDSA_PS_ADAPTIVE_W={int(adaptive_window)}',
              f'-DDSA_DEFAULT_DATAFLOW={dataflow}',
              '-DDSA_SCHEDULE_READ_BEAT_CYCLES=1',
              '-Wall', '-Wextra', '-Wno-unused-parameter']
    common += ['-DNMSIS_NN', '-DDSA_NN_RUNTIME_CONTROL=1',
               f'-DDSA_NN_CONV_ENABLE={int(hardware)}', f'-DDSA_NN_VECTOR_ENABLE={int(hardware)}',
               f'-DDSA_NN_FC_ENABLE={int(hardware)}']
    common += [str(flag) for flag in extra_compile_flags]
    downloads = TFLM/'tensorflow/lite/micro/tools/make/downloads'
    # The NMSIS and standalone drivers intentionally have different headers
    # with the same basename. Select the NMSIS header for NMSIS source builds.
    include_dirs = [HERE, NN/'Include', NN.parent/'Core/Include', ROOT/'drivers',
                    TFLM, downloads, downloads/'flatbuffers/include',
                    downloads/'gemmlowp', downloads/'ruy', downloads/'kissfft']
    common += [f'-I{p}' for p in include_dirs]
    cxx = ['-std=c++17', '-fno-rtti', '-fno-exceptions', '-fno-threadsafe-statics']
    runtime_libs = []
    if runtime_root:
        runtime_root = Path(runtime_root).resolve()
        target = runtime_root/'riscv64-unknown-elf'
        common += ['-isystem', str(target/'include')]
        versions = sorted((runtime_root/'include/c++').glob('*'))
        if len(versions) != 1:
            raise ValueError('runtime-root requires one configured C++ header version')
        cxx += ['-isystem', str(versions[0]), '-isystem', str(versions[0]/'riscv64-unknown-elf'),
                '-isystem', str(versions[0]/'backward')]
        multilib = check_output(
            [gcc, '-march=rv32im_zicsr', '-mabi=ilp32', '-print-multi-directory'],
            cwd=out, env=environment, text=True, timeout=60).strip()
        cxx_library = runtime_root/'lib'/multilib/'libstdc++.a'
        if not cxx_library.is_file():
            cxx_library = runtime_root/'lib/libstdc++.a'
        runtime_libs = [cxx_library, target/'lib/libm.a', target/'lib/libc.a']
    else:
        for lib in ('libstdc++.a', 'libm.a', 'libc.a'):
            path = Path(check_output([gcc, '-march=rv32im_zicsr', '-mabi=ilp32',
                                                '-print-file-name='+lib], cwd=out, env=environment, text=True, timeout=60).strip())
            if not path.is_file():
                raise ValueError(f'complete RV32 bare-metal C/C++ runtime is required: missing {lib}')
            runtime_libs.append(path)
    libgcc = Path(check_output([gcc, '-march=rv32im_zicsr', '-mabi=ilp32',
                                         '-print-libgcc-file-name'], cwd=out, env=environment, text=True, timeout=60).strip())
    runtime_libs += [libgcc]
    for path in runtime_libs:
        if not path.is_file():
            raise ValueError('missing runtime library: ' + str(path))

    source_files = sources()
    application_source = Path(application_source or HERE/'firmware.cc').resolve()
    if not application_source.is_relative_to(ROOT):
        raise ValueError('application source must be inside the repository')
    extra_sources = [Path(source).resolve() for source in extra_sources]
    if any(not source.is_relative_to(ROOT) for source in extra_sources):
        raise ValueError('additional application sources must be inside the repository')
    if application_source in extra_sources or len(set(extra_sources)) != len(extra_sources):
        raise ValueError('application sources must be unique')
    app_sources = [SOC/'start.S', HERE/'runtime.cc', application_source, *extra_sources]
    all_sources = source_files + app_sources
    before = {str(p.relative_to(ROOT)): digest(p) for p in all_sources}
    before.update({str(p.relative_to(ROOT)): digest(p) for p in
                   [Path(__file__), HERE/'operation_status.py', HERE/'full_network_abi.h', SOC/'link.ld', ROOT/'veri/sim/build_paths.py']})

    def compile_one(source):
        flags = common.copy()
        if source.suffix == '.cc':
            # TFLM/FlatBuffers use the standard library's hosted interfaces.
            # The supplied newlib/C++ runtime implements them on bare metal;
            # GCC 14 correctly rejects <string>/<vector> with -ffreestanding.
            flags.remove('-ffreestanding')
            flags += cxx
            if runtime_root:
                # libstdc++'s C wrapper headers use #include_next, so the
                # newlib C include directory must follow all C++ directories.
                index = flags.index(str(target/'include'))
                del flags[index-1:index+1]
                flags += ['-isystem', str(target/'include')]
        elif source.suffix == '.c':
            flags += ['-std=c11']
        if source == application_source:
            flags += [f'-DFULL_NETWORK_TRACE_ENABLED={int(trace)}',
                      f'-DFULL_NETWORK_ARENA_BYTES={arena_bytes}']
        if trace and source in [TFLM/'tensorflow/lite/micro'/name for name in
                                ('micro_interpreter_graph.cc','micro_log.cc','debug_log.cc')]:
            flags.remove('-DTF_LITE_STRIP_ERROR_STRINGS')
        compiler = gxx if source.suffix == '.cc' else gcc
        key = hashlib.sha256(json.dumps([str(source), digest(source), compiler, digest(compiler), flags]).encode()).hexdigest()[:24]
        dest = resolve_build_directory(cache/key)
        if not dest.is_relative_to(cache):
            raise ValueError('Object directory leaves its cache: ' + str(dest))
        dest.mkdir(exist_ok=True)
        obj = dest / f'{source.stem}_{key}.o'
        dep, meta, log = [dest/n for n in ('source.d', 'compile.json', 'compile.log')]
        lock_path = dest/'compile.lock'
        if any(path.is_symlink() for path in (obj, dep, meta, log, lock_path)):
            raise ValueError('Cache files must not be symbolic links: ' + str(dest))
        with lock_path.open('a') as lock:
            deadline = time.monotonic() + 1800
            while True:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise TimeoutError('Timed out waiting for object cache: ' + str(dest))
                    time.sleep(0.1)
            command = [compiler, *flags, '-MD', '-MF', dep, '-c', source, '-o', obj]
            cached = _cache_record(meta, obj, log, source, command)
            reused = cached is not None
            if cached is not None:
                record, obj, log = cached
            if not reused:
                attempt = Path(tempfile.mkdtemp(prefix='compile-', dir=dest))
                if meta.is_file():
                    shutil.copyfile(meta, attempt/'previous-metadata.json')
                obj, dep, log = attempt/obj.name, attempt/'source.d', attempt/'compile.log'
                command = [compiler, *flags, '-MD', '-MF', dep, '-c', source, '-o', obj]
                run(command, log)
                dependencies = {str(p):digest(p) for p in dependency_files(dep, cwd=attempt)}
                if str(source.resolve()) not in dependencies:
                    raise ValueError('Compiler dependency file omits its source: ' + str(source))
                record = {'command':[str(x) for x in command], 'object_sha256':digest(obj),
                          'dependencies':dependencies, 'object_path':str(obj), 'log_path':str(log),
                          'working_directory':str(attempt)}
                write_json(attempt/'compile.json', record)
                temporary_meta = attempt/'cache-index.json'
                write_json(temporary_meta, record)
                temporary_meta.replace(meta)
            snapshot = out/'objects'/obj.name
            snapshot.parent.mkdir(parents=True, exist_ok=True)
            with obj.open('rb') as incoming, snapshot.open('xb') as outgoing:
                shutil.copyfileobj(incoming, outgoing)
            snapshot_log = snapshot.with_suffix('.log')
            if log.is_file():
                with log.open('rb') as incoming, snapshot_log.open('xb') as outgoing:
                    shutil.copyfileobj(incoming, outgoing)
        record.update(source=str(source.relative_to(ROOT)), object=str(snapshot),
                      cached_object=str(obj), log=str(snapshot_log), reused=reused)
        return record

    records = []
    try:
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            futures = {pool.submit(compile_one, source): index for index, source in enumerate(all_sources)}
            ordered = {}
            try:
                for future in as_completed(futures):
                    record = future.result()
                    ordered[futures[future]] = record
                    records.append(record)
            except Exception:
                for future in futures:
                    future.cancel()
                raise
            records = [ordered[index] for index in range(len(all_sources))]
        library = out/'libtflm_network.a'
        # Every archive member has a unique basename and each build starts
        # with an empty derived archive, so profile changes cannot retain
        # objects absent from the current source inventory.
        library.unlink(missing_ok=True)
        run([ar, 'rcs', library, *[r['object'] for r in records[:len(source_files)]]], out/'archive.log')
        elf = out/'cpu.elf'
        link = [gxx, '-march=rv32im_zicsr', '-mabi=ilp32', '-nostdlib', '-nostartfiles',
                '-T', SOC/'link.ld', '-Wl,--defsym=__ram_length='+str(RAM_BYTES),
                '-Wl,--defsym=full_network_heap_stack_top=0x101000',
                '-Wl,--gc-sections', '-Wl,--build-id=none', '-Wl,-u,__libc_init_array', '-Wl,-Map='+str(out/'cpu.map'),
                *[r['object'] for r in records[len(source_files):]],
                '-Wl,--start-group', library, *runtime_libs, '-Wl,--end-group',
                *link_options, '-o', elf]
        run(link, out/'link.log')
        run([objcopy, '-O', 'binary', elf, out/'cpu.bin'], out/'objcopy.log')
        raw = (out/'cpu.bin').read_bytes()
        raw += bytes((-len(raw)) % 4)
        (out/'cpu.mem').write_text('@00000000\n'+''.join(f'{word[0]:08x}\n' for word in struct.iter_unpack('<I',raw)))
        symbol_text = check_output([nm, '-n', '-S', elf], cwd=out, env=environment, text=True, timeout=60)
        (out/'cpu.nm').write_text(symbol_text)
        symbols = {}
        sizes = {}
        for line in symbol_text.splitlines():
            parts = line.split()
            if len(parts) == 4 and re.fullmatch('[0-9a-fA-F]+', parts[0]):
                symbols[parts[3]], sizes[parts[3]] = int(parts[0],16), int(parts[1],16)
            elif len(parts) == 3 and re.fullmatch('[0-9a-fA-F]+', parts[0]):
                symbols[parts[2]] = int(parts[0],16)
        if symbols['_end'] > 0x100000:
            raise RuntimeError('firmware/BSS overlaps the immutable model arena')
        run([readelf, '-h', '-A', elf], out/'attributes.log')
        local_deps, external_deps = {}, {}
        for record in records:
            for name, value in record['dependencies'].items():
                path = Path(name)
                if path.is_relative_to(ROOT): local_deps[str(path.relative_to(ROOT))] = value
                else: external_deps[name] = value
        local_deps.update(before)
        stable = all(digest(ROOT/name) == value for name,value in local_deps.items())
        stable = stable and all(digest(name) == value for name,value in external_deps.items())
        manifest = {'passed':stable, 'returncode':0, 'sources_unchanged_during_build':stable,
            'profile':'hardware' if hardware else 'software', 'hardware':hardware, 'trace_enabled':trace,
            'rounding_mode':'nearest_even',
            'prepared_dispatch':bool(hardware),
            'direct_pointwise':bool(hardware),'softmax_s8':bool(hardware),
            'compile_defines':{'DSA_NN_RUNTIME_CONTROL':1,
                              'DSA_NN_CONV_ENABLE':int(hardware), 'DSA_NN_VECTOR_ENABLE':int(hardware),
                              'DSA_NN_FC_ENABLE':int(hardware),
                              'FULL_NETWORK_TRACE_ENABLED':int(trace),
                              'NMSIS_NN':True, 'DSA_PCR_ENGINE':0,
                              'DSA_IA_CACHE_BLOCKS':ia_cache_blocks,
                              'DSA_PS_FRAME_COUNT':ps_frame_count,
                              'DSA_PS_POOL_BYTES':ps_pool_bytes,
                              'DSA_PS_COMPRESS':int(ps_pool_bytes != 0),
                              'DSA_PS_FORCE_RAW':int(force_raw),
                              'DSA_PS_ADAPTIVE_W':int(adaptive_window),
                              'DSA_DEFAULT_DATAFLOW':dataflow,
                              'DSA_SCHEDULE_READ_BEAT_CYCLES':1},
            'supported_modes':[abi_constant('MODE_HARDWARE')] if hardware else [0], 'preserve_all_tensors':False,
            'trace_mechanism':'separate verification ELF; existing MicroProfilerInterface EndEvent' if trace else 'none',
            'timing':'actual CPU rdcycle around complete MicroInterpreter::Invoke; excludes initialization and output checking',
            'ram_bytes':RAM_BYTES, 'arena_bytes':arena_bytes,
            'arena_address':symbols['full_network_arena'], 'arena_end':symbols['full_network_arena']+sizes['full_network_arena'],
            'symbols':symbols, 'symbol_sizes':sizes,
            'config_fields':abi_fields('CONFIG'), 'result_fields':abi_fields('RESULT'), 'trace_fields':abi_fields('TRACE'),
            'source_sha256':local_deps, 'external_dependency_sha256':external_deps,
            'application_source':str(application_source.relative_to(ROOT)),
            'extra_sources':[str(source.relative_to(ROOT)) for source in extra_sources],
            'extra_compile_flags':[str(flag) for flag in extra_compile_flags],
            'compiler':gcc, 'compiler_sha256':digest(gcc),
            'compiler_version':check_output([gcc,'--version'],cwd=out,env=environment,text=True,timeout=60).splitlines()[0],
            'runtime_libraries':{str(p):digest(p) for p in runtime_libs},
            'elf':str(elf), 'mem':str(out/'cpu.mem'), 'elf_sha256':digest(elf),
            'mem_sha256':digest(out/'cpu.mem'), 'binary_sha256':digest(out/'cpu.bin'),
            'link_command':[str(x) for x in link], 'compilations':records,
            'dispatch':f"Compile-time C/C++ accelerator enable plus runtime mask {abi_constant('MODE_HARDWARE')}" if hardware else 'Compile-time C/C++ accelerators disabled; mask 0'}
        write_json(out/'firmware.json',manifest)
        if stable: (out/'build_failure.json').unlink(missing_ok=True)
        if not stable: raise RuntimeError('sources changed during firmware build')
        return manifest
    except Exception as error:
        write_json(out/'build_failure.json', {'error':str(error), 'source_sha256_at_start':before,
                   'completed_compilations':records, 'trace_enabled':trace})
        raise


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--out', type=Path, default=ROOT/'build/model_benchmark/firmware')
    p.add_argument('--gcc', default='riscv64-unknown-elf-gcc')
    p.add_argument('--runtime-root', type=Path, help='Optional standalone official GCC C++ and newlib runtime installation')
    p.add_argument('--object-cache',type=Path)
    p.add_argument('--jobs',type=int,default=1)
    p.add_argument('--arena-bytes',type=int,default=512*1024)
    p.add_argument('--trace',action='store_true')
    p.add_argument('--ps-pool-bytes',type=int,default=0)
    p.add_argument('--ia-cache-blocks',type=int)
    p.add_argument('--ps-frame-count',type=int)
    p.add_argument('--force-raw',action='store_true')
    p.add_argument('--fixed-window',action='store_true')
    p.add_argument('--dataflow',type=int,choices=(0,1,2),default=2)
    p.add_argument('--hardware', action=argparse.BooleanOptionalAction, default=True)
    args=p.parse_args()
    if args.jobs < 1: p.error('--jobs must be positive')
    manifest=build_firmware(args.out,args.gcc,hardware=args.hardware,trace=args.trace,
        runtime_root=args.runtime_root,jobs=args.jobs,object_cache=args.object_cache,arena_bytes=args.arena_bytes,
        ps_pool_bytes=args.ps_pool_bytes,force_raw=args.force_raw,adaptive_window=not args.fixed_window,
        dataflow=args.dataflow,ia_cache_blocks=args.ia_cache_blocks,ps_frame_count=args.ps_frame_count)
    print(json.dumps({'passed':manifest['passed'],'out':str(args.out.resolve()),
                     'hardware':args.hardware,'trace':args.trace,'modes':manifest['supported_modes'],
                     'source_files':len(manifest['source_sha256']),
                     'elf_sha256':manifest['elf_sha256']}))


if __name__=='__main__': main()
