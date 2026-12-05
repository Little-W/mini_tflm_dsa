#!/usr/bin/env python3
"""运行 AXI 线性 DMA 中止与恢复测试。"""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "veri" / "sim"))
from build_paths import resolve_build_directory, tool_environment
TARGETS = {
    "dma_abort": ("axi_linear_block_dma", "rtl/npu/dma/block/axi_linear_block_dma.sv"),
}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=TARGETS, help="选择 DMA 测试")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--reuse-build", action="store_true")
    parser.add_argument("--reuse-from", type=Path, help="已完成的构建目录")
    args = parser.parse_args()
    if args.reuse_build != (args.reuse_from is not None):
        parser.error("--reuse-build 和 --reuse-from 必须同时提供")
    if args.reuse_build and args.out is None:
        parser.error("复用构建时必须通过 --out 指定独立的输出目录")
    executable = shutil.which(args.verilator)
    if executable is None:
        parser.error(f"Verilator executable not found: {args.verilator}")
    args.verilator = str(Path(executable).resolve())
    base = resolve_build_directory(args.out or ROOT / "build" / "verification" / args.target)
    reuse = resolve_build_directory(args.reuse_from) if args.reuse_from is not None else None
    if reuse is not None:
        if base.is_relative_to(reuse) or reuse.is_relative_to(base):
            parser.error("输出目录和复用目录不能相同或互相包含")
        if not reuse.is_dir():
            parser.error(f"复用目录不存在：{reuse}")
    top, rtl = TARGETS[args.target]
    dependency_script = ROOT / "scripts/rtl/source_files.py"
    dependencies = runpy.run_path(str(dependency_script))
    rtl_sources = dependencies["with_dependencies"]([ROOT / rtl], ROOT)
    sources = [Path(__file__).resolve(), ROOT / "veri/sim/build_paths.py", dependency_script,
               *dependencies["input_files"](rtl_sources, ROOT),
               HERE / "main.cpp"]
    hashes = {str(p.relative_to(ROOT)): digest(p) for p in sources}
    old = None
    if reuse is not None:
        old_summary = (reuse / "summary.json").resolve()
        old_log = (reuse / "compile.log").resolve()
        old_binary = (reuse / "obj" / ("V" + top)).resolve()
        if any(not path.is_relative_to(reuse) or not path.is_file()
               for path in (old_summary, old_log, old_binary)):
            raise RuntimeError("复用目录缺少有效的摘要、编译日志或可执行文件")
        old = json.loads(old_summary.read_text())
        old_summary_sha256 = digest(old_summary)
        old_log_sha256 = digest(old_log)
        old_binary_sha256 = digest(old_binary)
        if (old.get("target") != args.target or old.get("passed") is not True or
                old.get("undefined_behavior_sanitizer") is not True or
                old.get("source_sha256") != hashes or old.get("binary_sha256") != old_binary_sha256):
            raise RuntimeError("保存的构建与当前源码或目标不一致")
        old_command = old.get("compile_command")
        if (not isinstance(old_command, list) or
                not any("-fsanitize=undefined" in str(item) for item in old_command)):
            raise RuntimeError("保存的编译命令缺少UBSan选项")
        units = [line for line in old_log.read_text().splitlines() if " -c " in line and " -o " in line]
        if (not units or old.get("sanitized_translation_units") != len(units) or
                old.get("compile_log_sha256") != old_log_sha256 or
                any("-fsanitize=undefined" not in line for line in units)):
            raise RuntimeError("保存的编译日志缺少完整的UBSan编译记录")
    try:
        base.mkdir(parents=True, exist_ok=False)
        out = base
    except FileExistsError:
        if not base.is_dir():
            parser.error(f"输出路径不是目录：{base}")
        out = resolve_build_directory(tempfile.mkdtemp(prefix="run-", dir=base))
    env = tool_environment(out)
    print("OUTPUT_DIRECTORY", out, flush=True)
    version = subprocess.check_output([args.verilator, "--version"], cwd=out, env=env, text=True).strip()
    tool_sha256 = digest(Path(args.verilator))
    if old is not None and (old.get("verilator_version") != version or
                            old.get("verilator_sha256") != tool_sha256):
        raise RuntimeError("复用构建的Verilator与当前工具不一致")
    rules = out / "compile_rules.mk"
    if old is None:
        rules.write_text("""%.o: %.cpp
\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_FAST) -c -o $@ $<
$(VK_OBJS_FAST): %.o: %.cpp
\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_FAST) -c -o $@ $<
$(VK_OBJS_SLOW): %.o: %.cpp
\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_SLOW) -c -o $@ $<
$(VK_GLOBAL_OBJS): %.o: %.cpp
\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_GLOBAL) -c -o $@ $<
""")
    command = [args.verilator, "--cc", "--exe", "--build", "--assert", "-j", "1",
               "--top-module", top, "--Mdir", str(out / "obj"), "-Wno-fatal",
               "--output-groups", "0", "--output-split", "10000",
               "-CFLAGS", "-std=c++20 -O1 -fsanitize=undefined -fno-sanitize-recover=all",
               "-LDFLAGS", "-fsanitize=undefined",
               "-MAKEFLAGS", f"-B OPT_FAST=-O1 OPT_SLOW=-O0 OPT_GLOBAL=-O0 VM_DEFAULT_RULES=0 -f {rules}",
               *(str(path) for path in rtl_sources), str(sources[-1])]
    binary = out / "obj" / ("V" + top)
    if old is not None:
        binary.parent.mkdir(parents=True, exist_ok=False)
        shutil.copy2(old_binary, binary)
        shutil.copyfile(old_log, out / "compile.log")
        if (digest(binary) != old_binary_sha256 or digest(out / "compile.log") != old_log_sha256 or
                digest(old_binary) != old_binary_sha256 or digest(old_log) != old_log_sha256 or
                digest(old_summary) != old_summary_sha256):
            raise RuntimeError("复用构建在复制期间发生变化")
        command = old["compile_command"]
    else:
        with (out / "compile.log").open("w") as log:
            result = subprocess.run(command, cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT)
        if result.returncode:
            raise RuntimeError(f"RTL compilation failed: {out / 'compile.log'}")
    binary_sha256 = digest(binary)
    result = subprocess.run([str(binary)], cwd=out, env=env, text=True, capture_output=True)
    (out / "run.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stderr)
    report = json.loads(result.stdout.strip().splitlines()[-1])
    if (not report["passed"] or digest(binary) != binary_sha256 or
            digest(Path(args.verilator)) != tool_sha256 or
            any(digest(ROOT / p) != value for p, value in hashes.items())):
        raise RuntimeError("Unit validation failed or sources changed")
    units = [line for line in (out / "compile.log").read_text().splitlines() if " -c " in line and " -o " in line]
    if not units or any("-fsanitize=undefined" not in line for line in units):
        raise RuntimeError("All translation units must enable UBSan")
    report.update(target=args.target, source_sha256=hashes, binary_sha256=binary_sha256,
                  compile_command=command, run_command=[str(binary)], undefined_behavior_sanitizer=True,
                  sanitized_translation_units=len(units), compile_log_sha256=digest(out / "compile.log"),
                  verilator_version=version, verilator_sha256=tool_sha256)
    if old is not None:
        report.update(reuse_from=str(reuse), reuse_summary_sha256=old_summary_sha256,
                      reuse_compile_log_sha256=old_log_sha256, reuse_binary_sha256=old_binary_sha256)
    (out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({k: v for k, v in report.items() if k not in ("source_sha256", "compile_command")}))


if __name__ == "__main__":
    main()
