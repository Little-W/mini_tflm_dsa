#!/usr/bin/env python3
"""比较完整借位结果和实际地址结果在保留属性调整前后的资源与组合级数。"""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def execute(command, log):
    with log.open("w") as output:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=output,
                       stderr=subprocess.STDOUT, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference-revision", required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT / "scripts/rtl/source_files.py"))["with_dependencies"]
    files = ("rtl/common/borrow_select_subtract.sv", "rtl/npu/conv/conv_cfg_skip_group.sv",
             "rtl/npu/conv/conv_im2col_stream.sv")
    reference = {name: subprocess.check_output(["git", "show", args.reference_revision+":"+name],
        cwd=ROOT, text=True) for name in files}
    cases, hashes = {}, {}
    for name in ("reference", "current"):
        sources = []
        if name == "reference":
            for path in files[:2]:
                source = out / ("reference_" + Path(path).name)
                source.write_text(reference[path].replace("module "+Path(path).stem,
                                                         "module "+Path(path).stem+"_reference", 1))
                sources.append(source)
        suffix = "_reference" if name == "reference" else ""
        stream = reference[files[2]] if name == "reference" else (ROOT / 'rtl/npu/conv/im2col/stream/conv_im2col_stream.sv').read_text()
        start = stream.index("  conditional_increment #(.p_width(32-p_word_shift)")
        word_step = stream[start:stream.index("  if (p_tile_count_w >= p_chunk_count_w)", start)]
        top = "registered_arithmetic_"+name
        source = out / (name + ".sv")
        source.write_text("// 模块作用：保存所有算术输入与完整输出，比较组合电路资源和级数。\nmodule " + top + """(
 input logic i_clk, // 输入和结果的采样时钟
 input logic [138:0] i_data, // 四组减法、配置跳步和字地址的输入
 output logic [96:0] o_data // 完整差值、配置结果和下一字地址
);
logic [138:0] data_q;
logic [96:0] next_data;
localparam integer p_word_shift=3;
logic [28:0] request_increment_i_value,request_increment_o_result;
logic [28:0] request_increment_reference,request_increment_selected;
logic request_increment_i_enable,request_increment_reference_carry;
always_ff @(posedge i_clk)begin data_q<=i_data;o_data<=next_data;end
""" + "\n".join(
            f"borrow_select_subtract{suffix} #(.p_width({width})) u_difference_{width}("
            f".i_a(data_q[{offset}+:{width}]),.i_b(data_q[{offset+width}+:{width}]),"
            f".o_difference(next_data[{output}+:{width+1}]));"
            for width, offset, output in [(4, 0, 0), (5, 8, 5), (6, 18, 11), (16, 30, 18)]) + f"""
conv_cfg_skip_group{suffix} u_skip(.i_reduction(data_q[62+:32]),.i_group_channels(data_q[94+:16]),
 .o_result(next_data[35+:33]));
assign request_increment_i_value=data_q[110+:29];
assign request_increment_i_enable=1'b1;
""" + word_step + "\nassign next_data[68+:29]=request_increment_selected;\nendmodule\n")
        sources.append(source)
        dependencies = resolve(sources, ROOT)
        cases[name] = dict(top=top, parameters={}, options=["-D", "SYNTHESIS=1"],
                           sources=list(map(str, dependencies)), configuration="完整算术结果寄存器")
        hashes[name] = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in dependencies}
    config = out / "cases.json"
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2)+"\n")
    report = dict(reference_revision=args.reference_revision, source_sha256=hashes)
    for name in cases:
        execute([sys.executable, ROOT / "scripts/fpga/open_fpga_synth.py", "--case-config", config,
                 "--cases", name, "--out", out / "pre", "--through", "pre_lut"], out / (name+"_pre.log"))
        mapped = out / (name+"_mapped")
        execute([sys.executable, ROOT / "scripts/fpga/remap_fpga_luts.py", "--source", out / "pre" / name,
                 "--out", mapped, "--mode", "physical-cost", "--delay-target-ps", "6667",
                 "--wire-delay-ps", "300", "--max-lut-inputs", "8", "--discard-abc9-temporaries"],
                out / (name+"_map.log"))
        metrics = json.loads((mapped / "metrics.json").read_text())
        if not metrics["paths"]["graph_complete"] or metrics["paths"]["combinational_cycle_nodes"]:
            raise RuntimeError("完整算术结果的映射图未完成")
        report[name] = dict(resources=metrics["resources"], paths=metrics["paths"],
            mapped_sha256=hashlib.sha256((mapped / "mapped.json").read_bytes()).hexdigest())
    (out / "summary.json").write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n")
    print(json.dumps({name: dict(logic_lut=report[name]["resources"]["logic_lut_cells"],
        max_depth=report[name]["paths"]["longest_register_path_cells"]) for name in cases}))


if __name__ == "__main__":
    main()
