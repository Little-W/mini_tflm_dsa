#!/usr/bin/env python3
"""Generate editable writeback diagrams from the reviewed RTL conditions."""
from pathlib import Path
import xml.etree.ElementTree as E

HERE = Path(__file__).resolve().parent


def transfer_flow(kind):
    return {
        'title': f'{kind} 输出缓存：单个存储体的读写示例',
        'steps': [
            ('action', '等待 in_valid\n并检查写入存储体', None, None),
            ('decision', 'in_valid &&\n!write_bank_blocked？', '是', '本周期不写入\n上游应先检查容量'),
            ('action', '在上升沿写入结果行', None, None),
            ('decision', 'in_tile_done = 1？', '是', '递增写入行号\n等待下一结果行'),
            ('action', '保存行数\n置位 bank_ready', None, None),
            ('decision', 'start_stream = 1？', '是', '等待待读存储体就绪\n且输出通路空闲'),
            ('action', '发起行 RAM 同步读取', None, None),
            ('decision', 'data_valid = 1？', '是', '等待读取数据有效'),
            ('action', '选择输出数据与字节掩码', None, None),
            ('decision', 'output_ready = 1？', '是', '保持 output_valid 和数据\n等待下游接收'),
            ('decision', '当前行最后一次传输？', '是', '递增 beat_idx\n继续输出当前行'),
            ('action', '产生 output_row_switch', None, None),
            ('decision', '当前存储体最后一行？', '是', '递增 read_ptr\n发起下一行读取'),
            ('action', '清除 bank_ready\n切换到下一存储体', None, None),
        ],
    }


FLOWS = {
    's8-linear-data-flow': transfer_flow('S8 线性实现'),
    's16-data-flow': transfer_flow('S16'),
    'watermark-mode-flow': {
        'title': 'fifo_bank_watermark：容量比较方式',
        'steps': [
            ('action', '选择实例化的容量比较方式', None, None),
            ('decision', '使用预计算阈值？', '否', 'fifo_ready_threshold\n比较计数、阈值和部分写入'),
            ('decision', '参数允许并行比较？', '是', '限制预留数量\n计算阈值并比较'),
            ('action', '并行计算存储体数量\n预留数量与部分写入', None, None),
            ('decision', '部分写入使计数回绕？', '否', 'o_full = 0'),
            ('action', '按预留数量选择比较结果\n详见并行比较输出图', None, None),
        ],
    },
    'watermark-reserve-flow': {
        'title': 'fifo_bank_watermark：并行比较的输出选择',
        'steps': [
            ('action', '组合计算数量、预留\n以及部分写入条件', None, None),
            ('decision', '部分写入使计数回绕？', '否', 'o_full = 0'),
            ('decision', 'i_reserve = 0？', '否', '占用大于 p_banks−1？\n结果送至 o_full'),
            ('decision', '预留量达到存储体总数？', '否', '有占用：o_full = 1\n无占用：o_full = 0'),
            ('decision', '占用与预留总量\n超过存储体总数？', '是', 'o_full = 0'),
            ('action', 'o_full = 1', None, None),
        ],
    },
}


def create(name, spec):
    mx = E.Element('mxfile', host='app.diagrams.net')
    diagram = E.SubElement(mx, 'diagram', name=spec['title'])
    model = E.SubElement(diagram, 'mxGraphModel', page='1', pageWidth='1300',
                         pageHeight=str(300 + 185 * len(spec['steps'])))
    root = E.SubElement(model, 'root')
    E.SubElement(root, 'mxCell', id='0')
    E.SubElement(root, 'mxCell', id='1', parent='0')

    def vertex(identifier, text, x, y, width, height, style):
        cell = E.SubElement(root, 'mxCell', id=identifier, value=text, parent='1',
                            vertex='1', style=style)
        E.SubElement(cell, 'mxGeometry', x=str(x), y=str(y), width=str(width),
                     height=str(height), **{'as': 'geometry'})

    def edge(identifier, source, target):
        cell = E.SubElement(root, 'mxCell', id=identifier, edge='1', parent='1',
                            source=source, target=target,
                            style='edgeStyle=none;endArrow=block;strokeWidth=2;')
        E.SubElement(cell, 'mxGeometry', relative='1', **{'as': 'geometry'})

    styles = {
        'title': 'text;html=1;align=left;fontSize=24;fontStyle=1;',
        'action': 'rounded=1;whiteSpace=wrap;html=1;fillColor=#e5f0fa;strokeColor=#4878a1;fontSize=22;',
        'decision': 'rhombus;whiteSpace=wrap;html=1;fillColor=#fff2df;strokeColor=#bc873a;fontSize=22;',
        'side': 'rounded=1;whiteSpace=wrap;html=1;fillColor=#f9d5d9;strokeColor=#a84350;fontSize=22;',
        'label': 'text;html=1;fontSize=19;',
    }
    vertex('title', spec['title'], 20, 15, 1100, 45, styles['title'])
    for index, (kind, text, onward, side) in enumerate(spec['steps']):
        y = 100 + index * 185
        if kind == 'decision':
            wide_condition = index == 1 and name in ('s8-linear-data-flow', 's16-data-flow')
            vertex(f'n{index}', text, 400 if wide_condition else 430, y,
                   400 if wide_condition else 340, 120, styles[kind])
            vertex(f's{index}', side, 900, y + 15, 320, 90, styles['side'])
            edge(f'es{index}', f'n{index}', f's{index}')
            vertex(f'ls{index}', '否' if onward == '是' else '是', 800, y + 26, 45, 26, styles['label'])
            vertex(f'ld{index}', onward, 615, y + 135, 45, 26, styles['label'])
        else:
            vertex(f'n{index}', text, 430, y + 15, 340, 90, styles[kind])
        if index:
            edge(f'e{index}', f'n{index-1}', f'n{index}')
    E.indent(mx)
    E.ElementTree(mx).write(HERE / (name + '.drawio'), encoding='utf-8', xml_declaration=True)


if __name__ == '__main__':
    for name, spec in FLOWS.items():
        create(name, spec)
