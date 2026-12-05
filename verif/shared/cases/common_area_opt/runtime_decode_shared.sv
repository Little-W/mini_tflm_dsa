`default_nettype none
// 根据三类串行解码状态分别更新除法计数和商余数。
module runtime_decode_reference #(
  parameter int p_width = 32
) (
  input wire logic clk, // 寄存器时钟。
  input wire logic rst_n, // 低有效复位期间保持数据。
  input wire logic i_cfg_valid, i_cfg_ready, // 配置接收资格。
  input wire logic i_tile_commit, // 分块提交资格。
  input wire logic [11:0] i_state, // 等待、传输及三组解码状态。
  input wire logic [2:0] i_equal, i_end, // 三类解码完成及余数末项条件。
  input wire logic [1:0][p_width-1:0] i_advance, // 下一被除位置和下一余数。
  output logic [2:0][p_width-1:0] o_decode // 已保存的被除位置、商和余数。
);
  always_ff @(posedge clk) begin
    if (!rst_n) begin end
    else begin
      case (1'b1)
        (i_cfg_valid && i_cfg_ready): ;
        i_tile_commit: ;
        (!i_tile_commit && (i_state[0] || i_state[1] || i_state[2])): ;
        i_state[3]: ;
        i_state[4]: o_decode <= '0;
        i_state[5]: if (i_equal[0]) begin end else begin
          o_decode[0] <= i_advance[0];
          if (i_end[0]) begin o_decode[2] <= '0; o_decode[1] <= o_decode[1] + 1'b1; end
          else o_decode[2] <= i_advance[1];
        end
        i_state[6]: ;
        i_state[7]: o_decode <= '0;
        i_state[8]: if (i_equal[1]) begin end else begin
          o_decode[0] <= i_advance[0];
          if (i_end[1]) begin o_decode[2] <= '0; o_decode[1] <= o_decode[1] + 1'b1; end
          else o_decode[2] <= i_advance[1];
        end
        i_state[9]: ;
        i_state[10]: o_decode <= '0;
        i_state[11]: if (i_equal[2]) begin end else begin
          o_decode[0] <= i_advance[0];
          if (i_end[2]) begin o_decode[2] <= '0; o_decode[1] <= o_decode[1] + 1'b1; end
          else o_decode[2] <= i_advance[1];
        end
        default: ;
      endcase
    end
  end
endmodule

// 共用三类解码的字段更新，保留状态匹配和复位保持顺序。
module runtime_decode_candidate #(
  parameter int p_width = 32
) (
  input wire logic clk, // 寄存器时钟。
  input wire logic rst_n, // 低有效复位期间保持数据。
  input wire logic i_cfg_valid, i_cfg_ready, // 配置接收资格。
  input wire logic i_tile_commit, // 分块提交资格。
  input wire logic [11:0] i_state, // 等待、传输及三组解码状态。
  input wire logic [2:0] i_equal, i_end, // 三类解码完成及余数末项条件。
  input wire logic [1:0][p_width-1:0] i_advance, // 下一被除位置和下一余数。
  output logic [2:0][p_width-1:0] o_decode // 已保存的被除位置、商和余数。
);
  logic clear_decode, advance_decode, advance_row;
  always_comb begin
    clear_decode = 1'b0;
    advance_decode = 1'b0;
    advance_row = 1'b0;
    case (1'b1)
      (i_cfg_valid && i_cfg_ready): ;
      i_tile_commit: ;
      (!i_tile_commit && (i_state[0] || i_state[1] || i_state[2])): ;
      i_state[3]: ;
      i_state[4]: clear_decode = 1'b1;
      i_state[5]: if (i_equal[0]) begin end else begin
        advance_decode = 1'b1;
        if (i_end[0]) advance_row = 1'b1;
      end
      i_state[6]: ;
      i_state[7]: clear_decode = 1'b1;
      i_state[8]: if (i_equal[1]) begin end else begin
        advance_decode = 1'b1;
        if (i_end[1]) advance_row = 1'b1;
      end
      i_state[9]: ;
      i_state[10]: clear_decode = 1'b1;
      i_state[11]: if (i_equal[2]) begin end else begin
        advance_decode = 1'b1;
        if (i_end[2]) advance_row = 1'b1;
      end
      default: ;
    endcase
  end
  always_ff @(posedge clk) begin
    if (!rst_n) begin end
    else if (clear_decode) o_decode <= '0;
    else if (advance_decode) begin
      o_decode[0] <= i_advance[0];
      if (advance_row) begin o_decode[2] <= '0; o_decode[1] <= o_decode[1] + 1'b1; end
      else o_decode[2] <= i_advance[1];
    end
  end
endmodule
`default_nettype wire
