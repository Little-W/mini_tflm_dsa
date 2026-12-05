  if (p_chunk_count_w + 1 < 32) begin : g_byte_address
    localparam int p_step_width = p_chunk_count_w + 1;
    logic [p_step_width:0] address_low;
    logic [31-p_step_width:0] address_high_next;
    logic [32-p_step_width:0] address_high_sum;
    logic unused_address_carry;

    // 块内字节步长仅影响低位，高位加一提前完成。
    if (p_lanes <= 16) begin : g_parallel_byte_step
      logic [p_lanes:0][p_step_width:0] low_for_step;
      // 固定短步长按位生成和值，常量步长消除无效进位项并保留完整进位。
      function automatic logic [p_step_width:0] add_byte_step(
        input logic [p_step_width-1:0] value,
        input logic [p_step_width:0] amount
      );
        logic carry;
        logic value_bit;
        carry = 1'b0;
        for (int bit_index = 0; bit_index <= p_step_width; bit_index++) begin
          value_bit = bit_index < p_step_width ? value[bit_index] : 1'b0;
          add_byte_step[bit_index] = value_bit ^ amount[bit_index] ^ carry;
          carry = (value_bit & amount[bit_index]) |
              ((value_bit | amount[bit_index]) & carry);
        end
      endfunction
      // 每种传输数量先计算低位地址，通道资格只选择完整候选。
      for (genvar step = 0; step <= p_lanes; step++) begin : g_step
        logic [p_step_width:0] low_s8, low_s16;
        assign low_s8 = add_byte_step(o_addr[p_step_width-1:0], (p_step_width+1)'(step));
        assign low_s16 = add_byte_step(o_addr[p_step_width-1:0], (p_step_width+1)'(2*step));
        assign low_for_step[step] = i_c.input_s16 ? low_s16 : low_s8;
      end
      // 固定步长先完成算术，通道选择按三路分组后归并地址低位。
      conv_group_range_select #(.p_choices(p_lanes+1), .p_width(p_step_width+1)) u_step_address (
        .i_select(o_chunk_selected), .i_data(low_for_step), .o_data(address_low)
      );
    end else begin : g_encoded_byte_step
    logic [p_step_width-1:0] byte_step;
    assign byte_step = i_c.input_s16 ? {o_chunk_count, 1'b0} : {1'b0, o_chunk_count};
      assign address_low = {1'b0, o_addr[p_step_width-1:0]} + {1'b0, byte_step};
    end
    assign address_high_sum = {1'b0, o_addr[31:p_step_width]} + (33-p_step_width)'(1);
    assign {unused_address_carry, address_high_next} = address_high_sum;
    assign next_byte_addr = {
      address_low[p_step_width] ? address_high_next : o_addr[31:p_step_width],
      address_low[p_step_width-1:0]};
  end else begin : g_byte_address_wide
    logic unused_address_carry;
    assign {unused_address_carry, next_byte_addr} =
      {1'b0, o_addr} + {1'b0, (32'(o_chunk_count) << i_c.input_s16)};
  end
