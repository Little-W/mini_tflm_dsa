#!/usr/bin/env python3
"""Generate the DMA manual's port tables from ANSI SystemVerilog headers."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[4]
MANUAL = ROOT / 'docs/rtl_manual/dma.md'
MARK = '## DMA 模块逐端口参考'
FILES = [ROOT / 'rtl/npu/dma/dma_register_buffer.sv', ROOT / 'rtl/npu/dma/operand_read_cache.sv']
FILES += sorted((ROOT / 'rtl/npu/dma/block').glob('*.sv'))
FILES += sorted((ROOT / 'rtl/npu/dma/window').glob('*.sv'))


def balanced(text, pos, opening='(', closing=')'):
    assert text[pos] == opening
    depth = 0
    for i in range(pos, len(text)):
        if text[i] == opening:
            depth += 1
        elif text[i] == closing:
            depth -= 1
            if depth == 0:
                return text[pos + 1:i], i + 1
    raise ValueError('unclosed group')


def split_ports(text):
    depth = {'(': 0, '[': 0, '{': 0}
    pairs = {')': '(', ']': '[', '}': '{'}
    start = 0
    for i, c in enumerate(text):
        if c in depth:
            depth[c] += 1
        elif c in pairs:
            depth[pairs[c]] -= 1
        elif c == ',' and not any(depth.values()):
            yield text[start:i]
            start = i + 1
    yield text[start:]


def parse(path):
    text = path.read_text(encoding='utf-8')
    line_comments = dict(re.findall(r'\b(\w+)\s*(?:\[[^\]]+\]\s*)*(?:,|\);?)?\s*//\s*([^\n]+)', text))
    text = re.sub(r'//[^\n]*', '', text)
    module = re.search(r'\bmodule\s+(\w+)\s*', text)
    if not module:
        raise ValueError(path)
    name = module.group(1)
    pos = module.end()
    if text[pos] == '#':
        pos += 1
        while text[pos].isspace():
            pos += 1
        _, pos = balanced(text, pos)
    while text[pos].isspace():
        pos += 1
    ports, _ = balanced(text, pos)
    rows = []
    direction = packed = datatype = signed = None
    for item in split_ports(ports):
        comments = re.findall(r'/\*\s*(.*?)\s*\*/', item, flags=re.S)
        item = re.sub(r'/\*.*?\*/', ' ', item, flags=re.S).strip()
        # A default assignment can occur after a packed width containing <=.
        item = re.split(r'\s+=\s*', item, maxsplit=1)[0].strip()
        match = re.match(r'^(input|output|inout)\b\s*(.*)$', item, flags=re.S)
        if match:
            direction, item = match.groups()
            item = re.sub(r'^\s*wire\b\s*', '', item).strip()
            item = re.sub(r'^(?:logic|reg)\b', '', item).strip()
            datatype = None
            typ = re.match(r'^(\w+::\w+)\s+', item)
            if typ:
                datatype = typ.group(1)
                item = item[typ.end():]
            signed = bool(re.match(r'^signed\b', item))
            item = re.sub(r'^signed\b\s*', '', item).strip()
            packed = ''
            if item.startswith('['):
                width, end = balanced(item, 0, '[', ']')
                packed = '[' + width.strip() + ']'
                item = item[end:].strip()
        m = re.fullmatch(r'(\w+)\s*((?:\[[^\]]+\]\s*)*)', item, flags=re.S)
        if not m or not direction:
            raise ValueError(f'{path}: cannot parse {item!r}')
        signal, unpacked = m.groups()
        if any(x[0] == signal for x in rows):
            raise ValueError(f'{path}: duplicate port {signal}')
        width = datatype if datatype else (packed or '1 位')
        if signed:
            width = 'signed ' + width
        if unpacked.strip():
            width += '；数组 ' + re.sub(r'\s+', '', unpacked)
        desc = '；'.join(re.sub(r'\s+', ' ', x).strip() for x in comments) or line_comments.get(signal, '见所属模块的接口说明')
        rows.append((signal, direction, width, desc))
    return name, rows


def timing(module, signal, direction):
    if module.startswith('conv_window_') and module != 'conv_window_queue':
        return '组合逻辑，同周期响应输入'
    if signal == 'clk':
        return '上升沿触发'
    if signal == 'rst_n':
        if module in ('dma_register_buffer', 'axi_dual_block_dma', 'axi_write_page_guard', 'conv_window_queue'):
            return '低电平有效；主要状态采用异步复位'
        return '低电平有效；状态在时钟上升沿复位'
    if signal == 'abort':
        return '有效时抑制新命令并处理已接收事务'
    if module == 'dma_register_buffer':
        if signal in ('i_valid', 'i_data', 'o_ready'):
            return '输入在 i_valid && o_ready 的上升沿接收'
        return '输出在 o_valid && i_ready 的上升沿接收'
    if module == 'operand_read_cache' and signal in ('flush', 'prefetch_enable', 'a_base', 'a_bytes', 'b_base', 'b_bytes'):
        return '配置在复位或 flush 有效的上升沿采样；flush 清除缓存状态'
    if signal in ('rd_start_ready', 'rd_resource_ready'):
        return '指示是否允许接收读命令或使用资源，结合 rd_start 使用'
    if signal == 'frontend_cols_valid':
        return '与准备的前端描述符字段同时指示列数是否处于允许范围'
    if module == 'axi_block_dma_arbiter' and signal == 'ia_wide_im2col':
        return 'IA 图像命令送入 DMA 时参与宽数据通道选择'
    if signal.endswith('_wr_valid') or signal in ('wr_valid', 'rd_raw_valid', 'quant_raw_valid', 'dw_raw_valid', 'dw_valid'):
        return '对应输出数据有效时置位；该数据输出没有 ready 端口'
    if re.search(r'(?:^|_)(?:ar|aw|w|r|b)(?:valid|ready|addr|len|size|burst|data|strb|last|resp)$', signal):
        return '相应 AXI 通道的 valid 与 ready 同时有效时传输'
    if signal.endswith(('_valid', '_ready')) or signal in ('i_valid', 'o_valid', 'i_ready', 'o_ready'):
        return '有效与就绪同时为 1 的上升沿完成传输；具体接口见上文'
    if signal.endswith('_done') or signal in ('rd_finish_beat',):
        return '命令完成时有效；具体周期见上文'
    if signal.endswith('_busy') or signal in ('busy', 'idle'):
        return '反映当前活动或空闲状态'
    if signal.endswith('_granted') or signal.endswith('_eligible'):
        return '组合计算是否授予或允许接收；与对应 start 共同确定接收'
    if signal.endswith('_start'):
        return '命令启动输入；根据相应接收条件在上升沿采样'
    if module == 'axi_block_dma_arbiter' and direction == 'input':
        for prefix in ('dw_wr', 'kernel', 'quant', 'bias', 'ia', 'dw', 'oa'):
            if signal.startswith(prefix + '_') and not signal.endswith(('_req', '_ready')):
                if '_src_w' in signal:
                    return '与所属写数据 valid 和 ready 的握手同时使用'
                return f'与 {prefix}_start 和 {prefix}_granted 的接收边沿共同使用'
    if signal in ('conv_enable', 'dma_range_enable', 'conv_cfg', 'conv_sched_r', 'conv_sched_groups', 'conv_range_base', 'conv_range_end'):
        return '在 conv_cfg_valid && conv_cfg_ready 的上升沿采样'
    if signal in ('src_wdata', 'src_wmask'):
        return '在 src_wvalid && src_wready 的上升沿接收'
    if signal.startswith(('req_', 'rsp_', 'frontend_', 'win_req_', 'win_rsp_')):
        return '与同组 valid/ready 握手或对应前端状态共同使用'
    if direction == 'input':
        return '在所属命令或配置被接收的上升沿采样，或作为控制条件使用'
    return '与所属数据有效信号或状态条件共同使用'


def precise_timing(module, signal, direction):
    """Describe named protocol events without rewriting other table cells."""
    if module.startswith('conv_window_') and module != 'conv_window_queue':
        return '组合逻辑'
    if signal in ('clk', 'rst_n', 'abort'):
        return timing(module, signal, direction)
    if module == 'dma_register_buffer':
        return timing(module, signal, direction)
    if module == 'operand_read_cache' and signal in ('flush', 'prefetch_enable', 'a_base', 'a_bytes', 'b_base', 'b_bytes'):
        return timing(module, signal, direction)
    axi = re.fullmatch(r'(m_axi_|[sm]_)(ar|aw|r|w|b)(valid|ready|addr|len|size|burst|data|strb|last|resp)', signal)
    if axi:
        prefix, channel, field = axi.groups()
        valid, ready = prefix + channel + 'valid', prefix + channel + 'ready'
        if field in ('valid', 'ready'):
            return f'{valid} && {ready} 时于上升沿传输'
        return f'{valid} 有效时表示当前拍；{valid} && {ready} 时传输'
    if signal.startswith(('win_req_', 'win_rsp_')):
        side = 'win_req' if signal.startswith('win_req_') else 'win_rsp'
        return f'{side}_valid && {side}_ready 时于上升沿传输'
    if signal == 'win_busy':
        return '窗口队列的寄存占用标志；存在未完成窗口时有效'
    if module == 'conv_window_queue':
        if signal == 'configure':
            return '上升沿为 1 时清除队列、在途计数与错误状态'
        if signal == 'enable':
            return '组合控制是否允许接收请求和前端发送'
        if signal == 'busy':
            return '寄存标志；队列中存在未完成窗口时有效'
        if signal == 'frontend_active':
            return '组合输出；前端在途窗口计数非零时有效'
        if signal == 'frontend_cols_valid':
            return '与 frontend_valid 对应的描述符字段共同使用'
        if signal == 'frontend_error':
            return '前端错误置位失败状态；响应侧据此产生最后一次错误传输'
        for prefix in ('frontend_rsp', 'frontend', 'req', 'rsp'):
            if signal.startswith(prefix + '_'):
                if prefix == 'rsp' and signal == 'rsp_error':
                    return '组合输出；rsp_valid 为 1 时表示当前响应错误'
                if prefix == 'rsp' and signal == 'rsp_last':
                    return 'rsp_valid && rsp_ready && rsp_last 时释放队首'
                return f'{prefix}_valid && {prefix}_ready 时于上升沿传输'
    for prefix in ('dw_src_w', 'oa_src_w', 'src_w'):
        if signal.startswith(prefix):
            return f'{prefix}valid && {prefix}ready 时于上升沿传输'
    if signal in ('conv_cfg_valid', 'conv_cfg_ready', 'conv_enable', 'dma_range_enable', 'conv_cfg', 'conv_sched_r', 'conv_sched_groups', 'conv_range_base', 'conv_range_end'):
        return 'conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置'
    if module == 'axi_block_dma_arbiter':
        if signal == 'ia_wide_im2col':
            return 'IA 图像命令送入 DMA 时参与宽数据通道选择'
        if signal in ('idle', 'bus_error', 'o_kernel_eligible', 'conv_error', 'conv_busy', 'win_busy'):
            return '组合状态输出；bus_error 可按参数选择寄存输出' if signal == 'bus_error' else '组合状态输出'
        for prefix in ('dw_wr', 'kernel', 'quant', 'bias', 'ia', 'dw', 'oa'):
            if not signal.startswith(prefix + '_'):
                continue
            suffix = signal[len(prefix) + 1:]
            if suffix == 'req':
                return f'保持请求直至 {prefix}_granted；未启动前可撤销'
            if suffix in ('granted', 'start'):
                return f'{prefix}_start && {prefix}_granted 时于上升沿接收命令'
            if suffix == 'busy':
                return '组合输出，表示该客户端仍有在途命令'
            if suffix == 'done':
                return '对应 DMA 命令完成周期有效；归属由返回标签或写归属确定'
            if suffix == 'error':
                return f'与 {prefix}_done 同周期表示命令错误'
            if direction == 'input':
                return f'{prefix}_start && {prefix}_granted 时于上升沿接收字段'
            if suffix.startswith('raw_'):
                return f'{prefix}_raw_valid 为 1 时原始数据有效'
            qualifier = prefix + ('_valid' if prefix == 'dw' else '_wr_valid')
            return f'{qualifier} 对应通道有效时使用；组合路由结果'
    if module in ('axi_dual_block_dma', 'axi_linear_block_dma'):
        if signal in ('rd_start', 'rd_start_ready') or (direction == 'input' and signal.startswith('rd_')):
            return 'rd_start && rd_start_ready && !abort 时于上升沿接收读命令'
        if signal == 'rd_resource_ready':
            return '组合计算是否允许使用读取资源；配置握手条件单独控制'
        if signal == 'wr_start' or (direction == 'input' and signal.startswith('wr_')):
            return 'wr_start && !wr_busy && !abort 时于上升沿接收写命令'
        if signal in ('wr_slot', 'wr_row', 'wr_col_base', 'wr_data', 'wr_valid', 'wr_use_16bits'):
            return 'wr_valid 对应元素通道有效时使用；输出没有 ready'
        if signal.startswith('rd_raw_'):
            return 'rd_raw_valid 为 1 时原始读取数据和位置有效'
        if signal == 'rd_response_tag':
            return '与对应的有效读取数据同周期使用'
        if signal == 'rd_finish_tag':
            return 'rd_finish_beat 有效时标识完成的读命令'
        if signal == 'rd_finish_beat':
            return ('最后一行的末个读取数据拍接收时有效' if module == 'axi_linear_block_dma'
                     else '线性读取最后一次传输被接收时或图像命令完成时有效')
        if signal == 'rd_done':
            return ('最后一行最后一次传输被接收后的寄存周期有效' if module == 'axi_linear_block_dma'
                    else '线性读取结束后的寄存周期或图像命令输出排空后有效')
        if signal == 'wr_done':
            return '最后写响应接收或中止事务排空后的寄存周期有效'
        if signal in ('rd_error', 'wr_error'):
            return f'{signal[:2]}_done 有效时给出该完成命令的错误状态'
        if signal in ('rd_busy', 'wr_busy', 'conv_busy', 'conv_error', 'win_busy'):
            return '组合状态输出'
    if signal == 'idle':
        return '组合输出；模块无待完成事务时有效'
    return timing(module, signal, direction)


def refine_existing():
    text = MANUAL.read_text(encoding='utf-8')
    before, sep, section = text.partition(MARK)
    if not sep:
        raise SystemExit('missing generated port reference')
    modules = {name: {n: d for n, d, _, _ in rows} for name, rows in (parse(p) for p in FILES)}
    current = None
    result = []
    changes = 0
    for line in section.splitlines(keepends=True):
        heading = re.fullmatch(r'### `(\w+)` 端口\s*', line)
        if heading:
            current = heading.group(1)
        row = re.match(r'^(\| `(\w+)` \| (input|output|inout) \| .*? \| .*? \| )(.*?)( \|\s*)$', line)
        if row and current in modules:
            name, direction = row.group(2), row.group(3)
            if modules[current].get(name) != direction:
                raise ValueError(f'{current}.{name}: direction mismatch')
            replacement = precise_timing(current, name, direction)
            if replacement != row.group(4):
                changes += 1
            line = row.group(1) + replacement + row.group(5)
        result.append(line)
    MANUAL.write_text(before + sep + ''.join(result), encoding='utf-8')
    print(f'Updated {changes} timing cells')


def main():
    if (MANUAL.parent / 'dma').is_dir():
        raise SystemExit('DMA manual is split; edit the individual module documents')
    if sys.argv[1:] == ['--refine-timing']:
        refine_existing()
        return
    original = MANUAL.read_text(encoding='utf-8')
    if MARK in original:
        raise SystemExit('existing generated section requires manual review')
    result = ['\n' + MARK + '\n',
              '位宽保留 RTL 中的参数表达式；数组维度按声明列出。具体命令接收、复位和响应行为见各模块说明。\n']
    for path in FILES:
        module, rows = parse(path)
        result += [f'\n### `{module}` 端口\n',
                   '| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |\n',
                   '|---|---|---|---|---|\n']
        for signal, direction, width, desc in rows:
            width = width.replace('|', '&#124;')
            desc = desc.replace('|', '&#124;')
            result.append(f'| `{signal}` | {direction} | `{width}` | {desc} | {timing(module, signal, direction)} |\n')
        print(f'{module}: {len(rows)} ports')
    MANUAL.write_text(original.rstrip() + '\n' + ''.join(result), encoding='utf-8')


if __name__ == '__main__':
    main()
