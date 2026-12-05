#!/bin/sh
exec /media/proj_tmp/tflm_ai_dsa/perf_lab/performance_environment_20261125/tools/verilator/bin/verilator -DNPU_S16_EXPERIMENT=1 "$@"
