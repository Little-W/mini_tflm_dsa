#!/usr/bin/env python3
"""Draw a complete wide-channel cache request and its response."""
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
BLUE, GREEN, PURPLE, GRAY = '#087DBA', '#317440', '#73509D', '#596879'


def build():
    d = Drawing('NHWC宽通道缓存请求与命中', 1240, 1880)
    d.text('title', '宽通道请求：一次查询返回128位通道块', 30, 15, 1180, 50, 33, bold=True)
    d.text('parameters', '本次请求：像素13的通道0–15，起始地址0x1340；LANES=16，读取块16字节。',
           35, 85, 1170, 38, 24)
    d.text('mode', '16组×2路，每行128字节，AXI数据32位；windowed=1，index_valid=1，bypass_cache=0。',
           35, 130, 1170, 38, 23)
    d.text('step1', '① 一个请求描述一个宽通道块：输入地址与索引，缓存计算定位字段',
           35, 195, 1170, 45, 29, bold=True)
    fields = [('address', 'req_addr\n0x1340', 40, 270),
              ('index', 'req_window_index\n6', 310, 270),
              ('set', 'set[3:0]\n6', 640, 140),
              ('tag', 'tag[31:7]\n0x26', 780, 220),
              ('word', 'word[6:4]\n4', 1000, 190)]
    for name, text, x, width in fields:
        d.box(name, text, x, 270, width, 85,
              color=PURPLE if name in ('address', 'index') else BLUE,
              fill='#F0EAF7' if name in ('address', 'index') else '#E8F2FC', size=26)
    d.edge('index_to_set', 'index', 'set', PURPLE, (1, .5), (0, .5), kind='set_selection')
    d.text('accept', 'req_valid && req_ready：接收这一份16字节块请求；通道数由读取宽度与输入格式确定。',
           35, 380, 1170, 40, 24)

    d.text('step2', '② 查询组6的两路：有效位、完整标签及填充占用决定命中',
           35, 440, 1170, 45, 29, bold=True)
    columns = [(120, '路号'), (120, 'V'), (300, '完整标签'), (220, '填充中'), (280, '命中结果')]
    rows = [['0', '1', '0x26', '0', '1'], ['1', '0', '—', '0', '0']]
    x = 100
    for column, (width, title) in enumerate(columns):
        d.box(f'header_{column}', title, x, 500, width, 60, color=GRAY, fill='#F1F4F7', size=26, bold=True)
        for way in range(2):
            d.box(f'record_{way}_{column}', rows[way][column], x, 560 + way * 65, width, 65,
                  color=GREEN if way == 0 else GRAY,
                  fill='#CDEBD1' if way == 0 else '#FFFFFF', size=27, bold=way == 0)
        x += width
    d.text('query_state', '表中示例：缓存行已填充，路0命中；两路均不匹配时采用未命中分支。',
           35, 715, 1170, 38, 24)
    d.text('hit_expression', '命中 = V & (tag == 0x26) & !filling', 35, 760, 1170, 38, 27, bold=True)
    d.box('hit', '命中？', 500, 850, 240, 100, color=GRAY, fill='#FFF0D2', size=27, shape='rhombus')
    d.edge('lookup_result', 'record_0_4', 'hit', GREEN, (1, .5), (.5, 0),
           [(1210, 592.5), (1210, 810), (620, 810)], 'lookup_result')
    d.box('read', '③ 读取宽字4\n0x1340–0x134F，128位', 100, 1030, 350, 90,
          color=BLUE, fill='#E8F2FC', size=26)
    d.box('fill', '③ AXI填充缓存行\n128字节 = 32拍×32位', 790, 1030, 350, 90,
          color=PURPLE, fill='#F0EAF7', size=26)
    d.edge('cache_hit', 'hit', 'read', BLUE, (0, .5), (.5, 0), [(275, 900)], 'cache_hit')
    d.text('yes', '是', 320, 855, 70, 35, 26, BLUE)
    d.edge('cache_miss', 'hit', 'fill', PURPLE, (1, .5), (.5, 0), [(965, 900)], 'cache_miss')
    d.text('no', '否', 830, 855, 70, 35, 26, PURPLE)
    d.box('commit', '提交行记录\nV=1，tag=0x26', 790, 1220, 350, 90,
          color=PURPLE, fill='#F0EAF7', size=26)
    d.edge('fill_good', 'fill', 'commit', PURPLE, kind='fill_success')
    d.text('good_label', '填充完成且成功', 1000, 1145, 210, 40, 23, PURPLE)
    d.box('error', '错误响应\nrsp_failure=1\n目标行V=0', 430, 1220, 300, 110,
          color='#9B4E37', fill='#FCEBE5', size=25)
    d.edge('fill_bad', 'fill', 'error', '#9B4E37', (0, .5), (.5, 0), [(580, 1075)], 'fill_error')
    d.text('bad_label', '完成且出错', 600, 1140, 180, 40, 23, '#9B4E37')
    d.box('reread', '重新命中并读取宽字4', 790, 1360, 350, 80,
          color=BLUE, fill='#E8F2FC', size=26)
    d.edge('fill_to_read', 'commit', 'reread', BLUE, kind='retry_lookup')
    d.box('response', '④ rsp_valid && rsp_ready\n接收128位宽字', 430, 1510, 380, 80,
          color=BLUE, fill='#E8F2FC', size=25)
    d.edge('hit_response', 'read', 'response', BLUE, (.5, 1), (0, .5),
           [(275, 1550)], 'cache_response')
    d.edge('fill_response', 'reread', 'response', BLUE, (.5, 1), (1, .5),
           [(965, 1550)], 'cache_response')
    d.box('return_bus', '', 60, 1670, 1120, 100, color=BLUE, fill='#FFFFFF')
    d.text('return_title', '同一个128位响应中的16个INT8通道，格内为通道编号', 60, 1670, 1120, 35, 25, bold=True)
    for channel in range(16):
        d.box(f'return_channel_{channel}', str(channel), 60 + channel * 70, 1705, 70, 65,
              color=BLUE, fill='#E8F2FC', size=27, bold=True)
    d.edge('response_to_data', 'response', 'return_bus', BLUE, kind='parallel_channels')
    d.text('output', '前端保存整个宽字，并按输入格式、输出宽度和有效掩码产生多个16位样本。',
           35, 1810, 1170, 40, 24)
    return d


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--create', action='store_true')
    parser.add_argument('--rebuild-checked', metavar='SHA256')
    args = parser.parse_args()
    source = HERE / 'nhwc-wide-cache-read.drawio'
    if args.create:
        assert not source.exists()
    elif not args.rebuild_checked or hashlib.sha256(source.read_bytes()).hexdigest() != args.rebuild_checked:
        parser.error('Inspect the editable source and supply its SHA-256 before rebuilding')
    build().save(source)
    logs = ROOT / 'build/im2col_examples_review'
    logs.mkdir(parents=True, exist_ok=True)
    for ext in ('svg', 'png'):
        command = ['xvfb-run', '-a', '/home/yusen/.local/opt/drawio/drawio-v32.7.4.AppImage',
                   '--disable-update', '--disable-gpu', '--ozone-platform=x11', '-x', '-f', ext, '-b', '20']
        if ext == 'png':
            command += ['-s', '1.5']
        with (logs / f'nhwc-wide-cache-read-{ext}.log').open('w') as log:
            subprocess.run(command + ['-o', str(source.with_suffix('.' + ext)), str(source)],
                           stdout=log, stderr=subprocess.STDOUT, check=True,
                           env=dict(os.environ, GTK_THEME='Adwaita'))
        print(source.with_suffix('.' + ext))


if __name__ == '__main__':
    main()
