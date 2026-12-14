#!/usr/bin/env python3
"""Render native draw.io (.drawio) mxGraphModel XML diagrams to crisp PNGs
with Noto Sans CJK font support and automated text-border overlap checks.
"""
from __future__ import annotations

import argparse
import html
import math
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

from PIL import Image, ImageDraw, ImageFont

FONT_REGULAR = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FONT_BOLD = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"


def parse_style(style_str: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for part in (style_str or "").split(";"):
        part = part.strip()
        if not part:
            continue
        if "=" in part:
            k, v = part.split("=", 1)
            out[k.strip()] = v.strip()
        else:
            out[part] = "1"
    return out


def hex_to_rgb(c: str | None, default=(255, 255, 255)) -> tuple[int, int, int]:
    if not c or c.lower() == "none":
        return default
    c = c.strip().lstrip("#")
    if len(c) == 3:
        c = "".join(ch * 2 for ch in c)
    if len(c) != 6:
        return default
    try:
        return (int(c[0:2], 16), int(c[2:4], 16), int(c[4:6], 16))
    except ValueError:
        return default


def clean_label(raw: str | None) -> list[str]:
    if not raw:
        return []
    txt = html.unescape(raw)
    txt = re.sub(r"<br\s*/?>", "\n", txt, flags=re.IGNORECASE)
    txt = re.sub(r"</?(b|strong|i|em|u|span|div|p|font)[^>]*>", "", txt, flags=re.IGNORECASE)
    lines = [ln.strip() for ln in txt.split("\n")]
    while lines and not lines[0]:
        lines.pop(0)
    while lines and not lines[-1]:
        lines.pop()
    return lines


def load_font(size_px: int, bold: bool) -> ImageFont.FreeTypeFont:
    path = FONT_BOLD if bold else FONT_REGULAR
    return ImageFont.truetype(path, size=max(8, size_px))


def draw_dashed_line(
    draw: ImageDraw.ImageDraw,
    p0: tuple[float, float],
    p1: tuple[float, float],
    color: tuple[int, int, int],
    width: int,
    dash: int = 10,
    gap: int = 6,
) -> None:
    dx = p1[0] - p0[0]
    dy = p1[1] - p0[1]
    dist = math.hypot(dx, dy)
    if dist < 1e-3:
        return
    ux, uy = dx / dist, dy / dist
    cur = 0.0
    while cur < dist:
        nxt = min(dist, cur + dash)
        draw.line(
            [(p0[0] + ux * cur, p0[1] + uy * cur), (p0[0] + ux * nxt, p0[1] + uy * nxt)],
            fill=color,
            width=width,
        )
        cur += dash + gap


def draw_arrowhead(
    draw: ImageDraw.ImageDraw,
    p0: tuple[float, float],
    p1: tuple[float, float],
    color: tuple[int, int, int],
    size: float,
) -> None:
    dx = p1[0] - p0[0]
    dy = p1[1] - p0[1]
    dist = math.hypot(dx, dy)
    if dist < 1e-3:
        return
    ux, uy = dx / dist, dy / dist
    px, py = -uy, ux
    tip = p1
    base1 = (tip[0] - ux * size + px * (size * 0.45), tip[1] - uy * size + py * (size * 0.45))
    base2 = (tip[0] - ux * size - px * (size * 0.45), tip[1] - uy * size - py * (size * 0.45))
    draw.polygon([tip, base1, base2], fill=color)


def get_abs_geo(cell_id: str, cells: dict[str, ET.Element]) -> tuple[float, float, float, float] | None:
    c = cells.get(cell_id)
    if c is None:
        return None
    g = c.find("mxGeometry")
    if g is None:
        return None
    x = float(g.attrib.get("x", 0))
    y = float(g.attrib.get("y", 0))
    w = float(g.attrib.get("width", 0))
    h = float(g.attrib.get("height", 0))
    parent = c.attrib.get("parent", "1")
    if parent not in ("0", "1") and parent in cells:
        pgeo = get_abs_geo(parent, cells)
        if pgeo is not None:
            x += pgeo[0]
            y += pgeo[1]
    return (x, y, w, h)


def anchor_point(
    src_geo: tuple[float, float, float, float],
    dst_geo: tuple[float, float, float, float],
    exit_x: float | None,
    exit_y: float | None,
) -> tuple[float, float]:
    sx, sy, sw, sh = src_geo
    if exit_x is not None and exit_y is not None:
        return (sx + sw * exit_x, sy + sh * exit_y)
    dx, dy, dw, dh = dst_geo
    scx, scy = sx + sw / 2, sy + sh / 2
    dcx, dcy = dx + dw / 2, dy + dh / 2
    vx, vy = dcx - scx, dcy - scy
    if abs(vx) >= abs(vy):
        return (sx + sw, scy) if vx >= 0 else (sx, scy)
    return (scx, sy + sh) if vy >= 0 else (scx, sy)


def render_drawio(drawio_path: Path, png_path: Path, scale: float = 2.0, pad: int = 24) -> list[str]:
    tree = ET.parse(drawio_path)
    root_el = tree.getroot()
    mx_root = root_el.find(".//root")
    if mx_root is None:
        raise ValueError(f"No <root> found in {drawio_path}")

    cells: dict[str, ET.Element] = {}
    ordered_cells: list[ET.Element] = []
    for c in mx_root.findall("mxCell"):
        cid = c.attrib.get("id", "")
        if cid:
            cells[cid] = c
        ordered_cells.append(c)

    # Compute bounding box
    min_x, min_y = 1e9, 1e9
    max_x, max_y = -1e9, -1e9
    for c in ordered_cells:
        if c.attrib.get("vertex") == "1":
            geo = get_abs_geo(c.attrib["id"], cells)
            if geo:
                x, y, w, h = geo
                min_x = min(min_x, x)
                min_y = min(min_y, y)
                max_x = max(max_x, x + w)
                max_y = max(max_y, y + h)

    if max_x <= min_x or max_y <= min_y:
        raise ValueError(f"Empty geometry in {drawio_path}")

    img_w = int((max_x - min_x + 2 * pad) * scale)
    img_h = int((max_y - min_y + 2 * pad) * scale)
    img = Image.new("RGB", (img_w, img_h), (255, 255, 255))
    draw = ImageDraw.Draw(img)

    def tx(x: float) -> float:
        return (x - min_x + pad) * scale

    def ty(y: float) -> float:
        return (y - min_y + pad) * scale

    warnings: list[str] = []

    # 1. Draw vertices in XML order
    for c in ordered_cells:
        if c.attrib.get("vertex") != "1":
            continue
        cid = c.attrib["id"]
        geo = get_abs_geo(cid, cells)
        if not geo:
            continue
        x, y, w, h = geo
        st = parse_style(c.attrib.get("style", ""))
        is_text_only = st.get("text") == "1" and st.get("fillColor", "none") == "none" and st.get("strokeColor", "none") == "none"

        x0, y0, x1, y1 = tx(x), ty(y), tx(x + w), ty(y + h)

        if not is_text_only:
            fill_c = st.get("fillColor", "#FFFFFF")
            stroke_c = st.get("strokeColor", "#5F6368")
            sw = max(1, int(float(st.get("strokeWidth", "1.5")) * scale))
            rounded = st.get("rounded") == "1"
            radius = int(min(w, h) * 0.08 * scale) if rounded else 0
            if rounded:
                radius = max(4, min(radius, int(12 * scale)))

            if fill_c.lower() != "none":
                rgb = hex_to_rgb(fill_c, (255, 255, 255))
                if rounded:
                    draw.rounded_rectangle([x0, y0, x1, y1], radius=radius, fill=rgb)
                else:
                    draw.rectangle([x0, y0, x1, y1], fill=rgb)

            if stroke_c.lower() != "none":
                srgb = hex_to_rgb(stroke_c, (95, 99, 104))
                if st.get("dashed") == "1":
                    for p_a, p_b in [((x0, y0), (x1, y0)), ((x1, y0), (x1, y1)), ((x1, y1), (x0, y1)), ((x0, y1), (x0, y0))]:
                        draw_dashed_line(draw, p_a, p_b, srgb, sw, int(6 * scale), int(4 * scale))
                else:
                    if rounded:
                        draw.rounded_rectangle([x0, y0, x1, y1], radius=radius, outline=srgb, width=sw)
                    else:
                        draw.rectangle([x0, y0, x1, y1], outline=srgb, width=sw)

        lines = clean_label(c.attrib.get("value", ""))
        if lines:
            fsize = int(float(st.get("fontSize", "12")) * scale)
            bold = (int(st.get("fontStyle", "0")) & 1) == 1
            font = load_font(fsize, bold)
            fcolor = hex_to_rgb(st.get("fontColor", "#202124"), (32, 33, 36))
            align = st.get("align", "center")
            valign = st.get("verticalAlign", "middle")

            line_bboxes = [draw.textbbox((0, 0), ln, font=font) for ln in lines]
            line_h = max((bb[3] - bb[1]) for bb in line_bboxes) if line_bboxes else fsize
            gap_y = max(3, int(fsize * 0.25))
            total_h = len(lines) * line_h + (len(lines) - 1) * gap_y
            max_lw = max((bb[2] - bb[0]) for bb in line_bboxes) if line_bboxes else 0

            if not is_text_only:
                if max_lw > (x1 - x0) - 4 * scale:
                    warnings.append(f"[OVERFLOW-W] cell={cid} text_w={max_lw/scale:.1f} > box_w={w:.1f} lines={lines}")
                if total_h > (y1 - y0) - 2 * scale:
                    warnings.append(f"[OVERFLOW-H] cell={cid} text_h={total_h/scale:.1f} > box_h={h:.1f} lines={lines}")

            if valign == "top":
                cur_y = y0 + 6 * scale
            elif valign == "bottom":
                cur_y = y1 - total_h - 6 * scale
            else:
                cur_y = y0 + ((y1 - y0) - total_h) / 2.0

            for ln, bb in zip(lines, line_bboxes):
                lw = bb[2] - bb[0]
                if align == "left":
                    lx = x0 + 8 * scale
                elif align == "right":
                    lx = x1 - lw - 8 * scale
                else:
                    lx = x0 + ((x1 - x0) - lw) / 2.0
                draw.text((lx - bb[0], cur_y - bb[1]), ln, fill=fcolor, font=font)
                cur_y += line_h + gap_y

    # 2. Draw edges
    for c in ordered_cells:
        if c.attrib.get("edge") != "1":
            continue
        st = parse_style(c.attrib.get("style", ""))
        scolor = hex_to_rgb(st.get("strokeColor", "#5F6368"), (95, 99, 104))
        sw = max(1, int(float(st.get("strokeWidth", "1.5")) * scale))
        dashed = st.get("dashed") == "1"

        g = c.find("mxGeometry")
        pts: list[tuple[float, float]] = []

        src_id = c.attrib.get("source")
        tgt_id = c.attrib.get("target")
        src_geo = get_abs_geo(src_id, cells) if src_id else None
        tgt_geo = get_abs_geo(tgt_id, cells) if tgt_id else None

        ex = float(st["exitX"]) if "exitX" in st else None
        ey = float(st["exitY"]) if "exitY" in st else None
        enx = float(st["entryX"]) if "entryX" in st else None
        eny = float(st["entryY"]) if "entryY" in st else None

        if src_geo and tgt_geo:
            p_start = anchor_point(src_geo, tgt_geo, ex, ey)
            p_end = anchor_point(tgt_geo, src_geo, enx, eny)
        else:
            p_start = (0.0, 0.0)
            p_end = (0.0, 0.0)
            if g is not None:
                sp = g.find("mxPoint[@as='sourcePoint']")
                tp = g.find("mxPoint[@as='targetPoint']")
                if sp is not None:
                    p_start = (float(sp.attrib["x"]), float(sp.attrib["y"]))
                if tp is not None:
                    p_end = (float(tp.attrib["x"]), float(tp.attrib["y"]))

        pts.append((tx(p_start[0]), ty(p_start[1])))
        if g is not None:
            arr = g.find("Array[@as='points']")
            if arr is not None:
                for mp in arr.findall("mxPoint"):
                    pts.append((tx(float(mp.attrib["x"])), ty(float(mp.attrib["y"]))))
        pts.append((tx(p_end[0]), ty(p_end[1])))

        # If orthogonal edgeStyle without waypoints and not aligned, add midpoint dogleg
        if len(pts) == 2 and "orthogonalEdgeStyle" in c.attrib.get("style", ""):
            p0, p1 = pts[0], pts[1]
            if abs(p0[0] - p1[0]) > 2 and abs(p0[1] - p1[1]) > 2:
                mx = (p0[0] + p1[0]) / 2.0
                pts = [p0, (mx, p0[1]), (mx, p1[1]), p1]

        for a, b in zip(pts[:-1], pts[1:]):
            if dashed:
                draw_dashed_line(draw, a, b, scolor, sw, int(6 * scale), int(4 * scale))
            else:
                draw.line([a, b], fill=scolor, width=sw)

        if st.get("endArrow", "classic") != "none" and len(pts) >= 2:
            draw_arrowhead(draw, pts[-2], pts[-1], scolor, size=7.0 * scale)
        if st.get("startArrow", "none") != "none" and len(pts) >= 2:
            draw_arrowhead(draw, pts[1], pts[0], scolor, size=7.0 * scale)

        # Edge label
        elabel = clean_label(c.attrib.get("value", ""))
        if elabel and len(pts) >= 2:
            mid_idx = len(pts) // 2 - 1
            pa, pb = pts[mid_idx], pts[mid_idx + 1]
            mx, my = (pa[0] + pb[0]) / 2.0, (pa[1] + pb[1]) / 2.0
            fsize = int(float(st.get("fontSize", "10")) * scale)
            font = load_font(fsize, False)
            fcolor = hex_to_rgb(st.get("fontColor", "#3C4043"), (60, 64, 67))
            txt_s = " ".join(elabel)
            bb = draw.textbbox((0, 0), txt_s, font=font)
            tw, th = bb[2] - bb[0], bb[3] - bb[1]
            draw.rectangle([mx - tw / 2 - 4, my - th / 2 - 3, mx + tw / 2 + 4, my + th / 2 + 3], fill=(255, 255, 255))
            draw.text((mx - tw / 2 - bb[0], my - th / 2 - bb[1]), txt_s, fill=fcolor, font=font)

    png_path.parent.mkdir(parents=True, exist_ok=True)
    img.save(png_path)
    return warnings


def main() -> int:
    ap = argparse.ArgumentParser(description="Render .drawio to PNG and check text bounds.")
    ap.add_argument("inputs", nargs="+", type=Path)
    ap.add_argument("--scale", type=float, default=2.0)
    args = ap.parse_args()
    rc = 0
    for inp in args.inputs:
        out = inp.with_suffix(".png")
        warns = render_drawio(inp, out, scale=args.scale)
        print(f"[OK] {inp.name} -> {out.name} (warnings={len(warns)})")
        for w in warns:
            print("  " + w)
            rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main())
