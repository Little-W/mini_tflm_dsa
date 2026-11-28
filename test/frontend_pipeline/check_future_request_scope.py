#!/usr/bin/env python3
"""验证运行项后续读取与描述符接收、提交之间的实际连接关系。"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys

from source_sections import dependencies, without_comments

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def assignment(text, name):
    match = re.search(r"\bassign\s+" + re.escape(name) + r"\s*=.*?;", text, re.S)
    if match is None:
        raise ValueError("缺少连续赋值：" + name)
    return match.group(0)


def instance(text, module, name):
    match = re.search(r"\b" + module + r"\s*(?:#\([\s\S]*?\)\s*)?" + name + r"\s*\([\s\S]*?\);", text)
    if match is None:
        raise ValueError("缺少模块实例：" + name)
    return match.group(0)


def connections(text, instance_name):
    """读取真实父模块的命名端口连接，并保留表达式的括号。"""
    text = without_comments(text)
    start = re.search(r"\b" + instance_name + r"\s*\(", text)
    if start is None:
        raise ValueError(instance_name)
    body = text[start.end():text.index("\n  );", start.end())]
    result = {}
    index = 0
    while index < len(body):
        match = re.search(r"\.([A-Za-z_]\w*)\s*\(", body[index:])
        if match is None:
            break
        begin = index + match.end()
        end, depth = begin, 1
        while depth:
            depth += (body[end] == "(") - (body[end] == ")")
            end += 1
        result[match.group(1)] = body[begin:end-1].strip()
        index = end
    return result


def bind(text, mapping):
    """只替换表达式中的端口变量，保留子模块命名端口标识符。"""
    for name in sorted(mapping, key=len, reverse=True):
        expression = mapping[name]
        replacement = expression if re.fullmatch(r"[A-Za-z_]\w*", expression) else "(" + expression + ")"
        text = re.sub(r"(?<![.\w])" + re.escape(name) + r"\b", lambda _: replacement, text)
    # 连续赋值左侧的单个信号无需括号。
    return re.sub(r"assign \(([A-Za-z_]\w*)\)\s*=", r"assign \1 =", text)


def model(source_root, check_entry):
    frontend = (source_root / "rtl/npu/conv/conv_im2col_frontend.sv").read_text()
    stream = (source_root / "rtl/npu/conv/conv_im2col_stream.sv").read_text()
    descriptor = (source_root / "rtl/npu/conv/conv_im2col_descriptor.sv").read_text()
    stream_bindings = connections(frontend, "u_stream")
    descriptor_bindings = connections(frontend, "u_descriptor")
    assert stream_bindings["i_state"] == "operation_state"
    assert descriptor_bindings["i_state"] == "operation_state"
    assert descriptor_bindings["i_commit_request"] == "admission_o_commit"
    assert ".p_parallel_commit(REGISTER_DESCRIPTOR)" in frontend
    operation = re.search(r"always_comb begin\s+operation_state = state;[\s\S]*?\n  end", frontend).group(0)
    phase = frontend[frontend.index("  assign phase_i_current ="):frontend.index("  assign busy = !cfg_ready;")]
    source = "\n".join([
        assignment(frontend, "descriptor_output_available"),
        assignment(frontend, "descriptor_check"), operation,
        assignment(frontend, "operation_padding"),
        assignment(frontend, "descriptor_preview_safe"),
        assignment(frontend, "descriptor_accept_fire"),
        assignment(frontend, "descriptor_read_fire"),
        assignment(frontend, "wr_last"), phase,
        bind(assignment(stream, "stream_context"), stream_bindings),
        bind(assignment(stream, "o_request_tap_context"), stream_bindings),
        bind(assignment(stream, "row_request_condition"), stream_bindings),
        bind(assignment(stream, "row_request_phase"), stream_bindings),
        bind(instance(stream, "conv_stream_request_eligible", "u_stream_qualification"), stream_bindings),
        bind(instance(stream, "conv_stream_row_request_context", "u_row_request_context"), stream_bindings),
        bind(instance(stream, "conv_im2col_stream_control", "u_stream_control"), stream_bindings),
        bind(assignment(stream, "o_incoming_context"), stream_bindings),
        bind(assignment(descriptor, "o_tile_commit"), descriptor_bindings),
    ])
    future = assignment(stream, "stream_read_accepted")
    assert "i_cache_req_ready &&" in future
    future = future.replace("stream_read_accepted", "future_selected", 1).replace("i_cache_req_ready &&", "", 1)
    if "o_future_request" in stream_bindings:
        request_bindings = connections(frontend, "u_request_pipeline")
        assert request_bindings["i_future"] == stream_bindings["o_future_request"]
        assert request_bindings["i_wait"] == "operation_state[$clog2(WAIT_WORD)]"
        assert request_bindings["i_advance"] == "stream_operation_accept"
        future = bind(assignment(stream, "o_future_request"), stream_bindings)
        future = re.sub(r"(?<!\w)" + re.escape(stream_bindings["o_future_request"]) + r"\b",
                        "future_selected", future)
    inputs = [
        "chunk_reaches_end", "row_last_q", "row_base_valid", "geometry_tile", "next_row_padding",
        "next_row_word_hit", "row_coordinate_valid", "past_active_q", "active_after_chunk",
        "group_end_o_equal", "coordinate_address_valid", "next_tap_padding", "next_word_o_equal",
        "pad_q", "word_boundary", "column_after_chunk", "group_after_chunk", "row_request_valid",
        "row_request_padding", "wr_ready", "tile_ready_static", "tile_prepared_valid", "incoming_fast",
        "cfg_valid", "error", "cache_rsp_success", "cache_rsp_failure", "tile_valid",
        "descriptor_padding", "committing_saved_word_hit", "committing_live_word_hit",
        "prepared_single_word", "prepared_read_pending", "prepared_word_ready", "incoming_padding",
        "incoming_word_hit", "tile_q_before_end", "tile_rows_in_range", "cache_req_ready", "pending_in",
    ]
    port_text = ",\n".join("input logic " + name for name in inputs)
    return f"""module comparison(
{port_text},
input logic [4:0] tile_rows,tile_cols,
output logic [5:0] forbidden,
output logic [2:0] branch,
output logic future_selected,
output logic expected_wait
);
import conv_im2col_frontend_pkg::*;
localparam int SIZE=16,RW=5;
localparam bit REGISTER_DESCRIPTOR=1'b1,p_register_descriptor=1'b1,
 p_register_cache_request=1'b1,p_register_row_address=1'b1,p_parallel_commit=1'b1;
wire active_read_pending={"1'b1" if check_entry else "pending_in"};
st_t state,operation_state,stream_static_state;
assign state={'DESCRIPTOR_CHECK' if check_entry else 'WAIT_WORD'};
logic descriptor_output_available,descriptor_check,operation_padding;
logic descriptor_preview_safe,descriptor_accept_fire,descriptor_read_fire;
logic wr_last,tile_ready,tile_commit,incoming_context,finishing_tile;
wire tile_capture=descriptor_accept_fire;
assign finishing_tile=wr_ready && wr_last && cache_rsp_success;
logic [3:0] phase_i_current;
logic [2:0] phase_i_word_source,phase_o_base,admission_i_commit;
logic [2:0] phase_o_unready_base,unused_phase_commit,unused_unready_commit;
logic phase_i_check,phase_i_read_pending,phase_o_early;
logic admission_i_idle,admission_i_saved,admission_i_response,admission_i_early;
logic admission_i_chunk_end,admission_i_prepared,admission_i_fast,admission_i_configure;
logic admission_i_success,admission_i_failure,admission_o_ready,admission_o_commit;
logic stream_context,request_tap_context,request_row_context;
logic stream_request_eligible,row_request_eligible;
logic [5:0] row_request_condition;
logic [2:0] row_request_phase;
logic stream_request_selected,stream_row_selected,stream_tap_selected;
{source}
{future}
assign branch={{stream_tap_selected,stream_row_selected && row_request_eligible,
 stream_request_selected && !stream_tap_selected}};
assign forbidden={{6{{future_selected}}}} & {{tile_commit,descriptor_read_fire,
 descriptor_accept_fire,incoming_context,wr_last,tile_ready}};
assign expected_wait=operation_state==WAIT_WORD;
endmodule
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", type=Path, default=ROOT)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    args.source_root = args.source_root.resolve()
    args.out.mkdir(parents=True, exist_ok=True)
    records = []
    source_files = set()
    for entry, check_entry in (("wait_word", False), ("descriptor_check_pending", True)):
        generated = args.out / (entry + ".sv")
        generated.write_text(model(args.source_root, check_entry))
        sources = dependencies(args.source_root, [generated])
        source_files.update(path for path in sources if path != generated)
        for task, command in [("exclusion", "sat -verify -prove forbidden 0 -prove expected_wait 1"),
                              *[("reachable_" + name, f"sat -falsify -prove future_selected 0 -set branch {1 << bit} -show-inputs")
                                for bit, name in enumerate(("column", "row", "tap"))]]:
            name = entry + "_" + task
            script = args.out / (name + ".ys")
            script.write_text("read_slang --top comparison " + shlex.join(map(str, sources)) + "\n"
                              "setattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n"
                              "prep -top comparison -flatten\n" + command + "\n")
            log = args.out / (name + ".log")
            with log.open("w") as output:
                result = subprocess.run([sys.executable, str(ROOT / "scripts/fpga/open_fpga_synth.py"),
                                         "--worker", str(script)], stdout=output, stderr=subprocess.STDOUT)
            if result.returncode:
                raise RuntimeError(str(log))
            records.append({"name": name, "passed": True, "script_sha256": digest(script), "log_sha256": digest(log)})
    source_files.update(args.source_root / "rtl/npu/conv" / name for name in
                        ("conv_im2col_frontend.sv", "conv_im2col_stream.sv", "conv_im2col_descriptor.sv",
                         "conv_im2col_request_pipeline.sv"))
    summary = {
        "passed": True,
        "scope": "Registered descriptor, request and row-address modes; actual WAIT_WORD and DESCRIPTOR_CHECK with an active first-word read. All other Boolean inputs are unrestricted.",
        "assumptions": [],
        "excluded_conditions": ["wr_last", "incoming_context", "descriptor_accept_fire", "descriptor_read_fire", "tile_commit", "tile_ready"],
        "proved_exclusions": 12,
        "proved_operation_modes": 2,
        "reachable_future_sources": 6,
        "cases": records,
        "source_sha256": {str(path.relative_to(args.source_root)): digest(path) for path in sorted(source_files)},
    }
    (args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps({key: summary[key] for key in ("passed", "proved_exclusions", "proved_operation_modes", "reachable_future_sources")}))


if __name__ == "__main__":
    main()
