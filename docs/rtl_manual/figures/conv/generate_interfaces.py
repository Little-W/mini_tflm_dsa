#!/usr/bin/env python3
"""Parse RTL module declarations and their port comments."""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[4]
RTL = ROOT / "rtl/npu/conv"
ADMISSION_DESCRIPTIONS = {
    "i_config_phase": "配置参数计算阶段",
    "i_address_phase": "地址步长准备阶段",
    "i_configured": "当前卷积配置已经保存",
    "i_error": "当前任务存在错误",
    "i_pending": "预测计算、预测配置及缓存配置的等待状态",
    "i_current": "当前状态的空闲、保存字、填充和缓存等待标志",
    "i_check": "当前周期检查已经提交的描述符",
    "i_read_pending": "描述符首字请求正在等待返回",
    "i_word_source": "首字的填充、保存字命中和运行字命中资格",
    "i_write_ready": "下游能够接收当前输出",
    "i_row_last": "当前输出行为描述符最后一行",
    "i_chunk_end": "当前输出完成描述符最后一列",
    "i_prepared_valid": "准备槽保存有效描述符",
    "i_fast": "输入描述符可以复用已保存的坐标",
    "i_configure": "当前周期接收新的卷积配置",
    "i_success": "当前缓存响应成功",
    "i_failure": "当前缓存响应报告错误",
    "o_admission_ready": "配置及后台状态允许接收描述符且本周期未接收新配置",
    "o_ready_context": "当前运行上下文允许接收描述符",
    "o_ready": "当前周期可以接收描述符",
    "o_commit": "当前周期可以提交准备槽中的描述符",
}


def balanced(text, start):
    depth = 0
    for i in range(start, len(text)):
        if text[i] == "(":
            depth += 1
        elif text[i] == ")":
            depth -= 1
            if depth == 0:
                return i
    raise ValueError("unbalanced parentheses")


def declaration(path):
    text = path.read_text(encoding="utf-8")
    start = re.search(r"(?m)^\s*module\s+\w+", text)
    if not start:
        raise ValueError(f"module declaration missing: {path}")
    end = re.search(r"(?m)^\s*\);", text[start.start():])
    if not end:
        raise ValueError(f"module header end missing: {path}")
    return text[start.start():start.start() + end.end()].strip()


def ports(header):
    pos = re.search(r"\bmodule\s+\w+", header).end()
    pos = next(i for i in range(pos, len(header)) if not header[i].isspace())
    if header[pos] == "#":
        pos = header.index("(", pos)
        pos = balanced(header, pos) + 1
    pos = header.index("(", pos)
    body = header[pos + 1:balanced(header, pos)]
    # A trailing line comment describes the port immediately before its comma.
    body = re.sub(r",[ \t]*//([^\n]*)", lambda m: " /*" + m.group(1) + "*/ ,", body)
    body = re.sub(r"(?m)^[ \t]*//[^\n]*", "", body)
    body = re.sub(r"//([^\n]*)", lambda m: " /*" + m.group(1) + "*/", body)
    chunks, start, stack = [], 0, []
    i = 0
    while i < len(body):
        if body.startswith("/*", i):
            end = body.find("*/", i + 2)
            if end < 0:
                raise ValueError("unclosed comment")
            i = end + 2
            continue
        c = body[i]
        if c in "([{":
            stack.append(c)
        elif c in ")]}":
            if not stack:
                raise ValueError("unbalanced port expression")
            stack.pop()
        elif c == "," and not stack:
            chunks.append(body[start:i])
            start = i + 1
        i += 1
    if body[start:].strip():
        chunks.append(body[start:])
    result, previous_type, previous_direction = [], "", ""
    for chunk in chunks:
        comments = re.findall(r"/\*\s*(.*?)\s*\*/", chunk, re.S)
        text = re.sub(r"/\*[\s\S]*?\*/", " ", chunk).strip()
        text = re.split(r"\s*=\s*", text, maxsplit=1)[0].strip()
        direction = re.match(r"^(input|output|inout)\b\s*", text)
        if direction:
            previous_direction = direction.group(1)
            text = text[direction.end():].strip()
        match = re.search(r"\b([A-Za-z_]\w*)\s*((?:\[[^\]]+\]\s*)*)$", text)
        if not match or not previous_direction:
            raise ValueError(f"cannot parse port: {chunk!r}")
        name, unpacked = match.group(1), match.group(2).strip()
        prefix = text[:match.start()].strip()
        if direction:
            previous_type = prefix
        elif prefix:
            raise ValueError(f"unexpected continued port type: {chunk!r}")
        dimensions = " ".join(re.findall(r"\[[^\]]+\]", previous_type))
        type_name = re.search(r"[A-Za-z_]\w*::[A-Za-z_]\w*", previous_type)
        width = dimensions or (f"$bits({type_name.group()})" if type_name else "1")
        if unpacked:
            width += f"；数组 {unpacked}"
        result.append((name, previous_direction, width, " ".join(comments).strip()))
    return result
