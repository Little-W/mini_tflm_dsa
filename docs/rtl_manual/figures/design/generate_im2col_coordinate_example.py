#!/usr/bin/env python3
"""Draw the grouped im2col example as spatial and byte-level steps."""
import argparse
import hashlib
import importlib.util
import os
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
spec = importlib.util.spec_from_file_location('drawing', HERE.parent / 'compute/generate_systolic.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
Drawing = module.Drawing
INK, BLUE, GREEN, ORANGE = '#202830', '#087DBA', '#317440', '#97621B'
PALE_BLUE, PALE_GREEN, PALE_ORANGE = '#E8F2FC', '#CDEBD1', '#FFF0D2'
GRAY, PALE_GRAY = '#596879', '#F1F4F7'


def heading(d, key, text, y):
    d.text(key, text, 35, y, 1130, 45, 30, bold=True)


def configuration(d, title):
    d.text('title', title, 30, 15, 1140, 50, 33, bold=True)
    d.text('config_input', '输入3×3×4，INT8；本组实际通道1、2（group_c=2，group_offset=1）',
           30, 80, 1140, 36, 24)
    d.text('config_geometry', '核2×2；stride=2；dilation=1；pad_top=pad_left=1；输出2×2',
           30, 122, 1140, 36, 24)
    d.text('config_values', 'input_base=0x100；input_offset=0；样本值取相对 input_base 的字节偏移',
           30, 164, 1140, 36, 24)


def input_pixel(d, key, iy, ix, x, y, width=180, height=100):
    d.box(key + '_coord', f'({iy},{ix})', x, y, width, 35,
          color=GRAY, fill=PALE_GRAY, size=24)
    for local in range(2):
        value = (iy * 3 + ix) * 4 + 1 + local
        selected = (iy, ix, local) == (0, 1, 1)
        d.box(key + f'_channel_{local}', str(value), x + local * width / 2, y + 35,
              width / 2, height - 35, color=GREEN if selected else BLUE,
              fill=PALE_GREEN if selected else PALE_BLUE, size=29, bold=selected)


def coordinate_example():
    d = Drawing('通道分组、卷积窗口与展开矩阵', 1200, 1730)
    configuration(d, '分组 im2col：从输入窗口到矩阵元素')
    heading(d, 'step1', '① 在输入像素中选择当前通道组', 240)
    for iy in range(3):
        for ix in range(3):
            input_pixel(d, f'input_{iy}_{ix}', iy, ix, 60 + ix * 190, 325 + iy * 110)
    d.text('input_legend', '上方为(iy,ix)；下方依次为实际通道1、2的样本值。',
           45, 670, 610, 38, 23)
    d.text('selected_pixel', '输入(0,1)的全部4个通道', 670, 320, 470, 40, 26, bold=True)
    for channel in range(4):
        selected = channel == 2
        active = channel in (1, 2)
        color = GREEN if selected else (BLUE if active else GRAY)
        fill = PALE_GREEN if selected else (PALE_BLUE if active else PALE_GRAY)
        d.box(f'full_channel_{channel}', f'通道{channel}', 700 + channel * 110, 390, 110, 50,
              color=color, fill=fill, size=24, bold=selected)
        d.box(f'full_value_{channel}', str(4 + channel), 700 + channel * 110, 440, 110, 75,
              color=color, fill=fill, size=30, bold=selected)
    d.text('selected_group', '当前组：实际通道1、2\n组内通道1 → 实际通道2 → 样本6',
           665, 555, 490, 85, 25, GREEN, True)

    heading(d, 'step2', '② 输出位置p=1：提取2×2窗口，按核位置和通道排列', 740)
    for kx in range(2):
        d.text(f'kx_{kx}', f'kx={kx}', 80 + 200 * kx, 800, 180, 35, 24)
    for ky in range(2):
        d.text(f'ky_{ky}', f'ky={ky}', 5, 865 + 95 * ky, 70, 40, 23)
        for kx in range(2):
            iy, ix = ky - 1, kx + 1
            x, y = 80 + 200 * kx, 850 + 95 * ky
            padding = iy < 0
            d.box(f'window_{ky}_{kx}', f'({iy},{ix})', x, y, 180, 30,
                  color=ORANGE if padding else GRAY,
                  fill=PALE_ORANGE if padding else PALE_GRAY, size=23)
            for local in range(2):
                value = 0 if padding else (iy * 3 + ix) * 4 + 1 + local
                selected = (ky, kx, local) == (1, 0, 1)
                d.box(f'window_value_{ky}_{kx}_{local}', str(value), x + local * 90, y + 30, 90, 65,
                      color=GREEN if selected else (ORANGE if padding else BLUE),
                      fill=PALE_GREEN if selected else (PALE_ORANGE if padding else PALE_BLUE),
                      size=29, bold=selected)
    values = [0, 0, 0, 0, 5, 6, 9, 10]
    for tap in range(4):
        d.text(f'pair_{tap}', f'核({tap//2},{tap%2})', 540 + tap * 152, 805, 152, 35, 23)
    for q, value in enumerate(values):
        d.text(f'q_{q}', f'q={q}', 540 + q * 76, 850, 76, 35, 23)
        d.box(f'row_sample_{q}', str(value), 540 + q * 76, 890, 76, 75,
              color=GREEN if q == 5 else (ORANGE if q < 4 else BLUE),
              fill=PALE_GREEN if q == 5 else (PALE_ORANGE if q < 4 else PALE_BLUE),
              size=29, bold=q == 5)
    d.text('sample_map', '绿色样本6进入q=5', 570, 1000, 340, 40, 25, GREEN, True)
    d.edge('window_to_row', 'window_value_1_0_1', 'row_sample_5', GREEN, (.5, 1), (.5, 1),
           [(215, 1080), (958, 1080)], 'same_sample')
    d.text('window_order', 'p=1 → 输出(0,1) → 窗口起点(−1,1)；每个核位置按组内通道0、1排列。',
           35, 1120, 1130, 38, 24)

    heading(d, 'step3', '③ 逐个窗口组成展开矩阵：p为行，q为列', 1200)
    matrix = [[0, 0, 0, 0, 0, 0, 1, 2], values]
    for tap in range(4):
        d.box(f'matrix_tap_{tap}', f'核({tap//2},{tap%2})', 180 + tap * 232, 1270, 232, 45,
              color=GRAY, fill=PALE_GRAY, size=24)
    for q in range(8):
        d.text(f'matrix_q_{q}', str(q), 180 + 116 * q, 1320, 116, 35, 25)
    for p, row in enumerate(matrix):
        d.text(f'matrix_p_{p}', f'p={p}', 45, 1370 + p * 85, 120, 65, 27, bold=True)
        for q, value in enumerate(row):
            selected = (p, q) == (1, 5)
            padding = q < (6 if p == 0 else 4)
            d.box(f'matrix_{p}_{q}', str(value), 180 + q * 116, 1360 + p * 85, 116, 85,
                  color=GREEN if selected else (ORANGE if padding else BLUE),
                  fill=PALE_GREEN if selected else (PALE_ORANGE if padding else PALE_BLUE),
                  size=29, bold=selected)
    d.text('q_equation', 'q = (ky×2+kx)×2+组内通道；本例q=5=(1×2+0)×2+1。',
           35, 1560, 1130, 40, 25, bold=True)
    d.text('legend', '橙色0：补零；蓝色：输入样本；绿色6：同一个输入通道样本及其矩阵位置。',
           35, 1630, 1130, 40, 24)
    return d


def coordinate_steps():
    d = Drawing('由空间索引到字节和输出字段', 1200, 2080)
    configuration(d, '分组 im2col：由p、q定位输入，再形成样本输出')
    heading(d, 'step1', '① 从p得到输出位置，从q得到核位置及组内通道', 230)
    d.text('output_label', '输出2×2：p=1', 50, 290, 300, 40, 26, bold=True)
    d.text('kernel_label', '卷积核2×2：tap=2', 410, 290, 360, 40, 26, bold=True)
    d.text('channel_label', '组内通道：ch=1', 810, 290, 350, 40, 26, bold=True)
    for y in range(2):
        for x in range(2):
            p, tap = y * 2 + x, y * 2 + x
            d.box(f'output_{p}', f'p={p}\n({y},{x})', 90 + x * 110, 350 + y * 75, 110, 75,
                  color=GREEN if p == 1 else GRAY, fill=PALE_GREEN if p == 1 else PALE_GRAY,
                  size=25, bold=p == 1)
            d.box(f'tap_{tap}', f'tap={tap}\n({y},{x})', 475 + x * 110, 350 + y * 75, 110, 75,
                  color=GREEN if tap == 2 else GRAY, fill=PALE_GREEN if tap == 2 else PALE_GRAY,
                  size=25, bold=tap == 2)
    for ch in range(2):
        d.box(f'channel_{ch}', f'组内{ch}\n实际{ch+1}', 860 + ch * 120, 370, 120, 95,
              color=GREEN if ch == 1 else GRAY, fill=PALE_GREEN if ch == 1 else PALE_GRAY,
              size=25, bold=ch == 1)
    d.text('p_decode', 'p=1 → oy=0，ox=1', 35, 515, 360, 38, 25)
    d.text('q_decode', 'q=5 → tap=5//2=2，ch=5%2=1 → ky=1，kx=0', 425, 515, 730, 38, 24)

    heading(d, 'step2', '② 将核位置放入当前窗口，得到输入坐标(0,1)', 590)
    d.text('window_label', 'p=1的窗口：起点(−1,1)', 35, 650, 470, 38, 25, bold=True)
    for ky in range(2):
        for kx in range(2):
            iy, ix = ky - 1, kx + 1
            selected = (ky, kx) == (1, 0)
            text = f'({iy},{ix})\n' + ('补零' if iy < 0 else f'输入像素{iy*3+ix}')
            d.box(f'window_{ky}_{kx}', text, 80 + kx * 185, 715 + ky * 90, 185, 90,
                  color=GREEN if selected else (ORANGE if iy < 0 else BLUE),
                  fill=PALE_GREEN if selected else (PALE_ORANGE if iy < 0 else PALE_BLUE),
                  size=25, bold=selected)
    d.text('input_label', '输入3×3：像素编号', 630, 650, 510, 38, 25, bold=True)
    for x in range(3):
        d.text(f'input_x_{x}', f'ix={x}', 720 + x * 120, 700, 120, 35, 23)
    for y in range(3):
        d.text(f'input_y_{y}', f'iy={y}', 635, 740 + y * 65, 80, 40, 23)
        for x in range(3):
            selected = (y, x) == (0, 1)
            d.box(f'pixel_{y}_{x}', str(y * 3 + x), 720 + x * 120, 735 + y * 65, 120, 65,
                  color=GREEN if selected else GRAY, fill=PALE_GREEN if selected else PALE_GRAY,
                  size=28, bold=selected)
    d.text('coordinate_equation', 'iy=0×2+1−1=0；ix=1×2+0−1=1。\n'
           '采样有效：(0≤iy<3) & (0≤ix<3) & (q_current<8)。',
           35, 945, 1130, 75, 25, bold=True)

    heading(d, 'step3', '③ 在像素1的NHWC通道字节中选择实际通道2', 1040)
    d.text('actual_channel', '实际通道 = group_offset + ch = 1+1 = 2', 35, 1095, 1130, 40, 25)
    for ch in range(4):
        selected = ch == 2
        active = ch in (1, 2)
        color = GREEN if selected else (BLUE if active else GRAY)
        fill = PALE_GREEN if selected else (PALE_BLUE if active else PALE_GRAY)
        x = 100 + 250 * ch
        d.box(f'byte_header_{ch}', f'实际通道{ch}', x, 1160, 250, 45, color=color, fill=fill, size=25)
        d.box(f'byte_value_{ch}', str(4 + ch), x, 1205, 250, 65, color=color, fill=fill,
              size=29, bold=selected)
        d.box(f'byte_address_{ch}', f'0x{0x104+ch:03X}', x, 1270, 250, 45,
              color=color, fill=fill, size=25, bold=selected)
        d.box(f'byte_bits_{ch}', f'[{ch*8+7}:{ch*8}]', x, 1315, 250, 45,
              color=color, fill=fill, size=24)
    d.text('address_equation', '像素1×4+通道2 = 偏移6；字节地址 = 0x100+6 = 0x106。',
           35, 1400, 1130, 40, 25, bold=True)

    heading(d, 'step4', '④ 相邻q=4、5组成这一次LANES=2的样本输出', 1490)
    row = [0, 0, 0, 0, 5, 6, 9, 10]
    for q, value in enumerate(row):
        d.text(f'q_{q}', f'q={q}', 60 + q * 130, 1545, 130, 35, 24)
        d.box(f'row_{q}', str(value), 60 + q * 130, 1585, 130, 65,
              color=GREEN if q == 5 else (ORANGE if q < 4 else BLUE),
              fill=PALE_GREEN if q == 5 else (PALE_ORANGE if q < 4 else PALE_BLUE),
              size=29, bold=q in (4, 5))
    d.text('wr_data_label', 'wr_data', 60, 1730, 460, 50, 27, bold=True)
    for lane, value in enumerate((5, 6)):
        x = 580 + lane * 130
        d.box(f'lane_{lane}', f'lane{lane}\n{value}', x, 1710, 130, 75,
              color=GREEN if lane == 1 else BLUE, fill=PALE_GREEN if lane == 1 else PALE_BLUE,
              size=26, bold=True)
        d.edge(f'sample_to_lane_{lane}', f'row_{4+lane}', f'lane_{lane}',
               GREEN if lane == 1 else BLUE, kind='sample_output')
    fields = [('wr_valid', '1'), ('wr_row', '1'), ('wr_col', '4'),
              ('wr_mask', '11₂'), ('wr_last', '0'), ('wr_slot', '0')]
    for index, (name, value) in enumerate(fields):
        d.box(f'field_{name}', name + '\n' + value, 40 + index * 180, 1820, 180, 75,
              color=GRAY, fill=PALE_GRAY, size=24)
    d.text('output_condition', '本拍数据可输出时，wr_valid && wr_ready 成立的上升沿接收样本5、6。',
           35, 1925, 1130, 38, 24)
    d.text('transfer_config', '传输配置：tile_p0=tile_q0=0，tile_rows=2，tile_cols=8，tile_slot=0。\n'
           'SIZE=16，LANES=2，LINE_BYTES=16，tile_narrow=0；读取字32位。',
           35, 1975, 1130, 75, 23)
    return d


def main():
    builders = {'im2col-coordinate-example': coordinate_example,
                'im2col-coordinate-steps': coordinate_steps}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--only', required=True, choices=builders)
    parser.add_argument('--rebuild-checked', required=True, metavar='SHA256')
    args = parser.parse_args()
    source = HERE / (args.only + '.drawio')
    if hashlib.sha256(source.read_bytes()).hexdigest() != args.rebuild_checked:
        parser.error('Current editable source differs; inspect it before regenerating')
    builders[args.only]().save(source)
    logs = ROOT / 'build/im2col_examples_review'
    logs.mkdir(parents=True, exist_ok=True)
    for ext in ('svg', 'png'):
        command = ['xvfb-run', '-a', '/home/yusen/.local/opt/drawio/drawio-v32.7.4.AppImage',
                   '--disable-update', '--disable-gpu', '--ozone-platform=x11', '-x', '-f', ext, '-b', '20']
        if ext == 'png':
            command += ['-s', '1.5']
        with (logs / f'{args.only}-{ext}.log').open('w') as log:
            subprocess.run(command + ['-o', str(source.with_suffix('.' + ext)), str(source)],
                           stdout=log, stderr=subprocess.STDOUT, check=True,
                           env=dict(os.environ, GTK_THEME='Adwaita'))
        print(source.with_suffix('.' + ext))


if __name__ == '__main__':
    main()
