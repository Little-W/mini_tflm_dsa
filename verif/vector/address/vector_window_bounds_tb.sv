`timescale 1ns/1ps

module vector_window_bounds_tb;
  logic signed [33:0] i_x, i_y;
  logic [15:0] i_width, i_height;
  logic [31:0] random_x, random_y;
  logic o_in_bounds;
  int seed = 32'h70a4_2c19;
  int unsigned checks;

  vector_window_bounds dut (
    .i_x(i_x),
    .i_y(i_y),
    .i_width(i_width),
    .i_height(i_height),
    .o_in_bounds(o_in_bounds)
  );

  task automatic check_result(input int unsigned check_index);
    logic reference_result;
    #1;
    reference_result = (i_x >= 34'sd0) && (i_y >= 34'sd0) &&
        (i_x < $signed(34'(i_width))) &&
        (i_y < $signed(34'(i_height)));
    if (o_in_bounds !== reference_result) begin
      $fatal(1, "bounds mismatch check=%0d x=%h y=%h width=%h height=%h dut=%b ref=%b",
          check_index, i_x, i_y, i_width, i_height, o_in_bounds, reference_result);
    end
    checks++;
  endtask

  initial begin
    i_x = 0;
    i_y = 0;
    i_width = 0;
    i_height = 0;
    checks = 0;

    i_x = 34'sd0; i_y = 34'sd0; i_width = 16'd1; i_height = 16'd1;
    check_result(checks);
    i_x = 34'sd15; i_y = 34'sd7; i_width = 16'd16; i_height = 16'd8;
    check_result(checks);
    i_x = 34'sd16; i_y = 34'sd8; i_width = 16'd16; i_height = 16'd8;
    check_result(checks);
    i_x = -34'sd1; i_y = 34'sd0; i_width = 16'd16; i_height = 16'd8;
    check_result(checks);
    i_x = 34'sd65534; i_y = 34'sd65534; i_width = 16'hffff; i_height = 16'hffff;
    check_result(checks);
    i_x = 34'sd65535; i_y = 34'sd0; i_width = 16'hffff; i_height = 16'd1;
    check_result(checks);
    i_x = 34'sd65536; i_y = 34'sd0; i_width = 16'hffff; i_height = 16'd1;
    check_result(checks);
    i_x = 34'sd0; i_y = 34'sd0; i_width = 16'd0; i_height = 16'd1;
    check_result(checks);

    for (int unsigned n = 0; n < 20000; n++) begin
      random_x = $random(seed);
      random_y = $random(seed);
      i_x = $signed({{2{random_x[31]}}, random_x});
      i_y = $signed({{2{random_y[31]}}, random_y});
      i_width = 16'($random(seed));
      i_height = 16'($random(seed));
`ifdef FOUR_STATE
      if (n % 113 == 0) i_x[3] = 1'bx;
      if (n % 157 == 0) i_y[32] = 1'bz;
      if (n % 193 == 0) i_width[7] = 1'bx;
      if (n % 211 == 0) i_height[15] = 1'bz;
`endif
      check_result(checks);
    end

    $display("VECTOR_WINDOW_BOUNDS_PASS checks=%0d", checks);
    $finish;
  end
endmodule
