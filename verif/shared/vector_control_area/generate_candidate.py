from pathlib import Path
import hashlib

root = Path(__file__).resolve().parents[3]
source = root / "rtl/npu/conv/vector/control/vector_engine_control.sv"
text = source.read_text()
anchor = "  // 运算类型和描述符同时保存，数据通路直接使用已寄存的选择信号。"
ops = ["DW_S8", "AVGPOOL_S8", "MAXPOOL_S8", "MINPOOL_S8", "VEC_SUM",
       "VEC_MAX", "VEC_MIN", "VEC_DOT", "VEC_HADAMARD", "ADD_S8", "SOFTMAX_S8"]
decode = "\n".join(f"  wire decode_{op.lower()} = cfg.op == vector_engine_pkg::{op};" for op in ops)
assert text.count(anchor) == 1
text = text.replace(anchor, decode + "\n" + anchor, 1)
start = text.index("  // 运算类型和描述符同时保存")
end = text.index("  // 核列上界", start)
segment = text[start:end]
for op in ops:
    segment = segment.replace(f"cfg.op == vector_engine_pkg::{op}", f"decode_{op.lower()}")
old = """      case (cfg.op)
        vector_engine_pkg::AVGPOOL_S8, vector_engine_pkg::VEC_SUM: pe_op <= vector_engine_pkg::PE_SUM;
        vector_engine_pkg::MAXPOOL_S8, vector_engine_pkg::VEC_MAX: pe_op <= vector_engine_pkg::PE_MAX;
        vector_engine_pkg::MINPOOL_S8, vector_engine_pkg::VEC_MIN: pe_op <= vector_engine_pkg::PE_MIN;
        vector_engine_pkg::VEC_HADAMARD: pe_op <= vector_engine_pkg::PE_MUL;
        default: pe_op <= vector_engine_pkg::PE_MADD;
      endcase"""
new = """      if (decode_avgpool_s8 || decode_vec_sum) pe_op <= vector_engine_pkg::PE_SUM;
      else if (decode_maxpool_s8 || decode_vec_max) pe_op <= vector_engine_pkg::PE_MAX;
      else if (decode_minpool_s8 || decode_vec_min) pe_op <= vector_engine_pkg::PE_MIN;
      else if (decode_vec_hadamard) pe_op <= vector_engine_pkg::PE_MUL;
      else pe_op <= vector_engine_pkg::PE_MADD;"""
assert segment.count(old) == 1
segment = segment.replace(old, new)
text = text[:start] + segment + text[end:]
text = text.replace("module vector_engine_control #(", "module vector_engine_control_candidate #(", 1)
out = root / "build/verification/vector_control_area/vector_engine_control_candidate.sv"
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(text)
print("source", hashlib.sha256(source.read_bytes()).hexdigest())
print("candidate", hashlib.sha256(out.read_bytes()).hexdigest())
