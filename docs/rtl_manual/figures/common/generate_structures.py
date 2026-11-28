#!/usr/bin/env python3
"""Generate editable, self-contained common-module structure diagrams."""
from pathlib import Path
from xml.etree.ElementTree import Element, SubElement, ElementTree

HERE = Path(__file__).resolve().parent

# Each row is a real data path; a slash separates mutually exclusive elaboration paths.
DIAGRAMS = {
    'add3_equal': [('i_a, i_b, i_c, i_target', '逐位压缩\n目标值直通', 'add_equal\n加和与目标比较', 'o_equal')],
    'conditional_increment': [('i_value, i_enable', '分组传播条件\nall_reduce（低位组）', '逐位修正 / 组内加法\ni_enable 控制', 'o_result')],
    'increment_equal': [('i_a, i_target', 'increment_equal_pair\n各相邻位并行检查', '直接 / 分组与归并', 'o_equal')],
    'onehot_mux': [('i_select, i_data', 'onehot_mux_group\n每位、每组三路与或', '各组结果按位或', 'o_data')],
    'add_equal': [
        ('i_a, i_b, i_target,\ni_carry_in', 'add_equal_bit\n各位关系', 'add_equal_reduce / late_carry\n六位组归并', 'o_equal'),
        ('i_a, i_b, i_target,\ni_carry_in', '组合表达式\n各位关系', '直接与归并', 'o_equal'),
    ],
    'parallel_unsigned_compare': [
        ('i_a, i_b', 'parallel_unsigned_compare_leaf\n每组三位比较', 'parallel_unsigned_compare_merge\n三叉树归并', 'o_less, o_equal'),
        ('i_a, i_b', 'unsigned_compare\nFPGA 算术条件分支', '结果选择\n未知输入用完整关系运算', 'o_less, o_equal'),
    ],
    'unsigned_compare': [
        ('i_a, i_b', '八位分组比较', '高位优先归并', 'o_less, o_equal'),
        ('i_a, i_b', 'parallel_prefix_native_differences\n差值；zero_reduce 零值检查', '借位与零值归并', 'o_less, o_equal'),
    ],
    'parallel_prefix_add': [
        ('i_a, i_b, i_carry', '分组产生与传播', '组间前缀及组内加法', 'o_carry, o_sum'),
        ('i_a, i_b, i_carry', 'parallel_prefix_native_sums\n综合时分段加法', '高段修正\n可用 parallel_prefix_high_group', 'o_carry, o_sum'),
        ('i_a, i_b, i_carry', 'parallel_prefix_native_differences\n综合时分段减法', 'parallel_prefix_high_group\n借位修正', 'o_carry, o_sum'),
        ('i_a, i_b, i_carry', '低段加法\n高段预计算', '进位选择', 'o_carry, o_sum'),
    ],
    'pseudo_dual_port_ram': [
        ('ena, wea, addra, dia\nenb, addrb, clk', '读写接口转换\n写使能 = ena & wea', 'regfile\n默认同步读存储', 'dob'),
        ('ena, wea, addra, dia\nenb, addrb, clk', '读写接口转换\n写使能 = ena & wea', 'smic40_sram_1r1w\nASIC_SRAM 条件', 'dob'),
    ],
    'regfile': [
        ('clk，写地址、数据、掩码\n写使能、读使能及地址', '读写接收条件\n同址保持可选', '行为数组\n同步 / 异步读', 'o_rd_data'),
        ('clk，写地址、数据、掩码\n写使能、读使能及地址', '分段写入缓存\n同址判断与数据转发', 'smic40_sram_1r1w\n宏读取 / 转发结果选择', 'o_rd_data'),
        ('clk，写地址、数据、掩码\n写使能、读使能及地址', '同址读取抑制\n掩码扩展', 'smic40_sram_1r1w\n同步读、每读口复制', 'o_rd_data'),
    ],
}

NOTES = {
    'add_equal': '上：p_preserve_bits=1；下：p_preserve_bits=0。p_late_carry 可调整末级归并。',
    'parallel_unsigned_compare': '上：普通分组路径；下：XILINX_FPGA、p_infer_arithmetic 且 24≤p_width≤46。',
    'unsigned_compare': '上：普通路径；下：XILINX_FPGA、p_split_compare 且 24≤p_width≤46。',
    'parallel_prefix_add': '自上而下：默认分组、综合分段加法、综合直接减法、综合进位选择；按源码条件选择。\n部分综合分支另实例化默认 parallel_prefix_add 作为参考值。',
    'pseudo_dual_port_ram': '两行是条件编译下互斥的存储实现；读写在 clk 上升沿采样。',
    'regfile': '自上而下：行为数组、ASIC_SRAM 且可使用宏并且不保持同址、ASIC_SRAM 且可使用宏并且保持同址。',
}


def cell(root, ident, value, x, y, w, h, fill, font=19):
    node = SubElement(root, 'mxCell', id=ident, value=value,
        style=f'rounded=1;arcSize=14;whiteSpace=wrap;html=1;fillColor={fill};strokeColor=#222222;strokeWidth=2;align=center;verticalAlign=middle;spacing=10;fontSize={font};fontColor=#111111;', vertex='1', parent='1')
    SubElement(node, 'mxGeometry', x=str(x), y=str(y), width=str(w), height=str(h), **{'as':'geometry'})


def generate(name, rows):
    file = Element('mxfile', host='app.diagrams.net', type='device')
    page = SubElement(file, 'diagram', id=name, name=name)
    graph = SubElement(page, 'mxGraphModel', grid='1', gridSize='10', page='1', pageWidth='1600', pageHeight=str(230+len(rows)*170))
    root = SubElement(graph, 'root'); SubElement(root, 'mxCell', id='0'); SubElement(root, 'mxCell', id='1', parent='0')
    cell(root, 'title', name, 580, 20, 440, 56, '#ffffff', 27)
    for n, row in enumerate(rows):
        y = 110+n*165
        for j, (x, width) in enumerate([(25,250),(350,440),(865,440),(1380,200)]):
            cell(root, f'n{n}_{j}', row[j], x, y, width, 100, ['#D7EED5','#FFF2CC','#D6EAF8','#FFE0E3'][j], 18)
            if j:
                edge = SubElement(root, 'mxCell', id=f'e{n}_{j}', style='edgeStyle=none;endArrow=block;endFill=1;strokeWidth=2;strokeColor=#222222;exitX=1;exitY=0.5;entryX=0;entryY=0.5;', edge='1', parent='1', source=f'n{n}_{j-1}', target=f'n{n}_{j}')
                SubElement(edge, 'mxGeometry', relative='1', **{'as':'geometry'})
    if name in NOTES:
        note = SubElement(root, 'mxCell', id='note', value=NOTES[name], style='text;html=1;align=center;verticalAlign=middle;whiteSpace=wrap;fontSize=16;fontColor=#333333;', vertex='1', parent='1')
        SubElement(note, 'mxGeometry', x='30', y=str(120+len(rows)*165), width='1540', height='60', **{'as':'geometry'})
    ElementTree(file).write(HERE / (name+'.drawio'), encoding='utf-8', xml_declaration=True)

for module, paths in DIAGRAMS.items():
    generate(module, paths)
