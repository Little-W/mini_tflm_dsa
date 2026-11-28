#!/usr/bin/env python3
"""检查借位候选和四态参照加法的完整结果及逐位输入覆盖。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shlex
import subprocess
import sys

import four_state_coverage as coverage

ROOT = Path(__file__).resolve().parents[2]


def cases():
    parameters = [(width, 3) for width in (1, 2, 3, 4, 5, 6, 7, 8, 16, 17, 29, 32, 33)]
    parameters += [(width, group) for width in (5, 16, 33) for group in (1, 4)]
    for width, group in parameters:
        yield f"borrow_{width}_{group}", [("a", width), ("b", width)], width + 1, f"""
borrow_select_subtract #(.p_width({width}),.p_group_width({group})) u_subtract(
 .i_a(a),.i_b(b),.o_difference(actual));
assign expected={{1'b0,a}}-{{1'b0,b}};
"""
    yield "configuration_skip", [("a", 32), ("b", 16)], 33, """
logic unused_carry;
conv_cfg_skip_group u_skip(.i_reduction(a),.i_group_channels(b),.o_result(actual));
parallel_prefix_add #(.p_width(33),.p_group_width(8),.p_preserve_groups(1'b1)) u_reference(
 .i_a({1'b0,a}),.i_b({16'd0,b,1'b0}),.i_carry(1'b0),
 .o_sum(expected),.o_carry(unused_carry));
"""
    stream = (ROOT / "rtl/npu/conv/im2col/stream/conv_im2col_stream.sv").read_text()
    match = re.search(r"  parallel_prefix_add #\([^;]+?\) u_stream_request_reference \([^;]+?\n  \);", stream)
    if not match:
        raise RuntimeError("字地址的参照加法实例未找到")
    for shift in (2, 3, 4):
        width = 32-shift
        yield f"word_reference_{shift}", [("a", width)], width + 1, f"""
localparam integer p_word_shift={shift};
wire [{width-1}:0] request_increment_i_value=a;
logic [{width-1}:0] request_increment_reference,reference_sum;
logic request_increment_reference_carry,reference_carry;
""" + match.group() + f"""
parallel_prefix_add #(.p_width({width}),.p_group_width(8),.p_preserve_groups(1'b1)) u_reference(
 .i_a(a),.i_b({width}'(1)),.i_carry(1'b0),.o_sum(reference_sum),.o_carry(reference_carry));
assign actual={{request_increment_reference_carry,request_increment_reference}};
assign expected={{reference_carry,reference_sum}};
"""


def execute(command, path):
    with path.open("w") as output:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=output,
                       stderr=subprocess.STDOUT, timeout=180, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    out = parser.parse_args().out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolver = runpy.run_path(str(ROOT / "scripts/rtl/source_files.py"))
    rows, source_hashes = [], {}
    for name, ports, result_width, body in cases():
        folder = out / name
        folder.mkdir(exist_ok=True)
        model = folder / "comparison.sv"
        declarations = [f"input logic [{width-1}:0] {port}" for port, width in ports]
        model.write_text("module comparison(\n" + ",\n".join(declarations) +
            f",\noutput logic [{result_width-1}:0] actual,expected,output logic equivalent);\n" +
            body + "\nassign equivalent=actual===expected;\nendmodule\n")
        sources = resolver["with_dependencies"]([model], ROOT)
        for source in resolver["input_files"](sources, ROOT):
            if source.is_relative_to(ROOT):
                source_hashes[str(source.relative_to(ROOT))] = hashlib.sha256(source.read_bytes()).hexdigest()
        script = folder / "formal.ys"
        script.write_text(shlex.join(["read_slang", "--top", "comparison", "-DSYNTHESIS=1", *map(str, sources)])+
            "\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n"
            "prep -top comparison -flatten\nsat -verify -prove equivalent 1\n")
        execute([sys.executable, ROOT / "scripts/fpga/open_fpga_synth.py", "--worker", script], folder / "formal.log")
        if "SUCCESS!" not in (folder / "formal.log").read_text():
            raise RuntimeError("完整算术形式检查未完成")
        width = sum(size for _, size in ports)
        names = ",".join(port for port, _ in ports)
        bench = folder / "tb.sv"
        declarations = "\n".join(f"logic [{size-1}:0] {port};" for port, size in ports)
        bench.write_text("module tb;\n" + declarations + f"""
logic [{result_width-1}:0] actual,expected;
logic equivalent;
logic [{width-1}:0] stimulus;
comparison dut(.*);
integer rng=32'h6a501f93;
function automatic integer random_word;
 rng=rng^(rng<<13);rng=rng^(rng>>17);rng=rng^(rng<<5);return rng;
endfunction
""" + coverage.declarations(width) + "\ninitial begin\n" + coverage.initialize(width, names) + f"""
 for(integer sample=0;sample<8192;sample++)begin
  for(integer bit_index=0;bit_index<{width};bit_index++)stimulus[bit_index]=1'(random_word());
  case(sample%16)
   0:stimulus='0;1:stimulus='1;2:stimulus='x;3:stimulus='z;
   4,5:stimulus[sample%{width}]=1'bx;
   6,7:stimulus[sample%{width}]=1'bz;
   default:begin end
  endcase
  {{{names}}}=stimulus;
  #1;
  if(equivalent!==1'b1)$fatal(1,"Arithmetic mismatch sample=%0d actual=%h expected=%h input=%h",sample,actual,expected,stimulus);
""" + coverage.sample(width) + "\n end\n" + coverage.finish(width) +
            '$display("ARITHMETIC_PRESERVATION_PASS samples=8192");$finish;\nend\nendmodule\n')
        binary = folder / "simulation.vvp"
        execute(["iverilog", "-g2012", "-DSYNTHESIS=1", "-s", "tb", "-o", binary, *sources, bench], folder / "build.log")
        execute(["vvp", binary], folder / "run.log")
        if "ARITHMETIC_PRESERVATION_PASS samples=8192" not in (folder / "run.log").read_text():
            raise RuntimeError("完整算术四态比较未完成")
        rows.append(dict(name=name, formal_passed=True, four_state_comparisons=8192,
            coverage=coverage.result(folder / "run.log", dict(ports)),
            formal_log_sha256=hashlib.sha256((folder / "formal.log").read_bytes()).hexdigest(),
            four_state_log_sha256=hashlib.sha256((folder / "run.log").read_bytes()).hexdigest()))
        print("ARITHMETIC_PRESERVATION_PASS", name, flush=True)
    report = dict(passed=True, cases=rows, source_sha256=source_hashes,
                  formal_properties=len(rows), four_state_comparisons=8192*len(rows))
    (out / "summary.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
