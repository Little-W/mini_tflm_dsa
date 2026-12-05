#!/usr/bin/env python3
"""使用独立数值与控制测试，逐周期比较前端的所有公开输出。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from rtl_reference import read_rtl_source

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment
TEST_ROOT = ROOT / 'verif/conv/frontend'
SOURCE = 'rtl/npu/conv/conv_im2col_frontend.sv'
OUTPUTS = ('cfg_ready', 'tile_ready', 'wr_valid', 'wr_slot', 'wr_row', 'wr_col',
           'wr_data', 'wr_mask', 'wr_last', 'tile_done', 'tile_error', 'error', 'busy',
           'coord_hint_ready', 'coord_hint_ready_early', 'coord_final_ready',
           'arvalid', 'araddr', 'arlen', 'arsize', 'arburst', 'rready')


def build_output(value):
    output = resolve_build_directory(value)
    parent = output if output == ROOT / 'build' else output.parent
    os.environ.update(tool_environment(parent))
    return output


def compare_bench(source, register_cache_request=0, register_descriptor=0, cache_response_depth=1):
    match = re.search(r'conv_im2col_frontend\s+#\(.*?\)\s+dut\s*\(.*?\);', source, re.S)
    if match is None:
        raise ValueError('frontend instance missing')
    original = match.group(0)
    if register_cache_request is not None:
        original = original.replace('#(', "#(.REGISTER_CACHE_REQUEST(1'b" +
                                    str(register_cache_request) + "),", 1)
    if register_descriptor is not None:
        original = original.replace('#(', "#(.REGISTER_DESCRIPTOR(1'b" +
                                    str(register_descriptor) + "),", 1)
    if cache_response_depth is not None:
        original = original.replace('#(', '#(.CACHE_RESPONSE_DEPTH(' +
                                    str(cache_response_depth) + '),', 1)
    reference = original.replace('conv_im2col_frontend', 'reference_conv_im2col_frontend', 1)
    reference = reference.replace(' dut (', ' u_reference (', 1)
    declarations = ['integer compared_cycles=0;']
    current = {}
    for name in OUTPUTS:
        connection = re.search(r'\.' + name + r'\s*\(([^)]*)\)', original)
        current[name] = connection.group(1) if connection else name
        if name == 'wr_data':
            declarations.append(f'logic signed [15:0] ref_{name}[$size({current[name]})];')
        else:
            declarations.append(f'logic [$bits({current[name]})-1:0] ref_{name};')
        if connection:
            reference = re.sub(r'\.' + name + r'\s*\([^)]*\)', f'.{name}(ref_{name})', reference)
        elif re.search(r'\.' + name + r'(?=\s*[,\)])', reference):
            reference = re.sub(r'\.' + name + r'(?=\s*[,\)])', f'.{name}(ref_{name})', reference)
        elif '.*' in reference:
            reference = reference.replace('.*', f'.{name}(ref_{name}),.*')
        else:
            raise ValueError(f'frontend output connection missing: {name}')
    scalar = [name for name in OUTPUTS if name != 'wr_data']
    lhs = ','.join(current[name] for name in scalar)
    rhs = ','.join('ref_' + name for name in scalar)
    differences = '\n'.join(
        f'      if ({current[name]} !== ref_{name}) $display("{name} actual=%h expected=%h", '
        f'{current[name]}, ref_{name});' for name in scalar)
    check = f'''
always @(posedge clk) begin
  #1;
  if (rst_n) begin
    compared_cycles++;
    if ({{{lhs}}} !== {{{rhs}}}) begin
{differences}
      $fatal(1,"frontend public output mismatch cycle=%0d",compared_cycles);
    end
    for (int lane=0; lane<$size({current['wr_data']}); lane++)
      if ({current['wr_data']}[lane] !== ref_wr_data[lane])
        $fatal(1,"frontend write data mismatch cycle=%0d lane=%0d",compared_cycles,lane);
  end
end
final $display("FRONTEND_COMPARE_PASS instance=%m cycles=%0d",compared_cycles);
'''
    replacement = original + '\n' + '\n'.join(declarations) + '\n' + reference + '\n' + check
    return source[:match.start()] + replacement + source[match.end():]


def widen_memory(source):
    if re.search(r"parameter\s+int[^;]*\bBUS_WIDTH\s*=", source):
        return source
    source = source.replace('parameter int SIZE=16, LANES=2, CACHE_POLICY=3;',
        'parameter int SIZE=16, LANES=2, CACHE_POLICY=3, BUS_WIDTH=32;\n'
        '  localparam int BUS_BYTES=BUS_WIDTH/8, BUS_SHIFT=$clog2(BUS_BYTES);')
    source = source.replace('logic [31:0] araddr,rdata;', 'logic [31:0] araddr;\n  logic [BUS_WIDTH-1:0] rdata;')
    source = source.replace('conv_im2col_frontend #(.SIZE(SIZE),', 'conv_im2col_frontend #(.BUS_WIDTH(BUS_WIDTH),.SIZE(SIZE),')
    source = source.replace('arsize==0 || arsize==2', "arsize==0 || arsize==3'(BUS_SHIFT)")
    source = source.replace("rdata<=32'ha5b6c7d8;", "rdata<=BUS_WIDTH'(64'ha5b6c7d8_9aaabcdd);")
    source = source.replace('mem_size==4 && mem_addr[1:0]!=0', 'mem_size==BUS_BYTES && (mem_addr&(BUS_BYTES-1))!=0')
    source = source.replace('for (int b=0;b<4;b++)', 'for (int b=0;b<BUS_BYTES;b++)')
    source = source.replace('(mem_addr&3)', '(mem_addr&(BUS_BYTES-1))')
    return source


def run(command, log, timeout=240):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=log.parent, env=tool_environment(log.parent), stdout=stream,
                       stderr=subprocess.STDOUT, check=True, timeout=timeout)


def reviewed_warnings(log, register_descriptor=None):
    warnings = [line for line in log.read_text().splitlines() if line.startswith('%Warning')]
    reviewed = {'UNUSEDSIGNAL', 'UNUSEDPARAM', 'BLKSEQ', 'PROCASSINIT', 'SYNCASYNCNET'}
    def expected_constant_count(line):
        frontend = re.match(r"%Warning-CMPCONST: (.*(?:conv_im2col_frontend|reference_frontend)\.sv):(\d+):", line)
        if frontend is not None:
            statement = Path(frontend[1]).read_text().splitlines()[int(frontend[2]) - 1].strip()
            # 输出通道数超过小尺寸分块时，最大通道索引与窄计数器的比较恒为假。
            return statement in {
                "(past_active_q || (group_lane_allowed[lane] && TILE_COUNT_W'(lane)<active_remaining)) &&",
                "assign candidate_allowed[source] = TILE_COUNT_W'(lane) < active_update_candidate[source];",
                "assign column_allowed[source] = TILE_COUNT_W'(lane) < column_update_candidate[source];",
                "assign active_allowed[step] = TILE_COUNT_W'(lane) < active_count;",
                "assign remaining_allowed[step] = TILE_COUNT_W'(lane) < remaining_count;",
                "if (!rst_n) column_lane_allowed_q[lane] <= $unsigned(TILE_COUNT_W'(lane)) < $unsigned(TILE_COUNT_W'(SIZE));",
            }
        match = re.match(r"%Warning-CMPCONST: (.*(?:conv_read_cache|conv_windowed_cache)\.sv):(\d+):", line)
        if match is None:
            return False
        statement = Path(match[1]).read_text().splitlines()[int(match[2]) - 1].strip()
        # 单个需求名额使用一位计数器，保留参数化队列的上界检查。
        return statement in {
            "if (request_count > DQ_CW'(1))",
            "if (request_count > DQ_CW'(1)) lookup_candidate_select = 2'd1;",
            "(request_count > DQ_CW'(1) && lookup_next_work_match);",
            "assert(outstanding_count<=DQ_CW'(DEMAND_DEPTH));",
            "assert(request_count<=DQ_CW'(DEMAND_DEPTH));",
            "assert(response_count<=DQ_CW'(DEMAND_DEPTH));",
        }

    def expected_ram_style_padding(line):
        match = re.match(r"%Warning-WIDTHEXPAND: (.*rtl/common/regfile\.v):(\d+):", line)
        if match is None:
            return False
        statement = Path(match[1]).read_text().splitlines()[int(match[2]) - 1].strip()
        return statement == 'parameter [8*16-1:0] p_ram_style = "auto",' and \
            "Operator VAR 'p_ram_style' expects 128 bits" in line

    def expected_reference_ready_feedback(line):
        # 参考版本在直接接收模式仍保留恒为零的描述符有效寄存器。
        # 复位后的直接接收状态不使用该反馈，仅允许对应参考实例的结构诊断。
        if register_descriptor != 0:
            return False
        match = re.match(r"%Warning-UNOPTFLAT: (.*reference_frontend\.sv):(\d+):", line)
        return match is not None and line.endswith("u_reference.tile_ready'") and \
            Path(match[1]).read_text().splitlines()[int(match[2])-1].strip() == "output logic tile_ready,"

    unexpected = [line for line in warnings
                  if line.split(':', 1)[0].removeprefix('%Warning-') not in reviewed
                  and not expected_constant_count(line)
                  and not expected_ram_style_padding(line)
                  and not expected_reference_ready_feedback(line)
                  and not (line.startswith('%Warning-PINMISSING:') and
                           '/rtl/npu/conv/tile_path/conv_ia_tile_path.sv:' in line and
                           line.endswith("pin: 'wr_last'"))]
    if unexpected:
        raise AssertionError(f'unreviewed RTL diagnostics: {unexpected}')
    return warnings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--reference-ref', default='7142f8ee41342454d9e27cae078c8e35a584685c')
    parser.add_argument('--reference-source-root', type=Path,
                        help='包含固定参考 RTL 的独立源码目录')
    parser.add_argument('--candidate-source-root', type=Path, default=ROOT,
                        help='包含候选 RTL 的独立源码目录')
    parser.add_argument('--verilator', default=shutil.which('verilator') or 'verilator')
    parser.add_argument('--lanes', nargs='+', type=int, choices=(1, 2, 4, 8, 16), default=[2, 4])
    parser.add_argument('--sizes', nargs='+', type=int, choices=(4, 8, 16), default=[4, 8, 16])
    parser.add_argument('--cache-sets', type=int, default=16)
    parser.add_argument('--line-bytes', type=int, default=16)
    parser.add_argument('--narrow-mode', type=int, choices=(0, 1, 2), default=0,
                        help='0 为宽输出，1 为窄输出，2 为逐分块交替')
    parser.add_argument('--fpga', action='store_true', help='启用 XILINX_FPGA 配置')
    parser.add_argument('--synthesis', action='store_true', help='验证 SYNTHESIS 条件下的 RTL 表达式')
    parser.add_argument('--register-cache-request', type=int, choices=(0, 1), default=0,
                        help='显式选择两个比较实例的请求寄存配置')
    parser.add_argument('--register-descriptor', type=int, choices=(0, 1), default=0,
                        help='显式选择两个比较实例的描述符寄存配置')
    parser.add_argument('--cache-response-depth', type=int, default=1,
                        help='显式选择两个比较实例的缓存响应队列深度')
    args = parser.parse_args()
    try:
        out = resolve_build_directory(args.out)
    except ValueError as error:
        parser.error(str(error))
    out.mkdir(parents=True, exist_ok=True)
    content = ((args.reference_source_root.resolve() / SOURCE).read_text()
               if args.reference_source_root else
               read_rtl_source(f'{args.reference_ref}:{SOURCE}', cwd=ROOT, text=True))
    reference = out / 'reference_frontend.sv'
    reference.write_text(content.replace('module conv_im2col_frontend', 'module reference_conv_im2col_frontend', 1))
    common = runpy.run_path(str(TEST_ROOT / 'tools/run_rtl.py'))['FILES']
    common = [Path(path) for path in common if not Path(path).is_relative_to(TEST_ROOT / 'tests')]
    candidate_root = args.candidate_source_root.resolve()
    common = [candidate_root / path.relative_to(ROOT)
              if path.is_relative_to(ROOT) and path.relative_to(ROOT).parts[0] == 'rtl' else path
              for path in common]
    if args.synthesis:
        monitor_root = out / 'synthesis_monitors'
        monitor_root.mkdir(exist_ok=True)
        for index, path in enumerate(common):
            if path.is_relative_to(ROOT / 'test/monitors'):
                monitor = monitor_root / path.name
                # 验证观察模块保持启用，生产源码使用完整综合条件。
                monitor.write_text('`undef SYNTHESIS\n' + path.read_text() +
                                   '\n`define SYNTHESIS 1\n')
                common[index] = monitor
    bench = out / 'tb_conv_im2col_frontend.sv'
    bench.write_text(compare_bench(widen_memory((TEST_ROOT / 'tests/tb_conv_im2col_frontend.sv').read_text()),
                                   args.register_cache_request, args.register_descriptor, args.cache_response_depth))
    control = out / 'tb_conv_control.sv'
    control.write_text(compare_bench((TEST_ROOT / 'tests/tb_conv_control.sv').read_text(),
                                     args.register_cache_request, args.register_descriptor, args.cache_response_depth))
    simulator = args.verilator
    results = []
    cases = [(size, width, window, lanes) for lanes in args.lanes for size, width, window in
             [(4, 32, 0), (8, 64, 0), (16, 64, 0), (16, 64, 1)] if size in args.sizes]
    compile_options = [f'-I{candidate_root / "include"}', '--output-groups', '0', '--output-split', '12000', '-CFLAGS', '-std=c++20 -O1',
                       '-MAKEFLAGS', 'OPT_FAST=-O1 OPT_SLOW=-O0 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E']
    for size, width, window, lanes in cases:
        case = out / f's{size}_b{width}_l{lanes}_window{window}'
        case.mkdir(exist_ok=True)
        vectors = case / 'vectors.txt'
        run([sys.executable, TEST_ROOT / 'tests/gen_rtl_vectors.py', '--size', size, '--out', vectors], case / 'vectors.log')
        top = 'tb_conv_im2col_frontend'
        sources = [*common, reference, bench]
        hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}
        run([simulator, '--binary', '--timing', '--assert', '-DNPU_SIM_ASSERT', '-DCONV_ASSERT', '-Wno-fatal',
             *(['-DXILINX_FPGA=1'] if args.fpga else []),
             *(['-DSYNTHESIS=1'] if args.synthesis else []),
             '--top-module', top, f'-GSIZE={size}', f'-GBUS_WIDTH={width}', f'-GLANES={lanes}',
             f'-GCACHE_SETS={args.cache_sets}', f'-GLINE_BYTES={args.line_bytes}', f'-GNARROW_MODE={args.narrow_mode}',
             f"-GWINDOWED=1'b{window}", f"-GPREFETCH=1'b{window}", '--Mdir', case / 'obj', '-j', '2',
             *compile_options, *sources], case / 'build.log')
        warnings = reviewed_warnings(case / 'build.log', args.register_descriptor)
        run([case / 'obj' / f'V{top}', f'+VECTORS={vectors}'], case / 'run.log')
        output = (case / 'run.log').read_text()
        if 'RTL_FRONTEND_PASS' not in output or 'FRONTEND_COMPARE_PASS' not in output:
            raise AssertionError(f'frontend success marker missing: {case}')
        for path, digest in hashes.items():
            if hashlib.sha256(Path(path).read_bytes()).hexdigest() != digest:
                raise AssertionError(f'source changed during comparison: {path}')
        results.append({'SIZE': size, 'BUS_WIDTH': width, 'LANES': lanes, 'windowed_prefetch': window, 'passed': True,
                        'source_sha256': hashes, 'warnings': warnings, 'summary': [line for line in output.splitlines()
                            if line.startswith(('RTL_FRONTEND_PASS', 'FRONTEND_COMPARE_PASS'))]})
        print(results[-1]['summary'], flush=True)
        for temporary in (case / 'obj').iterdir():
            if temporary.suffix in ('.o', '.gch'):
                temporary.unlink()
    case = out / 'control'
    case.mkdir(exist_ok=True)
    top = 'tb_conv_control'
    run([simulator, '--binary', '--timing', '--assert', '-DNPU_SIM_ASSERT', '-DCONV_ASSERT', '-Wno-fatal',
         *(['-DXILINX_FPGA=1'] if args.fpga else []),
         *(['-DSYNTHESIS=1'] if args.synthesis else []),
         '--top-module', top, '--Mdir', case / 'obj', '-j', '2', *compile_options,
         *common, reference, control], case / 'build.log')
    warnings = reviewed_warnings(case / 'build.log', args.register_descriptor)
    run([case / 'obj' / f'V{top}'], case / 'run.log')
    output = (case / 'run.log').read_text()
    if 'RTL_CONTROL_PASS' not in output or 'FRONTEND_COMPARE_PASS' not in output:
        raise AssertionError('control success marker missing')
    results.append({'control': True, 'passed': True, 'warnings': warnings, 'summary': [line for line in output.splitlines()
                    if line.startswith(('RTL_CONTROL_PASS', 'FRONTEND_COMPARE_PASS'))]})
    for temporary in (case / 'obj').iterdir():
        if temporary.suffix in ('.o', '.gch'):
            temporary.unlink()
    report = {'passed': True, 'reference_ref': None if args.reference_source_root else args.reference_ref,
              'reference_source_root': str(args.reference_source_root.resolve()) if args.reference_source_root else None,
              'register_cache_request': args.register_cache_request,
              'register_descriptor': args.register_descriptor, 'cache_sets': args.cache_sets,
              'cache_response_depth': args.cache_response_depth,
              'line_bytes': args.line_bytes, 'narrow_mode': args.narrow_mode, 'fpga': args.fpga, 'synthesis': args.synthesis,
              'configurations': results}
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
    print('FRONTEND_COMPARISON_PASS', out / 'summary.json')


if __name__ == '__main__':
    main()
