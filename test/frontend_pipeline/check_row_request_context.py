#!/usr/bin/env python3
"""验证下一行读取资格的完整逻辑及流式模块中的实际连接。"""

import re

import check_descriptor_selection as verification


def cases():
    stream = (verification.ROOT / "rtl/npu/conv/im2col/stream/conv_im2col_stream.sv").read_text()
    connections = "\n".join(re.search(pattern, stream, re.S).group(0) for pattern in (
        r"assign row_request_condition =.*?;",
        r"assign row_request_phase =.*?;",
        r"conv_stream_row_request_context u_row_request_context \(.*?\);"))
    names = ["i_row_request_valid", "o_chunk_reaches_end", "i_row_last_q", "i_row_base_valid",
             "i_geometry_tile", "i_row_request_padding", "i_next_row_padding", "next_row_word_hit"]
    ports = [(name, 1, "") for name in names] + [("i_state", 3, "[2:0]"), ("i_select", 1, "")]
    for registered in (0, 1):
        body = f"""localparam bit p_register_row_address={registered};
localparam logic [2:0] STREAM=3'b001,ZERO_STREAM=3'b010,WAIT_WORD=3'b100;
logic [5:0] row_request_condition;
logic [2:0] row_request_phase;
logic row_request_eligible,o_request_row_context;
logic reference_eligible,reference_context;
""" + connections + """
assign reference_eligible=(!p_register_row_address || i_row_request_valid) && o_chunk_reaches_end && !i_row_last_q &&
 i_row_base_valid && !i_geometry_tile && !(p_register_row_address ? i_row_request_padding : i_next_row_padding) && !next_row_word_hit;
assign reference_context=(i_state[$clog2(STREAM)] || i_state[$clog2(WAIT_WORD)] ||
 i_state[$clog2(ZERO_STREAM)]) && reference_eligible;
assign actual=i_select ? o_request_row_context : row_request_eligible;
assign expected=i_select ? reference_context : reference_eligible;
"""
        yield f"row_request_context{registered}", ports, body, ""


if __name__ == "__main__":
    verification.cases = cases
    verification.main()
