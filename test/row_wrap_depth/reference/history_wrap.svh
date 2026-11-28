  conv_history_wrap_select u_history_wrap (
    .i_width_nonzero(i_c.output_w != 16'd0), .i_sum_last_equal(p_sum_last_o_equal),
    .i_last_after(history_last_after), .i_sum_wrap_equal(p_sum_wrap_o_equal),
    .i_last_col_high(o_last_output_col_q[15]), .i_wrap_after(history_wrap_after),
    .o_wrap(history_wrap_selected)
  );
