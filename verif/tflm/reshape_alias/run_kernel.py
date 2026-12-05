#!/usr/bin/env python3
"""使用上游 RESHAPE 用例和地址检查器验证准备、复制及形状处理。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

TFLM_PATH = Path("drivers/tflm/tflm/tflite-micro")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "build/verification/tflm/reshape_alias/kernel")
    parser.add_argument("--implementation-root", type=Path, default=ROOT,
                        help="待验证的独立实现目录，默认使用当前仓库")
    args = parser.parse_args()
    try:
        output_root = resolve_build_directory(args.out)
    except ValueError as error:
        parser.error(str(error))
    compiler = shutil.which('g++')
    if compiler is None:
        parser.error('C++ compiler not found: g++')
    compiler = str(Path(compiler).resolve())
    output_root.mkdir(parents=True, exist_ok=True)
    out = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=output_root))
    environment = tool_environment(out)
    run_environment = {**environment, 'ASAN_OPTIONS': 'detect_leaks=0'}
    binary = resolve_build_directory(out / 'reshape_kernel')
    print(f'输出目录：{out}', flush=True)
    implementation = args.implementation_root.resolve() / TFLM_PATH
    tflm = ROOT / TFLM_PATH
    micro = tflm / "tensorflow/lite/micro"
    sources = [implementation / "tensorflow/lite/micro/kernels/reshape.cc"]
    sources += [micro / name for name in (
        "kernels/reshape_test.cc", "kernels/reshape_common.cc",
        "kernels/kernel_runner.cc", "kernels/kernel_util.cc",
        "micro_allocator.cc", "micro_allocation_info.cc", "memory_helpers.cc",
        "flatbuffer_utils.cc", "micro_context.cc", "micro_utils.cc",
        "fake_micro_context.cc", "mock_micro_graph.cc", "test_helpers.cc", "system_setup.cc",
        "micro_log.cc", "debug_log.cc", "tflite_bridge/micro_error_reporter.cc",
        "arena_allocator/single_arena_buffer_allocator.cc",
        "arena_allocator/persistent_arena_buffer_allocator.cc",
        "arena_allocator/non_persistent_arena_buffer_allocator.cc",
        "memory_planner/greedy_memory_planner.cc",
        "memory_planner/linear_memory_planner.cc",
        "tflite_bridge/flatbuffer_conversions_bridge.cc",
    )]
    sources += [tflm / name for name in (
        "tensorflow/lite/core/api/flatbuffer_conversions.cc",
        "tensorflow/lite/core/c/common.cc",
        "tensorflow/lite/kernels/kernel_util.cc",
        "tensorflow/compiler/mlir/lite/schema/schema_utils.cc",
    )]
    downloads = micro / "tools/make/downloads"
    command = [compiler, "-std=c++17", "-O0", "-g", "-fno-exceptions",
               "-Wall", "-Wextra", "-Wno-unused-parameter",
               "-ffunction-sections", "-fdata-sections",
               "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
               "-DTF_LITE_STATIC_MEMORY", "-DTF_LITE_DISABLE_X86_NEON",
               "-I", str(tflm), "-I", str(downloads / "flatbuffers/include"),
               "-I", str(downloads / "gemmlowp"),
               *map(str, sources), "-Wl,--gc-sections", "-o", str(binary)]
    tracked = sources + [Path(__file__).resolve(), ROOT / 'veri/sim/build_paths.py']
    hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    build = subprocess.run(command, cwd=out, env=environment, text=True, capture_output=True)
    with (out / "build.log").open('x') as stream:
        stream.write("COMMAND: " + " ".join(command) + "\n" + build.stdout + build.stderr)
    if build.returncode:
        print(build.stdout + build.stderr)
        return build.returncode
    run = subprocess.run([str(binary)], cwd=out, text=True,
                          capture_output=True, timeout=60,
                          env=run_environment)
    with (out / "run.log").open('x') as stream:
        stream.write(run.stdout + run.stderr)
    passed = run.returncode == 0 and "ALL TESTS PASSED" in run.stdout + run.stderr
    unchanged = hashes == {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    result = dict(passed=passed and unchanged, source_sha256=hashes,
                   sources_unchanged=unchanged, build_command=command,
                   output_directory=str(out), executable=str(binary),
                   executable_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                  result=(run.stdout + run.stderr).strip())
    with (out / "summary.json").open('x') as stream:
        stream.write(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(run.stdout + run.stderr, end="")
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
