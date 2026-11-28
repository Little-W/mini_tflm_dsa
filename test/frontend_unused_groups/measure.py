#!/usr/bin/env python3
"""测量实际纪元、完整字节步长和条件加一在寄存器之间的资源与组合级数。"""
from __future__ import annotations
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys

from cases import HERE, ROOT, byte_module, geometry_instance


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, log):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                       stderr=subprocess.STDOUT, check=True)


def wrapper(name, input_width, output_width, body, extra=''):
    return f'''// 同时保存全部输入与实际使用的结果，测量完整寄存器间组合图。
module measurement(
 input logic i_clk, // 输入和结果的采样时钟
 input logic [{input_width-1}:0] i_data, // 相互独立的全部计算输入
 output logic [{output_width-1}:0] o_data // 完整计算结果或生产实际使用的纪元
);
logic [{input_width-1}:0] data_q;
wire [{output_width-1}:0] result;
always_ff @(posedge i_clk)begin data_q<=i_data;o_data<=result;end
{body}
endmodule
{extra}
'''


def measured_cases():
    increments = [(17, 6, 0), (28, 5, 0), (29, 5, 0), (28, 6, 0),
                  (29, 6, 0), (32, 6, 0), (32, 4, 0), (33, 4, 1)]
    for current in (False, True):
        label = 'current' if current else 'reference'
        suffix = '' if current else '_reference'
        input_offset = output_offset = 0
        body = ''
        for index, (width, group, native) in enumerate(increments):
            body += f'''conditional_increment{suffix} #(.p_width({width}),.p_group_width({group}),.p_native_groups({native})) u_increment_{index}(
 .i_value(data_q[{input_offset}+:{width}]),.i_enable(data_q[{input_offset+width}]),
 .o_result(result[{output_offset}+:{width}]));
'''
            input_offset += width+1
            output_offset += width
        yield 'increments_'+label, wrapper('increments', input_offset, output_offset, body)
        body = f'''conv_group_range_select{suffix} #(.p_choices(8),.p_width(9)) u_selector(
 .i_select(data_q[7:0]),.i_data(data_q[8+:72]),.o_data(result));'''
        yield 'selector_default_'+label, wrapper('selector_default', 80, 9, body)
        for lanes in (8, 16):
            if current:
                instance = geometry_instance().replace('i_c.group_offset', 'offset')
                instance = instance.replace('i_ch[17:0]', 'channel[17:0]').replace('i_chunk_selected', 'selected')
            else:
                instance = '''conv_stream_epoch_sum_reference #(.p_lanes(p_lanes)) u_stream_epoch(
 .i_offset(offset),.i_channel(channel[17:0]),.i_selected(selected),.o_sum(stream_channel_sum));'''
            body = f'''localparam integer p_lanes={lanes};
logic [15:0] offset;
logic [31:0] channel;
logic [{lanes}:0] selected;
logic format_s16,short_pixel;
logic [17:0] stream_channel_sum;
assign {{short_pixel,format_s16,selected,channel,offset}}=data_q;
{instance}
assign result=short_pixel ? 32'd0 : ({{14'd0,stream_channel_sum}}<<format_s16)>>7;
'''
            yield f'epoch_l{lanes}_'+label, wrapper('epoch', 51+lanes, 32, body)
            byte_suffix = 'current' if current else 'reference'
            body = f'''byte_step_{byte_suffix} u_byte(
 .o_addr(data_q[31:0]),.o_chunk_selected(data_q[32+:{lanes+1}]),
 .format_s16(data_q[{lanes+33}]),.next_byte_addr(result));'''
            yield f'byte_l{lanes}_'+label, wrapper('byte', lanes+34, 32, body, byte_module(lanes, current))


def compress_completed(folder, records):
    for path in sorted(folder.rglob('*')):
        if path.is_file() and (path.suffix == '.il' or path.name in ('mapped.json', 'mapped.v')):
            raw = path.read_bytes()
            target = path.with_name(path.name+'.gz')
            with target.open('wb') as stream:
                with gzip.GzipFile(filename='', mode='wb', fileobj=stream, mtime=0) as archive:
                    archive.write(raw)
            if gzip.decompress(target.read_bytes()) != raw:
                raise RuntimeError('压缩文件的解压内容发生变化')
            records.append(dict(path=str(path), raw_bytes=len(raw), raw_sha256=hashlib.sha256(raw).hexdigest(),
                                compressed=str(target), compressed_sha256=digest(target)))
            path.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    config = {}
    hashes = {str(ROOT/name): digest(ROOT/name) for name in
              ('rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv', 'rtl/npu/conv/im2col/stream/conv_im2col_stream.sv')}
    for name, body in measured_cases():
        source = out/(name+'.sv')
        source.write_text(body)
        sources = resolve([source, *sorted((HERE/'reference').glob('*.sv'))], ROOT)
        config[name] = dict(top='measurement', parameters={},
            options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1'],
            sources=list(map(str, sources)), configuration='全部计算输入和结果均连接寄存器')
        hashes.update({str(path): digest(path) for path in sources})
    config_path = out/'cases.json'
    config_path.write_text(json.dumps(config, ensure_ascii=False, indent=2)+'\n')
    rows, compressed = {}, []
    for name in config:
        execute([sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--case-config', config_path,
                 '--cases', name, '--out', out/'pre', '--through', 'pre_lut'], out/(name+'_pre.log'))
        mapped = out/(name+'_mapped')
        execute([sys.executable, ROOT/'scripts/fpga/remap_fpga_luts.py', '--source', out/'pre'/name,
                 '--out', mapped, '--mode', 'physical-cost', '--delay-target-ps', '6667',
                 '--wire-delay-ps', '300', '--max-lut-inputs', '8', '--discard-abc9-temporaries'],
                out/(name+'_map.log'))
        result = json.loads((mapped/'metrics.json').read_text())
        if not result['paths']['graph_complete'] or result['paths']['combinational_cycle_nodes']:
            raise RuntimeError('局部映射图未完成或包含组合环路')
        rows[name] = dict(resources=result['resources'],
            longest_register_path_cells=result['paths']['longest_register_path_cells'],
            graph_complete=True, mapped_sha256=digest(mapped/'mapped.json'),
            metrics_sha256=digest(mapped/'metrics.json'))
        compress_completed(out/'pre'/name, compressed)
        compress_completed(mapped, compressed)
        (out/'compressed_files.json').write_text(json.dumps(compressed, ensure_ascii=False, indent=2)+'\n')
        print(json.dumps(dict(name=name, logic_lut=result['resources']['logic_lut_cells'],
            max_depth=result['paths']['longest_register_path_cells'])), flush=True)
        (out/'progress.json').write_text(json.dumps(rows, ensure_ascii=False, indent=2)+'\n')
    if any(digest(path) != expected for path, expected in hashes.items()):
        raise RuntimeError('映射期间输入源码发生变化')
    comparisons = {}
    for name in rows:
        if not name.endswith('_reference'):
            continue
        stem = name.removesuffix('_reference')
        reference, current = rows[name], rows[stem+'_current']
        comparisons[stem] = dict(
            logic_lut_delta=current['resources']['logic_lut_cells']-reference['resources']['logic_lut_cells'],
            reference_depth=reference['longest_register_path_cells'], current_depth=current['longest_register_path_cells'])
    report = dict(passed=True, reference_revision='737cf568', source_sha256=hashes, cases=rows, comparisons=comparisons,
                  scope='独立参数组合及实际连接的完整寄存器间图')
    (out/'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')


if __name__ == '__main__':
    main()
