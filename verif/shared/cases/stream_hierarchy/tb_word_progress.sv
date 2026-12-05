`timescale 1ns/1ps
module tb;
  parameter integer LANES = 4;
  parameter integer TAGS = 3;
  localparam integer TAG_WIDTH = $clog2(TAGS);
  localparam integer BITS = 5*LANES + 2 + 2*(LANES+1) + (LANES+1)*TAG_WIDTH + TAGS + 4;
  reg [BITS-1:0] stimulus;
  wire equivalent;
  integer seed = 32'h3965f19c;
  word_progress_formal #(.LANES(LANES), .TAGS(TAGS)) dut (
    .static_lane(stimulus[0+:LANES]), .word_s8(stimulus[LANES+:LANES]),
    .word_s16(stimulus[2*LANES+:LANES]), .boundary_s8(stimulus[3*LANES+:LANES]),
    .boundary_s16(stimulus[4*LANES+:LANES]),
    .word_output(stimulus[5*LANES]), .input_s16(stimulus[5*LANES+1]),
    .select_step(stimulus[5*LANES+2+:LANES+1]),
    .boundary(stimulus[6*LANES+3+:LANES+1]),
    .tag(stimulus[7*LANES+4+:(LANES+1)*TAG_WIDTH]),
    .equal(stimulus[7*LANES+4+(LANES+1)*TAG_WIDTH+:TAGS]),
    .waiting(stimulus[BITS-4]), .valid(stimulus[BITS-3]),
    .aligned(stimulus[BITS-2]), .reference(stimulus[BITS-1]), .equivalent(equivalent)
  );
  initial begin
    for (integer sample = 0; sample < 20000; sample++) begin
      for (integer bit_index = 0; bit_index < BITS; bit_index++) begin
        case ($unsigned($random(seed)) % 16)
          0: stimulus[bit_index] = 1'bx;
          1: stimulus[bit_index] = 1'bz;
          default: stimulus[bit_index] = $random(seed);
        endcase
      end
      #1;
      if ({dut.actual_boundary, dut.actual_hit} !== {dut.expected_boundary, dut.expected_hit})
        $fatal(1, "word progress mismatch at sample %0d", sample);
    end
    $display("WORD_PROGRESS_PASS lanes=%0d tags=%0d checks=20000", LANES, TAGS);
    $finish;
  end
endmodule
