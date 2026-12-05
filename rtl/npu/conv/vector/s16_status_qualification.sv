// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 将向量终止与全局DMA排空条件提供给系统状态寄存器。
module s16_status_qualification (
  input wire logic i_task_active, i_abort_idle, i_abort_done, i_task_fault, i_engine_done,
  input wire logic i_dma_idle, i_conv_busy, i_operand_cache_idle,
  output logic o_terminal, o_dma_idle
);
  assign o_terminal=i_task_active && ((i_abort_idle && !i_task_fault && i_engine_done) || i_abort_done);
  assign o_dma_idle=i_dma_idle && !i_conv_busy && i_operand_cache_idle;
endmodule
`default_nettype wire
