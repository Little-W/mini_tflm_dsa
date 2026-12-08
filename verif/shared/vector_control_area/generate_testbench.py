from pathlib import Path
import re

root = Path(__file__).resolve().parents[3]
source = (root / "rtl/npu/conv/vector/control/vector_engine_control.sv").read_text()
header = source[source.index(") (") + 3:source.index("\n);", source.index(") ("))]
header = re.sub(r"//[^\n]*", "", header)
ports = []
direction = dtype = None
for item in header.split(","):
    item = item.strip()
    match = re.fullmatch(r"(input|output)\s+(?:wire\s+)?(logic(?:\s+signed)?(?:\s*\[[^\]]+\])?|[\w:]+)\s+(\w+)(\s*\[[^\]]+\])?", item)
    if match:
        direction, dtype, name, unpacked = match.groups()
    else:
        match = re.fullmatch(r"(\w+)(\s*\[[^\]]+\])?", item)
        if not match or direction is None:
            raise ValueError(item)
        name, unpacked = match.groups()
    ports.append((direction, dtype, name, unpacked or ""))

tb = ["`timescale 1ns/1ps", "module tb_vector_control;", "int accepted[16]; int s16_accepted=0;",
      "localparam int p_tile=16,p_bus_width=64,p_dma_size=64,p_pe_count=8,p_window_lanes=4;",
      "localparam int p_active_count_w=$clog2(p_tile+1),p_tap_count_w=9,p_tile_index_w=$clog2(p_tile+p_pe_count+1);",
      "localparam int p_input_index_w=$clog2(p_dma_size),p_pool_group_count=2,p_bus_shift=$clog2(p_bus_width/8);",
      "logic clk=0; always #1 clk=~clk;"]
inputs = [p for p in ports if p[0] == "input" and p[2] != "clk"]
outputs = [p for p in ports if p[0] == "output"]
for _, dtype, name, unpacked in inputs:
    tb.append(f"{dtype} {name}{unpacked};")
for module, inst in [("vector_engine_control", "ref_dut"), ("vector_engine_control_candidate", "opt_dut")]:
    connections = [f".{name}({name if direction == 'input' else ''})" for direction, _, name, _ in ports]
    tb.append(f"{module} #(.p_tile(p_tile),.p_bus_width(p_bus_width),.p_pe_count(p_pe_count),.p_shared_storage_enable(1)) {inst} (" + ",".join(connections) + ");")
tb.append("task automatic compare_outputs(input int cycle);")
for _, _, name, unpacked in outputs:
    if unpacked:
        raise ValueError("unhandled unpacked output: " + name)
    tb.append(f'if (ref_dut.{name} !== opt_dut.{name}) $fatal(1,"{name} cycle %0d",cycle);')
tb.append("endtask")
tb.append("initial begin")
for _, _, name, unpacked in inputs:
    if name == "rst_n":
        tb.append("rst_n=0;")
    elif unpacked:
        tb.append(f"foreach ({name}[i]) {name}[i]='0;")
    else:
        tb.append(f"{name}='0;")
tb.extend(["foreach(accepted[i]) accepted[i]=0;", "repeat(3) @(negedge clk); rst_n=1;", "for (int t=0;t<50000;t++) begin", "@(negedge clk);"])
for _, _, name, unpacked in inputs:
    if name == "rst_n":
        continue
    if name == "i_cfg":
        tb.append("i_cfg='0; i_cfg.op=4'($urandom_range(0,15)); i_cfg.vector_s16=1'($urandom);")
    elif unpacked:
        tb.append(f"foreach ({name}[i]) {name}[i]=$urandom;")
    else:
        tb.append(f"{name}=$urandom;")
tb.extend(["`ifdef FOUR_STATE", "if ((t%101)==0) i_cfg.op=4'bx1x0;", "if ((t%211)==0) i_start=1'bx;", "`endif",
           "#0.1; compare_outputs(t); if (ref_dut.o_ready && i_start && !$isunknown(i_cfg.op)) begin accepted[i_cfg.op]++; if(i_cfg.vector_s16) s16_accepted++; end",
           "@(posedge clk); #0.1; compare_outputs(t);", "end",
           'for(int i=0;i<=10;i++) if(accepted[i]==0) $fatal(1,"operation %0d untested",i);',
           'if(s16_accepted==0) $fatal(1,"S16 untested");',
           '$display("accepted S16 %0d",s16_accepted);',
           '$display("vector control full comparison passed"); $finish;', "end", "endmodule"])
output = root / "build/verification/vector_control_area/tb_vector_control.sv"
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text("\n".join(tb) + "\n")
print("inputs", len(inputs), "outputs", len(outputs))
