from pathlib import Path
import runpy
import subprocess

root = Path(__file__).resolve().parents[3]
source = Path(__file__).parent / "engine_work"
conv = source / "rtl/npu/conv"
test = source / "test/vector_engine"
files = [conv / "conv_im2col_pkg.sv", conv / "vector_engine_pkg.sv"]
files += [path for path in sorted(conv.rglob("*.sv")) if path not in files]
files += sorted((source / "rtl/npu/dma").rglob("*.sv"))
files += [source / "rtl/npu/writeback/requant" / name for name in
          ("vec_requant.sv", "requant_compute_lane.sv", "requant_group_buffer.sv")]
files += [test / "shared_quant_model.sv"]
files += [source / "rtl/npu/buffers" / name for name in ("ia_ps_shared_ram.sv", "vector_shared_store.sv")]
files += [source / "rtl/common/memory/pseudo_dual_port_ram.v", source / "rtl/common/memory/regfile.v",
          test / "vector_engine_dma_top.sv"]
files = runpy.run_path(str(root / "test/monitors/sources.py"))["with_observers"](files, source_root=source)
verilator = root / "perf_lab/performance_environment_20261125/tools/verilator/bin/verilator"
command = [verilator, "-O0", "--lint-only", "--assert", "--timing", "--top-module", "vector_engine_dma_top",
           "-Wno-fatal", "-Wno-PINMISSING", "-DNPU_S16_EXPERIMENT=1", "-GTILE=16", "-GPE_COUNT=8",
           "-GBUS_WIDTH=64", "-GWINDOW_LANES=8", "-GSHARED_STORAGE_ENABLE=1",
           "-GSHARED_BANK_BYTES=8192", "-GSHARED_BANK_COUNT=7", "-GSHARED_IA_BANKS=1",
           f"-I{source / 'include'}", root / "verif/conv/npu/simulator.vlt", *files]
raise SystemExit(subprocess.run(list(map(str, command)), cwd=root).returncode)
