#!/usr/bin/env python3
"""Create editable im2col frontend flowcharts."""
from pathlib import Path
import xml.etree.ElementTree as ET

OUT = Path(__file__).resolve().parent


class Chart:
    def __init__(self, name, height):
        f = ET.Element('mxfile', host='app.diagrams.net', version='24.7.17')
        self.file = f
        page = ET.SubElement(f, 'diagram', name=name, id=name)
        model = ET.SubElement(page, 'mxGraphModel', grid='1', page='1', pageWidth='1100', pageHeight=str(height))
        self.root = ET.SubElement(model, 'root')
        ET.SubElement(self.root, 'mxCell', id='0')
        ET.SubElement(self.root, 'mxCell', id='1', parent='0')

    def shape(self, name, text, x, y, width, height, kind='action', size=None):
        styles = {
            'action': 'rounded=1;absoluteArcSize=1;arcSize=16;fillColor=#e8f0fa;strokeColor=#4c6f96;',
            'decision': 'rhombus;fillColor=#fff1de;strokeColor=#b68949;',
            'end': 'rounded=1;absoluteArcSize=1;arcSize=16;fillColor=#e9f3e8;strokeColor=#628765;',
            'note': 'text;strokeColor=none;fillColor=none;',
        }
        if size is None:
            size = 18 if kind == 'note' else 20
        cell = ET.SubElement(self.root, 'mxCell', id=name, value=text,
            style=styles[kind]+f'whiteSpace=wrap;html=0;fontSize={size};fontStyle=1;align=center;verticalAlign=middle;',
            vertex='1', parent='1')
        ET.SubElement(cell, 'mxGeometry', x=str(x), y=str(y), width=str(width), height=str(height), **{'as':'geometry'})

    def edge(self, ident, source, target, label='', style='', points=()):
        cell = ET.SubElement(self.root, 'mxCell', id=ident, value=label, edge='1', parent='1', source=source, target=target,
            style='endArrow=block;endFill=1;strokeWidth=2;fontSize=20;labelBackgroundColor=#ffffff;'+style)
        geom = ET.SubElement(cell, 'mxGeometry', relative='1', **{'as':'geometry'})
        if points:
            arr = ET.SubElement(geom, 'Array', **{'as':'points'})
            for x, y in points:
                ET.SubElement(arr, 'mxPoint', x=str(x), y=str(y))

    def down(self, a, b, label=''):
        self.edge(a+'_'+b, a, b, label, 'exitX=0.5;exitY=1;entryX=0.5;entryY=0;')

    def right(self, a, b, label=''):
        self.edge(a+'_'+b, a, b, label, 'exitX=1;exitY=0.5;entryX=0;entryY=0.5;')

    def left(self, a, b, label=''):
        self.edge(a+'_'+b, a, b, label, 'exitX=0;exitY=0.5;entryX=1;entryY=0.5;')

    def wait(self, node, y):
        self.edge(node+'_wait', node, node, '否',
            'edgeStyle=none;exitX=0.75;exitY=0.25;entryX=0.75;entryY=0.75;',
            [(760, y+25), (760, y+75)])

    def write(self, name):
        ET.ElementTree(self.file).write(OUT / (name+'.drawio'), encoding='utf-8', xml_declaration=True)


def setup():
    c = Chart('frontend_configuration', 1660)
    c.shape('start','开始配置',420,20,240,55,'end')
    c.shape('cfg','配置接收？',450,130,180,100,'decision')
    c.shape('cfg_note','cfg_valid && cfg_ready',50,145,350,60,'note')
    c.shape('save','保存配置',420,290,240,55)
    c.shape('check','检查配置',420,410,240,55)
    c.shape('good','配置有效？',450,530,180,100,'decision')
    c.shape('bad','记录配置错误',760,552,230,55,'end')
    c.shape('tile','分块接收？',450,730,180,100,'decision')
    c.shape('tile_note','tile_valid && tile_ready',50,745,350,60,'note')
    c.shape('prepare','准备描述符',420,900,240,55)
    c.shape('commit','描述符提交？',450,1020,180,100,'decision')
    c.shape('commit_note','tile_commit',50,1035,350,60,'note')
    c.shape('valid','描述符有效？',450,1200,180,100,'decision')
    c.shape('valid_note','!committing_tile.invalid',40,1215,360,60,'note')
    c.shape('bad_tile','记录分块错误',760,1222,240,55,'end')
    c.shape('finish','准备起始位置',420,1400,240,55,'end')
    for a,b in [('start','cfg'),('cfg','save'),('save','check'),('check','good'),('good','tile'),('tile','prepare'),('prepare','commit'),('commit','valid'),('valid','finish')]:c.down(a,b,'是' if a in ('cfg','good','tile','commit','valid') else '')
    c.right('valid','bad_tile','否')
    c.right('good','bad','否');c.wait('cfg',130);c.wait('tile',730);c.wait('commit',1020)
    c.write('frontend-config-flow')


def select():
    c=Chart('frontend_data_choice', 940)
    c.shape('start','准备当前位置',420,20,240,55,'end')
    c.shape('calculate','计算或复用坐标',420,125,240,55)
    c.shape('range','采样位置\n有效？',450,240,180,100,'decision')
    c.shape('position_signal','address_position_valid',685,185,360,40,'note',size=20)
    c.shape('bounds_note','(0 ≤ iy < input_h)\n& (0 ≤ ix < input_w)\n& (q_current < reduction_len)',
            685,235,360,110,'note',size=20)
    c.shape('reduction_note','reduction_len = KH×KW×group_c\nKH、KW：卷积核高度、宽度',685,365,360,60,'note',size=20)
    c.shape('pad','选择补零输出',80,262,250,55,'end')
    c.shape('hit','已有数据字？',450,455,180,100,'decision')
    c.shape('reuse','使用已有数据字',760,477,250,55,'end')
    c.shape('request','准备读取请求',420,680,240,55,'end')
    c.down('start','calculate');c.down('calculate','range');c.left('range','pad','否');c.down('range','hit','是');c.right('hit','reuse','是');c.down('hit','request','否')
    c.write('frontend-source-flow')


def request():
    c=Chart('frontend_request_response', 1830)
    c.shape('start','准备读取请求',420,20,240,55,'end')
    c.shape('store','请求槽可接收？',450,130,180,100,'decision')
    c.shape('store_note','cache_req_ready',50,145,310,60,'note')
    c.shape('issue','提交缓存请求',420,295,240,55)
    c.shape('port','缓存接收？',450,410,180,100,'decision')
    c.shape('port_note','cache_port_valid && cache_port_ready',35,425,370,60,'note')
    c.shape('response','响应有效？',450,625,180,100,'decision')
    c.shape('response_note','cache_rsp_valid',50,640,310,60,'note')
    c.shape('success','响应成功？',450,820,180,100,'decision')
    c.shape('failure','记录读取错误',760,842,240,55,'end')
    c.shape('data','选择响应数据',420,1010,240,55)
    c.shape('extract','提取并校正样本',420,1120,240,55)
    c.shape('candidate','形成输出候选',420,1230,240,55)
    c.shape('received','响应被接收？',450,1350,180,100,'decision')
    c.shape('received_note','cache_rsp_valid && cache_rsp_ready',25,1365,380,60,'note')
    c.shape('finish','完成响应接收',420,1530,240,55,'end')
    c.down('start','store');c.down('store','issue','是');c.down('issue','port');c.down('port','response','是');c.down('response','success','是');c.right('success','failure','否');c.down('success','data','是');c.down('data','extract');c.down('extract','candidate');c.down('candidate','received');c.down('received','finish','是')
    c.wait('store',130);c.wait('port',410);c.wait('response',625);c.wait('received',1350)
    c.write('frontend-request-flow')


def output():
    c=Chart('frontend_output_advance', 1520)
    c.shape('start','准备输出数据',420,20,240,55,'end')
    c.shape('accept','输出被接收？',450,130,180,100,'decision')
    c.shape('accept_note','wr_valid && wr_ready',50,145,340,60,'note')
    c.shape('hold_note','wr_valid && !wr_ready\n保持输出和位置',50,215,340,55,'note')
    c.shape('last','分块最后一拍？',450,350,180,100,'decision')
    c.shape('last_note','wr_last',50,365,340,60,'note')
    c.shape('done','产生完成脉冲',760,372,240,55,'end')
    c.shape('row','到分块行末？',450,565,180,100,'decision')
    c.shape('next_row','推进到下一行',760,587,240,55,'end')
    c.shape('active','超出有效范围？',450,780,180,100,'decision')
    c.shape('zero','后续输出补零',760,802,240,55,'end')
    c.shape('group','到通道组末？',450,995,180,100,'decision')
    c.shape('tap','推进核位置',760,1017,240,55,'end')
    c.shape('channel','推进组内通道',420,1220,240,55,'end')
    c.down('start','accept');c.down('accept','last','是');c.right('last','done','是');c.down('last','row','否');c.right('row','next_row','是');c.down('row','active','否');c.right('active','zero','是');c.down('active','group','否');c.right('group','tap','是');c.down('group','channel','否');c.wait('accept',130)
    c.write('frontend-output-flow')


if __name__=='__main__':
    setup();select();request();output()
