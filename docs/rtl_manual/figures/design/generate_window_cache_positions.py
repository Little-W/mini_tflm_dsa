#!/usr/bin/env python3
"""生成窗口缓存示例中的输入、输出与通道位置图。"""

from pathlib import Path
from xml.etree import ElementTree as ET


OUTPUT = Path(__file__).with_name('window-cache-positions.drawio')
FONT = 'Noto Sans CJK SC'
INK = '#1E344A'
BLUE = '#155A92'


def add(root, ident, value, x, y, width, height, *, fill='none',
        stroke='none', color=INK, size=22, bold=False):
    style = (f'shape=rect;rounded=0;whiteSpace=wrap;html=0;align=center;'
             f'verticalAlign=middle;fontFamily={FONT};fontSize={size};'
             f'fontStyle={int(bold)};fontColor={color};fillColor={fill};'
             f'strokeColor={stroke};strokeWidth=2;spacing=0;')
    cell = ET.SubElement(root, 'mxCell', id=ident, value=value, style=style,
                         vertex='1', parent='1')
    ET.SubElement(cell, 'mxGeometry', x=str(x), y=str(y), width=str(width),
                  height=str(height), **{'as': 'geometry'})


def make_figure():
    file = ET.Element('mxfile', host='app.diagrams.net')
    page = ET.SubElement(file, 'diagram', name='一次取数的位置')
    model = ET.SubElement(page, 'mxGraphModel', grid='1', gridSize='10',
                          page='1', pageWidth='1050', pageHeight='1190',
                          background='#ffffff')
    root = ET.SubElement(model, 'root')
    ET.SubElement(root, 'mxCell', id='0')
    ET.SubElement(root, 'mxCell', id='1', parent='0')
    add(root, 'title', '一次卷积取数的位置', 30, 20, 990, 55, size=32, bold=True)
    add(root, 'scenario', '输入 5×5、8 个 INT8 通道；卷积核 3×3；输出 3×3。\n步长和膨胀系数均为 1，无补零。',
        50, 85, 950, 65, size=20)
    add(root, 'numbering', '编号均从 0 开始；坐标按（行号，列号）表示。',
        50, 155, 950, 30, size=19)
    add(root, 'input_title', '输入图：格内为像素编号', 60, 205, 440, 35, size=23, bold=True)
    add(root, 'output_title', '输出图：格内为输出位置', 555, 205, 440, 35, size=23, bold=True)
    add(root, 'input_cols', '输入列号 ix', 130, 250, 350, 30, size=19)
    for col in range(5):
        add(root, f'in_col_{col}', str(col), 125 + col * 76, 285, 70, 30, size=20, bold=True)
    add(root, 'input_rows', '输入\n行号\niy', 25, 425, 65, 90, size=19)
    for row in range(5):
        add(root, f'in_row_{row}', str(row), 85, 320 + row * 76, 35, 70, size=20, bold=True)
        for col in range(5):
            selected = (row, col) == (2, 3)
            in_window = 1 <= row <= 3 and 1 <= col <= 3
            add(root, f'pixel_{row}_{col}', str(row * 5 + col),
                125 + col * 76, 320 + row * 76, 70, 70,
                fill=BLUE if selected else '#DCECF9' if in_window else '#FFFFFF',
                stroke='#718BA3', color='#FFFFFF' if selected else INK, size=24, bold=selected)
    add(root, 'input_note', '浅蓝：当前 3×3 窗口\n深蓝：输入位置 (2,3)，像素编号 13',
        60, 715, 450, 60, size=19)
    add(root, 'relation', '当前输出位置 (oy, ox) = (1,1)，展开矩阵行号 p = 4\n卷积核位置 (ky, kx) = (1,2)，输入位置 (2,3)，展开矩阵列号 q = 43',
        45, 800, 960, 75, fill='#F4F8FC', stroke='#91AFC5', size=20)
    add(root, 'output_cols', '输出列号 ox', 610, 250, 330, 30, size=19)
    for col in range(3):
        add(root, f'out_col_{col}', str(col), 630 + col * 105, 285, 95, 30, size=20, bold=True)
    add(root, 'output_rows', '输出\n行号\noy', 530, 410, 65, 90, size=19)
    for row in range(3):
        add(root, f'out_row_{row}', str(row), 590, 320 + row * 105, 35, 95, size=20, bold=True)
        for col in range(3):
            selected = (row, col) == (1, 1)
            add(root, f'output_{row}_{col}', f'p = {row * 3 + col}',
                630 + col * 105, 320 + row * 105, 95, 95,
                fill=BLUE if selected else '#FFFFFF', stroke='#718BA3',
                color='#FFFFFF' if selected else INK, size=23, bold=selected)
    add(root, 'output_note', '深蓝：当前输出位置 (1,1)', 565, 660, 410, 35, size=19)
    add(root, 'channel_title', '输入像素 13 的通道编号（深蓝为通道 3）', 80, 900, 890, 40, size=22, bold=True)
    for channel in range(8):
        add(root, f'channel_{channel}', str(channel), 165 + channel * 91, 950, 80, 65,
            fill=BLUE if channel == 3 else '#FFFFFF', stroke='#718BA3',
            color='#FFFFFF' if channel == 3 else INK, size=24, bold=channel == 3)
    add(root, 'address', '像素编号 13 → 元素编号 13×8+3 = 107\n字节地址 0x1000+107 = 0x106B',
        60, 1040, 930, 75, size=22, bold=True)
    return file


if __name__ == '__main__':
    if OUTPUT.exists():
        raise FileExistsError(f'请保留已有图源：{OUTPUT}')
    drawing = make_figure()
    ET.indent(drawing)
    ET.ElementTree(drawing).write(OUTPUT, encoding='utf-8', xml_declaration=True)
