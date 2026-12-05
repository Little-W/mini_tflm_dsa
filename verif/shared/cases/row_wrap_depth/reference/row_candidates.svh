  assign row_wrap_candidate[0] = cfg.output_w != 16'd0 && cfg_output_last;
  assign row_wrap_candidate[1] = committing_tile.output_wrap;
  assign row_wrap_candidate[2] = c.output_w != 16'd0 && (16'(0) == last_output_col_q);
  assign row_wrap_candidate[3] = c.output_w != 16'd0 && row_next_o_equal;
  assign row_wrap_candidate[4] = p_fast_wrap;
  assign row_wrap_candidate[5] = c.output_w != 16'd0 && (16'(decode_inner) == last_output_col_q);
