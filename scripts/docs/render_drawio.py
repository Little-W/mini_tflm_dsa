#!/usr/bin/env python3
"""离线 .drawio -> .svg / .png 批量导出脚本。

优先调用系统已安装的 `drawio` CLI；若环境中未安装 draw.io Desktop，
则自动回退到纯 Python SVG 渲染 + WeasyPrint + pdftoppm 导出链路。

用法：
    python3 scripts/docs/render_drawio.py docs/rtl_manual/figures/conv/descriptor-read-state.drawio
    python3 scripts/docs/render_drawio.py docs/rtl_manual/figures/conv/hierarchy/ --dpi 180
"""

from __future__ import annotations

import argparse
import html
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path


def parse_style(style_str: str) -> dict[str, str]:
    result: dict[str, str] = {}
    for item in style_str.split(";"):
        if "=" in item:
            k, v = item.split("=", 1)
            result[k.strip()] = v.strip()
        elif item.strip():
            result[item.strip()] = "1"
    return result


def drawio_to_svg_fallback(drawio_path: Path, svg_path: Path) -> tuple[int, int]:
    """将标准 mxGraphModel .drawio 导出为干净的矢量 SVG。"""
    tree = ET.parse(drawio_path)
    root = tree.getroot()
    model = root.find(".//mxGraphModel")
    if model is None:
        raise ValueError(f"未在 {drawio_path} 中找到 mxGraphModel 节点")

    cells = list(model.findall(".//mxCell"))
    rects = []
    edges = []
    max_x, max_y = 200.0, 120.0

    for cell in cells:
        geom = cell.find("mxGeometry")
        if geom is None:
            continue
        style = parse_style(cell.attrib.get("style", ""))
        if cell.attrib.get("vertex") == "1":
            x = float(geom.attrib.get("x", 0))
            y = float(geom.attrib.get("y", 0))
            w = float(geom.attrib.get("width", 120))
            h = float(geom.attrib.get("height", 40))
            max_x = max(max_x, x + w + 20)
            max_y = max(max_y, y + h + 20)
            rects.append((x, y, w, h, cell.attrib.get("value", ""), style))
        elif cell.attrib.get("edge") == "1":
            pts = []
            for pt in geom.findall("mxPoint"):
                if "x" in pt.attrib and "y" in pt.attrib:
                    pts.append((float(pt.attrib["x"]), float(pt.attrib["y"])))
            if len(pts) >= 2:
                edges.append((pts, cell.attrib.get("value", ""), style))

    width = int(round(max_x))
    height = int(round(max_y))
    svg_lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}">',
        '  <defs><marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 0 L 10 5 L 0 10 z" fill="#456180"/></marker></defs>',
        f'  <rect width="{width}" height="{height}" fill="#ffffff"/>',
    ]

    for x, y, w, h, val, st in rects:
        fill = st.get("fillColor", "#ffffff")
        if fill == "none":
            fill = "none"
        stroke = st.get("strokeColor", "#456180")
        if stroke == "none":
            stroke = "none"
        rx = "12" if st.get("rounded") == "1" else "0"
        svg_lines.append(
            f'  <rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" ry="{rx}" fill="{fill}" stroke="{stroke}" stroke-width="1.5"/>'
        )
        if val:
            font_size = float(st.get("fontSize", "14"))
            font_weight = "bold" if st.get("fontStyle") == "1" else "normal"
            text_color = st.get("fontColor", "#1f2937")
            lines = [ln for ln in val.replace("<br>", "\n").replace("<br/>", "\n").splitlines()]
            valign = st.get("verticalAlign", "middle")
            if valign == "top":
                start_y = y + font_size + float(st.get("spacingTop", "10"))
            else:
                total_h = len(lines) * font_size * 1.25
                start_y = y + (h - total_h) / 2 + font_size * 0.9
            for idx, ln in enumerate(lines):
                ty = start_y + idx * font_size * 1.25
                svg_lines.append(
                    f'  <text x="{x + w / 2}" y="{ty:.1f}" text-anchor="middle" '
                    f'font-family="Noto Sans CJK SC, Sans-Serif" font-size="{font_size}" '
                    f'font-weight="{font_weight}" fill="{text_color}">{html.escape(ln)}</text>'
                )

    for pts, _, st in edges:
        stroke = st.get("strokeColor", "#456180")
        pts_str = " ".join(f"{px},{py}" for px, py in pts)
        svg_lines.append(
            f'  <polyline points="{pts_str}" fill="none" stroke="{stroke}" stroke-width="1.5" marker-end="url(#arrow)"/>'
        )

    svg_lines.append("</svg>\n")
    svg_path.write_text("\n".join(svg_lines), encoding="utf-8")
    return width, height


def render_one(drawio_path: Path, dpi: int = 180, force_fallback: bool = False) -> None:
    svg_path = drawio_path.with_suffix(".svg")
    png_path = drawio_path.with_suffix(".png")
    drawio_cli = None if force_fallback else shutil.which("drawio")

    if drawio_cli:
        subprocess.run([drawio_cli, "-x", "-f", "svg", "-o", str(svg_path), str(drawio_path)], check=True)
        subprocess.run([drawio_cli, "-x", "-f", "png", "--scale", "2", "-o", str(png_path), str(drawio_path)], check=True)
        print(f"[drawio-cli] {drawio_path} -> {svg_path.name}, {png_path.name}")
        return

    width, height = drawio_to_svg_fallback(drawio_path, svg_path)
    try:
        import weasyprint  # type: ignore
    except ImportError:
        print(f"[svg-only] 已导出 {svg_path}（缺少 weasyprint，跳过 PNG 生成）")
        return

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp_pdf = Path(tmpdir) / "out.pdf"
        tmp_prefix = Path(tmpdir) / "page"
        html_doc = (
            f"<html><head><style>@page{{size:{width}px {height}px;margin:0;}}"
            f"body{{margin:0;padding:0;}}</style></head>"
            f"<body>{svg_path.read_text(encoding='utf-8')}</body></html>"
        )
        weasyprint.HTML(string=html_doc).write_pdf(str(tmp_pdf))
        subprocess.run(
            ["pdftoppm", "-png", "-r", str(dpi), "-singlefile", str(tmp_pdf), str(tmp_prefix)],
            check=True,
        )
        shutil.copyfile(f"{tmp_prefix}.png", png_path)
    print(f"[fallback] {drawio_path} -> {svg_path.name}, {png_path.name}")


def main() -> int:
    parser = argparse.ArgumentParser(description="批量将 .drawio 导出为 .svg 与 .png")
    parser.add_argument("targets", nargs="+", type=Path, help=".drawio 文件或包含 .drawio 的目录")
    parser.add_argument("--dpi", type=int, default=180, help="回退模式导出 PNG 的分辨率（默认 180）")
    parser.add_argument("--fallback", action="store_true", help="强制使用纯 Python 回退渲染链路")
    args = parser.parse_args()

    files: list[Path] = []
    for t in args.targets:
        if t.is_dir():
            files.extend(sorted(t.rglob("*.drawio")))
        elif t.suffix == ".drawio" and t.exists():
            files.append(t)
        else:
            print(f"跳过无效路径: {t}", file=sys.stderr)

    for f in files:
        render_one(f, dpi=args.dpi, force_fallback=args.fallback)
    print(f"共处理 {len(files)} 个 .drawio 图源。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
