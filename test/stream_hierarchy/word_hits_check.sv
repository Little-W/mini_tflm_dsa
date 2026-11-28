module word_hits_check #(
  parameter bit REGISTER_DESCRIPTOR = 1'b1
) (
  input logic waiting, valid, forward, saved_aligned,
  input logic tap_live, tap_saved, tap_reference, row_live, row_saved, row_reference,
  input logic [9:0] incoming_select,
  input logic [9:0][1:0] incoming_candidate,
  input logic response_forward, incoming_saved_valid, incoming_word_forward, incoming_reference,
  output logic [2:0] actual, expected,
  output logic equivalent
);
  conv_stream_word_hits #(.p_register_descriptor(REGISTER_DESCRIPTOR)) dut (
    .i_wait(waiting), .i_valid(valid), .i_forward(forward), .i_saved_aligned(saved_aligned),
    .i_tap_live(tap_live), .i_tap_saved(tap_saved), .i_tap_reference(tap_reference),
    .i_row_live(row_live), .i_row_saved(row_saved), .i_row_reference(row_reference),
    .i_incoming_select(incoming_select), .i_incoming_candidate(incoming_candidate),
    .i_response_forward(response_forward), .i_incoming_saved_valid(incoming_saved_valid),
    .i_incoming_word_forward(incoming_word_forward), .i_incoming_reference(incoming_reference),
    .o_tap_hit(actual[0]), .o_row_hit(actual[1]), .o_incoming_hit(actual[2])
  );
  conv_word_source_hit reference_tap (
    .i_live(tap_live), .i_saved(tap_saved), .i_wait(waiting), .i_valid(valid), .i_forward(forward),
    .i_saved_aligned(saved_aligned), .i_reference(tap_reference), .o_hit(expected[0])
  );
  conv_word_source_hit reference_row (
    .i_live(row_live), .i_saved(row_saved), .i_wait(waiting), .i_valid(valid), .i_forward(forward),
    .i_saved_aligned(saved_aligned), .i_reference(row_reference), .o_hit(expected[1])
  );
  if (REGISTER_DESCRIPTOR) begin : g_registered
    conv_incoming_word_hit #(.p_fold_saved_forward(1'b1)) reference_incoming (
      .i_select(incoming_select), .i_candidate(incoming_candidate), .i_response_forward(response_forward),
      .i_saved_valid(incoming_saved_valid), .i_word_forward(incoming_word_forward),
      .i_reference(incoming_reference), .o_hit(expected[2])
    );
  end else begin : g_direct
    assign expected[2] = incoming_reference;
  end
  assign equivalent = actual == expected;
endmodule

`timescale 1ns/1ps
module tb;
  parameter bit REGISTER_DESCRIPTOR = 1'b1;
  reg [43:0] stimulus;
  wire [2:0] actual, expected;
  wire equivalent;
  integer seed = 32'h42539a6b;
  word_hits_check #(.REGISTER_DESCRIPTOR(REGISTER_DESCRIPTOR)) dut (
    .waiting(stimulus[0]), .valid(stimulus[1]), .forward(stimulus[2]), .saved_aligned(stimulus[3]),
    .tap_live(stimulus[4]), .tap_saved(stimulus[5]), .tap_reference(stimulus[6]),
    .row_live(stimulus[7]), .row_saved(stimulus[8]), .row_reference(stimulus[9]),
    .incoming_select(stimulus[19:10]), .incoming_candidate(stimulus[39:20]),
    .response_forward(stimulus[40]), .incoming_saved_valid(stimulus[41]),
    .incoming_word_forward(stimulus[42]), .incoming_reference(stimulus[43]),
    .actual(actual), .expected(expected), .equivalent(equivalent)
  );
  initial begin
    for (integer sample = 0; sample < 30000; sample++) begin
      for (integer bit_index = 0; bit_index < 44; bit_index++) begin
        case ($unsigned($random(seed)) % 16)
          0: stimulus[bit_index] = 1'bx;
          1: stimulus[bit_index] = 1'bz;
          default: stimulus[bit_index] = $random(seed);
        endcase
      end
      #1;
      if (actual !== expected) $fatal(1, "word hits mismatch at sample %0d", sample);
    end
    $display("WORD_HITS_PASS registered=%0d checks=30000", REGISTER_DESCRIPTOR);
    $finish;
  end
endmodule
