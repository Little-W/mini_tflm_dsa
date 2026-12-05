#!/usr/bin/env python3
"""使用生产TFLM分配器验证RESHAPE张量共享存储。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

TFLM = ROOT / "drivers/tflm/tflm/tflite-micro"
MICRO = TFLM / "tensorflow/lite/micro"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "build/verification/tflm/reshape_alias/allocator")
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
    print(f'输出目录：{out}', flush=True)
    binary = resolve_build_directory(out / 'test_alias')
    sources = [HERE / "test_alias.cc"]
    sources += [MICRO / name for name in (
        "micro_allocator.cc", "micro_allocation_info.cc", "memory_helpers.cc",
        "flatbuffer_utils.cc", "micro_log.cc",
        "debug_log.cc", "tflite_bridge/micro_error_reporter.cc",
        "arena_allocator/single_arena_buffer_allocator.cc",
        "arena_allocator/persistent_arena_buffer_allocator.cc",
        "arena_allocator/non_persistent_arena_buffer_allocator.cc",
        "memory_planner/greedy_memory_planner.cc",
        "memory_planner/linear_memory_planner.cc",
        "tflite_bridge/flatbuffer_conversions_bridge.cc",
    )]
    sources += [TFLM / "tensorflow/lite/core/api/flatbuffer_conversions.cc",
                TFLM / "tensorflow/lite/core/c/common.cc",
                TFLM / "tensorflow/compiler/mlir/lite/schema/schema_utils.cc"]
    downloads = MICRO / "tools/make/downloads"
    command = [compiler, "-std=c++17", "-O1", "-g", "-fno-exceptions", "-Wall", "-Wextra",
               "-Wno-unused-parameter", "-ffunction-sections", "-fdata-sections",
               "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
               "-DTF_LITE_STATIC_MEMORY", "-DTF_LITE_DISABLE_X86_NEON",
               "-DTF_LITE_STRIP_ERROR_STRINGS", "-I", str(TFLM),
               "-I", str(downloads / "flatbuffers/include"),
               "-I", str(downloads / "gemmlowp"),
               *map(str, sources), "-Wl,--gc-sections", "-o", str(binary)]
    tracked = sources + [MICRO / "micro_allocation_info.h", Path(__file__).resolve(),
                         ROOT / 'veri/sim/build_paths.py']
    before = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
              for p in tracked}
    build = subprocess.run(command, cwd=out, env=environment, text=True, capture_output=True)
    with (out / "build.log").open('x') as stream:
        stream.write("COMMAND: " + " ".join(command) + "\n" + build.stdout + build.stderr)
    if build.returncode:
        print(build.stdout + build.stderr)
        return build.returncode
    result = subprocess.run([str(binary)], cwd=out, text=True,
                            capture_output=True, timeout=60,
                            env=run_environment)
    with (out / "run.log").open('x') as stream:
        stream.write(result.stdout + result.stderr)
    unchanged = before == {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                           for p in tracked}
    passed = result.returncode == 0 and "RESHAPE_ALIAS_PASS" in result.stdout and unchanged
    report = {"passed": passed, "build_command": command,
              "source_sha256": before, "sources_unchanged": unchanged,
              "output_directory": str(out), "executable": str(binary),
              "executable_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
              "verification": "Production allocator, ASan/UBSan, alias chains, branches, graph outputs, nonmonotonic tensor indices, repeated inference, immutable lifetimes, linear/offline/multiple-subgraph behavior, constants, variables, type/size differences and multiple producers",
              "result": result.stdout.strip()}
    with (out / "summary.json").open('x') as stream:
        stream.write(json.dumps(report, indent=2) + "\n")
    print(result.stdout + result.stderr, end="")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
