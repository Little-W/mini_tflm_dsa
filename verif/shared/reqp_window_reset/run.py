#!/usr/bin/env python3
"""Run directed reset tests against the current window-cache RTL."""
import argparse
import os
from pathlib import Path
import re
import runpy
import shlex
import subprocess

ROOT = Path(__file__).resolve().parents[3]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--out", type=Path,
                    default=Path("build/verification/reqp_window_reset"),
                    help="New output directory under the project build directory")
args = parser.parse_args()
OUT = (ROOT / args.out).resolve()
if not OUT.is_relative_to((ROOT / "build").resolve()) or OUT == (ROOT / "build").resolve():
    parser.error("--out must be a directory inside build")
if OUT.exists() and any(OUT.iterdir()):
    parser.error("--out must be empty to preserve earlier test results")
OUT.mkdir(parents=True, exist_ok=True)
dependencies = runpy.run_path(str(ROOT / "scripts/rtl/source_files.py"))["with_dependencies"]
sources = dependencies([ROOT / "rtl/npu/dma/cache/conv_read_cache.sv"], ROOT)
modules = set()
for source in sources:
    modules.update(re.findall(r"\bmodule\s+(\w+)", source.read_text()))
for name in sorted(modules):
    observer = ROOT / "verif/shared/cases/monitors" / f"{name}_observer.sv"
    if observer.exists() and observer not in sources:
        sources.append(observer)
sources.extend([ROOT / "verif/conv/reuse/axi_counted_memory.sv", Path(__file__).with_name("tb.sv")])
env = os.environ.copy()
env["CCACHE_DIR"] = str(OUT / "ccache")
(OUT / "ccache").mkdir(exist_ok=True)

for sets, line_bytes in ((128, 16), (16, 128)):
    dest = OUT / f"sets{sets}_line{line_bytes}"
    dest.mkdir(exist_ok=True)
    command = ["verilator", "-O0", "--binary", "--timing", "--assert", "-DNPU_SIM_ASSERT",
               "-Wno-fatal", "--top-module", "tb_cache_pipeline", "-GBUS_WIDTH=64",
               "-GDEMAND_DEPTH=2", "-GCACHE_WAYS=2", f"-GCACHE_SETS={sets}",
               f"-GLINE_BYTES={line_bytes}", "-GREAD_WIDTH=32", "--Mdir", str(dest / "obj"),
               "-j", "1", "--output-split", "12000", "-CFLAGS", "-std=c++20 -O1",
               "-MAKEFLAGS", "OPT_FAST=-O1 OPT_SLOW=-O0 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E",
               *map(str, sources)]
    (dest / "command.txt").write_text(shlex.join(command) + "\n")
    with (dest / "compile.log").open("w") as log:
        subprocess.run(command, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    with (dest / "run.log").open("w") as log:
        subprocess.run([str(dest / "obj/Vtb_cache_pipeline")], cwd=ROOT,
                       stdout=log, stderr=subprocess.STDOUT, check=True)
    print(f"PASS sets={sets} line_bytes={line_bytes}: {dest / 'run.log'}", flush=True)
