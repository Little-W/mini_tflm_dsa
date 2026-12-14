#!/usr/bin/env python3
"""Automated repository documentation, module-coverage, figure, and style auditor."""
from __future__ import annotations

import argparse
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

REPO = Path(__file__).resolve().parent.parent
DOCS_DIR = REPO / "docs"
FIG_DIR = DOCS_DIR / "figures"

TARGET_DOCS = [
    DOCS_DIR / "README.md",
    DOCS_DIR / "architecture.md",
    DOCS_DIR / "software.md",
    DOCS_DIR / "capacity.md",
    DOCS_DIR / "verification.md",
    DOCS_DIR / "rtl_module_layout.md",
    DOCS_DIR / "shared_ram_mapping.md",
    DOCS_DIR / "vector_engine.md",
    DOCS_DIR / "opt_operator_fusion.md",
    DOCS_DIR / "opt_src_dst_overlap.md",
    DOCS_DIR / "opt_cmd_stream_compiler.md",
    DOCS_DIR / "timing_scenarios.md",
    DOCS_DIR / "block_dma_im2col.md",
    DOCS_DIR / "unified_requant.md",
    DOCS_DIR / "fpga_optimization_handoff.md",
    DOCS_DIR / "asic_synthesis.md",
    REPO / "drivers" / "registers_v2.md",
]

REQUIRED_MODULES = [
    "rtl/axi_top/npu_cmd_fetcher.sv",
    "rtl/axi_top/npu_local_sram_router.sv",
    "rtl/axi_top/npu_axil_reg_if.sv",
    "rtl/axi_top/npu_axil_top.sv",
    "rtl/npu/writeback/fusion/npu_fusion_add.sv",
    "rtl/npu/writeback/bridge/ps_result_ring_bridge.sv",
    "rtl/npu/writeback/requant/vec_requant.sv",
    "rtl/npu/writeback/writer/oa_writer.sv",
    "rtl/npu/buffers/ia_ps_shared_ram.sv",
    "rtl/npu/buffers/ia_ps_channel_ram.sv",
    "rtl/npu/buffers/vector_shared_store.sv",
    "rtl/npu/conv/vector/vector_control.sv",
    "rtl/npu/conv/vector/vector_subsystem.sv",
    "rtl/npu/dma/block/axi_block_dma_arbiter.sv",
    "rtl/npu/dma/block/axi_dual_block_dma.sv",
    "rtl/npu/top/npu_top.sv",
    "rtl/npu/top/npu_output_pipeline.sv",
    "drivers/dsa_cmd_stream.h",
    "drivers/tflm/npu_cmd_stream_op.h",
    "drivers/tflm/npu_cmd_stream_op.cc",
    "scripts/models/npuc_compiler.py",
    "scripts/models/pack_mnist_cnn_cmd_stream.py",
    "scripts/models/pack_resnet8_mobilenet_v2.py",
]

FORBIDDEN_WORDS = [
    "核心",
    "痛点",
    "直觉",
    "基线",
    "极简",
    "天然契合",
    "零侵入",
    "闭环",
    "落地",
    "全量",
    "值得注意的是",
    "不难发现",
    "综上所述",
    "赋能",
]

GOOGLE_COLORS = {
    "#4285F4", "#E8F0FE", "#1967D2", "#1A73E8", "#D2E3FC", "#AECBFA",
    "#34A853", "#E6F4EA", "#137333", "#1E8E3E", "#CEEAD6", "#A8DAB5",
    "#FBBC04", "#FEF7E0", "#EA8600", "#F9AB00", "#FEEFC3", "#FDE293", "#B06000",
    "#EA4335", "#FCE8E6", "#C5221F", "#D93025", "#FAD2CF", "#F6AEA9",
    "#FFFFFF", "#F8F9FA", "#F1F3F4", "#E8EAED", "#DADCE0", "#BDC1C6",
    "#9AA0A6", "#80868B", "#5F6368", "#3C4043", "#202124", "#000000",
}


def strip_code_blocks(text: str) -> str:
    return re.sub(r"```.*?```", "", text, flags=re.DOTALL)


def audit() -> int:
    errors: list[str] = []
    warnings: list[str] = []

    all_doc_text = ""
    existing_docs = []
    for doc in TARGET_DOCS:
        rel = doc.relative_to(REPO)
        if not doc.exists():
            errors.append(f"[MISSING-DOC] {rel}")
            continue
        existing_docs.append(doc)
        txt = doc.read_text(encoding="utf-8")
        all_doc_text += "\n" + txt
        plain = strip_code_blocks(txt)

        # 1. Forbidden words & exclamation marks
        for fw in FORBIDDEN_WORDS:
            if fw in plain:
                errors.append(f"[STYLE-FORBIDDEN] {rel}: contains '{fw}'")
        if "！" in plain:
            errors.append(f"[STYLE-EXCLAMATION] {rel}: contains '！'")

        # 2. Interrogative headings
        for lineno, line in enumerate(txt.splitlines(), 1):
            if line.startswith("#"):
                if "？" in line or "?" in line or any(k in line for k in ("什么是", "为何", "为什么", "如何")):
                    errors.append(f"[HEADING-QUESTION] {rel}:{lineno}: {line}")

        # 3. Markdown links & images
        for m in re.finditer(r"(!?)\[([^\]]*)\]\(([^)]+)\)", plain):
            is_img, _alt, target = m.group(1) == "!", m.group(2), m.group(3)
            if target.startswith(("http://", "https://", "#")):
                continue
            target_path = target.split("#", 1)[0]
            resolved = (doc.parent / target_path).resolve()
            if not resolved.exists():
                errors.append(f"[BROKEN-{'IMG' if is_img else 'LINK'}] {rel} -> {target}")

        # 4. Check bogus RTL paths (common hallucinated subdirs)
        for bad_path in ("rtl/npu/ctrl/", "rtl/npu/memory/", "rtl/npu/conv/output/"):
            if bad_path in txt:
                errors.append(f"[BAD-PATH] {rel}: references nonexistent '{bad_path}'")

    # 5. Required module coverage across docs
    for mod in REQUIRED_MODULES:
        base = Path(mod).name
        if mod not in all_doc_text and base not in all_doc_text:
            errors.append(f"[UNCOVERED-MODULE] {mod} not documented in target docs")
        elif mod not in all_doc_text:
            warnings.append(f"[BASENAME-ONLY] {mod} (only basename '{base}' found; prefer full path)")

    # 6. Draw.io figures audit (rendering + overflow + Google palette)
    drawios = sorted(FIG_DIR.glob("*.drawio"))
    if not drawios:
        errors.append("[NO-DRAWIO] No .drawio files found in docs/figures")
    for dio in drawios:
        png = dio.with_suffix(".png")
        if not png.exists():
            errors.append(f"[MISSING-PNG] {dio.name} has no rendered PNG")
        # Render check
        res = subprocess.run(
            [sys.executable, str(FIG_DIR / "render_drawio.py"), str(dio)],
            capture_output=True,
            text=True,
        )
        if res.returncode != 0:
            errors.append(f"[DRAWIO-OVERFLOW] {dio.name}:\n{res.stdout.strip()}")

        # Palette check
        tree = ET.parse(dio)
        for cell in tree.findall(".//mxCell"):
            st = cell.attrib.get("style", "")
            for key in ("fillColor", "strokeColor", "fontColor"):
                m = re.search(rf"{key}=([^;]+)", st)
                if m:
                    val = m.group(1).strip().upper()
                    if val != "NONE" and val.startswith("#") and val not in GOOGLE_COLORS:
                        warnings.append(f"[NON-GOOGLE-COLOR] {dio.name} id={cell.attrib.get('id')}: {key}={val}")

    print(f"=== Documentation & Figure Audit Summary ===")
    print(f"Target docs checked : {len(existing_docs)}/{len(TARGET_DOCS)}")
    print(f"Draw.io figures     : {len(drawios)}")
    print(f"Errors              : {len(errors)}")
    print(f"Warnings            : {len(warnings)}")
    for e in errors:
        print("  ERROR:", e)
    for w in warnings:
        print("  WARN :", w)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(audit())
