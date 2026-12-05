HERE := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
ROOT := $(abspath $(HERE)/../../..)
BUILD := $(ROOT)/build/verification/vector/shared_product

.PHONY: test
test:
	mkdir -p $(BUILD)/obj $(BUILD)/tmp
	cd $(BUILD) && TMPDIR=$(BUILD)/tmp TMP=$(BUILD)/tmp TEMP=$(BUILD)/tmp \
	  verilator --binary --timing --timescale 1ns/1ps --top-module shared_product_tb \
	  --Mdir $(BUILD)/obj -o ../shared_product_sim \
	  $(ROOT)/rtl/npu/conv/vector/vector_pe.sv \
	  $(ROOT)/rtl/npu/conv/vector/s16_dw_vector_accum_grouped.sv \
	  $(HERE)/shared_product.sv $(HERE)/shared_product_tb.sv
	cd $(BUILD) && TMPDIR=$(BUILD)/tmp $(BUILD)/shared_product_sim
