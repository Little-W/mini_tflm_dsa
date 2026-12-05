#!/usr/bin/env python3
"""Create editable Draw.io flow charts from the reviewed RTL transitions."""
from pathlib import Path
import xml.etree.ElementTree as E

ROOT = Path(__file__).resolve().parent
FLOWS = {
    'controller-state-flow': {
        'title': 'npu_controller：状态在 clk 上升沿更新',
        'steps': [
            ('action', 'IDLE：sa_ready = 1\n等待 calc_start', None, None),
            ('decision', 'calc_start = 1？', '是', '保持 IDLE\n等待启动请求'),
            ('decision', '配置检查发现错误？', '否', '进入 ERROR\n等待 done_ready'),
            ('action', 'INIT：初始化 IA、权重、\n偏置、量化和输出', None, None),
            ('action', '进入 WEIGHT_START\n按条件预取驻留操作数', None, None),
            ('decision', 'oa_calc_over = 1？', '否', '输出完成\n按 done_ready 返回 IDLE\n或进入 WAIT_DONE'),
            ('decision', '驻留操作数已就绪？', '是', '保持 WEIGHT_START\n继续等待权重'),
            ('decision', 'issue_ia_now = 1？', '是', '进入 IA_START\n条件满足后进入 IA_WAIT'),
            ('action', '进入 IA_WAIT', None, None),
            ('decision', 'ia_sending_done = 1？', '是', '保持 IA_WAIT\n等待发送完成'),
            ('action', '返回 WEIGHT_START\n检查后续计算或输出完成', None, None),
        ],
    },
    'scheduler-command-flow': {
        'title': 'ps_window_scheduler：帧命令与完成状态',
        'steps': [
            ('action', 'IDLE：ready = 1\n等待 start', None, None),
            ('decision', 'start = 1？', '是', '保持 IDLE\n等待任务'),
            ('decision', '配置或维度无效？', '否', '保存 err_code\n进入 COMPLETE'),
            ('action', 'PREPARING 至 PREPARE_TARGET\n准备容量、切片和帧数量', None, None),
            ('action', 'OPENING / SWEEPING / DRAINING\n选择可执行帧并读取帧记录', None, None),
            ('decision', '可保存候选命令？', '是', '等待候选或缓冲空闲\n扫描结束时检查下一组或完成'),
            ('action', '保存命令字段\ncommand_valid = 1', None, None),
            ('decision', 'command_pressure = 1？', '否', '处理容量压力\n详见容量压力流程'),
            ('decision', 'command_ready = 1？', '是', '保持命令有效\n等待执行通路接收'),
            ('action', '接收命令\ncommand_active = 1', None, None),
            ('decision', 'command_complete = 1？', '是', '保持 command_active\n等待命令执行完成'),
            ('action', '更新已完成帧的进度', None, None),
            ('decision', '全部帧与行组完成？', '是', '继续开放或扫描其他帧'),
            ('action', '进入 COMPLETE\ndone_valid = 1', None, None),
            ('decision', 'done_ready = 1？', '是', 'COMPLETE 保持 done_valid\n等待完成状态被接收'),
            ('action', '返回 IDLE', None, None),
        ],
    },
    'scheduler-pressure-flow': {
        'title': 'ps_window_scheduler：容量压力处理',
        'steps': [
            ('action', 'command_valid &&\ncommand_pressure', None, None),
            ('decision', '允许恢复？', '是', '保存 err_code = 2\n进入 COMPLETE'),
            ('decision', '当前命令用于开放帧？', '否', '缩小目标窗口\n进入 SWEEPING'),
            ('action', '保存 resume_id\n进入 DRAINING', None, None),
            ('decision', '保护帧最终命令\n执行完成？', '是', '继续排空保护帧'),
            ('action', '恢复扫描位置\n进入 SWEEPING', None, None),
        ],
    },
    'controller-completion-flow': {
        'title': 'npu_controller：输出完成与状态接收',
        'steps': [
            ('action', 'WEIGHT_START 中\noa_calc_over = 1', None, None),
            ('decision', 'done_ready = 1？', '否', '返回 IDLE'),
            ('action', '进入 WAIT_DONE', None, None),
            ('decision', 'done_ready = 1？', '是', '保持 WAIT_DONE\n等待完成状态被接收'),
            ('action', '返回 IDLE', None, None),
        ],
    },
    'matrix-engine-flow': {
        'directory': '../top',
        'title': 'npu_matrix_engine：任务及帧命令',
        'steps': [
            ('action', '等待 o_cfg_stage2_fire\n保存任务模式和运行配置', None, None),
            ('decision', '选择帧模式？', '是', '直接执行：启动控制器\n完成状态采用 o_inner_done_valid'),
            ('action', '启动 ps_window_scheduler\n准备帧命令', None, None),
            ('decision', '帧命令已接收？', '是', '保持待接收状态\n等待命令和执行资源'),
            ('action', '接收帧命令\n启动 frame_address_prepare', None, None),
            ('decision', 'frame_execute_start = 1？', '是', '等待帧地址和控制器\n中止时取消准备'),
            ('action', 'frame_execute_start = 1\n启动当前帧计算', None, None),
            ('decision', '帧执行已完成？', '是', '保存已完成的事件\n等待其余完成条件'),
            ('action', '控制器产生完成状态\n正常命令通知帧调度器', None, None),
            ('decision', '帧调度器已完成？', '是', '继续调度后续帧\n或等待错误处理'),
            ('action', '输出 o_controller_done_valid\n和 frame_scheduler_error', None, None),
        ],
    },
}


def create(name, spec):
    mx = E.Element('mxfile', host='app.diagrams.net')
    diagram = E.SubElement(mx, 'diagram', name=spec['title'])
    model = E.SubElement(diagram, 'mxGraphModel', dx='1500', dy='2600', page='1',
                         pageWidth='1500', pageHeight=str(350 + 185 * len(spec['steps'])))
    root = E.SubElement(model, 'root')
    E.SubElement(root, 'mxCell', id='0')
    E.SubElement(root, 'mxCell', id='1', parent='0')

    def vertex(identifier, text, x, y, width, height, style):
        cell = E.SubElement(root, 'mxCell', id=identifier, value=text, parent='1',
                            vertex='1', style=style)
        E.SubElement(cell, 'mxGeometry', x=str(x), y=str(y), width=str(width),
                     height=str(height), **{'as': 'geometry'})

    def edge(identifier, source, target):
        cell = E.SubElement(root, 'mxCell', id=identifier, edge='1', parent='1',
                            source=source, target=target,
                            style='edgeStyle=none;endArrow=block;strokeWidth=2;')
        E.SubElement(cell, 'mxGeometry', relative='1', **{'as': 'geometry'})

    text_style = 'text;html=1;align=left;fontSize=24;fontStyle=1;'
    action_style = 'rounded=1;whiteSpace=wrap;html=1;fillColor=#e5f0fa;strokeColor=#4878a1;fontSize=22;'
    decision_style = 'rhombus;whiteSpace=wrap;html=1;fillColor=#fff2df;strokeColor=#bc873a;fontSize=22;'
    side_style = 'rounded=1;whiteSpace=wrap;html=1;fillColor=#f9d5d9;strokeColor=#a84350;fontSize=22;'
    vertex('title', spec['title'], 20, 15, 1100, 45, text_style)
    for index, (kind, label, onward, side) in enumerate(spec['steps']):
        y = 100 + index * 185
        if kind == 'decision':
            vertex(f'n{index}', label, 430, y, 340, 120, decision_style)
            vertex(f's{index}', side, 900, y + 15, 320, 90, side_style)
            edge(f'es{index}', f'n{index}', f's{index}')
            vertex(f'ls{index}', '否' if onward == '是' else '是', 800, y + 26, 45, 26,
                   'text;html=1;fontSize=19;')
            vertex(f'ld{index}', onward, 615, y + 135, 45, 26, 'text;html=1;fontSize=19;')
        else:
            vertex(f'n{index}', label, 430, y + 15, 340, 90, action_style)
        if index:
            edge(f'e{index}', f'n{index-1}', f'n{index}')
    E.indent(mx)
    output = (ROOT / spec.get('directory', '.') / (name + '.drawio')).resolve()
    E.ElementTree(mx).write(output, encoding='utf-8', xml_declaration=True)


if __name__ == '__main__':
    for flow_name, flow in FLOWS.items():
        create(flow_name, flow)
