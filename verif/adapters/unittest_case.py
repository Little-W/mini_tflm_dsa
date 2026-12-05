#!/usr/bin/env python3
"""在独立构建目录执行登记的 Python unittest。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

TESTS = {
    'capacity_solver': ROOT / 'verif/capacity/unit/test_capacity_solver.py',
    'capacity_bus': ROOT / 'verif/capacity/unit/test_bus_config.py',
    'capacity_planner': ROOT / 'verif/capacity/unit/test_host_planner.py',
    'model_memory_image': ROOT / 'verif/tflm/model_benchmark/test_memory_image.py',
    'shared_input_banks': ROOT / 'verif/ps/shared_npu/test_input_banks.py',
    'ps_capacity_runner': ROOT / 'verif/ps/capacity_limits/test_runner.py',
    'shared_npu_generation': ROOT / 'verif/ps/shared_npu/test_generation.py',
    'model_window_checks': ROOT / 'verif/tflm/model_benchmark/test_model_window_checks.py',
    'performance_layer': ROOT / 'verif/performance/unit/test_layer_speedup.py',
    'performance_storage': ROOT / 'verif/performance/unit/test_storage_vector_profile.py',
    'performance_cleanup': ROOT / 'verif/performance/unit/test_operator_build_products.py',
    'performance_final_inputs': ROOT / 'verif/performance/unit/test_final_inputs.py',
    'ia_compact_isolation': ROOT / 'verif/ia/compact_benchmark/test_isolation.py',
    'ps_soc_summary': ROOT / 'verif/ps/soc/test_summary.py',
    'model_report_validation': ROOT / 'verif/tflm/model_benchmark/test_report_validation.py',
    'model_softmax_reference': ROOT / 'verif/tflm/model_benchmark/test_softmax_reference.py',
    'model_recheck_readonly': ROOT / 'verif/tflm/model_benchmark/test_recheck_readonly.py',
    'reference_sources': ROOT / 'verif/tests/test_reference_sources.py',
    'conv_model_vectors': ROOT / 'verif/conv/models/test_vectors.py',
    'soc_last_beat': ROOT / 'verif/conv/soc_ram/test_last_beat_region.py',
    'frontend_complete_paths': ROOT / 'verif/conv/frontend/test_complete_paths.py',
    'requant_capacity': ROOT / 'verif/arithmetic/requant_parameter_write/test_capacity.py',
    'pe_dsp_boundary': ROOT / 'verif/arithmetic/pe_dsp_boundary/test_check.py',
    's16_sources': ROOT / 'verif/vector/s16/test_sources.py',
    'shared_requant_manager': ROOT / 'verif/arithmetic/shared_requant/test_manager.py',
    'asic_requant_storage': ROOT / 'verif/asic/requant_storage/test_dc_storage_check.py',
    'asic_partition_sources': ROOT / 'verif/asic/requant_storage/test_partition_sources.py',
    'asic_memory_area': ROOT / 'verif/asic/memory_area/test_compare_memory_area.py',
    'fpga_abc9_leaves': ROOT / 'verif/fpga/mapping/test_abc9_leaves.py',
    'case_manager': ROOT / 'verif/tests/test_case_manager.py',
    'benchmark_helpers': ROOT / 'verif/tests/test_benchmark_helpers.py',
    'diagnostic_review': ROOT / 'verif/tests/test_diagnostic_review.py',
    'frontend_suite_paths': ROOT / 'verif/tests/test_frontend_suite_paths.py',
    'matrix_layout_paths': ROOT / 'verif/tests/test_matrix_layout_paths.py',
    'vector_reference_connections': ROOT / 'verif/vector/engine/test_compare_reference.py',
    'conv_output_paths': ROOT / 'verif/conv/npu/test_output_paths.py',
    'rtl_observer_checks': ROOT / 'verif/monitors/test_check_rtl.py',
}

EXPECTED = {'performance_layer': 23, 'performance_storage': 8, 'performance_cleanup': 8,
            'performance_final_inputs': 1, 'ia_compact_isolation': 2, 'model_window_checks': 9,
            'ps_soc_summary': 1, 'model_report_validation': 22, 'model_softmax_reference': 5,
            'model_recheck_readonly': 6,
            'reference_sources': 9, 'conv_model_vectors': 4, 'soc_last_beat': 1,
            'frontend_complete_paths': 9, 'requant_capacity': 4, 'pe_dsp_boundary': 12, 's16_sources': 5,
            'shared_requant_manager': 5, 'asic_requant_storage': 6, 'asic_partition_sources': 2,
            'asic_memory_area': 14, 'fpga_abc9_leaves': 6, 'case_manager': 6,
            'benchmark_helpers': 7, 'diagnostic_review': 1, 'frontend_suite_paths': 1,
            'matrix_layout_paths': 2, 'vector_reference_connections': 4, 'conv_output_paths': 3,
            'rtl_observer_checks': 7}
PERFORMANCE_INPUTS = {
    'performance_layer': 'check_layer_speedup.py',
    'performance_storage': 'storage_vector_profile.py',
    'performance_cleanup': 'run_storage_operators.py',
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--test', required=True, choices=sorted(TESTS))
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('测试输出目录必须为空')
    out.mkdir(parents=True, exist_ok=True)
    source = TESTS[args.test]
    tracked = [source]
    if args.test in ('model_memory_image', 'benchmark_helpers', 'model_window_checks',
                     'model_report_validation', 'model_softmax_reference',
                     'model_recheck_readonly', 'ps_soc_summary'):
        tracked += sorted(path for path in (ROOT / 'verif/tflm/model_benchmark/support').iterdir() if path.is_file())
    if args.test in PERFORMANCE_INPUTS:
        tracked += [ROOT / 'verif/performance/unit/unit_paths.py', ROOT / 'veri/sim/build_paths.py',
                    ROOT / 'verif/performance/support/gemmini_comparison' / PERFORMANCE_INPUTS[args.test]]
        if args.test == 'performance_cleanup':
            tracked.append(ROOT / 'verif/performance/support/gemmini_comparison/storage_vector_profile.py')
    if args.test == 'ia_compact_isolation':
        tracked += [ROOT / 'verif/ia/compact_benchmark/run.py', ROOT / 'verif/ia/compact_benchmark/paths.py',
                    ROOT / 'verif/ia/compact_benchmark/prepare.py', ROOT / 'veri/sim/build_paths.py',
                    ROOT / 'verif/tflm/model_benchmark/verify_integer_graph.py',
                    ROOT / 'verif/conv/models/extract_shapes.py', ROOT / 'verif/ps/support/ps_compression/planner_profile.py']
    if args.test == 'performance_final_inputs':
        tracked += [ROOT / 'verif/performance/final/run.py', ROOT / 'verif/performance/unit/unit_paths.py',
                    ROOT / 'veri/sim/build_paths.py']
    if args.test == 'model_window_checks':
        tracked += [ROOT / 'verif/tflm/model_benchmark/run.py',
                    ROOT / 'verif/performance/support/gemmini_comparison/verify_storage_models.py']
    if args.test == 'ps_soc_summary':
        tracked += [ROOT / 'verif/ps/soc/run.py', ROOT / 'verif/tflm/model_benchmark/run.py',
                    ROOT / 'verif/ps/support/ps_compression/stream_soc_trace.py', ROOT / 'verif/tflm/model_benchmark/support/model_data.py',
                    ROOT / 'verif/tflm/model_benchmark/support/build_firmware.py', ROOT / 'verif/tflm/model_benchmark/support/build_sim.py']
    if args.test in ('model_report_validation', 'model_softmax_reference'):
        tracked += [ROOT / 'verif/tflm/model_benchmark/report.py', ROOT / 'verif/tflm/model_benchmark/run.py',
                    ROOT / 'verif/tflm/model_benchmark/verify_integer_graph.py',
                    ROOT / 'verif/tflm/model_benchmark/softmax_reference.py',
                    ROOT / 'verif/tflm/model_benchmark/softmax_bridge.cc',
                    ROOT / 'verif/arithmetic/software_rne/native.cc', ROOT / 'veri/sim/build_paths.py']
    if args.test == 'model_recheck_readonly':
        tracked += [ROOT / 'verif/performance/support/gemmini_comparison/recheck_storage_models.py',
                    ROOT / 'verif/tflm/model_benchmark/run.py', ROOT / 'verif/tflm/model_benchmark/report.py',
                    ROOT / 'verif/ps/soc/run.py', ROOT / 'veri/sim/build_paths.py']
    additional = {
        'reference_sources': ['verif/support/reference_sources.py', 'veri/sim/build_paths.py'],
        'conv_model_vectors': ['verif/conv/cases/conv_models/generate_vectors.py', 'verif/conv/soc_perf/run.py', 'veri/sim/build_paths.py'],
        'soc_last_beat': ['verif/top/cases/soc_ram_next_addr/common.py'],
        'frontend_complete_paths': ['verif/conv/cases/conv_frontend/tools/measure_complete_paths.py',
                                    'verif/conv/cases/conv_frontend/tools/run_complete_timing.py', 'veri/sim/build_paths.py'],
        'requant_capacity': ['scripts/capacity/elaboration.py', 'scripts/capacity/model.py'],
        'pe_dsp_boundary': ['verif/compute/cases/pe_dsp_boundary/check.py', 'verif/compute/cases/pe_dsp_boundary/check_vivado.tcl',
                            'veri/sim/build_paths.py'],
    }
    tracked += [ROOT / path for path in additional.get(args.test, [])]
    if args.test == 's16_sources':
        tracked += sorted((ROOT / 'verif/vector/s16').glob('*.py'))
    if args.test == 'shared_requant_manager':
        tracked += sorted((ROOT / 'verif/arithmetic/shared_requant').glob('*.py'))
        tracked += sorted((ROOT / 'verif/arithmetic/shared_requant/reference_inputs').glob('*.json'))
    if args.test == 'asic_requant_storage':
        tracked += [ROOT / 'asic/synthesis/scripts/check_requant_storage.tcl']
    if args.test == 'asic_partition_sources':
        tracked += [ROOT / 'scripts/asic/partition_synthesis.py', *ROOT.glob('rtl/**/*.sv'),
                    *ROOT.glob('rtl/**/*.v'), *ROOT.glob('asic/rtl/**/*.sv')]
    if args.test == 'asic_memory_area':
        tracked += [*ROOT.glob('scripts/asic/*.py'), *ROOT.glob('asic/synthesis/scripts/*.tcl')]
    if args.test == 'fpga_abc9_leaves':
        tracked += [ROOT / 'scripts/fpga/map_abc9_batches.py', ROOT / 'veri/sim/build_paths.py']
    if args.test == 'rtl_observer_checks':
        tracked += [ROOT / 'verif/monitors/check_rtl.py', ROOT / 'veri/sim/build_paths.py']
    if args.test in ('case_manager', 'benchmark_helpers', 'diagnostic_review', 'frontend_suite_paths',
                     'matrix_layout_paths', 'vector_reference_connections', 'conv_output_paths'):
        tracked += [ROOT / 'verif/case_manager.py', ROOT / 'veri/sim/build_paths.py',
                    *ROOT.glob('verif/conv/frontend/tools/*.py'), *ROOT.glob('verif/vector/engine/*.py'),
                    *ROOT.glob('verif/conv/npu/*.py'), *ROOT.glob('verif/performance/support/gemmini_comparison/*.py')]
    before = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    command = [sys.executable, '-B', str(source)]
    env = tool_environment(out)
    env['PYTHONPATH'] = str(ROOT) + (os.pathsep + env['PYTHONPATH'] if env.get('PYTHONPATH') else '')
    result = subprocess.run(command, cwd=out, env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (out / 'run.log').write_text(result.stdout, encoding='utf-8')
    matches = re.findall(r'^Ran (\d+) tests? in ', result.stdout, re.MULTILINE)
    skips = re.search(r'^OK\s*\([^\n]*skipped=(\d+)', result.stdout, re.MULTILINE)
    after = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in tracked}
    skipped = int(skips[1]) if skips else 0
    count = int(matches[0]) if len(matches) == 1 else None
    expected = EXPECTED.get(args.test)
    passed = (result.returncode == 0 and count is not None and count > skipped and before == after and
              (expected is None or (count == expected and skipped == 0)))
    summary = {'passed': passed, 'test': args.test, 'command': command, 'exit_code': result.returncode,
               'tests_run': int(matches[0]) if len(matches) == 1 else None,
               'tests_skipped': skipped,
               'expected_tests': expected, 'source_sha256': before[str(source)], 'input_sha256': before,
               'source_unchanged': before == after}
    (out / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(summary), flush=True)
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
