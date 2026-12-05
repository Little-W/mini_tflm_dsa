`default_nettype none

// 为同组下一输入块提供坐标提示，并绑定正式接收的完整描述。
module ia_candidate_hint #(
    parameter integer p_size = 16,
    parameter integer p_slot_width = 5,
    parameter integer p_id_width = 16,
    parameter integer p_config_width = 16
) (
    input wire logic clk, // 模块工作时钟。
    input wire logic rst_n, // 低有效异步复位。
    input wire logic i_cancel, // 配置切换或中止时撤销提示。
    input wire logic i_context_change, // 当前加载组正在切换。
    input wire logic i_offer, // 当前块已启动，可为下一块提供提示。
    input wire logic i_next_in_group, // 当前加载组仍有下一个输入块。
    input wire logic i_next_group_valid, // 当前块结束后存在下一组候选。
    input wire logic [31:0] i_next_group_p0, // 下一组候选绝对行起点。
    input wire logic [31:0] i_next_group_q0, // 下一组候选绝对列起点。
    input wire logic i_im2col, // 当前输入块使用矩阵卷积展开路径。
    input wire logic [p_config_width-1:0] i_config_id, // 当前配置编号。
    input wire logic [31:0] i_current_p0, // 当前块绝对行起点。
    input wire logic [31:0] i_current_q0, // 当前块绝对列起点。
    output logic o_hint_valid, // 下一块坐标提示有效。
    input wire logic i_hint_ready, // 下游能够接收坐标提示。
    input wire logic i_hint_ready_early, // 不含全体取消条件的提前接收资格，仅用于本周期匹配。
    output logic [p_id_width-1:0] o_hint_id, // 坐标提示事务编号。
    output logic [p_config_width-1:0] o_hint_config_id, // 坐标提示配置编号。
    output logic [31:0] o_hint_p0, // 推测的下一块绝对行起点。
    output logic [31:0] o_hint_q0, // 推测的下一块绝对列起点。
    input wire logic i_actual_valid, // 正式描述已接收且未命中缓存。
    input wire logic i_actual_im2col, // 正式描述采用矩阵卷积展开路径。
    input wire logic [p_config_width-1:0] i_actual_config_id, // 正式描述配置编号。
    input wire logic [31:0] i_actual_p0, // 正式描述绝对行起点。
    input wire logic [31:0] i_actual_q0, // 正式描述绝对列起点。
    input wire logic [31:0] i_actual_rows, // 正式描述有效行数。
    input wire logic [31:0] i_actual_cols, // 正式描述有效列数。
    input wire logic [31:0] i_actual_group, // 正式描述复用组编号。
    input wire logic [p_slot_width-1:0] i_actual_slot, // 正式描述物理槽号。
    output logic o_final_valid, // 完整描述及其提示编号有效。
    input wire logic i_final_ready, // 下游能够接收完整描述。
    output logic [p_id_width-1:0] o_final_id, // 完整描述对应的提示编号。
    output logic [p_config_width-1:0] o_final_config_id, // 完整描述配置编号。
    output logic [31:0] o_final_p0, // 正式接收的行起点。
    output logic [31:0] o_final_q0, // 正式接收的列起点。
    output logic [31:0] o_final_rows, // 正式接收的有效行数。
    output logic [31:0] o_final_cols, // 正式接收的有效列数。
    output logic [31:0] o_final_group, // 正式接收的复用组编号。
    output logic [p_slot_width-1:0] o_final_slot, // 正式接收的物理槽号。
    output wire logic o_cancel_all, // 清除下游全部尚未使用的提示。
    output logic o_cancel_valid, // 提示被撤销或与正式描述不匹配。
    output logic [p_id_width-1:0] o_cancel_id, // 被撤销提示的事务编号。
    output logic [p_config_width-1:0] o_cancel_config_id // 被撤销提示的配置编号。
);
    logic [p_id_width-1:0] next_id;
    logic active, group_candidate, accepted_hint, retire_actual, final_space, candidate_matches;
    logic effective_cancel, same_group_offer, next_group_offer;
    // 全体取消优先于终结；未知状态下使用实际握手信号。
    always_comb begin
        case (effective_cancel)
            1'b0, 1'b1: accepted_hint = active || (o_hint_valid && i_hint_ready_early);
            default: accepted_hint = active || (o_hint_valid && i_hint_ready);
        endcase
    end
    assign effective_cancel = i_cancel || (i_context_change && !(group_candidate && (active || o_hint_valid)));
    assign o_cancel_all = effective_cancel;
    assign same_group_offer = i_next_in_group && i_current_p0 <= 32'hffff_ffff - 32'(p_size);
    assign next_group_offer = !i_next_in_group && i_next_group_valid;
    assign final_space = !o_final_valid || i_final_ready;
    assign retire_actual = i_actual_valid && (active || o_hint_valid);
    assign candidate_matches = accepted_hint && i_actual_im2col && i_actual_config_id == o_hint_config_id &&
        i_actual_p0 == o_hint_p0 && i_actual_q0 == o_hint_q0;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            next_id <= '0; active <= 1'b0; group_candidate <= 1'b0; o_hint_valid <= 1'b0;
            o_hint_id <= '0; o_hint_config_id <= '0; o_hint_p0 <= '0; o_hint_q0 <= '0;
            o_final_valid <= 1'b0; o_final_id <= '0; o_final_config_id <= '0;
            o_final_p0 <= '0; o_final_q0 <= '0; o_final_rows <= '0; o_final_cols <= '0;
            o_final_group <= '0; o_final_slot <= '0; o_cancel_valid <= 1'b0;
            o_cancel_id <= '0; o_cancel_config_id <= '0;
        end else begin
            o_cancel_valid <= 1'b0;
            // 持续保存当前提示标识，撤销时只需更新有效位。
            o_cancel_id <= o_hint_id;
            o_cancel_config_id <= o_hint_config_id;
            if (o_final_valid && i_final_ready) o_final_valid <= 1'b0;
            if (o_hint_valid && i_hint_ready) begin
                o_hint_valid <= 1'b0;
                active <= 1'b1;
            end
            if (effective_cancel) begin
                if (active || o_hint_valid) begin
                    o_cancel_valid <= 1'b1;
                end
                active <= 1'b0; o_hint_valid <= 1'b0; o_final_valid <= 1'b0;
            end else begin
                if (retire_actual) begin
                    active <= 1'b0; o_hint_valid <= 1'b0;
                    if (candidate_matches && final_space) begin
                        o_final_valid <= 1'b1; o_final_id <= o_hint_id;
                        o_final_config_id <= i_actual_config_id; o_final_p0 <= i_actual_p0;
                        o_final_q0 <= i_actual_q0; o_final_rows <= i_actual_rows;
                        o_final_cols <= i_actual_cols; o_final_group <= i_actual_group;
                        o_final_slot <= i_actual_slot;
                    end else begin
                        o_cancel_valid <= 1'b1;
                    end
                end
                // 新请求和旧提示完成同拍时可接替，满队列时放弃提示。
                if (i_offer && i_im2col && (same_group_offer || next_group_offer) &&
                    (!active && !o_hint_valid || retire_actual) &&
                    (!o_final_valid || i_final_ready)) begin
                    o_hint_valid <= 1'b1; active <= 1'b0; o_hint_id <= next_id;
                    next_id <= next_id + 1'b1; o_hint_config_id <= i_config_id;
                    group_candidate <= next_group_offer;
                    o_hint_p0 <= next_group_offer ? i_next_group_p0 : i_current_p0 + 32'(p_size);
                    o_hint_q0 <= next_group_offer ? i_next_group_q0 : i_current_q0;
                end
            end
        end
    end
endmodule

`default_nettype wire
