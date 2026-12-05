#!/usr/bin/env python3
"""验证缓存返回状态在描述符接收末级合并时的完整逻辑和前端连接。"""

import re

import check_descriptor_selection as verification


def cases():
    ports = [("i_current", 4, "[3:0]"), ("i_check", 1, ""), ("i_read_pending", 1, ""),
             ("i_word_source", 3, "[2:0]"),
             ("i_write_ready", 1, ""),
             ("i_row_last", 1, ""), ("i_select", 3, "[2:0]")]
    body = """logic [3:0] reference_mode;
logic [7:0] reference_result,candidate_result;
always_comb begin
 reference_mode=i_current;
 if(i_check)begin
  if(i_read_pending)reference_mode=4'b1000;
  else if(|i_word_source)reference_mode=i_word_source[0] ? 4'b0100 : 4'b0010;
  else reference_mode=4'b0000;
 end
end
assign reference_result[0]=i_current[0];
assign reference_result[1]=(|reference_mode[2:1]) && i_write_ready && i_row_last;
assign reference_result[2]=reference_mode[3] && i_write_ready && i_row_last;
assign reference_result[3]=reference_mode[0];
assign reference_result[4]=(|reference_mode[2:1]) && i_write_ready && i_row_last;
assign reference_result[5]=reference_mode[3] && i_write_ready && i_row_last;
assign reference_result[6]=|reference_mode[3:1];
assign reference_result[7]=1'b0;
assign candidate_result[7]=1'b0;
conv_descriptor_phase_context u_phase(.i_current,.i_check,.i_read_pending,.i_word_source,
 .i_write_ready,.i_row_last,
 .o_base(candidate_result[2:0]),.o_commit(candidate_result[5:3]),.o_early(candidate_result[6]));
assign actual=candidate_result[i_select];
assign expected=reference_result[i_select];
"""
    yield "phase_context", ports, body, ""
    for registered in (0, 1):
        names = ["i_static_ready", "i_idle_context", "i_saved_output", "i_response_output", "i_early_output", "i_row_last",
                 "i_chunk_end", "i_prepared_valid", "i_error", "i_fast", "i_configure",
                 "i_success", "i_failure"]
        ports = [(name, 1, "") for name in names] + [("i_commit_context", 3, "[2:0]")]
        body = f"""logic commit_actual;
conv_descriptor_response_admission #(.p_register_descriptor({registered})) u_candidate(
""" + ",".join("." + name for name in names) + """,.i_commit_context,.o_ready(actual),.o_commit(commit_actual));
logic output_context;
logic [1:0] commit_context;
assign output_context=i_saved_output || (i_response_output && i_success);
assign commit_context={i_prepared_valid && !i_error && (i_commit_context[1] || (i_commit_context[2] && i_success)),
 i_prepared_valid && !i_error && i_commit_context[0]};
""" + f"""conv_descriptor_admission #(.p_register_descriptor({registered})) u_reference(
 .i_idle_context(i_static_ready && i_idle_context),.i_output_context(i_static_ready && output_context),
 .i_early_output({registered} && !i_prepared_valid && i_static_ready && i_row_last && i_early_output && !i_failure),
 .i_chunk_end,.i_prepared_valid,.i_commit_context(commit_context),.i_fast,.i_configure,.o_ready(expected));
"""
        yield f"response_terms{registered}", ports, body, ""
        if registered:
            commit_body = "logic unused_ready,unused_expected;\n" + body.replace(
                ".o_ready(actual)", ".o_ready(unused_ready)").replace(
                ".o_ready(expected)", ".o_ready(unused_expected)")
            commit_body += """assign actual=commit_actual;
assign expected=commit_context[0] || (commit_context[1] && i_chunk_end);
"""
            yield "response_commit_terms", ports, commit_body, ""

        names = ["i_static_ready", "i_prepared_valid", "i_error", "i_write_ready",
                 "i_row_last", "i_chunk_end", "i_fast", "i_configure", "i_success", "i_failure"]
        ports = [(name, 1, "") for name in names] + [("i_state", 5, "[4:0]"),
                 ("i_read_pending", 1, ""), ("i_word_source", 3, "[2:0]")]
        body = """logic [2:0] tile_base_context,candidate_base;
logic [1:0] unused_tile_context_ready;
logic tile_output_context,early_context,write_valid,early_enable,candidate_early,commit_actual;
logic [3:0] operation_state;
logic [1:0] reference_commit;
logic [2:0] candidate_commit;
always_comb begin
 operation_state=i_state[3:0];
 if(i_state[4])begin
  if(i_read_pending)operation_state=4'b1000;
  else if(|i_word_source)operation_state=i_word_source[0] ? 4'b0100 : 4'b0010;
  else operation_state=4'b0000;
 end
end
conv_im2col_tile_context u_context(.i_static_ready,
 .i_idle(i_state[0]),.i_stream(operation_state[1]),.i_zero_stream(operation_state[2]),.i_wait_word(operation_state[3]),
 .i_write_ready,.i_row_last,.i_chunk_end,.o_base(tile_base_context),.o_ready(unused_tile_context_ready));
conv_descriptor_output_context u_output(.i_saved(tile_base_context[1]),.i_response(tile_base_context[2]),
 .i_success,.o_context(tile_output_context));
assign write_valid=operation_state[1] || operation_state[2] || (operation_state[3] && i_success);
assign reference_commit={i_prepared_valid && !i_error && write_valid && i_write_ready && i_row_last,
 i_prepared_valid && !i_error && operation_state[0]};
""" + f"""assign early_enable={registered} && !i_prepared_valid && i_static_ready && i_row_last;
assign early_context=early_enable && (operation_state[1] || operation_state[2] || operation_state[3]);
conv_descriptor_phase_context u_phase(.i_current(i_state[3:0]),.i_check(i_state[4]),.i_read_pending,
 .i_word_source,.i_write_ready,.i_row_last,
 .o_base(candidate_base),.o_commit(candidate_commit),.o_early(candidate_early));
conv_descriptor_admission #(.p_register_descriptor({registered})) u_reference(
 .i_idle_context(tile_base_context[0]),.i_output_context(tile_output_context),
 .i_early_output(early_context && !i_failure),.i_chunk_end,.i_prepared_valid,
 .i_commit_context(reference_commit),.i_fast,.i_configure,.o_ready(expected));
conv_descriptor_response_admission #(.p_register_descriptor({registered})) u_candidate(
 .i_static_ready,.i_row_last,.i_error,
 .i_idle_context(candidate_base[0]),.i_saved_output(candidate_base[1]),
 .i_response_output(candidate_base[2]),.i_early_output(candidate_early),
 .i_chunk_end,.i_prepared_valid,.i_commit_context(candidate_commit),.i_fast,.i_configure,
 .i_success,.i_failure,.o_ready(actual),.o_commit(commit_actual));
"""
        yield f"response_connected{registered}", ports, body, ""
        if registered:
            descriptor = (verification.ROOT / "rtl/npu/conv/im2col/descriptor/conv_im2col_descriptor.sv").read_text()
            commit_logic = re.search(r"assign o_tile_commit =.*?;", descriptor, re.S).group(0)
            commit_logic = commit_logic.replace("o_tile_commit", "actual").replace("i_state", "operation_state")
            commit_body = "logic unused_ready,unused_expected;\n" + body.replace(
                ".o_ready(actual)", ".o_ready(unused_ready)").replace(
                ".o_ready(expected)", ".o_ready(unused_expected)")
            commit_body += """localparam bit p_register_descriptor=1'b1,p_parallel_commit=1'b1;
localparam logic [3:0] IDLE=4'b0001;
wire o_tile_prepared_valid=i_prepared_valid;
wire i_tile_finish=write_valid && i_write_ready && i_row_last && i_chunk_end;
wire i_commit_request=commit_actual;
wire tile_capture=1'b0;
assign expected=i_prepared_valid && !i_error && (operation_state[0] || i_tile_finish);
""" + commit_logic
            yield "response_commit_connected", ports, commit_body, ""


if __name__ == "__main__":
    verification.cases = cases
    verification.main()
