// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 分别准备运行阶段和描述符检查阶段的接收、提交与提前准备资格。
// 检查阶段的数据字命中仅参与末级选择，保持各输出原有的周期和四态传播。
(* keep_hierarchy = "yes" *)
module conv_descriptor_phase_context (
  input  wire logic [3:0] i_current,       // 当前状态的空闲、保存字、填充和缓存等待四位
  input  wire logic i_check,               // 当前周期检查已经提交的描述符
  input  wire logic i_read_pending,        // 描述符首字请求正在等待返回
  input  wire logic [2:0] i_word_source,   // 描述符首字的填充、保存字命中和运行字命中资格
  input  wire logic i_write_ready,         // 下游能够接收当前输出
  input  wire logic i_row_last,            // 当前输出行为描述符最后一行
  output logic [2:0] o_base,          // 空闲、保存字和缓存响应三类输出阶段的前置条件
  output logic [2:0] o_commit,        // 空闲、保存字和缓存响应三类提交的阶段条件
  output logic o_early,              // 当前运行项处于保存字、填充或缓存等待阶段
  output logic [2:0] o_unready_base,  // 独立于下游接收能力的三类阶段候选
  output logic [2:0] o_unready_commit // 独立于下游接收能力的三类提交候选
);

  //! 0. 辅助信号
  //! -------------

  logic base_enable, wait_active;
  (* keep = "true" *) logic [1:0] saved_candidate;
  (* keep = "true" *) logic [1:0] early_candidate;
  logic [3:0] reference_mode;
  logic [2:0] reference_base, reference_commit;
  logic reference_early;

  //! 1. 并行准备阶段条件
  //! ---------------------

  assign base_enable = i_write_ready && i_row_last;
  assign wait_active = (!i_check && i_current[3]) || (i_check && i_read_pending);
  assign saved_candidate[0] = i_row_last && !i_check && (|i_current[2:1]);
  assign saved_candidate[1] = i_row_last && i_check && !i_read_pending;
  assign early_candidate[0] = !i_check && (|i_current[3:1]);
  assign early_candidate[1] = i_check;

  //! 2. 保持完整状态选择的四态行为
  //! -------------------------------

  always_comb begin
    reference_mode = i_current;
    if (i_check) begin
      if (i_read_pending) reference_mode = 4'b1000;
      else if (|i_word_source) reference_mode = i_word_source[0] ? 4'b0100 : 4'b0010;
      else reference_mode = 4'b0000;
    end
  end
  assign reference_base[0] = i_current[0];
  assign reference_base[1] = base_enable && (|reference_mode[2:1]);
  assign reference_base[2] = base_enable && reference_mode[3];
  assign reference_commit[0] = reference_mode[0];
  assign reference_commit[1] = reference_base[1];
  assign reference_commit[2] = reference_base[2];
  assign reference_early = |reference_mode[3:1];

  //! 3. 在末级合并数据字资格
  //! -------------------------

  always_comb begin
    o_base = reference_base;
    o_commit = reference_commit;
    o_early = reference_early;
    o_unready_base = {i_row_last && reference_mode[3], i_row_last && (|reference_mode[2:1]), i_current[0]};
    o_unready_commit = {o_unready_base[2:1], reference_mode[0]};
    case (^{i_current, i_check, i_read_pending, i_word_source, i_write_ready, i_row_last})
      1'b0, 1'b1: begin
        o_base[0] = i_current[0];
        o_unready_base[1] = saved_candidate[0] || (saved_candidate[1] && (|i_word_source));
        o_unready_base[2] = i_row_last && wait_active;
        o_unready_commit = {o_unready_base[2:1], !i_check && i_current[0]};
        o_base[1] = i_write_ready && o_unready_base[1];
        o_base[2] = i_write_ready && o_unready_base[2];
        o_commit[0] = !i_check && i_current[0];
        o_commit[1] = o_base[1];
        o_commit[2] = o_base[2];
        o_early = early_candidate[0] || (early_candidate[1] && (i_read_pending || (|i_word_source)));
      end
      default: begin end
    endcase
  end

endmodule

`default_nettype wire
