#!/usr/bin/env python3
"""Generate editable hierarchy diagrams directly from SystemVerilog instances."""

from pathlib import Path
import argparse
import re
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[4]
RTL = ROOT / "rtl"
TARGET = RTL / "npu/conv/im2col"
OUT = Path(__file__).resolve().parent / "hierarchy"


def without_comments(text: str) -> str:
    return re.sub(r"//[^\n]*|/\*[\s\S]*?\*/", lambda m: re.sub(r"[^\n]", " ", m.group()), text)


def skip_space(text: str, offset: int) -> int:
    while offset < len(text) and text[offset].isspace():
        offset += 1
    return offset


def skip_parentheses(text: str, offset: int) -> int:
    if text[offset] != "(":
        raise ValueError("expected parameter list")
    depth = 0
    for index in range(offset, len(text)):
        depth += (text[index] == "(") - (text[index] == ")")
        if depth == 0:
            return index + 1
    raise ValueError("unclosed parameter list")


def instances(path: Path, names: set[str]) -> list[tuple[str, str, int]]:
    text = without_comments(path.read_text(encoding="utf-8"))
    found = []
    for match in re.finditer(r"(?m)^\s*(?:\(\*[^\n]*?\*\)\s*)?([A-Za-z_]\w*)\b", text):
        kind = match.group(1)
        if kind not in names:
            continue
        offset = skip_space(text, match.end())
        if offset < len(text) and text[offset] == "#":
            offset = skip_space(text, offset + 1)
            if offset >= len(text) or text[offset] != "(":
                continue
            offset = skip_space(text, skip_parentheses(text, offset))
        instance = re.match(r"([A-Za-z_]\w*)\s*\(", text[offset:])
        if instance:
            line = text.count("\n", 0, match.start(1)) + 1
            found.append((kind, instance.group(1), line))
    return found


def diagram(path: Path, children: list[tuple[str, str, int]], with_line_numbers: bool = False) -> None:
    columns = min(2, len(children))
    rows = (len(children) + columns - 1) // columns
    width, height = max(700, 45 + 555 * columns), 110 + rows * 140
    mxfile = ET.Element("mxfile", host="app.diagrams.net", version="24.7.17")
    page = ET.SubElement(mxfile, "diagram", name=path.stem, id=path.stem)
    model = ET.SubElement(page, "mxGraphModel", grid="1", page="1", pageWidth=str(width), pageHeight=str(height))
    graph = ET.SubElement(model, "root")
    ET.SubElement(graph, "mxCell", id="0")
    ET.SubElement(graph, "mxCell", id="1", parent="0")
    frame = ET.SubElement(graph, "mxCell", id="frame", value=f"{path.stem} 实例层次",
                          style="rounded=1;absoluteArcSize=1;arcSize=20;whiteSpace=wrap;html=0;fillColor=#f7f9fc;strokeColor=#456180;fontSize=24;fontStyle=1;verticalAlign=top;spacingTop=14;",
                          vertex="1", parent="1")
    ET.SubElement(frame, "mxGeometry", x="10", y="10", width=str(width-20), height=str(height-20), **{"as": "geometry"})
    for index, (kind, instance, line) in enumerate(children):
        cell = ET.SubElement(graph, "mxCell", id=f"n{index}",
                             value=(f"{instance}  ·  L{line}\n{kind}" if with_line_numbers else f"{instance}\n{kind}"),
                             style="rounded=1;whiteSpace=wrap;html=0;fillColor=#e9f3e8;strokeColor=#628765;fontSize=24;fontStyle=1;",
                             vertex="1", parent="1")
        left_margin = (width - (columns * 555 - 35)) // 2
        ET.SubElement(cell, "mxGeometry", x=str(left_margin + (index % columns)*555),
                      y=str(70 + (index // columns)*140), width="520", height="105", **{"as": "geometry"})
    ET.ElementTree(mxfile).write(OUT / f"{path.stem}.drawio", encoding="utf-8", xml_declaration=True)


def main() -> None:
    parser = argparse.ArgumentParser(description='生成描述符与几何模块实例层次图')
    parser.add_argument('--with-line-numbers', action='store_true', help='在实例框中附加 RTL 源码行号')
    args = parser.parse_args()
    names = set()
    for path in RTL.rglob("*.sv"):
        source = without_comments(path.read_text(encoding="utf-8"))
        names.update(re.findall(r"\bmodule\s+([A-Za-z_]\w*)", source))
    OUT.mkdir(exist_ok=True)
    sources = sorted(path for group in ("descriptor", "geometry") for path in (TARGET / group).rglob("*.sv"))
    note = "图中方框列出模块中声明的实例，行号对应源文件；生成条件和循环以 RTL 为准。" if args.with_line_numbers else "图中方框列出模块中声明的实例及对应子模块类型；生成条件和循环以 RTL 为准。"
    index = ["# 描述符与几何模块实例层次", "", note, ""]
    count = 0
    for path in sources:
        children = instances(path, names)
        if children:
            diagram(path, children, with_line_numbers=args.with_line_numbers)
            index.extend((f"## `{path.stem}`", "", f"![{path.stem} 实例层次]({path.stem}.png)", "",
                          f"[可编辑图源]({path.stem}.drawio)", ""))
            print(path.stem, len(children))
            count += 1
    (OUT / "index.md").write_text("\n".join(index), encoding="utf-8")
    print(f"generated {count} hierarchy diagrams")


if __name__ == "__main__":
    main()
