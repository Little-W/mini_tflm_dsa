#!/usr/bin/env python3
"""Build the editable convolution input interface diagrams."""
import argparse
import hashlib
import importlib.util
import os
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
spec = importlib.util.spec_from_file_location('systolic_drawing', HERE.parent / 'compute/generate_systolic.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
Drawing = module.Drawing
BLUE, PURPLE, GRAY = '#087DBA', '#73509D', '#596879'


def region(d, key, text, x, y, w, h):
    d.box(key, '', x, y, w, h, color='#A9B6C4', fill='#FAFBFD')
    d.root[-1].set('role', 'container')
    d.text(key + '_title', text, x + 480, y + 12, w - 500, 34, 23, GRAY, True)


def cache_interfaces():
    d = Drawing('前端与缓存接口', 1400, 1110)
    d.text('title', 'im2col 前端的请求、返回与输出', 30, 10, 1340, 45, 32, bold=True)
    region(d, 'dma_scope', 'axi_dual_block_dma', 30, 210, 1320, 820)
    region(d, 'frontend_scope', 'conv_im2col_frontend', 70, 265, 1240, 515)
    d.box('memory', '系统存储器\n原始输入字节', 120, 70, 320, 80, fill='#F1F4F7', size=25)
    d.box('cache', '窗口读取缓存\nconv_read_cache', 120, 420, 320, 100, fill='#EEEEEE', size=25)
    d.box('request', '坐标与取数控制', 820, 330, 360, 100, fill='#E8F2FC', size=25)
    d.box('format', '样本选择与格式处理', 820, 620, 360, 100, fill='#E8F2FC', size=25)
    d.box('output', '保存前端输出\nDMA 输出寄存器', 820, 880, 360, 100, fill='#F0EAF7', size=25)
    d.edge('ar', 'cache', 'memory', PURPLE, (.75, 0), (.75, 1), kind='read_address')
    d.edge('r', 'memory', 'cache', BLUE, (.25, 1), (.25, 0), kind='read_return')
    d.text('ar_label', 'AR：读取地址', 385, 160, 230, 32, 22, PURPLE)
    d.text('r_label', 'R：返回字节', 220, 320, 130, 35, 22, BLUE)
    d.edge('request_to_cache', 'request', 'cache', PURPLE, (0, .35), (1, .35),
           [(650, 365), (650, 455)], 'cache_request')
    d.text('request_label', '缓存读取请求', 600, 325, 210, 30, 22, PURPLE)
    d.edge('cache_to_format', 'cache', 'format', BLUE, (1, .7), (0, .5),
           [(590, 490), (590, 670)], 'cache_response')
    d.text('response_label', '缓存数据返回', 600, 630, 210, 30, 22, BLUE)
    d.edge('sample_position', 'request', 'format', GRAY)
    d.text('position_label', '字节位置\n输入格式', 1030, 480, 200, 65, 22, GRAY)
    d.edge('formatted_output', 'format', 'output', BLUE)
    d.text('output_label', 'wr_valid / wr_data', 1025, 795, 240, 30, 22, BLUE)
    d.edge('output_ready', 'output', 'format', PURPLE, (0, .5), (0, .7),
           [(730, 930), (730, 690)], 'output_ready')
    d.text('ready_label', 'wr_ready', 590, 805, 130, 32, 22, PURPLE)
    d.text('caption', '蓝色为数据，紫色为请求或接收条件；接口表列出各组信号的发送与接收方向。',
           40, 1050, 1320, 36, 22)
    return d


def input_storage():
    d = Drawing('展开输入进入计算单元', 1400, 1030)
    d.text('title', '共享存储配置下的卷积矩阵输入', 30, 10, 1340, 45, 32, bold=True)
    d.box('dma', 'DMA 与读取仲裁\naxi_block_dma_arbiter', 100, 150, 320, 100, fill='#E8F2FC', size=25)
    d.box('loader', '矩阵输入加载器\nia_loader', 520, 450, 320, 160, fill='#E8F2FC', size=25)
    d.box('ram', '共享输入存储\nIA 区域', 1000, 450, 320, 160, fill='#EEEEEE', size=25)
    d.box('compute', '矩阵计算单元\ncompute_core', 520, 780, 320, 100, fill='#F0EAF7', size=25)
    d.edge('block_request', 'loader', 'dma', PURPLE, (0, .125), (0, .3),
           [(40, 470), (40, 180)], 'block_request')
    d.text('request_label', '申请读取块\nia_req', 70, 275, 150, 65, 22, PURPLE)
    d.edge('dma_elements', 'dma', 'loader', BLUE, (.5, 1), (.4375, 0),
           [(260, 390), (660, 390)], 'dma_elements')
    d.text('elements_label', 'ia_wr_data / ia_wr_valid', 310, 345, 335, 30, 22, BLUE)
    d.edge('dma_done', 'dma', 'loader', PURPLE, (1, .3), (1, .125),
           [(900, 180), (900, 470)], 'block_done')
    d.text('done_label', '块读取完成\nia_done', 930, 265, 250, 65, 22, PURPLE)
    d.edge('ram_write', 'loader', 'ram', BLUE, (1, .375), (0, .375), kind='ram_write')
    d.edge('ram_read', 'loader', 'ram', PURPLE, (1, .625), (0, .625), kind='ram_read_request')
    d.edge('ram_return', 'ram', 'loader', BLUE, (0, .875), (1, .875), kind='ram_read_return')
    d.text('write_label', '写入', 850, 478, 140, 28, 22, BLUE)
    d.text('read_label', '读地址', 850, 518, 140, 28, 22, PURPLE)
    d.text('return_label', '读数据', 850, 558, 140, 28, 22, BLUE)
    d.edge('core_input', 'loader', 'compute', BLUE, kind='compute_input')
    d.text('core_label', 'ia_out → ia_vec_in\nia_row_valid', 720, 650, 330, 65, 22, BLUE)
    d.text('caption', '输入加载器管理写入位置与随后读取；计算输入按 ia_row_valid 标记有效行。',
           40, 935, 1320, 40, 22)
    return d


def coordinate_steps():
    source = HERE / 'generate_im2col_coordinate_example.py'
    spec = importlib.util.spec_from_file_location('im2col_example', source)
    example = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(example)
    return example.coordinate_steps()


def cache_set_layout():
    d = Drawing('缓存组内的字段与数据字', 1200, 1030)
    d.text('title', '组2的两路：标签比较、保留记录与数据字', 30, 15, 1140, 45, 32, bold=True)
    d.text('parameters', '示例：4组、2路、每行16字节；窗口索引有效；两路当前均未进行填充。',
           30, 75, 1140, 40, 24)
    d.box('request_index', '窗口索引 = 13 >> 1 = 6\n低两位 = 10₂，组号 = 2',
          40, 140, 400, 95, fill='#F0EAF7', color=PURPLE, size=26)
    d.box('request_tag', '请求字节地址 = 0x106B\n完整标签 = address[31:4] = 0x106',
          510, 140, 630, 95, fill='#E8F2FC', color=BLUE, size=26)
    for group in range(4):
        d.box(f'group_{group}', str(group), 300 + group * 165, 285, 130, 55,
              color=BLUE if group == 2 else GRAY,
              fill='#DCEFFC' if group == 2 else '#F1F4F7', size=28, bold=group == 2)
    d.text('group_label', '缓存组号', 40, 285, 200, 55, 26)
    d.edge('select_set', 'request_index', 'group_2', PURPLE, (.5, 1), (.5, 0), kind='set_selection')
    d.text('record_title', '选中组2的行记录：蓝色一行为本次命中的路1', 40, 365, 1100, 40, 26, bold=True)
    columns = [(100, '路号'), (100, '有效位\nV：1 bit'), (270, '完整标签 tag\n28 bit'),
               (190, '分段 epoch\n13 bit'), (210, '保留参考 rank\n32 bit'), (210, '本次命中')]
    x = 40
    for column, (width, label) in enumerate(columns):
        d.box(f'header_{column}', label, x, 420, width, 85, color=GRAY,
              fill='#F1F4F7', size=25, bold=True)
        for way, values in enumerate([['0', '1', '0x102', '0', '2', '0'],
                                      ['1', '1', '0x106', '0', '2', '1']]):
            d.box(f'record_{way}_{column}', values[column], x, 505 + way * 70,
                  width, 70, color=BLUE if way == 1 else GRAY,
                  fill='#DCEFFC' if way == 1 else '#FFFFFF', size=27, bold=way == 1)
        x += width
    d.text('match', '命中 = V & (tag == 0x106) & !filling', 40, 670, 1100, 38, 27, bold=True)
    d.text('field_use', 'V、tag 用于命中判断；epoch、rank 用于选择覆盖位置，不参与标签相等比较。',
           40, 715, 1100, 38, 23)
    d.text('data_title', '路1的数据区：16字节，按4个32位字读取', 40, 760, 1100, 38, 26, bold=True)
    for word in range(4):
        first = 0x1060 + 4 * word
        pixel, channel = 12 + word // 2, (word % 2) * 4
        d.box(f'data_word_{word}', f'字{word}\n0x{first:04X}–0x{first+3:04X}\n像素{pixel}，通道{channel}–{channel+3}',
              40 + word * 280, 850, 260, 110, color=BLUE if word == 2 else GRAY,
              fill='#DCEFFC' if word == 2 else '#F1F4F7', size=25, bold=word == 2)
    d.edge('hit_data', 'record_1_5', 'data_word_2', BLUE, (1, .5), (.5, 0),
           [(1165, 610), (1165, 810), (730, 810)], 'selected_word')
    d.text('note', '本次字编号 = address[3:2] = 2；字内字节3的选择见缓存行字节排列图。',
           30, 970, 1140, 38, 23)
    return d


def cache_line_bytes():
    d = Drawing('缓存行内的像素通道与字节选择', 1200, 1050)
    d.text('title', '像素13的通道3：缓存行字节11，数据字2的字节3', 30, 15, 1140, 45, 31, bold=True)
    d.text('parameters', 'NHWC；每像素8个INT8通道；input_base=0x1000；缓存行16字节；读取字32位。',
           30, 75, 1140, 38, 23)
    d.text('address', '目标地址 = 0x1000 + 13×8 + 3 = 0x106B；相对 input_base 的字节偏移为107。',
           30, 125, 1140, 38, 25, bold=True)
    fields = [(40, 690, '完整标签 [31:4]\n0x106'),
              (730, 220, '字编号 [3:2]\n2'), (950, 210, '字内偏移 [1:0]\n3')]
    for number, (x, width, label) in enumerate(fields):
        d.box(f'address_field_{number}', label, x, 205, width, 85,
              color=PURPLE, fill='#F0EAF7', size=26)
    d.text('line_title', '缓存行 0x1060–0x106F：每格1字节，格内数字表示通道编号',
           30, 330, 1140, 40, 25, bold=True)
    start, byte_width = 72, 66
    for pixel in range(2):
        d.box(f'pixel_{pixel}', f'像素{12+pixel}：8个通道', start + pixel * byte_width * 8,
              395, byte_width * 8, 50, color=GRAY if pixel == 0 else BLUE,
              fill='#F1F4F7' if pixel == 0 else '#E8F2FC', size=26, bold=True)
    d.text('offset_label', '行内\n偏移', 2, 460, 64, 60, 23)
    d.text('channel_label', '通道\n编号', 2, 530, 64, 65, 23)
    for offset in range(16):
        selected = offset == 11
        color = '#FFFFFF' if selected else (BLUE if offset >= 8 else GRAY)
        d.box(f'offset_{offset}', str(offset), start + offset * byte_width, 460, byte_width, 50,
              color=BLUE if selected else GRAY, fill='#DCEFFC' if selected else '#FFFFFF', size=25, bold=selected)
        d.box(f'byte_{offset}', str(offset % 8), start + offset * byte_width, 530, byte_width, 65,
              color=color, fill=BLUE if selected else ('#E8F2FC' if offset >= 8 else '#F1F4F7'),
              size=29, bold=selected)
    for word in range(4):
        first = 0x1060 + word * 4
        d.box(f'word_{word}', f'字{word}\n0x{first:04X}–0x{first+3:04X}', start + word * byte_width * 4,
              680, byte_width * 4, 80, color=BLUE if word == 2 else GRAY,
              fill='#DCEFFC' if word == 2 else '#F1F4F7', size=25, bold=word == 2)
    d.edge('byte_to_word', 'byte_11', 'word_2', BLUE, (.5, 1), (.5, 0),
           [(831, 635), (732, 635)], 'word_selection')
    d.text('bit_title', '选中的字2：低有效位在左，字内偏移3选择高8位', 30, 800, 1140, 38, 25, bold=True)
    for byte in range(4):
        d.box(f'word_byte_{byte}', f'[{byte*8+7}:{byte*8}]\n像素13，通道{byte}',
              start + byte * byte_width * 4, 860, byte_width * 4, 85,
              color=BLUE if byte == 3 else GRAY,
              fill='#DCEFFC' if byte == 3 else '#FFFFFF', size=25, bold=byte == 3)
    d.text('selection', '行内偏移 = 8 + 3 = 11；字编号 = 11 // 4 = 2；字内偏移 = 11 % 4 = 3。',
           30, 980, 1140, 38, 24)
    return d


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--create', action='store_true')
    parser.add_argument('--only', action='append', choices=('conv-cache-interfaces', 'conv-input-storage', 'im2col-coordinate-steps', 'cache-set-way-layout', 'cache-line-byte-layout'))
    parser.add_argument('--rebuild-checked', metavar='SHA256', help='仅在选定图源摘要完全相同时重新生成，保护手工编辑')
    args = parser.parse_args()
    builders = {'conv-cache-interfaces': cache_interfaces, 'conv-input-storage': input_storage,
                 'im2col-coordinate-steps': coordinate_steps, 'cache-set-way-layout': cache_set_layout,
                 'cache-line-byte-layout': cache_line_bytes}
    if args.only:
        builders = {name: builders[name] for name in args.only}
    if args.create:
        assert all(not (HERE / f'{name}.drawio').exists() for name in builders)
        for name, builder in builders.items():
            builder().save(HERE / f'{name}.drawio')
    if args.rebuild_checked:
        if args.create or len(builders) != 1:
            parser.error('--rebuild-checked 需要仅选定一张已有图源')
        name, builder = next(iter(builders.items()))
        target = HERE / f'{name}.drawio'
        if hashlib.sha256(target.read_bytes()).hexdigest() != args.rebuild_checked:
            parser.error('当前图源已发生变化，请先检查手工修改')
        builder().save(target)
    logs = ROOT / 'build/conv_flow_review'
    logs.mkdir(parents=True, exist_ok=True)
    for name in builders:
        for ext in ('svg', 'png'):
            command = ['xvfb-run', '-a', '/home/yusen/.local/opt/drawio/drawio-v32.7.4.AppImage',
                       '--disable-update', '--disable-gpu', '--ozone-platform=x11', '-x', '-f', ext, '-b', '20']
            if ext == 'png':
                command += ['-s', '1.5']
            with (logs / f'{name}-{ext}.log').open('w') as log:
                subprocess.run(command + ['-o', str(HERE / f'{name}.{ext}'), str(HERE / f'{name}.drawio')],
                               check=True, stdout=log, stderr=subprocess.STDOUT,
                               env=dict(os.environ, GTK_THEME='Adwaita'))
            print(HERE / f'{name}.{ext}')


if __name__ == '__main__':
    main()
