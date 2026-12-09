#!/usr/bin/env python3
"""Compile and run the LCV-QZO-Int end-to-end system-level Verilator simulation."""
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
BUILD_ROOT = Path(os.environ.get("ZO_SIM_BUILD_ROOT", "/working_dir/c_fe995fc0097d5487/artifacts/zo_verif/sim_build"))
STAGE_DIR = BUILD_ROOT / "src_stage"
OBJ_DIR = BUILD_ROOT / "obj_dir"

def collect_from_flist():
    filelist = REPO_ROOT / "veri/flist/dut_axil.f"
    sources = []
    includes = []
    for line in filelist.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("//"):
            continue
        if line.startswith("+incdir+"):
            includes.append((filelist.parent / line.removeprefix("+incdir+")).resolve())
        else:
            sources.append((filelist.parent / line).resolve())
    sources.append((REPO_ROOT / "verif/conv/npu/axi_memory.sv").resolve())
    sources.append((REPO_ROOT / "verif/zo/tb_npu_zo_system.sv").resolve())
    return sources, includes

def stage_sources(sources, includes):
    STAGE_DIR.mkdir(parents=True, exist_ok=True)
    staged_includes = []
    for inc in includes:
        rel = inc.relative_to(REPO_ROOT)
        dst = STAGE_DIR / rel
        shutil.copytree(inc, dst, dirs_exist_ok=True)
        staged_includes.append(dst)

    # Strip Verilator 5.006 incompatible input port default values (e.g. `input wire foo = 1'b0`) in staging only
    pat_port_def = re.compile(
        r"(^\s*input\b[^;\n]*?)\s*(?<![<>=!])=(?!=)\s*(?:'\{[^}]+\}|[^,;\n]+?)(?=\s*(?:,|/\*|//|\)\s*;|$))",
        re.M,
    )
    staged_sources = []
    patched = 0
    for src in sources:
        rel = src.relative_to(REPO_ROOT)
        dst = STAGE_DIR / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        txt = src.read_text()
        new_txt = txt
        for _ in range(8):
            new_txt, n = pat_port_def.subn(r"\1", new_txt)
            if n == 0:
                break
            patched += n
        # Also handle multi-line input port default (ia_loader_ctrl.sv:125)
        new_txt, n2 = re.subn(r"(\bcache_row_index\s*\[[^\]]+\])\s*=\s*'\{[^}]+\}", r"\1", new_txt)
        patched += n2
        if not dst.exists() or dst.read_text() != new_txt:
            dst.write_text(new_txt)
        staged_sources.append(dst)

    vlt_dst = STAGE_DIR / "verif/conv/npu/simulator.vlt"
    vlt_dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(REPO_ROOT / "verif/conv/npu/simulator.vlt", vlt_dst)
    print(f"[STAGE] Staged {len(staged_sources)} files into {STAGE_DIR} (stripped {patched} input port defaults)", flush=True)
    return staged_sources, staged_includes, vlt_dst

def main():
    sources, includes = collect_from_flist()
    staged_sources, staged_includes, vlt_dst = stage_sources(sources, includes)

    cmd = [
        "verilator", "--binary", "--timing", "-sv", "-fno-dfg",
        "--top-module", "tb_npu_zo_system",
        "-Wno-fatal", "-Wno-PINMISSING", "-Wno-TIMESCALEMOD", "-Wno-UNOPTFLAT", "-Wno-BLKANDNBLK",
        "--output-split", "10000",
        "--output-split-cfuncs", "1000",
        *[f"-I{inc}" for inc in staged_includes],
        "--Mdir", str(OBJ_DIR),
        "-j", "4",
        "-CFLAGS", "-std=c++20 -O1 --param ggc-min-expand=10 --param ggc-min-heapsize=32768",
        str(vlt_dst),
        *[str(s) for s in staged_sources],
    ]

    print(f"[BUILD] Compiling {len(staged_sources)} files with Verilator...", flush=True)
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        print(res.stdout[:2000])
        print(res.stderr[-4000:], file=sys.stderr)
        sys.exit(res.returncode)
    print("[BUILD] Verilator compilation succeeded!", flush=True)

    sim_bin = OBJ_DIR / "Vtb_npu_zo_system"
    print("[RUN] Launching system-level simulation...", flush=True)
    run_res = subprocess.run([str(sim_bin), "+NO_RANDOM_WAIT"], text=True)
    sys.exit(run_res.returncode)

if __name__ == "__main__":
    main()
