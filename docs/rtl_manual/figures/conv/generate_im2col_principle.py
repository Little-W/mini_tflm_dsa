#!/usr/bin/env python3
"""Build editable Draw.io figures for the documented im2col example."""

from pathlib import Path
import sys
import xml.etree.ElementTree as ET

OUT = Path(__file__).resolve().parent


class Figure:
    def __init__(self, name, width, height):
        self.file = ET.Element('mxfile', host='app.diagrams.net', version='24.7.17')
        page = ET.SubElement(self.file, 'diagram', name=name, id=name)
        model = ET.SubElement(page, 'mxGraphModel', grid='1', page='1', pageWidth=str(width), pageHeight=str(height))
        self.root = ET.SubElement(model, 'root')
        ET.SubElement(self.root, 'mxCell', id='0')
        ET.SubElement(self.root, 'mxCell', id='1', parent='0')
        self.y_offset = 0

    def box(self, ident, text, x, y, width, height, fill='#e8f0fa', size=18, stroke='#4c6f96', bold=True, stroke_width=1):
        style = f'rounded=1;absoluteArcSize=1;arcSize=20;whiteSpace=wrap;html=0;fillColor={fill};strokeColor={stroke};strokeWidth={stroke_width};fontSize={size};fontStyle={int(bold)};'
        cell = ET.SubElement(self.root, 'mxCell', id=ident, value=text, style=style, vertex='1', parent='1')
        ET.SubElement(cell, 'mxGeometry', x=str(x), y=str(y+self.y_offset), width=str(width), height=str(height), **{'as': 'geometry'})

    def label(self, ident, text, x, y, width, height, size=18, bold=True):
        style = f'text;whiteSpace=wrap;html=0;align=center;verticalAlign=middle;fontSize={size};fontStyle={int(bold)};'
        cell = ET.SubElement(self.root, 'mxCell', id=ident, value=text, style=style, vertex='1', parent='1')
        ET.SubElement(cell, 'mxGeometry', x=str(x), y=str(y+self.y_offset), width=str(width), height=str(height), **{'as': 'geometry'})

    def arrow(self, ident, source, target, anchors=''):
        cell = ET.SubElement(self.root, 'mxCell', id=ident, source=source, target=target, edge='1', parent='1',
                             style='endArrow=block;endFill=1;strokeWidth=2;' + anchors)
        ET.SubElement(cell, 'mxGeometry', relative='1', **{'as': 'geometry'})

    def save(self, stem):
        path = OUT / (stem + '.drawio')
        if path.exists() and '--replace' not in sys.argv:
            raise FileExistsError(path)
        ET.ElementTree(self.file).write(path, encoding='utf-8', xml_declaration=True)


def mapping():
    f = Figure('im2col_index_example', 1520, 780)
    f.label('title', '输入图像与展开矩阵的索引示例', 20, 15, 1450, 46, 25)
    f.label('params', '3×3 输入 / 2 通道 / 2×2 卷积核 / stride=2 / padding(top,left)=1 / dilation=1', 20, 68, 1450, 35, 18)
    f.label('left_title', 'NHWC：像素内 channel=0,1', 30, 112, 330, 36, 18)
    f.box('image', '', 20, 155, 340, 320, '#ffffff', 17, '#9ba8b4', False)
    for y in range(3):
        for x in range(3):
            offset = (y * 3 + x) * 2
            fill = '#dff1dc' if (x, y) == (1, 2) else '#e8f0fa'
            f.box(f'pixel{y}{x}', f'({y},{x})\n{offset}, {offset+1}', 40+x*105, 175+y*100, 95, 88, fill, 17)
    f.label('inputnote', '格内数字：input_base 的字节偏移\nINT8；input_offset=0；group_offset=0', 30, 495, 340, 58, 16, False)
    f.box('mapping', '滑窗与通道展开\np、q 为逻辑索引', 400, 273, 170, 84, '#fff1de', 17, '#b68949')
    f.box('matrix', '', 600, 120, 710, 390, '#ffffff', 17, '#9ba8b4', False)
    f.box('axis', 'q →', 650, 130, 640, 42, '#f3f5f8', 18, '#8b9aaa')
    for q in range(8):
        f.box(f'q{q}', f'{q}', 650+q*80, 180, 75, 45, '#f3f5f8', 17, '#8b9aaa')
    rows = [ ['Z','Z','Z','Z','Z','Z','0','1'],
             ['Z','Z','Z','Z','2','3','4','5'],
             ['Z','Z','6','7','Z','Z','12','13'],
             ['8','9','10','11','14','15','16','17'] ]
    for p, row in enumerate(rows):
        f.label(f'p{p}', f'p={p}', 612, 239+p*62, 35, 50, 15)
        for q, value in enumerate(row):
            fill = '#fff1de' if value == 'Z' else ('#dff1dc' if (p,q)==(3,5) else '#e8f0fa')
            f.box(f'm{p}{q}', value, 650+q*80, 235+p*62, 75, 54, fill, 18, '#9ba8b4')
    f.label('matrixnote', 'Z：填充后输出 0；数字：有效样本字节偏移\nq 顺序：每个核位置先 channel 0、1；核列先于核行变化', 575, 530, 760, 60, 17, False)
    f.label('footer', '配置显式给定 output_h=2、output_w=2；矩阵为逻辑视图，前端按分块和握手输出。', 30, 640, 1390, 45, 17, False)
    f.arrow('image_to_mapping', 'image', 'mapping')
    f.arrow('mapping_to_matrix', 'mapping', 'matrix')
    f.save('im2col-index-example')


def window():
    f = Figure('im2col_window_example', 1450, 720)
    f.label('title', '2×2 卷积核的滑窗示例', 20, 10, 1370, 50, 25)
    f.label('params', '3×3 输入、2 通道；stride_h=stride_w=2；pad_top=pad_left=1；dilation=1', 20, 65, 1370, 35, 18)
    f.label('left_title', 'p=0：窗口左上角 (iy,ix)=(-1,-1)', 30, 120, 470, 35, 18)
    f.label('right_title', 'p=3：窗口左上角 (iy,ix)=(1,1)', 860, 120, 470, 35, 18)
    for panel, x0 in (('first', 30), ('last', 860)):
        f.box(panel, '', x0, 170, 470, 380, '#ffffff', 17, '#9ba8b4', False)
        for gy in range(4):
            for gx in range(4):
                iy, ix = gy - 1, gx - 1
                offset = (iy * 3 + ix) * 2
                text = 'Z' if iy < 0 or ix < 0 else f'{offset}, {offset+1}'
                selected = (gy < 2 and gx < 2) if panel == 'first' else (gy >= 2 and gx >= 2)
                fill = ('#ffe0b5' if panel == 'first' else '#cce8c7') if selected else '#f1f4f8'
                f.box(f'{panel}{gy}{gx}', text, x0+45+gx*96, 190+gy*85, 88, 76, fill, 18, '#879bab')
    f.box('step', '比较两个输出位置\n每轴 stride=2\np=1、2 见矩阵图', 570, 310, 220, 100, '#e8f0fa', 17)
    f.arrow('first_to_step', 'first', 'step')
    f.arrow('step_to_last', 'step', 'last')
    f.label('note', '高亮格为当前 2×2 核覆盖区域；Z 为填充，数字为该像素两个通道相对 input_base 的 INT8 字节偏移。', 30, 600, 1300, 45, 17, False)
    f.save('im2col-window-example')


def reuse_example():
    f = Figure('im2col_data_reuse', 1640, 920)
    f.label('title', '输入样本、滑窗填充与展开矩阵复用', 20, 10, 1570, 50, 25)
    f.label('params', 'INT8；3×3×2 输入；2×2 卷积核；stride=1；dilation=1；pad_top=pad_left=1；输出尺寸 2×2', 20, 65, 1570, 35, 18)
    f.label('source_title', '输入像素：每格为通道 0、1', 20, 120, 380, 35, 19)
    f.box('image', '', 20, 165, 370, 320, '#ffffff', 17, '#9ba8b4', False)
    for y in range(3):
        for x in range(3):
            value = (y * 3 + x) * 2 + 1
            fill = '#cce8c7' if (y, x) == (0, 0) else '#e8f0fa'
            f.box(f'pixel{y}{x}', f'({y},{x})\n{value}, {value+1}', 40+x*110, 185+y*95, 100, 84, fill, 18)
    f.box('window', '2×2 滑窗\n通道在核位置内先变化', 425, 275, 210, 95, '#fff1de', 18, '#b68949')
    f.box('matrix', '', 670, 135, 730, 375, '#ffffff', 17, '#9ba8b4', False)
    f.label('axis', '展开矩阵：列为 q，行为 p', 710, 145, 640, 35, 19)
    for q in range(8):
        f.box(f'q{q}', str(q), 710+q*82, 188, 76, 45, '#f3f5f8', 17, '#8b9aaa')
    rows = [[0,0,0,0,0,0,1,2], [0,0,0,0,1,2,3,4],
            [0,0,1,2,0,0,7,8], [1,2,3,4,7,8,9,10]]
    for p, row in enumerate(rows):
        f.label(f'p{p}', f'p={p}', 674, 244+p*57, 35, 45, 15)
        for q, value in enumerate(row):
            fill = '#fff1de' if value == 0 else ('#cce8c7' if value == 1 else '#e8f0fa')
            f.box(f'm{p}{q}', str(value), 710+q*82, 241+p*57, 76, 49, fill, 18, '#9ba8b4')
    f.arrow('image_to_window', 'image', 'window')
    f.arrow('window_to_matrix', 'window', 'matrix')
    f.label('paths_title', '同一个输入元素在不同滑窗中的对应关系', 30, 545, 1480, 38, 19)
    f.box('sample_a', '输入 (iy,ix,ch)=(0,0,0)\n样本值 1', 40, 610, 300, 80, '#cce8c7', 17, '#628765')
    f.box('matrix_a', 'p=0、q=6\n样本值 1', 430, 610, 260, 80, '#cce8c7', 17, '#628765')
    f.arrow('sample_to_a', 'sample_a', 'matrix_a')
    f.box('sample_b', '输入 (iy,ix,ch)=(0,0,0)\n样本值 1', 850, 610, 300, 80, '#cce8c7', 17, '#628765')
    f.box('matrix_b', 'p=3、q=0\n样本值 1', 1240, 610, 260, 80, '#cce8c7', 17, '#628765')
    f.arrow('sample_to_b', 'sample_b', 'matrix_b')
    f.label('note', '黄色 0：padding；绿色 1：同一输入元素在四个窗口中复用；input_offset=0、group_c=2、group_offset=0。', 30, 755, 1500, 48, 17, False)
    f.save('im2col-data-reuse')


def parameters(f, stride):
    f.label('example_params_1','输入 3×3×2；卷积核 2×2；输出 2×2（INT8）',30,5,790,34,20)
    f.label('example_params_2',f'stride={stride}；dilation=1；上/左补零=1；input_offset=0',30,43,790,34,18)
    f.y_offset = 95


def draw_input(f, actual, y):
    f.box('image', '', 210, y, 430, 250, '#ffffff', 20, '#9ba8b4', False)
    for iy in range(3):
        for ix in range(3):
            value = (iy * 3 + ix) * 2 + int(actual)
            x0=250+ix*115;y0=y+15+iy*75
            in_window = (iy < 2 and ix < 2) if actual else (iy >= 1 and ix >= 1)
            f.box(f'pixel{iy}{ix}', '', x0, y0, 105, 68, '#ffffff', 18,
                  '#346cb0' if in_window else '#9ba8b4', False, 2 if in_window else 1)
            f.label(f'pixel{iy}{ix}_position',f'({iy},{ix})',x0+4,y0+2,97,22,17)
            for ch in range(2):
                chosen = (iy,ix,ch)==((0,0,0) if actual else (2,1,1))
                f.box(f'pixel{iy}{ix}c{ch}',str(value+ch),x0+5+ch*48,y0+29,45,32,
                      '#cce8c7' if chosen else '#e8f0fa',18,'#628765' if chosen else '#9ba8b4')


def draw_window(f, actual, y, first=False):
    prefix = 'firstwindow' if first else 'window'
    f.box(prefix, '', 210, y, 430, 205, '#ffffff', 20, '#9ba8b4', False)
    values = ([(0,0),(0,0),(0,0),(1,2)] if first else
              [(1,2),(3,4),(7,8),(9,10)] if actual else [(8,9),(10,11),(14,15),(16,17)])
    for ky in range(2):
        for kx in range(2):
            k = ky*2+kx
            a,b = values[k]
            x0=235+kx*190;y0=y+16+ky*88
            f.box(f'{prefix}{ky}{kx}', '',x0,y0,180,80,'#ffffff',18,'#9ba8b4')
            f.label(f'{prefix}{ky}{kx}_position',f'(ky,kx)=({ky},{kx})',x0+5,y0+3,170,23,17)
            for ch,value in enumerate((a,b)):
                chosen=(first and k==3 and ch==0) or (actual and not first and k==0 and ch==0) or (not actual and k==2 and ch==1)
                fill='#fff1de' if first and k<3 else ('#cce8c7' if chosen else '#e8f0fa')
                f.box(f'{prefix}{ky}{kx}c{ch}',f'q{2*k+ch}: {value}',x0+5+ch*85,y0+29,80,42,fill,18,'#9ba8b4')


def draw_matrix(f, actual, y):
    rows = ([[0,0,0,0,0,0,1,2], [0,0,0,0,1,2,3,4], [0,0,1,2,0,0,7,8], [1,2,3,4,7,8,9,10]] if actual else
            [['Z','Z','Z','Z','Z','Z',0,1], ['Z','Z','Z','Z',2,3,4,5], ['Z','Z',6,7,'Z','Z',12,13], [8,9,10,11,14,15,16,17]])
    f.box('matrix', '', 65, y, 720, 350, '#ffffff', 20, '#9ba8b4', False)
    for q in range(8):
        f.box(f'q{q}',f'q{q}',140+q*75,y+15,68,45,'#f3f5f8',20,'#8b9aaa')
    for p,row in enumerate(rows):
        f.label(f'p{p}',f'p={p}',78,y+80+p*60,55,48,20)
        for q,value in enumerate(row):
            padding=value==0 if actual else value=='Z'
            selected=value==1 if actual else (p,q)==(3,5)
            fill='#fff1de' if padding else ('#cce8c7' if selected else '#e8f0fa')
            f.box(f'm{p}{q}',str(value),140+q*75,y+75+p*60,68,52,fill,20,'#9ba8b4')


def illustrated_matrix(actual):
    f=Figure('sample_reuse' if actual else 'address_index_example',850,1695 if actual else 1345)
    parameters(f,1 if actual else 2)
    f.label('s1','① 输入像素的样本值' if actual else '① 相对 input_base 的字节偏移',45,5,760,40,22)
    f.label('caption','通道 0、1 分格；蓝框标出 p=3 的输入窗口',75,45,700,30,18)
    draw_input(f,actual,90)
    if actual:
        f.label('s2','② 窗口示例：p=0',45,360,310,40,20)
        draw_window(f,True,415,first=True)
        f.label('s3','③ 窗口示例：p=3',45,680,310,40,20)
        draw_window(f,True,735)
        f.label('s4','④ 排列逻辑矩阵',45,965,300,40,20)
        matrix_y=1020
        f.arrow('input_first','image','firstwindow','exitX=0.5;exitY=1;entryX=0.5;entryY=0;')
    else:
        f.label('s2','② 窗口示例：p=3',45,360,310,40,20)
        draw_window(f,False,415)
        f.label('s3','③ 排列逻辑矩阵',45,645,300,40,20)
        matrix_y=700
        f.arrow('input_window','image','window','exitX=0.5;exitY=1;entryX=0.5;entryY=0;')
    draw_matrix(f,actual,matrix_y)
    f.arrow('window_matrix','window','matrix','exitX=0.5;exitY=1;entryX=0.5;entryY=0;')
    f.label('note','绿色 1：同一输入样本在四行出现' if actual else '绿色：p=3、q=5 的字节偏移 15；Z 为补零',65,matrix_y+370,720,40,18)
    f.save('im2col-data-reuse' if actual else 'im2col-index-example')


def illustrated_windows():
    f=Figure('window_examples',850,1595)
    parameters(f,2)
    f.label('format','格内为通道 0、1 相对 input_base 的字节偏移',35,5,780,40,20)
    for panel,y0,title in (('first',90,'① 窗口示例：p=0，起点 (-1,-1)'),('last',600,'② 窗口示例：p=3，起点 (1,1)')):
        f.label(panel+'_title',title,80,y0-45,690,40,22)
        f.box(panel,'',190,y0,470,385,'#ffffff',20,'#9ba8b4',False)
        for gy in range(4):
            for gx in range(4):
                iy,ix=gy-1,gx-1
                offset=(iy*3+ix)*2
                text='Z' if iy<0 or ix<0 else f'{offset}, {offset+1}'
                selected=(gy<2 and gx<2) if panel=='first' else (gy>=2 and gx>=2)
                fill=('#ffe0b5' if panel=='first' else '#cce8c7') if selected else '#f1f4f8'
                f.box(f'{panel}{gy}{gx}',text,230+gx*96,y0+25+gy*86,88,76,fill,20,'#879bab')
    f.label('window_title','③ 展开 p=3 的核位置',45,1010,340,40,20)
    draw_window(f,False,1070)
    f.arrow('window_detail','last','window','exitX=0.5;exitY=1;entryX=0.5;entryY=0;')
    f.label('foot','绿色区域为 p=3 窗口；q5 的偏移为 15；Z 表示补零',65,1305,720,40,18)
    f.save('im2col-window-example')


def dot_product():
    f=Figure('conv_dot_product',900,1695)
    parameters(f,1)
    f.label('params','权重为 INT8；偏置=0',30,10,840,40,20)
    f.label('input_title','① p=3：(oy,ox)=(1,1)',50,60,360,40,22)
    f.label('weight_title','② 一个输出通道的权重',470,60,390,40,22)
    samples=[(1,2),(3,4),(7,8),(9,10)]
    weights=[(1,0),(0,1),(1,0),(0,1)]
    for name,x0,pairs,fill in [('x',70,samples,'#e8f0fa'),('w',490,weights,'#fff1de')]:
        for ky in range(2):
            for kx in range(2):
                k=ky*2+kx;a,b=pairs[k]
                f.box(f'{name}{k}',f'(ky,kx)=({ky},{kx})\nq{2*k}: {a}    q{2*k+1}: {b}',
                      x0+kx*170,115+ky*100,160,88,fill,18)
    f.label('mul_title','③ 各列按 q 编号逐项相乘',50,345,800,40,22)
    for label,text,y in [('q_label','q',420),('x_label','输入',480),('w_label','权重',590),('p_label','乘积',700)]:
        f.label(label,text,20,y,100,50,20)
    av=[1,2,3,4,7,8,9,10];wv=[1,0,0,1,1,0,0,1];products=[a*b for a,b in zip(av,wv)]
    for q in range(8):
        x=130+q*92
        f.box(f'col{q}',str(q),x,420,82,50,'#f3f5f8',20,'#8b9aaa')
        f.box(f'av{q}',str(av[q]),x,480,82,50,'#e8f0fa',20)
        f.label(f'mul{q}','×',x,535,82,50,20)
        f.box(f'wv{q}',str(wv[q]),x,590,82,50,'#fff1de',20,'#b68949')
        f.label(f'eq{q}','=',x,645,82,50,20)
        f.box(f'prod{q}',str(products[q]),x,700,82,50,'#e9f3e8',20,'#628765')
    f.label('sum_title','④ 乘积相加：量化前的累加结果',50,800,800,40,22)
    f.label('sum','1 + 0 + 0 + 4 + 7 + 0 + 0 + 10 = 22',50,855,800,50,22)
    f.label('out_title','四个输出位置的累加结果',80,950,740,40,22)
    for p,value in enumerate([2,5,10,22]):
        f.box(f'out{p}',f'p={p}\n{value}',270+(p%2)*180,1010+(p//2)*100,165,85,
              '#cce8c7' if p==3 else '#e8f0fa',22,'#628765')
    f.label('footer','示例为数学计算顺序，不表示硬件的时钟周期。',50,1240,800,40,18)
    f.save('conv-dot-product-example')


if __name__ == '__main__':
    illustrated_matrix(True)
    illustrated_windows()
    illustrated_matrix(False)
    dot_product()
