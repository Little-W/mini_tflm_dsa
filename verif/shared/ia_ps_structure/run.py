#!/usr/bin/env python3
"""Check shared SRAM dimensions, synchronous ports, and frame-store memories."""
import argparse
import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
from verif.support.rtl_reference import read_current_source as read_rtl_text
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def value(parameters, name):
    result = parameters[name]
    return int(result, 2) if isinstance(result, str) else int(result)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--yosys", default="yosys")
    parser.add_argument("--backend", choices=('yosys', 'pyosys'), default='yosys')
    parser.add_argument("--worker", type=Path)
    parser.add_argument("--bank-bytes", type=int, nargs="+", choices=(2048,4096,8192), default=[2048,4096,8192])
    args = parser.parse_args()
    if args.worker is not None:
        script = resolve_build_directory(args.worker)
        from pyosys import libyosys
        libyosys.run_pass(script.read_text())
        return
    if args.out is None:
        parser.error('--out is required')
    root = ROOT
    if len(set(args.bank_bytes)) != len(args.bank_bytes):
        parser.error('--bank-bytes must not contain duplicates')
    executable = shutil.which(args.yosys) if args.backend == 'yosys' else sys.executable
    if not executable: parser.error(f'Yosys not found: {args.yosys}')
    args.yosys = str(Path(executable).resolve())
    try:
        base = resolve_build_directory(args.out)
        if base == (root/'build').resolve(): raise ValueError('输出不能为build根目录')
        try:
            base.mkdir(parents=True, exist_ok=False); out = base
        except FileExistsError:
            if not base.is_dir(): raise ValueError('输出路径不是目录')
            out = resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base))
    except ValueError as error:
        parser.error(str(error))
    environment = tool_environment(out)
    os.environ.update(environment)
    print('OUTPUT_DIRECTORY',out,flush=True)
    sources = [Path(__file__).resolve(), root / "rtl/npu/buffers/ia_ps_shared_ram.sv",
               root / "rtl/npu/ps_compact/ps_frame_store.sv", root / "rtl/npu/ps_compact/ps_adaptive_encoder.sv", root / "rtl/npu/ps_compact/ps_adaptive_decoder.sv",
                root / "rtl/npu/loaders/ia/ia_loader_cache_mgr.sv", root / "rtl/common/memory/pseudo_dual_port_ram.v",
                root / "rtl/common/memory/regfile.v", root / "rtl/common/arithmetic/parallel_prefix_add.sv"]
    import runpy
    dependency_reader = runpy.run_path(str(root / "scripts/rtl/source_files.py"))
    sources = dependency_reader["with_dependencies"](sources, root)
    tracked = dependency_reader['input_files'](sources, root, [root/'include',root/'rtl/npu/ps_compact'])
    tracked += [root/'scripts/rtl/source_files.py',root/'scripts/fpga/open_fpga_synth.py',
                 root/'verif/support/rtl_reference.py',root/'veri/sim/build_paths.py']
    tracked = list(dict.fromkeys(tracked))
    before = {str(path.relative_to(root)): digest(path) for path in tracked}
    import pyosys
    from pyosys import libyosys
    sys.path.insert(0, str(root / "scripts/fpga"))
    from open_fpga_synth import primitive_models
    libraries = [Path(pyosys.__file__).parent / 'share/xilinx' / name
                 for name in ('cells_sim.v', 'cells_xtra.v')]
    external_inputs = [*libraries, Path(args.yosys)]
    if args.backend == 'pyosys':
        external_inputs.append(Path(libyosys.__file__))
    external_hashes = {str(path): digest(path) for path in external_inputs}
    primitive_options, primitive_manifest = primitive_models(
        out, [str(path) for path in sources if path.suffix in (".v", ".sv")],
        Path(pyosys.__file__).parent / "share/xilinx")
    profiles = []
    for bank_bytes in args.bank_bytes:
        for banks in (6, 7, 8, 9):
            for kind in (("shared", "store", "ia") if banks == 7 else ("shared", "store")):
                name = f"{kind}_{bank_bytes}_bytes_{banks}_banks"
                json_path = out / f"{name}.json"
                if kind == "shared":
                    read = ("read_slang --top ia_ps_shared_ram -D SYNTHESIS "
                            f"-GBANK_BYTES={bank_bytes} -GTOTAL_BYTES={banks * bank_bytes} rtl/npu/buffers/ia_ps_shared_ram.sv")
                elif kind == "store":
                    read = ("read_slang --top ps_frame_store -D SYNTHESIS -GEXTERNAL_RAM=1 "
                            f"-GPOOL_BYTES={(banks-1)*bank_bytes} -GBANK_BYTES={bank_bytes} "
                            f"-GMAX_FRAME_ROWS={bank_bytes//8} -GDIRECTORY_ROWS=1024 "
                            f"-GRAM_ADDR_BITS={(banks*(bank_bytes//16)-1).bit_length()} "
                            "rtl/npu/ps_compact/ps_frame_store.sv rtl/npu/ps_compact/ps_adaptive_encoder.sv rtl/npu/ps_compact/ps_adaptive_decoder.sv")
                else:
                    read = ("read_slang --top ia_loader_cache_mgr -D SYNTHESIS "
                            f"-GDATA_WIDTH=16 -GSIZE=16 -GCACHE_BLOCKS={bank_bytes//128} "
                            f"-GRAM_WORD_ADDR_WIDTH={(banks*(bank_bytes//16)-1).bit_length()} "
                              "rtl/npu/loaders/ia/ia_loader_cache_mgr.sv rtl/common/memory/pseudo_dual_port_ram.v")
                script = out / f"{name}.ys"
                import shlex
                tokens = shlex.split(read)
                rtl_names = [item for item in tokens if item.endswith((".v", ".sv"))]
                dependency_paths = dependency_reader["with_dependencies"]([root / name for name in rtl_names], root)
                read = shlex.join([item for item in tokens if item not in rtl_names] + list(map(str, dependency_paths)))
                read = read.replace("read_slang ", "read_slang " + primitive_options + " ", 1)
                memory_passes = "\nopt\nmemory_dff\n" + ("" if kind == "ia" else "memory_share\nopt_clean\n")
                script.write_text(read + memory_passes + "memory_collect\nopt_clean\n"
                                  f"check -assert\nstat\nwrite_json {shlex.quote(str(json_path))}\n")
                command = ([args.yosys, "-Q", "-T", "-s", str(script)] if args.backend == 'yosys'
                           else [args.yosys, '-B', str(Path(__file__).resolve()), '--worker', str(script)])
                with (out / f"{name}.log").open("w") as log:
                    result = subprocess.run(command, cwd=out, env=environment, stdout=log, stderr=subprocess.STDOUT)
                if result.returncode:
                    raise RuntimeError(f"Structural synthesis failed: {name}")
                design = json.loads(read_rtl_text(json_path))
                cells = [(module_name + "." + cell_name, cell)
                         for module_name, module in design["modules"].items()
                         for cell_name, cell in module.get("cells", {}).items()]
                latches = [cell_name for cell_name, cell in cells if "latch" in cell["type"].lower()]
                if latches:
                    raise RuntimeError(f"Latches found: {latches}")
                memories = []
                for cell_name, cell in cells:
                    if cell["type"] != "$mem_v2":
                        continue
                    p = cell["parameters"]
                    memories.append(dict(name=cell_name, **{key.lower(): value(p, key) for key in
                        ("WIDTH", "SIZE", "RD_PORTS", "WR_PORTS", "RD_CLK_ENABLE", "WR_CLK_ENABLE")}))
                if kind == "shared":
                    if len(memories) != banks or any(
                        (m["width"], m["size"], m["rd_ports"], m["wr_ports"],
                         m["rd_clk_enable"], m["wr_clk_enable"]) != (128, bank_bytes//16, 1, 1, 1, 1)
                        for m in memories):
                        raise RuntimeError(f"Shared memory geometry or synchronous ports differ: {name}")
                elif kind == "store":
                    decoded = [m for m in memories if m["name"].endswith(".u_decoded.mem")]
                    if len(decoded) != 1 or any(decoded[0][key] != expected for key, expected in
                        dict(width=512, size=8, rd_ports=1, wr_ports=1, rd_clk_enable=1, wr_clk_enable=1).items()):
                        raise RuntimeError(f"Decoded FIFO dimensions or timing differ: {name}")
                    if len(memories) != 1:
                        raise RuntimeError(f"External frame storage contains an unexpected memory: {name}")
                else:
                    expected_control = {
                        'ia_loader_cache_mgr.rd_addr_pipe': ((bank_bytes//4-1).bit_length(), 16, 1, 32, 0, 0xffffffff),
                        'ia_loader_cache_mgr.rd_en_pipe': (1, 16, 1, 32, 0, 0xffffffff),
                        'ia_loader_cache_mgr.read_metadata_q': (23, 3, 3, 13, 0, 0x1fff),
                        'ia_loader_cache_mgr.slot_written_cols': (5, bank_bytes//64, 1, 1, 1, 1),
                    }
                    if len(memories) != len(expected_control):
                        raise RuntimeError(f'External IA control memory count differs: {memories}')
                    found_control = set()
                    for memory in memories:
                        control_name = memory['name']
                        geometry = tuple(memory[key] for key in ('width', 'size', 'rd_ports', 'wr_ports',
                                                                  'rd_clk_enable', 'wr_clk_enable'))
                        if control_name in found_control or expected_control.get(control_name) != geometry:
                            raise RuntimeError(f'External IA control memory differs: {memory}')
                        found_control.add(control_name)
                    if found_control != set(expected_control):
                        raise RuntimeError('External IA control registers differ')
                profiles.append(dict(name=name, total_data_bytes=banks*bank_bytes, bank_bytes=bank_bytes, passed=True,
                                     memories=memories, latches=0, command=command,
                                     cell_count=len(cells), script_sha256=digest(script),
                                     netlist_sha256=digest(json_path)))
    proof_cases = 0
    for banks in range(2, 9):
        for cap in range(2, min(banks, 4)+1):
            lead = (banks+cap-1)//cap
            for length in range(1, max(args.bank_bytes)//8+1):
                budget = (cap*length+banks-1)//banks
                for committed in range(1, length+1):
                    released = min(length, committed+lead)
                    remaining_old = (cap*(length-released)+banks-1)//banks
                    new_prefix = (cap*committed+banks-1)//banks
                    if remaining_old+new_prefix > budget:
                        raise RuntimeError("Read-prefix bank bound failed")
                    proof_cases += 1
    if len(profiles) != 9 * len(args.bank_bytes):
        raise RuntimeError('结构检查配置数量不完整')
    if before != {str(path.relative_to(root)): digest(path) for path in tracked}:
        raise RuntimeError("Sources changed during structural checks")
    if external_hashes != {str(path): digest(path) for path in external_inputs}:
        raise RuntimeError('工具或原语库在检查期间发生变化')
    result = dict(passed=True, source_sha256=before, profiles=profiles, primitive_models=primitive_manifest,
                  external_sha256=external_hashes,
                  checked_read_prefix_cases=proof_cases,
                  backend=args.backend,
                  yosys_version=(subprocess.check_output([args.yosys, "-V"], cwd=out, env=environment, text=True).strip()
                                 if args.backend == 'yosys' else 'pyosys ' + importlib.metadata.version('pyosys')))
    (out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    print(f'SHARED_IA_PS_STRUCTURE_PASS profiles={len(profiles)} checked_read_prefix_cases={proof_cases}')
    print(json.dumps(dict(passed=True, profiles=len(profiles), checked_read_prefix_cases=proof_cases)))


if __name__ == "__main__":
    main()
