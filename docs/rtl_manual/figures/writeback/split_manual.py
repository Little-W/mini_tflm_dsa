#!/usr/bin/env python3
"""Split the original writeback chapter into directory-based chapters."""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[4]
base = root / 'docs/rtl_manual'
source = base / 'writeback.md'
dest = base / 'writeback'
if dest.exists():
    raise SystemExit('Destination already exists; refusing to overwrite')
text = source.read_text(encoding='utf-8')
overview = text.split('## 重新量化')[0]
sections = {}
order = [('requant', '重新量化'), ('s8', 'S8 输出缓存'), ('s16', 'S16 输出缓存'),
         ('common', '公共容量判断和行存储'), ('writer', '写回控制')]
for index, (name, heading) in enumerate(order):
    start = text.index('## ' + heading)
    next_heading = '## ' + (order[index + 1][1] if index + 1 < len(order) else '模块端口表')
    sections[name] = text[start:text.index(next_heading, start)]
tables = text.split('<!-- writeback-ports-begin -->', 1)[1].split('<!-- writeback-ports-end -->', 1)[0]
entries = re.findall(r'### `(\w+)` 端口\n(.*?)(?=\n### |\Z)', tables, re.S)
grouped = {name: [] for name, _ in order}
for name, body in entries:
    matches = list((root / 'rtl/npu/writeback').rglob(name + '.sv'))
    if len(matches) != 1 or matches[0].parent.name not in grouped:
        raise ValueError(f'Cannot classify {name}: {matches}')
    grouped[matches[0].parent.name].append(f'### `{name}` 端口\n{body.rstrip()}\n')
if len(entries) != 22:
    raise ValueError(f'Expected 22 module tables, found {len(entries)}')
dest.mkdir()
for name, heading in order:
    body = sections[name].replace('../../rtl/', '../../../rtl/').replace('(figures/', '(../figures/')
    body = '# ' + heading + '\n\n' + body[len('## ' + heading):].lstrip()
    body += ('## 模块端口表\n\n位宽保留 RTL 的参数表达式；`signed` 表示有符号元素，'
             '非打包数组维度列于元素位宽之后。\n\n<!-- writeback-ports-begin -->\n\n')
    body += '\n'.join(grouped[name]) + '<!-- writeback-ports-end -->\n'
    (dest / (name + '.md')).write_text(body, encoding='utf-8')
index = overview + '''## 分册目录

- [重新量化](writeback/requant.md)：参数装载、量化通道及分组缓存。
- [S8 输出缓存](writeback/s8.md)：行缓存、转置与合并输出。
- [S16 输出缓存](writeback/s16.md)：十六位结果缓存与容量判断。
- [公共容量判断和行存储](writeback/common.md)：水位比较与行 RAM。
- [写回控制](writeback/writer.md)：DMA 写回描述符及数据握手。
'''
source.write_text(index, encoding='utf-8')
print('Split 22 module tables into five chapters')
