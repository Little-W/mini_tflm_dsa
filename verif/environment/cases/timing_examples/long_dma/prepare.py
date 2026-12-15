#!/usr/bin/env python3
"""Prepare simulator sources and their content hashes for the timing examples."""
import hashlib
import json
import runpy
from pathlib import Path

root = Path(__file__).resolve().parents[3]
out = root / "build/timing_examples/long_dma"
helpers = runpy.run_path(str(root / "scripts/rtl/source_files.py"))
sources = helpers["with_dependencies"]([
    root / "rtl/npu/conv/im2col/conv_im2col_pkg.sv",
    root / "rtl/npu/dma/block/axi_dual_block_dma.sv",
    Path(__file__).resolve().parent / "long_dma_tb.sv",
], root)
inputs = helpers["input_files"](sources, root)
out.mkdir(parents=True, exist_ok=True)
(out / "sources.f").write_text("\n".join(map(str, sources))+"\n")
(out / "input-hashes.json").write_text(json.dumps({str(p): hashlib.sha256(p.read_bytes()).hexdigest()
                                                   for p in inputs}, indent=2)+"\n")
print(f"{len(sources)} sources and {len(inputs)} inputs prepared")
