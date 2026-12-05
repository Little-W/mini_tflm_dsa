#!/usr/bin/env python3
"""Build the editable-source and payload index for measured long waveforms."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TARGET = ROOT / 'docs/rtl_manual/timing/long-scenarios-assets.md'
NAMES = {'dma-cold-hit': '冷缓存与连续命中', 'dma-error-recovery': '错误排空与恢复',
         'npu-gemm-conv': 'NPU连续计算'}


def main():
    lines = ['# 长时序图源与数据索引', '', '[返回完整场景说明](long-scenarios.md)', '',
             '所有阶段图均来自完整记录中的连续周期。每张图的标题和周期编号保持独立，数据标号在本图内解释。完整图通过SVG或离线页面滚动查看，阶段图另外提供PNG。', '',
             '| 场景 | 周期 | 阶段 | PNG | SVG | 图源 | 离线页面 | 数值映射 |',
             '| --- | --- | --- | --- | --- | --- | --- | --- |']
    for kind in ('long_dma', 'long_compute'):
        report = json.loads((ROOT / f'build/timing_examples/long_render/{kind}-wave-check.json').read_text())
        for row in report['figures']:
            source = ROOT / row['source']
            diagram = json.loads(source.read_text())
            name = source.stem
            prefix = '../figures/timing/' + name
            raster = '—' if row['full'] else f'[PNG]({prefix}.png)'
            lines.append(f'| {NAMES[row["case"]]} | C{row["first_cycle"]}至C{row["last_cycle"]} | '
                         f'{diagram["head"]["text"]} | {raster} | [SVG]({prefix}.svg) | '
                         f'[JSON5]({prefix}.json5) | [HTML]({prefix}.html) | [数据]({prefix}.data.json) |')
    lines += ['', '## 边界采样标记', '',
              '下表给出局部窗口中仅占半周期的多位信号采样。图中以字母标出该采样位置，位向量按十六进制列出。', '',
              '| 图形 | 标记 | 信号 | 采样位置 | 位向量值 |', '| --- | --- | --- | --- | --- |']
    for kind in ('long_dma', 'long_compute'):
        report = json.loads((ROOT / f'build/timing_examples/long_render/{kind}-wave-check.json').read_text())
        for row in report['figures']:
            source = ROOT / row['source']
            diagram = json.loads(source.read_text())
            mapping = json.loads(source.with_suffix('.data.json').read_text())
            contract = json.loads((ROOT / f'build/timing_examples/{kind}/trace_contract.json').read_text())
            case = next(item for item in contract['cases'] if item['id'] == row['case'])
            for lane in diagram['signal']:
                if not isinstance(lane, dict) or not lane.get('node'):
                    continue
                candidates = [signal for signal in case['signals']
                              if signal['name'] == lane['name'] or signal['name'].rsplit('.', 1)[-1] == lane['name']]
                assert len(candidates) == 1
                signal = candidates[0]
                for index, marker in enumerate(lane['node']):
                    if marker == '.':
                        continue
                    value = mapping[signal['column']][marker]
                    cycle = row['first_cycle'] + index // 2
                    phase = 'PRE' if index % 2 == 0 else 'POST'
                    hexadecimal = f'0x{value:0{(int(signal["width"])+3)//4}X}'
                    lines.append(f'| {source.stem} | {marker} | `{lane["name"]}` | C{cycle} {phase} | `{hexadecimal}` |')
    TARGET.write_text('\n'.join(lines) + '\n')
    print(TARGET)


if __name__ == '__main__':
    main()
