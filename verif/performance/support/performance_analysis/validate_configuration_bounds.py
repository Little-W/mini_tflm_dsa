#!/usr/bin/env python3
"""Validate AXI DMA limits and unified NPU shared-RAM configurations."""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import resource
import subprocess
import sys
import time


BUS_WIDTHS = (32, 64)
BANK_BYTES = (2048, 4096, 8192)
BANK_COUNTS = (6, 7, 8, 9)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def segment_checks(scope, bus_width, dma_bytes):
    beat_bytes = bus_width // 8
    beats = dma_bytes // beat_bytes
    lines = [f"assert({scope}.BUS_WIDTH=={bus_width});",
             f"assert({scope}.DMA_MAX_BYTES=={dma_bytes});"]
    cases = ((0x1000, 256, beats), (0x1000, 1, 1),
             (0x2000-beat_bytes, 256, 1),
             (0x2000-2*beat_bytes, 256, min(2, beats)))
    lines += [f"force {scope}.rd_linear_read_mode=1'b0;",
              f"force {scope}.rd_rows_to_read=32'd1;",
              f"force {scope}.rd_row_stride=32'd0;"]
    for address, remaining, expected in cases:
        lines += [f"force {scope}.rd_base_addr=32'h{address:08x};",
                  f"force {scope}.rd_burst_len_m1=8'd{remaining-1};",
                  '#1;', f"assert({scope}.rd_first_segment==9'd{expected});"]
    lines += [f'release {scope}.{port};' for port in
              ('rd_linear_read_mode', 'rd_rows_to_read', 'rd_row_stride',
               'rd_base_addr', 'rd_burst_len_m1')]
    lines += [f"force {scope}.wr_cmd_beat_cnt=9'd0;",
              f"force {scope}.wr_beat_cnt=9'd0;"]
    for address, remaining, expected in cases:
        lines += [f"force {scope}.wr_cmd_row_addr_cur=32'h{address:08x};",
                  f"force {scope}.wr_data_row_addr_cur=32'h{address:08x};",
                  f"force {scope}.wr_cfg_burst_len_m1=8'd{remaining-1};", '#1;',
                  f"assert({scope}.wr_selected_last_beat[0]==9'd{expected-1});",
                  f"assert({scope}.wr_selected_last_beat[1]==9'd{expected-1});"]
    lines += [f'release {scope}.{port};' for port in
              ('wr_cmd_beat_cnt', 'wr_beat_cnt', 'wr_cmd_row_addr_cur',
               'wr_data_row_addr_cur', 'wr_cfg_burst_len_m1')]
    return lines


def unified_testbench(bus_width):
    cases = [dict(bank_bytes=size, bank_count=count, shared=True)
             for size in BANK_BYTES for count in BANK_COUNTS]
    cases += [dict(bank_bytes=size, bank_count=7, frames=1, shared=True)
              for size in BANK_BYTES]
    cases += [dict(bank_bytes=size, bank_count=count, shared=False)
              for size, count in ((512, 7), (1536, 7), (1024, 7), (2048, 5), (2048, 10))]
    cases += [dict(bank_bytes=2048, bank_count=7, total_bytes=14337, shared=False)]
    instances, checks = [], []
    for index, case in enumerate(cases):
        size, count, enabled = case['bank_bytes'], case['bank_count'], case['shared']
        frames = case.get('frames', 16)
        max_ia_banks = 4 if count >= 8 else 2
        output_banks = max(min(frames*2, 32), max_ia_banks*size//512 if enabled else 1)
        total = case.get('total_bytes', size * count)
        scope = f'n{index}'
        core = scope + '.u_npu_top'
        arbiter = core + '.u_block_dma_arbiter'
        dma = arbiter + '.u_dma'
        frontend = dma + '.g_im2col.u_frontend'
        register = scope + '.u_npu_axil_reg_if'
        pool = core + '.u_compute_core.u_ps_buffer.g_compressed.u_store'
        total_override = f',.SHARED_TOTAL_BYTES({total})' if 'total_bytes' in case else ''
        instances.append(
            f"npu_axil_top #(.BUS_WIDTH({bus_width}),.DMA_MAX_BYTES(16),"
            f".PS_FRAME_COUNT({frames}),.SHARED_BANK_BYTES({size}),.SHARED_BANK_COUNT({count}){total_override}) "
            f"{scope}(.clk(1'b0),.rst_n(1'b0));")
        checks += [f"assert({scope}.SHARED_CAPABLE==1'b{int(enabled)});",
                   f"assert({register}.SHARED_CAPABLE==1'b{int(enabled)});",
                   f"assert({core}.SHARED_RAM_ENABLED==1'b{int(enabled)});",
                   f"assert({core}.BUS_WIDTH=={bus_width});",
                   f"assert({core}.SHARED_BANK_BYTES=={size});",
                   f"assert({core}.SHARED_TOTAL_BYTES=={total});",
                   f"assert({register}.AXI_DATA_BITS=={bus_width});",
                   f"assert({core}.OA_FIFO_BANKS=={output_banks});",
                   f"assert({scope}.MATRIX_S8_BANKS=={output_banks});",
                   f"assert({register}.MATRIX_S8_BANKS=={output_banks});",
                   f"assert({register}.DMA_MAX_BYTES==16);"]
        for component in (arbiter, dma, frontend, frontend+'.u_cache',
                          frontend+'.u_cache.g_window.u_window',
                          frontend+'.u_cache.g_window.u_window.u_span'):
            checks += [f"assert({component}.DMA_MAX_BYTES==16);",
                       f"assert({component}.BUS_WIDTH=={bus_width});"]
        # 各层实例核对参数传播，独立 DMA 实例覆盖全部合法上限和页内分段计算。
        checks += [f"assert({dma}.u_linear.BUS_WIDTH=={bus_width});",
                   f"assert({dma}.u_linear.DMA_MAX_BYTES==16);",
                   f"assert({dma}.u_linear.MAX_BURST_BEATS=={16//(bus_width//8)});"]
        if enabled:
            ram = core + '.g_shared_ia_ps.g_channels.u_ram'
            checks += [f"assert({register}.SHARED_TOTAL_BYTES=={total});",
                       f"assert({register}.SHARED_BANK_BYTES=={size});",
                       f"assert({register}.SHARED_IA_BANK_MASK==32'h{0x16 if count >= 8 else 0x6:x});",
                       f"assert({register}.PS_DIRECTORY_ROWS==1024);",
                       f"assert({core}.p_fixed_ps_channels==1'b1);",
                       f"assert({ram}.p_bank_bytes=={size});",
                       f"assert({ram}.p_total_bytes=={total});",
                       f"assert({ram}.p_banks=={count});",
                       f"assert({ram}.p_rows=={size//16});",
                       f"assert({core}.IA_MAX_CACHE_BLOCKS=={max_ia_banks*size//512});",
                       f"assert({pool}.EXTERNAL_RAM==1);",
                       f"assert({pool}.POOL_BYTES=={total-size});",
                       f"assert({pool}.BANK_BYTES=={size});",
                       f"assert({pool}.BANKS=={count-1});",
                       f"assert({pool}.BANK_DEPTH=={size//16});",
                       f"assert({pool}.DIRECTORY_ROWS==1024);"]
        else:
            checks += [f"assert({register}.SHARED_TOTAL_BYTES==0);",
                       f"assert({register}.SHARED_BANK_BYTES==0);",
                       f"assert({register}.SHARED_IA_BANK_MASK==0);",
                       f"assert({register}.PS_DIRECTORY_ROWS==0);"]
    source = ('`timescale 1ns/1ps\nmodule parameter_test(output logic passed);\n' + '\n'.join(instances) +
              '\ninitial begin\npassed=0;\n' + '\n'.join(checks) + '\npassed=1;\nend\nendmodule\n')
    return source, cases, sum(line.startswith('assert(') for line in checks)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', type=Path, default=Path(__file__).resolve().parents[4],
                        help='Source repository to validate (default: this repository)')
    parser.add_argument('--out', type=Path, required=True,
                        help='Directory for generated tests, binaries, logs, and summary.json')
    parser.add_argument('--verilator', default=os.environ.get('VERILATOR', 'verilator'),
                        help='Verilator executable (default: VERILATOR environment variable or PATH)')
    parser.add_argument('--compile-timeout', type=float, default=900,
                        help='Maximum seconds for each generation or compilation command')
    parser.add_argument('--jobs', type=int, default=2,
                        help='Parallel C++ compilation jobs')
    args = parser.parse_args()
    if args.jobs < 1 or args.compile_timeout <= 0:
        parser.error('jobs and compile-timeout must be positive')
    repo, out = args.repo.resolve(), args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    started = time.monotonic()
    builder = repo/'verif/tflm/model_benchmark/support/build_sim.py'
    if not builder.is_file():
        builder = repo/'verif/tflm/cases/model_benchmark/build_sim.py'
    spec = importlib.util.spec_from_file_location('configuration_build_sim', builder)
    build_sim = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(build_sim)
    sys.path.insert(0, str(repo))
    from scripts.capacity.config import DEFAULTS, validate_config

    source_list, source_args = build_sim.filelist_sources(
        repo/'veri/flist/dut_axil.f', repo/'veri/sim', repo/'picorv32')
    all_sources = set(source_list)
    all_sources.add(builder)
    all_sources.update(repo/name for name in (
        'scripts/capacity/config.py',
        'scripts/capacity/model.py', 'verif/performance/support/performance_analysis/validate_configuration_bounds.py'))
    all_sources.update((repo/'rtl/npu/ps_compact').glob('*.svh'))
    before = {str(path.relative_to(repo)): digest(path) for path in sorted(all_sources)}
    rejected_python, accepted_python = [], []
    for bus_width in BUS_WIDTHS:
        for value in (0, 12, 512, 512*(bus_width//8)):
            options = dict(bus_width=bus_width, dma_max_bytes=value,
                           shared_bank_bytes=2048, shared_bank_count=7)
            try:
                build_sim.build_sim(out/f'python_dma_w{bus_width}_{value}', **options)
            except ValueError as error:
                if 'Invalid simulator configuration' not in str(error):
                    raise
                rejected_python.append(dict(kind='dma', **options))
            else:
                raise RuntimeError(f'Benchmark accepted DMA_MAX_BYTES={value} for AXI{bus_width}')
        for size in BANK_BYTES:
            for count in BANK_COUNTS:
                values = dict(DEFAULTS, NPU_AXI_DATA_WIDTH=bus_width,
                              SHARED_BANK_BYTES=size, SHARED_BANK_COUNT=count)
                validate_config(values, check_budget=False)
                accepted_python.append(dict(bus_width=bus_width, bank_bytes=size, bank_count=count))
        for size, count in ((0, 7), (512, 7), (1536, 7), (1024, 7), (2048, 0), (2048, 5), (2048, 10)):
            options = dict(bus_width=bus_width, shared_bank_bytes=size, shared_bank_count=count)
            try:
                build_sim.build_sim(out/f'python_shared_w{bus_width}_b{size}_n{count}', **options)
            except ValueError as error:
                if 'Shared RAM' not in str(error):
                    raise
                rejected_python.append(dict(kind='shared', **options))
            else:
                raise RuntimeError(f'Benchmark accepted shared bank geometry {size} x {count}')
    main_cpp = out/'main.cpp'
    main_cpp.write_text('''#include "Vparameter_test.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
    VerilatedContext context;
    context.commandArgs(argc, argv);
    Vparameter_test top{&context};
    for (unsigned event = 0; event < 4096 && !context.gotFinish(); ++event) {
        top.eval();
        if (top.passed) {
            top.final();
            std::puts("CONFIGURATION_BOUNDS_PASS");
            return 0;
        }
        if (!top.eventsPending()) break;
        context.time(top.nextTimeSlot());
    }
    top.final();
    return 2;
}
''')
    records = []

    def execute(name, sv, sources, *, expected_accept=True, rejection_marker=None,
                defines=(), details=None):
        directory = out/name
        directory.mkdir(parents=True, exist_ok=True)
        tb = directory/'parameter_test.sv'
        tb.write_text(sv)
        command = [args.verilator, '--cc', '--exe', '--assert', '--timing', '--flatten',
                   '-Wno-fatal', '-Wno-PINMISSING',
                   '--top-module', 'parameter_test', '--Mdir', str(directory/'obj'),
                   '--output-groups', '0', '--output-split', '12000',
                   '-CFLAGS', '-std=c++20', *defines, *sources, str(tb), str(main_cpp)]
        compile_command = ['make', '-C', str(directory/'obj'), '-f', 'Vparameter_test.mk', '-j', str(args.jobs),
                           'OPT_FAST=-O0', 'OPT_SLOW=-O0', 'OPT_GLOBAL=-O0',
                           'VK_PCH_I_FAST=', 'VK_PCH_I_SLOW=', 'CFG_CXXFLAGS_PCH=-E']
        for cmd, filename in ((command, 'generate.log'), (compile_command, 'compile.log')):
            with (directory/filename).open('w') as stream:
                result = subprocess.run(cmd, cwd=repo, stdout=stream, stderr=subprocess.STDOUT,
                                        timeout=args.compile_timeout)
            if result.returncode:
                raise RuntimeError(f'{name}: see {directory/filename}: '+(directory/filename).read_text()[-3000:])
        binary = directory/'obj/Vparameter_test'
        result = subprocess.run([str(binary)], cwd=repo, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=30)
        (directory/'run.log').write_text(result.stdout)
        accepted = result.returncode == 0 and 'CONFIGURATION_BOUNDS_PASS' in result.stdout
        passed = accepted if expected_accept else result.returncode != 0 and rejection_marker in result.stdout
        if not passed:
            raise RuntimeError(f'{name}: unexpected configuration result: {result.stdout}')
        record = dict(name=name, passed=True, expected_accept=expected_accept, accepted=accepted,
                      returncode=result.returncode, generate_command=command, compile_command=compile_command,
                      run_command=[str(binary)], testbench_sha256=digest(tb), binary_sha256=digest(binary))
        if details:
            record.update(details)
        records.append(record)
        print(json.dumps({key: record[key] for key in ('name', 'passed', 'accepted')}), flush=True)
        for path in (directory/'obj').iterdir():
            if path.suffix in ('.o', '.d', '.gch'):
                path.unlink()

    dma_sources = [str(repo/name) for name in ('rtl/common/regfile.v',
                                              'rtl/common/add_equal.sv',
                                              'rtl/npu/dma/block/axi_linear_block_dma.sv',
                                              'rtl/npu/conv/axi_read/conv_axi_span_reader.sv')]
    supported_by_bus = {bus: [bus//8 * 2**power for power in range(9)] for bus in BUS_WIDTHS}
    for bus_width, supported in supported_by_bus.items():
        for name, values, accepted in (
            ('supported_values', supported, True), ('reject_zero', (0,), False),
            ('reject_short_beat', (bus_width//16,), False),
            ('reject_non_power_of_two', (12,), False), ('reject_over_limit', (supported[-1]*2,), False),
        ):
            instances, checks = [], []
            for index, value in enumerate(values):
                instances += [f"axi_linear_block_dma #(.BUS_WIDTH({bus_width}),.DMA_MAX_BYTES({value})) "
                              f"linear{index}(.clk(1'b0),.rst_n(1'b0));",
                              f"conv_axi_span_reader #(.BUS_WIDTH({bus_width}),.DMA_MAX_BYTES({value})) "
                              f"span{index}(.clk(1'b0),.rst_n(1'b0));"]
                if accepted:
                    checks += segment_checks(f'linear{index}', bus_width, value)
                    checks += [f'assert(span{index}.DMA_MAX_BYTES=={value});',
                               f'assert(span{index}.BUS_WIDTH=={bus_width});']
            sv = ('`timescale 1ns/1ps\nmodule parameter_test(output logic passed);\n' + '\n'.join(instances) +
                  '\ninitial begin\npassed=0;\n' + '\n'.join(checks) + '\npassed=1;\nend\nendmodule\n')
            execute(f'axi{bus_width}_'+name, sv, dma_sources, expected_accept=accepted,
                    rejection_marker='DMA_MAX_BYTES',
                    defines=('-DNPU_SIM_ASSERT',),
                    details=dict(bus_width=bus_width, dma_bytes=list(values),
                                 assertions=sum(line.startswith('assert(') for line in checks)))
    for bus_width in BUS_WIDTHS:
        sv, cases, assertions = unified_testbench(bus_width)
        execute(f'axi{bus_width}_unified_shared', sv, source_args,
                defines=('-DGEMPACT_PS_COMPRESS',),
                details=dict(bus_width=bus_width, configurations=cases, assertions=assertions))
    after = {str(path.relative_to(repo)): digest(path) for path in sorted(all_sources)}
    if before != after:
        raise RuntimeError('Configuration validation sources changed during execution')
    report = dict(passed=True, repository=str(repo), script_sha256=digest(__file__),
                  elapsed_seconds=time.monotonic()-started,
                  verilator_version=subprocess.check_output([args.verilator, '--version'], text=True).strip(),
                  supported_dma_bytes_by_bus_width=supported_by_bus,
                  shared_bank_bytes=list(BANK_BYTES), shared_bank_counts=list(BANK_COUNTS),
                  benchmark_rejected_configurations=rejected_python,
                  accepted_public_shared_configurations=accepted_python,
                  checks=['DMA parameter admission and 4 KiB segmentation',
                          'Unified DMA and im2col parameter propagation',
                          'Shared RAM geometry and AXI-Lite capability parameters',
                          'External partial-sum pool dimensions and directory capacity'],
                  source_sha256=before, runs=records)
    (out/'summary.json').write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps(dict(passed=True, rtl_runs=len(records),
                         assertions=sum(record['assertions'] for record in records),
                         summary=str(out/'summary.json'))), flush=True)
    return 0


if __name__=='__main__':
    raise SystemExit(main())
