// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 描述符配置许可、运行阶段和接收及提交资格。
module conv_im2col_admission #(
  parameter bit p_register_descriptor = 1'b1
) (
  input wire logic [2:0] i_config_phase,
  input wire logic [1:0] i_address_phase,
  input wire logic i_configured,
  input wire logic i_error,
  input wire logic [4:0] i_pending,
  input wire logic [3:0] i_current,
  input wire logic i_check,
  input wire logic i_read_pending,
  input wire logic [2:0] i_word_source,
  input wire logic i_write_ready,
  input wire logic i_row_last,
  input wire logic i_chunk_end,
  input wire logic i_prepared_valid,
  input wire logic i_fast,
  input wire logic i_configure,
  input wire logic i_success,
  input wire logic i_failure,
  output logic o_admission_ready,
  output logic o_ready_context,
  output logic o_ready,
  output logic o_commit
);
  logic static_ready;
  logic [2:0] base, unready_base, unused_commit, unused_unready_commit;
  logic early;
  logic [2:0] tile_base_context;
  logic [1:0] tile_context_ready;

  conv_descriptor_static_ready u_static_ready (
    .i_config_phase(i_config_phase), .i_address_phase(i_address_phase),
    .i_configured(i_configured), .i_error(i_error), .i_pending(i_pending),
    .o_ready(static_ready)
  );
  conv_descriptor_phase_context u_phase_context (
    .i_current(i_current), .i_check(i_check), .i_read_pending(i_read_pending),
    .i_word_source(i_word_source), .i_write_ready(i_write_ready), .i_row_last(i_row_last),
    .o_base(base), .o_commit(unused_commit), .o_early(early),
    .o_unready_base(unready_base), .o_unready_commit(unused_unready_commit)
  );
  assign o_admission_ready = static_ready && !i_configure;
  assign tile_base_context = base & {3{static_ready}};
  assign tile_context_ready[0] = tile_base_context[0] || (tile_base_context[1] && i_chunk_end);
  assign tile_context_ready[1] = tile_base_context[2] && i_chunk_end;
  assign o_ready_context = tile_context_ready[0] || (i_success && tile_context_ready[1]);
  conv_descriptor_run_admission #(.p_register_descriptor(p_register_descriptor)) u_admission (
    .i_static_ready(static_ready), .i_row_last(i_row_last), .i_write_ready(i_write_ready),
    .i_idle_context(unready_base[0]), .i_saved_output(unready_base[1]),
    .i_response_output(unready_base[2]), .i_early_output(early), .i_chunk_end(i_chunk_end),
    .i_prepared_valid(i_prepared_valid), .i_error(i_error), .i_check(i_check),
    .i_fast(i_fast), .i_configure(i_configure), .i_success(i_success), .i_failure(i_failure),
    .o_ready(o_ready), .o_commit(o_commit)
  );
endmodule
`default_nettype wire
