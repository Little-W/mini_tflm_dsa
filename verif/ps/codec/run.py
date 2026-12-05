#!/usr/bin/env python3
"""Compile and run the pipelined partial-sum codec RTL checks."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import time

repo = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(repo / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

def digest(path):
    value = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            value.update(block)
    return value.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=("codec",), default="codec")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--compiler", default="g++")
    parser.add_argument("--force-raw", action="store_true")
    parser.add_argument("--reuse-build", action="store_true")
    parser.add_argument("--reuse-from", type=Path)
    args = parser.parse_args()
    if args.reuse_build != (args.reuse_from is not None):
        parser.error('--reuse-build requires --reuse-from, and vice versa')
    test = repo / "verif/ps/support/ps_compression"
    if not test.is_dir():
        test = repo / "verif/ps/cases/ps_compression"
    out = resolve_build_directory(args.out)
    if out == (repo / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('--out must be an empty subdirectory of build')
    reuse = resolve_build_directory(args.reuse_from) if args.reuse_from is not None else None
    if reuse is not None and (not reuse.is_dir() or out.is_relative_to(reuse) or reuse.is_relative_to(out)):
        parser.error('--reuse-from must be an existing separate build directory')
    for name in ('verilator', 'compiler'):
        executable = shutil.which(getattr(args, name))
        if not executable:
            parser.error(f'{name} executable not found: {getattr(args, name)}')
        setattr(args, name, str(Path(executable).resolve()))
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    obj = out / "obj"
    if not args.reuse_build:
        obj.mkdir()
    top = "stream_" + args.target + "_tb"
    sources = [Path(__file__).resolve(), HERE / (top + ".sv"),
               HERE / ("stream_" + args.target + "_test.cpp"),
               test / "stream_test_vectors.hpp", test / "cpp_adaptive_codec.hpp",
               test / "cpp_row_codec.hpp", repo / "rtl/npu/ps_compact/ps_adaptive_encoder.sv", repo / "rtl/npu/ps_compact/ps_adaptive_decoder.sv"]
    before = {str(path.relative_to(repo)): digest(path) for path in sources}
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
              "-fsanitize=undefined -fno-sanitize-recover=all -I" + str(test))
    if args.force_raw:
        cflags += " -DFORCE_RAW=1"
    command = [args.verilator, "--cc", "--exe", "--build", "-j", "1", "--assert",
               "-Wno-fatal", "--top-module", top, "--Mdir", str(obj),
               "--output-groups", "0", "--output-split", "10000", "--output-split-cfuncs", "1000",
               "-CFLAGS", cflags, "-LDFLAGS", "-fsanitize=undefined",
               "-MAKEFLAGS", f"-B CXX={args.compiler} OPT_FAST=-O1 OPT_SLOW=-O0 OPT_GLOBAL=-O0 VM_DEFAULT_RULES=0 -f {rules}"]
    if args.force_raw:
        command.append("+define+GEMMORA_PS_FORCE_RAW")
    command.extend(str(path) for path in sources if path.suffix in (".sv", ".cpp"))
    binary = (reuse / 'obj' if reuse is not None else obj) / ("V" + top)
    started = time.monotonic()
    if not args.reuse_build:
        with (out / "compile.log").open("w") as log:
            result = subprocess.run(command, cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT)
        if result.returncode:
            raise RuntimeError(f"RTL build failed; see {out / 'compile.log'}")
    else:
        prior = json.loads((reuse / "summary.json").read_text())
        if not prior.get("passed") or prior.get("source_sha256") != before:
            raise RuntimeError("Stored build does not match the current sources")
        if prior.get("force_raw") != args.force_raw or prior.get("binary_sha256") != digest(binary):
            raise RuntimeError("Stored build configuration or executable differs")
        command = prior["compile_command"]
    translation_units = [line for line in ((reuse if reuse is not None else out) / "compile.log").read_text().splitlines()
                         if " -c " in line and " -o " in line]
    if not translation_units or any("-fsanitize=undefined" not in line or
                                    "-fno-sanitize-recover=all" not in line for line in translation_units):
        raise RuntimeError("Every compiled translation unit must enable UBSan")
    result = subprocess.run([str(binary)], cwd=out, env=env, text=True, capture_output=True)
    (out / "run.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f"RTL test failed: {result.stderr.strip()}")
    payload = json.loads(result.stdout.strip().splitlines()[-1])
    if not payload.get("passed"):
        raise RuntimeError("RTL test did not report success")
    after = {str(path.relative_to(repo)): digest(path) for path in sources}
    if before != after:
        raise RuntimeError("Source files changed during validation")
    payload.update(target=args.target, force_raw=args.force_raw, source_sha256=before,
                   binary_sha256=digest(binary), compile_command=command, run_command=[str(binary)],
                   undefined_behavior_sanitizer=True,
                   sanitized_translation_units=len(translation_units),
                   compiler_version=subprocess.check_output([args.compiler, "--version"], cwd=out, env=env, text=True).splitlines()[0],
                   verilator_version=subprocess.check_output([args.verilator, "--version"], cwd=out, env=env, text=True).strip(),
                   elapsed_seconds=time.monotonic()-started)
    (out / "summary.json").write_text(json.dumps(payload, indent=2) + "\n")
    print(json.dumps({key: value for key, value in payload.items()
                      if key not in ("source_sha256", "compile_command", "run_command")}))


if __name__ == "__main__":
    main()
