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

    def box(self, ident, text, x, y, width, height, fill='#e8f0fa', size=18, stroke='#4c6f96', bold=True):
        style = f'rounded=1;absoluteArcSize=1;arcSize=20;whiteSpace=wrap;html=0;fillColor={fill};strokeColor={stroke};fontSize={size};fontStyle={int(bold)};'
        cell = ET.SubElement(self.root, 'mxCell', id=ident, value=text, style=style, vertex='1', parent='1')
        ET.SubElement(cell, 'mxGeometry', x=str(x), y=str(y), width=str(width), height=str(height), **{'as': 'geometry'})

    def label(self, ident, text, x, y, width, height, size=18, bold=True):
        style = f'text;whiteSpace=wrap;html=0;align=center;verticalAlign=middle;fontSize={size};fontStyle={int(bold)};'
        cell = ET.SubElement(self.root, 'mxCell', id=ident, value=text, style=style, vertex='1', parent='1')
        ET.SubElement(cell, 'mxGeometry', x=str(x), y=str(y), width=str(width), height=str(height), **{'as': 'geometry'})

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


def address():
    f = Figure('im2col_address_walk', 1780, 640)
    f.label('title', 'p、q 解码与 NHWC 字节地址', 20, 10, 1700, 50, 25)
    f.box('p', 'p、q 解码\noy=p/output_w；ox=p%output_w\ntap=q/group_c；ch=q%group_c\nky=tap/kernel_w；kx=tap%kernel_w', 30, 100, 500, 150, '#fff1de', 17, '#b68949')
    f.box('xy', '输入空间坐标\niy = oy × stride_h + ky × dilation_h − pad_top\nix = ox × stride_w + kx × dilation_w − pad_left', 640, 100, 540, 150, '#e8f0fa', 17)
    f.box('addr', '有效坐标：NHWC 字节地址\ninput_base + ((iy × input_w + ix) × input_c\n+ group_offset + ch) × 元素字节数', 1290, 100, 460, 150, '#e9f3e8', 17, '#628765')
    f.arrow('p_to_xy', 'p', 'xy')
    f.arrow('xy_to_addr', 'xy', 'addr')
    f.box('q', '示例输入\np=3；q=5\n其他参数见展开矩阵示例', 30, 335, 500, 125, '#fff1de', 18, '#b68949')
    f.box('example', '示例解码\n(oy,ox)=(1,1)；(ky,kx,ch)=(1,0,1)', 640, 335, 540, 125, '#e8f0fa', 18)
    f.box('answer', '(iy,ix)=(2,1)\nINT8 字节地址 = input_base + 15', 1290, 335, 430, 125, '#dff1dc', 18, '#628765')
    f.arrow('q_to_example', 'q', 'example')
    f.arrow('example_to_answer', 'example', 'answer')
    f.label('note', '超出输入空间范围时产生填充；坐标、地址与通道由 geometry / descriptor / stream 的状态和寄存器协同推进。', 60, 525, 1630, 45, 17, False)
    f.save('im2col-address-walk')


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


def stream():
    f = Figure('im2col_sample_stream', 1510, 1050)
    f.label('title', '缓存字、填充与分块输出', 30, 10, 1420, 50, 25)
    f.label('data_title', '有效样本：字数据与格式化', 20, 75, 550, 35, 20)
    f.box('word', '缓存响应 i_cache_rsp_data\n保存字 i_word_buf\n保存标签 word_addr', 20, 120, 300, 115, '#fff1de', 16, '#b68949')
    f.box('select', 'stream_word 字数据选择\nWAIT_WORD：缓存响应\n其他状态：i_word_buf', 390, 120, 300, 115, '#e8f0fa', 17)
    f.box('format', 'u_formatter\ni_byte_offset 取 o_addr 低位\ni_word 右移 8×i_byte_offset\nINT8：9 位加偏移并扩展；INT16：取 16 位', 760, 120, 340, 115, '#e8f0fa', 15)
    f.box('output', 'o_wr_data[lane]\n输出给前端 wr_data\n前端输出位宽：16 位', 1170, 120, 300, 115, '#e9f3e8', 17, '#628765')
    f.arrow('data1', 'word', 'select'); f.arrow('data2', 'select', 'format'); f.arrow('data3', 'format', 'output')
    f.label('mask_title', '车道资格：连续列、组范围、输入格式及缓存字边界', 20, 280, 1000, 35, 20)
    f.box('limits', '列范围 / 通道组范围\n有效通道 / 窄输出限制\n数据字输出时检查字边界', 20, 325, 380, 110, '#fff1de', 17, '#b68949')
    f.box('chunk', 'o_chunk_lane_allowed\n获准范围形成 o_chunk_count', 500, 325, 370, 110, '#e8f0fa', 18)
    f.box('mask', 'o_wr_mask[lane]\n标记本拍有效输出车道', 970, 325, 420, 110, '#e9f3e8', 18, '#628765')
    f.arrow('mask1', 'limits', 'chunk'); f.arrow('mask2', 'chunk', 'mask')
    f.arrow('mask_to_formatter', 'mask', 'format', 'exitX=0.155;exitY=0;entryX=0.809;entryY=1;')
    f.label('pad_title', '填充：有效掩码仍可输出零', 20, 480, 760, 35, 20)
    f.box('padding', '坐标越界或归约范围外\n进入 ZERO_STREAM', 20, 525, 380, 105, '#fff1de', 18, '#b68949')
    f.box('zero', 'i_stream_context = 0\nu_formatter 输出零', 500, 525, 370, 105, '#e8f0fa', 18)
    f.box('zero_out', '有效车道输出 16 位零\n不应用 input_offset', 970, 525, 420, 105, '#e9f3e8', 18, '#628765')
    f.arrow('zero1', 'padding', 'zero'); f.arrow('zero2', 'zero', 'zero_out')
    f.label('accept_title', '输出接收与运行状态更新', 20, 675, 800, 35, 20)
    f.box('handshake', '前端 wr_valid && wr_ready\n表示本拍输出被接收', 20, 720, 380, 105, '#fff1de', 18, '#b68949')
    f.box('advance', 'stream_operation_accept\n接收且 !descriptor_state_context', 500, 720, 370, 105, '#e8f0fa', 17)
    f.box('state', '按状态更新通道与地址寄存器\n运行上下文决定下一次请求', 970, 720, 420, 105, '#e9f3e8', 17, '#628765')
    f.arrow('hand1', 'handshake', 'advance'); f.arrow('hand2', 'advance', 'state')
    f.label('note', '缓存字数据选择、格式化与掩码为组合逻辑；保存字、地址及运行状态的更新条件以 RTL 为准。', 50, 895, 1380, 45, 17, False)
    f.save('im2col-sample-stream')


if __name__ == '__main__':
    mapping()
    address()
    window()
    reuse_example()
    stream()
