from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[2]
source = root / "rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv"
out = Path(sys.argv[1]).resolve()
out.mkdir(parents=True, exist_ok=True)
text = source.read_text()
reference = text.replace("module conv_im2col_runtime_registers #(", "module runtime_reference #(", 1)
candidate = text.replace("module conv_im2col_runtime_registers #(", "module runtime_candidate #(\n", 1)
start = candidate.index("        i_state[$clog2(P_START)]: begin\n", candidate.index("// 解码计数与坐标运算"))
end = candidate.index("        i_state[$clog2(COORD)]: begin\n", start)
candidate = candidate[:start] + """        i_state[$clog2(P_START)]: ;
        i_state[$clog2(P_WAIT)]: ;
        i_state[$clog2(Q_DECODE)]: ;
        i_state[$clog2(Q_START)]: ;
        i_state[$clog2(Q_WAIT)]: ;
        i_state[$clog2(K_DECODE)]: ;
        i_state[$clog2(K_START)]: ;
        i_state[$clog2(K_WAIT)]: ;
""" + candidate[end:]
helper = """
  runtime_decode_candidate #(.p_width(32)) u_shared_decode (
    .clk(clk), .rst_n(rst_n), .i_cfg_valid(i_cfg_valid), .i_cfg_ready(i_cfg_ready),
    .i_tile_commit(i_tile_commit),
    .i_state({i_state[$clog2(K_WAIT)], i_state[$clog2(K_START)], i_state[$clog2(K_DECODE)],
              i_state[$clog2(Q_WAIT)], i_state[$clog2(Q_START)], i_state[$clog2(Q_DECODE)],
              i_state[$clog2(P_WAIT)], i_state[$clog2(P_START)], i_state[$clog2(P_DECODE)],
              i_state[$clog2(ZERO_STREAM)], i_state[$clog2(STREAM)], i_state[$clog2(WAIT_WORD)]}),
    .i_equal(decode_equal), .i_end(i_decode_end_o_equal), .i_advance(i_decode_advance),
    .o_decode(o_decode)
  );
"""
candidate = candidate.replace("  // 解码计数与坐标运算由运行状态保护，复位期间保持数据寄存器。", helper + "\n  // 解码计数与坐标运算由运行状态保护，复位期间保持数据寄存器。", 1)
(out / "runtime_reference.sv").write_text(reference)
(out / "runtime_candidate.sv").write_text(candidate)

header = text.split(") (", 1)[1].split("\n);", 1)[0]
ports = []
for line in header.splitlines():
    line = line.split("//", 1)[0].strip().rstrip(",")
    if not line:
        continue
    match = re.fullmatch(r"(input|output)\s+(?:wire\s+)?(.+?)\s+(\w+)", line)
    if not match:
        raise ValueError(f"unrecognized port: {line}")
    ports.append(match.groups())

decl = []
for direction, typ, name in ports:
    if direction == "input":
        decl.append(f"  {typ} {name};")
    else:
        decl.extend([f"  {typ} ref_{name};", f"  {typ} new_{name};"])
connections = lambda suffix: ",\n".join(f"    .{n}({n if d == 'input' else suffix + n})" for d, _, n in ports)
inputs = [n for d, _, n in ports if d == "input" and n not in ("clk", "rst_n", "i_state")]
outputs = [n for d, _, n in ports if d == "output"]
random_bits = "{" + ",".join(["$urandom"] * 24) + "}"
randomize = "\n".join(f"      {name} = {random_bits};" for name in inputs)
compare = "\n".join(f"      if (ref_{name} !== new_{name}) $fatal(1, \"{name} mismatch\");" for name in outputs)
initial = "\n".join(f"    {name} = '0;" for name in inputs)
tb = f"""module runtime_miter_tb;
  parameter int p_size=16, p_slot_width=3, p_count_width=$clog2(p_size+1), p_chunk_width=2;
  parameter int p_coord_width=35, p_read_width=32, p_word_shift=2, p_row_high_width=27;
  parameter int p_saved_group_lanes=4;
  parameter bit p_register_descriptor=0;
  parameter int p_prepared_tile_width=458+2*p_coord_width+3*p_count_width+p_slot_width+p_saved_group_lanes-p_word_shift;
{chr(10).join(decl)}
  logic [26:0] state_bits;
  runtime_reference #(.p_size(p_size), .p_slot_width(p_slot_width), .p_chunk_width(p_chunk_width), .p_coord_width(p_coord_width),
      .p_read_width(p_read_width), .p_word_shift(p_word_shift), .p_row_high_width(p_row_high_width),
      .p_saved_group_lanes(p_saved_group_lanes), .p_register_descriptor(p_register_descriptor)) ref_dut (\n{connections('ref_')}\n  );
  runtime_candidate #(.p_size(p_size), .p_slot_width(p_slot_width), .p_chunk_width(p_chunk_width), .p_coord_width(p_coord_width),
      .p_read_width(p_read_width), .p_word_shift(p_word_shift), .p_row_high_width(p_row_high_width),
      .p_saved_group_lanes(p_saved_group_lanes), .p_register_descriptor(p_register_descriptor)) new_dut (\n{connections('new_')}\n  );
  always #5 clk = !clk;
  initial begin
    clk=0; rst_n=0; i_state=conv_im2col_frontend_pkg::IDLE; state_bits=0;
{initial}
    force ref_dut.i_state = conv_im2col_frontend_pkg::st_t'(state_bits);
    force new_dut.i_state = conv_im2col_frontend_pkg::st_t'(state_bits);
    repeat (3) @(negedge clk);
    rst_n=1;
    for (int cycle=0; cycle<10000; cycle++) begin
{randomize}
      state_bits = cycle%4 == 0 ? 27'(1 << $urandom_range(0,26)) : 27'($urandom);
      if (cycle%11==0) state_bits[$urandom_range(0,26)] = 1'bx;
      if (cycle%17==0) i_tile_commit = 1'bz;
      if (cycle%19==0) i_stream_operation_accept = 1'bx;
      if (cycle%23==0) i_decode_advance[0][$urandom_range(0,31)] = 1'bz;
      if (cycle%29==0) i_decode_end_o_equal[$urandom_range(0,2)] = 1'bx;
      if (cycle%31==0) i_cfg_ready = 1'bz;
      if (cycle%41==0) i_committing_tile[$urandom_range(0,p_prepared_tile_width-1)] = 1'bx;
      if (cycle%37==0) rst_n=0; else rst_n=1;
      @(posedge clk); #1;
{compare}
      @(negedge clk);
    end
    $display("runtime module cycle comparison passed");
    $finish;
  end
endmodule
"""
(out / "runtime_miter_tb.sv").write_text(tb)
print(f"created {len(ports)}-port runtime miter in {out}")
