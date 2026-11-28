  (* keep = "true" *) logic [5:0] position_nonzero_group;
  logic position_nonzero;
  // 已保存位置按六位并行检查零值，完整判断只归并六个组结果。
  for (genvar group_index = 0; group_index < 6; group_index++) begin : g_position_nonzero
    localparam int p_first = group_index * 6;
    localparam int p_bits = 32 - p_first < 6 ? 32 - p_first : 6;
    assign position_nonzero_group[group_index] = |p_decode[p_first+:p_bits];
  end
  assign position_nonzero = |position_nonzero_group;
  assign fast_position_source[0] = position_nonzero && output_shape_o_valid;
  assign fast_position_source[1] = position_nonzero && !output_shape_o_valid && p_cache_hit;
  assign fast_position_source[2] = position_nonzero && !output_shape_o_valid &&
    !p_cache_hit && selected_history.valid;
  assign fast_position_power = {p_decode >> output_width_shift, p_decode & {16'd0, o_last_output_col_q}};
  assign fast_position_cache = {32'(p_cache_y), 32'(p_cache_x)};
  assign fast_position_history = {32'(i_last_y),
    p_register_descriptor ? 32'(selected_history.column) : 32'(history_column_sum)};
  assign fast_position_next_row = {32'(history_next_y),
    p_register_descriptor ? 32'(selected_history.column) : 32'(history_column_reduced)};
  assign fast_position_pair_value[0] = (fast_position_power & {64{fast_position_source[0]}}) |
    (fast_position_cache & {64{fast_position_source[1]}});
  assign fast_position_pair_value[1] =
    (fast_position_history & {64{fast_position_source[2] && !selected_history.row_advance}}) |
    (fast_position_next_row & {64{fast_position_source[2] && selected_history.row_advance}});
  // 十六位列、行坐标保留末级选择边界，完整高位随使用结果进行综合优化。
  for (genvar pair = 0; pair < 2; pair++) begin : g_position_pair
    for (genvar bit_index = 0; bit_index < 64; bit_index++) begin : g_bit
      (* keep = bit_index < 16 || (bit_index >= 32 && bit_index < 48) *) logic coordinate_bit;
      assign coordinate_bit = fast_position_pair_value[pair][bit_index];
      assign fast_position_pair[pair][bit_index] = coordinate_bit;
    end
  end
  assign fast_position_data = fast_position_pair[0] | fast_position_pair[1];
  // 四种列末结果先完成各自比较，位置来源只参与末级选择。
  assign fast_wrap_source = {fast_position_source, !(|fast_position_source)};
  assign fast_wrap_value[0] = i_c.output_w != 16'd0 && o_last_output_col_q == 16'd0;
  (* keep = "true" *) logic [5:0] power_wrap_group;
  logic cached_column_last;
  // 掩码位置的末列比较按三位并行形成关系，组结果只归并一次。
  for (genvar group_index = 0; group_index < 6; group_index++) begin : g_power_wrap
    localparam int p_first = group_index * 3;
    localparam int p_bits = 16 - p_first < 3 ? 16 - p_first : 3;
    assign power_wrap_group[group_index] =
        (p_decode[p_first+:p_bits] & o_last_output_col_q[p_first+:p_bits]) ==
        o_last_output_col_q[p_first+:p_bits];
  end
  conv_descriptor_match #(.p_width(16), .p_preserve_groups(1'b1)) u_cached_column_last (
    .i_a(p_cache_x), .i_b(o_last_output_col_q), .o_equal(cached_column_last)
  );
  assign fast_wrap_value[1] = &power_wrap_group;
  assign fast_wrap_value[2] = i_c.output_w != 16'd0 && cached_column_last;
  assign fast_wrap_value[3] = selected_history.wrap;
  onehot_mux #(.p_choices(4), .p_width(1)) u_fast_wrap (
    .i_select(fast_wrap_source), .i_data(fast_wrap_value), .o_data(fast_wrap_selected)
  );
  always_comb begin
    o_p_fast_valid=0;o_p_fast_y=0;o_p_fast_x=0;
    o_p_fast_wrap = i_c.output_w != 16'd0 && o_last_output_col_q == 16'd0;
    if (!position_nonzero) o_p_fast_valid=1;
    else if (output_shape_o_valid) begin
      // 二次幂输出宽度通过移位和掩码直接得到行列坐标。
      o_p_fast_valid=1;o_p_fast_y=p_decode>>output_width_shift;
      o_p_fast_x=p_decode&{16'd0,o_last_output_col_q};
      o_p_fast_wrap=o_p_fast_x=={16'd0,o_last_output_col_q};
    end
    else if (p_cache_hit) begin
      o_p_fast_valid=1;o_p_fast_y=32'(p_cache_y);o_p_fast_x=32'(p_cache_x);
      o_p_fast_wrap = i_c.output_w != 16'd0 && p_cache_x == o_last_output_col_q;
    end else if (selected_history.valid) begin
      o_p_fast_valid = 1'b1;
      o_p_fast_y = selected_history.row_advance ? 32'(history_next_y) : 32'(i_last_y);
      o_p_fast_x = 32'(selected_history.column);
      o_p_fast_wrap = selected_history.wrap;
    end
`ifdef SYNTHESIS
    {o_p_fast_y, o_p_fast_x} = fast_position_data;
    o_p_fast_wrap = fast_wrap_selected;
`endif
  end
