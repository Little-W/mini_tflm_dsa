#!/usr/bin/env python3
"""使用官方 FPGA 原语检查完整 DMA 的 BUS32 和 BUS64 事务行为。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--verilator', default='verilator')
    args = parser.parse_args()
    paths = runpy.run_path(str(ROOT / 'veri/sim/build_paths.py'))
    try:
        base = paths['resolve_build_directory'](args.out)
    except ValueError as error:
        parser.error(str(error))
    base.mkdir(parents=True, exist_ok=True)
    out = paths['resolve_build_directory'](tempfile.mkdtemp(prefix='run-', dir=base))
    env = paths['tool_environment'](out)
    print('OUTPUT_DIRECTORY', out, flush=True)
    import pyosys
    library = Path(pyosys.__file__).parent / 'share/xilinx/cells_sim.v'
    library_hash = digest(library)
    library_text = library.read_text()
    if digest(library) != library_hash:
        raise RuntimeError('FPGA仿真模型库在读取期间发生变化')
    names = ('LUT1', 'LUT6', 'LUT6_2', 'MUXF7', 'MUXF8', 'DSP48E1', 'FDRE', 'CARRY4')
    models = []
    for name in names:
        match = re.search(r'^module ' + name + r'\b.*?^endmodule', library_text, re.M | re.S)
        if match is None:
            raise RuntimeError('Cannot find primitive model: ' + name)
        models.append(re.sub(r'\bspecify\b.*?\bendspecify\b', '', match[0], flags=re.S))
    model = out / 'xilinx_primitives.sv'
    model.write_text('\n\n'.join(models) + '\n')
    executable = shutil.which(args.verilator)
    if executable is None:
        raise RuntimeError('Cannot locate Verilator: ' + args.verilator)
    executable = str(Path(executable).resolve())
    wrapper = out / 'verilator_xilinx'
    wrapper.write_text('#!' + sys.executable + '\nimport os, sys\n' +
                       'arguments = sys.argv[1:]\n' +
                       'command = ' + repr([executable, '-DSYNTHESIS=1', '-DXILINX_FPGA=1', str(model)]) +
                       ' + arguments\nos.execv(command[0], command)\n')
    wrapper.chmod(0o755)
    dependency_script = ROOT / 'scripts/rtl/source_files.py'
    dependency_tools = runpy.run_path(str(dependency_script))
    rtl = dependency_tools['with_dependencies']([ROOT / 'rtl/npu/dma/block/axi_block_dma_arbiter.sv'], ROOT)
    tracked = dependency_tools['input_files'](rtl, ROOT)
    sources = [ROOT / 'verif/dma/read_arbiter/run.py', ROOT / 'verif/dma/read_arbiter/arbiter_read_tb.sv', *tracked]
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in sources}
    required = ('rtl/npu/dma/block/axi_dual_block_dma.sv', 'rtl/npu/conv/axi_read/conv_axi_read_guard.sv',
                'rtl/npu/conv/axi_read/conv_axi_read_mux.sv')
    if any(name not in hashes for name in required):
        raise RuntimeError('DMA依赖清单缺少读取通路模块')
    verification_files = [Path(__file__).resolve(), dependency_script, ROOT / 'veri/sim/build_paths.py']
    verification_hashes = {str(path.relative_to(ROOT)): digest(path) for path in verification_files}
    model_hash, wrapper_hash = digest(model), digest(wrapper)
    report = {'source_sha256': hashes, 'primitive_library_sha256': library_hash,
              'primitive_models_sha256': model_hash, 'wrapper_sha256': wrapper_hash,
              'verification_source_sha256': verification_hashes, 'runs': [], 'passed': False}
    for bus in (32, 64):
        folder = out / ('bus' + str(bus))
        if folder.exists():
            raise RuntimeError('DMA测试输出目录已存在')
        command = [sys.executable, str(ROOT / 'verif/dma/read_arbiter/run.py'),
                   '--out', str(folder), '--verilator', str(wrapper), '--bus-width', str(bus)]
        run = subprocess.run(command, cwd=out, env=env, text=True, capture_output=True)
        (out / ('bus' + str(bus) + '.log')).write_text(run.stdout + run.stderr)
        if run.returncode:
            raise RuntimeError('DMA测试执行失败：' + str(out / ('bus' + str(bus) + '.log')))
        output_lines = [line.removeprefix('OUTPUT_DIRECTORY ') for line in run.stdout.splitlines()
                        if line.startswith('OUTPUT_DIRECTORY ')]
        if len(output_lines) != 1 or not Path(output_lines[0]).is_absolute():
            raise RuntimeError('DMA测试未报告唯一的本次输出目录')
        actual = paths['resolve_build_directory'](output_lines[0])
        if actual != folder or not actual.is_dir():
            raise RuntimeError('DMA测试输出目录与本次请求不一致')
        summary = actual / 'summary.json'
        data = json.loads(summary.read_text())
        if (data.get('passed') is not True or data.get('bus_width') != bus or
                not isinstance(data.get('cases'), int) or data['cases'] <= 0 or
                data.get('source_sha256') != hashes):
            raise RuntimeError('Verified read connection source differs')
        for name, value in data['source_sha256'].items():
            source = (ROOT / name).resolve()
            if not source.is_relative_to(ROOT) or not source.is_file() or digest(source) != value:
                raise RuntimeError('DMA测试源码摘要不符：' + name)
        binary = actual / 'obj/Varbiter_read_tb'
        if digest(binary) != data.get('binary_sha256') or data.get('run_command') != [str(binary)]:
            raise RuntimeError('DMA测试可执行文件摘要或运行命令不符')
        compile_command = data.get('compile_command')
        if (not isinstance(compile_command, list) or not compile_command or
                compile_command[0] != str(wrapper) or
                any(str(path) not in compile_command for path in rtl)):
            raise RuntimeError('DMA测试编译命令与依赖清单不符')
        if digest(library) != library_hash or digest(model) != model_hash or digest(wrapper) != wrapper_hash:
            raise RuntimeError('FPGA仿真模型或工具封装在测试期间发生变化')
        raw = [json.loads(line) for line in (actual / 'run.log').read_text().splitlines()
               if line.startswith('{"passed":')]
        if len(raw) != 1 or any(data.get(key) != value for key, value in raw[0].items()):
            raise RuntimeError('DMA测试日志与摘要不一致')
        data['summary_sha256'] = digest(summary)
        data['output_directory'] = str(actual)
        report['runs'].append(data)
        print(json.dumps({key: value for key, value in data.items()
                          if key not in ('source_sha256', 'compile_command', 'run_command')}), flush=True)
    if hashes != {str(path.relative_to(ROOT)): digest(path) for path in sources}:
        raise RuntimeError('Read connection source changed during verification')
    if verification_hashes != {str(path.relative_to(ROOT)): digest(path) for path in verification_files}:
        raise RuntimeError('测试入口或依赖解析脚本在测试期间发生变化')
    if digest(library) != library_hash or digest(model) != model_hash or digest(wrapper) != wrapper_hash:
        raise RuntimeError('FPGA仿真模型或工具封装在测试期间发生变化')
    report['passed'] = len(report['runs']) == 2 and all(row['passed'] for row in report['runs'])
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')


if __name__ == '__main__':
    main()
