#!/usr/bin/env python3
"""Draw a 16-channel NHWC cache-read example as an editable figure."""
from generate_im2col_principle import Figure


def create():
    f = Figure('nhwc_channel_block', 950, 1660)
    f.label('title', 'NHWC：一次读取一个 16 通道数据块', 30, 5, 890, 38, 24)
    f.label('cfg1', '输入 5×5×64；卷积核 3×3；输出 3×3；INT8', 30, 48, 890, 32, 20)
    f.label('cfg2', 'stride=1；dilation=1；padding=0；group_c=64；group_offset=0', 30, 83, 890, 32, 18)
    f.label('cfg3', 'input_base=0x1000；input_offset=0；缓存行 128 字节；AXI 数据宽 32 位', 30, 118, 890, 32, 18)
    f.label('position', '① p=4 → 输出 (1,1)；核位置 (1,2) → 输入 (2,3)，像素 13', 30, 164, 890, 38, 20)
    f.label('line', '一条缓存行：0x1300–0x137F；每个像素有 64 个连续通道', 30, 209, 890, 32, 18)
    f.label('pixel12', '像素 12', 20, 264, 105, 40, 20)
    f.label('pixel13', '像素 13', 20, 374, 105, 40, 20)
    for pixel, y, base in [(12, 250, 0x1300), (13, 360, 0x1340)]:
        for part in range(4):
            start=base+part*16
            text=f'通道 {part*16}–{part*16+15}\n0x{start:04X}–0x{start+15:04X}'
            f.box(f'pixel{pixel}_{part}', text, 135+part*190, y, 180, 75,
                  '#cce8c7' if pixel==13 and part==0 else '#e8f0fa', 18,
                  '#628765' if pixel==13 and part==0 else '#4c6f96')
    f.label('request_title', '② 一个需求请求覆盖通道 0–15', 420, 455, 480, 36, 20)
    f.box('request', '读取请求\nreq_addr = 0x1340', 135, 505, 180, 76, '#fff1de', 18, '#b68949')
    f.box('response', '缓存响应\n128 bit（16 字节）', 520, 505, 250, 76, '#dcecf8', 20, '#4c6f96')
    f.arrow('block_to_request', 'pixel13_0', 'request',
            'exitX=0.5;exitY=1;entryX=0.5;entryY=0;')
    f.arrow('request_to_response', 'request', 'response',
            'exitX=1;exitY=0.5;entryX=0;entryY=0.5;')
    f.label('lanes_title', '③ 返回 16 个连续通道', 20, 660, 460, 40, 22)
    f.box('lanes', '', 100, 715, 775, 315, '#ffffff', 18, '#9ba8b4', False)
    f.arrow('response_to_lanes', 'response', 'lanes',
            'exitX=0.5;exitY=1;entryX=0.7032258;entryY=0;')
    f.label('header', 'c = lane 编号；本例地址 = 0x1340 + c', 95, 735, 760, 35, 18)
    for ident, label, y in [('ch_label','通道',795), ('byte_label','字节',860), ('signed_label','样本',925)]:
        f.label(ident,label,20,y,75,42,18)
    for lane in range(16):
        x=135+lane*45
        f.box(f'ch{lane}',str(lane),x,795,42,42,'#f3f5f8',18,'#8b9aaa')
        f.box(f'byte{lane}',f'{(lane-8)&255:02X}',x,860,42,42,'#e8f0fa',18)
        f.box(f'sample{lane}',str(lane-8),x,925,42,42,'#e9f3e8',18,'#628765')
    f.label('sample_note','字节为示例值（十六进制）；样本为有符号 16 位', 100, 975, 750, 36, 18)
    f.label('scope','本例 tile_p0=4、tile_q0=320、tile_rows=1、tile_cols=16，tile_narrow=0。',30,1055,890,36,18)
    f.label('path_title','④ 窗口和矩阵的输出宽度',30,1110,890,38,22)
    f.label('lanes_default','顶层默认 DATA_LANES=16、WINDOW_LANES=16',30,1155,890,35,18)
    f.box('window_path','窗口路径  tile_narrow=0\n本例一次输出 16 个有效 lane',65,1205,390,85,'#e8f0fa',18)
    f.box('matrix_wide','矩阵宽模式  tile_narrow=0\n本例一次输出 16 个有效 lane',495,1205,390,85,'#e8f0fa',18)
    f.label('wide_condition','矩阵宽模式条件：rd_wide_im2col && DATA_LANES >= WINDOW_LANES',35,1305,880,40,18)
    f.box('matrix_narrow','矩阵非宽模式  tile_narrow=1\n每次最多 4 个有效 lane',260,1365,430,85,'#fff1de',18,'#b68949')
    f.label('matrix_detail','非宽模式可复用同一 128 bit 数据字，在本例中分 4 次输出。',45,1465,860,38,18)
    f.label('conditions','示例假设数据成功返回、16 通道有效；输出接收由 wr_valid && wr_ready 确认。',30,1515,890,38,18)
    f.save('nhwc-channel-block-example')


if __name__ == '__main__':
    create()
