#!/usr/bin/env python3
"""验证固定步长的数据字匹配及传输长度末级选择。"""

import check_descriptor_selection as verification

connected_cases = verification.cases


def cases():
    for case in connected_cases():
        if case[0].startswith("step_hit"):
            yield case
    for steps, tags in ((2, 2), (3, 2), (5, 3), (9, 3), (17, 3)):
        tag_width = (tags - 1).bit_length()
        ports = [("i_select", steps, f"[{steps-1}:0]"),
                 ("i_tag", steps * tag_width, f"[{steps-1}:0][{tag_width-1}:0]"),
                 ("i_boundary", steps, f"[{steps-1}:0]"),
                 ("i_equal", tags, f"[{tags-1}:0]"),
                 ("i_wait", 1, ""), ("i_valid", 1, ""),
                 ("i_aligned", 1, ""), ("i_reference", 1, "")]
        body = f"""logic [{tags-1}:0] tag_selected,tag_hit;
logic saved_hit,response_hit;
for(genvar tag_index=0;tag_index<{tags};tag_index++)begin:g_tag
 logic [{steps-1}:0] selected_step;
 for(genvar step=0;step<{steps};step++)begin:g_step
  assign selected_step[step]=i_select[step] && i_tag[step]=={tag_width}'(tag_index);
 end
 assign tag_selected[tag_index]=|selected_step;
 assign tag_hit[tag_index]=!i_wait && i_valid && i_aligned && i_equal[tag_index];
end
assign saved_hit=|(tag_selected&tag_hit);
assign response_hit=i_wait && (|(i_select&~i_boundary));
always_comb begin
 expected=i_reference;
 case(^{{i_select,i_tag,i_boundary,i_equal,i_wait,i_valid,i_aligned,i_reference}})
  1'b0,1'b1:expected=saved_hit || response_hit;
  default:begin end
 endcase
end
conv_stream_step_hit #(.p_steps({steps}),.p_tags({tags})) u_hit(
 .i_select,.i_tag,.i_boundary,.i_equal,.i_wait,.i_valid,.i_aligned,.i_reference,.o_hit(actual));
"""
        yield f"complete_step_hit_{steps}_{tags}", ports, body, ""


if __name__ == "__main__":
    verification.cases = cases
    verification.main()
