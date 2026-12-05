#!/usr/bin/env bash
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
build="$root/build/verif/vector/quant_params_area/xsim"
mkdir -p "$build"
cd "$build"
xvlog --sv "$root/rtl/common/memory/regfile.v" \
    "$root/rtl/npu/conv/vector/operand/vector_quant_params.sv" \
    "$root/verif/vector/quant_params_area/vector_quant_params_candidate.sv" \
    "$root/verif/vector/quant_params_area/compare_tb.sv"
xelab -mt off -timescale 1ns/1ps compare_tb -s quant_params_compare
xsim quant_params_compare -runall
