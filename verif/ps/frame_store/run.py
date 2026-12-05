#!/usr/bin/env python3
"""Verify the addressable partial-sum store with real RTL RAM accesses."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import time


import sys
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'veri/sim'))
from verif.support.rtl_reference import read_current_source as read_rtl_text
from build_paths import resolve_build_directory, tool_environment

def digest(path):
    value = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            value.update(block)
    return value.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--compiler", default="g++")
    parser.add_argument("--force-raw", action="store_true")
    parser.add_argument("--reuse-build", action="store_true")
    parser.add_argument("--reuse-from", type=Path)
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[3]
    test = Path(__file__).resolve().parent
    codec_test = repo / "verif/ps/support/ps_compression"
    if not codec_test.is_dir():
        codec_test = repo / "verif/ps/cases/ps_compression"
    if args.reuse_build != (args.reuse_from is not None):
        parser.error('--reuse-build requires --reuse-from, and vice versa')
    out = resolve_build_directory(args.out)
    if out == (repo / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('--out must be an empty subdirectory of build')
    reuse = resolve_build_directory(args.reuse_from) if args.reuse_from is not None else None
    if reuse is not None and (not reuse.is_dir() or out.is_relative_to(reuse) or reuse.is_relative_to(out)):
        parser.error('--reuse-from must be an existing separate build directory')
    verilator = shutil.which(args.verilator)
    compiler = shutil.which(args.compiler)
    if not verilator or not compiler:
        parser.error('Verilator and C++ compiler executables are required')
    args.verilator = str(Path(verilator).resolve())
    args.compiler = str(Path(compiler).resolve())
    out.mkdir(parents=True, exist_ok=True)
    work = out / 'work'
    work.mkdir()
    env = tool_environment(out)
    obj = out / "obj"
    if not args.reuse_build:
        obj.mkdir()
    top = "frame_store_tb"
    sources = [Path(__file__).resolve(), test / "frame_store_tb.sv", test / "frame_store_test.cpp",
               codec_test / "stream_test_vectors.hpp", codec_test / "cpp_adaptive_codec.hpp", codec_test / "cpp_row_codec.hpp",
               repo / "rtl/npu/ps_compact/ps_adaptive_encoder.sv", repo / "rtl/npu/ps_compact/ps_adaptive_decoder.sv", repo / "rtl/npu/ps_compact/ps_frame_store.sv"]
    import runpy
    selector = repo / "verif/monitors/support/sources.py"
    if not selector.is_file(): selector = repo / "verif/shared/cases/monitors/sources.py"
    direct_store='ps_adaptive_encoder' not in read_rtl_text(repo/'rtl/npu/ps_compact/ps_frame_store.sv')
    if direct_store:
        top='raw_frame_store_tb'
        sources=[path for path in sources if path not in (test/'frame_store_tb.sv',test/'frame_store_test.cpp')]
        sources += [test/'raw_frame_store_tb.sv',test/'raw_frame_store_test.cpp']
    sources = runpy.run_path(str(selector))["with_observers"](sources)
    tracked = runpy.run_path(str(repo / 'scripts/rtl/source_files.py'))['input_files'](
        sources + [selector, repo/'verif/support/rtl_reference.py', repo/'scripts/rtl/source_files.py',
                   repo/'veri/sim/build_paths.py'], repo, [test, codec_test])
    before = {str(path.relative_to(repo)): digest(path) for path in tracked}
    rules = out / "compile_rules.mk"
    rules.write_text("""%.o: %.cpp
\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_FAST) -c -o $@ $<
$(VK_OBJS_FAST): %.o: %.cpp
\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_FAST) -c -o $@ $<
$(VK_OBJS_SLOW): %.o: %.cpp
\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_SLOW) -c -o $@ $<
$(VK_GLOBAL_OBJS): %.o: %.cpp
\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_GLOBAL) -c -o $@ $<
""")
    cflags = ("-std=c++20 -O1 "
              "-fsanitize=undefined -fno-sanitize-recover=all -I" + str(codec_test))
    if args.force_raw:
        cflags += " -DFORCE_RAW=1"
    command = [args.verilator, "--cc", "--exe", "--build", "-j", "1", "--assert", "-Wno-fatal",
               "--top-module", top, "--Mdir", str(obj), "--output-groups", "0", "--output-split", "10000",
               "--output-split-cfuncs", "1000", "-CFLAGS", cflags, "-LDFLAGS", "-fsanitize=undefined",
               "-MAKEFLAGS", f"-B CXX={args.compiler} OPT_FAST=-O1 OPT_SLOW=-O0 OPT_GLOBAL=-O0 VM_DEFAULT_RULES=0 -f {rules}"]
    if args.force_raw:
        command.append("+define+GEMMORA_PS_FORCE_RAW")
    command.extend(str(path) for path in sources if path.suffix in (".sv", ".v", ".cpp"))
    binary = (reuse / 'obj' if reuse is not None else obj) / ("V" + top)
    started = time.monotonic()
    if not args.reuse_build:
        with (out / "compile.log").open("w") as log:
            result = subprocess.run(command, cwd=work, env=env, stdout=log, stderr=subprocess.STDOUT)
        if result.returncode:
            raise RuntimeError(f"RTL build failed; see {out / 'compile.log'}")
    else:
        prior = json.loads(read_rtl_text(reuse / "summary.json"))
        if not prior.get("passed") or prior.get("source_sha256") != before:
            raise RuntimeError("Stored build does not match current sources")
        if prior.get("force_raw") != args.force_raw or prior.get("binary_sha256") != digest(binary):
            raise RuntimeError("Stored executable or configuration differs")
        command = prior["compile_command"]
        reuse_hashes = {path: digest(path) for path in (reuse/'summary.json', reuse/'compile.log', binary)}
        shutil.copyfile(reuse / 'compile.log', out / 'compile.log')
    translation_units = [line for line in read_rtl_text(out / "compile.log").splitlines()
                         if " -c " in line and " -o " in line]
    if not translation_units or any("-fsanitize=undefined" not in line or "-fno-sanitize-recover=all" not in line
                                    for line in translation_units):
        raise RuntimeError("Every C++ translation unit must enable UBSan")
    result = subprocess.run([str(binary)], cwd=work, env=env, text=True, capture_output=True)
    (out / "run.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f"RTL test failed: {result.stderr.strip()}")
    payload = json.loads(result.stdout.strip().splitlines()[-1])
    if not payload.get("passed"):
        raise RuntimeError("RTL test did not report success")
    after = {str(path.relative_to(repo)): digest(path) for path in tracked}
    if before != after:
        raise RuntimeError("Source files changed during validation")
    if reuse is not None and any(digest(path) != value for path, value in reuse_hashes.items()):
        raise RuntimeError('Reused build files changed during validation')
    payload.update(force_raw=args.force_raw, source_sha256=before, binary_sha256=digest(binary),
                   compile_command=command, run_command=[str(binary)], undefined_behavior_sanitizer=True,
                   sanitized_translation_units=len(translation_units),
                   parameters=dict(MAX_FRAME_ROWS=64 if direct_store else 47, FRAME_COUNT=16,
                                   POOL_BYTES=16384 if direct_store else 4096, DECODE_FIFO_ROWS=8),
                   storage_implementation="raw32" if direct_store else "compressed",
                   directory_bits_per_row=0 if direct_store else 29,
                   compiler_version=subprocess.check_output([args.compiler, "--version"], cwd=work, env=env, text=True).splitlines()[0],
                   verilator_version=subprocess.check_output([args.verilator, "--version"], cwd=work, env=env, text=True).strip(),
                   reuse_from=str(reuse) if reuse is not None else None,
                   elapsed_seconds=time.monotonic()-started)
    (out / "summary.json").write_text(json.dumps(payload, indent=2) + "\n")
    print(json.dumps({key: value for key, value in payload.items()
                      if key not in ("source_sha256", "compile_command", "run_command")}))


if __name__ == "__main__":
    main()
