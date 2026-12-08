// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module pool_release_candidate (
  input wire logic i_pool_active,
  input wire logic i_issue_candidate,
  input wire logic i_issue_fire,
  input wire logic i_idle,
  input wire logic i_release_enabled,
  output logic o_valid
);
  logic release_event;

  // A definitely active S16 pool has no S16 depthwise backend dependency.
  always_comb begin
    release_event = i_issue_fire;
    case (i_pool_active)
      1'b1: release_event = i_issue_candidate;
      default: ;
    endcase
  end
  assign o_valid = i_idle || (i_release_enabled && release_event);
endmodule
`default_nettype wire
