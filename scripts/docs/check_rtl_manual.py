#!/usr/bin/env python3
"""RTL 手册一致性、链接完整性与中文排版检查工具。

用法：
    python3 scripts/docs/check_rtl_manual.py
    python3 scripts/docs/check_rtl_manual.py --strict
    python3 scripts/docs/check_rtl_manual.py --json report.json
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections import defaultdict
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
MANUAL_DIR = REPO_ROOT / "docs" / "rtl_manual"
RTL_DIR = REPO_ROOT / "rtl"

LINK_RE = re.compile(r"(!?)\[([^\]]*)\]\(([^)]+)\)")
HEADING_RE = re.compile(r"^(#{1,6})\s+(.+?)\s*$")
MODULE_RE = re.compile(r"\bmodule\s+([A-Za-z_]\w*)\b")

STYLE_RULES = [
    ("cjk_alnum_nospace", re.compile(r"[\u4e00-\u9fff][0-9A-Za-z]|[0-9A-Za-z][\u4e00-\u9fff]")),
    ("awkward_phrase", re.compile(r"(?:进行(?:选择|计算|处理|比较|判断|输出|写入|读取)|被用[于来]|建议保留至的|过程条件未成立时)")),
    ("dup_char", re.compile(r"(的的|和和|在在|是是|为为|中中|与与|了了|当当)")),
]
PROTECTED_RE = re.compile(r"(`[^`\n]+`|!?\[[^\]]*\]\([^)]+\)|<[^>]+>)")


def strip_sv_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//.*", "", text)
    return text


def gfm_slug(heading_text: str) -> str:
    # Remove inline code backticks and markdown links, keep CJK/alnum/_/-
    text = re.sub(r"`([^`]*)`", r"\1", heading_text)
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    text = text.strip().lower()
    out = []
    for ch in text:
        if ch.isalnum() or ch in ("_", "-") or ("\u4e00" <= ch <= "\u9fff"):
            out.append(ch)
        elif ch.isspace():
            out.append("-")
    return "".join(out)


def collect_anchors(md_path: Path) -> set[str]:
    anchors: set[str] = set()
    counts: dict[str, int] = defaultdict(int)
    in_fence = False
    for line in md_path.read_text(encoding="utf-8").splitlines():
        if line.lstrip().startswith(("```", "~~~")):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        m = HEADING_RE.match(line)
        if m:
            base = gfm_slug(m.group(2))
            if base:
                idx = counts[base]
                anchors.add(base if idx == 0 else f"{base}-{idx}")
                counts[base] += 1
    return anchors


def check_links(manual_dir: Path) -> dict:
    md_files = sorted(manual_dir.rglob("*.md"))
    anchor_cache: dict[Path, set[str]] = {}
    broken_links = []
    broken_anchors = []
    build_refs = []

    for md_path in md_files:
        text = md_path.read_text(encoding="utf-8")
        in_fence = False
        for lineno, line in enumerate(text.splitlines(), 1):
            if line.lstrip().startswith(("```", "~~~")):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            for m in LINK_RE.finditer(line):
                is_img, _, raw_href = m.group(1), m.group(2), m.group(3).strip()
                if not raw_href or raw_href.startswith(("http://", "https://", "mailto:")):
                    continue
                if raw_href.startswith("#"):
                    target_path = md_path
                    frag = raw_href[1:]
                else:
                    parts = raw_href.split("#", 1)
                    target_rel = parts[0]
                    frag = parts[1] if len(parts) > 1 else None
                    target_path = (md_path.parent / target_rel).resolve()

                try:
                    rel_repo = target_path.relative_to(REPO_ROOT).as_posix()
                except ValueError:
                    rel_repo = str(target_path)

                if not target_path.exists():
                    entry = {
                        "file": md_path.relative_to(REPO_ROOT).as_posix(),
                        "line": lineno,
                        "href": raw_href,
                        "resolved": rel_repo,
                    }
                    if rel_repo.startswith("build/"):
                        build_refs.append(entry)
                    else:
                        broken_links.append(entry)
                    continue

                if frag and not is_img and target_path.suffix == ".md":
                    if target_path not in anchor_cache:
                        anchor_cache[target_path] = collect_anchors(target_path)
                    if frag.lower() not in anchor_cache[target_path]:
                        broken_anchors.append({
                            "file": md_path.relative_to(REPO_ROOT).as_posix(),
                            "line": lineno,
                            "href": raw_href,
                            "anchor": frag,
                        })

    return {
        "md_count": len(md_files),
        "broken_links": broken_links,
        "broken_anchors": broken_anchors,
        "build_refs": build_refs,
    }


def check_rtl_coverage(rtl_dir: Path, manual_dir: Path) -> dict:
    rtl_modules: dict[str, str] = {}
    for sv in sorted(rtl_dir.rglob("*.sv")):
        cleaned = strip_sv_comments(sv.read_text(encoding="utf-8", errors="ignore"))
        for mod in MODULE_RE.findall(cleaned):
            rtl_modules[mod] = sv.relative_to(REPO_ROOT).as_posix()

    corpus = "\n".join(
        p.read_text(encoding="utf-8", errors="ignore")
        for p in sorted(manual_dir.rglob("*.md"))
    )
    missing = [
        {"module": mod, "source": src}
        for mod, src in sorted(rtl_modules.items())
        if not re.search(rf"\b{re.escape(mod)}\b", corpus)
    ]
    return {
        "rtl_module_count": len(rtl_modules),
        "covered_count": len(rtl_modules) - len(missing),
        "missing_modules": missing,
    }


def check_figures(manual_dir: Path) -> dict:
    fig_dir = manual_dir / "figures"
    missing_png = []
    stale_png = []
    drawio_files = sorted(fig_dir.rglob("*.drawio")) if fig_dir.exists() else []
    for dpath in drawio_files:
        png = dpath.with_suffix(".png")
        if not png.exists():
            missing_png.append(dpath.relative_to(REPO_ROOT).as_posix())
        elif dpath.stat().st_mtime > png.stat().st_mtime + 2.0:
            stale_png.append(dpath.relative_to(REPO_ROOT).as_posix())
    return {
        "drawio_count": len(drawio_files),
        "missing_png": missing_png,
        "stale_png": stale_png,
    }


def check_style(manual_dir: Path) -> dict:
    issues = []
    for md_path in sorted(manual_dir.rglob("*.md")):
        in_fence = False
        for lineno, raw_line in enumerate(md_path.read_text(encoding="utf-8").splitlines(), 1):
            if raw_line.lstrip().startswith(("```", "~~~")):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            parts = PROTECTED_RE.split(raw_line)
            prose = " ".join(parts[i] for i in range(0, len(parts), 2))
            for rule_name, pat in STYLE_RULES:
                for m in pat.finditer(prose):
                    issues.append({
                        "file": md_path.relative_to(REPO_ROOT).as_posix(),
                        "line": lineno,
                        "rule": rule_name,
                        "match": m.group(0),
                    })
    return {"style_issue_count": len(issues), "issues": issues}


def main() -> int:
    parser = argparse.ArgumentParser(description="检查 docs/rtl_manual 与 RTL 源码的一致性及排版质量")
    parser.add_argument("--strict", action="store_true", help="存在告警（如锚点/图源过旧/排版问题）时也返回非零退出码")
    parser.add_argument("--json", type=Path, help="将完整检查报告输出到指定 JSON 文件")
    args = parser.parse_args()

    report = {
        "links": check_links(MANUAL_DIR),
        "coverage": check_rtl_coverage(RTL_DIR, MANUAL_DIR),
        "figures": check_figures(MANUAL_DIR),
        "style": check_style(MANUAL_DIR),
    }

    if args.json:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    lk = report["links"]
    cv = report["coverage"]
    fg = report["figures"]
    st = report["style"]

    print(f"[文档数量] docs/rtl_manual 共 {lk['md_count']} 个 Markdown 文件")
    print(f"[链接检查] 失效链接: {len(lk['broken_links'])} | 失效锚点: {len(lk['broken_anchors'])} | build/ 外部日志引用: {len(lk['build_refs'])}")
    print(f"[RTL 覆盖] 已覆盖 {cv['covered_count']}/{cv['rtl_module_count']} 个模块，未收录 {len(cv['missing_modules'])} 个")
    print(f"[插图资产] .drawio 共 {fg['drawio_count']} 个 | 缺 PNG: {len(fg['missing_png'])} | PNG 晚于图源: {len(fg['stale_png'])}")
    print(f"[排版检查] 发现 {st['style_issue_count']} 处中文排版/用词提示")

    for item in lk["broken_links"][:10]:
        print(f"  ERROR 失效链接: {item['file']}:{item['line']} -> {item['href']}")
    for item in lk["broken_anchors"][:10]:
        print(f"  WARN  失效锚点: {item['file']}:{item['line']} -> {item['href']}")
    for item in fg["missing_png"][:10]:
        print(f"  WARN  缺少 PNG: {item}")
    for item in st["issues"][:10]:
        print(f"  STYLE {item['rule']}: {item['file']}:{item['line']} -> '{item['match']}'")

    has_error = bool(lk["broken_links"])
    has_warn = bool(lk["broken_anchors"] or fg["missing_png"] or st["style_issue_count"])
    if has_error or (args.strict and has_warn):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
