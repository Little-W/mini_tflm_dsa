#!/usr/bin/env python3
"""比较行步长计算与完整输入加载器的参考实现和候选实现。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[4]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

EXPECTED_REFERENCE = 'c05c7c063a88ab941276513af9f6d427cf5990e462099b70a2dc1394a52f0024'
EXPECTED_CANDIDATE = 'cf7e4bee57e5def7a84fd02fe5d6208d8004017da35fab6db5c907b552e1bd7a'


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, directory, env, log_name):
    result = subprocess.run(list(map(str, command)), cwd=directory, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=1800)
    (directory/log_name).write_text(result.stdout)
    if result.returncode:
        raise RuntimeError(f'退出码 {result.returncode}: {directory/log_name}')
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--blocks', type=int, choices=(4,16,32,64), nargs='+', default=[4,16,32,64])
    args = parser.parse_args()
    if len(set(args.blocks)) != len(args.blocks): parser.error('缓存块数不能重复')
    out = resolve_build_directory(args.out)
    if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('输出目录必须是 build 下的空目录')
    exe = shutil.which(args.verilator)
    if not exe: parser.error('未找到 Verilator')
    exe = Path(exe).resolve()
    reference = ROOT/'rtl/npu/loaders/ia/ia_row_step_register.sv'
    candidate = HERE/'row_step_candidate.sv'
    if digest(reference) != EXPECTED_REFERENCE or digest(candidate) != EXPECTED_CANDIDATE:
        raise RuntimeError('参考或候选源码摘要与本测试要求不符')
    originals = [ROOT/'rtl/npu/loaders/ia/ia_loader.sv', ROOT/'rtl/npu/loaders/ia/ia_loader_ctrl.sv',
                 ROOT/'verif/ia/cases/ia_compact/loader_tb.sv']
    original_hashes = {path: digest(path) for path in originals}
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    generated = out/'loader_compare'
    execute([sys.executable, '-B', HERE/'prepare_loader_compare.py', '--out', generated], out, env, 'prepare.log')
    if any(digest(path) != checksum for path, checksum in original_hashes.items()):
        raise RuntimeError('生成对照模块期间原始源码发生变化')
    sources = [Path(line) for line in (generated/'sources.txt').read_text().splitlines()]
    cpp = ROOT/'verif/ia/cases/ia_compact/loader_test.cpp'
    inputs = list(dict.fromkeys([*sources, reference, candidate, cpp, exe, Path(__file__).resolve(),
                                HERE/'prepare_loader_compare.py', HERE/'tb_row_step_boundaries.sv',
                                HERE/'check_four_state_reasoning.py', ROOT/'scripts/rtl/source_files.py',
                                ROOT/'veri/sim/build_paths.py', *originals]))
    before = {str(path):digest(path) for path in inputs}
    (out/'inputs_sha256.json').write_text(json.dumps(before, indent=2)+'\n')
    boundary = out/'boundaries'; boundary.mkdir()
    execute([exe, '--binary', '--timing', '--assert', '-Wno-CASEOVERLAP', '--timescale', '1ns/1ps',
             '--top-module', 'tb_row_step_boundaries', '--Mdir', boundary/'obj', '-j', '1',
             reference, candidate, HERE/'tb_row_step_boundaries.sv'], boundary, env, 'compile.log')
    boundary_log = execute([boundary/'obj/Vtb_row_step_boundaries'], boundary, env, 'run.log')
    if 'ROW_BOUNDARIES_PASS cycles=200000 configs=12 comparisons=2400000' not in boundary_log:
        raise RuntimeError('参数边界测试缺少通过标志')
    reasoning = execute([sys.executable, '-B', HERE/'check_four_state_reasoning.py'], out, env, 'four_state_reasoning.log')
    if 'FOUR_STATE_DECODE_PASS' not in reasoning: raise RuntimeError('四态解码检查未通过')
    results = []
    for blocks in args.blocks:
        folder = out/f'blocks_{blocks}'; folder.mkdir()
        command = [exe, '--cc', '--exe', '--build', '--assert', '-j', '1', '-Wno-fatal',
                   '--output-split', '10000', '--top-module', 'ia_compact_loader_tb', f'-GCACHE_BLOCKS={blocks}',
                   '--Mdir', folder/'obj', '-CFLAGS', f'-std=c++17 -O1 -DTEST_CACHE_BLOCKS={blocks}',
                   *sources, cpp]
        compile_log = execute(command, folder, env, 'compile.log')
        if re.search(r'%Warning-(?:WIDTH|LATCH|UNOPTFLAT)', compile_log):
            raise RuntimeError(f'加载器编译出现宽度、锁存器或组合环告警：{folder}')
        data = execute([folder/'obj/Via_compact_loader_tb'], folder, env, 'run.log')
        result = json.loads(data.strip().splitlines()[-1])
        if result.get('passed') is not True: raise RuntimeError(f'加载器数值检查未通过：{folder}')
        results.append({'cache_blocks': blocks, **result})
    unchanged = all(path.is_file() and digest(path) == before[str(path)] for path in inputs)
    summary = {'passed': unchanged, 'inputs_unchanged': unchanged, 'output_ports_compared': 53,
               'parameter_cases': 12, 'parameter_comparisons': 2400000,
               'four_state_note': '解码模型枚举；未进行四态RTL仿真', 'loader_runs': results}
    (out/'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2)+'\n')
    print(json.dumps(summary, ensure_ascii=False), flush=True)
    return 0 if unchanged else 1


if __name__ == '__main__':
    raise SystemExit(main())
