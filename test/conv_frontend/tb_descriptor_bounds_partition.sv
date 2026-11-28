`timescale 1ns/1ps
module bounds_compare #(
  parameter integer RW = 5,
  parameter integer COUNT = 5,
  parameter bit REGISTERED = 1,
  localparam integer HIGH = 32 - (RW < 32 ? RW : 31)
) (output reg done);
  reg [31:0] p0, q0, reduction, positions, channel_extended;
  reg [RW-1:0] rows;
  reg [HIGH-1:0] position_high;
  reg [15:0] channel, group_count;
  reg [COUNT-1:0] columns;
  reg [2:0] relation;
  wire [2:0] old_result, new_result;
  conv_descriptor_extent #(.p_rw(RW)) u_old_extent (
    .i_tile_p0(p0), .i_tile_q0(q0), .i_tile_rows(rows), .i_reduction_len(reduction),
    .i_position_count(positions), .i_position_high_minus_one_q(position_high),
    .o_tile_rows_in_range(old_result[2]), .o_tile_q_before_end(old_result[1]));
  if (COUNT < 16) begin : g_old_group
    conv_descriptor_group_fits #(.p_low_width(COUNT), .p_saved_high(REGISTERED && RW <= COUNT)) u_old_group (
      .i_channel(channel), .i_group(group_count), .i_columns(columns),
      .i_high_relation(relation), .o_fits(old_result[0]));
  end else begin : g_old_group_wide
    assign old_result[0] = 32'(columns) <= 32'(group_count) - channel_extended;
  end
  conv_descriptor_bounds #(.p_rw(RW), .p_tile_count_w(COUNT), .p_register_descriptor(REGISTERED)) u_new (
    .i_tile_p0(p0), .i_tile_q0(q0), .i_tile_rows(rows), .i_reduction_len(reduction),
    .i_position_count(positions), .i_position_high_minus_one_q(position_high),
    .i_channel(channel), .i_channel_extended(channel_extended), .i_group(group_count),
    .i_columns(columns), .i_high_relation(relation), .o_tile_rows_in_range(new_result[2]),
    .o_tile_q_before_end(new_result[1]), .o_group_fits(new_result[0]));
  reg [255:0] stimulus;
  initial begin
    done = 0;
    for (int n = 0; n < 10000; n++) begin
      for (int k = 0; k < 8; k++) stimulus[k*32 +: 32] = $random;
      if (n % 3 == 0) stimulus[$urandom_range(255, 0)] = 1'bx;
      if (n % 7 == 0) stimulus[$urandom_range(255, 0)] = 1'bz;
      p0 = stimulus[31:0]; q0 = stimulus[63:32]; reduction = stimulus[95:64];
      positions = stimulus[127:96]; channel_extended = stimulus[159:128];
      rows = stimulus[191:160]; position_high = stimulus[223:192];
      channel = stimulus[15:0]; group_count = stimulus[47:32];
      columns = stimulus[79:48]; relation = stimulus[82:80];
      #1;
      if (old_result !== new_result)
        $fatal(1, "bounds mismatch RW=%0d COUNT=%0d REGISTERED=%0d case=%0d", RW, COUNT, REGISTERED, n);
    end
    done = 1;
  end
endmodule

module tb_descriptor_bounds_partition;
  wire [3:0] done;
  bounds_compare #(.RW(5), .COUNT(5), .REGISTERED(0)) u_direct(done[0]);
  bounds_compare #(.RW(5), .COUNT(5), .REGISTERED(1)) u_registered(done[1]);
  bounds_compare #(.RW(17), .COUNT(17), .REGISTERED(1)) u_wide(done[2]);
  bounds_compare #(.RW(32), .COUNT(32), .REGISTERED(0)) u_widest(done[3]);
  initial begin
    wait (&done);
    $display("descriptor bounds four-state comparison passed");
    $finish;
  end
endmodule
