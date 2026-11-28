#!/usr/bin/env python3
"""Generate port tables from the documented writeback RTL declarations."""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[4]
rtl = root / 'rtl/npu/writeback'
manual_dir = root / 'docs/rtl_manual/writeback'
begin = '<!-- writeback-ports-begin -->'
end = '<!-- writeback-ports-end -->'
port = re.compile(
    r'^\s*(input|output|inout)\s+(?:(?:wire|logic|reg|signed|unsigned)\s+)*'
    r'(?P<packed>\[[^\]]+\]\s*)?'
    r'(?P<name>[a-zA-Z_]\w*)\s*(?P<unpacked>\[[^\]]+\])?'
)


def get_ports(path):
    lines = path.read_text(encoding='utf-8').splitlines()
    module = next((re.search(r'\bmodule\s+(\w+)\s*(?:#\s*\(|\()', line)
                   for line in lines if re.search(r'\bmodule\s+(\w+)\s*(?:#\s*\(|\()', line)), None)
    if not module:
        return None, []
    name = module.group(1)
    in_header = False
    found_module = False
    ports = []
    for line in lines:
        if not found_module:
            if re.search(r'\bmodule\s+' + re.escape(name) + r'\s*\(', line):
                found_module = True
                in_header = True
            elif re.search(r'\bmodule\s+' + re.escape(name) + r'\s*#', line):
                found_module = True
            continue
        if not in_header:
            if re.match(r'^\s*\)\s*\(\s*$', line):
                in_header = True
            continue
        if re.match(r'^\s*\)\s*;', line):
            break
        if not re.match(r'^\s*(input|output|inout)\b', line):
            continue
        m = port.match(line)
        if not m:
            raise ValueError(f'Cannot parse port declaration in {path}: {line}')
        desc = re.search(r'/\*\s*(.*?)\s*\*/|//\s*(.*)', line)
        if not desc:
            raise ValueError(f'Port without description in {path}: {line}')
        meaning = (desc.group(1) or desc.group(2)).strip().rstrip('。')
        if name == 'vec_requant':
            meaning = {
                'rst_n': '低有效复位；各寄存器的同步或异步复位方式由其时序逻辑决定',
                'dma_slot_id': '量化参数 DMA 的目标槽号，恒为 0',
                'dma_use_16bits': '量化参数 DMA 的十六位元素方式标志，恒为 0',
            }.get(m.group('name'), meaning)
        if name == 'oa_writer':
            meaning = {
                'dma_is_write': 'DMA 块传输方向，恒为 1，表示写入',
                'dma_linear_read_mode': 'DMA 读取模式字段，恒为 0',
                'dma_slot_id': 'DMA 读取目标槽号字段，恒为 0',
                'dma_lhs_zp': 'DMA 通用接口的零点字段，恒为 0',
            }.get(m.group('name'), meaning)
        packed = (m.group('packed') or '').strip()
        unpacked = m.group('unpacked') or ''
        width = (packed if packed else '1 位')
        if re.search(r'\bsigned\b', line[:m.start('name')]):
            width = 'signed ' + width
        if unpacked:
            width += ' ' + unpacked + '（非打包数组）'
        direction = {'input': '输入', 'output': '输出', 'inout': '双向'}[m.group(1)]
        ports.append((m.group('name'), direction, width, meaning))
    if not ports:
        raise ValueError(f'No ports parsed for {name}')
    return name, ports


parts = {name: [] for name in ('common', 'requant', 's8', 's16', 'writer')}
count = 0
for path in sorted(rtl.rglob('*.sv')):
    name, ports = get_ports(path)
    if name is None:
        continue
    count += len(ports)
    group = parts[path.parent.name]
    group.extend([f'### `{name}` 端口', '', '| 端口 | 方向 | 位宽或范围 | 含义 |', '|---|---|---|---|'])
    for name, direction, width, meaning in ports:
        group.append(f'| `{name}` | {direction} | `{width}` | {meaning} |')
    group.append('')

for name, group in parts.items():
    manual = manual_dir / (name + '.md')
    text = manual.read_text(encoding='utf-8')
    if text.count(begin) != 1 or text.count(end) != 1:
        raise ValueError(f'Expected exactly one port-table marker pair in {manual}')
    prefix, rest = text.split(begin)
    _, suffix = rest.split(end)
    manual.write_text(prefix + begin + '\n\n' + '\n'.join(group) + end + suffix, encoding='utf-8')
print(f'Generated {count} ports across {len(list(rtl.rglob("*.sv"))) - 1} modules')
