#!/usr/bin/env python3
"""Generate editable Draw.io illustrations for the writeback manual."""
from pathlib import Path
from xml.etree.ElementTree import Element, SubElement, ElementTree

ROOT = Path(__file__).resolve().parent


def make(name, title, nodes, edges):
    doc = Element('mxfile', host='app.diagrams.net')
    page = SubElement(doc, 'diagram', id=name, name=title)
    model = SubElement(page, 'mxGraphModel', dx='1400', dy='700', grid='1', gridSize='10', page='1', pageWidth='1400', pageHeight='700', background='#ffffff')
    root = SubElement(model, 'root')
    SubElement(root, 'mxCell', id='0')
    SubElement(root, 'mxCell', id='1', parent='0')
    for ident, label, x, y, width, height, color in nodes:
        cell = SubElement(root, 'mxCell', id=ident, value=label, vertex='1', parent='1', style=f'rounded=1;arcSize=14;whiteSpace=wrap;html=1;fillColor={color};strokeColor=#374151;strokeWidth=2;fontColor=#17202a;fontSize=19;fontFamily=Arial;spacing=12;')
        SubElement(cell, 'mxGeometry', x=str(x), y=str(y), width=str(width), height=str(height), **{'as': 'geometry'})
    for index, (source, target, exit_y, entry_y) in enumerate(edges):
        cell = SubElement(root, 'mxCell', id=f'e{index}', edge='1', parent='1', source=source, target=target, style=f'edgeStyle=none;rounded=0;html=1;strokeColor=#34495e;strokeWidth=2;endArrow=block;endFill=1;exitX=1;exitY={exit_y};entryX=0;entryY={entry_y};')
        SubElement(cell, 'mxGeometry', relative='1', **{'as': 'geometry'})
    ElementTree(doc).write(ROOT / f'{name}.drawio', encoding='utf-8', xml_declaration=True)


BLUE = '#d7e9f5'
YELLOW = '#fff1c9'
GREEN = '#cce8ce'
PINK = '#ffd8db'

make('overview', '写回总体', [
    ('acc','累加结果与偏置',40,255,180,90,BLUE),
    ('q','vec_requant\n重新量化与限幅',280,255,220,90,YELLOW),
    ('s8','vec_s8_to_fifo\nINT8 缓冲',610,110,220,90,BLUE),
    ('s16','vec_s16_to_fifo\nINT16 缓冲',610,400,220,90,BLUE),
    ('writer','oa_writer\n描述符与写数据',940,255,220,90,YELLOW),
    ('dma','共享 DMA\n写回',1220,255,150,90,GREEN),
], [('acc','q',.5,.5),('q','s8',.25,.5),('q','s16',.75,.5),('s8','writer',.5,.25),('s16','writer',.5,.75),('writer','dma',.5,.5)])

make('requant', '量化数据通路', [
    ('input','普通输入向量',40,240,200,100,BLUE),
    ('buffer','分时：requant_group_buffer\n并行：直接输入',310,240,240,100,BLUE),
    ('lane','requant_compute_lane\n乘法、移位、舍入、裁剪',620,240,300,100,YELLOW),
    ('out','结果向量\nS8 / S16',1010,240,190,100,GREEN),
    ('param','参数装载与参数存储\n乘数、移位量',310,60,240,100,PINK),
    ('dw','深度卷积请求\n并行配置',310,420,240,100,BLUE),
], [('input','buffer',.5,.5),('buffer','lane',.5,.5),('param','lane',.5,.25),('dw','lane',.5,.75),('lane','out',.5,.5)])

make('s8', 'INT8 结果缓存', [
    ('in','输入行\nin_valid / tile_done',40,240,220,100,BLUE),
    ('mem','存储体与行 RAM\n按 tile_done 提交',340,240,250,100,BLUE),
    ('read','线性或转置 / 合并\n数据及字节掩码',670,240,280,100,YELLOW),
    ('out','valid / ready\n输出数据拍',1040,240,220,100,GREEN),
], [('in','mem',.5,.5),('mem','read',.5,.5),('read','out',.5,.5)])

make('s16', 'INT16 结果缓存', [
    ('in','INT16 输入行',40,240,200,100,BLUE),
    ('mem','行 RAM 与存储体\n完成后可读取',320,240,260,100,BLUE),
    ('pack','按总线宽度选取\n每元素两个字节掩码',660,240,270,100,YELLOW),
    ('out','valid / ready\n输出数据拍',1010,240,220,100,GREEN),
], [('in','mem',.5,.5),('mem','pack',.5,.5),('pack','out',.5,.5)])

make('writer', '输出写回控制', [
    ('fifo','FIFO 请求与数据',40,240,200,100,BLUE),
    ('desc','分块地址与描述符\n请求 DMA 授予',320,240,260,100,YELLOW),
    ('send','传递数据和掩码\n等待 dma_done',660,240,260,100,YELLOW),
    ('done','推进分块或报告\noa_calc_over',1000,240,240,100,GREEN),
], [('fifo','desc',.5,.5),('desc','send',.5,.5),('send','done',.5,.5)])

make('common', '存储容量与行存储', [
    ('count','已完成存储体数量\n部分写入与预留',40,240,260,100,BLUE),
    ('mark','fifo_bank_watermark\n容量比较',400,240,260,100,YELLOW),
    ('full','o_full\n容量不足',760,240,220,100,PINK),
    ('ram','vec_s8_fifo_row_ram\n独立的同步行存储',1020,240,300,100,BLUE),
], [('count','mark',.5,.5),('mark','full',.5,.5)])
