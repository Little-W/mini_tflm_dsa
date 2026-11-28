#!/usr/bin/env python3
"""验证描述符形状、字命中和三类请求在末级归并时的完整结果。"""

import check_descriptor_selection as verification


def cases():
    names = ["i_tile_valid", "i_tile_ready", "i_incoming_fast", "i_incoming_padding",
             "i_incoming_word_hit", "i_tile_q_before_end", "i_tile_rows_in_range",
             "i_fetch", "i_current_word_hit", "i_wr_valid", "i_wr_ready",
             "i_stream_request_eligible", "i_row_request_eligible", "i_tap_selected"]
    for size in (1, 4, 16, 32, 256, 32768):
        width = size.bit_length()
        ports = [(name, 1, "") for name in names] + [
            ("i_tile_rows", width, f"[{width-1}:0]"), ("i_tile_cols", width, f"[{width-1}:0]")]
        for registered, preview in ((0, 0), (1, 0), (1, 1)):
            body = f"""conv_im2col_request_control #(.p_size({size}),.p_rw({width}),
 .p_register_descriptor({registered}),.p_preview_registered({preview})) u_request(
""" + ",".join("." + name for name in names) + """,.i_tile_rows,.i_tile_cols,.o_cache_req_valid(actual));
""" + f"""assign expected=((!{registered} || {preview}) && i_tile_valid && i_tile_ready && i_incoming_fast &&
 i_tile_rows!=0 && 32'(i_tile_rows)<={size} && 32'(i_tile_cols)<={size} &&
 i_tile_q_before_end && i_tile_rows_in_range && !i_incoming_padding && !i_incoming_word_hit) ||
 (i_fetch && !i_current_word_hit) ||
 (i_wr_valid && i_wr_ready && (i_stream_request_eligible || i_row_request_eligible || i_tap_selected));
"""
            yield f"request_qualification_{size}_{registered}_{preview}", ports, body, ""


if __name__ == "__main__":
    verification.cases = cases
    verification.main()
