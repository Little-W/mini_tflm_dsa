// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_im2col_request_context #(
  parameter int p_coord_width = 35,
  parameter int p_line_bytes = 128,
  parameter bit p_register_descriptor = 1'b1
) (
  input wire conv_im2col_pkg::conv_cfg_t i_configuration,
  input wire logic i_descriptor,
  input wire logic i_row_metadata,
  input wire logic i_tap,
  input wire logic i_row,
  input wire logic i_stream,
  input wire logic [9:0] i_select,
  input wire logic [9:0][31:0] i_address_candidate,
  input wire logic [9:0][31:0] i_pixel_candidate,
  input wire logic [9:0][p_coord_width-1:0] i_y_candidate,
  input wire logic [31:0] i_incoming_address,
  input wire logic [31:0] i_incoming_pixel,
  input wire logic [p_coord_width-1:0] i_incoming_y,
  input wire logic [31:0] i_cache_address_reference,
  input wire logic [31:0] i_next_tap_address,
  input wire logic [31:0] i_next_row_address,
  input wire logic [31:0] i_stream_address,
  input wire logic [31:0] i_address,
  input wire logic [2:0][31:0] i_pixel,
  input wire logic [2:0][p_coord_width-1:0] i_y,
  input wire logic [3:0][31:0] i_epoch_sum,
  input wire logic i_short_pixel,
  input wire logic [4:0] i_index_shift,
  input wire logic i_index_valid,
  input wire logic i_next_position,
  input wire logic i_next_tile,
  input wire logic i_row_wrap,
  input wire logic [15:0] i_window_y,
  input wire logic [31:0] i_output_y,
  output logic [31:0] o_cache_address,
  output logic [31:0] o_request_address,
  output logic signed [p_coord_width-1:0] o_request_y,
  output logic [31:0] o_output_y,
  output logic [31:0] o_index,
  output logic [31:0] o_request_pixel,
  output logic [31:0] o_epoch,
  output logic o_index_valid
);
  logic [31:0] incoming_address_selected;
  logic [31:0] request_index_selected, incoming_req_index;
  logic [p_coord_width-1:0] request_y_selected;
  logic [31:0] epoch_raw;
  logic unused_ctx_inputs;

  assign unused_ctx_inputs = ^{i_cache_address_reference, i_incoming_y, incoming_req_index};

  if (p_register_descriptor) begin : g_reg_incoming_addr
    logic unused_addr_cands;
    assign unused_addr_cands = ^i_address_candidate;
    assign incoming_address_selected = i_incoming_address;
  end else begin : g_dir_incoming_addr
    always_comb begin
      incoming_address_selected = 32'd0;
      for (int c = 0; c < 10; c++) begin
        if (i_select[c]) incoming_address_selected |= i_address_candidate[c];
      end
    end
  end

  logic [4:0] cache_select, request_select;
  conv_im2col_address_sources u_sources (
    .i_tap(i_tap), .i_incoming(i_descriptor),
    .i_row(i_row), .i_stream(i_stream),
    .i_row_metadata(i_row_metadata),
    .o_cache(cache_select), .o_saved(request_select)
  );

  logic [31:0] base_address_selected;
  always_comb begin
    base_address_selected = i_address;
    if (cache_select[0])      base_address_selected = incoming_address_selected;
    else if (cache_select[1]) base_address_selected = i_next_tap_address;
    else if (cache_select[2]) base_address_selected = i_next_row_address;
    else if (cache_select[3]) base_address_selected = i_stream_address;
  end
  assign o_cache_address   = base_address_selected;
  assign o_request_address = request_select[2] ? i_next_row_address : base_address_selected;

  conv_im2col_request_index #(
    .p_coord_width(p_coord_width),
    .p_register_descriptor(p_register_descriptor), .p_descriptor_preview(p_register_descriptor)
  ) u_request_index (
    .i_short_pixel(i_short_pixel), .i_index_shift(i_index_shift),
    .i_descriptor(i_descriptor), .i_row(i_row_metadata),
    .i_tap(i_tap), .i_incoming_select(i_select),
    .i_incoming_pixel(i_pixel_candidate), .i_incoming_y(i_y_candidate),
    .i_saved_pixel(i_incoming_pixel), .i_running_pixel({i_pixel[2], i_pixel[1], i_pixel[0]}),
    .i_running_y({i_y[2], i_y[1], i_y[0]}), .i_current_index(32'd0),
    .o_incoming_index(incoming_req_index), .o_request_index(request_index_selected),
    .o_request_pixel(o_request_pixel),
    .o_request_y(request_y_selected)
  );

  always_comb begin
    if (i_descriptor)        epoch_raw = i_next_position ? i_epoch_sum[0] : i_epoch_sum[1];
    else if (i_row_metadata) epoch_raw = i_epoch_sum[1];
    else if (i_tap)          epoch_raw = {16'd0, i_configuration.group_offset};
    else if (i_stream)       epoch_raw = i_epoch_sum[3];
    else                     epoch_raw = i_epoch_sum[2];
  end

  assign o_epoch       = i_short_pixel ? 32'd0 : ((epoch_raw << i_configuration.input_s16) >> $clog2(p_line_bytes));
  assign o_request_y   = $signed(request_y_selected);
  assign o_index       = request_index_selected;
  assign o_index_valid = i_index_valid;
  assign o_output_y    = i_descriptor ?
    (i_next_position ? {16'd0, i_window_y} :
     i_next_tile ? (i_row_wrap ? i_output_y + 32'd1 : i_output_y) : i_output_y) :
    (i_row_metadata && i_row_wrap ? i_output_y + 32'd1 : i_output_y);
endmodule
`default_nettype wire
