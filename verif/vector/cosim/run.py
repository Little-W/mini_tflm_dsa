#!/usr/bin/env python3
"""使用生产驱动、实际 AXI-Lite 顶层及外存模型核验矩阵与向量任务。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
sys.path.insert(0, str(ROOT))
from build_paths import resolve_build_directory, tool_environment
from scripts.rtl.source_files import input_files, with_dependencies


def run(command, log, timeout=1200):
    log = resolve_build_directory(log)
    work = resolve_build_directory(log.parent)
    with log.open('w') as stream:
        stream.write('COMMAND: ' + repr([str(x) for x in command]) + '\n')
        stream.flush()
        process = subprocess.run([str(x) for x in command], cwd=work, env=tool_environment(work),
                                 stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
    if process.returncode:
        print(log.read_text()[-14000:], flush=True)
    return process.returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--size', type=int, default=16)
    parser.add_argument('--pe-count', type=int, default=8)
    parser.add_argument('--bus-width', type=int, choices=(32, 64), default=32)
    parser.add_argument('--bank-bytes', type=int, choices=(2048, 4096, 8192), default=2048)
    parser.add_argument('--bank-count', type=int, choices=(6, 7, 8, 9), default=7)
    parser.add_argument('--cache-bytes', type=int, default=4096)
    parser.add_argument('--target', choices=('generic', 'asic'), default='generic',
                        help='选择固定 PS 通道或 ASIC 轮转 bank 的实际 RTL 分支')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--disabled', action='store_true')
    mode.add_argument('--pcr', action='store_true',
                      help='启用既有 IA/PS 共享 RAM 和 raw32 部分和存储')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--skip-build', action='store_true')
    args = parser.parse_args()
    if not args.disabled:
        args.pcr = True
    executable = shutil.which(args.verilator)
    if executable or '/' in args.verilator:
        args.verilator = str(Path(executable or args.verilator).resolve())
    if args.pcr and args.size != 16:
        parser.error('PCR requires --size 16')
    if not 512 <= args.cache_bytes <= 65536 or args.cache_bytes & (args.cache_bytes - 1):
        parser.error('输入缓存容量须为 512 至 65536 B 之间的二次幂')
    output_root = resolve_build_directory(args.out)
    output_root.mkdir(parents=True, exist_ok=True)
    out = resolve_build_directory(tempfile.mkdtemp(prefix='rerun-' if args.skip_build else 'run-', dir=output_root))
    if args.skip_build:
        registered = [resolve_build_directory(path) for path in output_root.glob('run-*/build/manifest.json')
                      if path.is_file()]
        build = (max(registered, key=lambda path: (path.stat().st_mtime_ns, str(path))).parent
                 if registered else output_root / 'build')
        build = resolve_build_directory(build)
    else:
        build = resolve_build_directory(out / 'build')
    build.mkdir(exist_ok=True)
    environment = tool_environment(out)
    print(f'输出目录：{out}', flush=True)
    nn = ROOT / 'drivers/tflm/NMSIS/NN'
    csrc = [nn / 'Source/ExtraAccFunctions' / f'{name}.c'
            for name in ['dsa_accel', 'riscv_dwconv_acc', 'riscv_add_acc']]
    csrc += [nn / 'Source/ConvolutionFunctions' / f'{name}.c' for name in [
        'riscv_depthwise_conv_s8', 'riscv_depthwise_conv_wrapper_s8',
        'riscv_depthwise_conv_s8_opt', 'riscv_depthwise_conv_3x3_s8',
        'riscv_depthwise_conv_get_buffer_sizes_s8']]
    csrc += [nn / 'Source/PoolingFunctions' / f'{name}.c' for name in [
        'riscv_avgpool_s8', 'riscv_max_pool_s8', 'riscv_avgpool_get_buffer_sizes_s8']]
    csrc += [nn / 'Source/BasicMathFunctions/riscv_elementwise_add_s8.c']
    csrc += [ROOT / 'verif/conv/cases/conv_cosim/reference.c']
    references = [
        (nn / 'Source/ConvolutionFunctions/riscv_depthwise_conv_s8.c',
         'riscv_depthwise_conv_s8', 'reference_depthwise_s8'),
        (nn / 'Source/PoolingFunctions/riscv_avgpool_s8.c',
         'riscv_avgpool_s8', 'reference_avgpool_s8'),
        (nn / 'Source/PoolingFunctions/riscv_max_pool_s8.c',
         'riscv_max_pool_s8', 'reference_max_pool_s8'),
    ]
    npu = ROOT / 'rtl/npu'
    package = npu / 'conv/conv_im2col_pkg.sv'
    dw_package = npu / 'conv/vector_engine_pkg.sv'
    svsrc = [package, dw_package,
              ROOT / 'rtl/axi_top/npu_axil_reg_if.sv',
              ROOT / 'rtl/axi_top/npu_axil_top.sv',
              ROOT / 'verif/support/models/soc_axi_ram.sv', HERE / 'vector_engine_cosim_top.sv']
    svsrc.append(ROOT / 'verif/monitors/support/requant_group_buffer_observer.sv')
    svsrc = with_dependencies(svsrc, ROOT)
    cflags = ['-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
              '-DDSA_MMIO_CUSTOM', f'-DDSA_TILE_SIZE={args.size}', '-DDSA_PS_FRAME_COUNT=16',
              '-include', ROOT / 'verif/conv/cases/conv_driver/host_compat.h',
              '-I', nn / 'Include', '-I', ROOT / 'drivers']
    if args.pcr:
        cflags += ['-DDSA_PS_COMPRESS=1', '-DDSA_PS_FORCE_RAW=1']
    simulator_config = ROOT / 'verif/conv/npu/simulator.vlt'
    inputs = set(csrc + svsrc + [HERE / 'main.cpp', Path(__file__).resolve(), simulator_config,
                 ROOT / 'scripts/rtl/source_files.py', ROOT / 'veri/sim/build_paths.py'])
    inputs.update(input_files(svsrc, ROOT, [ROOT / 'include', npu / 'ps_compact']))
    for src in csrc:
        output = subprocess.check_output([str(x) for x in ['gcc', *cflags, '-MM', '-MT', 'deps', src]],
                                         cwd=out, env=environment, text=True)
        dependencies = shlex.split(output.replace('\\\n', ' ').split(':', 1)[1])
        inputs.update((out / name).resolve() for name in dependencies)
    hashes = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(inputs)}
    status = {
        'scope': 'Production NMSIS C and MMIO driver, actual AXI-Lite NPU top, production AXI RAM.',
        'reference': 'Repository NMSIS scalar kernels compiled with accelerator dispatch disabled.',
        'size': args.size, 'pe_count': args.pe_count, 'enabled': not args.disabled, 'pcr': args.pcr,
        'bus_width': args.bus_width, 'bank_bytes': args.bank_bytes, 'bank_count': args.bank_count,
        'cache_bytes': args.cache_bytes, 'ps_force_raw': bool(args.pcr),
        'implementation_target': args.target,
        'shared_data_bytes': args.bank_bytes * args.bank_count if args.pcr else 0,
        'verilator': subprocess.check_output([args.verilator, '--version'], cwd=out, env=environment, text=True).strip(),
        'source_sha256': hashes, 'runs': [],
    }
    manifest = resolve_build_directory(build / 'manifest.json')
    binary = resolve_build_directory(build / 'obj/Vvector_engine_cosim_top')
    if args.skip_build:
        previous = json.loads(manifest.read_text())
        for key in ['source_sha256', 'size', 'pe_count', 'enabled', 'pcr',
                    'bus_width', 'bank_bytes', 'bank_count', 'cache_bytes', 'ps_force_raw',
                    'implementation_target']:
            if previous[key] != status[key]:
                raise RuntimeError(f'Build inputs changed: {key}')
        status['build'] = previous['build']
        if (not binary.is_file() or
                hashlib.sha256(binary.read_bytes()).hexdigest() != previous['build'].get('binary_sha256')):
            raise RuntimeError('Executable differs from the recorded build')
    else:
        objects = []
        for index, src in enumerate(csrc):
            obj = build / f'c{index}.o'
            if run(['gcc', *cflags, '-c', src, '-o', obj], out / f'c{index}.log'):
                return 1
            objects.append(obj)
        for index, (src, original, replacement) in enumerate(references):
            obj = build / f'reference{index}.o'
            cmd = ['gcc', *cflags, '-DDSA_NN_VECTOR_ENABLE=0',
                   f'-D{original}={replacement}', '-c', src, '-o', obj]
            if run(cmd, out / f'reference{index}.log'):
                return 1
            objects.append(obj)
        library = build / 'libdriver.a'
        if run(['ar', 'rcs', library, *objects], out / 'archive.log'):
            return 1
        cppflags = (f'-std=c++17 -O1 -D__GNUC_PYTHON__ -DDSA_MMIO_CUSTOM '
                    f'-DDSA_TILE_SIZE={args.size} -DDSA_PS_FRAME_COUNT=16 -DDW_TEST_PE_COUNT={args.pe_count} '
                    f'-DDW_TEST_BUS_BYTES={args.bus_width // 8} '
                    f'-DDW_TEST_BANK_BYTES={args.bank_bytes} -DDW_TEST_BANK_COUNT={args.bank_count} '
                    f'-I{nn / "Include"} -I{ROOT / "drivers"}')
        if args.pcr:
            cppflags += ' -DDSA_PS_COMPRESS=1 -DDSA_PS_FORCE_RAW=1'
        command = [args.verilator, '--cc', '--exe', '--assert',
                   '--output-groups', '0', '--output-split', '12000',
                   '--top-module', 'vector_engine_cosim_top', '-Wno-fatal', f'-I{npu / "ps_compact"}', f'-I{ROOT / "include"}',
                   f'-GSIZE={args.size}', f'-GVECTOR_PE_COUNT={args.pe_count}',
                   f'-GBUS_WIDTH={args.bus_width}', f'-GSHARED_BANK_BYTES={args.bank_bytes}',
                   f'-GSHARED_BANK_COUNT={args.bank_count}', f'-GIM2COL_CACHE_BYTES={args.cache_bytes}',
                   f'-GENABLE_VECTOR_ENGINE={int(not args.disabled)}',
                   '--Mdir', build / 'obj', '-j', args.jobs, '-CFLAGS', cppflags,
                   '-MAKEFLAGS', 'OPT_FAST=-O1 OPT_SLOW=-O0',
                   simulator_config, *svsrc, HERE / 'main.cpp', library]
        if args.pcr:
            command += ['-DGEMPACT_PS_COMPRESS=1', '-DGEMMORA_PS_POOL_BYTES=12288',
                        '-DGEMMORA_PS_FORCE_RAW=1']
        if args.target == 'asic':
            # ASIC 分支选择作用于生产 RTL，测试外存保留运行期延迟配置。
            command += ['-DASIC_SYNTHESIS']
        rc = run(command, out / 'compile.log')
        compile_command = ['make', '-C', build / 'obj', '-f', 'Vvector_engine_cosim_top.mk',
                           '-j', args.jobs, 'OPT_FAST=-O1', 'OPT_SLOW=-O0',
                           'VK_PCH_I_FAST=', 'VK_PCH_I_SLOW=', 'CFG_CXXFLAGS_PCH=-E']
        if rc == 0:
            rc = run(compile_command, out / 'make.log')
        text = (out / 'compile.log').read_text()
        if (out / 'make.log').exists():
            text += (out / 'make.log').read_text()
        after = {name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest() for name in hashes}
        unchanged = after == hashes
        status['build'] = {
            'returncode': rc, 'sources_unchanged_during_build': unchanged,
            'command': [str(x) for x in command],
            'compile_command': [str(x) for x in compile_command],
            'warnings': {name: text.count('%Warning-' + name + ':')
                         for name in sorted(set(re.findall(r'%Warning-([^:]+):', text)))},
        }
        if rc == 0:
            status['build']['binary_sha256'] = hashlib.sha256(binary.read_bytes()).hexdigest()
        (out / 'summary.json').write_text(json.dumps(status, indent=2) + '\n')
        if rc or not unchanged:
            if not unchanged:
                print('Source files changed during build; rebuild using the completed source.', flush=True)
            return 1
        manifest.write_text(json.dumps(status, indent=2) + '\n')
    for name, flags in [
        ('fixed', ['+DDR_RAND_LAT=0']),
        ('random', ['+DDR_RAND_LAT=1', '+DDR_CMD_MAX_LAT=3', '+DDR_W_MAX_LAT=3', '+DDR_RSP_MAX_LAT=3']),
    ]:
        if args.disabled:
            flags += ['+DW_DISABLED']
        if args.pcr:
            flags += ['+PS_COMPRESS']
        rc = run([binary, *flags], out / f'{name}.log', timeout=300)
        log = (out / f'{name}.log').read_text()
        random_latency_enabled = 'RAM random response latency enabled' in log
        matches = re.findall(r'^VECTOR_ENGINE_C_RTL_COSIM_PASS cases=(\d+) outputs=(\d+) hardware_commands=(\d+)$', log, re.MULTILINE)
        counts = tuple(map(int, matches[0])) if len(matches) == 1 else (0, 0, 0)
        minimum_cases = 1 if args.disabled else 104
        minimum_outputs = 1 if args.disabled else 44918
        passed = (rc == 0 and counts[0] >= minimum_cases and counts[1] >= minimum_outputs and
                  (args.disabled or counts[2] > 0) and
                  (name != 'random' or random_latency_enabled))
        mapping = [dict(re.findall(r'(\w+)=([^\s]+)', line))
                   for line in log.splitlines() if line.startswith('VECTOR_ENGINE_CONV_MAPPING_PASS ')]
        lines = [line for line in log.splitlines() if line.startswith('VECTOR_ENGINE_')]
        for line in lines:
            print(line, flush=True)
        status['runs'].append({'name': name, 'returncode': rc, 'passed': bool(passed),
                               'cases': counts[0], 'outputs': counts[1], 'hardware_commands': counts[2],
                               'random_latency_enabled': random_latency_enabled,
                               'single_input_dw_mapping': mapping, 'case_lines': lines})
        status['passed'] = len(status['runs']) == 2 and all(run['passed'] for run in status['runs'])
        (out / 'summary.json').write_text(json.dumps(status, indent=2) + '\n')
        if not passed:
            return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
