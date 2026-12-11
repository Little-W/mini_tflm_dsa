// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_im2col_request_index #(
  parameter int p_coord_width = 35,
  parameter bit p_register_descriptor = 1'b0,
  parameter bit p_descriptor_preview = 1'b0
) (
  input wire logic i_short_pixel,
  input wire logic [4:0] i_index_shift,
  input wire logic i_descriptor,
  input wire logic i_row,
  input wire logic i_tap,
  input wire logic [9:0] i_incoming_select,
  input wire logic [9:0][31:0] i_incoming_pixel,
  input wire logic [9:0][p_coord_width-1:0] i_incoming_y,
  input wire logic [31:0] i_saved_pixel,
  input wire logic [2:0][31:0] i_running_pixel,
  input wire logic [2:0][p_coord_width-1:0] i_running_y,
  input wire logic [31:0] i_current_index,
  output logic [31:0] o_incoming_index,
  output logic [31:0] o_request_index,
  output logic [31:0] o_request_pixel,
  output logic [p_coord_width-1:0] o_request_y
);
  logic [4:0] effective_shift;
  assign effective_shift = i_index_shift & {5{i_short_pixel}};

  if (p_register_descriptor && p_descriptor_preview) begin : g_registered_preview
    logic [31:0] incoming_pixel, request_pixel;
    logic [p_coord_width-1:0] incoming_y;
    logic unused_reg_preview_inputs;
    assign unused_reg_preview_inputs = ^{i_incoming_select, i_saved_pixel, i_current_index};
    assign incoming_pixel = i_incoming_pixel[0];
    assign incoming_y     = i_incoming_y[0];
    assign request_pixel  = i_descriptor ? incoming_pixel :
                            i_row        ? i_running_pixel[0] :
                            i_tap        ? i_running_pixel[1] : i_running_pixel[2];
    assign o_request_y    = i_descriptor ? incoming_y :
                            i_row        ? i_running_y[0] :
                            i_tap        ? i_running_y[1] : i_running_y[2];
    assign o_request_pixel  = request_pixel;
    assign o_request_index  = request_pixel >> effective_shift;
    assign o_incoming_index = o_request_index;
  end else if (!p_register_descriptor) begin : g_parallel_descriptor
    logic [31:0] incoming_pixel, request_pixel;
    logic [p_coord_width-1:0] incoming_y;
    logic unused_direct_inputs;
    assign unused_direct_inputs = ^{i_saved_pixel, i_current_index};
    always_comb begin
      incoming_pixel = 32'd0;
      incoming_y     = '0;
      for (int c = 0; c < 10; c++) begin
        if (i_incoming_select[c]) begin
          incoming_pixel |= i_incoming_pixel[c];
          incoming_y     |= i_incoming_y[c];
        end
      end
    end
    assign request_pixel    = i_descriptor ? incoming_pixel :
                              i_row        ? i_running_pixel[0] :
                              i_tap        ? i_running_pixel[1] : i_running_pixel[2];
    assign o_request_y      = i_descriptor ? incoming_y :
                              i_row        ? i_running_y[0] :
                              i_tap        ? i_running_y[1] : i_running_y[2];
    assign o_request_pixel  = request_pixel;
    assign o_incoming_index = incoming_pixel >> effective_shift;
    assign o_request_index  = request_pixel >> effective_shift;
  end else begin : g_registered_descriptor
    logic [31:0] request_pixel;
    logic unused_reg_desc_inputs;
    assign unused_reg_desc_inputs = ^{i_descriptor, i_incoming_select, i_incoming_pixel, i_incoming_y, i_current_index};
    assign request_pixel    = i_row ? i_running_pixel[0] :
                              i_tap ? i_running_pixel[1] : i_running_pixel[2];
    assign o_request_y      = i_row ? i_running_y[0] :
                              i_tap ? i_running_y[1] : i_running_y[2];
    assign o_request_pixel  = request_pixel;
    assign o_incoming_index = i_saved_pixel >> effective_shift;
    assign o_request_index  = request_pixel >> effective_shift;
  end
endmodule
`default_nettype wire
