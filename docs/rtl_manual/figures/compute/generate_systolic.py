#!/usr/bin/env python3
"""Create editable systolic diagrams and export them with Draw.io."""
import argparse
import csv
import os
from pathlib import Path
import subprocess
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
BLUE, BLACK, GRAY, PURPLE = '#087DBA', '#202830', '#596879', '#73509D'
FONT = 'Noto Sans CJK SC'


class Drawing:
    def __init__(self, name, width, height):
        self.file = ET.Element('mxfile', host='app.diagrams.net')
        diagram = ET.SubElement(self.file, 'diagram', name=name)
        model = ET.SubElement(diagram, 'mxGraphModel', grid='1', gridSize='10',
                              page='1', pageWidth=str(width), pageHeight=str(height))
        self.root = ET.SubElement(model, 'root')
        ET.SubElement(self.root, 'mxCell', id='0')
        ET.SubElement(self.root, 'mxCell', id='1', parent='0')
        self.boxes = {}

    def box(self, key, text, x, y, width, height, color=BLACK, fill='#FFFFFF',
            size=22, shape='rect', bold=False, stroke=True):
        style = (f'shape={shape};rounded=0;whiteSpace=wrap;html=0;align=center;'
                 f'verticalAlign=middle;fontFamily={FONT};fontSize={size};'
                 f'fontStyle={int(bold)};fontColor={color};strokeWidth=2;'
                 f'strokeColor={color if stroke else "none"};fillColor={fill};spacing=0;')
        cell = ET.SubElement(self.root, 'mxCell', id=key, value=text, style=style,
                             vertex='1', parent='1')
        ET.SubElement(cell, 'mxGeometry', x=str(x), y=str(y), width=str(width),
                      height=str(height), **{'as': 'geometry'})
        self.boxes[key] = (x, y, width, height)
        return key

    def text(self, key, text, x, y, width, height, size=22, color=BLACK, bold=False):
        return self.box(key, text, x, y, width, height, color, size=size,
                        bold=bold, stroke=False)

    def edge(self, key, source, target, color, start=(.5, 1), end=(.5, 0), points=(), kind=''):
        style = (f'edgeStyle=none;rounded=0;html=0;strokeColor={color};strokeWidth=3;'
                 f'endArrow=block;endFill=1;endSize=12;'
                 f'exitX={start[0]};exitY={start[1]};entryX={end[0]};entryY={end[1]};'
                 'exitPerimeter=0;entryPerimeter=0;')
        cell = ET.SubElement(self.root, 'mxCell', id=key, source=source, target=target,
                             style=style, edge='1', parent='1', dataKind=kind)
        geometry = ET.SubElement(cell, 'mxGeometry', relative='1', **{'as': 'geometry'})
        if points:
            array = ET.SubElement(geometry, 'Array', **{'as': 'points'})
            for x, y in points:
                ET.SubElement(array, 'mxPoint', x=str(x), y=str(y))

    def save(self, path):
        ET.indent(self.file)
        ET.ElementTree(self.file).write(path, encoding='utf-8', xml_declaration=True)


def grid():
    d = Drawing('四行四列数据连接', 1340, 1600)
    d.text('title', '脉动阵列的数据连接', 100, 20, 1140, 50, 34, bold=True)
    d.text('subtitle', '4×4 连接示例；实际默认规模为 16×16', 100, 80, 1140, 34, 23)
    for column in range(4):
        x = 160 + 280 * column
        d.text(f'column_{column}', f'第 {column} 列', x, 128, 180, 30, 25, bold=True)
        for index, (label, color) in enumerate([('初始\n部分和', GRAY), ('装载\n权重', BLACK), ('输入\n数据', BLUE)]):
            center = x + 30 + 60 * index
            d.text(f'label_{column}_{index}', label, center - 35, 168, 70, 55, 22, color)
            d.box(f'in_{column}_{index}', '', center - 6, 238, 12, 12,
                  color, color, shape='ellipse')
    for row in range(4):
        y = 280 + 280 * row
        d.text(f'row_{row}', f'第 {row} 行', 8, y + 16, 120, 35, 25, bold=True)
        for column in range(4):
            d.box(f'pe_{row}_{column}', f'计算单元\nPE[{row},{column}]',
                  160 + 280 * column, y, 180, 180,
                  color='#3E4C59', fill='#F5F7FA', size=27, bold=True)
    for column in range(4):
        for index, color in enumerate([GRAY, BLACK, BLUE]):
            d.edge(f'input_{column}_{index}', f'in_{column}_{index}', f'pe_0_{column}',
                   color, end=((30 + 60 * index) / 180, 0), kind=['sum_input', 'weight_input', 'data_input'][index])
        for row in range(3):
            for name, color, horizontal in [('sum', GRAY, 1 / 6), ('weight', BLACK, .5)]:
                d.edge(f'{name}_{row}_{column}', f'pe_{row}_{column}', f'pe_{row+1}_{column}',
                       color, start=(horizontal, 1), end=(horizontal, 0), kind=name)
        x = 160 + 280 * column
        d.box(f'out_{column}', f'结果 {column}\nsum_out[{column}]', x - 40, 1360, 140, 60,
              color=GRAY, size=22, stroke=False)
        d.edge(f'sum_output_{column}', f'pe_3_{column}', f'out_{column}', GRAY,
               start=(1 / 6, 1), kind='sum_output')
    for row in range(3):
        y = 280 + 280 * row
        for column in range(1, 4):
            gap = 160 + 280 * column - 50
            d.edge(f'data_{row}_{column}', f'pe_{row}_{column}', f'pe_{row+1}_{column-1}', BLUE,
                   start=(0, 2 / 3), end=(1, 1 / 3),
                   points=[(gap, y + 120), (gap, y + 340)], kind='data')
        for side, cx, cy in [('left', 80, y + 120), ('right', 1260, y + 340)]:
            key = f'wrap_{side}_{row}'
            d.box(key, str(row + 1), cx - 22, cy - 22, 44, 44,
                  color=BLUE, size=25, shape='ellipse', bold=True)
            d.text(key + '_label', '回绕连接', cx - 50, cy + 30, 100, 30, 22, BLUE)
        d.edge(f'wrap_out_{row}', f'pe_{row}_0', f'wrap_left_{row}', BLUE,
               start=(0, 2 / 3), end=(1, .5), kind='data_wrap_out')
        d.edge(f'wrap_in_{row}', f'wrap_right_{row}', f'pe_{row+1}_3', BLUE,
               start=(0, .5), end=(1, 1 / 3), kind='data_wrap_in')
    for i, (color, label) in enumerate([(BLUE, '输入数据：跨行向左移动'),
                                       (BLACK, '预取权重：同列向下装载'),
                                       (GRAY, '部分和：同列向下累加')]):
        d.text(f'legend_{i}', label, 40 + i * 430, 1460, 400, 35, 22, color, True)
    d.text('wrap_note', '同号圆端点表示同一条内部连线：第 0 列的数据送至下一行末列。',
           40, 1510, 1260, 32, 22)
    d.text('path_note', '输入 0 的路径：PE[0,0] → PE[1,3] → PE[2,2] → PE[3,1]',
           40, 1550, 1260, 32, 22, BLUE)
    return d


def cell_control():
    d = Drawing('双权重寄存器与逐行启用', 1480, 1000)
    d.text('title', '计算单元的双权重寄存器与逐行控制', 40, 18, 1400, 46, 32, bold=True)
    d.text('load_signal', '权重装载请求\nstore_weight_req', 30, 147, 230, 70, 27, PURPLE)
    d.text('row_permission', '本行装载许可 Lr', 280, 80, 240, 50, 27, PURPLE)
    d.box('and', '&', 378, 160, 44, 44, PURPLE, '#F0EAF7', 27, 'ellipse', True)
    d.edge('global_load', 'load_signal', 'and', PURPLE, (1, .5), (0, .5))
    d.edge('row_load', 'row_permission', 'and', PURPLE)
    d.text('weight_in', '本列装载权重\nweight_in', 30, 275, 200, 70, 27)
    d.box('prefetch', '预取权重寄存器\nweight_prefetch', 290, 260, 220, 100, fill='#EEEEEE', size=27)
    d.box('active', '工作权重寄存器\nweight_active', 590, 260, 220, 100, fill='#EEEEEE', size=27)
    d.text('commit', '本行提交使能 Cr\nrow_commit_weight\n接 commit_weight', 900, 260, 320, 100, 27, PURPLE)
    d.text('weight_out', '预取权重输出\nweight_out', 280, 420, 240, 70, 27)
    d.edge('load_enable', 'and', 'prefetch', PURPLE)
    d.edge('weight_input', 'weight_in', 'prefetch', BLACK, (1, .5), (0, .5))
    d.edge('prefetch_to_active', 'prefetch', 'active', BLACK, (1, .5), (0, .5))
    d.edge('commit_active', 'commit', 'active', PURPLE, (0, .5), (1, .5))
    d.edge('prefetch_down', 'prefetch', 'weight_out', BLACK)
    d.text('data_in', '输入数据\ndata_in', 30, 580, 200, 70, 27, BLUE)
    d.box('data_reg', '输入数据寄存器\ndata_reg', 290, 565, 220, 100, BLUE, '#D5E9FD', 27)
    d.box('multiply', '×', 650, 565, 100, 100, BLACK, size=44, shape='ellipse')
    d.text('data_out', '寄存数据输出\ndata_out', 280, 725, 240, 70, 27, BLUE)
    d.edge('data_input', 'data_in', 'data_reg', BLUE, (1, .5), (0, .5))
    d.edge('registered_data', 'data_reg', 'multiply', BLUE, (1, .5), (0, .5))
    d.edge('data_down', 'data_reg', 'data_out', BLUE)
    d.edge('active_weight', 'active', 'multiply', BLACK)
    d.text('sum_in', '上行部分和\nsum_in', 30, 870, 200, 70, 27, GRAY)
    d.box('sum_reg', '部分和寄存器\nsum_reg', 290, 855, 220, 100, GRAY, '#F1F4F7', 27)
    d.box('add', '+', 1000, 855, 100, 100, GRAY, size=44, shape='ellipse')
    d.text('sum_out', '部分和输出\nsum_out', 1240, 870, 200, 70, 27, GRAY)
    d.edge('sum_input', 'sum_in', 'sum_reg', GRAY, (1, .5), (0, .5))
    d.edge('registered_sum', 'sum_reg', 'add', GRAY, (1, .5), (0, .5))
    d.edge('product', 'multiply', 'add', GRAY, (1, .5), (.5, 0), [(1050, 615)])
    d.edge('result', 'add', 'sum_out', GRAY, (1, .5), (0, .5))
    d.text('implementation', '寄存器在 clk 上升沿更新\np_exchange_weights=0\n乘加结果直接输出',
           850, 410, 550, 110, 27)
    return d


def row_control(records):
    d = Drawing('逐行权重控制的空间快照', 900, 1650)
    d.text('title', '逐行权重控制的空间快照', 30, 18, 840, 50, 30, bold=True)
    d.text('scenario', 'rst_n=1；初始相位均为 0，当前块已预取。\nweight_commit 仅在 E0 为 1，store_weight_req 在 E0–E3 保持 1。',
           30, 78, 840, 65, 19)
    d.text('load_title', '预取权重寄存器：本次上升沿写入', 40, 155, 820, 40, 23, PURPLE, True)
    d.text('active_title', '工作权重寄存器：本次上升沿提交与此前已提交的行', 40, 865, 820, 40, 23, PURPLE, True)
    for group in ('load', 'active'):
        for edge, record in enumerate(records):
            top = (230 if group == 'load' else 940) + (edge // 2) * 300
            left = 90 + (edge % 2) * 400
            d.text(f'{group}_edge_{edge}', f'E{edge} 上升沿', left, top - 38, 280, 32, 22, bold=True)
            d.text(f'{group}_col_label_{edge}', '列号', left + 13, top + 4, 45, 28, 19)
            for column in range(4):
                d.text(f'{group}_col_{edge}_{column}', str(column), left + 65 + column * 54,
                       top + 4, 50, 28, 19, bold=True)
            for row in range(4):
                y = top + 38 + row * 54
                d.text(f'{group}_row_{edge}_{row}', f'行 {row}', left, y, 60, 50, 19)
                if group == 'load':
                    selected = bool(int(record[f'load{row}']))
                    fill = PURPLE if selected else '#FFFFFF'
                else:
                    now = bool(int(record[f'commit{row}']))
                    previous = any(int(records[i][f'commit{row}']) for i in range(edge))
                    fill = PURPLE if now else ('#DDD0ED' if previous else '#FFFFFF')
                foreground = '#FFFFFF' if fill == PURPLE else BLACK
                for column in range(4):
                    d.box(f'{group}_pe_{edge}_{row}_{column}', 'PE',
                          left + 65 + column * 54, y, 50, 50,
                          color=foreground, fill=fill, size=19, bold=True)
                    cell = d.root[-1]
                    cell.set('style', cell.get('style').replace(f'strokeColor={foreground}', 'strokeColor=#6A7180'))
    d.text('load_legend', '紫色：Lr=1，本次上升沿写入预取寄存器；\n白色：本次上升沿不写入。', 60, 795, 780, 55, 19)
    d.text('active_legend', '深紫：Cr=1，本次上升沿提交；浅紫：此前已提交并保持；\n白色：尚未提交。', 60, 1505, 780, 55, 19)
    d.text('note', 'Lr = row_load_enable；Cr = row_commit_weight。\n每幅图的四行四列对应同一物理阵列。',
           60, 1570, 780, 55, 19)
    return d


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--create', action='store_true')
    parser.add_argument('--drawio', type=Path, default=Path('/home/yusen/.local/opt/drawio/drawio-v32.7.4.AppImage'))
    names = ('systolic-grid', 'systolic-cell-control', 'systolic-row-control')
    parser.add_argument('--only', choices=names, action='append', help='仅处理指定图；可重复指定')
    args = parser.parse_args()
    names = tuple(args.only or names)
    if args.create:
        for name in names:
            if (HERE / f'{name}.drawio').exists():
                parser.error(f'{name}.drawio 已存在，请保留并编辑当前图源。')
        with (ROOT / 'build/systolic_diagram_review/control.csv').open() as stream:
            records = list(csv.DictReader(stream))
        assert len(records) == 4
        builders = {'systolic-grid': grid, 'systolic-cell-control': cell_control,
                    'systolic-row-control': lambda: row_control(records)}
        for name in names:
            builders[name]().save(HERE / f'{name}.drawio')
    for name in names:
        for extension in ('svg', 'png'):
            command = ['xvfb-run', '-a', str(args.drawio), '--disable-update', '--disable-gpu',
                       '--ozone-platform=x11', '-x', '-f', extension, '-b', '20']
            if extension == 'png':
                command += ['-s', '2']
            log_path = ROOT / f'build/systolic_diagram_review/export-{name}-{extension}.log'
            log_path.parent.mkdir(parents=True, exist_ok=True)
            with log_path.open('w') as log:
                subprocess.run(command + ['-o', str(HERE / f'{name}.{extension}'), str(HERE / f'{name}.drawio')],
                               stdout=log, stderr=subprocess.STDOUT,
                               env=dict(os.environ, GTK_THEME='Adwaita'), check=True)
            print(HERE / f'{name}.{extension}')


if __name__ == '__main__':
    main()
