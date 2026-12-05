#!/usr/bin/env python3
"""在仓库 build 目录构建 Python RTL 后端及独立仿真程序。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "veri/sim"))
from build_paths import resolve_build_directory, tool_environment

DEFAULT_OUTPUT_ROOT = ROOT / "build/python_model"
sys.path.insert(0,str(ROOT))
from scripts.capacity.config import axi_data_width, selected_config
from scripts.rtl.source_files import input_files
from veri.python_model.diagnostics import run_verilator, clean_environment, MANIFEST as DIAGNOSTIC_MANIFEST

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def backend_sources():
    npu = ROOT / 'rtl/npu'
    packages = [npu/'conv/conv_im2col_pkg.sv', npu/'conv/vector_engine_pkg.sv']
    sources = packages + [path for path in sorted(npu.rglob('*.sv')) if path not in packages] + sorted(npu.rglob('*.v'))
    sources += [ROOT/'rtl/common/memory/pseudo_dual_port_ram.v', ROOT/'rtl/axi_top/s16_status_capture.sv',
                ROOT/'verif/support/models/ddr_axi_mem_model.sv',
                ROOT/'verif/top/cases/npu_top/tb_npu_top.sv', HERE/'cycle_probe.sv']
    selector = runpy.run_path(str(ROOT/'verif/monitors/support/sources.py'))['with_observers']
    sources = selector(sources, source_root=ROOT, observer_root=ROOT/'verif/monitors/support')
    required = {ROOT/'verif/monitors/support/ia_loader_ctrl_observer.sv', ROOT/'verif/monitors/support/vec_s8_to_fifo_observer.sv'}
    if not required.issubset(set(sources)):
        raise ValueError('Python backend requires IA loader and output FIFO observers')
    return sources


def backend_inputs(sources):
    tracked = input_files(sources, ROOT, [ROOT/'include', ROOT/'rtl/npu/ps_compact'])
    tracked += [Path(__file__).resolve(), ROOT/'verif/monitors/support/sources.py', ROOT/'scripts/rtl/source_files.py',
                ROOT/'veri/sim/build_paths.py', HERE/'diagnostics.py',
                ROOT/'verif/conv/frontend/tools/diagnostics.py']
    return sorted(set(tracked))


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--config", type=Path)
    ap.add_argument("--size", type=int)
    ap.add_argument("--cache", type=int)
    ap.add_argument("--ps", type=int)
    ap.add_argument("--bus-width", type=int, choices=(32,64))
    ap.add_argument("--shared-bank-bytes", type=int, choices=(2048,4096,8192))
    ap.add_argument("--shared-bank-count", type=int, choices=(0,6,7,8,9))
    ap.add_argument("--im2col-cache-bytes", type=int)
    ap.add_argument("--ia-compact-enable", type=int, choices=(0, 1))
    ap.add_argument("--verilator", default=os.environ.get("VERILATOR","verilator"))
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--cxx", default="g++-13" if shutil.which("g++-13") else "g++")
    ap.add_argument("--reference", action="store_true")
    ap.add_argument('--diagnostic-review', type=Path, default=DIAGNOSTIC_MANIFEST)
    ap.add_argument("--output-root", type=Path)
    ap.add_argument("--mem-words", type=int, default=131072)
    ap.add_argument("--ps-compress", action=argparse.BooleanOptionalAction, default=None)
    ap.add_argument("--ps-pool-bytes", type=int)
    ap.add_argument("--force-raw", action=argparse.BooleanOptionalAction, default=None)
    ap.add_argument("--print-config", action="store_true")
    args = ap.parse_args()
    output_root = resolve_build_directory(args.output_root or DEFAULT_OUTPUT_ROOT)
    selected=selected_config(args.config)
    args.bus_width=axi_data_width(args.bus_width,args.config)
    for field,key in (("size","SIZE"),("cache","IA_CACHE_BLOCKS"),("ps","PS_FRAME_COUNT"),
                      ("shared_bank_bytes","SHARED_BANK_BYTES"),("shared_bank_count","SHARED_BANK_COUNT"),
                      ("ps_pool_bytes","PS_POOL_BYTES"),("ps_compress","PCR_ENGINE"),("force_raw","PS_FORCE_RAW"),
                      ("im2col_cache_bytes","IM2COL_CACHE_BYTES"),("ia_compact_enable","IA_COMPACT_ENABLE")):
        if getattr(args,field) is None:
            setattr(args,field,selected[key])
    for value in [args.size, args.cache]:
        if value < 2 or value & (value-1):
            ap.error("size and cache must be powers of two >= 2")
    if args.ps < 1:
        ap.error("ps must be positive")
    if args.mem_words < 1 or args.jobs < 1:
        ap.error("memory words and compiler jobs must be positive")
    if args.size != 16 or not args.ps_compress:
        ap.error("matrix backend requires SIZE=16 and shared IA/PS storage (--ps-compress)")
    if args.ps_compress and (args.size != 16 or args.ps_pool_bytes < 64 or args.ps_pool_bytes % 64):
        ap.error("compressed PS requires SIZE=16 and a pool divisible by 64 bytes")
    if args.force_raw and not args.ps_compress:
        ap.error("force-raw requires ps-compress")
    if not 512 <= args.im2col_cache_bytes <= 65536 or args.im2col_cache_bytes & (args.im2col_cache_bytes-1):
        ap.error("im2col cache must be a power of two from 512 to 65536 bytes")
    shared_total=(args.shared_bank_count*args.shared_bank_bytes if args.shared_bank_count else
                  args.cache*args.size*args.size*2+args.ps_pool_bytes)
    shared_enabled=bool(args.ps_compress and args.size==16 and
        shared_total%args.shared_bank_bytes==0 and 6<=shared_total//args.shared_bank_bytes<=9)
    if not shared_enabled:
        ap.error("matrix backend requires 6 to 9 complete shared memory banks")
    effective_pool=shared_total-args.shared_bank_bytes if shared_enabled else args.ps_pool_bytes
    tag = (f"s{args.size}_c{args.cache}_p{args.ps}_axi{args.bus_width}"
           f"_b{args.shared_bank_bytes}n{args.shared_bank_count}_im2col{args.im2col_cache_bytes}_iac{args.ia_compact_enable}")
    if args.ps_compress:
        tag += f"_ps{effective_pool}_raw{int(args.force_raw)}"
    if args.mem_words != 131072:
        tag += f"_mem{args.mem_words}"
    parameters=dict(tag=tag,size=args.size,ia_cache_blocks=args.cache,ps_frame_count=args.ps,
        bus_width=args.bus_width,shared_bank_bytes=args.shared_bank_bytes,
        shared_bank_count=args.shared_bank_count,shared_enabled=shared_enabled,
        im2col_cache_bytes=args.im2col_cache_bytes,ia_compact_enable=args.ia_compact_enable,
        shared_physical_banks=shared_total//args.shared_bank_bytes if shared_enabled else 0,
        shared_total_bytes=shared_total if shared_enabled else 0,
        ps_compress=bool(args.ps_compress),ps_pool_bytes=effective_pool if args.ps_compress else 0,
        legacy_ps_pool_bytes=args.ps_pool_bytes,force_raw=bool(args.force_raw),mem_words=args.mem_words)
    if args.print_config:
        print(json.dumps(parameters,indent=2));return
    work = resolve_build_directory(output_root / "build" / tag)
    dest = resolve_build_directory(output_root / "backends" / tag)
    work.mkdir(parents=True, exist_ok=True)
    dest.mkdir(parents=True, exist_ok=True)
    npu = ROOT / "rtl/npu"
    sources = backend_sources()
    tracked = backend_inputs(sources)
    configuration_file = (args.config or ROOT/'config/npu.mk').resolve()
    if configuration_file.is_file():tracked.append(configuration_file)
    def source_key(path):
        return str(path.relative_to(ROOT)) if path.is_relative_to(ROOT) else str(path)
    before = {source_key(p): digest(p) for p in tracked}
    flags = [
        "--timing", "--assert", "-sv", "--top-module", "tb_npu_top", "-Wall", "-Wno-fatal",
        f"-I{npu / 'ps_compact'}", f"-I{ROOT / 'include'}",
        f"-DTB_SIZE={args.size}", f"-DTB_IA_CACHE_BLOCKS={args.cache}",
        f"-DTB_BUS_WIDTH={args.bus_width}",f"-DTB_SHARED_BANK_BYTES={args.shared_bank_bytes}",
        f"-DTB_SHARED_BANK_COUNT={args.shared_bank_count}",
        f"-DTB_IM2COL_CACHE_BYTES={args.im2col_cache_bytes}",
        f"-DTB_IA_COMPACT_ENABLE={args.ia_compact_enable}",
        f"-DTB_PS_FRAME_COUNT={args.ps}", "-DTB_AXI_READ_OUTSTANDING=4",
        "-DTB_DATA_WIDTH=16", "-DTB_WEIGHT_WIDTH=16",
        f"-DTB_MEM_WORDS={args.mem_words}",
    ]
    if args.ps_compress:
        flags += ["-DGEMPACT_PS_COMPRESS", f"-DGEMMORA_PS_POOL_BYTES={args.ps_pool_bytes}"]
    if args.force_raw:
        flags += ["-DGEMMORA_PS_FORCE_RAW"]
    rules = resolve_build_directory(work / "compile_rules.mk")
    rules.write_text("\n".join([
        "%.o: %.cpp", "\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_FAST) -c -o $@ $<",
        "$(VK_OBJS_FAST): %.o: %.cpp", "\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_FAST) -c -o $@ $<",
        "$(VK_OBJS_SLOW): %.o: %.cpp", "\t$(OBJCACHE) $(CXX) $(CXXFLAGS) $(CPPFLAGS) $(OPT_SLOW) -c -o $@ $<", ""]))
    env = tool_environment(work, clean_environment(dict(os.environ, CXX=args.cxx)))
    generation_diagnostics = run_verilator([args.verilator, "--cc", "--prefix", "VNpuPython",
                    "--Mdir", str(work), "--output-groups", "0", "--output-split", "10000",
                    "-CFLAGS", "-std=c++20 -fPIC -O1 --param ggc-min-expand=1 --param ggc-min-heapsize=1024",
                    *flags, *map(str, sources)], cwd=work, env=env, inputs=before,
                    top='tb_npu_top', testbench=ROOT/'verif/top/cases/npu_top/tb_npu_top.sv',
                    output_root=work, stage='backend_cc', review_manifest=args.diagnostic_review)
    subprocess.run(["make", "-C", str(work), "-f", "VNpuPython.mk",
                    f"-j{args.jobs}", "VNpuPython__ALL.a", f"CXX={args.cxx}",
                    "OPT_FAST=-O1", "OPT_SLOW=-O0", "VM_DEFAULT_RULES=0", "-f", str(rules)], cwd=work, env=env, check=True)
    text = subprocess.check_output([args.verilator, "-V"], cwd=work, env=env, text=True)
    verilator_roots = [
        line.split("=", 1)[1].strip() for line in text.splitlines()
        if line.strip().startswith("VERILATOR_ROOT") and line.split("=",1)[1].strip()
    ]
    inc = Path(verilator_roots[-1]) / "include"
    if not (inc/"verilated.h").is_file():
        raise RuntimeError(f"Verilator runtime headers are unavailable: {inc}")
    runtime = [inc / name for name in [
        "verilated.cpp", "verilated_dpi.cpp", "verilated_timing.cpp",
        "verilated_threads.cpp",
    ]]
    lib = resolve_build_directory(dest / "libnpu_model.so")
    subprocess.run([
        args.cxx, "-std=c++20", "-O2", "-fPIC", "-shared", "-pthread",
        "-static-libstdc++", "-static-libgcc", "-Wl,-Bsymbolic",
        "-I"+str(work), "-I"+str(inc), "-I"+str(inc/"vltstd"),
        str(HERE/"backend.cpp"), str(HERE/"capture.cpp"),
        *map(str,runtime), str(work/"VNpuPython__ALL.a"), "-o", str(lib),
    ], cwd=work, env=env, check=True)
    server = resolve_build_directory(dest / "rtl_server")
    subprocess.run([
        args.cxx, "-std=c++20", "-O2", "-static", "-pthread",
        f"-DMODEL_SIZE={args.size}",
        "-I"+str(work), "-I"+str(inc), "-I"+str(inc/"vltstd"),
        str(HERE/"backend.cpp"), str(HERE/"capture.cpp"), str(HERE/"server.cpp"),
        *map(str,runtime), str(work/"VNpuPython__ALL.a"), "-latomic",
        "-o", str(server),
    ], cwd=work, env=env, check=True)
    if args.reference:
        ref = resolve_build_directory(work / "reference")
        reference_diagnostics = run_verilator([
            args.verilator, "--cc", "--exe", "--main", "--Mdir", str(ref),
            "-CFLAGS", "-O2", "-LDFLAGS", "-static",
            "-MAKEFLAGS", f"CXX={args.cxx}",
            *flags, *map(str,sources), str(HERE/"capture.cpp"),
            "-o", "rtl_reference",
        ], cwd=work, env=env, inputs=before, top='tb_npu_top',
           testbench=ROOT/'verif/top/cases/npu_top/tb_npu_top.sv', output_root=work,
           stage='backend_reference', review_manifest=args.diagnostic_review)
        subprocess.run(['make', '-C', str(ref), '-f', 'Vtb_npu_top.mk', f'-j{args.jobs}',
                        'rtl_reference', f'CXX={args.cxx}'], cwd=work, env=env, check=True)
        shutil.copy2(ref/"rtl_reference", resolve_build_directory(dest/"rtl_reference"))
    for binary in [lib,server,dest/"rtl_reference"]:
        if binary.exists():
            subprocess.run(["strip","--strip-unneeded",str(binary)],cwd=work,env=env,check=True)
    manifest = {
        **parameters,"schema": 2, "configuration_abi": 2, "external_tiling_required": True,
        "read_outstanding": 4,"scalar_width":64,
        "data_width": 16, "weight_width": 16, "clock_period_ps": 10000,
        "engine": "shared GEMM array with WS, IS and INT16 operands",
        "verilator_version": subprocess.check_output([args.verilator,"--version"],cwd=work,env=env,text=True).strip(),
        "runtime_platform": "Linux x86_64",
        "compiler": subprocess.check_output([args.cxx,"--version"],cwd=work,env=env,text=True).splitlines()[0],
        "sources": before,
        'generation_diagnostics': generation_diagnostics,
        'reference_diagnostics': reference_diagnostics if args.reference else None,
        "adapter_sources": {p.name:digest(p) for p in [
            HERE/"capture.hpp",HERE/"capture.cpp",HERE/"backend.cpp",
            HERE/"server.cpp",HERE/"runtime.py",HERE/"build_backend.py"]},
        "library_sha256": digest(lib),
        "server_sha256": digest(server),
        "reference_sha256": digest(dest/"rtl_reference") if (dest/"rtl_reference").exists() else None,
    }
    if before != {source_key(p): digest(p) for p in tracked}:
        raise RuntimeError("RTL sources changed during backend compilation")
    resolve_build_directory(dest/"manifest.json").write_text(json.dumps(manifest,indent=2)+"\n")
    print(f"Built {dest}")

if __name__ == "__main__":
    main()
