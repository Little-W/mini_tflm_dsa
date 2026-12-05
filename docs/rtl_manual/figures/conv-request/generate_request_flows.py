#!/usr/bin/env python3
"""Generate editable request-path control diagrams."""
from pathlib import Path
import xml.etree.ElementTree as ET

OUT = Path(__file__).resolve().parent


class Chart:
    def __init__(self, name, height):
        self.file = ET.Element('mxfile', host='app.diagrams.net')
        page = ET.SubElement(self.file, 'diagram', name=name, id=name)
        model = ET.SubElement(page, 'mxGraphModel', grid='1', page='1', pageWidth='1100', pageHeight=str(height))
        self.root = ET.SubElement(model, 'root')
        ET.SubElement(self.root, 'mxCell', id='0')
        ET.SubElement(self.root, 'mxCell', id='1', parent='0')

    def shape(self, ident, text, x, y, width=250, height=60, kind='action'):
        styles = {'action':'rounded=1;fillColor=#e8f0fa;strokeColor=#4c6f96;',
                  'decision':'rhombus;fillColor=#fff1de;strokeColor=#b68949;',
                  'end':'rounded=1;fillColor=#e9f3e8;strokeColor=#628765;',
                  'note':'text;strokeColor=none;fillColor=none;'}
        size = 18 if kind=='note' else 20
        cell = ET.SubElement(self.root, 'mxCell', id=ident, value=text, vertex='1', parent='1',
                             style=styles[kind]+f'whiteSpace=wrap;html=0;fontSize={size};fontStyle=1;align=center;verticalAlign=middle;')
        ET.SubElement(cell,'mxGeometry',x=str(x),y=str(y),width=str(width),height=str(height),**{'as':'geometry'})

    def edge(self, ident, source, target, label='', style='', points=()):
        cell=ET.SubElement(self.root,'mxCell',id=ident,edge='1',parent='1',source=source,target=target,value=label,
                           style='endArrow=block;endFill=1;strokeWidth=2;fontSize=20;labelBackgroundColor=#ffffff;'+style)
        geo=ET.SubElement(cell,'mxGeometry',relative='1',**{'as':'geometry'})
        if points:
            arr=ET.SubElement(geo,'Array',**{'as':'points'})
            for x,y in points: ET.SubElement(arr,'mxPoint',x=str(x),y=str(y))

    def down(self, source, target, label=''):
        self.edge(source+'_'+target,source,target,label,'exitX=0.5;exitY=1;entryX=0.5;entryY=0;')

    def right(self, source, target, label=''):
        self.edge(source+'_'+target,source,target,label,'exitX=1;exitY=0.5;entryX=0;entryY=0.5;')

    def wait(self, node, y, side='left'):
        if side == 'right':
            self.edge(node+'_wait',node,node,'否','edgeStyle=none;exitX=0.75;exitY=0.25;entryX=0.75;entryY=0.75;',[(850,y+25),(850,y+75)])
        else:
            self.edge(node+'_wait',node,node,'否','edgeStyle=none;exitX=0.25;exitY=0.25;entryX=0.25;entryY=0.75;',[(120,y+25),(120,y+75)])

    def save(self, name):
        ET.ElementTree(self.file).write(OUT/(name+'.drawio'),encoding='utf-8',xml_declaration=True)


def guard_word():
    c=Chart('guard_word',1600)
    c.shape('prep','PREP：准备允许字节',400,20,300)
    c.shape('allowed','存在允许字节？',440,145,220,100,'decision')
    c.shape('empty','转入 OUT',770,165,220,60,'end')
    c.shape('ar','WORD_AR：发出地址',400,330,300)
    c.shape('ready','地址被接收？',440,455,220,100,'decision')
    c.shape('ready_note','m_arvalid && m_arready',735,475,330,60,'note')
    c.shape('read','WORD_R：等待响应',400,645,300)
    c.shape('response','响应被接收？',440,770,220,100,'decision')
    c.shape('response_note','m_rvalid && m_rready',735,790,330,60,'note')
    c.shape('save','保存数据并累计错误',400,960,300)
    c.shape('done','本字处理完成？',440,1085,220,100,'decision')
    c.shape('again','继续 WORD_AR',770,1105,220,60,'end')
    c.shape('out','转入 OUT',400,1275,300,60,'end')
    c.down('prep','allowed');c.right('allowed','empty','否');c.down('allowed','ar','是')
    c.down('ar','ready');c.wait('ready',455);c.down('ready','read','是')
    c.down('read','response');c.wait('response',770);c.down('response','save','是')
    c.down('save','done');c.right('done','again','否');c.down('done','out','是');c.save('guard-word-flow')


def guard_output():
    c=Chart('guard_output',850)
    c.shape('out','OUT：提供输出字',400,20,300)
    c.shape('accept','上游接收？',440,145,220,100,'decision')
    c.shape('accept_note','s_rvalid && s_rready',45,160,330,60,'note')
    c.shape('last','本次最后一字？',440,350,220,100,'decision')
    c.shape('idle','返回 IDLE',770,370,220,60,'end')
    c.shape('next','更新地址和拍数',400,555,300)
    c.shape('prep','返回 PREP',400,680,300,60,'end')
    c.down('out','accept');c.wait('accept',145,'right');c.down('accept','last','是')
    c.right('last','idle','是');c.down('last','next','否');c.down('next','prep');c.save('guard-output-flow')


def prefetch():
    c=Chart('prefetch_phases',2400)
    c.shape('idle','阶段 0：等待请求',400,20,300,60,'end')
    c.shape('accept','接收并启用？',440,140,220,100,'decision')
    c.shape('note','i_cache_port_valid &&\ni_cache_port_ready &&\ni_c.prefetch_enable',25,150,350,90,'note')
    c.shape('capture','保存请求上下文',400,330,300)
    steps=[('one','阶段 1：准备位移'),('two','阶段 2：保存步长'),('three','阶段 3：保存进位'),('four','阶段 4：保存预测坐标'),('five','阶段 5：推进阶段'),('six','阶段 6：保存像素和范围'),('seven','阶段 7：推进阶段'),('eight','阶段 8：保存通道乘积'),('nine','阶段 9：保存字节偏移'),('ten','阶段 10：保存地址')]
    for i,(ident,text) in enumerate(steps):c.shape(ident,text,400,455+i*125,300)
    c.shape('offer','候选有效？',440,1750,220,100,'decision')
    c.shape('offer_note','阶段 11',35,1765,300,60,'note')
    c.shape('no_offer','阶段 12：不输出预取\n下一上升沿返回阶段 0',770,1760,280,80,'end')
    c.shape('valid','阶段 12：输出预取\n下一上升沿返回阶段 0',400,1940,300,80,'end')
    c.down('idle','accept');c.wait('accept',140,'right');c.down('accept','capture','是')
    chain=['capture']+[x[0] for x in steps]+['offer']
    for a,b in zip(chain,chain[1:]):c.down(a,b)
    c.right('offer','no_offer','否');c.down('offer','valid','是');c.save('prefetch-phase-flow')


if __name__=='__main__':
    guard_word();guard_output();prefetch()
