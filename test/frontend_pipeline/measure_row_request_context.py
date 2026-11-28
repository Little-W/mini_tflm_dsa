#!/usr/bin/env python3
"""比较下一行请求中数据字命中信号到实际结果寄存器的组合级数。"""

import argparse
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/fpga"))
from netlist_metrics import connected_paths, register_origins


def run(command, log):
    with log.open("w") as output:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=output,
                       stderr=subprocess.STDOUT, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    out = parser.parse_args().out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT / "scripts/rtl/source_files.py"))["with_dependencies"]
    cases, report = {}, {}
    for name in ("reference", "current"):
        top = "registered_row_context_" + name
        source = out / (name + ".sv")
        body = """assign next_result[0]=(&condition_q) && !word_hit_q;
assign next_result[1]=(|phase_q) && next_result[0];
""" if name == "reference" else """conv_stream_row_request_context u_context(
 .i_condition(condition_q),.i_phase(phase_q),.i_word_hit(word_hit_q),
 .o_eligible(next_result[0]),.o_context(next_result[1]));
"""
        source.write_text("module " + top + """(
 input logic i_clk, // 采样时钟
 input logic [5:0] i_condition, // 下一行读取的静态条件
 input logic [2:0] i_phase, // 三种输出阶段
 input logic i_word_hit, // 下一行缓存字命中
 output logic [1:0] o_result // 保存的读取资格和请求上下文
);
logic [5:0] condition_q;
logic [2:0] phase_q;
logic word_hit_q;
logic [1:0] next_result;
always_ff @(posedge i_clk)begin
 condition_q<=i_condition;
 phase_q<=i_phase;
 word_hit_q<=i_word_hit;
 o_result<=next_result;
end
""" + body + "endmodule\n")
        cases[name] = dict(top=top, parameters={}, options=["-D", "SYNTHESIS=1"],
            sources=list(map(str, resolve([source], ROOT))), configuration="下一行读取资格及其输出阶段")
    config = out / "cases.json"
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2) + "\n")
    for name, case in cases.items():
        run([sys.executable, ROOT / "scripts/fpga/open_fpga_synth.py", "--case-config", config,
             "--cases", name, "--out", out / "pre", "--through", "pre_lut"], out / (name + "_pre.log"))
        mapped = out / (name + "_mapped")
        run([sys.executable, ROOT / "scripts/fpga/remap_fpga_luts.py", "--source", out / "pre" / name,
             "--out", mapped, "--mode", "physical-cost", "--delay-target-ps", "6667",
             "--wire-delay-ps", "300", "--max-lut-inputs", "8", "--discard-abc9-temporaries"],
            out / (name + "_map.log"))
        netlist = json.loads((mapped / "mapped.json").read_text())["modules"][case["top"]]
        origins = register_origins(out / "pre" / name / "pre_lut.il", case["top"])
        for cell_name, origin in origins.items():
            if cell_name in netlist["cells"]:
                netlist["cells"][cell_name].setdefault("attributes", {})["fpga_register_origin"] = origin
        paths = connected_paths(netlist, limit=8, group_limit=8,
            root_filter=lambda name, cell, pin: cell.get("attributes", {}).get(
                "fpga_register_origin", "").startswith("word_hit_q"))
        if not paths["graph_complete"] or paths["combinational_cycle_nodes"]:
            raise RuntimeError("下一行请求的映射连接不完整")
        metrics = json.loads((mapped / "metrics.json").read_text())
        report[name] = dict(resources=metrics["resources"], word_hit_paths=paths,
                            mapped_sha256=hashlib.sha256((mapped / "mapped.json").read_bytes()).hexdigest())
    if report["current"]["word_hit_paths"]["longest_register_path_cells"] != 1:
        raise RuntimeError("数据字命中至请求结果的组合级数超过预期")
    report["source_sha256"] = {
        "rtl/npu/conv/im2col/stream/conv_stream_row_request_context.sv": hashlib.sha256(
            (ROOT / "rtl/npu/conv/im2col/stream/conv_stream_row_request_context.sv").read_bytes()).hexdigest()}
    (out / "summary.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({name: dict(logic_lut=result["resources"]["logic_lut_cells"],
        word_hit_depth=result["word_hit_paths"]["longest_register_path_cells"])
        for name, result in report.items() if name != "source_sha256"}, ensure_ascii=False))


if __name__ == "__main__":
    main()
