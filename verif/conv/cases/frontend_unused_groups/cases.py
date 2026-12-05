"""生成完整输出比较及实际父模块连接的参数组合。"""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
REFERENCE = HERE / 'reference'
LANES = (1, 2, 3, 4, 7, 8, 16)
INCREMENTS = ((1, 4), (2, 4), (3, 4), (4, 4), (5, 4), (8, 4),
              (16, 4), (17, 6), (28, 5), (29, 5), (28, 6), (29, 6),
              (32, 6), (32, 4), (33, 4), (64, 4), (5, 1), (7, 3), (17, 8))


def geometry_instance():
    source = (ROOT / 'rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv').read_text()
    match = re.search(r'conv_stream_epoch_sum\s*#\(.*?\)\s*u_stream_epoch\s*\(.*?\);',
                      source, re.S)
    if not match:
        raise RuntimeError('未找到运行通道纪元的实际实例')
    return match.group()


def stream_branch(source):
    first = source.index('  if (p_chunk_count_w + 1 < 32) begin : g_byte_address')
    last = source.index('  if (p_chunk_count_w < 33) begin : g_reduction_position', first)
    return source[first:last]


def byte_module(lanes, current):
    suffix = 'current' if current else 'reference'
    body = stream_branch((ROOT / 'rtl/npu/conv/im2col/stream/conv_im2col_stream.sv').read_text()) if current else \
        (REFERENCE / 'stream_byte_step.svh').read_text()
    if not current:
        body = body.replace('conv_group_range_select #', 'conv_group_range_select_reference #')
    body = body.replace('i_c.input_s16', 'format_s16')
    return f'''// 按生产字节步长表达式产生完整地址，所有候选选择位独立输入。
module byte_step_{suffix}(
 input logic [31:0] o_addr, // 当前完整字节地址
 input logic [{lanes}:0] o_chunk_selected, // 所有传输步长的选择位
 input logic format_s16, // 输入元素采用十六位格式
 output logic [31:0] next_byte_addr // 定宽回绕后的完整字节地址
);
localparam integer p_lanes={lanes};
localparam integer p_chunk_count_w=$clog2(p_lanes+1);
logic [p_chunk_count_w-1:0] o_chunk_count;
assign o_chunk_count='0;
{body}
endmodule
'''


def configurations():
    for width, group in INCREMENTS:
        for native in (0, 1):
            body = f'''
conditional_increment #(.p_width({width}),.p_group_width({group}),.p_native_groups({native})) u_actual(
 .i_value(value),.i_enable(enable),.o_result(actual));
conditional_increment_reference #(.p_width({width}),.p_group_width({group}),.p_native_groups({native})) u_expected(
 .i_value(value),.i_enable(enable),.o_result(expected));
'''
            yield dict(name=f'increment_w{width}_g{group}_n{native}',
                       ports=[('value', width), ('enable', 1)], width=width, body=body)
    for choices, width in ((1, 1), (2, 4), (3, 5), (4, 7), (5, 32), (8, 9), (9, 7), (17, 8)):
        mask = sum(1 << bit for bit in range(0, width, 2))
        body = f'logic [{width-1}:0] result_reference;\n'
        body += f'''conv_group_range_select_reference #(.p_choices({choices}),.p_width({width})) u_expected(
 .i_select(selected),.i_data(data),.o_data(result_reference));
assign expected={{3{{result_reference}}}};
'''
        for index, parameter in enumerate(('', ",.p_preserve_outputs('0)",
                                            f",.p_preserve_outputs({width}'h{mask:x})")):
            body += f'''conv_group_range_select #(.p_choices({choices}),.p_width({width}){parameter}) u_actual_{index}(
 .i_select(selected),.i_data(data),.o_data(actual[{index*width}+:{width}]));
'''
        yield dict(name=f'select_c{choices}_w{width}', ports=[('selected', choices), ('data', choices*width)],
                   width=3*width, body=body)
    for lanes in LANES:
        body = f'''logic [17:0] result_reference;
conv_stream_epoch_sum_reference #(.p_lanes({lanes})) u_expected(
 .i_offset(offset),.i_channel(channel),.i_selected(selected),.o_sum(result_reference));
assign expected={{2{{result_reference}}}};
conv_stream_epoch_sum #(.p_lanes({lanes})) u_default(
 .i_offset(offset),.i_channel(channel),.i_selected(selected),.o_sum(actual[17:0]));
conv_stream_epoch_sum #(.p_lanes({lanes}),.p_preserve_low_output(1'b0)) u_relaxed(
 .i_offset(offset),.i_channel(channel),.i_selected(selected),.o_sum(actual[35:18]));
'''
        yield dict(name=f'epoch_l{lanes}', ports=[('offset', 16), ('channel', 18), ('selected', lanes+1)],
                   width=36, body=body)
        instance = geometry_instance().replace('i_c.group_offset', 'offset').replace('i_ch[17:0]', 'channel[17:0]')
        instance = instance.replace('i_chunk_selected', 'selected')
        body = f'''localparam integer p_lanes={lanes};
logic [17:0] stream_channel_sum,result_reference;
{instance}
conv_stream_epoch_sum_reference #(.p_lanes(p_lanes)) u_expected(
 .i_offset(offset),.i_channel(channel[17:0]),.i_selected(selected),.o_sum(result_reference));
assign actual={{stream_channel_sum,short_pixel ? 32'd0 : ({{14'd0,stream_channel_sum}}<<format_s16)>>7}};
assign expected={{result_reference,short_pixel ? 32'd0 : ({{14'd0,result_reference}}<<format_s16)>>7}};
'''
        yield dict(name=f'geometry_l{lanes}', ports=[('offset', 16), ('channel', 32),
                   ('selected', lanes+1), ('format_s16', 1), ('short_pixel', 1)], width=50, body=body)
        body = '''byte_step_current u_actual(.o_addr(address),.o_chunk_selected(selected),
 .format_s16(format_s16),.next_byte_addr(actual));
byte_step_reference u_expected(.o_addr(address),.o_chunk_selected(selected),
 .format_s16(format_s16),.next_byte_addr(expected));
'''
        yield dict(name=f'byte_l{lanes}', ports=[('address', 32), ('selected', lanes+1), ('format_s16', 1)],
                   width=32, body=body, extra=byte_module(lanes, True)+byte_module(lanes, False))


def model(case):
    ports = [f'input logic [{width-1}:0] {name}' for name, width in case['ports']]
    return ('// 比较所有组合输出，输入不限制为独热编码。\nmodule comparison(\n'+',\n'.join(ports)+
            f",\noutput logic [{case['width']-1}:0] actual,expected,\noutput logic equivalent);\n"+
            case['body']+'\nassign equivalent=actual===expected;\nendmodule\n'+case.get('extra', ''))
