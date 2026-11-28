"""提取生产回绕表达式，并生成完整结果和任意状态的单步比较模型。"""
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
REFERENCE = HERE/'reference'
GEOMETRY = ROOT/'rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv'
FRONTEND = ROOT/'rtl/npu/conv/im2col/conv_im2col_frontend.sv'
GEOMETRY_PORTS = [
    ('output_width', 16), ('p_decode', 32), ('o_last_output_col_q', 16),
    ('p_cache_x', 16), ('p_cache_y', 16), ('output_shape_o_valid', 1),
    ('p_cache_hit', 1), ('output_width_shift', 5), ('selected_history_bits', 20),
    ('history_next_y', 17), ('i_last_y', 16), ('history_column_sum', 17),
    ('history_column_reduced', 17), ('p_sum_last_o_equal', 1), ('history_last_after', 1),
    ('p_sum_wrap_o_equal', 1), ('history_wrap_after', 1)]
PORTS = GEOMETRY_PORTS + [
    ('cfg_width', 16), ('cfg_output_last', 1), ('commit_wrap', 1), ('row_next_o_equal', 1),
    ('decode_inner', 32), ('rst_n', 1), ('cfg_valid', 1), ('cfg_ready', 1),
    ('operation_state', 27), ('tile_commit', 1), ('commit_invalid', 1), ('commit_fast', 1),
    ('commit_position_update', 1), ('stream_response_error', 1), ('stream_operation_accept', 1),
    ('chunk_reaches_end', 1), ('row_last_q', 1), ('past_active_q', 1), ('active_after_chunk', 1),
    ('group_end_o_equal', 1), ('row_wrap', 1), ('tap_wrap', 1), ('decode_index', 32),
    ('p0', 32), ('tap0', 32), ('kernel_shape_o_valid', 1), ('kernel_width', 16),
    ('tap_wrap_candidate', 9), ('saved_wrap', 3)]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def port_lines(ports):
    return '\n'.join(f' input logic [{width-1}:0] {name}, // {name} 的完整独立输入'
                     for name, width in ports)


def helper_instances(source):
    return '\n'.join(re.findall(r'  conv_output_width_nonzero u_(?:cfg_)?output_width_nonzero '
                                r'\(.*?\);', source, re.S))


def unchanged_scope():
    manifest = json.loads((REFERENCE/'source_manifest.json').read_text())
    geometry, frontend = GEOMETRY.read_text(), FRONTEND.read_text()
    geometry = geometry.replace('  logic output_width_nonzero;\n', '')
    for body in re.findall(r'  conv_output_width_nonzero u_output_width_nonzero \(.*?\);\n', geometry, re.S):
        geometry = geometry.replace(body, '')
    geometry = geometry.replace('output_width_nonzero', "i_c.output_w != 16'd0")
    frontend = frontend.replace('  logic p_fast_wrap, output_width_nonzero, cfg_output_width_nonzero;',
                                '  logic p_fast_wrap;')
    for body in re.findall(r'  conv_output_width_nonzero u_(?:cfg_)?output_width_nonzero \(.*?\);\n', frontend, re.S):
        frontend = frontend.replace(body, '')
    frontend = frontend.replace('cfg_output_width_nonzero', "cfg.output_w != 16'd0")
    frontend = frontend.replace('output_width_nonzero', "c.output_w != 16'd0")
    for path, source in ((GEOMETRY, geometry), (FRONTEND, frontend)):
        if hashlib.sha256(source.encode()).hexdigest() != manifest['source_sha256'][str(path.relative_to(ROOT))]:
            raise RuntimeError('生产修改超出已检查的输出宽度表达式：'+str(path))
    if len(FRONTEND.read_text().splitlines()) > 1500:
        raise RuntimeError('前端模块超过 1500 行')
    return dict(passed=True, frontend_lines=len(FRONTEND.read_text().splitlines()),
                original_source_sha256=manifest['source_sha256'])


def geometry_module(current, registered):
    label = 'current' if current else 'reference'
    source = GEOMETRY.read_text()
    if current:
        first = source.index('  (* keep = "true" *) logic [5:0] position_nonzero_group;')
        last = source.index('  // 五位三通道解码', first)
        body = source[first:last]
        history = re.search(r'  conv_history_wrap_select u_history_wrap \(.*?\n  \);', source, re.S).group()
        helper = helper_instances(source)
    else:
        body = (REFERENCE/'geometry_position.svh').read_text()
        history = (REFERENCE/'history_wrap.svh').read_text()
        helper = ''
    return f'''// 直接使用生产的位置解码和回绕表达式，保留全部公开结果。
module geometry_function_{label}(
{port_lines(GEOMETRY_PORTS)}
 output logic o_p_fast_valid, // 位置解码有效结果
 output logic [31:0] o_p_fast_y,o_p_fast_x, // 完整输出行列坐标
 output logic o_p_fast_wrap, // 位置解码的回绕结果
 output logic history_wrap_selected // 历史坐标的回绕结果
);
localparam bit p_register_descriptor={registered};
typedef struct packed {{logic [15:0] output_w;}} configuration_t;
configuration_t i_c;
assign i_c.output_w=output_width;
typedef struct packed {{logic wrap,valid,row_advance;logic [16:0] column;}} history_result_t;
history_result_t selected_history;
assign selected_history=selected_history_bits;
logic output_width_nonzero;
(* keep = 1 *) logic [2:0] fast_position_source;
logic [1:0][63:0] fast_position_pair,fast_position_pair_value;
logic [63:0] fast_position_power,fast_position_cache,fast_position_history,fast_position_next_row;
logic [63:0] fast_position_data;
logic [3:0] fast_wrap_source,fast_wrap_value;
logic fast_wrap_selected;
{helper}
{history}
{body}
endmodule
'''


def state_function():
    source = (ROOT/'rtl/npu/conv/im2col/geometry/conv_im2col_wrap_state.sv').read_text()
    source = source.replace('module conv_im2col_wrap_state (', 'module wrap_transition (')
    source = source.replace('input wire conv_im2col_frontend_pkg::st_t i_state',
                            'input wire logic [$bits(conv_im2col_frontend_pkg::st_t)-1:0] i_state')
    source = source.replace('  output logic [2:0] o_wrap',
                            '  input wire logic [2:0] saved_wrap, // 任意已保存回绕状态\n  output logic [2:0] o_wrap')
    old = '  always_ff @(posedge clk or negedge rst_n) begin'
    if source.count(old) != 1:
        raise RuntimeError('回绕状态更新边沿不唯一')
    source = source.replace(old, '  always_comb begin\n    o_wrap = saved_wrap;')
    source = re.sub(r'(o_wrap\[[012]\]) <=', r'\1 =', source)
    return source


def connected_module(current, registered, physical=False):
    label = 'current' if current else 'reference'
    source = FRONTEND.read_text()
    helper = helper_instances(source) if current else ''
    rows = '\n'.join(re.findall(r'  assign row_wrap_candidate\[[0-5]\] = [^;]+;', source)) if current else \
        (REFERENCE/'row_candidates.svh').read_text()
    rows = rows.replace('committing_tile.output_wrap', 'commit_wrap')
    instance = re.search(r'  conv_im2col_wrap_state u_wrap_state \(.*?\n  \);', source, re.S).group()
    instance = instance.replace('committing_tile.invalid', 'commit_invalid')
    instance = instance.replace('committing_tile.fast', 'commit_fast')
    instance = instance.replace('committing_tile.output_position_update', 'commit_position_update')
    instance = instance.replace('c.kernel_w', 'kernel_width')
    instance = instance.replace('{incoming_tap_wrap_q, tap_wrap_q, row_wrap_q}', 'next_wrap')
    if not physical:
        instance = instance.replace('conv_im2col_wrap_state u_wrap_state (',
                                    'wrap_transition u_wrap_state (.saved_wrap(saved_wrap),')
    else:
        instance = instance.replace('.i_state(operation_state)',
            ".i_state(conv_im2col_frontend_pkg::st_t'(operation_state))")
    geometry_ports = ','.join(f'.{name}({name})' for name, _ in GEOMETRY_PORTS)
    ports = PORTS if not physical else [(name, width) for name, width in PORTS if name != 'saved_wrap']
    return f'''// 连接实际位置结果、全部行候选和三个回绕状态的更新函数。
module connected_{label}(
 input logic clk, // 生产回绕状态的工作时钟
{port_lines(ports)}
 output logic [75:0] result // 完整位置、历史回绕、行候选及三个回绕状态
);
logic p_fast_valid,p_fast_wrap,history_wrap_selected;
logic [31:0] p_fast_y,p_fast_x;
logic [15:0] last_output_col_q;
assign last_output_col_q=o_last_output_col_q;
logic [5:0] row_wrap_candidate;
logic [2:0] next_wrap;
typedef struct packed {{logic [15:0] output_w;}} configuration_t;
configuration_t c,cfg;
assign c.output_w=output_width;
assign cfg.output_w=cfg_width;
logic output_width_nonzero,cfg_output_width_nonzero;
geometry_function_{label} u_geometry({geometry_ports},
 .o_p_fast_valid(p_fast_valid),.o_p_fast_y(p_fast_y),.o_p_fast_x(p_fast_x),
 .o_p_fast_wrap(p_fast_wrap),.history_wrap_selected(history_wrap_selected));
{helper}
{rows}
{instance}
assign result={{p_fast_valid,p_fast_y,p_fast_x,p_fast_wrap,history_wrap_selected,row_wrap_candidate,next_wrap}};
endmodule
''' + geometry_module(current, registered)


def configurations():
    yield dict(name='width_nonzero', ports=[('output_width', 16)], width=1, body='''
conv_output_width_nonzero u_width(.i_width(output_width),.o_nonzero(actual));
assign expected=output_width!=16'd0;
''')
    for registered in (0, 1):
        connections = ','.join(f'.{name}({name})' for name, _ in PORTS)
        yield dict(name=f'connected_r{registered}', ports=PORTS, width=76, body=f'''
connected_current u_actual(.clk(1'b0),{connections},.result(actual));
connected_reference u_reference(.clk(1'b0),{connections},.result(expected));
''', extra=connected_module(True, registered)+connected_module(False, registered)+state_function())


def model(case):
    return ('// 比较完整输出和任意已保存状态的下一值。\nmodule comparison(\n'+port_lines(case['ports'])+
            f" output logic [{case['width']-1}:0] actual,expected, // 两份完整计算结果\n"+
            ' output logic equivalent // 完全相等比较结果\n);\n'+case['body']+
            '\nassign equivalent=actual===expected;\nendmodule\n'+case.get('extra', ''))
