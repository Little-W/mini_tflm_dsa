from pathlib import Path
import re

root = Path(__file__).resolve().parents[3]
log = (root / 'build/timing_examples/frontend/simulation.log').read_text()
rows = {}
for line in log.splitlines():
    match = re.match(r'SAMPLE (replace|cancel|future) ([0-7]) (.*)', line)
    if match:
        key = (match.group(1), int(match.group(2)))
        if key in rows:
            raise SystemExit(f'重复的采样记录：{key}')
        rows[key] = dict(re.findall(r'(\w+)=([0-9a-fA-F]+)', match.group(3)))

checked = 0
unspecified = 0
for case in ('replace', 'cancel', 'future'):
    source = (root / f'docs/rtl_manual/figures/timing/frontend-{case}.json5').read_text()
    for name, wave, data in re.findall(
        r"name: '([^']+)', wave: '([^']+)'(?:, data: \[([^]]+)\])?", source
    ):
        if name == 'i_clk':
            if wave != 'P...' or "period: 2" not in source:
                raise SystemExit(f'{case} 时钟格式不受支持')
            expanded = [1, 0] * 4
        else:
            expanded = []
            value = None
            labels = iter(re.findall(r"'([^']+)'", data))
            for char in wave:
                if char == '.':
                    pass
                elif char in '=23456789':
                    value = int(next(labels), 0)
                elif char == 'x':
                    value = None
                else:
                    value = int(char)
                expanded.append(value)
        if len(expanded) != 8:
            raise SystemExit(f'{case} {name} 的时序长度不是八格')
        for tick, expected in enumerate(expanded):
            record = rows.get((case, tick))
            if record is None or name not in record:
                raise SystemExit(f'{case} {name} 在位置 {tick} 缺少采样记录')
            if expected is None:
                if name != 'o_address' or tick not in (0, 1):
                    raise SystemExit(f'{case} {name} 在位置 {tick} 的值未指定')
                unspecified += 1
                continue
            actual_value = int(record[name], 16 if name in ('i_address', 'o_address') else 10)
            if actual_value != expected:
                raise SystemExit(f'{case} {name} {tick}: 图={expected}, 仿真={actual_value}')
            checked += 1
print(f'已核对 {checked} 个信号值；{unspecified} 个地址值未指定')
